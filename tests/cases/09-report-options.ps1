#Requires -Version 5.1
# 自检用例：报告可选小节（-Advise / -TopN / -RateBasis）
# 由 tests/SelfTest.ps1 按文件名顺序加载；调试时可用 .\tests\SelfTest.ps1 -Filter 09 只跑这一组。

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
