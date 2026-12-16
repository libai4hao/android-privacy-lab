# 隐私开销与来源分析

数据来源：明迹（Mingji，原揪咪）导出包 `{{EXPORT_DIR}}`

- 时间范围：`2026-12-14T10:00:00+08:00` → `2026-12-14T10:04:30+08:00`（共 4.5 分钟）
- 监测覆盖：4.0 分钟 / 1 个会话 / 1 次中断（sessions.csv）。默认按上面的记录跨度算频率，不是按覆盖分钟数。
- 记录规模：调用 65 次 / 20 行；权限访问 10 次 / 4 行；网络连接 3 个（sockets 求和） / 2 行
- 设备：未采集（本次分析没有可用的 adb 连接；跨机型对比前先补上机型与系统版本）

## 1. 调用量 Top 进程

| 进程 | 家族 | 调用次数 | 占比 | 行数 |
| --- | --- | --- | --- | --- |
| com.android.systemui | OPPO/ColorOS | 20 | 30.8 % | 5 |
| com.google.android.gms.persistent | Google | 20 | 30.8 % | 5 |
| com.tencent.mm:push | 腾讯 | 15 | 23.1 % | 5 |
| com.heytap.accessory | OPPO/ColorOS | 10 | 15.4 % | 5 |

## 2. 权限访问（按 op 类别）

| 类别 | 敏感 | 次数 | 允许 | 被拒/受限 | 行数 |
| --- | --- | --- | --- | --- | --- |
| 使用记录 | 是 | 6 | 0 | 6 | 1 |
| 位置 | 是 | 3 | 3 | 0 | 2 |
| 相机 | 是 | 1 | 0 | 1 | 1 |

> 「被拒/受限」= 1（忽略）、2（出错）、3（按权限处理）；0（允许）、4（仅前台允许） 计入允许。被拒计数说明应用在反复尝试，但没拿到数据。

## 3. 进程 × 权限访问（按 uid 对齐）

| 包名 | 进程 | 允许 | 被拒 | 被拒占比 | 主要类别 | 代理标签 |
| --- | --- | --- | --- | --- | --- | --- |
| com.tencent.mm | com.tencent.mm:push | 2 | 7 | 77.8 % | 使用记录（6） | — |
| com.heytap.accessory | com.heytap.accessory | 1 | 0 | 0.0 % | 位置（1） | — |

> 对齐键是 `uid`：`accesses.csv` 只有包名，`calls.csv` 只有进程名，uid 是两边唯一共有的标识。`（uid 共用）` 表示该 uid 上有多个包（如 `android.uid.system`），进程列只是该 uid 调用最多的那个，不代表这行就是它干的；`(无对应调用)` 表示调用层没有该 uid 的记录。`代理标签` 来自 `proxied=1` 的行：`attribution` 是系统替谁代打的标签，责任仍按 `package` 计。

## 4. 家族维度

| 家族 | 调用次数 | 访问次数 |
| --- | --- | --- |
| OPPO/ColorOS | 30 | 1 |
| Google | 20 | 0 |
| 腾讯 | 15 | 9 |

## 5. 稳态轮询榜

| 进程 | 接口方法 | 频率 | 间隔中位数 | 后台占比 |
| --- | --- | --- | --- | --- |
| com.android.systemui | IWifiManager.getConnectionInfo | 4.4 次/分 | 60.0 s | 40 % |
| com.google.android.gms.persistent | IWifiManager.getConnectionInfo | 4.4 次/分 | 60.0 s | 0 % |
| com.tencent.mm:push | IActivityManager.getRunningAppProcesses | 3.3 次/分 | 60.0 s | 100 % |
| com.heytap.accessory | IWifiManager.getConnectionInfo | 2.2 次/分 | 60.0 s | 0 % |

> 频率 = 调用次数 ÷ 记录首尾跨度；间隔中位数为相邻两行时间差的中位数。轮询榜只表示「有规律地重复」，不等于「有危害」。换口径会让历史报告不可比，比较时先确认两边的口径。

## 6. 网络连接（按字节，raw/connections.csv）

| 应用 | 上行 | 下行 | 其中后台上行 | 并发 socket 数 |
| --- | --- | --- | --- | --- |
| com.tencent.mm | 8.5 KB | 4.3 KB | 8.5 KB（100 %） | 3 |

> 这些数字是 `connections.csv` 每次快照的累加：同一个长连接会在相邻快照里重复出现，只能看量级和前后对照，不能当流量账单。`后台上行` 是 `sent_in_background_bytes` 的合计，用来区分「连着」和「在后台还往上发」。

## 7. 域名查询（raw/dns.csv）

| 域名 | 应用 | 查询次数 |
| --- | --- | --- |
| connectivitycheck.gstatic.com | com.heytap.accessory | 3 |
| rmonitor.qq.com | com.tencent.mm | 2 |
| oth.str.mdt.qq.com | com.tencent.mm | 1 |

> 来自本地转发器看到的查询，私有 DNS / DoH 会绕过它——这里为空不代表没联网。

## 8. 进程拉起（raw/process_starts.csv）

| 进程 | 拉起次数 | 主要原因 |
| --- | --- | --- |
| com.tencent.mm:push | 2 | broadcast（2） |
| com.heytap.accessory | 1 | started-service（1） |

> 拉起原因是系统给的（broadcast / content provider / started-service 等），不是应用自述。冷启动次数多的应用，改后台策略的收益最大。

## 9. 监测启停（raw/monitor_events.csv）

| 事件 | 次数 |
| --- | --- |
| start | 2 |
| stop | 1 |

| 原因 | 次数 |
| --- | --- |
| launch | 2 |
| apk_changed | 1 |

> 这一节只解释「数据为什么断」，不产生结论：`stop` 前后的样本不可比，做 A/B 时窗口要避开中断点。

## 10. 重点关注接口

| 关注点 | 接口方法 | 调用次数 | 占比 |
| --- | --- | --- | --- |
| Wi-Fi 状态查询 | IWifiManager.getConnectionInfo | 50 | 76.9 % |
| 运行中进程枚举 | IActivityManager.getRunningAppProcesses | 15 | 23.1 % |

## 11. 已知行为特征

- **com.android.systemui**（基名合计 20 次）：SystemUI：状态栏网络图标与「显示实时网速」驱动，关掉实时网速可减半
- **com.google.android.gms.persistent**（基名合计 20 次）：Play 服务：与 SystemUI 成对取样（时间戳完全同步），不是独立轮询
- **com.tencent.mm**（基名合计 15 次）：微信：后台大量调用 getRunningAppProcesses，该接口拿不到他人应用列表，属空转
- **com.heytap.accessory**（基名合计 10 次）：设备快连：前台服务双线程按秒级频率查 Wi-Fi 状态，停用后需确认进程真的退出（停用只挡新启动）

## 12. 可动作性（只列已知进程）

| 进程 | 调用次数 | 可动作性 |
| --- | --- | --- |
| com.heytap.accessory | 10 | 可停用 pm disable-user，停用后必须回读进程；实测进程会拖约 3 小时才退出 |
| com.android.systemui | 20 | 无独立开关；改 settings put system show_network_speed 0，实测 Wi-Fi 查询 -48% |
| com.google.android.gms.persistent | 20 | 无开关；与 SystemUI 属同一事件，整改收益只算一份 |
| com.tencent.mm | 15 | 后台限制写不进去（appops set / set-standby-bucket 均被 ROM 拒绝），只能削触发源 |

> 只覆盖 `categories.psd1` 的 KnownPollers，不推断未知进程。动作都要回读确认（见 docs/ColorOS-权限边界.md）。

## 13. 调用维度：state

| state | 调用次数 | 占比 | 行数 |
| --- | --- | --- | --- |
| fgsvc | 30 | 46.2 % | 10 |
| bg | 23 | 35.4 % | 7 |
| top | 12 | 18.5 % | 3 |

