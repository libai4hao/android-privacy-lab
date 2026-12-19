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

# 共享 uid（sharedUserid）：同一 uid 在 accesses 里对应多个包时，域名/连接归属要标注「（uid 共用）」，
# 不能再把记录悄悄挂到第一个出现的包头上。
$sharedExport = [pscustomobject]@{
    Accesses    = @(
        [pscustomobject]@{ uid = '1000'; package = 'com.android.systemui' }
        [pscustomobject]@{ uid = '1000'; package = 'com.android.phone' }
        [pscustomobject]@{ uid = '1000'; package = 'com.android.systemui' }
        [pscustomobject]@{ uid = '10350'; package = 'com.tencent.mm' }
    )
    Dns         = @(
        [pscustomobject]@{ uid = '1000'; domain = 'shared.example.com'; lookups = '2' }
        [pscustomobject]@{ uid = '10350'; domain = 'solo.example.com'; lookups = '1' }
    )
    Connections = @(
        [pscustomobject]@{ uid = '1000'; protocol = 'tcp'; address = '1.2.3.4'; port = '443'; sockets = '1'; sent_bytes = '10'; received_bytes = '20'; sent_in_background_bytes = '5' }
        [pscustomobject]@{ uid = '10350'; protocol = 'tcp'; address = '5.6.7.8'; port = '443'; sockets = '1'; sent_bytes = '30'; received_bytes = '40'; sent_in_background_bytes = '0' }
    )
}
$sharedDns = @(Get-DnsBreakdown -Export $sharedExport)
Test-Assert -Name '域名：共用 uid 标注' -Actual (($sharedDns | Where-Object { $_.Domain -eq 'shared.example.com' }).Package) -Expected 'com.android.systemui（uid 共用）'
Test-Assert -Name '域名：独占 uid 不标注' -Actual (($sharedDns | Where-Object { $_.Domain -eq 'solo.example.com' }).Package) -Expected 'com.tencent.mm'
$sharedBytes = @(Get-ConnectionByteBreakdown -Export $sharedExport)
Test-Assert -Name '连接：共用 uid 标注' -Actual (($sharedBytes | Where-Object { $_.Uid -eq '1000' }).Package) -Expected 'com.android.systemui（uid 共用）'
Test-Assert -Name '连接：独占 uid 不标注' -Actual (($sharedBytes | Where-Object { $_.Uid -eq '10350' }).Package) -Expected 'com.tencent.mm'
