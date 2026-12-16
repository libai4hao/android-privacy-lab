#Requires -Version 5.1
# 自检用例：轮询榜与成对识别
# 由 tests/SelfTest.ps1 按文件名顺序加载；调试时可用 .\tests\SelfTest.ps1 -Filter 06 只跑这一组。

$polling = Get-PollingCandidates -Export $export -Config $config
Test-Assert -Name '轮询来源数' -Actual $polling.Count -Expected 4

$pairs = @(Get-PairedSources -Export $export -MinRows 3)
Test-Assert -Name '成对来源数' -Actual $pairs.Count -Expected 1
Test-Assert -Name '成对一致率' -Actual $pairs[0].MatchPct -Expected 100
Test-Assert -Name '阈值可收紧到无结果' -Actual @(Get-PairedSources -Export $export -MinRows 3 -MinMatchRatio 1.01).Count -Expected 0
