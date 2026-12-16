#Requires -Version 5.1
# 自检用例：配置、家族归属、op 分类与别名
# 由 tests/SelfTest.ps1 按文件名顺序加载；调试时可用 .\tests\SelfTest.ps1 -Filter 01 只跑这一组。

Test-Assert -Name '家族：SystemUI' -Actual (ConvertTo-Family -Name 'com.android.systemui' -Config $config) -Expected 'OPPO/ColorOS'
Test-Assert -Name '家族：微信' -Actual (ConvertTo-Family -Name 'com.tencent.mm:push' -Config $config) -Expected '腾讯'
Test-Assert -Name '家族：未知名' -Actual (ConvertTo-Family -Name 'com.example.app' -Config $config) -Expected '其他'
Test-Assert -Name 'op 分类：fine_location' -Actual (Resolve-OpCategory -Op 'android:fine_location' -Config $config).Name -Expected '位置'
Test-Assert -Name 'op 分类：get_usage_stats' -Actual (Resolve-OpCategory -Op 'android:get_usage_stats' -Config $config).Name -Expected '使用记录'
Test-Assert -Name 'op 敏感性：camera' -Actual (Resolve-OpCategory -Op 'android:camera' -Config $config).Sensitive -Expected $true
# 数据源已从揪咪改名为明迹（包名与导出文件名都变了），配置必须认新包名、也兼容旧包名。
Test-Assert -Name '配置：明迹包名优先' -Actual ($config.Settings.AppPackageNames[0]) -Expected 'com.libai4hao.mingji'
Test-Assert -Name '配置：导出通配含明迹' -Actual (@($config.Settings.ExportFilePatterns) -contains 'mingji-*.zip') -Expected $true
# 成对阈值归 settings.psd1 一处：脚本/报告/统计都不再各自写 20 / 0.9。
Test-Assert -Name '配置：成对阈值在配置里' -Actual ($config.Settings.PairMinRows -eq 20 -and $config.Settings.PairMinRatio -eq 0.9) -Expected $true
# 旧函数名保留别名，外部脚本不至于直接断。
Test-Assert -Name '兼容：Expand-JiumiExport 别名' -Actual ((Get-Alias -Name Expand-JiumiExport).Definition) -Expected 'Expand-ExportPackage'
Test-Assert -Name '兼容：Import-JiumiExport 别名' -Actual ((Get-Alias -Name Import-JiumiExport).Definition) -Expected 'Read-ExportPackage'
