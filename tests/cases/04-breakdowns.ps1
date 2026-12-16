#Requires -Version 5.1
# 自检用例：调用 / 访问 / 进程×权限 归属统计与代理标签
# 由 tests/SelfTest.ps1 按文件名顺序加载；调试时可用 .\tests\SelfTest.ps1 -Filter 04 只跑这一组。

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
