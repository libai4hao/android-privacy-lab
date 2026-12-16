#Requires -Version 5.1
<#
.SYNOPSIS
    lib 统一入口：按固定顺序加载全部模块（入口脚本与测试只 dot-source 这一个文件）。
.DESCRIPTION
    顺序：基础（配置 / adb / 时间窗 / 映射 / 格式化 / 导出包）→ 统计 → 报告渲染 → A/B → 设备体检。
    新增模块时把文件名加进 $libFiles，不要在调用方各自 dot-source。
.NOTES
    兼容 PowerShell 5.1 与 7.x。不依赖任何第三方模块。
#>

$libFiles = @(
    'config.ps1'
    'adb.ps1'
    'timewin.ps1'
    'maps.ps1'
    'format.ps1'
    'export.ps1'
    'stats.ps1'
    'report.ps1'
    'abtest.ps1'
    'device.ps1'
)

foreach ($libFile in $libFiles) {
    . (Join-Path $PSScriptRoot $libFile)
}