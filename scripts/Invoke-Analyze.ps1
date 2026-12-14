#Requires -Version 5.1
<#
.SYNOPSIS
    对一份揪咪导出做归属分析，输出 Markdown 报告。
.DESCRIPTION
    三口径（调用 / 权限访问 / 网络连接）+ 三归属（进程 / 家族 / op 类别），并额外给出
    稳态轮询榜、成对取样识别、重点关注接口与已知行为特征。

.PARAMETER Export
    导出目录，或 jiumi-*.zip 包。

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

.PARAMETER PairMinRows
    成对取样判定的最少行数，缺省 20。报告脚注会写当前值。

.PARAMETER PairMinRatio
    成对取样判定的时间戳重合比例（0~1），缺省 0.9。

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
    [int]$PairMinRows = 20,
    [double]$PairMinRatio = 0.9,
    [switch]$Advise
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
. (Join-Path (Join-Path $root 'lib') 'common.ps1')
. (Join-Path (Join-Path $root 'lib') 'stats.ps1')
. (Join-Path (Join-Path $root 'lib') 'report.ps1')

$config = Get-LabConfig
if ($TopN -le 0) { $TopN = [int]$config.Settings.TopN }

# 单值参数先校验再读包：写错时不该先解压十几秒。
$basisParts = @("$RateBasis" -split ',' | ForEach-Object { $_.Trim().ToLower() } | Where-Object { $_ -ne '' })
if ($basisParts.Count -gt 1) { throw ("-RateBasis 只接受一个值，收到：$RateBasis") }
$basis = $basisParts[0]
if (@('span', 'covered') -notcontains $basis) { throw ("-RateBasis 只支持 span / covered，收到：$RateBasis") }

$data = Import-JiumiExport -Path $Export -Config $config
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

$extra = @(Expand-ListArg -Value $ExtraBreakdown)
$allowedBy = @('interface', 'thread', 'state')
foreach ($by in $extra) {
    if ($allowedBy -notcontains $by) { throw ("-ExtraBreakdown 只支持 " + ($allowedBy -join ' / ') + "，收到：$by") }
}
$report = New-AnalysisReport -Export $data -Config $config -OutFile $Out -TopN $TopN -ExtraBy $extra -RateBasis $basis -PairMinRows $PairMinRows -PairMinRatio $PairMinRatio -Advise:$Advise
Write-Host $report

if (-not $config.Settings.KeepWorkDir -and $data.Extracted) {
    # 只清自己（传 zip 时）解出来的临时目录。传目录说明是 Invoke-Export 准备好的工作区，
    # 删了会让「下一步跑 AbTest」直接找不到数据。
    $work = Get-WorkDirectory -Config $config
    if ($data.Directory.StartsWith($work, [System.StringComparison]::OrdinalIgnoreCase) -and $data.Directory -ne $work) {
        Remove-Item -LiteralPath $data.Directory -Recurse -Force -ErrorAction SilentlyContinue
        Write-LabNote ("已清理临时解压目录 " + $data.Directory)
    }
} elseif (-not $config.Settings.KeepWorkDir) {
    Write-LabNote ('保留 ' + $data.Directory + '（这是外部传入的目录，不自动清理）')
}