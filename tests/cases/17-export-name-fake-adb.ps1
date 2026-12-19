#Requires -Version 5.1
# 自检用例：Invoke-Export -Name 路径离线集成（假 adb.cmd）
# 由 tests/SelfTest.ps1 按文件名顺序加载；调试时可用 .\tests\SelfTest.ps1 -Filter 17 只跑这一组。
#
# 背景：737a4b4 曾把 $adbTimeout / $adbPullTimeout 只写在 find 分支里，
# 导致 -Name 路径在 StrictMode 下直接引用未初始化变量。这里在临时目录复制一份
# 最小仓库 + 假 adb.cmd + 隔离 WorkDir，不改本机 config/local.psd1、不碰真设备。

$fakeRoot = Join-Path ([System.IO.Path]::GetTempPath()) ('lab-fake-export-' + [guid]::NewGuid().ToString('N'))
$fakeBin = Join-Path $fakeRoot 'bin'
$fakeWork = Join-Path $fakeRoot 'work'
$fakeRepo = Join-Path $fakeRoot 'repo'

try {
    New-Item -ItemType Directory -Path $fakeBin, $fakeWork, (Join-Path $fakeRepo 'config'), (Join-Path $fakeRepo 'scripts') -Force | Out-Null
    Copy-Item -LiteralPath (Join-Path $root 'lib') -Destination (Join-Path $fakeRepo 'lib') -Recurse
    Copy-Item -LiteralPath (Join-Path (Join-Path $root 'config') 'settings.psd1') -Destination (Join-Path $fakeRepo 'config\settings.psd1')
    Copy-Item -LiteralPath (Join-Path (Join-Path $root 'config') 'categories.psd1') -Destination (Join-Path $fakeRepo 'config\categories.psd1')
    Copy-Item -LiteralPath (Join-Path (Join-Path $root 'scripts') 'Invoke-Export.ps1') -Destination (Join-Path $fakeRepo 'scripts\Invoke-Export.ps1')

    # 假导出包：用样例 mini-export 压成合法 zip，假 adb pull 时复制到本地目标路径。
    $goodZip = Join-Path $fakeRoot 'mingji-fake.zip'
    Compress-Archive -Path (Join-Path (Join-Path (Join-Path $root 'samples') 'mini-export') '*') -DestinationPath $goodZip -Force
    $zipSize = (Get-Item -LiteralPath $goodZip).Length

    $fakeAdb = Join-Path $fakeBin 'adb.cmd'
    $batchLines = @(
        '@echo off',
        'if "%~1"=="devices" goto devices',
        'if "%~3"=="shell" goto shell',
        'if "%~3"=="pull" goto pull',
        'exit /b 1',
        ':devices',
        'echo List of devices attached',
        ("echo fake-serial`tdevice"),
        'exit /b 0',
        ':shell',
        'echo %* | findstr /C:"ls -l" >nul',
        'if not errorlevel 1 goto ls',
        'echo 1234',
        'exit /b 0',
        ':ls',
        ('echo -rw-r--r-- 1 root root ' + $zipSize + ' 2026-12-19 10:00 /sdcard/mingji-test.zip'),
        'exit /b 0',
        ':pull',
        ('copy /Y "' + $goodZip + '" "%~5" >nul'),
        'exit /b %errorlevel%'
    )
    [System.IO.File]::WriteAllText($fakeAdb, (($batchLines -join "`r`n") + "`r`n"), [System.Text.Encoding]::ASCII)

    # 临时仓库自己的 local.psd1：AdbPath 指向假 adb，WorkDir 隔离在临时目录。
    $qAdb = "'" + ($fakeAdb -replace "'", "''") + "'"
    $qWork = "'" + ($fakeWork -replace "'", "''") + "'"
    $localText = "@{`r`n    AdbPath = $qAdb`r`n    WorkDir = $qWork`r`n    KeepWorkDir = `$false`r`n}`r`n"
    $utf8Bom = New-Object System.Text.UTF8Encoding($true)
    [System.IO.File]::WriteAllText((Join-Path $fakeRepo 'config\local.psd1'), $localText, $utf8Bom)

    $copiedExport = Join-Path $fakeRepo 'scripts\Invoke-Export.ps1'
    $exportErr = ''
    $exportOut = ''
    try {
        $exportOut = (& $copiedExport -Name 'mingji-test.zip' -WaitSeconds 2 6>&1 | Out-String)
    } catch {
        $exportErr = "$($_.Exception.Message)"
    }
    Test-Assert -Name 'Invoke-Export -Name 假 adb 跑通' -Actual $exportErr -Expected ''
    $expandedDirs = @(Get-ChildItem -LiteralPath $fakeWork -Directory -Filter 'export-*' -ErrorAction SilentlyContinue)
    Test-Assert -Name 'Invoke-Export -Name 解压出 raw/calls.csv' -Actual (($expandedDirs.Count -eq 1) -and (Test-Path -LiteralPath (Join-Path (Join-Path $expandedDirs[0].FullName 'raw') 'calls.csv'))) -Expected $true
    Test-Assert -Name 'Invoke-Export -Name 未传 -Keep 时清理本地 zip' -Actual (Test-Path -LiteralPath (Join-Path $fakeWork 'mingji-test.zip')) -Expected $false
    Test-Assert -Name 'Invoke-Export -Name 输出下一步提示' -Actual ("$exportOut" -like '*Invoke-Analyze.ps1*') -Expected $true
} finally {
    if (Test-Path -LiteralPath $fakeRoot) { Remove-Item -LiteralPath $fakeRoot -Recurse -Force -ErrorAction SilentlyContinue }
}