#Requires -Version 5.1
# 自检用例：窗口裁剪与覆盖分钟折算
# 由 tests/SelfTest.ps1 按文件名顺序加载；调试时可用 .\tests\SelfTest.ps1 -Filter 08 只跑这一组。

$clipped = Select-ExportWindow -Export $export -Start '2026-12-14T10:00:00' -End '2026-12-14T10:02:00'
$clippedRange = Get-ObservationRange -Export $clipped
Test-Assert -Name '裁剪后覆盖分钟按比例' -Actual $clippedRange.CoveredMinutes -Expected 1.6
Test-Assert -Name '裁剪后中断数按比例' -Actual $clippedRange.Interruptions -Expected 0
