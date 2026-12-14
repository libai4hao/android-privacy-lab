#Requires -Version 5.1
<#
.SYNOPSIS
    从手机把揪咪最新的导出包拉回来并解压。
.DESCRIPTION
    导出动作本身在手机上完成（揪咪 › 设置 › 日志 › 导出日志 › 选范围 › 导出 › 保存到「全部文件」）。
    这个脚本负责：找手机侧最新的 jiumi-*.zip → adb pull → 解压到工作目录 → 打印 CSV 清单一览。

.PARAMETER Name
    指定手机侧文件名（默认取 mtime 最新的 jiumi-*.zip）。

.PARAMETER Keep
    保留拉到本地的 zip（默认解压完就删掉，只留解压目录）。

.EXAMPLE
    .\scripts\Invoke-Export.ps1
.EXAMPLE
    .\scripts\Invoke-Export.ps1 -Name jiumi-20261214-2147-all.zip
#>
[CmdletBinding()]
param(
    [string]$Name,
    [switch]$Keep
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
. (Join-Path (Join-Path $root 'lib') 'common.ps1')

$config = Get-LabConfig
$adb = Resolve-AdbPath -Config $config
$serial = Resolve-DeviceSerial -Config $config -AdbPath $adb

$exportDir = $config.Settings.DeviceExportDir
if ([string]::IsNullOrWhiteSpace($exportDir)) { $exportDir = '/sdcard' }

if (-not $Name) {
    $listing = Invoke-Adb -AdbPath $adb -Serial $serial -Arguments @('shell', "ls -t $exportDir/jiumi-*.zip 2>/dev/null | head -1")
    $Name = ($listing | Select-Object -First 1)
    if ([string]::IsNullOrWhiteSpace($Name)) {
        throw "手机上没找到导出包（$exportDir/jiumi-*.zip）。先在揪咪里执行一次导出。"
    }
    $Name = "$Name".Trim()
}

$devicePath = if ($Name.StartsWith('/')) { $Name } else { "$exportDir/$Name" }
$sizeLine = Invoke-Adb -AdbPath $adb -Serial $serial -Arguments @('shell', "ls -l $devicePath")
if ("$sizeLine" -match 'No such file') { throw "手机上不存在：$devicePath" }

# 刚导出完时文件还在增长，早拉会得到截断的 zip。等连续两次大小一致再拉（最多等 20 秒）。
# 大小先按 `ls -l` 的文本解析；不同 ROM 的列顺序/时间格式不一样，解析不出时退回 `stat -c %s`。
function Get-RemoteSize {
    param([string]$AdbPath, [string]$Serial, [string]$Path)
    $line = Invoke-Adb -AdbPath $AdbPath -Serial $Serial -Arguments @('shell', "ls -l $Path")
    $text = "$line"
    if ($text -match '\s(\d+)\s+\d{4}-\d{2}-\d{2}') { return [long]$Matches[1] }
    $stat = Invoke-Adb -AdbPath $AdbPath -Serial $Serial -Arguments @('shell', "stat -c %s $Path")
    $statText = "$stat".Trim()
    if ($statText -match '^(\d+)$') { return [long]$Matches[1] }
    return -1
}

$prev = -2
$stable = $false
for ($i = 0; $i -lt 10; $i++) {
    $now = Get-RemoteSize -AdbPath $adb -Serial $serial -Path $devicePath
    if ($now -gt 0 -and $now -eq $prev) { $stable = $true; break }
    $prev = $now
    Start-Sleep -Seconds 2
}
if (-not $stable) {
    Write-Warning ("等不到文件大小稳定（最后读到 " + $prev + " 字节），仍继续拉取；如果解压报错说明包被截断了。")
} else {
    Write-LabNote ("文件大小已稳定：" + $prev + " 字节")
}

# 手机上的路径带 /sdcard/，落盘只用文件名，避免拼出嵌套目录。
$fileName = [System.IO.Path]::GetFileName($devicePath)
$work = Get-WorkDirectory -Config $config
$localZip = Join-Path $work $fileName
Write-LabNote ("拉取 " + $devicePath + " → " + $localZip)
& $adb -s $serial pull $devicePath $localZip | Out-Null
if (-not (Test-Path -LiteralPath $localZip)) { throw "pull 失败：$localZip" }

$expanded = Expand-JiumiExport -Path $localZip -Config $config
Write-LabNote ("解压到 " + $expanded)

$raw = Join-Path $expanded 'raw'
Get-ChildItem -LiteralPath $raw -File | ForEach-Object {
    Write-Host ('  ' + $_.Name + '  ' + ('{0:N1}' -f ($_.Length / 1KB)) + ' KB')
}

if (-not $Keep) {
    Remove-Item -LiteralPath $localZip -Force
    Write-LabNote '本地 zip 已清理（加 -Keep 可保留）'
}

Write-Host ''
Write-Host '下一步：'
Write-Host ('  .\scripts\Invoke-Analyze.ps1 -Export "' + $expanded + '"')
Write-Host ('  .\scripts\Invoke-AbTest.ps1  -Export "' + $expanded + '" -WindowAStart <HH:mm> -WindowAEnd <HH:mm> -WindowBStart <HH:mm> -WindowBEnd <HH:mm>')
Write-Host ''