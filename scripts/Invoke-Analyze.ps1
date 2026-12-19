#Requires -Version 5.1
<#
.SYNOPSIS
    对一份明迹（Mingji，原揪咪）导出做归属分析，输出 Markdown 报告。
.DESCRIPTION
    四层数据（调用 / 权限访问 / 网络连接 / 域名查询）+ 三归属（进程 / 家族 / op 类别），并额外给出
    稳态轮询榜、成对取样识别、重点关注接口与已知行为特征。

.PARAMETER Export
    导出目录，或 mingji-*.zip / jiumi-*.zip 包。

.PARAMETER Out
    报告输出路径。缺省为工作目录下的「分析报告-<时间>.md」。

.PARAMETER TopN
    各榜单条数，缺省读配置。

.PARAMETER Start / End
    只统计该时间窗内的记录（左闭右开）。可只给一个；写法同 Invoke-AbTest（完整 ISO、日期+时分、只给时分）。

.PARAMETER ExtraBreakdown
    额外追加调用层维度小节，可多选：interface / thread / state。默认不输出。

.PARAMETER RateBasis
    频率的分母：span（记录首尾跨度，默认）或 covered（sessions.csv 的监测覆盖分钟）。换口径后与历史报告不可直接比。

.PARAMETER Advise
    追加「可动作性」小节：只对 categories.psd1 里写了 Action 的已知进程给动作，不推断未知进程。

.PARAMETER NoDevice
    跳过 adb 设备指纹采集（离线/自动化场景用）：不去解析 adb、不碰设备，报告抬头设备一栏标「未采集」。

.PARAMETER PairMinRows
    成对取样判定的最少行数，缺省读配置（settings.psd1 的 PairMinRows，当前 20）。报告脚注会写当前值。

.PARAMETER PairMinRatio
    成对取样判定的时间戳重合比例（0~1），缺省读配置（settings.psd1 的 PairMinRatio，当前 0.9）。

.EXAMPLE
    .\scripts\Invoke-Analyze.ps1 -Export "<导出目录或 zip>" -Out .\out\report.md
.EXAMPLE
    .\scripts\Invoke-Analyze.ps1 -Export .\tmp\export-1 -Out .\out\report-today.md -Start 2026-12-14
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$Export,
    [string]$Out,
    [int]$TopN = 0,
    [string]$Start,
    [string]$End,
    # 不能用 ValidateSet：命令行里 "state,thread" 会作为一个字符串进来，先摊平再自己校验。
    [string[]]$ExtraBreakdown = @(),
    [string]$RateBasis = 'span',
    [int]$PairMinRows = 0,
    [double]$PairMinRatio = 0,
    [switch]$Advise,
    [switch]$NoDevice
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
. (Join-Path (Join-Path $root 'lib') 'bootstrap.ps1')

$config = Get-LabConfig
if ($TopN -le 0) { $TopN = [int]$config.Settings.TopN }
if ($PairMinRows -le 0) { $PairMinRows = [int]$config.Settings.PairMinRows }
if ($PairMinRatio -le 0) { $PairMinRatio = [double]$config.Settings.PairMinRatio }

# 单值参数先校验再读包：写错时不该先解压十几秒。
$basisParts = @("$RateBasis" -split ',' | ForEach-Object { $_.Trim().ToLower() } | Where-Object { $_ -ne '' })
if ($basisParts.Count -gt 1) { throw ("-RateBasis 只接受一个值，收到：$RateBasis") }
$basis = $basisParts[0]
if (@('span', 'covered') -notcontains $basis) { throw ("-RateBasis 只支持 span / covered，收到：$RateBasis") }

$data = Read-ExportPackage -Path $Export -Config $config
try {
    $fullRange = if ($data.FirstTime) { "$($data.FirstTime) → $($data.LastTime)" } else { '（包里一条记录也没有）' }
    if ($Start -or $End) {
        $data = Select-ExportWindow -Export $data -Start $Start -End $End
        Write-LabNote ('已裁剪到窗口：' + (Format-WindowSpan -Start $data.WindowStart -End $data.WindowEnd) + '（窗口内数据 ' + $data.FirstTime + ' → ' + $data.LastTime + '）')
    }

    # 裁完为空就直接失败：出一份只有表头的空报告，会被当成"这段时间很干净"。
    if ($data.Calls.Count -eq 0 -and $data.Accesses.Count -eq 0 -and $data.Connections.Count -eq 0) {
        throw ("窗口内没有任何记录。导出包实际范围：" + $fullRange + '。检查 -Start/-End 是否落在该范围内；只写时分时按导出包开始那天的日期补全（跨天请写完整日期）。')
    }

    if (-not $Out) {
        $work = Get-WorkDirectory -Config $config
        $Out = Join-Path $work ('分析报告-' + (Get-Date -Format 'yyyyMMdd-HHmm') + '.md')
    }

    # 去重：命令行 "state,state" 或重复传 -ExtraBreakdown state -ExtraBreakdown state 时只出一次小节。
    $extra = @(Expand-ListArg -Value $ExtraBreakdown | Select-Object -Unique)
    $allowedBy = @('interface', 'thread', 'state')
    foreach ($by in $extra) {
        if ($allowedBy -notcontains $by) { throw ("-ExtraBreakdown 只支持 " + ($allowedBy -join ' / ') + "，收到：$by") }
    }

    # 设备指纹：有设备在线就采（机型 / Android / ROM / 明迹版本），写进报告抬头。
    # 采不到不拦分析——设备信息是加分项，离线分析本来就无设备可问。
    # 注意：有 adb 时这一步会真去调 adb（首次调用会起 adb daemon），离线的自动化测试应传 -NoDevice。
    $deviceInfo = $null
    if (-not $NoDevice) {
        try {
            $adbTimeout = Get-AdbTimeoutSeconds -Config $config
            $adbPath = Resolve-AdbPath -Config $config
            $serial = Resolve-DeviceSerial -Config $config -AdbPath $adbPath
            $deviceInfo = Get-DeviceFingerprint -AdbPath $adbPath -Serial $serial -Config $config -TimeoutSec $adbTimeout
        } catch {
            Write-LabNote ('设备信息未采集（' + $_.Exception.Message.Split("`n")[0].Trim() + '）')
        }
    }

    $report = New-AnalysisReport -Export $data -Config $config -OutFile $Out -TopN $TopN -ExtraBy $extra -RateBasis $basis -PairMinRows $PairMinRows -PairMinRatio $PairMinRatio -Advise:$Advise -DeviceFingerprint $deviceInfo
    Write-Host $report

    # 追加一行到 out/index.csv：跨包对比时不用翻历史报告。
    # 失败只告警不拦——索引是加分项，报告已经生成成功了。
    try {
        $indexPath = Join-Path (Split-Path -Parent $Out) 'index.csv'
        # 索引表头是跨版本契约：早期版本列更少。旧表头不会被当成数据行读进来，
        # 发现不一致时把旧行按列名映射到最新表头后整表重写，旧行不丢、新行继续追加。
        $indexHeaders = @('时间', '导出包', '起始', '结束', '调用次数', 'Top轮询者', '次每分', '频率口径', '设备', '明迹版本')

        function ConvertTo-IndexLine {
            param([string[]]$Headers, $Row)
            $cells = foreach ($h in $Headers) {
                $val = ''
                if ($Row.PSObject.Properties.Name -contains $h) { $val = Format-Plain $Row.$h }
                $text = "$val"
                if ($text -match '[",\r\n]') { $text = '"' + ($text -replace '"', '""') + '"' }
                $text
            }
            return ($cells -join ',')
        }

        $topPoll = $null
        $pollingIndex = @(Get-PollingCandidates -Export $data -Config $config -Basis $basis)
        if ($pollingIndex.Count -gt 0) { $topPoll = $pollingIndex[0] }
        $totalCallsIndex = 0
        foreach ($row in $data.Calls) { $totalCallsIndex += [int]$row.count }
        $appVersion = if ($deviceInfo -and "$($deviceInfo.AppVersion)") { "$($deviceInfo.AppVersion)" } else { '未采集' }
        $indexRow = [pscustomobject]@{
            时间       = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')
            导出包     = Split-Path -Leaf $data.Directory
            起始       = "$($data.FirstTime)"
            结束       = "$($data.LastTime)"
            调用次数   = $totalCallsIndex
            Top轮询者  = if ($topPoll) { $topPoll.Process + ' ' + $topPoll.Interface + '.' + $topPoll.Method } else { '' }
            次每分     = if ($topPoll) { $topPoll.PerMinute } else { '' }
            频率口径   = $basis
            设备       = if ($deviceInfo -and "$($deviceInfo.Device)") { $deviceInfo.Device } else { '未采集' }
            明迹版本   = $appVersion
        }
        $utf8Bom = New-Object System.Text.UTF8Encoding($true)
        $exists = Test-Path -LiteralPath $indexPath
        $oldHeaderLine = ''
        if ($exists) {
            $reader = New-Object System.IO.StreamReader($indexPath, $true)
            try {
                $oldHeaderLine = $reader.ReadLine()
                if ($null -eq $oldHeaderLine) { $oldHeaderLine = '' }
            } finally { $reader.Dispose() }
            $oldHeaderLine = $oldHeaderLine.TrimStart([char]0xFEFF).Trim()
        }
        $canonicalLine = ($indexHeaders -join ',')
        if (-not $exists -or $oldHeaderLine -eq '') {
            $text = $canonicalLine + "`r`n" + (ConvertTo-IndexLine -Headers $indexHeaders -Row $indexRow) + "`r`n"
            [System.IO.File]::WriteAllText($indexPath, $text, $utf8Bom)
            Write-LabNote ('已写入索引 ' + $indexPath)
        } else {
            # 目标表头 = 最新列 + 旧文件里多出来的未知列（保留旧数据，不丢列）。
            $oldHeaders = @($oldHeaderLine -split ',' | ForEach-Object { $_.Trim().Trim('"') })
            $targetHeaders = @($indexHeaders)
            foreach ($h in $oldHeaders) {
                if ($h -and ($targetHeaders -notcontains $h)) { $targetHeaders += $h }
            }
            $targetHeaderLine = ($targetHeaders -join ',')
            if ($oldHeaderLine -eq $targetHeaderLine) {
                $line = ConvertTo-IndexLine -Headers $targetHeaders -Row $indexRow
                $existing = [System.IO.File]::ReadAllText($indexPath)
                $prefix = if ($existing.Length -gt 0 -and -not $existing.EndsWith("`n")) { "`r`n" } else { '' }
                [System.IO.File]::AppendAllText($indexPath, ($prefix + $line + "`r`n"), $utf8Bom)
                Write-LabNote ('已追加索引行 ' + $indexPath)
            } else {
                $oldRows = @(Import-Csv -LiteralPath $indexPath -Encoding UTF8)
                $sb = New-Object System.Text.StringBuilder
                [void]$sb.Append($targetHeaderLine)
                [void]$sb.Append("`r`n")
                foreach ($oldRow in $oldRows) {
                    [void]$sb.Append((ConvertTo-IndexLine -Headers $targetHeaders -Row $oldRow))
                    [void]$sb.Append("`r`n")
                }
                [void]$sb.Append((ConvertTo-IndexLine -Headers $targetHeaders -Row $indexRow))
                [void]$sb.Append("`r`n")
                [System.IO.File]::WriteAllText($indexPath, $sb.ToString(), $utf8Bom)
                Write-LabNote ('索引表头已从旧版升级为 ' + ($targetHeaders.Count) + ' 列并迁移 ' + $oldRows.Count + ' 条旧行：' + $indexPath)
            }
        }
    } catch {
        Write-Warning ('索引写入失败（不影响报告）：' + $_.Exception.Message)
    }
} finally {
    # 清理放在 finally：窗口校验失败等中途抛错时，自己（传 zip 时）解出的临时目录也要收掉。
    # 只清工作目录下自己解出来的目录；传目录说明是 Invoke-Export 准备好的工作区，删了会让下一步跑 AbTest 找不到数据。
    if ($data -and $data.Extracted) {
        if (-not $config.Settings.KeepWorkDir) {
            $work = Get-WorkDirectory -Config $config
            if ($data.Directory.StartsWith($work, [System.StringComparison]::OrdinalIgnoreCase) -and $data.Directory -ne $work) {
                Remove-Item -LiteralPath $data.Directory -Recurse -Force -ErrorAction SilentlyContinue
                Write-LabNote ("已清理临时解压目录 " + $data.Directory)
            }
        } else {
            Write-LabNote ('保留 ' + $data.Directory + '（KeepWorkDir=true，不自动清理）')
        }
    } elseif ($data -and -not $config.Settings.KeepWorkDir) {
        Write-LabNote ('保留 ' + $data.Directory + '（这是外部传入的目录，不自动清理）')
    }
}