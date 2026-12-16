#Requires -Version 5.1
<#
.SYNOPSIS
    配置加载与命令行参数摊平：仓库根、settings / categories / local 合并、逗号列表摊平。
.NOTES
    兼容 PowerShell 5.1 与 7.x。不依赖任何第三方模块。
#>

Set-StrictMode -Version 2.0

function Get-LabRoot {
    <# 返回仓库根目录（lib 的上一级）。 #>
    $here = $PSScriptRoot
    if ([string]::IsNullOrWhiteSpace($here)) { $here = Split-Path -Parent $MyInvocation.MyCommand.Path }
    return (Split-Path -Parent $here)
}

function Get-LabConfig {
    <# 读取 config/settings.psd1 与 config/categories.psd1，并叠加 config/local.psd1（本机覆盖，已 gitignore）。 #>
    $root = Get-LabRoot
    $settingsPath = Join-Path (Join-Path $root 'config') 'settings.psd1'
    $categoriesPath = Join-Path (Join-Path $root 'config') 'categories.psd1'
    $localPath = Join-Path (Join-Path $root 'config') 'local.psd1'

    if (-not (Test-Path -LiteralPath $settingsPath)) { throw "缺少配置文件：$settingsPath" }
    if (-not (Test-Path -LiteralPath $categoriesPath)) { throw "缺少配置文件：$categoriesPath" }

    $settings = Import-PowerShellDataFile -LiteralPath $settingsPath
    $categories = Import-PowerShellDataFile -LiteralPath $categoriesPath

    if (Test-Path -LiteralPath $localPath) {
        $local = Import-PowerShellDataFile -LiteralPath $localPath
        foreach ($key in $local.Keys) { $settings[$key] = $local[$key] }
    }

    return [pscustomobject]@{
        Root       = $root
        Settings   = $settings
        Categories = $categories
    }
}

function Expand-ListArg {
    <#
        把命令行传进来的列表参数摊平：pwsh -File 会把 "a,b,c" 当成一个字符串，
        所以每个元素再按逗号切一次并去空白。
    #>
    param([string[]]$Value)
    $out = @()
    foreach ($item in @($Value)) {
        if ([string]::IsNullOrWhiteSpace($item)) { continue }
        foreach ($part in ($item -split ',')) {
            $trim = $part.Trim()
            if ($trim) { $out += $trim }
        }
    }
    return $out
}
