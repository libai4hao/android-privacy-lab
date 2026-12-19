#Requires -Version 5.1
# 自检用例：轮询榜与成对识别
# 由 tests/SelfTest.ps1 按文件名顺序加载；调试时可用 .\tests\SelfTest.ps1 -Filter 06 只跑这一组。

$polling = Get-PollingCandidates -Export $export -Config $config
Test-Assert -Name '轮询来源数' -Actual $polling.Count -Expected 4

$pairs = @(Get-PairedSources -Export $export -MinRows 3)
Test-Assert -Name '成对来源数' -Actual $pairs.Count -Expected 1
Test-Assert -Name '成对一致率' -Actual $pairs[0].MatchPct -Expected 100
Test-Assert -Name '阈值可收紧到无结果' -Actual @(Get-PairedSources -Export $export -MinRows 3 -MinMatchRatio 1.01).Count -Expected 0

# Get-Median 边界：空 / 单元素 / 双元素 / 奇数个。单元素在 StrictMode 2.0 下曾因管道拆成标量而抛 PropertyNotFound（整份报告出不来）。
Test-Assert -Name '中位数：空数组' -Actual (Get-Median -Values @()) -Expected 0
Test-Assert -Name '中位数：单元素' -Actual (Get-Median -Values @(240)) -Expected 240
Test-Assert -Name '中位数：双元素' -Actual (Get-Median -Values @(10, 20)) -Expected 15
Test-Assert -Name '中位数：奇数个' -Actual (Get-Median -Values @(10, 30, 20)) -Expected 20

# 轮询来源恰好两行（差值为 1 个）时报告必须能出，且 4.25 次/分按 AwayFromZero 写成 4.3（不是随版本变化的 4.2）。
$twoRowExport = [pscustomobject]@{
    Directory = '<test>'; Extracted = $false
    FirstTime = '2026-12-14T10:00:00+08:00'; LastTime = '2026-12-14T10:04:00+08:00'
    Calls = @(
        [pscustomobject]@{ time = '2026-12-14T10:00:00+08:00'; uid = '1'; process = 'com.x.app'; interface = 'IX'; method = 'm'; count = 4; state = 'bg' }
        [pscustomobject]@{ time = '2026-12-14T10:04:00+08:00'; uid = '1'; process = 'com.x.app'; interface = 'IX'; method = 'm'; count = 13; state = 'bg' }
    )
    Accesses = @(); Connections = @(); Dns = @(); ProcessStarts = @(); Sessions = @(); MonitorEvents = @()
}
$twoRowReport = New-AnalysisReport -Export $twoRowExport -Config $config
Test-Assert -Name '两行轮询来源出报告且频率中点往远离零舍入' -Actual ($twoRowReport -like '*| com.x.app | IX.m | 4.3 次/分 | 240.0 s | 100 % |*') -Expected $true
