#Requires -Version 5.1
# 自检用例：域名、进程拉起、连接字节
# 由 tests/SelfTest.ps1 按文件名顺序加载；调试时可用 .\tests\SelfTest.ps1 -Filter 05 只跑这一组。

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
