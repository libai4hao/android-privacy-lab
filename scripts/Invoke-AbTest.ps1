#Requires -Version 5.1
<#
.SYNOPSIS
    在同一个导出包里做 A/B 对照，比较两个等长窗口的来源频率。
.DESCRIPTION
    时间参数支持三种写法：完整 ISO（2026-12-14T22:02）、日期加时分（2026-12-14 22:02）、只给时分（22:02，按导出包自己的日期补全，不是"今天"）。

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
. (Join-Path (Join-Path $root 'lib') 'bootstrap.ps1')

$config = Get-LabConfig

# 校验放在读导出包之前：参数写错时不该先花十几秒解压。
$allowedLayers = @('calls', 'accesses', 'connections')
$layerParts = @("$Layer" -split ',' | ForEach-Object { $_.Trim().ToLower() } | Where-Object { $_ -ne '' })
if ($layerParts.Count -gt 1) { throw ("-Layer 只接受一个值，收到：$Layer") }
$Layer = $layerParts[0]
if ($allowedLayers -notcontains $Layer) { throw ("-Layer 只支持 " + ($allowedLayers -join ' / ') + "，收到：$Layer") }

$data = Read-ExportPackage -Path $Export -Config $config
try {
    $fullRange = if ($data.FirstTime) { "$($data.FirstTime) → $($data.LastTime)" } else { '（包里一条记录也没有）' }

    # 先落到具体时间点再校验长度：只写时分时按导出包自己的日期补，不看今天。
    $winA = Resolve-TimeWindow -Start $WindowAStart -End $WindowAEnd -Export $data
    $winB = Resolve-TimeWindow -Start $WindowBStart -End $WindowBEnd -Export $data
    $aStartDt = ConvertTo-LabDateTime $winA.Start
    $aEndDt = ConvertTo-LabDateTime $winA.End
    $bStartDt = ConvertTo-LabDateTime $winB.Start
    $bEndDt = ConvertTo-LabDateTime $winB.End
    $la = ($aEndDt - $aStartDt).TotalMinutes
    $lb = ($bEndDt - $bStartDt).TotalMinutes
    $minMinutes = [double]$config.Settings.MinWindowMinutes
    if ($la -lt $minMinutes -or $lb -lt $minMinutes) {
        Write-Warning ("窗口偏短（A=" + (Format-Plain ([Math]::Round($la, 1))) + " 分钟, B=" + (Format-Plain ([Math]::Round($lb, 1))) + " 分钟），低于建议的 " + (Format-Plain $minMinutes) + " 分钟，噪声会盖住信号。")
    }
    if ([Math]::Abs($la - $lb) -gt 0.01) {
        Write-Warning ("两个窗口长度不一致（A=" + (Format-Plain ([Math]::Round($la, 1))) + " 分钟, B=" + (Format-Plain ([Math]::Round($lb, 1))) + " 分钟）：总数不可直接比，只看频率变化率，并留意窗口长度差。")
    }
    $overlapStart = if ($aStartDt -gt $bStartDt) { $aStartDt } else { $bStartDt }
    $overlapEnd = if ($aEndDt -lt $bEndDt) { $aEndDt } else { $bEndDt }
    $overlapMinutes = ($overlapEnd - $overlapStart).TotalMinutes
    if ($overlapMinutes -gt 0.01) {
        Write-Warning ("两个窗口重叠 " + (Format-Plain ([Math]::Round($overlapMinutes, 1))) + " 分钟：重叠段的记录会被 A、B 各算一次，差异会被稀释。")
    } elseif ($overlapMinutes -lt -0.01) {
        Write-Warning ("两个窗口不紧邻（中间隔了 " + (Format-Plain ([Math]::Round([Math]::Abs($overlapMinutes), 1))) + " 分钟）：间隔时段的状态变化会混进差异，尽量让 B 紧接在 A 后面。")
    }

    $result = Compare-LabWindows -Export $data `
        -AStart $WindowAStart -AEnd $WindowAEnd `
        -BStart $WindowBStart -BEnd $WindowBEnd -Top $Top -Layer $Layer

    # 全零几乎总是窗口落错天（而不是"后台真的安静了"），直接失败比给出一份 0 → 0 的报告好。
    if ($result.Summary.TotalA -eq 0 -and $result.Summary.TotalB -eq 0) {
        $span = (Format-WindowSpan -Start $result.Summary.WindowAStart -End $result.Summary.WindowAEnd) + ' / ' + (Format-WindowSpan -Start $result.Summary.WindowBStart -End $result.Summary.WindowBEnd)
        throw ("两个窗口都没有记录（解析为 " + $span + "）。导出包实际范围：" + $fullRange + '。只写时分时按导出包开始那天的日期补全，跨天请写完整日期。')
    }
    if ($result.Summary.TotalA -eq 0 -or $result.Summary.TotalB -eq 0) {
        Write-Warning '其中一个窗口没有任何记录，变化率会退化成 0 或"新增"，先确认窗口没落错天。'
    }

    if (-not $Out) {
        $work = Get-WorkDirectory -Config $config
        $Out = Join-Path $work ('AB对照-' + (Get-Date -Format 'yyyyMMdd-HHmm') + '.md')
    }

    $text = Format-AbReport -Result $result -LabelA $LabelA -LabelB $LabelB -OutFile $Out
    Write-Host $text
} finally {
    # 放在 finally 里：窗口校验失败等中途抛错时，自己解压出的临时目录也要收掉（外部传入的目录不动）。
    if ($data -and -not $config.Settings.KeepWorkDir -and $data.Extracted) {
        $work = Get-WorkDirectory -Config $config
        if ($data.Directory.StartsWith($work, [System.StringComparison]::OrdinalIgnoreCase) -and $data.Directory -ne $work) {
            Remove-Item -LiteralPath $data.Directory -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}