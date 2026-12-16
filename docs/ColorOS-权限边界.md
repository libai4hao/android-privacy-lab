# ColorOS 权限边界：能改什么，不能改什么

结论都来自 Android 15 + ColorOS（OnePlus PKG110）上的实测，不是文档推断。每条都附了判定方法，换机型可以自己复验。

## 一、能做的

| 动作 | 命令 / 入口 | 实测结果 |
| --- | --- | --- |
| 停用包 | 明迹应用详情「停用」，或 `pm disable-user` | 生效：`dumpsys package` 显示 `enabled=3`，`pm list packages -d` 列出 |
| 强行停止 | 明迹「强行停止」，或 `am force-stop` | 生效 |
| 移出 Doze 白名单 | `cmd deviceidle whitelist -<pkg>` | 生效：待机分组从 `5 豁免` 变为 `20 常用` |
| 改系统设置项 | `settings put system/global <key> <value>` | 生效（需回读确认） |
| 读 AppOps | `appops get <pkg>` | 可读，能看到 `time=` / `rejectTime=` |
| 读待机分组 | `am get-standby-bucket <pkg>` | 可读 |

## 二、做不了的

| 动作 | 现象 | 判定方法 |
| --- | --- | --- |
| 写 AppOps | `SecurityException: uid 2000 does not have android.permission.MANAGE_APP_OPS_MODES` | `appops set <pkg> <op> ignore` 直接抛异常 |
| 设待机分组为受限 | 命令返回成功（`rc=True`），但值不变 | 设置前后各 `am get-standby-bucket` 对比 |
| 在应用内限制后台 | 明迹提示「更改未生效」 | 回读 bucket 仍是 20 |

关键认知：**ColorOS 把 adb shell（uid 2000）的 AppOps 写权限和待机分组写权限都收紧了**。明迹（原揪咪）走的也是 shell 通道，所以它的「限制后台活动」在这台机器上同样写不进去——这不是应用 bug，是 ROM 策略。

## 三、"停用"不等于"停止"

这是最容易误判的一条：

- `pm disable-user` 只阻止**新的启动**，已经在跑的进程会继续存活，直到被系统回收或重启。
- 实测：设备快连在停用后继续以 19~30 次/分的频率查 Wi-Fi，直到约 3 小时后进程才真正退出。

**停用后的标准动作**：立刻用 `ps -A -o PID,NAME | grep <包名片段>` 确认进程消失；没消失就补一次强行停止。脚本里的 `Invoke-DeviceCheck.ps1 -ProcessPattern` 就是干这个。

## 四、几个常见"看上去能改"的开关

| 开关 | 位置 | 实测作用 |
| --- | --- | --- |
| 显示实时网速 | `settings get system show_network_speed` | **有作用**：关掉后 SystemUI+Play 服务的 Wi-Fi 查询从 10.0 降到 5.2 次/分（−48%），全系统 Wi-Fi 查询 −42% |
| Wi-Fi 扫描始终可用 | `settings get global wifi_scan_always_enabled` | **无作用**：6.1 → 6.0 次/分。别为它牺牲定位精度 |
| 耗电行为控制 | 应用详情 › 耗电管理 | 只有「完全允许」「智能优化」两档，没有更严的档位 |
| 使用情况访问权限 | 设置 › 特殊权限 | 微信本就不在允许名单；且这个开关只管 `QUERY_USAGE_STATS`，不管 `getRunningAppProcesses` |
| 读取应用列表 | 应用 › 权限管理 › 读取应用列表 | ColorOS 自有开关，管的是已装应用列表（`GET_INSTALLED_APPS`），默认已是不允许 |

## 五、没有开关的那部分

| 接口 | 为什么不给开关 | 实际后果 |
| --- | --- | --- |
| `IActivityManager.getRunningAppProcesses` | 不是 AppOps op，是普通 binder 调用 | Android 5+ 只返回调用方自己的进程，拿不到他人应用列表；调用本身是浪费 |
| `IWifiManager.getConnectionInfo` | 读 Wi-Fi 状态不需要权限 | 任何应用都能读，只能靠削触发源（如实时网速） |

## 六、复验清单

换机型后按这个顺序验证，10 分钟能摸清边界：

```powershell
# 1. AppOps 能不能写
adb shell appops set com.tencent.mm RUN_ANY_IN_BACKGROUND ignore

# 2. 待机分组能不能写（写后必须回读）
adb shell am set-standby-bucket --user 0 com.tencent.mm restricted
adb shell am get-standby-bucket com.tencent.mm

# 3. 停用是否真的杀掉进程
adb shell pm disable-user --user 0 <pkg>
adb shell ps -A -o PID,NAME | findstr <pkg>
```