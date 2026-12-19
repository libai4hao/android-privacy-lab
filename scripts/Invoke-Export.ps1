#Requires -Version 5.1
<#
.SYNOPSIS
    从手机把明迹（Mingji，原揪咪）最新的导出包拉回来并解压。
.DESCRIPTION
    导出动作本身在手机上完成（明迹 › 设置 › 日志 › 导出日志 › 选范围 › 导出 › 保存到「全部文件」）。
    这个脚本负责：找手机侧最新的 mingji-*.zip（兼容旧版 jiumi-*.zip）→ adb pull → 解压到工作目录 → 打印 CSV 清单一览。

.PARAMETER Name
    指定手机侧文件名（默认取 mtime 最新的导出包）。

.PARAMETER Keep
    保留拉到本地的 zip（默认解压完就删掉，只留解压目录）。

.PARAMETER WaitSeconds
    拉取前最多等文件写完多少秒，缺省 20。7 天全量包更大，可以调高；等不到会告警但仍继续拉。

.EXAMPLE
    .\scripts\Invoke-Export.ps1
.EXAMPLE
    .\scripts\Invoke-Export.ps1 -Name mingji-20261217-0912-all.zip
#>
[CmdletBinding()]
param(
    [string]$Name,
    [switch]$Keep,
    [int]$WaitSeconds = 20
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

if ($WaitSeconds -lt 2) { throw '-WaitSeconds 至少 2（脚本每 2 秒读一次远端大小）。' }

$root = Split-Path -Parent $PSScriptRoot
. (Join-Path (Join-Path $root 'lib') 'bootstrap.ps1')

$config = Get-LabConfig
$adb = Resolve-AdbPath -Config $config
$serial = Resolve-DeviceSerial -Config $config -AdbPath $adb

$exportDir = $config.Settings.DeviceExportDir
if ([string]::IsNullOrWhiteSpace($exportDir)) { $exportDir = '/sdcard' }

$exportPatterns = @($config.Settings.ExportFilePatterns | Where-Object { -not [string]::IsNullOrWhiteSpace("$_") })
if ($exportPatterns.Count -eq 0) { $exportPatterns = @('mingji-*.zip', 'jiumi-*.zip') }
# 超时值要在分支外先算好：-Name 路径会跳过下面的 find 分支，但后面 ls/等大小/pull 都要用。
$adbTimeout = Get-AdbTimeoutSeconds -Config $config
$adbPullTimeout = Get-AdbTimeoutSeconds -Config $config -Kind Pull

if (-not $Name) {
    # 系统存档器会把包存到用户选的目录（实测常落在「我的文件」这类带空格的目录），
    # 只盯根目录会漏，所以在 DeviceExportDir 下找 3 层，按 mtime 取最新。
    # 明迹新包叫 mingji-*.zip，旧版揪咪叫 jiumi-*.zip，两种都认（见 ExportFilePatterns）。
    # 文件名通配来自配置，但同样走统一转义：以后配置里出现空格/单引号也不会把远端命令拼坏。
    $nameExpr = ($exportPatterns | ForEach-Object { '-name ' + (ConvertTo-RemoteArg $_) }) -join ' -o '
    $findCmd = 'find -L ' + (ConvertTo-RemoteArg $exportDir) + ' -maxdepth 3 -type f \( ' + $nameExpr + ' \) 2>/dev/null'
    $listing = Invoke-Adb -AdbPath $adb -Serial $serial -Arguments @('shell', $findCmd) -TimeoutSec $adbTimeout
    $candidates = @($listing | Where-Object { Test-ExportFileName -Name "$_" -Patterns $exportPatterns } | ForEach-Object { "$_".Trim() })
    if ($candidates.Count -eq 0) {
        throw ("手机上没找到导出包（在 $exportDir 下 3 层内找 " + ($exportPatterns -join ' / ') + '）。先在明迹里导出一次，或用 -Name 指定完整路径。')
    }
    $best = $null
    $bestTime = -1
    foreach ($c in $candidates) {
        $mtimeCmd = 'stat -c %Y ' + (ConvertTo-RemoteArg $c) + ' 2>/dev/null'
        $mtime = Invoke-Adb -AdbPath $adb -Serial $serial -Arguments @('shell', $mtimeCmd) -TimeoutSec $adbTimeout | Select-Object -First 1
        $ts = 0
        if ("$mtime" -match '(\d{9,})') { $ts = [long]$Matches[1] }
        if ($ts -gt $bestTime) { $bestTime = $ts; $best = $c }
    }
    if ([string]::IsNullOrWhiteSpace($best)) { $best = $candidates[0] }
    $Name = $best
}

$devicePath = if ($Name.StartsWith('/')) { $Name } else { "$exportDir/$Name" }
$sizeLine = Invoke-Adb -AdbPath $adb -Serial $serial -Arguments @('shell', ('ls -l ' + (ConvertTo-RemoteArg $devicePath))) -TimeoutSec $adbTimeout
if ("$sizeLine" -match 'No such file') { throw "手机上不存在：$devicePath" }

# 刚导出完时文件还在增长，早拉会得到截断的 zip。等连续两次大小一致再拉（最多等 20 秒）。
# 大小先按 `ls -l` 的文本解析；不同 ROM 的列顺序/时间格式不一样，解析不出时退回 `stat -c %s`。
function Get-RemoteSize {
    param([string]$AdbPath, [string]$Serial, [string]$Path, [int]$TimeoutSec = 30)
    $line = Invoke-Adb -AdbPath $AdbPath -Serial $Serial -Arguments @('shell', ('ls -l ' + (ConvertTo-RemoteArg $Path))) -TimeoutSec $TimeoutSec
    $text = "$line"
    if ($text -match '\s(\d+)\s+\d{4}-\d{2}-\d{2}') { return [long]$Matches[1] }
    $stat = Invoke-Adb -AdbPath $AdbPath -Serial $Serial -Arguments @('shell', ('stat -c %s ' + (ConvertTo-RemoteArg $Path))) -TimeoutSec $TimeoutSec
    $statText = "$stat".Trim()
    if ($statText -match '^(\d+)$') { return [long]$Matches[1] }
    return -1
}

# 至少要读两次才能比出「没在长」，所以下限是 2 次。
$attempts = [Math]::Max(2, [int][Math]::Ceiling($WaitSeconds / 2.0))
$prev = -2
$stable = $false
for ($i = 0; $i -lt $attempts; $i++) {
    $now = Get-RemoteSize -AdbPath $adb -Serial $serial -Path $devicePath -TimeoutSec $adbTimeout
    if ($now -gt 0 -and $now -eq $prev) { $stable = $true; break }
    $prev = $now
    Start-Sleep -Seconds 2
}
if (-not $stable) {
    Write-Warning ("等了 " + $WaitSeconds + " 秒仍未稳定（最后读到 " + $prev + " 字节），仍继续拉取；可以加大 -WaitSeconds 重试。")
} else {
    Write-LabNote ("文件大小已稳定：" + $prev + " 字节")
}

# 手机上的路径带 /sdcard/，落盘只用文件名，避免拼出嵌套目录。
$fileName = [System.IO.Path]::GetFileName($devicePath)
$work = Get-WorkDirectory -Config $config
$localZip = Join-Path $work $fileName
# 上一次 -Keep 可能留下同名文件：先删掉，否则这次 pull 失败时会去解压那个旧包，分析结果对不上手机。
if (Test-Path -LiteralPath $localZip) { Remove-Item -LiteralPath $localZip -Force }
Write-LabNote ("拉取 " + $devicePath + " → " + $localZip)
$pull = Invoke-ProcessCapture -FilePath $adb -ArgumentList @('-s', $serial, 'pull', $devicePath, $localZip) -TimeoutSec $adbPullTimeout -Label 'adb pull'
if ($pull.ExitCode -ne 0) {
    $detail = ($pull.Lines -join ' | ').Trim()
    throw ("adb pull 退出码 " + $pull.ExitCode + "：" + $devicePath + " → " + $localZip + $(if ($detail) { "（" + $detail + "）" } else { '' }))
}
if (-not (Test-Path -LiteralPath $localZip)) { throw "pull 完成但本地文件不存在：$localZip" }
$localLength = (Get-Item -LiteralPath $localZip).Length
if ($prev -gt 0 -and $localLength -ne $prev) {
    Write-Warning ("本地文件 " + $localLength + " 字节，与远端读到的 " + $prev + " 字节不一致，可能被截断；解压会失败或数据不全。")
}

$expanded = Expand-ExportPackage -Path $localZip -Config $config
Write-LabNote ("解压到 " + $expanded)

$raw = Join-Path $expanded 'raw'
Get-ChildItem -LiteralPath $raw -File | ForEach-Object {
    Write-Host ('  ' + $_.Name + '  ' + ('{0:N1}' -f ($_.Length / 1KB)) + ' KB')
}

if (-not $Keep) {
    # 文件被别的进程占着时不该让整个脚本以失败收场：包已经解压好了。
    try { Remove-Item -LiteralPath $localZip -Force -ErrorAction Stop; Write-LabNote '本地 zip 已清理（加 -Keep 可保留）' }
    catch { Write-Warning ("本地 zip 没能删除（" + $_.Exception.Message + "），可手工清理：" + $localZip) }
}

Write-Host ''
Write-Host '下一步：'
Write-Host ('  .\scripts\Invoke-Analyze.ps1 -Export "' + $expanded + '"')
Write-Host ('  .\scripts\Invoke-AbTest.ps1  -Export "' + $expanded + '" -WindowAStart <HH:mm> -WindowAEnd <HH:mm> -WindowBStart <HH:mm> -WindowBEnd <HH:mm>')
Write-Host ''