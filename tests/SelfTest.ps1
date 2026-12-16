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
# 统一由 lib\bootstrap.ps1 加载全部模块（config/adb/timewin/maps/format/export/stats/report/abtest/device）。
. (Join-Path (Join-Path $root 'lib') 'bootstrap.ps1')

$script:Passed = 0
$script:Failed = 0

function Test-Assert {
    param(
        [Parameter(Mandatory = $true)][string]$Name,
        # Actual 允许 $null（断言"返回空"的用例），比较时统一转成字符串。
        [Parameter(Mandatory = $true)][AllowNull()]$Actual,
        [Parameter(Mandatory = $true)][AllowNull()]$Expected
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
# 数据源已从揪咪改名为明迹（包名与导出文件名都变了），配置必须认新包名、也兼容旧包名。
Test-Assert -Name '配置：明迹包名优先' -Actual ($config.Settings.AppPackageNames[0]) -Expected 'com.libai4hao.mingji'
Test-Assert -Name '配置：导出通配含明迹' -Actual (@($config.Settings.ExportFilePatterns) -contains 'mingji-*.zip') -Expected $true
# 成对阈值归 settings.psd1 一处：脚本/报告/统计都不再各自写 20 / 0.9。
Test-Assert -Name '配置：成对阈值在配置里' -Actual ($config.Settings.PairMinRows -eq 20 -and $config.Settings.PairMinRatio -eq 0.9) -Expected $true
# 旧函数名保留别名，外部脚本不至于直接断。
Test-Assert -Name '兼容：Expand-JiumiExport 别名' -Actual ((Get-Alias -Name Expand-JiumiExport).Definition) -Expected 'Expand-ExportPackage'
Test-Assert -Name '兼容：Import-JiumiExport 别名' -Actual ((Get-Alias -Name Import-JiumiExport).Definition) -Expected 'Read-ExportPackage'

Write-Host ''
Write-Host '── 2. 时间解析 ───────────────────────────'
Test-Assert -Name 'ISO 带时区' -Actual (ConvertTo-TimeKey -Value '2026-12-14T21:45:12+08:00') -Expected '2026-12-14T21:45:12'
# 带偏移量的时间戳取日志里的墙上时钟，不转本机时区；否则非 +08:00 的机器 / CI 会整体偏一天。
Test-Assert -Name '非东八区偏移不转本机时区' -Actual (ConvertTo-LabDateTime '2026-12-14T10:00:00-05:00').ToString('yyyy-MM-ddTHH:mm:ss') -Expected '2026-12-14T10:00:00'
Test-Assert -Name '日期+时分' -Actual (ConvertTo-TimeKey -Value '2026-12-14 21:45') -Expected '2026-12-14T21:45:00'
Test-Assert -Name '只给时分' -Actual (ConvertTo-TimeKey -Value '21:45').Substring(11) -Expected '21:45:00'
Test-Assert -Name '单位数小时补零' -Actual (ConvertTo-TimeKey -Value '9:05' -Anchor ([datetime]'2026-12-14')).Substring(11) -Expected '09:05:00'

# 只写时分时按导出包日期补全，而不是"今天"——否则隔天再跑，窗口会落到错误的一天。
$fakeExport = [pscustomobject]@{ FirstTime = '2026-12-14T10:00:00+08:00'; LastTime = '2026-12-14T10:04:30+08:00' }
$win = Resolve-TimeWindow -Start '10:00' -End '10:02' -Export $fakeExport
Test-Assert -Name '时分按导出包日期补' -Actual $win.Start -Expected '2026-12-14T10:00:00'
Test-Assert -Name '时分结束点' -Actual $win.End -Expected '2026-12-14T10:02:00'

$nightExport = [pscustomobject]@{ FirstTime = '2026-12-14T23:40:00+08:00'; LastTime = '2026-12-15T00:20:00+08:00' }
$winNight = Resolve-TimeWindow -Start '23:50' -End '00:10' -Export $nightExport
Test-Assert -Name '跨零点窗口起点' -Actual $winNight.Start -Expected '2026-12-14T23:50:00'
Test-Assert -Name '跨零点窗口终点' -Actual $winNight.End -Expected '2026-12-15T00:10:00'

# 导出包跨到次日、窗口写在凌晨：先按开始日补，落空后自动挪到次日。
$lateExport = [pscustomobject]@{ FirstTime = '2026-12-14T21:00:00+08:00'; LastTime = '2026-12-15T03:00:00+08:00' }
$winLate = Resolve-TimeWindow -Start '01:00' -End '02:00' -Export $lateExport
Test-Assert -Name '凌晨窗口落到次日' -Actual $winLate.Start -Expected '2026-12-15T01:00:00'

# 只写日期的 -End 按"含当天整天"：右开边界推到次日 00:00。
$winDay = Resolve-TimeWindow -Start '2026-12-14' -End '2026-12-14' -Export $fakeExport
Test-Assert -Name '只写日期的 End 含当天' -Actual $winDay.End -Expected '2026-12-15T00:00:00'

Write-Host ''
Write-Host '── 3. 导出读取 ───────────────────────────'
$sample = Join-Path (Join-Path $root 'samples') 'mini-export'
$export = Read-ExportPackage -Path $sample -Config $config
Test-Assert -Name '目录导入不标记 Extracted' -Actual $export.Extracted -Expected $false
Test-Assert -Name 'calls 行数' -Actual $export.Calls.Count -Expected 20
Test-Assert -Name 'accesses 行数' -Actual $export.Accesses.Count -Expected 4
Test-Assert -Name 'connections 行数' -Actual $export.Connections.Count -Expected 2

$totalCalls = 0
foreach ($row in $export.Calls) { $totalCalls += [int]$row.count }
Test-Assert -Name '调用次数合计' -Actual $totalCalls -Expected 65

$range = Get-ObservationRange -Export $export
Test-Assert -Name '窗口分钟数' -Actual ([Math]::Round($range.Minutes, 1)) -Expected 4.5
Test-Assert -Name '监测覆盖分钟数' -Actual $range.CoveredMinutes -Expected 4

# 导出包文件名通配：明迹新包（mingji-*.zip）与旧版揪咪（jiumi-*.zip）都要认，别的 zip 不认。
$exportPatterns = @('mingji-*.zip', 'jiumi-*.zip')
Test-Assert -Name '导出文件名：明迹新包' -Actual (Test-ExportFileName -Name 'mingji-20261217-0912-all.zip' -Patterns $exportPatterns) -Expected $true
Test-Assert -Name '导出文件名：旧版揪咪包' -Actual (Test-ExportFileName -Name '/sdcard/我的文件/jiumi-20261214-2147-all.zip' -Patterns $exportPatterns) -Expected $true
Test-Assert -Name '导出文件名：无关 zip 不认' -Actual (Test-ExportFileName -Name 'backup-2026.zip' -Patterns $exportPatterns) -Expected $false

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
Test-Assert -Name '无代理时标签为空' -Actual ("$($mmRow.Proxied)") -Expected '0'

# proxied=1：责任按 package 记，attribution 是系统代打的标签，报告里要能看到。
$proxyExport = [pscustomobject]@{
    Directory     = '<fake>'
    Extracted     = $false
    FirstTime     = '2026-12-14T10:01:00+08:00'
    LastTime      = '2026-12-14T10:01:30+08:00'
    Calls         = @([pscustomobject]@{ time = '2026-12-14T10:01:00+08:00'; uid = '10350'; process = 'com.tencent.mm:push'; interface = 'IWifiManager'; method = 'getConnectionInfo'; count = 1; state = 'bg' })
    Accesses      = @([pscustomobject]@{ time = '2026-12-14T10:01:10+08:00'; uid = '10350'; package = 'com.tencent.mm'; op = 'android:fine_location'; count = 2; result = '0'; proxied = 'true'; attribution = 'com.android.systemui' })
    Connections   = @()
    Dns           = @()
    ProcessStarts = @()
    Sessions      = @()
    MonitorEvents = @()
}
$proxyRows = @(Get-ProcessAccessBreakdown -Export $proxyExport -Config $config)
Test-Assert -Name '代理访问次数' -Actual $proxyRows[0].Proxied -Expected 2
Test-Assert -Name '代理标签来源' -Actual $proxyRows[0].Attribution -Expected 'com.android.systemui'
$proxyReport = New-AnalysisReport -Export $proxyExport -Config $config
Test-Assert -Name '报告写出代理标签' -Actual ($proxyReport -like '*com.android.systemui（2 次 / 共 2 次代理）*') -Expected $true

Write-Host ''
Write-Host '── 5. 域名与拉起 ─────────────────────────'
$dns = @(Get-DnsBreakdown -Export $export)
Test-Assert -Name '域名条数' -Actual $dns.Count -Expected 3
Test-Assert -Name '域名榜首' -Actual $dns[0].Domain -Expected 'connectivitycheck.gstatic.com'
Test-Assert -Name '域名归属包名' -Actual (($dns | Where-Object { $_.Domain -eq 'rmonitor.qq.com' }).Package) -Expected 'com.tencent.mm'
$starts = @(Get-ProcessStartBreakdown -Export $export)
Test-Assert -Name '拉起榜首' -Actual $starts[0].Process -Expected 'com.tencent.mm:push'
Test-Assert -Name '拉起次数' -Actual $starts[0].Starts -Expected 2

$bytes = @(Get-ConnectionByteBreakdown -Export $export)
Test-Assert -Name '字节榜首应用' -Actual $bytes[0].Package -Expected 'com.tencent.mm'
Test-Assert -Name '上行字节合计' -Actual $bytes[0].Sent -Expected 8704
Test-Assert -Name '下行字节合计' -Actual $bytes[0].Received -Expected 4352
Test-Assert -Name '后台上行合计' -Actual $bytes[0].BackgroundSent -Expected 8704
Test-Assert -Name 'socket 合计' -Actual $bytes[0].Sockets -Expected 3

Write-Host ''
Write-Host '── 6. 轮询与配对 ─────────────────────────'
$polling = Get-PollingCandidates -Export $export -Config $config
Test-Assert -Name '轮询来源数' -Actual $polling.Count -Expected 4

$pairs = @(Get-PairedSources -Export $export -MinRows 3)
Test-Assert -Name '成对来源数' -Actual $pairs.Count -Expected 1
Test-Assert -Name '成对一致率' -Actual $pairs[0].MatchPct -Expected 100
Test-Assert -Name '阈值可收紧到无结果' -Actual @(Get-PairedSources -Export $export -MinRows 3 -MinMatchRatio 1.01).Count -Expected 0

Write-Host ''
Write-Host '── 7. A/B 对照 ───────────────────────────'
$ab = Compare-LabWindows -Export $export `
    -AStart '2026-12-14T10:00:00' -AEnd '2026-12-14T10:02:00' `
    -BStart '2026-12-14T10:02:00' -BEnd '2026-12-14T10:04:00' -Top 5
Test-Assert -Name 'A 窗口分钟数' -Actual $ab.Summary.MinutesA -Expected 2
Test-Assert -Name 'A 窗口总数' -Actual $ab.Summary.TotalA -Expected 26
Test-Assert -Name 'B 窗口总数' -Actual $ab.Summary.TotalB -Expected 26

$abAcc = Compare-LabWindows -Export $export -Layer accesses `
    -AStart '2026-12-14T10:00:00' -AEnd '2026-12-14T10:02:00' `
    -BStart '2026-12-14T10:02:00' -BEnd '2026-12-14T10:04:00' -Top 5
Test-Assert -Name '访问层 A 窗口总数' -Actual $abAcc.Summary.TotalA -Expected 2
Test-Assert -Name '访问层 B 窗口总数' -Actual $abAcc.Summary.TotalB -Expected 8
$abAccText = Format-AbReport -Result $abAcc -LabelA '改前' -LabelB '改后'
Test-Assert -Name '访问层报告表头用包名' -Actual ($abAccText -like '*| 包名 | op |*') -Expected $true
# 窗口实际落点必须写进报告：只给时分时更容易落错天，肉眼要能一眼发现。
Test-Assert -Name 'AB 报告写出窗口落点' -Actual ((Format-AbReport -Result $ab -LabelA '改前' -LabelB '改后') -like '*2026-12-14 10:00 → 2026-12-14 10:02*') -Expected $true

Write-Host ''
Write-Host '── 8. 窗口折算 ───────────────────────────'
$clipped = Select-ExportWindow -Export $export -Start '2026-12-14T10:00:00' -End '2026-12-14T10:02:00'
$clippedRange = Get-ObservationRange -Export $clipped
Test-Assert -Name '裁剪后覆盖分钟按比例' -Actual $clippedRange.CoveredMinutes -Expected 1.6
Test-Assert -Name '裁剪后中断数按比例' -Actual $clippedRange.Interruptions -Expected 0

Write-Host ''
Write-Host '── 9. 连接层 ─────────────────────────────'
$abConn = Compare-LabWindows -Export $export -Layer connections `
    -AStart '2026-12-14T10:00:00' -AEnd '2026-12-14T10:02:00' `
    -BStart '2026-12-14T10:02:00' -BEnd '2026-12-14T10:04:00' -Top 5
Test-Assert -Name '连接层 A 窗口 sockets' -Actual $abConn.Summary.TotalA -Expected 2
Test-Assert -Name '连接层 B 窗口 sockets' -Actual $abConn.Summary.TotalB -Expected 1
Test-Assert -Name '连接层报告表头用目标' -Actual ((Format-AbReport -Result $abConn -LabelA '改前' -LabelB '改后') -like '*| uid | 目标 |*') -Expected $true

Write-Host ''
Write-Host '── 10. 报告可选小节 ───────────────────────'
$full = New-AnalysisReport -Export $export -Config $config -Advise
Test-Assert -Name '监测启停小节' -Actual ($full -like '*监测启停*') -Expected $true
Test-Assert -Name '建议小节' -Actual ($full -like '*可动作性*') -Expected $true
$noAdvise = New-AnalysisReport -Export $export -Config $config
Test-Assert -Name '不加 -Advise 不出建议' -Actual ($noAdvise -like '*可动作性*') -Expected $false
Test-Assert -Name 'Advise 归并子进程后缀' -Actual ($full -like '*| com.tencent.mm |*') -Expected $true

# 已知行为特征按基名全量统计，不该因为 -TopN 变小而漏条目（可动作性小节同理）。
$tiny = New-AnalysisReport -Export $export -Config $config -TopN 1
Test-Assert -Name '已知行为特征不受 TopN 限制' -Actual ($tiny -like '*- **com.heytap.accessory**（*') -Expected $true

$pollCovered = @(Get-PollingCandidates -Export $export -Config $config -Basis covered)
Test-Assert -Name '按覆盖分钟算频率' -Actual ($pollCovered[0].PerMinute) -Expected 5
Test-Assert -Name '换口径后口径标注' -Actual ($full -like '*记录首尾跨度*') -Expected $true

Write-Host ''
Write-Host '── 11. 脚本层参数守卫 ─────────────────────'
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

# keyevent 一旦是自由文本，就等于把手机 shell 交给调用方：只允许编号或全大写名称。
$errKey = ''
try { & (Join-Path (Join-Path $root 'scripts') 'Invoke-UiTap.ps1') -Key '4; reboot' -ErrorAction Stop } catch { $errKey = "$($_.Exception.Message)" }
Test-Assert -Name 'Key 注入被拒' -Actual ($errKey -like '*只接受*') -Expected $true
Test-Assert -Name '远端参数单引号转义' -Actual (ConvertTo-RemoteArg "a b&c'd") -Expected "'a b&c'\''d'"

# 两窗口全零 = 窗口落错天，必须报错而不是给 0 → 0 的报告。
$errAbZero = ''
try {
    & $abScript -Export $sample -WindowAStart '2027-01-01T00:00:00' -WindowAEnd '2027-01-01T00:10:00' `
        -WindowBStart '2027-01-01T00:10:00' -WindowBEnd '2027-01-01T00:20:00' -ErrorAction Stop 6>$null | Out-Null
} catch { $errAbZero = "$($_.Exception.Message)" }
Test-Assert -Name '两窗口全零报错' -Actual ($errAbZero -like '*两个窗口都没有记录*') -Expected $true

$errEmpty = ''
try {
    & $analyzeScript -Export $sample -Start '2027-01-01T00:00:00' -End '2027-01-02T00:00:00' -ErrorAction Stop 6>$null | Out-Null
} catch { $errEmpty = "$($_.Exception.Message)" }
Test-Assert -Name '空窗口直接报错' -Actual ($errEmpty -like '*窗口内没有任何记录*') -Expected $true

# 回归：分析别人（Invoke-Export）解好的目录时，收尾不许删它，否则下一步 AbTest 找不到数据。
$keepDir = Join-Path ([System.IO.Path]::GetTempPath()) ('lab-keep-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $keepDir -Force | Out-Null
$keepZip = Join-Path $keepDir 'jiumi-keep.zip'
Compress-Archive -Path (Join-Path (Join-Path (Join-Path $root 'samples') 'mini-export') '*') -DestinationPath $keepZip -Force
$expanded = Expand-ExportPackage -Path $keepZip -Config $config
$zipExport = Read-ExportPackage -Path $keepZip -Config $config
Test-Assert -Name 'zip 导入标记 Extracted' -Actual $zipExport.Extracted -Expected $true
$keepReport = Join-Path $keepDir 'report.md'
& $analyzeScript -Export $expanded -Out $keepReport -ErrorAction Stop 6>$null | Out-Null
Test-Assert -Name '分析外部目录后不删除' -Actual (Test-Path -LiteralPath $expanded) -Expected $true
Test-Assert -Name '外部目录照样出报告' -Actual (Test-Path -LiteralPath $keepReport) -Expected $true
Remove-Item -LiteralPath $expanded -Recurse -Force -ErrorAction SilentlyContinue
if ($zipExport.Directory -ne $expanded) { Remove-Item -LiteralPath $zipExport.Directory -Recurse -Force -ErrorAction SilentlyContinue }
Remove-Item -LiteralPath $keepDir -Recurse -Force -ErrorAction SilentlyContinue

Write-Host ''
Write-Host '── 12. 坏包与解压提示 ─────────────────────'
$zipDir = Join-Path ([System.IO.Path]::GetTempPath()) ('lab-zip-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $zipDir -Force | Out-Null
$badZip = Join-Path $zipDir 'broken.zip'
$bytes = New-Object byte[] 2048
(New-Object System.Random 7).NextBytes($bytes)
[System.IO.File]::WriteAllBytes($badZip, $bytes)
$badMsg = ''
$workDirCountBefore = @(Get-ChildItem (Get-WorkDirectory -Config $config) -Directory -ErrorAction SilentlyContinue).Count
try { Expand-ExportPackage -Path $badZip -Config $config -ErrorAction Stop | Out-Null } catch { $badMsg = "$($_.Exception.Message)" }
$workDirCountAfter = @(Get-ChildItem (Get-WorkDirectory -Config $config) -Directory -ErrorAction SilentlyContinue).Count
Test-Assert -Name '坏包指向截断原因' -Actual ($badMsg -like '*缺了结尾*') -Expected $true
Test-Assert -Name '坏包不再一概断言截断' -Actual ($badMsg -like '*这不是包损坏导致的*') -Expected $false
Test-Assert -Name '坏包不留下空目录' -Actual ($workDirCountAfter -eq $workDirCountBefore) -Expected $true

$goodZip = Join-Path $zipDir 'good.zip'
Compress-Archive -Path (Join-Path (Join-Path (Join-Path $root 'samples') 'mini-export') '*') -DestinationPath $goodZip -Force
$goodDir = Expand-ExportPackage -Path $goodZip -Config $config
Test-Assert -Name '正常包解压成功' -Actual (Test-Path -LiteralPath (Join-Path (Join-Path $goodDir 'raw') 'calls.csv')) -Expected $true
$errWait = ''
try { & (Join-Path (Join-Path $root 'scripts') 'Invoke-Export.ps1') -WaitSeconds 1 -ErrorAction Stop } catch { $errWait = "$($_.Exception.Message)" }
Test-Assert -Name 'WaitSeconds 低于 2 被拒' -Actual ($errWait -like '*至少 2*') -Expected $true
Remove-Item -LiteralPath $zipDir -Recurse -Force -ErrorAction SilentlyContinue
if ($goodDir -and (Test-Path -LiteralPath $goodDir)) { Remove-Item -LiteralPath $goodDir -Recurse -Force -ErrorAction SilentlyContinue }

Write-Host ''
Write-Host '── 13. 表头校验 ──────────────────────────'
# 揪咪改表头（改列名/删列）时要在导入处报"哪张表缺哪列"，而不是 StrictMode 在统计深处抛找不到属性。
$missingColMsg = ''
try {
    Read-ExportPackage -Path $sample -Config $config | Out-Null
    # 直接构造一个缺列的对象走 Test-CsvColumns，不真去改样例文件。
    $fakeRow = [pscustomobject]@{ time = '2026-12-14T10:00:00+08:00'; op = 'android:camera'; uid = '1'; package = 'a' }
    Test-CsvColumns -Path 'accesses.csv' -Required @('count', 'result') -FirstRow $fakeRow -ErrorAction Stop
} catch { $missingColMsg = "$($_.Exception.Message)" }
Test-Assert -Name '缺列报错指明表与列' -Actual ($missingColMsg -like '*accesses.csv 缺少列 count, result*') -Expected $true
Test-Assert -Name '缺列报错提版本对照' -Actual ($missingColMsg -like '*版本对照*') -Expected $true
# 多出来的列无害：样例表头 + 一个假列也要能过。
$extraOk = ''
try {
    $extraRow = [pscustomobject]@{ time = 't'; op = 'o'; uid = '1'; package = 'p'; count = '1'; result = '0'; future_column = 'x' }
    Test-CsvColumns -Path 'accesses.csv' -Required @('count', 'result') -FirstRow $extraRow -ErrorAction Stop
    $extraOk = 'ok'
} catch { $extraOk = "$($_.Exception.Message)" }
Test-Assert -Name '多列不报错' -Actual $extraOk -Expected 'ok'
# 空表不校验（走各统计函数自己的判空）。
Test-Assert -Name '空行对象不校验' -Actual (Test-CsvColumns -Path 'x.csv' -Required @('a') -FirstRow $null) -Expected ''

# 防回归：Read-ExportPackage 的 schema 路径必须真实命中文件。
# 写错过层级时（raw/ 前缀丢掉）Test-Path 永远 False，校验静默全跳过——比没有校验更危险。
# 用 tamper 过表头的临时拷贝验证：缺列必须在导入处炸出来。两张表各自独立拷贝，
# 否则第一处 tamper 让 Import 先炸在 calls 上，sessions 的断言会被 calls 的报错误导。
$tamperRoot = Join-Path ([System.IO.Path]::GetTempPath()) ('lab-tamper-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $tamperRoot -Force | Out-Null
$callTamperDir = Join-Path $tamperRoot 'calls'
Copy-Item -Recurse $sample (Join-Path $callTamperDir 'pkg')
$callsCsv = Join-Path $callTamperDir 'pkg\raw\calls.csv'
(Get-Content -LiteralPath $callsCsv -Raw) -replace 'interface', 'interface_x' | Set-Content -LiteralPath $callsCsv -Encoding UTF8 -NoNewline
$tamperMsg = ''
try { Read-ExportPackage -Path (Join-Path $callTamperDir 'pkg') -Config $config -ErrorAction Stop | Out-Null } catch { $tamperMsg = "$($_.Exception.Message)" }
Test-Assert -Name '篡改 calls 表头在导入处被拦' -Actual ($tamperMsg -like '*raw/calls.csv 缺少列 interface*') -Expected $true
# sessions.csv 与 raw/ 同级，也要被同一条路径覆盖（../sessions.csv 写法会指向父目录，永远查无此文件）。
$sessTamperDir = Join-Path $tamperRoot 'sessions'
Copy-Item -Recurse $sample (Join-Path $sessTamperDir 'pkg')
$sessCsv = Join-Path $sessTamperDir 'pkg\sessions.csv'
(Get-Content -LiteralPath $sessCsv -Raw) -replace 'covered_minutes', 'covered_minutes_x' | Set-Content -LiteralPath $sessCsv -Encoding UTF8 -NoNewline
$tamperSessMsg = ''
try { Read-ExportPackage -Path (Join-Path $sessTamperDir 'pkg') -Config $config -ErrorAction Stop | Out-Null } catch { $tamperSessMsg = "$($_.Exception.Message)" }
Test-Assert -Name '篡改 sessions 表头在导入处被拦' -Actual ($tamperSessMsg -like '*sessions.csv 缺少列 covered_minutes*') -Expected $true
Remove-Item -LiteralPath $tamperRoot -Recurse -Force -ErrorAction SilentlyContinue

Write-Host ''
Write-Host '── 14. AppOps 文本解析 ───────────────────'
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
Write-Host '── 15. 设备侧解析（桩 adb）────────────────'
# device.ps1 的函数吃 adb 的文本输出，是纯解析。打桩假 Invoke-Adb 吐 fixture 行，
# ROM 输出格式变了会在 CI 上先炸，而不是到了真机才炸。fixture 抄自真机输出。
function New-AdbStub {
    <#
        假 Invoke-Adb：按子串匹配 adb 参数（'shell ' 之后的部分），命中就吐预置行。
        匹配前把 cmd 里的单引号剥掉——device.ps1 传参走 ConvertTo-RemoteArg，
        包名会带引号（'com.pkg.installed'），键里写不带引号的裸命令更省事。
        用 [regex]::Escape + -match 而不是 -like：键里有 [ ] 时 -like 会把它当字符类。
        SuppressMessage：$Responses 由返回的脚本块经 GetNewClosure 闭包捕获，分析器看不到；
        $AdbPath/$Serial 桩本身用不上，但参数名要和 Invoke-Adb 的调用形状对齐。
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'Responses 被内层脚本块闭包捕获；AdbPath/Serial 保持与 Invoke-Adb 调用形状一致')]
    param([Parameter(Mandatory = $true)][hashtable]$Responses)
    return {
        param($AdbPath, $Serial, $Arguments)
        $cmd = (($Arguments -join ' ') -replace "'", '')
        foreach ($key in $Responses.Keys) {
            if ($cmd -match [regex]::Escape("$key")) { return @($Responses[$key]) }
        }
        return @()
    }.GetNewClosure()
}

# dumpsys package：enabled=/stopped= 都在这行；包不存在时没有这行。
$savedInvokeAdb = ${function:Invoke-Adb}
${function:Invoke-Adb} = New-AdbStub @{
    'dumpsys package com.pkg.installed' = @(
        '    pkgFlags=[ SYSTEM HAS_CODE ]',
        '    User 0: ceDataInode=1234 installed=true hidden=false stopped=false enabled=3'
    )
    'dumpsys package com.pkg.stopped'   = @('    User 0: ceDataInode=1234 installed=true hidden=false stopped=true enabled=0')
    'dumpsys package com.pkg.missing'   = @("error: package 'com.pkg.missing' not installed")
    'am get-standby-bucket com.pkg.installed' = @('20')
    'am get-standby-bucket com.pkg.missing'   = @('Error: unknown package: com.pkg.missing')
    'cmd deviceidle whitelist'                = @('system,com.android.systemui,1000', 'user,com.tencent.mm,10350')
    'pm list packages -d'                     = @('package:com.heytap.accessory', 'package:com.oplus.dmp')
}
Test-Assert -Name '设备：enabled=3 → 用户停用' -Actual (Get-PackageState -Package 'com.pkg.installed' -AdbPath 'stub' -Serial 'x').Enabled -Expected '用户停用'
Test-Assert -Name '设备：stopped=false → 否' -Actual (Get-PackageState -Package 'com.pkg.installed' -AdbPath 'stub' -Serial 'x').Stopped -Expected $false
Test-Assert -Name '设备：stopped=true → 是' -Actual (Get-PackageState -Package 'com.pkg.stopped' -AdbPath 'stub' -Serial 'x').Stopped -Expected $true
$missing = Get-PackageState -Package 'com.pkg.missing' -AdbPath 'stub' -Serial 'x'
Test-Assert -Name '设备：无 User 0 行 → 未安装' -Actual $missing.Installed -Expected $false
Test-Assert -Name '设备：adb 报错 → 查询失败' -Actual $missing.Enabled -Expected '查询失败'
Test-Assert -Name '设备：待机分组 20 → 常用' -Actual (Get-StandbyBucket -Package 'com.pkg.installed' -AdbPath 'stub' -Serial 'x').Name -Expected '常用 WORKING_SET'
Test-Assert -Name '设备：未知包分组 → 查询失败' -Actual (Get-StandbyBucket -Package 'com.pkg.missing' -AdbPath 'stub' -Serial 'x').Name -Expected '查询失败'
Test-Assert -Name '设备：Doze 白名单整段匹配' -Actual (Test-DozeWhitelisted -Package 'com.tencent.mm' -AdbPath 'stub' -Serial 'x') -Expected $true
# com.tencent.mm 必须不命中 com.tencent.mm:push 这类前缀——白名单匹配靠逗号边界。
Test-Assert -Name '设备：白名单不误命中前缀' -Actual (Test-DozeWhitelisted -Package 'com.tencent' -AdbPath 'stub' -Serial 'x') -Expected $false
Test-Assert -Name '设备：停用包列表' -Actual ((Get-DisabledPackages -AdbPath 'stub' -Serial 'x') -join ',') -Expected 'com.heytap.accessory,com.oplus.dmp'

# 设备指纹：报告抬头要写「哪台设备、哪个系统、哪个数据源应用版本」。fixture 值抄自真机 getprop。
${function:Invoke-Adb} = New-AdbStub @{
    'getprop ro.product.brand'  = @('OnePlus')
    'getprop ro.product.model'  = @('PKG110')
    'getprop ro.build.version.release' = @('17')
    'getprop ro.build.version.oplusrom' = @('V17.0.0')
    'dumpsys package com.libai4hao.mingji' = @('    versionCode=41 minSdk=30 targetSdk=35', '    versionName=0.16.2')
    'dumpsys package com.ybblab.jiumi'  = @('Service not found')
}
$fp = Get-DeviceFingerprint -AdbPath 'stub' -Serial 'x'
Test-Assert -Name '设备指纹：机型' -Actual $fp.Device -Expected 'OnePlus PKG110 / Android 17 / V17.0.0'
Test-Assert -Name '设备指纹：明迹版本' -Actual $fp.AppVersion -Expected '0.16.2'
${function:Invoke-Adb} = $savedInvokeAdb

# 旧版揪咪（com.ybblab.jiumi）仍要能采到版本：新包名没装时回退旧包名。
${function:Invoke-Adb} = New-AdbStub @{
    'getprop ro.product.brand'  = @('OnePlus')
    'getprop ro.product.model'  = @('PKG110')
    'getprop ro.build.version.release' = @('17')
    'getprop ro.build.version.oplusrom' = @('V17.0.0')
    'dumpsys package com.libai4hao.mingji' = @('Service not found')
    'dumpsys package com.ybblab.jiumi'  = @('    versionCode=35 minSdk=30 targetSdk=35', '    versionName=0.15.6')
}
$fpLegacy = Get-DeviceFingerprint -AdbPath 'stub' -Serial 'x'
Test-Assert -Name '设备指纹：旧包名回退' -Actual $fpLegacy.AppVersion -Expected '0.15.6'
${function:Invoke-Adb} = $savedInvokeAdb

# marketname 为空时靠 brand+model 兜底；两个包名都没装时版本留空。
${function:Invoke-Adb} = New-AdbStub @{
    'getprop ro.product.brand'  = @('OnePlus')
    'getprop ro.product.model'  = @('PKG110')
    'getprop ro.build.version.release' = @('17')
    'getprop ro.build.version.oplusrom' = @('')
    'getprop ro.oplus.version'  = @('ColorOS V15.0.1')
    'dumpsys package com.libai4hao.mingji' = @('Service not found')
    'dumpsys package com.ybblab.jiumi'  = @('Service not found')
}
$fp2 = Get-DeviceFingerprint -AdbPath 'stub' -Serial 'x'
Test-Assert -Name '设备指纹：rom 回退 ro.oplus.version' -Actual $fp2.Device -Expected 'OnePlus PKG110 / Android 17 / ColorOS V15.0.1'
Test-Assert -Name '设备指纹：未装应用留空' -Actual $fp2.AppVersion -Expected ''
${function:Invoke-Adb} = $savedInvokeAdb

# 进程存活：ps -A 的 PID/NAME 两列；模式按字面匹配。
$savedInvokeAdb2 = ${function:Invoke-Adb}
${function:Invoke-Adb} = New-AdbStub @{
    'ps -A -o PID,NAME' = @('1234  com.android.systemui', '5678  com.tencent.mm:push', '9012  com.android.chrome')
}
$alive = @(Test-ProcessAlive -Pattern 'tencent.mm' -AdbPath 'stub' -Serial 'x')
Test-Assert -Name '设备：进程存活命中数' -Actual $alive.Count -Expected 1
Test-Assert -Name '设备：进程名与 pid' -Actual ($alive[0].Name + ' ' + $alive[0].Pid) -Expected 'com.tencent.mm:push 5678'
${function:Invoke-Adb} = $savedInvokeAdb2

# Get-SettingValue："null" 和空都返回 $null，否则原样返回文本。
$savedInvokeAdb3 = ${function:Invoke-Adb}
${function:Invoke-Adb} = New-AdbStub @{
    'settings get system show_network_speed' = @('0')
    'settings get global wifi_scan_always_enabled' = @('null')
    'settings get secure unset_key' = @('')
}
Test-Assert -Name '设备：设置值 0 原样返回' -Actual (Get-SettingValue -Namespace 'system' -Key 'show_network_speed' -AdbPath 'stub' -Serial 'x') -Expected '0'
Test-Assert -Name '设备：null → $null' -Actual (Get-SettingValue -Namespace 'global' -Key 'wifi_scan_always_enabled' -AdbPath 'stub' -Serial 'x') -Expected $null
Test-Assert -Name '设备：空输出 → $null' -Actual (Get-SettingValue -Namespace 'secure' -Key 'unset_key' -AdbPath 'stub' -Serial 'x') -Expected $null
${function:Invoke-Adb} = $savedInvokeAdb3

Write-Host ''
Write-Host '── 16. 报告渲染 ──────────────────────────'
$report = New-AnalysisReport -Export $export -Config $config
$hasSections = @('调用量 Top 进程', '权限访问', '稳态轮询榜', '成对取样') | Where-Object { $report -like ("*" + $_ + "*") }
Test-Assert -Name '报告小节数' -Actual @($hasSections).Count -Expected 4
Test-Assert -Name '报告含网络字节小节' -Actual ($report -like '*网络连接（按字节*') -Expected $true
Test-Assert -Name '报告字节数可读化' -Actual ($report -like '*8.5 KB*') -Expected $true
Test-Assert -Name '重点关注命中 Wi-Fi 查询' -Actual ($report -like '*Wi-Fi 状态查询*') -Expected $true
Test-Assert -Name '重点关注命中进程枚举' -Actual ($report -like '*运行中进程枚举*') -Expected $true

# 报告 golden：样例包的完整报告（-Advise -ExtraBy state）必须与基线逐字节一致。
# 有意改报告文案时，确认差异只有预期的那几行，再更新 tests/fixtures/report-golden.md。
$goldenPath = Join-Path (Join-Path $root 'tests\fixtures') 'report-golden.md'
$goldenExpected = [System.IO.File]::ReadAllText($goldenPath)
$goldenActual = (New-AnalysisReport -Export $export -Config $config -Advise -ExtraBy @('state')).Replace($export.Directory, '{{EXPORT_DIR}}')
Test-Assert -Name '报告 golden 逐字节一致' -Actual ($goldenActual -ceq $goldenExpected) -Expected $true

Write-Host ''
$total = $script:Passed + $script:Failed
if ($script:Failed -eq 0) {
    Write-Host ("全部通过：" + $script:Passed + " / " + $total) -ForegroundColor Green
    exit 0
} else {
    Write-Host ("失败：" + $script:Failed + " / " + $total) -ForegroundColor Red
    exit 1
}