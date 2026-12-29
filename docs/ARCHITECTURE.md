# GeminiRider V1 架构契约

P-DRS-16 · M0 · DRS-367 · [交接评估 266d7365ecd8](https://linear.app/drswith/document/geminidock-handoffmd-geminidock-技术原理分析与架构评估交接文档-266d7365ecd8) · [ADR-0001](ADR-0001-native-event-driven-daemon.md) · [上游快照与许可](../NOTICE)

## 进程和依赖方向

Apple Silicon arm64，macOS 15.0+。Swift 6 严格并发，SwiftPM 只发布一个
`geminirider`。每个宿主连接启动一个常驻 `mcp` 进程，独立 CLI 共享本机账本与 UI 锁。
仅使用系统 Swift 运行库、Foundation、ApplicationServices、AppKit、CoreServices、
IOKit/pwr_mgt、Darwin。无需 Python 或第三方运行库。

| Target | 直接依赖 | 职责 |
| --- | --- | --- |
| GeminiRiderCore | 无 | 状态、诊断、账本、flock、JSON-RPC 与 MCP |
| GeminiRiderAX | Core | AXUIElement、AXObserver、授权、锁屏、账号 |
| GeminiRiderFS | Core | 文件 IPC、目录和文件两级 kqueue |
| GeminiRiderRouter | Core、AX、FS | SlotPoolActor 管理租约，HybridRouter 选择通道 |
| geminirider | Core、Router | mcp、dispatch、followup、status、list_models、prepare-pool、doctor、setup |

表内省略 GeminiRider 前缀。构建、宿主注册与验证方法见 [M3 验收步骤](M3-VALIDATION.md)。

## MCP 工具 Schema

stdio 每行一个 UTF-8 JSON-RPC 2.0 对象。initialize 协商版本和 tools 能力，
notifications/initialized 无响应。ping 返回空对象。tools/list 发布下表的
inputSchema。tools/call 使用独立子任务，按 id 关联乱序响应，单个 actor 写 stdout。
结构化日志仅写 stderr。参数错误 -32602，未知方法 -32601，非法请求 -32600，
解析错误 -32700。通知不回包。

所有输入均为 object，additionalProperties=false。必填字符串去除首尾空白后非空。
可选字段 null 等同省略。task_id 是 UUID 字符串，project 是绝对目录路径，
prompt 为任务文本，model 为非空模型名。timeout 为正整数秒（默认 600），
wait_seconds 为非负整数秒（默认 0）。route 枚举见下节。

| name | required | 可选 | 成功结果 |
| --- | --- | --- | --- |
| gemini_dispatch | project, prompt | model, timeout, route | 新任务快照 |
| gemini_followup | task_id, prompt | model, timeout, route | 同一 task_id 递增 sequence，继承原目录与会话 |
| gemini_status | 无 | task_id, wait_seconds | tasks 数组，省略 ID 列出全部，指定时最多等待给定秒数 |
| gemini_list_models | 无 | 无 | 当前、候选与默认桌面模型 |
| gemini_pool_status | 无 | 无 | slots 数组，包含槽位 ID、挂载目录、租用状态 |

工具结果使用 content 中的 text 块承载 JSON，业务失败设 isError=true 并返回 error。
快照字段为 task_id、state、pid、channel、project、diagnostic。execution_backend 标明实际通道，fallback_reason 记录降级原因，progress、bytes、last_growth 返回本轮末尾至多 8 KiB 的文本、累计字节数与最近增长时间。派发与追问在受理后
返回 ID，生成不占用请求读取循环。timeout 是执行期限，等待查询超时仅返回最新快照。

## v0.1.2 受管会话与模型

AppDispatch 在同一跨进程 UI 锁中完成预留、必要时建槽和派发。只允许新任务建槽，追问必须命中原 ID。
账号和规范化目录共同限定复用范围。默认状态目录的持久副本为 `~/Library/Application Support/GeminiRider/managed-conversations.json`。
指定 GEMINIRIDER_STATE_DIR 时副本与池文件同目录，供隔离部署使用。只有池文件缺失才读取副本，损坏时报错。
扩展会话完成后转为 standby，不删除用户数据。模型枚举与派发共用同一锁，切换前后检查会话，异常时尝试恢复。

参考 GeminiDock 的[复用与菜单策略](https://github.com/hejingzhouai/geminidock/blob/e0f7c71e9387062ebeb22c651f088eb21c1ef572/ax_helper.swift)。
本项目用受管 ID 限制复用，不扫描任意私人会话。新建会话仅在已有窗口内操作已授权目录，目录菜单可能短暂可见。

## 路由与安全边界

- `app_only`（默认）只使用 Gemini.app，锁屏或满载时报告原因。
- `auto_fallback` 优先 App。仅在发送前确认密码锁屏、槽位全忙或用户已退出客户端时，依次选择已配置的
  官方 gemini CLI、标准 Gemini REST API。两者均不可用则保留原始诊断。
- `headless_only` 跳过 AX，按相同顺序选择无头通道。CLI 为用户可选安装。
  追问必须能恢复上下文，否则失败。任何通道一旦可能已发送，禁止重放。

宿主和 App 账号独立。按 account_config 的 active_user_alias 选择对应的
connected_folders_bookmarks，切换账号使旧租约失效。只在已授权目录内操作，
核对实际文件夹标签，失配标记 mount_mismatch 并隔离。禁止抓包、反代、读取
Cookie 或窃取 OAuth 凭据、进程注入。日志与账本不保存提示词、书签或密钥。

## 双事件状态机

1. queued → dispatching。SlotPoolActor 只租用空闲会话。跨进程 FIFO 排队，
   用非阻塞 flock 与异步退避保护 UI 检查和提交。锁内复查账号、挂载、空闲与草稿。
   用户退出 App 时停止，不强制拉起。遇草稿保留原文并失败。
2. AX 在专属 CFRunLoop 注册 AXObserver，再读取初始快照。回调触发重新读取语义树，
   仅在内容容器使用 AXUIElement 语义动作，不抢焦点、模拟键鼠或使用剪贴板。
   仅处理租约内获准的确认卡。确认发送进入 running，无法确认进入 MAYBE_SENT，
   两者立即释放 UI 锁。后者只靠后续证据转 running 或完成，禁止二次点击。
3. 发送前原子写入 `<project>/.gemini-task/<task_id>/brief.md` 并监听父目录。
   按 DRS-370 选用目录级 kqueue 检测创建或替换，文件级 DispatchSourceFileSystemObject
   监听追加、重命名、删除。注册后立即补读，替换时重绑并从头读取，事件合并或丢失时
   重扫。按字节处理分段 UTF-8，只有末行独占 DONE（允许末尾换行）才进入 completed。
4. 两路事件按任务 ID 串行归并，终态忽略迟到事件。失败、期限届满或取消分别进入
   failed、timed_out、cancelled。注销观察者、关闭描述符，确认空闲后才归还槽位。
   不在等待期定时扫描 UI 或结果。

macOS 27.3+ 通过 dlsym 探测 kAXTrustedCheckOptionTargetBundleIdentifier，
优先按 com.google.GeminiMacOS 授权，缺符号走兼容检查。综合 MobileKeyBag、
CGSession 与锁屏 UI 判断状态，仅确认免密宽限期才允许短暂唤醒，未知状态停止 UI 操作。
退出码 10 表示 AX 权限缺失，11 真密码锁屏，12 新建任务或切换任务模式失败，
14 隐藏或最小化时跳过重命名。降级保留原诊断。

## 持久化与退出

默认 /tmp/geminirider-state，GEMINIRIDER_STATE_DIR 可覆盖为私有绝对路径。
tasks/<task_id>.json 同目录临时写入后 rename。查询对活动记录检查 PID，
进程消失则报告 lost，不自动重发。SIGINT、SIGTERM、stdin EOF 停止接收并取消
未完成工作，释放锁。异常退出由内核关闭描述符，后继请求回收失效排队项。

## M1 环境检查（DRS-369）

`geminirider doctor` 只读检查系统、桌面状态、AX 权限、当前账号别名、授权目录、Git 忽略与无头通道。
成功时 stdout 输出 JSON，失败时 stderr 输出诊断。锁屏或关键状态未知返回 11，
权限不足返回 10。检查不会申请权限、唤醒屏幕或停止屏保。账号文件不可读时
connected_folder_count 为 null。可用 GEMINIRIDER_USER_ALIAS 指定账号别名，
未命中对应书签时返回零个目录，禁止合并其他账号。路径按真实目录组件匹配。

未来 UI 派发在持锁期间通过 withAwakeDisplay 包裹操作。明确锁屏或剩余宽限期
≤ 5 秒立即停止。过渡期缺失信号最多等待 1.2 秒，等待期间不执行唤醒动作。
通过检查后持有防息屏断言，操作完成、抛错或响应取消后释放。
