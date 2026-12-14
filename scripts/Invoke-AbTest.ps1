#Requires -Version 5.1
<#
.SYNOPSIS
    在同一个导出包里做 A/B 对照，比较两个等长窗口的来源频率。
.DESCRIPTION
    时间参数支持三种写法：完整 ISO（2026-12-14T22:02）、日期加时分（2026-12-14 22:02）、只给时分（22:02，自动补今天）。

.PARAMETER Export
    导出目录或 zip。

.PARAMETER WindowAStart / WindowAEnd
    对照前的基线窗口（改动生效之前）。

.PARAMETER WindowBStart / WindowBEnd
    改动之后的窗口。建议与 A 等长且紧邻。

.PARAMETER LabelA / LabelB
    两个窗口的说明文字，写进报告，例如「实时网速显示开」「实时网速显示关」。

.PARAMETER Top
    输出条数，缺省 20。

.PARAMETER Layer
    对照哪一层：calls（调用层，默认）、accesses（访问层，按「包名 × op」）、connections（连接层，按「uid × 目标」，以 sockets 计）。

.PARAMETER Out
    报告输出路径。缺省为工作目录下的「AB对照-<时间>.md」。

.EXAMPLE
    .\scripts\Invoke-AbTest.ps1 -Export .\tmp\export-1 `
        -WindowAStart 21:45 -WindowAEnd 22:02 -LabelA "网速显示开" `
        -WindowBStart 22:02 -WindowBEnd 22:19 -LabelB "网速显示关"
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$Export,
    [Parameter(Mandatory = $true)][string]$WindowAStart,
    [Parameter(Mandatory = $true)][string]$WindowAEnd,
    [Parameter(Mandatory = $true)][string]$WindowBStart,
    [Parameter(Mandatory = $true)][string]$WindowBEnd,
    [string]$LabelA = 'A 窗口',
    [string]$LabelB = 'B 窗口',
    [int]$Top = 20,
    [string]$Layer = 'calls',
    [string]$Out
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
. (Join-Path (Join-Path $root 'lib') 'common.ps1')
. (Join-Path (Join-Path $root 'lib') 'abtest.ps1')

$config = Get-LabConfig

# 校验放在读导出包之前：参数写错时不该先花十几秒解压。
$allowedLayers = @('calls', 'accesses', 'connections')
$layerParts = @("$Layer" -split ',' | ForEach-Object { $_.Trim().ToLower() } | Where-Object { $_ -ne '' })
if ($layerParts.Count -gt 1) { throw ("-Layer 只接受一个值，收到：$Layer") }
$Layer = $layerParts[0]
if ($allowedLayers -notcontains $Layer) { throw ("-Layer 只支持 " + ($allowedLayers -join ' / ') + "，收到：$Layer") }

$data = Import-JiumiExport -Path $Export -Config $config

$la = ([datetime]::Parse((Normalize-TimeKey -Value $WindowAEnd)) - [datetime]::Parse((Normalize-TimeKey -Value $WindowAStart))).TotalMinutes
$lb = ([datetime]::Parse((Normalize-TimeKey -Value $WindowBEnd)) - [datetime]::Parse((Normalize-TimeKey -Value $WindowBStart))).TotalMinutes
$minMinutes = [double]$config.Settings.MinWindowMinutes
if ($la -lt $minMinutes -or $lb -lt $minMinutes) {
    Write-Warning ("窗口偏短（A=" + $la + " 分钟, B=" + $lb + " 分钟），低于建议的 " + $minMinutes + " 分钟，噪声会盖住信号。")
}

$result = Compare-LabWindows -Export $data -Config $config `
    -AStart $WindowAStart -AEnd $WindowAEnd `
    -BStart $WindowBStart -BEnd $WindowBEnd -Top $Top -Layer $Layer

if (-not $Out) {
    $work = Get-WorkDirectory -Config $config
    $Out = Join-Path $work ('AB对照-' + (Get-Date -Format 'yyyyMMdd-HHmm') + '.md')
}

$text = Format-AbReport -Result $result -LabelA $LabelA -LabelB $LabelB -OutFile $Out
Write-Host $text

if (-not $config.Settings.KeepWorkDir) {
    $work = Get-WorkDirectory -Config $config
    if ($data.Directory.StartsWith($work, [System.StringComparison]::OrdinalIgnoreCase) -and $data.Directory -ne $work) {
        Remove-Item -LiteralPath $data.Directory -Recurse -Force -ErrorAction SilentlyContinue
    }
}