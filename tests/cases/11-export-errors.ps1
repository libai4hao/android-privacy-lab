#Requires -Version 5.1
# 自检用例：坏包、解压与 WaitSeconds 提示
# 由 tests/SelfTest.ps1 按文件名顺序加载；调试时可用 .\tests\SelfTest.ps1 -Filter 11 只跑这一组。

$zipDir = Join-Path ([System.IO.Path]::GetTempPath()) ('lab-zip-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $zipDir -Force | Out-Null
$badZip = Join-Path $zipDir 'broken.zip'
$bytes = New-Object byte[] 2048
(New-Object System.Random 7).NextBytes($bytes)
[System.IO.File]::WriteAllBytes($badZip, $bytes)
$badMsg = ''
$workDirCountBefore = @(Get-ChildItem (Get-WorkDirectory -Config $config) -Directory -ErrorAction SilentlyContinue).Count
try { Expand-ExportPackage -Path $badZip -Config $config -ErrorAction Stop | Out-Null } catch { $badMsg = "$($_.Exception.Message)" }
$workDirCountAfter = @(Get-ChildItem (Get-WorkDirectory -Config $config) -Directory -ErrorAction SilentlyContinue).Count
Test-Assert -Name '坏包指向截断原因' -Actual ($badMsg -like '*缺了结尾*') -Expected $true
Test-Assert -Name '坏包不再一概断言截断' -Actual ($badMsg -like '*这不是包损坏导致的*') -Expected $false
Test-Assert -Name '坏包不留下空目录' -Actual ($workDirCountAfter -eq $workDirCountBefore) -Expected $true

$goodZip = Join-Path $zipDir 'good.zip'
Compress-Archive -Path (Join-Path (Join-Path (Join-Path $root 'samples') 'mini-export') '*') -DestinationPath $goodZip -Force
$goodDir = Expand-ExportPackage -Path $goodZip -Config $config
Test-Assert -Name '正常包解压成功' -Actual (Test-Path -LiteralPath (Join-Path (Join-Path $goodDir 'raw') 'calls.csv')) -Expected $true
$errWait = ''
try { & (Join-Path (Join-Path $root 'scripts') 'Invoke-Export.ps1') -WaitSeconds 1 -ErrorAction Stop } catch { $errWait = "$($_.Exception.Message)" }
Test-Assert -Name 'WaitSeconds 低于 2 被拒' -Actual ($errWait -like '*至少 2*') -Expected $true

# Zip Slip：条目路径带 ../ 时必须在解压前拒绝，不能在解压目录之外写出文件，也不能残留半成品目录。
Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem
$evilName = 'lab-evil-' + [guid]::NewGuid().ToString('N') + '.txt'
$evilZip = Join-Path $zipDir 'evil.zip'
$zipStream = [System.IO.File]::Open($evilZip, [System.IO.FileMode]::Create)
try {
    $evilArchive = New-Object System.IO.Compression.ZipArchive($zipStream, [System.IO.Compression.ZipArchiveMode]::Create)
    try {
        $evilEntry = $evilArchive.CreateEntry('../' + $evilName)
        $evilWriter = New-Object System.IO.StreamWriter($evilEntry.Open())
        try { $evilWriter.Write('evil') } finally { $evilWriter.Dispose() }
    } finally { $evilArchive.Dispose() }
} finally { $zipStream.Dispose() }
$evilCountBefore = @(Get-ChildItem (Get-WorkDirectory -Config $config) -Directory -ErrorAction SilentlyContinue).Count
$evilMsg = ''
try { Expand-ExportPackage -Path $evilZip -Config $config -ErrorAction Stop | Out-Null } catch { $evilMsg = "$($_.Exception.Message)" }
$evilCountAfter = @(Get-ChildItem (Get-WorkDirectory -Config $config) -Directory -ErrorAction SilentlyContinue).Count
Test-Assert -Name 'zip 越界路径被拒绝' -Actual ($evilMsg -like '*越界路径*') -Expected $true
Test-Assert -Name 'zip 越界不误报坏包' -Actual ($evilMsg -like '*缺了结尾*') -Expected $false
Test-Assert -Name 'zip 越界不在目录外写文件' -Actual (Test-Path -LiteralPath (Join-Path ([System.IO.Path]::GetTempPath()) $evilName)) -Expected $false
Test-Assert -Name 'zip 越界不留下空目录' -Actual ($evilCountAfter -eq $evilCountBefore) -Expected $true
Remove-Item -LiteralPath $zipDir -Recurse -Force -ErrorAction SilentlyContinue
if ($goodDir -and (Test-Path -LiteralPath $goodDir)) { Remove-Item -LiteralPath $goodDir -Recurse -Force -ErrorAction SilentlyContinue }
