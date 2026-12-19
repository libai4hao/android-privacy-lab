#Requires -Version 5.1
# 自检用例：设备侧解析（桩 adb）
# 由 tests/SelfTest.ps1 按文件名顺序加载；调试时可用 .\tests\SelfTest.ps1 -Filter 14 只跑这一组。

# device.ps1 的函数吃 adb 的文本输出，是纯解析。打桩假 Invoke-Adb 吐 fixture 行，
# ROM 输出格式变了会在 CI 上先炸，而不是到了真机才炸。fixture 抄自真机输出。

# dumpsys package：enabled=/stopped= 都在这行；包不存在时没有这行。
$savedInvokeAdb = ${function:Invoke-Adb}
${function:Invoke-Adb} = New-AdbStub @{
    'dumpsys package com.pkg.installed' = @(
        '    pkgFlags=[ SYSTEM HAS_CODE ]',
        '    User 0: ceDataInode=1234 installed=true hidden=false stopped=false enabled=3'
    )
    'dumpsys package com.pkg.stopped'   = @('    User 0: ceDataInode=1234 installed=true hidden=false stopped=true enabled=0')
    'dumpsys package com.pkg.missing'   = @("error: package 'com.pkg.missing' not installed")
    'am get-standby-bucket com.pkg.installed' = @('20')
    'am get-standby-bucket com.pkg.missing'   = @('Error: unknown package: com.pkg.missing')
    'cmd deviceidle whitelist'                = @('system,com.android.systemui,1000', 'user,com.tencent.mm,10350')
    'pm list packages -d'                     = @('package:com.heytap.accessory', 'package:com.oplus.dmp')
}
Test-Assert -Name '设备：enabled=3 → 用户停用' -Actual (Get-PackageState -Package 'com.pkg.installed' -AdbPath 'stub' -Serial 'x').Enabled -Expected '用户停用'
Test-Assert -Name '设备：stopped=false → 否' -Actual (Get-PackageState -Package 'com.pkg.installed' -AdbPath 'stub' -Serial 'x').Stopped -Expected $false
Test-Assert -Name '设备：stopped=true → 是' -Actual (Get-PackageState -Package 'com.pkg.stopped' -AdbPath 'stub' -Serial 'x').Stopped -Expected $true
$missing = Get-PackageState -Package 'com.pkg.missing' -AdbPath 'stub' -Serial 'x'
Test-Assert -Name '设备：无 User 0 行 → 未安装' -Actual $missing.Installed -Expected $false
Test-Assert -Name '设备：adb 报错 → 查询失败' -Actual $missing.Enabled -Expected '查询失败'
Test-Assert -Name '设备：待机分组 20 → 常用' -Actual (Get-StandbyBucket -Package 'com.pkg.installed' -AdbPath 'stub' -Serial 'x').Name -Expected '常用 WORKING_SET'
Test-Assert -Name '设备：未知包分组 → 查询失败' -Actual (Get-StandbyBucket -Package 'com.pkg.missing' -AdbPath 'stub' -Serial 'x').Name -Expected '查询失败'
Test-Assert -Name '设备：Doze 白名单整段匹配' -Actual (Test-DozeWhitelisted -Package 'com.tencent.mm' -AdbPath 'stub' -Serial 'x') -Expected $true
# com.tencent.mm 必须不命中 com.tencent.mm:push 这类前缀——白名单匹配靠逗号边界。
Test-Assert -Name '设备：白名单不误命中前缀' -Actual (Test-DozeWhitelisted -Package 'com.tencent' -AdbPath 'stub' -Serial 'x') -Expected $false
Test-Assert -Name '设备：停用包列表' -Actual ((Get-DisabledPackages -AdbPath 'stub' -Serial 'x') -join ',') -Expected 'com.heytap.accessory,com.oplus.dmp'

# 设备指纹：报告抬头要写「哪台设备、哪个系统、哪个数据源应用版本」。fixture 值抄自真机 getprop。
${function:Invoke-Adb} = New-AdbStub @{
    'getprop ro.product.brand'  = @('OnePlus')
    'getprop ro.product.model'  = @('PKG110')
    'getprop ro.build.version.release' = @('17')
    'getprop ro.build.version.oplusrom' = @('V17.0.0')
    'dumpsys package com.libai4hao.mingji' = @('    versionCode=41 minSdk=30 targetSdk=35', '    versionName=0.16.2')
    'dumpsys package com.ybblab.jiumi'  = @('Service not found')
}
$fp = Get-DeviceFingerprint -AdbPath 'stub' -Serial 'x'
Test-Assert -Name '设备指纹：机型' -Actual $fp.Device -Expected 'OnePlus PKG110 / Android 17 / V17.0.0'
Test-Assert -Name '设备指纹：明迹版本' -Actual $fp.AppVersion -Expected '0.16.2'
${function:Invoke-Adb} = $savedInvokeAdb

# 旧版揪咪（com.ybblab.jiumi）仍要能采到版本：新包名没装时回退旧包名。
${function:Invoke-Adb} = New-AdbStub @{
    'getprop ro.product.brand'  = @('OnePlus')
    'getprop ro.product.model'  = @('PKG110')
    'getprop ro.build.version.release' = @('17')
    'getprop ro.build.version.oplusrom' = @('V17.0.0')
    'dumpsys package com.libai4hao.mingji' = @('Service not found')
    'dumpsys package com.ybblab.jiumi'  = @('    versionCode=35 minSdk=30 targetSdk=35', '    versionName=0.15.6')
}
$fpLegacy = Get-DeviceFingerprint -AdbPath 'stub' -Serial 'x'
Test-Assert -Name '设备指纹：旧包名回退' -Actual $fpLegacy.AppVersion -Expected '0.15.6'
${function:Invoke-Adb} = $savedInvokeAdb

# 设备名由 brand + model 拼出（不查 marketname）；两个包名都没装时版本留空。
${function:Invoke-Adb} = New-AdbStub @{
    'getprop ro.product.brand'  = @('OnePlus')
    'getprop ro.product.model'  = @('PKG110')
    'getprop ro.build.version.release' = @('17')
    'getprop ro.build.version.oplusrom' = @('')
    'getprop ro.oplus.version'  = @('ColorOS V15.0.1')
    'dumpsys package com.libai4hao.mingji' = @('Service not found')
    'dumpsys package com.ybblab.jiumi'  = @('Service not found')
}
$fp2 = Get-DeviceFingerprint -AdbPath 'stub' -Serial 'x'
Test-Assert -Name '设备指纹：rom 回退 ro.oplus.version' -Actual $fp2.Device -Expected 'OnePlus PKG110 / Android 17 / ColorOS V15.0.1'
Test-Assert -Name '设备指纹：未装应用留空' -Actual $fp2.AppVersion -Expected ''
${function:Invoke-Adb} = $savedInvokeAdb

# 进程存活：ps -A 的 PID/NAME 两列；模式按字面匹配。
$savedInvokeAdb2 = ${function:Invoke-Adb}
${function:Invoke-Adb} = New-AdbStub @{
    'ps -A -o PID,NAME' = @('1234  com.android.systemui', '5678  com.tencent.mm:push', '9012  com.android.chrome')
}
$alive = @(Test-ProcessAlive -Pattern 'tencent.mm' -AdbPath 'stub' -Serial 'x')
Test-Assert -Name '设备：进程存活命中数' -Actual $alive.Count -Expected 1
Test-Assert -Name '设备：进程名与 pid' -Actual ($alive[0].Name + ' ' + $alive[0].Pid) -Expected 'com.tencent.mm:push 5678'
${function:Invoke-Adb} = $savedInvokeAdb2

# Get-SettingValue："null" 和空都返回 $null，否则原样返回文本。
$savedInvokeAdb3 = ${function:Invoke-Adb}
${function:Invoke-Adb} = New-AdbStub @{
    'settings get system show_network_speed' = @('0')
    'settings get global wifi_scan_always_enabled' = @('null')
    'settings get secure unset_key' = @('')
}
Test-Assert -Name '设备：设置值 0 原样返回' -Actual (Get-SettingValue -Namespace 'system' -Key 'show_network_speed' -AdbPath 'stub' -Serial 'x') -Expected '0'
Test-Assert -Name '设备：null → $null' -Actual (Get-SettingValue -Namespace 'global' -Key 'wifi_scan_always_enabled' -AdbPath 'stub' -Serial 'x') -Expected $null
Test-Assert -Name '设备：空输出 → $null' -Actual (Get-SettingValue -Namespace 'secure' -Key 'unset_key' -AdbPath 'stub' -Serial 'x') -Expected $null
${function:Invoke-Adb} = $savedInvokeAdb3

# AppOps 快照：区分「无显式设置」（empty）与「读取失败」（failed），New-DeviceReport 文案随之不同。
$savedInvokeAdb4 = ${function:Invoke-Adb}
${function:Invoke-Adb} = New-AdbStub @{
    'pm list packages -d' = @()
    'dumpsys package com.pkg.none' = @('    User 0: ceDataInode=1 installed=true hidden=false stopped=false enabled=0')
    'dumpsys package com.pkg.err'  = @('    User 0: ceDataInode=1 installed=true hidden=false stopped=false enabled=0')
    'am get-standby-bucket com.pkg.none' = @('10')
    'am get-standby-bucket com.pkg.err'  = @('10')
    'cmd deviceidle whitelist' = @('system,com.android.systemui,1000')
    'appops get com.pkg.none'  = @('No operations.')
    'appops get com.pkg.ops'   = @('FINE_LOCATION: foreground', 'Uid mode: COARSE_LOCATION: ignore')
    'appops get com.pkg.err'   = @('adb: error: failed to execute: appops get com.pkg.err')
}
$snapNone = Get-AppOpsSnapshot -Package 'com.pkg.none' -AdbPath 'stub' -Serial 'x'
Test-Assert -Name 'AppOps：No operations. → empty' -Actual ($snapNone.Status + '/' + $snapNone.Ops.Count) -Expected 'empty/0'
$snapOk = Get-AppOpsSnapshot -Package 'com.pkg.ops' -AdbPath 'stub' -Serial 'x'
Test-Assert -Name 'AppOps：有记录 → ok' -Actual ($snapOk.Status + '/' + $snapOk.Ops.Count) -Expected 'ok/2'
$snapErr = Get-AppOpsSnapshot -Package 'com.pkg.err' -AdbPath 'stub' -Serial 'x'
Test-Assert -Name 'AppOps：adb 报错 → failed' -Actual $snapErr.Status -Expected 'failed'
$devReport = New-DeviceReport -AdbPath 'stub' -Serial 'x' -Packages @('com.pkg.none', 'com.pkg.err') -WithAppOps
Test-Assert -Name '设备报告：无显式设置文案' -Actual ($devReport -like '*| ``com.pkg.none`` | _无显式设置_ |*') -Expected $true
Test-Assert -Name '设备报告：读取失败文案' -Actual ($devReport -like '*| ``com.pkg.err`` | _读取失败_ |*') -Expected $true
Test-Assert -Name '设备报告：AppOps 失败带原始错误' -Actual ($devReport -like '*AppOps 读取失败*appops get com.pkg.err*') -Expected $true
${function:Invoke-Adb} = $savedInvokeAdb4

# 超时参数要从设备函数透传到 Invoke-Adb（配置里的 AdbTimeoutSec 才会真正生效）。
$savedInvokeAdb5 = ${function:Invoke-Adb}
${function:Invoke-Adb} = {
    param($AdbPath, $Serial, $Arguments, $TimeoutSec)
    if (-not $AdbPath -or -not $Serial -or -not $Arguments) { throw '调用形状不完整' }
    if ($TimeoutSec -ne 7) { throw ('未透传超时：' + $TimeoutSec) }
    return @('20')
}
Test-Assert -Name '设备函数透传超时参数' -Actual (Get-StandbyBucket -Package 'com.pkg.x' -AdbPath 'stub' -Serial 'x' -TimeoutSec 7).Name -Expected '常用 WORKING_SET'
${function:Invoke-Adb} = $savedInvokeAdb5
