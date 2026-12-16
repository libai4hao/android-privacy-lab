@{
    # ── 家族归属 ─────────────────────────────────────────────────
    # 按顺序匹配，命中第一条即为该家族；Match 为通配符片段，与包名前缀 / 进程名比对。
    Families = @(
        @{ Name = 'OPPO/ColorOS'; Match = @('com.heytap*', 'com.oplus*', 'com.coloros*', 'com.oppo*', 'com.nearme*', 'com.android.systemui', 'com.android.launcher*') }
        @{ Name = '腾讯';         Match = @('com.tencent*', 'com.tencent.mm*') }
        @{ Name = '字节';         Match = @('com.ss.*', 'com.bytedance*', 'com.larus*', 'com.volcengine*', 'com.iflytek*') }
        @{ Name = 'Google';       Match = @('com.google*', 'com.android.vending') }
        @{ Name = 'AOSP/系统';    Match = @('com.android*', 'android', 'com.qualcomm*', 'com.mediatek*', 'com.sec*', 'system_server', 'surfaceflinger', 'zygote*', '/vendor/bin/*', '/system/bin/*', '<pre-initialized>') }
        @{ Name = '阿里';         Match = @('com.taobao*', 'com.alibaba*', 'com.aliyun*', 'com.eg.android*', 'com.jingdong*') }
        @{ Name = '美团';         Match = @('com.sankuai*', 'com.meituan*', 'com.dianping*') }
        @{ Name = '百度';         Match = @('com.baidu*') }
    )

    # ── op 分类 ─────────────────────────────────────────────────
    # accesses.csv 的 op 形如 android:fine_location。Match 为子串（不区分大小写）。
    # Sensitive=$true 的类别进入「敏感访问」口径。
    OpCategories = @(
        @{ Name = '位置';        Match = @('fine_location', 'coarse_location', 'monitor_location', 'monitor_high_power_location', 'gps', 'location'); Sensitive = $true }
        @{ Name = '相机';        Match = @('camera');                                                     Sensitive = $true }
        @{ Name = '麦克风';      Match = @('record_audio', 'audio_record', 'take_audio_focus');           Sensitive = $true }
        @{ Name = '应用列表';    Match = @('get_installed_apps', 'get_installed_packages');               Sensitive = $true }
        @{ Name = '使用记录';    Match = @('get_usage_stats', 'usage_stats');                             Sensitive = $true }
        @{ Name = '剪贴板';      Match = @('clipboard');                                                  Sensitive = $true }
        @{ Name = '通讯录/日历/短信'; Match = @('read_contacts', 'write_contacts', 'read_calendar', 'read_call_log', 'read_sms', 'write_sms'); Sensitive = $true }
        @{ Name = '健康与运动';  Match = @('activity_recognition', 'body_sensors', 'read_health');        Sensitive = $true }
        @{ Name = '生物识别';    Match = @('use_biometric');                                              Sensitive = $true }
        @{ Name = '通知';        Match = @('post_notification', 'toast_window');                          Sensitive = $false }
        @{ Name = '悬浮窗/锁屏'; Match = @('system_alert_window', 'show_when_locked');                    Sensitive = $true }
        @{ Name = '网络与连接';  Match = @('wifi', 'bluetooth', 'change_network', 'nearby', 'accept_handover'); Sensitive = $false }
        @{ Name = '后台与唤醒';  Match = @('wake_lock', 'run_any_in_background', 'start_foreground', 'alarm', 'job', 'boot_completed', 'schedule_exact_alarm'); Sensitive = $false }
        @{ Name = '存储与文件';  Match = @('read_storage', 'write_storage', 'manage_external_storage', 'read_media', 'write_media'); Sensitive = $false }
    )

    # accesses.csv 的 result 取值（AOSP AppOpsManager 常量）。
    ResultNames = @{
        '0' = '允许'
        '1' = '忽略'
        '2' = '出错'
        '3' = '按权限处理'
        '4' = '仅前台允许'
    }

    # result 归到「允许 / 被拒」两桶。4 是「仅前台允许」——数据确实读到了，归允许。
    # 报告里那句口径说明由这里生成，改这里就够了。
    ResultGroups = @{
        Allowed = @('0', '4')
        Refused = @('1', '2', '3')
    }

    # 进程状态口径（明迹日志的 state 字段）。
    StateNames = @{
        'top'    = '前台'
        'fgsvc'  = '前台服务'
        'fg'     = '可见'
        'bg'     = '后台'
        'cch'    = '已缓存'
        'gone'   = '未运行'
        'pers'   = '常驻系统进程'
    }

    # 值得单独盯的接口（calls.csv 的 interface，或 interface.method），用于「重点关注」小节。
    # 只写 interface 名时，该接口下所有方法合并计数。只收实测出现过的接口——
    # ISensorManager 在一台机器 8 天数据里一次没出现，留着只会让那栏永远空着。
    WatchMethods = @(
        @{ Name = 'Wi-Fi 状态查询';   Key = 'IWifiManager.getConnectionInfo' }
        @{ Name = '运行中进程枚举';   Key = 'IActivityManager.getRunningAppProcesses' }
        @{ Name = '已装应用枚举';     Key = 'IPackageManager' }
        @{ Name = '剪贴板读取';       Key = 'IClipboard' }
        @{ Name = '订阅/设备标识';    Key = 'IPhoneSubInfo' }
        @{ Name = '电话状态';         Key = 'ITelephony' }
        @{ Name = '账号列表';         Key = 'IAccountManager' }
        @{ Name = '位置服务';         Key = 'ILocationManager' }
    )

    # 明确已知的「行为特征」，用于在报告里直接给出判断而不是让读者自己猜。
    # Action 只在 -Advise 时输出：写「已验证能做到什么」，没验证过就留空，不要写猜测。
    KnownPollers = @(
        @{ Process = 'com.heytap.accessory'; Note = '设备快连：前台服务双线程按秒级频率查 Wi-Fi 状态，停用后需确认进程真的退出（停用只挡新启动）'; Action = '可停用 pm disable-user，停用后必须回读进程；实测进程会拖约 3 小时才退出' }
        @{ Process = 'com.oplus.dmp';        Note = '融合搜索服务：按分钟级读媒体库与运行中进程'; Action = '可停用；但它常被 bound-service 拉起（实测 410 次），停用收益有限' }
        @{ Process = 'com.oplus.cosa';       Note = 'ColorOS 系统辅助服务：占这批 Wi-Fi 查询的 6.4%，实测翻遍设置没有对应开关'; Action = '' }
        @{ Process = 'com.android.systemui';  Note = 'SystemUI：状态栏网络图标与「显示实时网速」驱动，关掉实时网速可减半'; Action = '无独立开关；改 settings put system show_network_speed 0，实测 Wi-Fi 查询 -48%' }
        @{ Process = 'com.google.android.gms.persistent'; Note = 'Play 服务：与 SystemUI 成对取样（时间戳完全同步），不是独立轮询'; Action = '无开关；与 SystemUI 属同一事件，整改收益只算一份' }
        @{ Process = 'com.tencent.mm';       Note = '微信：后台大量调用 getRunningAppProcesses，该接口拿不到他人应用列表，属空转'; Action = '后台限制写不进去（appops set / set-standby-bucket 均被 ROM 拒绝），只能削触发源' }
    )
}