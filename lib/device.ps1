#Requires -Version 5.1
<#
.SYNOPSIS
    设备侧体检：停用状态、进程存活、待机分组、Doze 白名单、AppOps、相关系统开关。
.DESCRIPTION
    只读为主。写操作（停用/改分组）不在这里做，避免脚本被误用成"一键改机"。
    设计依据见 docs/ColorOS-权限边界.md：ColorOS 上很多写入会被静默拒绝，所以"设置成功"必须回读确认。
#>

Set-StrictMode -Version 2.0

$script:BucketNames = @{
    5  = '豁免 EXEMPTED'
    10 = '活跃 ACTIVE'
    20 = '常用 WORKING_SET'
    30 = '频繁 FREQUENT'
    40 = '稀少 RARE'
    45 = '受限 RESTRICTED'
    50 = '从不 NEVER'
}

function Get-DeviceFingerprint {
    <#
        采集「哪台设备、哪个系统、哪个数据源应用版本（明迹 / 旧版揪咪）」，供分析报告抬头与跨包对比用。
        全部只读，统一走 Invoke-Adb（测试可以打桩）。任何一步拿不到都降级为空串
        而不是中断分析——设备信息是加分项，没有它报告照出（离线分析传目录/zip
        时本来就没有设备可问）。
    #>
    param(
        [Parameter(Mandatory = $true)][string]$AdbPath,
        [Parameter(Mandatory = $true)][string]$Serial,
        # 不传时按仓库配置读 AppPackageNames；测试可以直接传一个带 Settings 的假配置。
        $Config,
        [int]$TimeoutSec = 30
    )
    if (-not $Config) { $Config = Get-LabConfig }

    $prop = {
        param($Name)
        # getprop 查不到时输出为空；设备断开时 Invoke-Adb 会把 adb 的错误行也吐回来，
        # Trim 后按"是合法的属性值才算数"过滤——错误消息一律丢弃。
        # 注意数组字面量：@('shell', 'getprop ' + $Name) 会被 PowerShell 拆成 3 个元素
        #（join 后多一个空格），必须先把表达式算好：@('shell', ('getprop ' + $Name))。
        $lines = @(Invoke-Adb -AdbPath $AdbPath -Serial $Serial -Arguments @('shell', ('getprop ' + $Name)) -TimeoutSec $TimeoutSec)
        $v = ("$($lines | Select-Object -First 1)").Trim()
        if ($v -match '^(adb|error|.*not found)' -or $v -match '\s{2,}') { return '' }
        return $v
    }

    $model = & $prop 'ro.product.model'
    $brand = & $prop 'ro.product.brand'
    $android = & $prop 'ro.build.version.release'
    # ColorOS 的 ROM 版本可能挂在 ro.build.version.oplusrom 或 ro.oplus.version，取非空那个。
    $rom = & $prop 'ro.build.version.oplusrom'
    if (-not $rom) { $rom = & $prop 'ro.oplus.version' }

    # 应用包名按配置顺序探测：明迹（新包名）在前，旧版揪咪兜底。
    # dumpsys 对不存在的包输出 "Service not found" 或不含 versionName 的行，换下一个包名。
    # 设备信息是加分项，异常吞掉降级为空版本——分析不依赖它。
    $appVersion = ''
    foreach ($pkgName in @($Config.Settings.AppPackageNames)) {
        if ([string]::IsNullOrWhiteSpace("$pkgName")) { continue }
        try {
            $pkgLines = @(Invoke-Adb -AdbPath $AdbPath -Serial $Serial -Arguments @('shell', ('dumpsys package ' + (ConvertTo-RemoteArg $pkgName))) -TimeoutSec $TimeoutSec)
            $verLine = @($pkgLines | Select-String -Pattern 'versionName=([^\s]+)' | Select-Object -First 1)
            if ($verLine) { $appVersion = $verLine.Matches[0].Groups[1].Value; break }
        } catch [System.Exception] {
            Write-Debug ('应用版本采集失败（' + $pkgName + '）：' + $_.Exception.Message)
        }
    }

    $device = ''
    if ($brand -or $model) { $device = ("$brand $model").Trim() }
    if ($device -and $android) { $device += ' / Android ' + $android }
    if ($rom) { $device += ' / ' + $rom }

    return [pscustomobject]@{
        Device     = $device
        AppVersion = $appVersion
    }
}

function Get-PackageState {
    <# 读 dumpsys package，取 User 0 的 enabled / stopped。enabled=0 默认,1 启用,2 禁用,3 用户停用,4 用户启用。 #>
    param(
        [Parameter(Mandatory = $true)][string]$Package,
        [Parameter(Mandatory = $true)][string]$AdbPath,
        [Parameter(Mandatory = $true)][string]$Serial,
        [int]$TimeoutSec = 30
    )

    $lines = Invoke-Adb -AdbPath $AdbPath -Serial $Serial -Arguments @('shell', ('dumpsys package ' + (ConvertTo-RemoteArg $Package))) -TimeoutSec $TimeoutSec
    $userLine = $lines | Where-Object { $_ -match 'User 0:.*enabled=' } | Select-Object -First 1
    if (-not $userLine) {
        # 「包里没这个包」和「adb 自己出错」要说清是哪种，否则用户会去重装一个没问题的应用。
        $adbError = Test-AdbError -Lines $lines
        $enabledText = if ($adbError) { '查询失败' } else { '未安装' }
        return [pscustomobject]@{ Package = $Package; Installed = $false; EnabledCode = $null; Enabled = $enabledText; Stopped = $null; Error = "$adbError" }
    }
    $code = $null
    if ($userLine -match 'enabled=(\d+)') { $code = [int]$Matches[1] }
    $stopped = $null
    if ($userLine -match 'stopped=(\w+)') { $stopped = $Matches[1] -eq 'true' }

    $enabledText = switch ($code) {
        0 { '默认（启用）' }
        1 { '已启用' }
        2 { '已禁用' }
        3 { '用户停用' }
        4 { '用户启用' }
        default { "未知($code)" }
    }
    return [pscustomobject]@{ Package = $Package; Installed = $true; EnabledCode = $code; Enabled = $enabledText; Stopped = $stopped; Error = '' }
}

function Get-DisabledPackages {
    <# pm list packages -d，返回被停用的包名数组。 #>
    param(
        [Parameter(Mandatory = $true)][string]$AdbPath,
        [Parameter(Mandatory = $true)][string]$Serial,
        [int]$TimeoutSec = 30
    )
    $lines = Invoke-Adb -AdbPath $AdbPath -Serial $Serial -Arguments @('shell', 'pm list packages -d') -TimeoutSec $TimeoutSec
    $packages = @($lines | Where-Object { $_ -match '^package:' } | ForEach-Object { $_.Substring(8).Trim() })
    if ($packages.Count -eq 0) {
        # 空列表有两种可能：真的没停用，或者 adb 报了错（"没有停用"是个会误导人的结论）。
        $adbError = Test-AdbError -Lines $lines
        if ($adbError) { throw ("读取已停用包失败：" + $adbError) }
    }
    return $packages
}

function Test-ProcessAlive {
    <# 进程名片段匹配；返回匹配到的进程名与 pid。ps -A -o PID,NAME 在 Android 8+ 可用。 #>
    param(
        [Parameter(Mandatory = $true)][string]$Pattern,
        [Parameter(Mandatory = $true)][string]$AdbPath,
        [Parameter(Mandatory = $true)][string]$Serial,
        [int]$TimeoutSec = 30
    )
    $lines = Invoke-Adb -AdbPath $AdbPath -Serial $Serial -Arguments @('shell', 'ps -A -o PID,NAME') -TimeoutSec $TimeoutSec
    $hits = @($lines | Where-Object { $_ -match [regex]::Escape($Pattern) })
    return @($hits | ForEach-Object {
        $parts = $_ -split '\s+', 2
        [pscustomobject]@{ Pid = $parts[0]; Name = $parts[1] }
    })
}

function Get-StandbyBucket {
    <# am get-standby-bucket → 编号与中文名。 #>
    param(
        [Parameter(Mandatory = $true)][string]$Package,
        [Parameter(Mandatory = $true)][string]$AdbPath,
        [Parameter(Mandatory = $true)][string]$Serial,
        [int]$TimeoutSec = 30
    )
    $lines = Invoke-Adb -AdbPath $AdbPath -Serial $Serial -Arguments @('shell', ('am get-standby-bucket ' + (ConvertTo-RemoteArg $Package))) -TimeoutSec $TimeoutSec
    $value = $null
    foreach ($line in $lines) {
        $trim = "$line".Trim()
        if ($trim -match '^\d+$') { $value = [int]$trim; break }
    }
    if ($null -eq $value) {
        $adbError = Test-AdbError -Lines $lines
        $name = if ($adbError) { '查询失败' } else { '读取失败' }
        return [pscustomobject]@{ Package = $Package; Bucket = $null; Name = $name }
    }
    $name = if ($script:BucketNames.ContainsKey($value)) { $script:BucketNames[$value] } else { "未知($value)" }
    return [pscustomobject]@{ Package = $Package; Bucket = $value; Name = $name }
}

function Test-DozeWhitelisted {
    <# 是否在 Doze（电池优化）白名单里。在白名单 = 系统不给它休眠限制。 #>
    param(
        [Parameter(Mandatory = $true)][string]$Package,
        [Parameter(Mandatory = $true)][string]$AdbPath,
        [Parameter(Mandatory = $true)][string]$Serial,
        [int]$TimeoutSec = 30
    )
    $lines = Invoke-Adb -AdbPath $AdbPath -Serial $Serial -Arguments @('shell', 'cmd deviceidle whitelist') -TimeoutSec $TimeoutSec
    # 输出形如 system,com.foo,1000 / user,com.foo.bar,10350：必须整段相等，否则 com.foo 会命中 com.foobar。
    $pattern = '(^|,)' + [regex]::Escape($Package) + '(,|$)'
    $hit = @($lines | Where-Object { "$_".Trim() -match $pattern })
    return ($hit.Count -gt 0)
}

function ConvertFrom-AppOpsText {
    <#
        appops get 的文本 → 有序字典（op → @{ Mode; LastUse; RejectTime }）。
        两个坑：
          1. op 名可能带数字（READ_VO2_MAX），别用 [A-Z_]+ 匹配。
          2. 同一个 op 常出现两行：第一行是**生效模式**（foreground / ignore / allow），
             第二行是原始模式加时间戳（allow; time=+5d…; rejectTime=+101d…）。
             生效模式才是"现在到底允不允许"，所以取第一行；时间戳从两行里抓。
        uid 级覆盖写成 `Uid mode: COARSE_LOCATION: foreground`，键记为 `Uid mode/COARSE_LOCATION`。
    #>
    param([Parameter(Mandatory = $true)][AllowEmptyCollection()][AllowEmptyString()][string[]]$Lines)

    $table = [ordered]@{}
    foreach ($line in $Lines) {
        $trim = "$line".Trim()
        if ($trim -eq '') { continue }

        $key = $null
        $rest = $null
        if ($trim -match '^Uid mode:\s*([A-Za-z0-9_]+):\s*(.+)$') {
            $key = 'Uid mode/' + $Matches[1]
            $rest = $Matches[2]
        } elseif ($trim -match '^([A-Za-z0-9_]+):\s*(.+)$') {
            $key = $Matches[1]
            $rest = $Matches[2]
        }
        if (-not $key) { continue }

        $mode = ($rest -split ';')[0].Trim()
        $lastUse = ''
        $reject = ''
        if ($rest -match 'time=([^;]+)') { $lastUse = $Matches[1].Trim() }
        if ($rest -match 'rejectTime=([^;]+)') { $reject = $Matches[1].Trim() }

        if (-not $table.Contains($key)) {
            $table[$key] = [pscustomobject]@{ Mode = $mode; LastUse = $lastUse; RejectTime = $reject }
        } else {
            # 第二行：模式可能不同（foreground vs allow），不覆盖生效模式，只补时间。
            if (-not $table[$key].LastUse -and $lastUse) { $table[$key].LastUse = $lastUse }
            if (-not $table[$key].RejectTime -and $reject) { $table[$key].RejectTime = $reject }
        }
    }
    return $table
}

function Get-AppOpsSnapshot {
    <#
        解析 appops get <pkg>，返回 { Ops; Status; Error }：
          · Status = ok     有显式设置过的 op，Ops 是 op → @{ Mode; LastUse; RejectTime }
          · Status = empty  命令跑通但包没有任何显式设置（输出 'No operations.' 或空）
          · Status = failed adb 报错或输出无法解析，Error 带原始输出
        「无显式设置」和「读取失败」语义完全不同，不能都拿空字典冒充。
    #>
    param(
        [Parameter(Mandatory = $true)][string]$Package,
        [Parameter(Mandatory = $true)][string]$AdbPath,
        [Parameter(Mandatory = $true)][string]$Serial,
        [int]$TimeoutSec = 30
    )
    $lines = @(Invoke-Adb -AdbPath $AdbPath -Serial $Serial -Arguments @('shell', ('appops get ' + (ConvertTo-RemoteArg $Package))) -TimeoutSec $TimeoutSec)
    $err = Test-AdbError -Lines $lines
    if ($err) {
        return [pscustomobject]@{ Ops = @{}; Status = 'failed'; Error = "$err" }
    }
    $table = ConvertFrom-AppOpsText -Lines $lines
    if ($table.Count -gt 0) {
        return [pscustomobject]@{ Ops = $table; Status = 'ok'; Error = '' }
    }
    $nonEmpty = @($lines | Where-Object { -not [string]::IsNullOrWhiteSpace("$_") })
    $saysNone = @($nonEmpty | Where-Object { "$_" -match 'No operations\.' }).Count -gt 0
    if ($nonEmpty.Count -eq 0 -or $saysNone) {
        return [pscustomobject]@{ Ops = $table; Status = 'empty'; Error = '' }
    }
    return [pscustomobject]@{ Ops = $table; Status = 'failed'; Error = ($nonEmpty -join ' | ') }
}

function Get-SettingValue {
    <# 读取系统设置项（settings get <namespace> <key>）。 #>
    param(
        [Parameter(Mandatory = $true)][ValidateSet('system', 'secure', 'global')][string]$Namespace,
        [Parameter(Mandatory = $true)][string]$Key,
        [Parameter(Mandatory = $true)][string]$AdbPath,
        [Parameter(Mandatory = $true)][string]$Serial,
        [int]$TimeoutSec = 30
    )
    $lines = Invoke-Adb -AdbPath $AdbPath -Serial $Serial -Arguments @('shell', ('settings get ' + $Namespace + ' ' + (ConvertTo-RemoteArg $Key))) -TimeoutSec $TimeoutSec
    $value = ($lines | Select-Object -First 1)
    if ("$value".Trim() -eq 'null' -or [string]::IsNullOrWhiteSpace("$value")) { return $null }
    return "$value".Trim()
}

function New-DeviceReport {
    <#
        生成设备体检 Markdown。
        -Packages：要逐个查停用状态/待机分组/白名单的包名。
        -ProcessPatterns：要确认是否还活着的进程名片段。
        -SettingKeys：形如 'system:show_network_speed' 的设置项。
    #>
    param(
        [Parameter(Mandatory = $true)][string]$AdbPath,
        [Parameter(Mandatory = $true)][string]$Serial,
        [string[]]$Packages = @(),
        [string[]]$ProcessPatterns = @(),
        [string[]]$SettingKeys = @('system:show_network_speed', 'global:wifi_scan_always_enabled'),
        [switch]$WithAppOps,
        [string]$OutFile,
        [int]$TimeoutSec = 30
    )

    $sb = New-Object System.Text.StringBuilder
    [void]$sb.AppendLine('# 设备体检')
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine('- 设备：`' + $Serial + '`')
    [void]$sb.AppendLine('- 时间：' + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'))
    [void]$sb.AppendLine('')

    $disabled = @(Get-DisabledPackages -AdbPath $AdbPath -Serial $Serial -TimeoutSec $TimeoutSec)
    [void]$sb.AppendLine('## 已停用包（pm list packages -d）')
    [void]$sb.AppendLine('')
    if ($disabled.Count -eq 0) {
        [void]$sb.AppendLine('_没有停用的包。_')
    } else {
        foreach ($pkg in $disabled) { [void]$sb.AppendLine('- `' + $pkg + '`') }
    }
    [void]$sb.AppendLine('')

    if ($Packages.Count -gt 0) {
        [void]$sb.AppendLine('## 逐包状态')
        [void]$sb.AppendLine('')
        [void]$sb.AppendLine('| 包名 | 安装 | 启用状态 | stopped | 待机分组 | Doze 白名单 |')
        [void]$sb.AppendLine('| --- | --- | --- | --- | --- | --- |')
        $queryErrors = @()
        foreach ($pkg in $Packages) {
            $state = Get-PackageState -Package $pkg -AdbPath $AdbPath -Serial $Serial -TimeoutSec $TimeoutSec
            $bucket = Get-StandbyBucket -Package $pkg -AdbPath $AdbPath -Serial $Serial -TimeoutSec $TimeoutSec
            $white = Test-DozeWhitelisted -Package $pkg -AdbPath $AdbPath -Serial $Serial -TimeoutSec $TimeoutSec
            $stoppedText = if ($null -eq $state.Stopped) { '-' } elseif ($state.Stopped) { '是' } else { '否' }
            if ("$($state.Error)") { $queryErrors += ('`' + $pkg + '`：' + $state.Error) }
            [void]$sb.AppendLine('| `' + $pkg + '` | ' + $(if ($state.Installed) { '是' } else { '否' }) + ' | ' + $state.Enabled + ' | ' + $stoppedText + ' | ' + $bucket.Name + ' | ' + $(if ($white) { '在白名单' } else { '否' }) + ' |')
        }
        [void]$sb.AppendLine('')
        if ($queryErrors.Count -gt 0) {
            [void]$sb.AppendLine('查询报错（不是"未安装"，是 adb 这条命令没跑通）：')
            [void]$sb.AppendLine('')
            foreach ($err in $queryErrors) { [void]$sb.AppendLine('- ' + $err) }
            [void]$sb.AppendLine('')
        }
        [void]$sb.AppendLine('> 关键提醒：`enabled=3`（用户停用）只阻止**新的启动**，不会杀掉已经在跑的进程。停用后必须再查一次进程是否真的退出。')
        [void]$sb.AppendLine('')
    }

    if ($WithAppOps -and $Packages.Count -gt 0) {
        [void]$sb.AppendLine('## AppOps 快照（appops get）')
        [void]$sb.AppendLine('')
        [void]$sb.AppendLine('| 包名 | op | 生效模式 | 最近使用 | 最近被拒 |')
        [void]$sb.AppendLine('| --- | --- | --- | --- | --- |')
        $appOpsErrors = @()
        foreach ($pkg in $Packages) {
            $snap = Get-AppOpsSnapshot -Package $pkg -AdbPath $AdbPath -Serial $Serial -TimeoutSec $TimeoutSec
            if ($snap.Status -eq 'failed') {
                [void]$sb.AppendLine('| `' + $pkg + '` | _读取失败_ | - | - | - |')
                $appOpsErrors += ('`' + $pkg + '`：' + $snap.Error)
                continue
            }
            if ($snap.Ops.Count -eq 0) {
                # 包没有任何被显式设置过的 op：系统默认值，不是故障。
                [void]$sb.AppendLine('| `' + $pkg + '` | _无显式设置_ | - | - | - |')
                continue
            }
            foreach ($op in $snap.Ops.Keys) {
                $entry = $snap.Ops[$op]
                [void]$sb.AppendLine('| `' + $pkg + '` | `' + $op + '` | ' + $entry.Mode + ' | ' + $entry.LastUse + ' | ' + $entry.RejectTime + ' |')
            }
        }
        [void]$sb.AppendLine('')
        if ($appOpsErrors.Count -gt 0) {
            [void]$sb.AppendLine('AppOps 读取失败（adb 这条命令没跑通）：')
            [void]$sb.AppendLine('')
            foreach ($err in $appOpsErrors) { [void]$sb.AppendLine('- ' + $err) }
            [void]$sb.AppendLine('')
        }
        [void]$sb.AppendLine('> 只列出被显式设置过的 op，没出现的走系统默认。`foreground` 是「仅前台允许」，比 `allow` 更严；时间戳形如 `+5d4h2m ago`，由系统给出。')
        [void]$sb.AppendLine('')
    }

    if ($ProcessPatterns.Count -gt 0) {
        [void]$sb.AppendLine('## 进程存活')
        [void]$sb.AppendLine('')
        foreach ($pattern in $ProcessPatterns) {
            $alive = @(Test-ProcessAlive -Pattern $pattern -AdbPath $AdbPath -Serial $Serial -TimeoutSec $TimeoutSec)
            if ($alive.Count -eq 0) {
                [void]$sb.AppendLine('- `' + $pattern + '`：无进程')
            } else {
                $desc = ($alive | ForEach-Object { $_.Name + ' (pid ' + $_.Pid + ')' }) -join '、'
                [void]$sb.AppendLine('- `' + $pattern + '`：**存活** —— ' + $desc)
            }
        }
        [void]$sb.AppendLine('')
    }

    if ($SettingKeys.Count -gt 0) {
        [void]$sb.AppendLine('## 相关系统开关')
        [void]$sb.AppendLine('')
        [void]$sb.AppendLine('| 设置项 | 当前值 |')
        [void]$sb.AppendLine('| --- | --- |')
        foreach ($item in $SettingKeys) {
            $parts = $item -split ':', 2
            if ($parts.Count -ne 2) { continue }
            $value = Get-SettingValue -Namespace $parts[0] -Key $parts[1] -AdbPath $AdbPath -Serial $Serial -TimeoutSec $TimeoutSec
            if ($null -eq $value) { $value = '(未设置)' }
            [void]$sb.AppendLine('| `' + $parts[0] + ':' + $parts[1] + '` | ' + $value + ' |')
        }
        [void]$sb.AppendLine('')
    }

    $text = $sb.ToString()
    if ($OutFile) {
        $dir = Split-Path -Parent $OutFile
        if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
        $utf8 = New-Object System.Text.UTF8Encoding($true)
        [System.IO.File]::WriteAllText($OutFile, $text, $utf8)
        Write-LabNote ("体检报告已写入 " + $OutFile)
    }
    return $text
}