#Requires -Version 5.1
# 自检用例：报告渲染与 golden 基线
# 由 tests/SelfTest.ps1 按文件名顺序加载；调试时可用 .\tests\SelfTest.ps1 -Filter 15 只跑这一组。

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
