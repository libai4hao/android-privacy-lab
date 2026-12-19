#Requires -Version 5.1
# 自检用例：时间解析与窗口落点
# 由 tests/SelfTest.ps1 按文件名顺序加载；调试时可用 .\tests\SelfTest.ps1 -Filter 02 只跑这一组。

Test-Assert -Name 'ISO 带时区' -Actual (ConvertTo-TimeKey -Value '2026-12-14T21:45:12+08:00') -Expected '2026-12-14T21:45:12'
# 带偏移量的时间戳取日志里的墙上时钟，不转本机时区；否则非 +08:00 的机器 / CI 会整体偏一天。
Test-Assert -Name '非东八区偏移不转本机时区' -Actual (ConvertTo-LabDateTime '2026-12-14T10:00:00-05:00').ToString('yyyy-MM-ddTHH:mm:ss') -Expected '2026-12-14T10:00:00'
Test-Assert -Name '日期+时分' -Actual (ConvertTo-TimeKey -Value '2026-12-14 21:45') -Expected '2026-12-14T21:45:00'
Test-Assert -Name '只给时分' -Actual (ConvertTo-TimeKey -Value '21:45').Substring(11) -Expected '21:45:00'
Test-Assert -Name '单位数小时补零' -Actual (ConvertTo-TimeKey -Value '9:05' -Anchor ([datetime]'2026-12-14')).Substring(11) -Expected '09:05:00'

# 只写时分时按导出包日期补全，而不是"今天"——否则隔天再跑，窗口会落到错误的一天。
$fakeExport = [pscustomobject]@{ FirstTime = '2026-12-14T10:00:00+08:00'; LastTime = '2026-12-14T10:04:30+08:00' }
$win = Resolve-TimeWindow -Start '10:00' -End '10:02' -Export $fakeExport
Test-Assert -Name '时分按导出包日期补' -Actual $win.Start -Expected '2026-12-14T10:00:00'
Test-Assert -Name '时分结束点' -Actual $win.End -Expected '2026-12-14T10:02:00'

$nightExport = [pscustomobject]@{ FirstTime = '2026-12-14T23:40:00+08:00'; LastTime = '2026-12-15T00:20:00+08:00' }
$winNight = Resolve-TimeWindow -Start '23:50' -End '00:10' -Export $nightExport
Test-Assert -Name '跨零点窗口起点' -Actual $winNight.Start -Expected '2026-12-14T23:50:00'
Test-Assert -Name '跨零点窗口终点' -Actual $winNight.End -Expected '2026-12-15T00:10:00'

# 结束回退用给结束时间加天（而不是给 Anchor 加天）：完整日期时间的 End 写错日期、严格早于 Start 时也能落到次日。
$winExplicitNight = Resolve-TimeWindow -Start '2026-12-14 23:50' -End '2026-12-14 00:10' -Export $nightExport
Test-Assert -Name '完整时间跨零点终点补次日' -Actual $winExplicitNight.End -Expected '2026-12-15T00:10:00'

# 导出包跨到次日、窗口写在凌晨：先按开始日补，落空后自动挪到次日。
$lateExport = [pscustomobject]@{ FirstTime = '2026-12-14T21:00:00+08:00'; LastTime = '2026-12-15T03:00:00+08:00' }
$winLate = Resolve-TimeWindow -Start '01:00' -End '02:00' -Export $lateExport
Test-Assert -Name '凌晨窗口落到次日' -Actual $winLate.Start -Expected '2026-12-15T01:00:00'

# 只写日期的 -End 按"含当天整天"：右开边界推到次日 00:00。
$winDay = Resolve-TimeWindow -Start '2026-12-14' -End '2026-12-14' -Export $fakeExport
Test-Assert -Name '只写日期的 End 含当天' -Actual $winDay.End -Expected '2026-12-15T00:00:00'
