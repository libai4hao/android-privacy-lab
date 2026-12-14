# PSScriptAnalyzer 基线：只留"会出错"的规则，风格项里这三条是本仓库的刻意选择。
#   PSAvoidUsingWriteHost            —— 这是给人在终端里看的 CLI，进度和结果就该直接打印。
#   PSUseSingularNouns               —— Get-PairedSources / Get-PollingCandidates 返回的是集合，复数更准确。
#   PSUseShouldProcessForStateChangingFunctions —— New-AnalysisReport 只写自己指定的输出文件，不需要 -WhatIf。
@{
    Severity     = @('Error', 'Warning')
    ExcludeRules = @(
        'PSAvoidUsingWriteHost'
        'PSUseSingularNouns'
        'PSUseShouldProcessForStateChangingFunctions'
    )
}