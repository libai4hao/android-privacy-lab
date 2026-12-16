#Requires -Version 5.1
# 自检用例：导出包读取、合计与文件名通配
# 由 tests/SelfTest.ps1 按文件名顺序加载；调试时可用 .\tests\SelfTest.ps1 -Filter 03 只跑这一组。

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
