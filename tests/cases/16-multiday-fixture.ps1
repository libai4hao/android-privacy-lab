#Requires -Version 5.1
# 自检用例：多天样例包（跨零点 / 监测断档 / 成对来源 / monitor_events）

$multiSample = Join-Path (Join-Path $root 'samples') 'multi-day-export'
$multi = Read-ExportPackage -Path $multiSample -Config $config
Test-Assert -Name '多天包：calls 行数' -Actual $multi.Calls.Count -Expected 17
$multiCalls = 0
foreach ($row in $multi.Calls) { $multiCalls += [int]$row.count }
Test-Assert -Name '多天包：调用次数合计' -Actual $multiCalls -Expected 110
Test-Assert -Name '多天包：首条时间' -Actual $multi.FirstTime -Expected '2026-12-13T22:00:00+08:00'
Test-Assert -Name '多天包：末条时间' -Actual $multi.LastTime -Expected '2026-12-15T00:05:00+08:00'

$multiRange = Get-ObservationRange -Export $multi
Test-Assert -Name '多天包：跨度 26 小时 05 分' -Actual ([Math]::Round($multiRange.Minutes, 1)) -Expected 1565
Test-Assert -Name '多天包：监测覆盖合计' -Actual $multiRange.CoveredMinutes -Expected 259
Test-Assert -Name '多天包：会话数' -Actual $multiRange.SessionCount -Expected 2
Test-Assert -Name '多天包：中断数' -Actual $multiRange.Interruptions -Expected 2

# monitor_events 非空：报告里要出现「监测启停」小节，并写出会话与中断数。
Test-Assert -Name '多天包：monitor_events 行数' -Actual @($multi.MonitorEvents).Count -Expected 5
$multiReport = New-AnalysisReport -Export $multi -Config $config -Advise
Test-Assert -Name '多天包：报告写出监测启停' -Actual ($multiReport -like '*监测启停*') -Expected $true
Test-Assert -Name '多天包：报告写出会话与中断' -Actual ($multiReport -like '*2 个会话 / 2 次中断*') -Expected $true

# 成对来源：同一接口同 6 个时间戳。默认阈值（20 行）不进榜，放宽到 5 行才命中。
$multiPairs = @(Get-PairedSources -Export $multi -MinRows 5 -Config $config)
Test-Assert -Name '多天包：成对来源数' -Actual $multiPairs.Count -Expected 1
Test-Assert -Name '多天包：成对一致率' -Actual $multiPairs[0].MatchPct -Expected 100
Test-Assert -Name '多天包：成对比对行数' -Actual $multiPairs[0].Rows -Expected 6
Test-Assert -Name '多天包：成对方法名' -Actual $multiPairs[0].Method -Expected 'IActivityManager|getRunningAppProcesses'
# A/B 命名按进程名排序固定：Hashtable 枚举顺序随进程随机化，不排序时两列会跨次运行互换。
Test-Assert -Name '多天包：成对 A/B 按名称固定' -Actual ($multiPairs[0].ProcessA + '|' + $multiPairs[0].ProcessB) -Expected 'com.demo.dual:a|com.demo.dual:b'
# 中断原因并列时按原因名升序补次序：launch(2) → alarm(1) → doze(1) → screen_off(1)。
Test-Assert -Name '多天包：中断原因并列按名称排序' -Actual (
    ($multiReport.IndexOf('| launch |') -ge 0) -and
    ($multiReport.IndexOf('| launch |') -lt $multiReport.IndexOf('| alarm |')) -and
    ($multiReport.IndexOf('| alarm |') -lt $multiReport.IndexOf('| doze |')) -and
    ($multiReport.IndexOf('| doze |') -lt $multiReport.IndexOf('| screen_off |'))
) -Expected $true
$multiReportAgain = New-AnalysisReport -Export $multi -Config $config -Advise
Test-Assert -Name '多天包：同数据两次渲染逐字节一致' -Actual ($multiReport -ceq $multiReportAgain) -Expected $true
Test-Assert -Name '多天包：默认阈值不列成对' -Actual ($multiReport -like '*成对取样（*') -Expected $false
$multiReportPairs = New-AnalysisReport -Export $multi -Config $config -PairMinRows 5
Test-Assert -Name '多天包：放宽阈值后报告列成对' -Actual ($multiReportPairs -like '*成对取样（*') -Expected $true

# 跨零点窗口裁剪：只看 00:00–00:10，应只命中 1 行调用，会话按一半折算。
$multiClip = Select-ExportWindow -Export $multi -Start '2026-12-15T00:00:00' -End '2026-12-15T00:10:00'
Test-Assert -Name '多天包：跨零点窗口内 calls 行数' -Actual $multiClip.Calls.Count -Expected 1
$clipRange = Get-ObservationRange -Export $multiClip
Test-Assert -Name '多天包：裁剪后覆盖分钟折半' -Actual $clipRange.CoveredMinutes -Expected 10
Test-Assert -Name '多天包：裁剪后只剩一个会话' -Actual $clipRange.SessionCount -Expected 1

# 进程×权限与字节/域名归属：多天包里两张表各自都能对上。
$multiAccess = @(Get-ProcessAccessBreakdown -Export $multi -Config $config)
Test-Assert -Name '多天包：进程×权限行数' -Actual $multiAccess.Count -Expected 2
$multiBytes = @(Get-ConnectionByteBreakdown -Export $multi)
Test-Assert -Name '多天包：字节榜首应用' -Actual $multiBytes[0].Package -Expected 'com.demo.dual'
Test-Assert -Name '多天包：字节榜首上行' -Actual $multiBytes[0].Sent -Expected 2048
$multiDns = @(Get-DnsBreakdown -Export $multi)
Test-Assert -Name '多天包：域名榜首' -Actual $multiDns[0].Domain -Expected 'poll.example.com'
Test-Assert -Name '多天包：域名查询次数' -Actual $multiDns[0].Lookups -Expected 4

# 样本太稀（轮询阈值 1 次/分）：按跨度与按覆盖分钟都不该进轮询榜。
Test-Assert -Name '多天包：跨度口径不进轮询榜' -Actual @(Get-PollingCandidates -Export $multi -Config $config -Basis 'span').Count -Expected 0
Test-Assert -Name '多天包：覆盖口径不进轮询榜' -Actual @(Get-PollingCandidates -Export $multi -Config $config -Basis 'covered').Count -Expected 0