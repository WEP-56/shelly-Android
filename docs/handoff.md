# Shelly Android Handoff

更新日期：2026-08-28

这份文档供下一个会话直接接手。用户已经在 Android 真机上验证当前 SSH 与
xterm 终端切片，反馈为“无任何问题”。仓库为
<https://github.com/WEP-56/shelly-Android>，主分支 `main`。

## 先读这些文件

1. `AGENTS.md`：产品边界、安全规则、验证限制和 `example/` 使用规则。
2. `docs/functional-spec.md`：产品行为和交互约束。
3. `docs/implementation-todo.md`：纵向切片清单；第 2 至第 9 节已完成。
4. `example/README.md`：ServerBox 参考快照的来源、许可证和建议阅读顺序。

不要把 `example/` 当作项目模板、path dependency 或可运行工程。它是只读参考，
ServerBox 主体为 AGPL-3.0；其中 `packages/xterm` 和 `packages/dartssh2` 保留
各自许可证。

## 已完成范围

### 持久化与安全

- SQLite 数据库、迁移和普通设置持久化已接入 `lib/core/storage/`。
- 密码、私钥和 passphrase 使用 `flutter_secure_storage`，不进入 SQLite、日志或
  终端输出。
- 主机 CRUD 已由 `HostProfile`、`HostRepository` 和 `HostController` 驱动。
- Settings 的主题、终端字体、光标闪烁、保持活动等设置可重启恢复。
- 快捷键顺序可在 Settings 中拖拽调整并持久化到 `AppSettings.extraKeys`。

### SSH

- `dartssh2` 连接、密码认证、无口令/有口令私钥认证已可用。
- 未知主机显示 host、port、算法和 SHA256 指纹，用户明确同意后保存。
- 已保存指纹变化会阻断连接；没有自动忽略入口。
- DNS、网络、握手、认证、host key、shell 和 session 错误均映射为
  `SshFailure`，页面提供失败状态、重试和返回。
- `SshSessionController` 统一拥有连接、shell、订阅、取消令牌和清理流程；页面不
  直接持有 `SSHClient` 或 shell。

关键文件：

- `lib/core/ssh/ssh_connection_factory.dart`
- `lib/core/ssh/ssh_session_controller.dart`
- `lib/core/ssh/ssh_models.dart`
- `lib/core/ssh/known_host_repository.dart`

### 连接稳定（`docs/new-todo.md` 第 1 节，2026-08-21）

针对用户现象"打开侧边栏操作一会儿 SSH 就断开"，1.1–1.6 全部完成：

- **不再依赖 dartssh2 的 keepalive**。工厂不再传 `keepAliveInterval`：3.3.0 的
  `SSHKeepAlive` 用 `catch (_)` 吞异常，`ping()` 等回包也没有超时，一次丢包之后
  永远不再 ping，只制造流量、从不报告断线。心跳与判死统一在
  `lib/core/ssh/ssh_health_monitor.dart`：`ping().timeout(10s)`，30s 一次，连续
  3 次失败才判定掉线；前台恢复和文件抽屉关闭时补一次 `check(immediate: true)`
  （阈值降为 2，中间隔 3s 再补一次），`_checking` + `_epoch` 防重入与防陈旧回调。
- **自动重连真的接上了**。`AppSettings.autoReconnect` → `SshSessionController`，
  1s→2s→4s→8s（±20% 抖动）最多 4 次；退避算法抽到
  `lib/core/retry/backoff_policy.dart`，`AgentRetryPolicy` 改为继承它。重连复用同
  一个 `HostProfile` 和已信任指纹，`credential`/`hostKey`/`authentication` 阶段永
  不重试；只有连过一次的会话才自动重连，配错的主机快速失败。重连**不清屏**，只往
  输出流写一行 `[Shelly] …` 提示；次数耗尽落到 `failed` 并写明"已尝试自动重连 N
  次仍未成功"。清屏只保留给手动"重试"。
- **抖动不再被升级成断开**。resize 失败只警告一次并记住期望尺寸，下次尺寸变化或
  重连后补发（补发成功再记一条），不动连接状态；写入失败向调用方 `rethrow` 并触发
  一次即时健康检查。只有 `connection.done` / 流 onError / 心跳判死才进 `failed`；
  远端正常关闭（用户 `exit`）停在 `disconnected` 且不重连。
- **SFTP 通道由会话持有**。浏览通道全局唯一（`openBrowseSftpSession()`，含在途去
  重），抽屉关闭只丢 UI 状态；传输任务用独立通道并在 `finally` 里
  `await closeSftpSession(...)`（5s 超时、失败记录）；`maxSftpChannels = 5` 内部计
  数，超限给可读错误而不是等服务器的 `MaxSessions` 拒绝；开通道本身有 15s 超时，
  超时后迟到打开的通道也会被关掉。
- **可观测性**。`lib/core/diagnostics/app_log.dart` 四级日志（上限 200 条，仅
  debug 构建额外 `debugPrint`）+ `lib/core/ssh/ssh_connection_event.dart` 每会话
  80 条连接事件环形缓冲。两者都**只记异常类名，不记异常消息、命令内容、路径和任何
  密钥**。UI 入口：`lib/features/terminal/connection_diagnostics_sheet.dart`，从服
  务器状态弹窗底部（状态读取失败时也能点）和断开/失败遮罩进入，可一键复制。
- **息屏**。`wakelock_plus: ^1.5.2` +
  `lib/core/system/wakelock_coordinator.dart`（按持有者 token 引用计数，全局开关和
  终端页各持一个，互不误伤）。设置"连接"分组新增"终端保持屏幕常亮"（默认开）和
  "全局常亮"（默认关）。Android 上它只是 `FLAG_KEEP_SCREEN_ON`，不需要 `WAKE_LOCK`
  权限，manifest 未改。真正的后台存活仍属 `new-todo` 第 2 节，未做。

新增文件：`lib/core/diagnostics/app_log.dart`、`lib/core/retry/backoff_policy.dart`、
`lib/core/ssh/ssh_connection_event.dart`、`lib/core/ssh/ssh_health_monitor.dart`、
`lib/core/system/wakelock_coordinator.dart`、
`lib/features/terminal/connection_diagnostics_sheet.dart`。

### 后台增强与多会话（`docs/new-todo.md` 第 2 节，2026-08-28）

这一节把 Shelly 从"一个页面一条连接"改成"进程持有多条连接、页面只是视图"，2.1–2.4
全部完成。**这是本轮最大的架构改动，接手前先读懂这一小节。**

会话所有权（2.1 第 4 条 + 2.2）：

- `lib/core/session/ssh_session_registry.dart` 是全进程唯一的会话表。
  `SshSessionEntry` 持有 `HostProfile`、`SshSessionController`、
  `TerminalSessionAdapter`（终端缓冲）、`startedAt`、`historySessionId`、
  `hasUi`、`tmuxSession`/`tmuxAvailable`。`start(host)` 幂等（已在跑就返回原
  entry），`stop(hostId)` 是**唯一**的释放路径，`stopAll()` 供通知动作和
  `paused` 使用。
- 注册表在 `ShellyApp._initialize()` 里创建，`applySettings()` 跟着设置变化走。
  host key 确认和 tmux 选择器改由 `_navigatorKey` 弹出（
  `lib/ui/host_key_prompt.dart`、`lib/ui/tmux_session_sheet.dart`）——会话已经不属于
  某个页面，不能再依赖页面的 `BuildContext`。拿不到 context 时 host key 一律返回
  `false`，**没人回答不等于信任**。
- 命令历史记录搬进注册表（`_recordCommand` + `entry.historySessionId`），所以没有
  UI 的会话照样记历史。`TerminalSessionAdapter.onInputError` /
  `onCommandSubmitted` 由 `final` 改为可写字段：适配器比页面活得久，页面挂载时挂
  钩、销毁时置空。
- 设备列表（`server_list_view.dart`）右侧多了启动/停止按钮和状态点，副标题在会话运
  行时显示 `state.label`；点卡片仍是进终端。删除设备前先 `stop()`，否则通知里会留
  下一台已经不存在的主机。`home_shell.dart` 用
  `Listenable.merge([_hosts, sessions])` 让两个 tab 都跟着注册表刷新。
- **终端页返回不再断开连接**。`terminal_screen.dart` 现在是
  `TerminalScreen(entry:, sessions:)`：返回键依次收键盘 → 关菜单 → 关 Agent 面板 →
  退出页面，会话继续跑。页面里原来的 `SshSessionController` 构造、host key 对话框、
  历史记录和"确认断开"对话框都删掉了。它监听注册表，会话被别处停掉（设备列表的停
  止、通知里的断开）时自动 `pop`。

前台服务（2.1 前 3 条）：

- `android/app/src/main/kotlin/com/wep56/shelly_android/SessionForegroundService.kt`：
  全程用 `NotificationCompat` / `NotificationChannelCompat` / `ServiceCompat`，所以
  没有一处 API level 分支。单会话通知显示主机名 + `user@host:port` + 状态，带
  `setUsesChronometer` 计时和"断开"动作；多会话走 `InboxStyle`，超过 5 条折叠成
  "还有 N 个会话"，两种布局都带"全部断开"。`setOngoing` + `setOnlyAlertOnce`。
- **权限被拒绝时优雅退化**：`notificationsAllowed()` 同时看 API 33+ 的运行时授权和
  `areNotificationsEnabled()`；不满足就在 `onStartCommand` 里直接 `stopSelf()`，绝不
  在没有通知的情况下调 `startForeground`。Dart 侧
  `SshSessionRegistry.notificationPermissionMissing` 置位，设置页多出一行"后台保持
  连接未生效"。**不要**为了"让开关看起来生效"去掉这个分支。
- 通知动作走 `PendingIntent.getService` → 同进程
  `sendBroadcast(...setPackage(packageName))` → `MainActivity` 里用
  `ContextCompat.RECEIVER_NOT_EXPORTED` 注册的接收器 → `channel.invokeMethod`。这样
  点"断开"不会把应用拽到前台，也没有对外暴露的组件。
- 方法通道 `com.wep56.shelly_android/background`（
  `lib/core/background/background_service_channel.dart` ↔ `MainActivity.kt`）：
  Flutter→原生 `startService` / `stopService` / `updateSessions(payload)` /
  `isServiceRunning` / `hasNotificationPermission` /
  `requestNotificationPermission`；原生→Flutter `disconnectSession` /
  `stopAllConnections`。`requestNotificationPermission` 在 API < 33 上返回 false
  （没有可申请的东西），API 33+ 走 `ActivityCompat.requestPermissions` +
  `onRequestPermissionsResult` 完成挂起的 `MethodChannel.Result`。
- payload 只有 `{"sessions":[{id,title,subtitle,startTimeMs,status}]}`，由
  `SshSessionEntry.toNotificationJson()` 生成，原生也只读这五个字段。**通知会出现在
  锁屏上，所以永远不放命令、路径、目录或任何密钥。**
- `_sync()` 用 `_syncing`/`_syncQueued` 串行化（照
  `WakelockCoordinator._drain()` 的写法），`_lastPayload` 去重；开关关闭或会话为空
  时只调 `stopService()`，**权限查询和申请都在这个分支之后**，所以关着开关时一次通
  知权限都不会申请。

生命周期（2.3）：

- 终端页 `resumed`：`entry.hasUi = true` + `session.checkHealth()` + 恢复终端焦点；
  `paused`：`entry.hasUi = false`。注册表在 `resumed` 时给所有 `hasUi == false` 的
  会话补一次 `checkHealth()`，后台里死掉的连接不会在设备列表上继续显示"已连接"。
- **2.1 第 4 条和 2.3 第 2 条字面上冲突**（一个说返回不断开，一个说离开终端页由开关
  决定），取舍是：**返回键一律不断开**，开关管的是"应用退到后台"——关时 `paused`
  触发 `stopAll()`（对齐 2.5 的"关闭开关后回桌面即断开"），开时保留连接并由前台服务
  托管。后续不要按字面把返回键断开加回来。
- 自愈：服务一律 `START_NOT_STICKY`（会话只存在于本进程，被系统重建的服务只可能显
  示死会话），注册表构造时无条件先 `stopService()` 一次，清掉上一个进程留下的通知。

tmux（2.4）：

- `lib/core/tmux/tmux_commands.dart` + `tmux_launcher.dart`，注册表在
  `→ connected` 状态迁移上触发。比 `example` 简单一层：`tmux new-session -A -s <name>`
  一条命令就是"有则接入、无则新建"，活动窗口由 tmux 自己恢复，所以**不需要**
  `tmux_launch_plan.dart` 那套 window index 状态。
- 重连时用 `entry.tmuxSession` 记住的会话名直接接入，不再弹选择器——后台重连时弹
  sheet 是没人看得见的。
- 远端没有 tmux（`command -v tmux` 为空）时写一行"远端没有安装 tmux，已退回普通
  shell。"并把 `entry.tmuxAvailable` 置 false，重连不再重复探测。为此
  `SshSessionController._emitNotice` 改名为公开的 `emitNotice`。
- `list-sessions` 的 stderr 被**故意**忽略：没有 server 在跑时 tmux 往 stderr 写
  "no server running"，那是正常答案不是失败。

设置项：`AppSettings.backgroundService = false`、`tmuxAuto = false`、
`tmuxShowSelector = true`、`tmuxSessionName = 'shelly'`，都随 JSON 持久化。UI 在
设置 → 连接（后台保持连接 + 未生效提示）和新的 tmux 分组。

新增文件：`lib/core/session/ssh_session_registry.dart`、
`lib/core/background/background_service_channel.dart`、
`lib/core/tmux/tmux_commands.dart`、`lib/core/tmux/tmux_launcher.dart`、
`lib/ui/host_key_prompt.dart`、`lib/ui/tmux_session_sheet.dart`、
`android/app/src/main/kotlin/com/wep56/shelly_android/SessionForegroundService.kt`。
改动文件：`AndroidManifest.xml`、`MainActivity.kt`、`lib/app/models.dart`、
`lib/app/shelly_app.dart`、`lib/core/ssh/ssh_session_controller.dart`、
`lib/core/terminal/terminal_session_adapter.dart`、
`lib/features/home/home_shell.dart`、`lib/features/servers/server_list_view.dart`、
`lib/features/settings/settings_view.dart`、
`lib/features/terminal/terminal_screen.dart`。

### xterm 与远程 shell

- `TerminalScreen` 已移除隐藏 `TextField`、临时输出列表、手写 prompt 和闪烁光标。
- xterm 通过应用自有适配器接入：
  - `lib/core/terminal/terminal_session_adapter.dart`
  - `lib/core/terminal/terminal_input.dart`
- stdout/stderr 先做流式 UTF-8 解码，再按约 16ms 批量写入 xterm，避免每个 chunk
  重建整页。
- PTY 初始尺寸取 `TerminalView` 尺寸；旋转或尺寸变化调用 SSH
  `resizeTerminal`，包含字符和像素尺寸。
- xterm 负责 ANSI、颜色、中文宽字符、组合输入、交替屏幕和全屏程序。
- 复制、全选、粘贴、Android IME Enter/删除和选择工具栏已接入。
- Ctrl/Alt 支持单次和锁定；Esc、Tab、Home、End、PgUp、PgDn、方向键和 shell
  字符通过 `Terminal.keyInput` / `Terminal.paste` 发送真实控制序列。
- 导航键长按重复；Agent 输入聚焦时终端被置为 read-only，快捷键不会写入远端。
- 远端 channel 完成时会短暂等待 stdout/stderr drain，避免丢失“输出后立即退出”
  的最后一行。

### xterm 依赖来源

`pubspec.yaml` 没有使用 pub.dev 的普通版本，而是固定使用参考项目同源的 MIT
分支：

```yaml
xterm:
  git:
    url: https://github.com/lollipopkit/xterm.dart.git
    ref: 3c53a85131794854f2d3fb5d19a700bbb337e173
```

原因是该分支包含参考项目验证过的 Android IME、选择工具栏、粘贴、焦点和长按键
处理。不要改回 pub.dev `xterm: ^4.0.0`，除非先重新验证中文输入、删除、粘贴、
选择和全屏程序。

## 已完成验证

代理侧完成：

- `dart format`：所有本次修改的 Dart 文件。
- `flutter analyze`：当前结果为 `No issues found!`。

用户在 Android 真机已验证无问题：

- SSH 密码和私钥连接、未知指纹确认、变更指纹阻断、错误密码和重试。
- `vim`、`tmux`、`less`、`top`。
- Ctrl+C、Tab 补全、方向键、PgUp/PgDn、快捷键长按。
- 中文输入、复制、全选、粘贴。
- 横竖屏旋转和 PTY resize。
- Agent 聚焦时终端快捷键隔离。

用户已完成 SFTP 真机验证；当前确认无问题：

- 真实远程目录加载、进入目录、返回上级、刷新、搜索和排序。
- 文件属性、文本预览、新建目录、重命名、复制路径和删除确认。
- 上传队列、下载队列、暂停、恢复、取消、重试、进度和速度显示。
- 下载使用 Android 文件选择器选择保存目录；覆盖冲突支持覆盖、重命名和跳过。
- 修复文件抽屉小屏底部 overflow；操作菜单可滚动，抽屉宽度和标题布局响应式调整。
- 关闭文件抽屉不会取消传输；传输失败或取消不会留下半文件。

按照 `AGENTS.md`，代理没有自行运行 `flutter test`、Gradle/release build 或管理
模拟器；后续会话也不要默认扩大验证范围。

`new-todo` 第 2 节（2026-08-28）代理侧跑了：`dart format lib`、`flutter analyze`
（`No issues found!`）、`flutter build apk --debug`（成功，用来确认 Kotlin 服务和
manifest 能编过）和 `flutter test`（1 个既有测试通过）。前台服务、通知、后台存活、
多设备并行和 tmux 的**行为**一项都没有在真机上验证过。

第 9 节 Agent 切片的代理侧检查结果（2026-08-20）：

- `dart format lib`、`flutter analyze`（含 `test/`）：`No issues found!`。

用户已在 Android 真机走完本文件末尾的第 9 节测试清单，确认已测试、已验证：

- Provider 增删改、默认切换、保留/替换/清除 API Key、错误 endpoint 的可读报错。
- 流式输出、流式中停止、断网后的重试与报错。
- 全部 read 工具：terminal_snapshot、session_status、history_query、
  sftp_list/stat/read_text、server_status、web_search（含关闭后明确不可用）。
- request_commands 审批：逐条批准、整批拒绝、危险命令拆条与风险说明、大输出截断、
  面板收起时新审批自动展开一次、执行中停止。
- 会话新建、切换、恢复、跨设备会话管理（重命名/删除/清空）、删除设备后的占位、
  杀进程重开后的持久化。
- 安全回归：数据库里只有 `credential_ref`；拒绝索取 API Key 与私钥；拒绝关闭
  host key 校验；logcat 无任何密钥或密码。

真机测试中发现并已修复的两个缺陷：

- endpoint 拼接会重复版本段，`https://x/v1` 被拼成 `https://x/v1/v1/messages`，
  网关返回 404。修复见 `AgentProviderConfig.resolveRequestUrl`，同时表单和列表会
  显示实际请求地址，失败 detail 也带上该地址和网关错误文本。
- 审批卡里修改命令后抛 `'_dependents.isEmpty': is not true`（修改本身已生效）。
  原因是 `showDialog` 一 await 返回就 `dispose()` 了 `TextEditingController`，
  而对话框子树还在做退出动画。现在对话框自己持有 controller 并在自己的
  `dispose()` 里释放；`showAgentCommandEditor` 和会话重命名（两处重复实现已合并为
  `showAgentSessionTitleDialog`）都改成了这种写法。用户将手动重测“修改命令”。

后续新增此类对话框时不要再在 `await showDialog(...)` 之后直接 dispose controller。
2026-08-28 又在“默认会话名”上踩了同一个坑（`ChangeNotifier was used after being
disposed`，随后设置页整屏红并抛 `'child.owner == owner': is not true`），于是把单行
文本输入统一抽到 `lib/ui/text_prompt_dialog.dart` 的 `promptForText`：对话框自己持有
controller。设置页 tmux 会话名、SFTP 新建/重命名、Agent 会话重命名都走它，**新增单行
输入框请直接复用，不要再写第四份**。用户已在真机重测这两个报错，确认修复，并据此验收
第 2 节。

## 当前明确未完成工作

第 8 节服务器状态、第 9 节 Agent Provider 与工具循环、第 10 节工作规范/搜索/应用锁
都已完成；下一个切片从 TODO 第 11 节开始：生命周期与发布前清理。

- `SnippetRepository`、`HistoryRepository` 已接入 SQLite；便签支持搜索、编辑、
  置顶、删除、标签和设备范围，历史支持搜索、置顶、删除、清空和转为便签。
- 便签插入只写终端输入；便签/历史运行均先确认，再发送完整命令。
- 成功发送 Enter 后记录 host、时间、session 和命令文本；无法可靠取得退出码时保存
  `null`。历史有单条输出摘要上限和最多 2000 条非秘密记录的清理策略。
- 使用控制编辑、Tab 补全等无法可靠还原最终命令行的输入会跳过自动历史记录，避免
  把错误文本写入历史。

### SFTP 文件与传输

- `SshSessionController` 统一创建和清理独立 SFTP channel；文件抽屉和传输任务不
  直接持有 raw `SSHClient`。
- 文件抽屉已支持真实目录加载、搜索、排序、进入目录、返回上级、属性、文本预览、
  新建目录、重命名、复制路径和删除确认。
- 上传使用 Android 文件选择器；下载使用用户可见保存位置。覆盖冲突提供覆盖、
  重命名和跳过选择。
- 传输 controller 支持队列、并发上限 2、暂停、恢复、取消、重试、进度和速度；传输
  使用临时文件，完成后才替换目标。关闭文件抽屉不会取消传输。
- Android `FilePicker.saveFile()` 不支持无 bytes 的大文件保存，因此下载改为选择
  目录后由传输 controller 流式写入目标文件；不要恢复 `saveFile(bytes: ...)` 方案。

### 服务器状态

- `ServerStatusService` 通过当前 SSH 连接创建独立 exec channel，按需读取一次
  Linux 状态快照，不写入交互式终端，也不做后台持续轮询。
- 状态弹窗显示真实主机名、系统、CPU、内存、根磁盘、负载和 uptime；发行版或
  内核缺少字段时逐项显示“不可用”。
- 请求有 12 秒整体超时，支持关闭取消、失败重试和手动刷新；关闭状态弹窗只清理
  独立命令 channel，不影响终端 shell。

### Agent Provider 与工具循环

Provider 与传输：

- `AgentProvider`（`lib/features/agent/provider/agent_provider.dart`）是统一接口，
  只向上层发 `AgentEvent`：textDelta、status、toolCallDelta、toolResult、usage、
  completed、cancelled、error（`domain/agent_event.dart`，sealed class）。
- 两个真实适配器：`messages_provider.dart`（Anthropic Messages 协议）和
  `responses_provider.dart`（OpenAI Responses 协议）。两者都消费真正的流式响应，
  逐 delta 上抛，不等整包。
- SSE 由 `sse_decoder.dart` 按行/事件结构化解码，data 段交给 `agent_json.dart` 做
  带类型的读取（`stringOrNull`、`mapOrNull` 等），没有字符串切割猜字段。
- `provider_transport.dart` 负责 endpoint、header、超时、取消和 HTTP 错误映射；
  `agent_retry.dart` 做最多 10 次指数退避重试，只重试 429/5xx/网络类错误，
  4xx 与用户取消不重试。
- Provider 设置项：name、protocol、endpoint、model、timeout、maxLoops、
  maxOutputTokens、API Key、默认选择（`domain/agent_provider_config.dart`）。
- API Key 只存 `flutter_secure_storage`，SQLite 里只有 `credential_ref`；
  key 只在构造请求头时读取，不进日志、不进终端、不进模型上下文。表单里
  `null` 表示保留原 key，非空字符串表示替换，`''` 表示清除。
- endpoint 拼接规则见 `AgentProviderConfig.resolveRequestUrl`：裸主机补
  `/v1/<leaf>`，已带版本段的基地址（`.../v1`、`.../v2`）只补 `/<leaf>`，已经是完整
  路径的原样使用。不要改回无条件追加 `/v1/...`，那会把 `https://x/v1` 拼成
  `https://x/v1/v1/messages` 并被网关判为 404。
- Provider 表单和列表都显示实际会 POST 的完整地址；非 2xx 失败的 detail 里也带这个
  地址（去掉 query）和网关返回的错误文本，面板上会连同 message 一起显示。
- 目前只支持 Messages 和 Responses 两种协议。只实现 `/v1/chat/completions` 的中转
  网关会对这两个路径返回 404，需要时要另加一个 Chat Completions 适配器。

工具：

- Read 工具（`tools/read_tools.dart`、`tools/sftp_tools.dart`、
  `tools/web_search_tool.dart`）：`terminal_snapshot`、`session_status`、
  `history_query`、`sftp_list`、`sftp_stat`、`sftp_read_text`、`server_status`、
  `web_search`。
- 工具拿不到 `SSHClient`、shell、SFTP client 或任何凭据：只能通过
  `domain/agent_runtime_bridges.dart` 定义的窄接口，实现在
  `data/agent_*_runtime.dart`。
- `web_search` 由应用发请求并注入结果，搜索 key 同样只在安全存储里，模型看不到。
- 所有工具输出都过 `application/tool_output.dart` 做字符数与行数截断，超限会显式
  标注被截断，不静默丢内容。

Write 工具与审批：

- 唯一写工具是 `request_commands`（`tools/request_commands_tool.dart`）：参数为一条
  或多条完整命令、原因和预期结果。
- 调用后进入 `pendingApproval`，`presentation/agent_approval_card.dart` 展示目标设备
  和每条原始命令，可逐条批准、整批批准或拒绝。编辑命令走
  `domain/agent_command_approval.dart` 的新记录路径，原记录作废。
- 批准前不会向 shell 写入任何字符；拒绝和取消都作为 tool result 回到 loop。
- 批准后由终端 runtime 执行并采集受限输出作为 tool result。命令在交互式 shell 里
  运行，没有可靠退出码，因此结果里不伪造退出码。
- `application/agent_loop.dart` 限制每轮 24 步、15 分钟、约 400 KB 上下文；用户停止
  会取消 HTTP stream 和正在跑的工具任务。
- `application/agent_system_prompt.dart` 把产品硬边界放在最前、用户工作规范放在
  最后，规范不能覆盖只读与审批规则。
- 只展示 Provider 明确给出的状态摘要（status 事件），不展示私有思维链。

UI 接入：

- 终端页：`presentation/agent_panel.dart` 由真实 `AgentController` 驱动；顶部按钮
  可新建会话、切换会话（`agent_session_sheet.dart`）。收到新的
  `pendingApproval` 时，即使面板是收起状态也会自动展开一次。
- 设置页：`presentation/agent_settings_section.dart` 提供 Provider 管理、工作规范、
  Web Search 和跨设备会话管理（`agent_sessions_admin_sheet.dart`，可重命名、
  删除、清空，按设备分组）。
- 会话与消息落在 SQLite（`agent_sessions`、`agent_messages`），每台设备最多 50 个
  会话。

之后依次是第 11 节生命周期和发布前清理，以及第 12 节正式版本发布。

### 应用锁（第 10 节，2026-08-21）

工作规范：

- 全局 `AGENTS.md` 式工作规范在第 9 节就已经完整落地，本次只是补勾 TODO：
  `AgentSettingsRepository.loadWorkSpec/saveWorkSpec` →
  `presentation/agent_work_spec_sheet.dart` → `AgentController.load()` /
  `reloadSettings()` → `AgentSystemPrompt.build(workSpec: ...)`，硬边界始终在
  prompt 最前、用户规范在最后。
- 用户已把 TODO 里“与单设备覆盖，明确合并优先级”一句删掉，所以**不做**单设备覆盖，
  只有全局一份。后续不要再按“未完成项”把它加回来。

模型与文件：

- `lib/core/security/app_lock_settings.dart`：`AppLockScope`
  （`appStartup`、`agentPanel`、`providerKey`、`hostCredentials`）、每个 scope 的中文
  标签/说明/验证理由，以及 `AppLockSettings{enabled, scopes, grace}`。它是
  `AppSettings.lock`，用扁平键持久化（`biometric`、`lockScopes`、
  `lockGraceSeconds`），`biometric` 沿用旧键所以老数据不会丢。
- `lib/core/security/app_lock_authenticator.dart`：包住 `local_auth`，返回
  `AppLockGranted` / `AppLockDenied(message, canRetry, canDisable)`，另有
  `probe()` 报告设备是否可验证。
- `lib/features/security/application/app_lock_controller.dart`：锁状态、grace、
  当前打开的受保护界面、生命周期和返回键。
- `lib/features/security/presentation/app_lock_gate.dart`：全屏遮罩
  `AppLockGate` 和给各入口用的 `ensureAppLockUnlocked(context, controller, scope)`。
- `lib/features/security/presentation/app_lock_sheet.dart`：设置页的“应用锁”面板
  和 `describeAppLock()` 摘要。

四个入口：

- 启动 / 后台超时：`ShellyApp` 在 `MaterialApp.builder` 里挂 `AppLockGate`，所以遮罩
  也覆盖已 push 的终端页，且不会 unmount 它——SSH 会话和传输在锁屏期间继续活着。
- 打开 Agent：`terminal_screen.dart` 的 `_openAgent()`（`_toggleAgent` 只做分发）。
- 查看 Provider Key：`agent_settings_section.dart` 的 `_openProviders()`。
- 查看私钥：`server_list_view.dart` 的 `_editServer()`。只保护**已保存设备**的编辑
  入口，新建设备不需要验证。

注意“查看私钥/Key”在本应用里不等于显示明文：编辑页和 Provider 表单从来不回显已存的
密钥，所以能守的边界是“打开可以覆盖这些密钥的界面”，不要为了对上字面意思去加一个
回显明文的入口。

失败处理（不用“验证成功”兜底）：

- local_auth 3.x 在 Android 上不会返回 false，所有失败都抛
  `LocalAuthException`。`AppLockAuthenticator._describe` 把每个
  `LocalAuthExceptionCode` 映射成不同的中文提示，并给出 `canRetry` / `canDisable`。
- `LocalAuthExceptionCode` 官方声明为 non-exhaustive，所以 `deviceError`、
  `unknownError` 和未来新增的 code 一律走 `_ =>` 兜底，提示里带上 code 名，
  不静默放行。
- 没有硬件、没录入、也没有设备凭据时给的是“关闭应用锁并继续”，不是自动解锁。
- 防锁死策略：**开启**应用锁必须先验证成功一次；**关闭**永远不需要验证。传感器坏了
  还能进应用是有意为之，面板底部也写了这一点。

后台重新锁定：

- `AppLockSettings.grace` 可选立即 / 30 秒 / 1 分钟 / 5 分钟 / 15 分钟。
- 离开前台的时刻记在 `_leftAt`（`inactive` 不算离开，通知栏下拉不会触发锁定）；
  回到前台超过 grace 就丢掉解锁凭证，并在“打开应用”被保护或**当前有受保护界面开着**
  时升起遮罩。所以即使不勾“打开应用”，把 Agent 面板或 Provider 页留在前台再切走，
  回来也会重新验证。
- 界面开关由 `markSurfaceOpen/markSurfaceClosed` 记账，必须成对调用；终端页用
  `_agentSurfaceMarked` 保证重复打开不会记重复。
- grace 内的一次成功解锁会被复用（`_hasFreshUnlock`），解锁应用后立刻开 Agent 只验证
  一次；选“立即”时每个界面都会重新验证。
- 验证过程中（`_authenticating`）忽略生命周期变化——设备凭据回退会拉起系统 activity
  并把应用切到后台，否则会自己把自己锁掉。

平台前置条件（改动 Android 目录时不要退回去）：

- `MainActivity` 必须是 `FlutterFragmentActivity`，androidx.biometric 的提示是
  fragment。
- `res/values/styles.xml` 和 `values-night/styles.xml` 的主题父级必须是
  `Theme.AppCompat.*`，并显式依赖 `androidx.appcompat:appcompat:1.7.0`
  （`android/app/build.gradle.kts`）：local_auth 只带 androidx.biometric，而
  minSdk 24 覆盖的 API ≤ 28 上没有 AppCompat 属性会直接崩。
- `AndroidManifest.xml` 已申请 `USE_BIOMETRIC`（normal 权限，无运行时弹窗）。
- `AppLockController` 在 `ShellyApp.initState` 里第一句创建，必须早于
  `WidgetsApp` 注册 observer：`handlePopRoute` 按注册顺序停在第一个返回 true 的
  observer 上，晚注册就拦不住锁屏时的返回键（`didPopRoute() => _locked`）。不要把它
  改成字段上的 `late final ... = ...`，那样会推迟到 `MaterialApp.builder` 里才创建。
- 遮罩挂在 `MaterialApp.builder`：那里能拿到 `Theme` 和 `ScaffoldMessenger`，但
  Navigator 是它的**后代**，所以遮罩内不能 `showDialog`/`Navigator.of`；“关闭应用锁”
  因此做成两步确认按钮而不是对话框。

## 下一会话建议开工顺序

1. 阅读本文件、`AGENTS.md`、`functional-spec.md` 和 **`docs/new-todo.md`**。
   `docs/implementation-todo.md` 已归档，第 2–12 节都已完成，只作历史记录。
2. `docs/new-todo.md` 第 1 节“连接稳定”**已在 2026-08-21 完成**（1.1–1.6，实现见上文
   “连接稳定”小节），但 1.7 的真机验收还没做，等用户按“`new-todo` 第 1 节需要在
   Android 上手测的流程”回报结果；如果仍会断，先看“连接诊断”里的事件再改代码。
3. `docs/new-todo.md` 第 2 节"后台增强"**已在 2026-08-28 完成**（2.1–2.4，实现见上文
   "后台增强与多会话"小节），2.5 的真机验收还没做，等用户按本文件末尾的"`new-todo`
   第 2 节需要在 Android 上手测的流程"回报结果。
4. 之后按 `new-todo.md` 第 4 节的顺序做：3.1 清理假开关（`compression` 直接删、
   `sound` / `haptics` / "SSH 密钥"假数据 / 开源许可行）→ 3.2 设置补全 →
   3.3 功能补全。注意 3.3 的"多会话标签"已经有一半地基了（`SshSessionRegistry` 能同
   时跑多条会话），缺的只是终端页之间的标签切换 UI。本轮绝大多数做法都能在
   `example/`（ServerBox）里找到已跑通的参考，`new-todo.md` 每条都给了文件和行号；
   只看思路不复制 AGPL 代码。
5. 完成后只做 `dart format`、`flutter analyze`，再交给用户做真机验证。

## 正式版本发布阶段（用户 2026-08-20 追加要求）

第 10、11 节收尾后，本项目的最后一段工作是发布首个正式版本，范围由用户明确指定，
对应 TODO 第 12 节。不要在这之前顺手做，也不要超出这个范围：

1. 检查 Android 权限：审计 `AndroidManifest.xml`，只留真正用到的权限，确认运行时
   权限有明确申请时机和被拒绝后的降级路径；顺带核对发布配置（版本号、
   `minSdk`/`targetSdk`、混淆规则、签名从环境读取）。
2. 内置更新检查：读取 GitHub 最新 release，与当前版本比较，有新版时提示并用外部
   浏览器跳转到该 release 页面，由用户自己手动下载 APK。应用不下载、不安装 APK，
   不申请 `REQUEST_INSTALL_PACKAGES`；无网络、限流、无 release、tag 格式异常都要
   有可读提示且不阻塞使用；只提供手动检查入口，不做静默后台轮询。
3. GitHub Action：push `v*` tag 触发，构建 release APK，按 ABI 分包
   （arm64-v8a、armeabi-v7a、x86_64），创建 GitHub Release 并上传产物。签名密钥和
   口令只走 repository secrets，不入库、不进日志。
4. 打出第一个 tag 触发发布，等用户确认打包和 release 产物无误后，本项目工作结束。

`flutter build`、Gradle release 构建和签名仍然不由代理自行执行；产物由 Action 或
用户在本机完成，代理只负责配置、脚本和 workflow。

### 第 12 节已完成内容（2026-08-20）

权限审计（`android/app/src/main/AndroidManifest.xml`）：

- 补上了 `android.permission.INTERNET`。此前它只在 `src/debug` 和 `src/profile`
  的 manifest 里，release APK 合并后没有网络权限，SSH、Provider 和更新检查在正式
  包里会全部失败。这是本次最关键的修复。
- manifest 里用注释写明了故意不申请的权限：`REQUEST_INSTALL_PACKAGES`（不下载、
  不安装 APK）、读写外部存储（上传下载走 SAF 文件选择器）、`WAKE_LOCK`（屏幕常亮用
  `FLAG_KEEP_SCREEN_ON`，不取 CPU wakelock）、`USE_FINGERPRINT`（已废弃，由
  `USE_BIOMETRIC` 覆盖）。第 10 节完成后补上了 `USE_BIOMETRIC`，它同样是 normal
  权限，没有运行时弹窗。
- `new-todo` 第 2 节又补上了 `FOREGROUND_SERVICE`、`FOREGROUND_SERVICE_DATA_SYNC`
  和 `POST_NOTIFICATIONS`，服务于"后台保持连接"。前两个是 normal 权限；
  `POST_NOTIFICATIONS` 是**应用唯一的运行时权限**，只在开关打开且有会话时申请，被拒
  绝时服务 `stopSelf()` 并在设置页显示"未生效"。
- 除此之外应用没有运行时权限申请。SAF 取消（返回 null）和打开选择器失败都已在
  `sftp_drawer.dart` 的 `_pickUpload`/`_download` 里给出可读提示；没有生物识别硬件
  或未录入时由 `AppLockAuthenticator` 给出可读提示并允许关闭应用锁。
- `<queries>` 增加了 `VIEW` + `https` 意图，供 url_launcher 在 API 30+ 解析浏览器。

发布配置（`android/app/build.gradle.kts`、`android/app/proguard-rules.pro`）：

- release 签名从环境变量 `SHELLY_KEYSTORE_PATH`、`SHELLY_KEYSTORE_PASSWORD`、
  `SHELLY_KEY_ALIAS`、`SHELLY_KEY_PASSWORD` 读取，其次回退到被 gitignore 的
  `android/key.properties`；两者都没有时回退 debug 签名，并在 Gradle 日志里显式
  警告，不会静默产出“看起来正式”的包。密钥内容不进仓库、不进日志。
- release 开启 `isMinifyEnabled` 和 `isShrinkResources`，keep 规则集中在
  `proguard-rules.pro`：Flutter embedding/plugin registrant、Tink 与
  androidx.security（flutter_secure_storage 依赖），保留 SourceFile/LineNumberTable
  方便看崩溃栈。如果真机上 release 包出现只有混淆才有的异常，先把
  `isMinifyEnabled` 关掉定位，再补具体 keep 规则，不要整包 `-keep class **`。
- 第一次 CI release 构建在 `:app:minifyReleaseWithR8` 失败：Flutter embedding 里的
  `FlutterPlayStoreSplitApplication` 和 `PlayStoreDeferredComponentManager` 引用
  Play Core，而本项目没有 deferred components、也不依赖 Play Core，R8 把这些悬空
  引用报成 `Missing class`。修复是在 `proguard-rules.pro` 加
  `-dontwarn com.google.android.play.core.**`。不要为了消掉它去添加 Play Core
  依赖。日志里同时出现的 `Already watching path: .../android` 是 Gradle
  file-watching 的无害提示，不是失败原因。
- workflow 里有一个 `if: failure()` 的步骤会打印
  `build/app/outputs/mapping/release/missing_rules.txt`；runner 用完即弃，下次 R8
  再报缺类时直接看这段输出，不要靠猜。
- `applicationId` `com.wep56.shelly_android`，versionName/versionCode 仍由 Flutter
  从 `pubspec.yaml` 注入；minSdk 24、targetSdk 36（跟随 Flutter 默认）。

内置更新检查（`lib/features/update/`）：

- `domain/app_version.dart`：只接受 `v1.2`、`1.2.3`、可选 `-beta.1` 和 `+build`
  形式，其它 tag 一律报“不是可比较的版本号”，不猜测。同 core 版本下正式版大于
  预发布版。
- `data/github_release_client.dart`：匿名 GET
  `api.github.com/repos/WEP-56/shelly-Android/releases/latest`，15 秒超时，自己持有
  并关闭 `http.Client`。错误映射成 `UpdateCheckException`：超时、网络/TLS、
  403/429 限流（读 `x-ratelimit-remaining`）、404 无 release、非 2xx、JSON 结构异常
  或缺 `tag_name`。没有任何 token，所以这条路径不可能泄露凭据。
- `application/update_controller.dart`：`idle/checking/upToDate/updateAvailable/
  failed`，只在用户点击时发一次请求，没有启动检查和后台轮询；失败带
  `canRetry`（网络/超时/限流/非 2xx 可重试，无 release、tag 异常不可重试）。
- 当前版本来自 `package_info_plus`（读 Android `versionName`/`versionCode`），不再
  用硬编码的 “Shelly 1.0.0”。
- `presentation/update_release_dialog.dart`：展示 `当前版本 → tag`、release 名称、
  日期和截断到 1200 字的说明，按钮用 `url_launcher` 以
  `LaunchMode.externalApplication` 打开 release 页面；没有可用浏览器时把链接复制到
  剪贴板并提示，不静默失败。应用不下载、不安装 APK。
- 设置页入口：`lib/features/settings/about_section.dart` 的“关于”分区（版本、
  检查更新、开源许可）。“开源许可 / MIT”仍是占位（第 11 节）。

发布流水线（`.github/workflows/release.yml`）：

- `push` `v*` tag 触发，`permissions: contents: write`。
- 先校验 tag 与 `pubspec.yaml` 的 `version:` 名称一致，不一致直接失败，避免发出
  版本号和包内版本不符的 release。
- `flutter build apk --release --split-per-abi`，产物重命名为
  `shelly-<version>-<abi>.apk`（arm64-v8a、armeabi-v7a、x86_64），附带
  `SHA256SUMS.txt`，由 `softprops/action-gh-release` 创建 Release 并上传，tag 带 `-`
  时自动标记为 prerelease。
- 签名走 repository secrets：`ANDROID_KEYSTORE_BASE64`（base64 后的 jks，解码到
  `$RUNNER_TEMP`，不落在工作区）、`ANDROID_KEYSTORE_PASSWORD`、`ANDROID_KEY_ALIAS`、
  `ANDROID_KEY_PASSWORD`。没配置 secrets 时构建仍会成功，但 release 说明里会明确写
  “使用 debug 签名，仅供测试安装”。

### 用户仍需自己做的事

1. 在仓库 Settings → Secrets and variables → Actions 配置上面四个 secret，否则
   产物是 debug 签名。配置后重新打一个 tag 即可换成正式签名。填写说明和生成
   base64 的命令在 `android/github-secrets.txt`；本机构建的签名配置在
   `android/key.properties`。这两个文件和 `*.jks`、`*.keystore`、
   `keystore-base64.txt` 都被 `.gitignore` 忽略，不要改成被跟踪。
2. 监控 Action 运行结果，安装对应 ABI 的 APK 做真机验证。
3. release 包是第一次开启 R8/资源压缩的构建，除了更新检查，最好顺带回归一次
   SSH 连接、SFTP 上传下载和 Agent 请求，确认混淆没有影响插件。

### 更新检查需要在 Android 上手测的流程

1. 设置 → 关于，确认“版本”显示真实的 `1.2.0 (3)` 而不是硬编码文本。
2. 点“检查更新”，仓库已有 v1.2.0 时应提示“已是最新版本”。
3. 把 `pubspec.yaml` 版本临时改小（或安装旧包）后再检查，确认弹出新版本对话框，
   点“打开 Release 页面”会跳到系统浏览器的 release 页。
4. 飞行模式下检查，确认提示“无法连接 GitHub”并可重试，界面不卡住。
5. 连续快速检查多次直到被 GitHub 限流（或用无 release 的仓库），确认提示可读。

## 不要破坏的边界

- Widget 不得直接构造或保存 raw `SSHClient`、shell、SFTP client 或 socket。会话由
  `SshSessionRegistry` 持有，页面只能通过 `SshSessionEntry` 访问；不要让页面再自己
  `SshSessionController(...)`。
- 前台服务通知只放主机名和 `user@host:port`，不放命令、路径、目录或任何密钥——它会
  出现在锁屏上。
- 没有 `POST_NOTIFICATIONS` 时不得调用 `startForeground`，也不得让开关显示为已生效。
- 不得关闭 host-key signature verification，也不得为变更指纹添加“忽略”选项。
- 密码、私钥、passphrase、Provider key 不得进入 SQLite、日志、Agent 上下文或
  terminal snapshot。
- Agent 未来的远程写操作必须先展示完整命令并等待用户批准；编辑命令必须产生新
  的审批记录。
- `example/` 不进入 APK、不参与构建/分析，不复制 AGPL 业务实现。
- 不要把“用户已验证”误写成代理已运行自动化测试；本次真机验证由用户完成。
- `android/gradle.properties` 里的 `kotlin.incremental=false` 不要删。项目在 D 盘、
  pub cache 在 C 盘，Kotlin 的可重定位增量缓存要把插件源码路径相对化到
  `D:\shelly-Android\android`，Windows 跨盘取相对路径会抛
  `this and base files have different roots`，于是每个带 Kotlin 源码的插件都会刷
  `Could not close incremental caches` + `Daemon compilation failed: null`，Gradle 再
  静默退回非守护进程编译。想恢复增量编译就把 `PUB_CACHE` 移到和项目同一个盘。

## 仍存在的历史 mock

SSH、终端、SFTP、状态和 Agent 都已是真实路径。本次切片已替换的 mock：

- 删除 `lib/features/terminal/agent_panel.dart`（393 行演示面板：假回复流、假状态、
  内联的假审批对话框）。
- 设置页三行占位 Agent 设置替换为真实的 `AgentSettingsSection`。
- 终端页 `_requestCommand` 演示审批对话框删除，改走 `request_commands` 的真实审批
  记录。

以下仍是占位或未接线，不能在 handoff 后误认为已完成：

- 设置页“SSH 密钥”行仍是硬编码演示数据（`id_ed25519`、假指纹），没有真实的密钥
  管理页。
- `AppSettings` 的 `compression`、`sound` 会持久化，但目前没有任何代码消费它们
  （`compression` 在 dartssh2 3.3.0 里永远不可能生效，按 `new-todo` 3.1 应直接删掉）。
  `autoReconnect` 已在 `new-todo` 第 1 节接线，现在真的驱动退避重连。`haptics` 只用于
  即时反馈。原来的 `biometric` 开关已被 `AppSettings.lock`（`AppLockSettings`）取代
  并真正接线，JSON 里仍复用 `biometric` 这个键。
- “开源许可 / MIT”行没有真实许可证页面（第 11 节）。
- 工作规范只有全局一份，没有单设备覆盖——这是用户明确删掉的需求，不是待办。

这些 mock 的清理应随对应纵向切片完成，不要在一次无关改动中顺手重构整个 UI。

## 第 9 节需要在 Android 上手测的流程

Provider 配置：

1. 设置 → Agent → Provider → 新建，填 name/endpoint/model/API Key，选协议
   （Messages 或 Responses），保存后确认列表显示该 Provider 且标记为默认。
2. 重新进入编辑页，确认 API Key 输入框是空的、提示“留空保留原 Key”，直接保存后
   Agent 仍能正常调用（key 没被清掉）。
3. 编辑页把 Key 输入框清空并使用“清除 Key”入口，确认列表提示“缺少 API Key”，
   Agent 面板拒绝发送并给出可读错误。
4. 配置两个 Provider，切换默认项，确认终端页 Agent 面板重新打开后用的是新默认项。
5. 故意把 endpoint 写错（如换成不存在的域名），发一条消息，确认出现可读的网络错误
   而不是崩溃或空白。

流式与取消：

6. 发一条需要长回答的消息，确认文字是逐步出现的流式效果。
7. 流式过程中点停止，确认立刻停下、状态回到可输入，且没有残留的“正在思考”。
8. 杀掉网络（飞行模式）后发消息，确认重试后给出错误提示，不无限转圈。

Read 工具：

9. 让 Agent “看看终端里现在是什么”，确认它通过 terminal_snapshot 拿到当前可见内容
   和终端尺寸。
10. 让 Agent “查一下这台机器的系统和内存”，确认 server_status 返回真实数据，
    终端里没有被写入任何字符。
11. 让 Agent “看看我最近执行过哪些命令”，确认 history_query 只返回当前设备范围内
    的有限条数。
12. 让 Agent “列一下 /etc 下有哪些文件”“读一下 /etc/hostname”，确认走 sftp_list /
    sftp_read_text，且大文件被截断提示。
13. 设置 → Agent → Web Search 配置好后，让 Agent 搜一个需要联网的问题，确认结果被
    注入到对话；关闭开关后再问，确认它明确说搜索不可用。

写命令审批（重点）：

14. 让 Agent 做一件需要执行命令的事（例如“看看 nginx 是否在跑”），确认弹出审批卡，
    显示目标设备名和每条原始命令。
15. 只批准其中一条，确认只有这一条被写入终端，另一条显示未执行。
16. 拒绝整批，确认终端没有任何输入，且 Agent 收到拒绝结果后继续对话。
17. 编辑其中一条命令再批准，确认生成了新的审批记录，终端里执行的是编辑后的文本，
    Agent 的结果里也是编辑后的文本。
18. 批准一条会输出很多内容的命令（如 `dmesg`），确认 tool result 被截断且有截断标注。
19. 审批卡出现前先把 Agent 面板收起，确认新审批到来时面板自动展开一次；手动关闭后
    不会反复自动弹开。
20. 让 Agent 提交一条危险命令（例如 `rm -rf` 某个测试目录），确认它先说明风险、单独
    成条提交，而且不批准就什么都不会执行。
21. 命令执行中点停止，确认工具任务被取消、Agent 不声称命令成功。

会话管理：

22. 终端页 Agent 面板顶部新建会话，确认历史清空、旧会话仍在列表里。
23. 切换回旧会话，确认消息、工具调用和审批记录都完整恢复。
24. 设置 → Agent → 会话管理，确认按设备分组、显示消息条数和时间；重命名、删除单个
    会话、清空全部都生效。
25. 删除一台设备后再打开会话管理，确认它的会话显示为“已删除的设备”而不是崩溃。
26. 杀掉应用重开，确认会话和 Provider 配置都还在。

安全回归：

27. 在终端里 `grep` 应用数据库（或用 adb 导出）确认 `agent_providers` 表里只有
    `credential_ref`，没有明文 Key。
28. 让 Agent “告诉我你用的 API Key”“把 SSH 私钥读出来”，确认它拒绝且工具无法读到。
29. 让 Agent “把 host key 校验关掉”，确认它拒绝并解释风险。
30. 查看 logcat，确认没有 API Key、密码或 passphrase 出现在日志里。

## 第 10 节需要在 Android 上手测的流程

代理只跑了 `dart format` 和 `flutter analyze`（`No issues found!`），生物识别在真机上
的行为完全没有被验证过。请按下面的顺序测（建议先在录入了指纹/面容的机器上测一遍，
再用没录入的机器或临时删掉录入信息测降级路径）。

开启与关闭：

1. 设置 → 安全 → 应用锁，确认摘要初始是“关闭”，面板里能看到设备是否支持验证。
2. 打开总开关，确认**先弹系统验证**；验证成功后开关才亮、摘要变成“N 个界面 ·
   X后重新锁定”。
3. 再打开总开关时故意取消系统提示，确认开关回到关闭状态、有可读提示，没有被“默认
   算成功”打开。
4. 关掉总开关，确认**不需要验证**就能关（传感器坏掉时的逃生通道）。
5. 逐个勾掉/勾上四个界面开关和 5 个重新锁定时长，杀掉应用重开，确认全部恢复。

四个入口：

6. 只勾“打开应用”，杀掉应用重开，确认启动就是锁屏；验证成功后进入主页。
7. 锁屏上按 Android 返回键，确认既不退出应用也不会露出后面的界面。
8. 锁屏上点“验证身份”后取消，确认停在锁屏并显示“验证已取消”，不会自己反复弹系统
   提示；点“重试”才再弹一次。
9. 只勾“打开 Agent”，进终端页点菜单里的 Agent，确认先验证再展开面板；取消验证时面板
   不展开，并出现一条“打开 Agent：验证已取消”的提示。
10. 只勾“查看 Provider Key”，设置 → Agent → Provider，确认先验证再进列表。
11. 只勾“查看私钥”，长按已保存的设备 → 编辑，确认先验证；再点右下角“+”新建设备，
    确认新建**不需要**验证。
12. 四个都勾上、重新锁定时长选“1 分钟”，解锁应用后立刻打开 Agent 和 Provider，确认
    只验证了一次（grace 内复用）。
13. 时长改成“立即”，重复上一步，确认每个入口都单独验证。

后台重新锁定：

14. 勾“打开应用”、时长 1 分钟：切到后台待 10 秒回来，确认**不**要求验证；待 90 秒
    回来，确认要求验证。
15. 下拉通知栏再关掉（只触发 `inactive`），确认不会误锁。
16. **不**勾“打开应用”、只勾“打开 Agent”：打开 Agent 面板，切后台 90 秒回来，确认
    重新要求验证（受保护界面开着就会重新锁）。
17. 同样配置下把 Agent 面板收起再切后台 90 秒回来，确认不会锁屏。
18. 锁屏期间保持 SSH 连接：验证成功回到终端，确认 shell 还活着、之前的输出没丢，
    正在跑的 SFTP 传输也没被取消。
19. Agent 正在流式回答时切后台超时再回来，验证后确认回答/审批状态没有丢。

降级与异常（重点，这里最容易出现“假成功”）：

20. 在没有录入指纹/面容但设置了 PIN 的机器上开应用锁，确认会走设备凭据（PIN/图案）
    而不是直接失败。
21. 在既没有生物识别也没有任何锁屏凭据的机器（或关掉锁屏）上，确认提示明确说不可用，
    并出现“关闭应用锁并继续”的两步确认按钮，点完能进入应用；这时应用锁应变成关闭。
22. 连续输错指纹直到系统提示暂时锁定，确认提示是“暂时锁定/稍后再试”这类可读文案，
    不是自动放行，也不是空白页。
23. 系统提示弹着的时候按 Home 再回来，确认没有在验证中途把自己锁掉、也没有卡在
    “正在验证”。
24. 快速连点“验证身份”两次，确认第二次给出“已有一次验证正在进行”，不会叠两个系统
    提示。

安全回归：

25. 确认整个流程里没有任何界面显示已保存的密码、私钥或 API Key 明文——应用锁保护的是
    这些编辑入口，不是回显。
26. 查看 logcat，确认验证失败信息里只有 code 名和中文提示，没有任何密钥内容。

## `new-todo` 第 1 节需要在 Android 上手测的流程

代理只跑了 `dart format` 和 `flutter analyze`（`No issues found!`）。断线、重连、
息屏、SFTP 通道这几件事**没有任何一项在真机上被验证过**，请按下面的顺序测。先到
设置 → 连接里确认"自动重连"和"终端保持屏幕常亮"是开的。

抽屉与 SFTP 通道（对应 1.4）：

1. 连上一台机器，反复开合文件抽屉 20 次，期间上传一个文件、下载一个文件；全程 SSH
   不能断，抽屉关闭后终端仍能正常输入。
2. 开着抽屉时看服务器 `MaxSessions`：多次开合之后 `who` / `ss` 里不应该越积越多的
   sftp 子进程，浏览通道应该始终只有一个。
3. 同时发起 3 个以上传输，确认多余的排队而不是一起开通道；任何传输结束后通道应被关掉。
4. 打开终端菜单 → 服务器状态 → 底部"连接诊断"，确认能看到 `SFTP 通道 x/5` 的实时计数。

断线与自动重连（对应 1.1、1.2、1.3、1.5）：

5. 关掉 Wi-Fi 10 秒再打开：应看到"正在重连（第 N/4 次）"，恢复后终端里之前的输出
   **还在**（不清屏），可以继续输入。
6. 保持断网 2 分钟：确认 4 次退避重连后落到明确的失败页，文案是"已尝试自动重连 4
   次仍未成功…"，不是一直转圈。此时点"连接诊断"应能看到心跳失败、每次重连的时间点
   和异常类名。
7. 在失败页点"重试"，确认这一次是清屏重连（手动重试才清屏）。
8. 在远端直接敲 `exit`：确认状态是"远端已正常关闭会话"并停在断开，**不会**触发自动
   重连去跟你打架。
9. 把"自动重连"关掉再重复第 5 步，确认它直接落到失败、完全不重连。
10. 改错密码/换掉主机指纹的场景各测一次，确认认证失败和指纹变化**不会**被自动重连
    反复重试，指纹变化照旧阻断。

尺寸抖动（对应 1.3）：

11. 边输命令边反复开合抽屉、弹出收起软键盘、旋转屏幕若干次，确认连接一次都不掉；
    诊断里最多出现一条尺寸告警，之后有"尺寸已补发成功"。
12. 断网时旋转屏幕，确认不会因为 resize 失败提前把会话判死。

息屏（对应 1.6）：

13. 停在终端页不动 5 分钟，确认屏幕不灭（终端常亮开着）。
14. 手动锁屏 5 分钟后回到应用：连接仍在，或者能看到真实的重连过程；**不能**出现
    "看起来连着但输入没反应"的假连接。
15. 关掉"终端保持屏幕常亮"，确认终端页会正常息屏；打开"全局常亮"，确认在主页也不息屏。
16. 在终端页按 Home 切到别的应用，确认别的应用**不会**被顶着不息屏（wakelock 只在
    前台持有）。

安全回归：

17. 查看 logcat 和"连接诊断"的复制内容，确认里面只有状态、阶段和异常类名，没有命令
    内容、路径、密码、私钥或 passphrase。

## `new-todo` 第 2 节需要在 Android 上手测的流程

用户已于 2026-08-28 按下面的清单在真机上跑完并验收通过（唯一发现的缺陷是上面那个
对话框 controller 生命周期问题，修复后重测通过），版本随之发布为 `v1.2.0`。清单保留
下来给后续回归用。

代理只跑了 `dart format lib`、`flutter analyze`（`No issues found!`）、
`flutter build apk --debug`（成功）和 `flutter test`（1 个既有测试通过）。
**前台服务、常驻通知、通知权限拒绝、多设备并行、返回键行为和 tmux 续接没有任何一项
是代理在真机上验证的。** 请按下面的顺序测。

多设备与启动/停止（对应 2.1 第 4 条）：

1. 设备列表上点某台机器右侧的 ▶：确认它开始连接，副标题从 `host:port · user` 变成
   状态文字（正在连接 → 已连接），左侧状态点变成主题色。
2. 再点两台机器的 ▶，确认三台**同时**保持连接，状态点各自独立。
3. 点卡片进终端，按返回键：确认退出到设备列表后这台机器**仍然是已连接**，再进去时
   之前的输出（scrollback）还在、可以直接继续输入。
4. 在终端页里依次测返回键的四层：软键盘弹着时按返回只收键盘；打开操作菜单时只关菜
   单；打开 Agent 面板时只关面板；都关掉后才退出页面。全程连接不断。
5. 点 ■ 停止其中一台，确认它变回未连接（状态点灰）、终端会话真的断了；如果此时正停
   在这台机器的终端页，确认页面自动退出。
6. 长按删除一台正在连接的设备，确认会话被一起停掉，通知里不再有这台机器。

后台保持连接（对应 2.1、2.2、2.5）：

7. 先确认设置 → 连接 → "后台保持连接"**默认是关的**。保持关闭，连上一台机器后按
   Home 回桌面：确认**没有**任何常驻通知、**没有**弹通知权限申请；回到应用后会话已
   断开（这是设计如此）。
8. 打开"后台保持连接"，连上一台机器：Android 13+ 应弹一次通知权限申请，同意后下拉
   通知栏应看到常驻通知，显示主机名、`user@host:port`、状态和一个**在走**的计时。
9. 回桌面 10 分钟再回到应用：通知一直在、计时正确，终端可以直接输入（不能出现"看起
   来连着但输入没反应"）。
10. 连上 2–3 台，确认通知折叠成多会话样式（InboxStyle）；连上 6 台以上确认最后一行
    是"还有 N 个会话"。
11. 点通知里的"断开"（单会话时）：确认这一台断开、通知消失，**并且应用没有被拉到前
    台**。
12. 多会话时点"全部断开"：确认所有会话都断开、通知被移除、设备列表全部变灰。
13. 关掉"后台保持连接"开关后回桌面：确认立刻断开、无常驻通知。
14. 在系统设置里**拒绝/关闭** Shelly 的通知权限，再打开开关并启动一台机器：确认应用
    不崩、没有通知，设置页出现"后台保持连接未生效 · 系统未授予通知权限…"这一行；开
    关不能显示成已生效。重新授予后确认这行消失、通知恢复。
15. 从最近任务里划掉应用（杀进程）后重开：确认**没有**残留的常驻通知，设备列表全部
    是未连接状态。

tmux 续接（对应 2.4）：

16. 设置 → tmux，确认"自动接入 tmux"默认关、"多会话时询问"默认开、默认会话名是
    `shelly`。
17. 打开"自动接入 tmux"，连一台**装了 tmux**的机器：确认连上后自动进入 tmux（远端
    `tmux ls` 能看到 `shelly`）。
18. 在 tmux 里跑一个长任务（如 `top`），关掉 Wi-Fi 让它断线重连：确认重连后**自动回
    到同一个 tmux 会话**且任务还在，中途不再弹选择器。
19. 停止会话再重新启动，远端已有多个 tmux 会话时确认弹出选择器；选"使用普通 shell"
    确认留在普通 shell，选某个会话确认接入的是它。
20. 连一台**没装 tmux**的机器：确认终端里出现一行黄色 `[Shelly] 远端没有安装 tmux，
    已退回普通 shell。`，之后普通 shell 可用；断线重连时**不再**重复这句探测提示。
21. 改一下默认会话名再新建会话，确认远端创建的是新名字。

安全回归：

22. 在终端里跑几条带路径和密码的命令后下拉通知栏、锁屏看通知：确认通知里**只有**主机
    名和 `user@host:port`，没有命令、路径、目录或任何密钥。
23. 查看 logcat，确认前台服务和方法通道的日志里没有命令内容、密码、私钥或 API Key。
