#Requires -Version 5.1
<#
.SYNOPSIS
    离线自检：用 samples/mini-export 跑一遍完整分析链路，断言关键数字。
.DESCRIPTION
    不需要手机、不需要网络。改了解析逻辑之后先跑这个，再上真机。
.EXAMPLE
    .\tests\SelfTest.ps1
#>
[CmdletBinding()]
param()

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
. (Join-Path (Join-Path $root 'lib') 'common.ps1')
. (Join-Path (Join-Path $root 'lib') 'analyze.ps1')
. (Join-Path (Join-Path $root 'lib') 'abtest.ps1')

$script:Passed = 0
$script:Failed = 0

function Test-Assert {
    param(
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)]$Actual,
        [Parameter(Mandatory = $true)]$Expected
    )
    if ("$Actual" -eq "$Expected") {
        $script:Passed++
        Write-Host ('  PASS  ' + $Name + ' = ' + $Actual) -ForegroundColor Green
    } else {
        $script:Failed++
        Write-Host ('  FAIL  ' + $Name + '：期望 ' + $Expected + '，实际 ' + $Actual) -ForegroundColor Red
    }
}

Write-Host '── 1. 配置与归属 ─────────────────────────'
$config = Get-LabConfig
Test-Assert -Name '家族：SystemUI' -Actual (ConvertTo-Family -Name 'com.android.systemui' -Config $config) -Expected 'OPPO/ColorOS'
Test-Assert -Name '家族：微信' -Actual (ConvertTo-Family -Name 'com.tencent.mm:push' -Config $config) -Expected '腾讯'
Test-Assert -Name '家族：未知名' -Actual (ConvertTo-Family -Name 'com.example.app' -Config $config) -Expected '其他'
Test-Assert -Name 'op 分类：fine_location' -Actual (Resolve-OpCategory -Op 'android:fine_location' -Config $config).Name -Expected '位置'
Test-Assert -Name 'op 分类：get_usage_stats' -Actual (Resolve-OpCategory -Op 'android:get_usage_stats' -Config $config).Name -Expected '使用记录'
Test-Assert -Name 'op 敏感性：camera' -Actual (Resolve-OpCategory -Op 'android:camera' -Config $config).Sensitive -Expected $true

Write-Host ''
Write-Host '── 2. 时间解析 ───────────────────────────'
Test-Assert -Name 'ISO 带时区' -Actual (Normalize-TimeKey -Value '2026-12-14T21:45:12+08:00') -Expected '2026-12-14T21:45:12'
Test-Assert -Name '日期+时分' -Actual (Normalize-TimeKey -Value '2026-12-14 21:45') -Expected '2026-12-14T21:45:00'
Test-Assert -Name '只给时分' -Actual (Normalize-TimeKey -Value '21:45').Substring(11) -Expected '21:45:00'

Write-Host ''
Write-Host '── 3. 导出读取 ───────────────────────────'
$sample = Join-Path (Join-Path $root 'samples') 'mini-export'
$export = Import-JiumiExport -Path $sample -Config $config
Test-Assert -Name 'calls 行数' -Actual $export.Calls.Count -Expected 20
Test-Assert -Name 'accesses 行数' -Actual $export.Accesses.Count -Expected 4
Test-Assert -Name 'connections 行数' -Actual $export.Connections.Count -Expected 2

$totalCalls = 0
foreach ($row in $export.Calls) { $totalCalls += [int]$row.count }
Test-Assert -Name '调用次数合计' -Actual $totalCalls -Expected 65

$range = Get-ObservationRange -Export $export
Test-Assert -Name '窗口分钟数' -Actual ([Math]::Round($range.Minutes, 1)) -Expected 4.5
Test-Assert -Name '监测覆盖分钟数' -Actual $range.CoveredMinutes -Expected 4

Write-Host ''
Write-Host '── 4. 归属统计 ───────────────────────────'
$proc = Get-CallBreakdown -Export $export -By process -Config $config -Top 1
Test-Assert -Name 'Top 进程' -Actual $proc[0].Key -Expected 'com.android.systemui'
Test-Assert -Name 'Top 进程调用数' -Actual $proc[0].Calls -Expected 20

$access = Get-AccessBreakdown -Export $export -Config $config
$loc = $access | Where-Object { $_.Category -eq '位置' }
$usage = $access | Where-Object { $_.Category -eq '使用记录' }
Test-Assert -Name '位置：允许次数' -Actual $loc.Allowed -Expected 3
Test-Assert -Name '使用记录：被拒次数' -Actual $usage.Refused -Expected 6
Test-Assert -Name 'result=4 计入允许' -Actual (Resolve-ResultGroup -Result '4' -Config $config) -Expected 'Allowed'
Test-Assert -Name 'result=3 计入被拒' -Actual (Resolve-ResultGroup -Result '3' -Config $config) -Expected 'Refused'

$matrix = @(Get-ProcessAccessBreakdown -Export $export -Config $config)
Test-Assert -Name '进程×权限 行数' -Actual $matrix.Count -Expected 2
$mmRow = $matrix | Where-Object { $_.Package -eq 'com.tencent.mm' }
Test-Assert -Name 'uid 对齐：微信进程' -Actual $mmRow.Process -Expected 'com.tencent.mm:push'
Test-Assert -Name '微信允许次数' -Actual $mmRow.Allowed -Expected 2
Test-Assert -Name '微信被拒次数' -Actual $mmRow.Refused -Expected 7
Test-Assert -Name '微信主要类别' -Actual $mmRow.TopCategory -Expected '使用记录'

Write-Host ''
Write-Host '── 5. 域名与拉起 ─────────────────────────'
$dns = @(Get-DnsBreakdown -Export $export -Config $config)
Test-Assert -Name '域名条数' -Actual $dns.Count -Expected 3
Test-Assert -Name '域名榜首' -Actual $dns[0].Domain -Expected 'connectivitycheck.gstatic.com'
Test-Assert -Name '域名归属包名' -Actual (($dns | Where-Object { $_.Domain -eq 'rmonitor.qq.com' }).Package) -Expected 'com.tencent.mm'
$starts = @(Get-ProcessStartBreakdown -Export $export)
Test-Assert -Name '拉起榜首' -Actual $starts[0].Process -Expected 'com.tencent.mm:push'
Test-Assert -Name '拉起次数' -Actual $starts[0].Starts -Expected 2

Write-Host ''
Write-Host '── 6. 轮询与配对 ─────────────────────────'
$polling = Get-PollingCandidates -Export $export -Config $config
Test-Assert -Name '轮询来源数' -Actual $polling.Count -Expected 4

$pairs = @(Get-PairedSources -Export $export -Config $config -MinRows 3)
Test-Assert -Name '成对来源数' -Actual $pairs.Count -Expected 1
Test-Assert -Name '成对一致率' -Actual $pairs[0].MatchPct -Expected 100
Test-Assert -Name '阈值可收紧到无结果' -Actual @(Get-PairedSources -Export $export -Config $config -MinRows 3 -MinMatchRatio 1.01).Count -Expected 0

Write-Host ''
Write-Host '── 7. A/B 对照 ───────────────────────────'
$ab = Compare-LabWindows -Export $export -Config $config `
    -AStart '2026-12-14T10:00:00' -AEnd '2026-12-14T10:02:00' `
    -BStart '2026-12-14T10:02:00' -BEnd '2026-12-14T10:04:00' -Top 5
Test-Assert -Name 'A 窗口分钟数' -Actual $ab.Summary.MinutesA -Expected 2
Test-Assert -Name 'A 窗口总数' -Actual $ab.Summary.TotalA -Expected 26
Test-Assert -Name 'B 窗口总数' -Actual $ab.Summary.TotalB -Expected 26

$abAcc = Compare-LabWindows -Export $export -Config $config -Layer accesses `
    -AStart '2026-12-14T10:00:00' -AEnd '2026-12-14T10:02:00' `
    -BStart '2026-12-14T10:02:00' -BEnd '2026-12-14T10:04:00' -Top 5
Test-Assert -Name '访问层 A 窗口总数' -Actual $abAcc.Summary.TotalA -Expected 2
Test-Assert -Name '访问层 B 窗口总数' -Actual $abAcc.Summary.TotalB -Expected 8
$abAccText = Format-AbReport -Result $abAcc -LabelA '改前' -LabelB '改后'
Test-Assert -Name '访问层报告表头用包名' -Actual ($abAccText -like '*| 包名 | op |*') -Expected $true

Write-Host ''
Write-Host '── 6. 窗口折算 ───────────────────────────'
$clipped = Select-ExportWindow -Export $export -Start '2026-12-14T10:00:00' -End '2026-12-14T10:02:00'
$clippedRange = Get-ObservationRange -Export $clipped
Test-Assert -Name '裁剪后覆盖分钟按比例' -Actual $clippedRange.CoveredMinutes -Expected 1.6
Test-Assert -Name '裁剪后中断数按比例' -Actual $clippedRange.Interruptions -Expected 0

Write-Host ''
Write-Host '── 8. 连接层 ─────────────────────────────'
$abConn = Compare-LabWindows -Export $export -Config $config -Layer connections `
    -AStart '2026-12-14T10:00:00' -AEnd '2026-12-14T10:02:00' `
    -BStart '2026-12-14T10:02:00' -BEnd '2026-12-14T10:04:00' -Top 5
Test-Assert -Name '连接层 A 窗口 sockets' -Actual $abConn.Summary.TotalA -Expected 2
Test-Assert -Name '连接层 B 窗口 sockets' -Actual $abConn.Summary.TotalB -Expected 1
Test-Assert -Name '连接层报告表头用目标' -Actual ((Format-AbReport -Result $abConn -LabelA '改前' -LabelB '改后') -like '*| uid | 目标 |*') -Expected $true

Write-Host ''
Write-Host '── 9. 报告可选小节 ───────────────────────'
$full = New-AnalysisReport -Export $export -Config $config -Advise
Test-Assert -Name '监测启停小节' -Actual ($full -like '*监测启停*') -Expected $true
Test-Assert -Name '建议小节' -Actual ($full -like '*可动作性*') -Expected $true
$noAdvise = New-AnalysisReport -Export $export -Config $config
Test-Assert -Name '不加 -Advise 不出建议' -Actual ($noAdvise -like '*可动作性*') -Expected $false
Test-Assert -Name 'Advise 归并子进程后缀' -Actual ($full -like '*| com.tencent.mm |*') -Expected $true

$pollCovered = @(Get-PollingCandidates -Export $export -Config $config -Basis covered)
Test-Assert -Name '按覆盖分钟算频率' -Actual ($pollCovered[0].PerMinute) -Expected 5
Test-Assert -Name '换口径后口径标注' -Actual ($full -like '*记录首尾跨度*') -Expected $true

Write-Host ''
Write-Host '── 12. 脚本层参数守卫 ─────────────────────'
# 单值参数多给一个值时要直接报错，不能静默取第一个；且报错发生在读导出包之前。
$analyzeScript = Join-Path (Join-Path $root 'scripts') 'Invoke-Analyze.ps1'
$abScript = Join-Path (Join-Path $root 'scripts') 'Invoke-AbTest.ps1'
$errBasis = ''
try { & $analyzeScript -Export 'not-a-real-export' -RateBasis 'span,covered' -ErrorAction Stop } catch { $errBasis = "$($_.Exception.Message)" }
Test-Assert -Name 'RateBasis 多值被拒' -Actual ($errBasis -like '*只接受一个值*') -Expected $true
$errLayer = ''
try { & $abScript -Export 'not-a-real-export' -WindowAStart '10:00' -WindowAEnd '10:17' -WindowBStart '10:17' -WindowBEnd '10:34' -Layer 'calls,accesses' -ErrorAction Stop } catch { $errLayer = "$($_.Exception.Message)" }
Test-Assert -Name 'Layer 多值被拒' -Actual ($errLayer -like '*只接受一个值*') -Expected $true
$errBad = ''
try { & $abScript -Export 'not-a-real-export' -WindowAStart '10:00' -WindowAEnd '10:17' -WindowBStart '10:17' -WindowBEnd '10:34' -Layer 'nope' -ErrorAction Stop } catch { $errBad = "$($_.Exception.Message)" }
Test-Assert -Name 'Layer 非法值被拒' -Actual ($errBad -like '*只支持*') -Expected $true
Test-Assert -Name '报错早于读包' -Actual ($errBad -like '*not-a-real-export*') -Expected $false
Test-Assert -Name '频率口径写进抬头（span）' -Actual ($noAdvise -like '*默认按上面的记录跨度算*') -Expected $true
$covered = New-AnalysisReport -Export $export -Config $config -RateBasis covered
Test-Assert -Name '频率口径写进抬头（covered）' -Actual ($covered -like '*频率按覆盖分钟算*') -Expected $true
Test-Assert -Name 'covered 不再声称按跨度' -Actual ($covered -like '*默认按上面的记录跨度算*') -Expected $false
$loose = New-AnalysisReport -Export $export -Config $config -PairMinRows 5 -PairMinRatio 0.8
Test-Assert -Name '成对阈值可改且写进脚注' -Actual ($loose -like '*80 %*' -and $loose -like '*5 行*') -Expected $true
$errTap = ''
try { & (Join-Path (Join-Path $root 'scripts') 'Invoke-UiTap.ps1') -TapX 540 -ErrorAction Stop } catch { $errTap = "$($_.Exception.Message)" }
Test-Assert -Name '缺 -TapY 时拒绝执行' -Actual ($errTap -like '*必须同时给*') -Expected $true

Write-Host ''
Write-Host '── 13. 坏包与解压提示 ─────────────────────'
$zipDir = Join-Path ([System.IO.Path]::GetTempPath()) ('lab-zip-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $zipDir -Force | Out-Null
$badZip = Join-Path $zipDir 'broken.zip'
$bytes = New-Object byte[] 2048
(New-Object System.Random 7).NextBytes($bytes)
[System.IO.File]::WriteAllBytes($badZip, $bytes)
$badMsg = ''
try { Expand-JiumiExport -Path $badZip -Config $config -ErrorAction Stop | Out-Null } catch { $badMsg = "$($_.Exception.Message)" }
Test-Assert -Name '坏包指向截断原因' -Actual ($badMsg -like '*缺了结尾*') -Expected $true
Test-Assert -Name '坏包不再一概断言截断' -Actual ($badMsg -like '*这不是包损坏导致的*') -Expected $false

$goodZip = Join-Path $zipDir 'good.zip'
Compress-Archive -Path (Join-Path (Join-Path (Join-Path $root 'samples') 'mini-export') '*') -DestinationPath $goodZip -Force
$goodDir = Expand-JiumiExport -Path $goodZip -Config $config
Test-Assert -Name '正常包解压成功' -Actual (Test-Path -LiteralPath (Join-Path (Join-Path $goodDir 'raw') 'calls.csv')) -Expected $true
$errWait = ''
try { & (Join-Path (Join-Path $root 'scripts') 'Invoke-Export.ps1') -WaitSeconds 1 -ErrorAction Stop } catch { $errWait = "$($_.Exception.Message)" }
Test-Assert -Name 'WaitSeconds 低于 2 被拒' -Actual ($errWait -like '*至少 2*') -Expected $true
Remove-Item -LiteralPath $zipDir -Recurse -Force -ErrorAction SilentlyContinue
if ($goodDir -and (Test-Path -LiteralPath $goodDir)) { Remove-Item -LiteralPath $goodDir -Recurse -Force -ErrorAction SilentlyContinue }
Write-Host ''
Write-Host '── 10. AppOps 文本解析 ───────────────────'
. (Join-Path (Join-Path $root 'lib') 'device.ps1')
$appops = ConvertFrom-AppOpsText -Lines @(
    'FINE_LOCATION: foreground',
    'READ_VO2_MAX: ignore',
    'Uid mode: COARSE_LOCATION: foreground',
    'FINE_LOCATION: allow; time=+5d4h2m35s623ms ago; rejectTime=+101d3h47m52s475ms ago',
    '',
    'No operations.'
)
Test-Assert -Name 'AppOps 解析条数' -Actual $appops.Count -Expected 3
Test-Assert -Name 'AppOps 取生效模式' -Actual $appops['FINE_LOCATION'].Mode -Expected 'foreground'
Test-Assert -Name 'AppOps 第二行补时间' -Actual $appops['FINE_LOCATION'].LastUse -Expected '+5d4h2m35s623ms ago'
Test-Assert -Name 'AppOps 带数字的 op 名' -Actual $appops['READ_VO2_MAX'].Mode -Expected 'ignore'
Test-Assert -Name 'AppOps uid 级覆盖' -Actual $appops['Uid mode/COARSE_LOCATION'].Mode -Expected 'foreground'

Write-Host ''
Write-Host '── 11. 报告渲染 ──────────────────────────'
$report = New-AnalysisReport -Export $export -Config $config
$hasSections = @('调用量 Top 进程', '权限访问', '稳态轮询榜', '成对取样') | Where-Object { $report -like ("*" + $_ + "*") }
Test-Assert -Name '报告小节数' -Actual @($hasSections).Count -Expected 4
Test-Assert -Name '重点关注命中 Wi-Fi 查询' -Actual ($report -like '*Wi-Fi 状态查询*') -Expected $true
Test-Assert -Name '重点关注命中进程枚举' -Actual ($report -like '*运行中进程枚举*') -Expected $true

Write-Host ''
$total = $script:Passed + $script:Failed
if ($script:Failed -eq 0) {
    Write-Host ("全部通过：" + $script:Passed + " / " + $total) -ForegroundColor Green
    exit 0
} else {
    Write-Host ("失败：" + $script:Failed + " / " + $total) -ForegroundColor Red
    exit 1
}