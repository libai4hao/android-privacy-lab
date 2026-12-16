#Requires -Version 5.1
# 自检用例：AppOps 文本解析
# 由 tests/SelfTest.ps1 按文件名顺序加载；调试时可用 .\tests\SelfTest.ps1 -Filter 13 只跑这一组。

$appops = ConvertFrom-AppOpsText -Lines @(
    'FINE_LOCATION: foreground',
    'READ_VO2_MAX: ignore',
    'Uid mode: COARSE_LOCATION: foreground',
    'FINE_LOCATION: allow; time=+5d4h2m35s623ms ago; rejectTime=+101d3h47m52s475ms ago',
    '',
    'No operations.'
)
Test-Assert -Name 'AppOps 解析条数' -Actual $appops.Count -Expected 3
Test-Assert -Name 'AppOps 取生效模式' -Actual $appops['FINE_LOCATION'].Mode -Expected 'foreground'
Test-Assert -Name 'AppOps 第二行补时间' -Actual $appops['FINE_LOCATION'].LastUse -Expected '+5d4h2m35s623ms ago'
Test-Assert -Name 'AppOps 带数字的 op 名' -Actual $appops['READ_VO2_MAX'].Mode -Expected 'ignore'
Test-Assert -Name 'AppOps uid 级覆盖' -Actual $appops['Uid mode/COARSE_LOCATION'].Mode -Expected 'foreground'
