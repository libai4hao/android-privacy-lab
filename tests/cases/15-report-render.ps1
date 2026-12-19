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

# 格式化与区域设置/版本无关：中点往远离零舍入、千分位与小数点不随当前文化变。
Test-Assert -Name 'Format-Rate 中点往远离零舍入' -Actual (Format-Rate 4.25) -Expected '4.3'
Test-Assert -Name 'Format-Number 千分位' -Actual (Format-Number 12345) -Expected '12,345'
$oldCulture = [System.Globalization.CultureInfo]::CurrentCulture
try {
    [System.Globalization.CultureInfo]::CurrentCulture = [System.Globalization.CultureInfo]'de-DE'
    Test-Assert -Name '数字格式化不随区域设置变化' -Actual ((Format-Rate 4.5) + '|' + (Format-Number 12345) + '|' + (Format-Plain 30.8)) -Expected '4.5|12,345|30.8'
} finally {
    [System.Globalization.CultureInfo]::CurrentCulture = $oldCulture
}

# 数据不支持的小节不输出、不占编号（README 承诺）。
$onlyAccess = [pscustomobject]@{
    Directory = '<test>'; Extracted = $false
    FirstTime = '2026-12-14T10:00:00+08:00'; LastTime = '2026-12-14T10:01:00+08:00'
    Calls = @(); Connections = @(); Dns = @(); ProcessStarts = @(); Sessions = @(); MonitorEvents = @()
    Accesses = @([pscustomobject]@{ time = '2026-12-14T10:00:10+08:00'; uid = '1'; package = 'com.test'; op = 'android:camera'; count = '1'; result = '0'; proxied = 'false'; attribution = '' })
}
$onlyAccessReport = New-AnalysisReport -Export $onlyAccess -Config $config
Test-Assert -Name '无调用数据时不输出空 Top 进程表' -Actual ($onlyAccessReport -like '*调用量 Top 进程*') -Expected $false
Test-Assert -Name '空调用时权限小节仍编号为 1' -Actual ($onlyAccessReport -like '*## 1. 权限访问（按 op 类别）*') -Expected $true

# -RateBasis covered 但无 sessions.csv（覆盖分钟 0）会退回跨度：脚注必须按实际生效的分母写，不能写「监测覆盖分钟」。
$onlyAccessCovered = New-AnalysisReport -Export $onlyAccess -Config $config -RateBasis covered
Test-Assert -Name 'covered 无会话时脚注按实际跨度写' -Actual (($onlyAccessCovered -like '*频率 = 调用次数 ÷ 记录首尾跨度*') -and ($onlyAccessCovered -notlike '*÷ 监测覆盖分钟*')) -Expected $true
