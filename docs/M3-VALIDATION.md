# GeminiRider M3 验收步骤

在 Apple Silicon、macOS 15+ 和 Swift 6 上运行。先执行 `swift test` 和
`swift build -c release`，用 `otool -L .build/release/geminirider` 核对依赖。
下文的 `bin` 指向固定的可执行文件路径。更换路径或签名后重新运行 doctor。

```sh
bin="$PWD/.build/release/geminirider"
"$bin" doctor
"$bin" prepare-pool "$project"
"$bin" pool_status
"$bin" mcp
```

project 使用当前 Gemini 账号已关联的目录或其子目录。prepare-pool 会新建任务、选择已授权
文件夹并发送一条只回复 OK 的预热请求。每次调用创建一个槽位，三个并发任务需三个槽位。
不自动启动已退出的客户端，不自动关联新目录。不发起会话重命名。
CLI dispatch 和 followup 接受一个 JSON 参数并等到结束。MCP 立即返回 task_id，
通过同连接 gemini_status 的 wait_seconds 等待进度，进程退出时取消活动任务。

## 可选的 Gemini ⌘W 隐藏

在关闭窗口前运行 `"$bin" hide-on-close`，按 Ctrl+C 停止。已有登录项时无需
再开一份。监听器只在 Gemini 位于前台且唯一的普通主窗口获得焦点时处理 ⌘W。
多窗口、对话框、⌘Q 和其他应用沿用原行为。点击关闭按钮仍可能进入零窗口等待。

当前用户的登录项运行 `~/Library/Application Support/GeminiRider/geminirider hide-on-close`，
需要在「隐私与安全性 → 辅助功能」中允许该可执行文件。登录项不依赖终端或 MCP。
更新二进制后需要重新验证授权。单独停用并立即停止：

```sh
domain="gui/$(id -u)"
label=com.drswith.geminirider.hide-on-close
launchctl disable "$domain/$label"
launchctl bootout "$domain/$label"
```

重新启用已安装的登录项：

```sh
domain="gui/$(id -u)"
label=com.drswith.geminirider.hide-on-close
launchctl enable "$domain/$label"
launchctl bootstrap "$domain" "$HOME/Library/LaunchAgents/$label.plist"
launchctl print "$domain/$label"
```

验收时只保留一个普通主窗口，按 ⌘W，确认应用隐藏且 AXWindows 仍为 1。
再从 Dock 恢复，打开设置窗口，按 ⌘W 应只关闭设置。确认其他应用正常处理
⌘W，Gemini 的 ⌘Q 仍退出，监听器等到用户手动启动后再绑定新 PID。

## 宿主与配置

`"$bin" setup --host claude` 的 host 可替换为 antigravity、cursor、codex 或 all。
命令同时检查全局 core.excludesFile 或 XDG Git ignore 并追加缺失的 .gemini-task/。
仅在显式运行 setup 时写入。先保存带 UUID 的备份，配置不可解析时保留原件并报错。
Codex 需要 PATH 中有 codex，调用其 mcp add 在临时 CODEX_HOME 校验并更新 TOML。
多宿主逐个安装，后续失败时先前完成的配置仍然生效。

| 宿主 | 默认路径 |
| --- | --- |
| Claude Code | ~/.claude.json |
| Antigravity | ~/.gemini/config/mcp_config.json |
| Cursor | ~/.cursor/mcp.json |
| Codex | ~/.codex/config.toml，支持 CODEX_HOME |

单次测试可给 Claude Code 传 --strict-mcp-config 和 --mcp-config，Antigravity CLI
可在临时工作区的 .agents/mcp_config.json 配置。JSON 示例如下。

```json
{"mcpServers":{"geminirider":{"command":"/absolute/path/geminirider","args":["mcp"]}}}
```

参考 [分流规则](AGENTS-snippet.md) 和 [Skill](SKILL.md)。测试用无敏感内容的空目录，
只允许三个工具 dispatch、status、followup。对比 task_id、sequence、实际结果文件与进程退出状态。

## 通道和性能

默认 app_only。auto_fallback 只在确认未发出且锁屏、忙碌重试用尽或客户端退出时选择已配置的
无头通道。headless_only 跳过桌面。CLI 通过 PATH 发现 gemini，需要已完成非交互认证。
REST 使用 GEMINI_API_KEY，仅接收任务文本和随追问提供的历史，没有本地文件访问能力。
doctor 报告可执行文件与环境变量是否存在，不验证订阅、配额或密钥有效性。

用独立 GEMINIRIDER_STATE_DIR 隔离验收账本。测量等待 CPU 时，记录三个任务进入
running 后与 60 秒后的进程 TIME、RSS，CPU 百分比为进程累计 CPU 秒数增量除以实际等待秒数再乘 100。
对比空闲、三并发和完成后三个阶段，检查子进程和 UI 焦点。模拟后端结果与桌面真机结果分开记录。
真实锁屏切换须在配置无头通道后由用户手动配合。v0.1.0 发布时该项仍待验，
DRS-374 保持进行中，模拟结果只覆盖路由逻辑。

## 2026-12-28 本地验收记录

环境为 arm64、macOS 27.2.1、Gemini.app 1.159.5.1849。任务派发使用测试目录和隔离状态目录。
上游账号、主机密钥、会话 ID 和工作目录不写入本记录。

| 项目 | 结果 |
| --- | --- |
| 文件 IPC | 延迟创建、追加、原子覆盖、末行 DONE、追问旧哨兵和超时均有回归测试。200 次写入的 P99 多轮低于 1 ms |
| 空闲基线 | 3 个目录监听器 63.85 秒无输出，time 报告 user 和 sys 均 0.00 秒，最大 RSS 6,864,896 字节 |
| 模拟无头负载 | Release MCP 驱动 3 个独立模拟 CLI，60 秒内累计 CPU 时间在两个采样点均为 0.03 秒。首尾 RSS 为 9,408 和 9,360 KiB |
| 真机宿主 | Claude Code 与 Antigravity CLI 各自完成 dispatch → status → followup → status。逐份核对 result.md 两次独立完成标记。首轮发现 DONE 早于界面空闲，修正后重跑通过 |
| 真实三路并发 | 同一 MCP 连接、两个项目目录、三个不同会话。两轮均验证标记没有串写，三个槽位全部回到 idle，无重命名操作 |
| 真实等待能效 | 缩小通知扫描范围后，第二轮从第 8.41 秒至第 24.52 秒三个任务均为 running。ps 累计 CPU 时间从 0.36 到 0.37 秒，估算 0.062%。此次进程最高采样 RSS 15,200 KiB。时间分辨率 0.01 秒，窗口不包括建槽、派发与最终回收 |
| 桌面影响 | VS Code 全屏时连续两次后台派发，均回收独立标记及 DONE。连续监测未见 Gemini 激活，用户确认无闪烁。剪贴板变更计数始终为 251，266 次进程采样未见 ax-helper |
| 最小化派发 | 单个标准窗口按 ⌘M 后 AXMainWindow 为空。改用 AXWindows 中唯一、非模态且已最小化的标准窗口后，两次派发均成功。手动恢复后用户确认无重命名弹窗，AXSheet 计数为 0 |
| 退出与重启 | 手动 ⌘Q 后观察线程退出，app_only 返回 app_closed，连续 25 秒未自动重拉。手动重开后，下一次请求前观察线程已绑定新 PID，原 MCP 连接派发成功 |
| 配置 | 临时 HOME 中连续两次 setup --host all，保留其他 MCP 配置，Git 规则只出现一次。未写用户全局配置 |
| 锁屏与降级 | 隔离快照与模拟 CLI 验证原 App 任务跨锁屏续跑、无凭据错误和三态路由。未在真实锁屏下发起请求 |

### 隐藏与关闭最后一个窗口

先准备好槽位。每轮都在执行窗口操作后启动全新 MCP，使用独立空目录和
`app_only`，检查前台应用变化和结果文件中的唯一标记。

- ⌘H 隐藏后仍有主窗口。请求可直接派发，全程无需显示窗口。
- ⌘W 关闭最后一个窗口也会使 Gemini 报告隐藏。此时 AXWindows 为空，旧版返回
  `noWindow`。现在 `gemini_status` 显示 `dispatching` 和 `waiting_for_window`。
  从 Dock 打开 Gemini 即可继续，无需重发。等待期间不占用槽位和 UI 锁。
  在请求超时前未恢复窗口则返回 `timed_out` 和 `window_timeout`。

本轮三个新 MCP 进程分别验证了 6 秒超时、手动恢复和隐藏派发。第一轮未获取 UI 锁，
第二轮含等待共 49.81 秒，第三轮 25.59 秒且未激活 Gemini。后两轮均返回独立标记和 DONE，
三个槽位最终均为 idle。

参考 [GeminiDock 的建窗流程](https://github.com/hejingzhouai/geminidock/blob/e0f7c71e9387062ebeb22c651f088eb21c1ef572/ax_helper.swift#L1125-L1140)，
本机分别试验了“打开应用”菜单和按 PID 投递 `googlegemini://newchat`。
两次均观察到 Gemini 成为前台应用，因此不自动建窗。
窗口恢复沿用每个进程一个 AXObserver 的设计，参见
[AltTab 的观察者注册](https://github.com/lwouis/alt-tab-macos/blob/88e404ca37221a95e5f673a865eed5a96dd0df40/src/window-tracking/AxObserverRegistry.swift#L4-L10)。

#### 后台建窗验证

区分应用启动与已运行进程的窗口恢复。
[Osaurus](https://github.com/osaurus-ai/osaurus-macos-use/blob/79b278cad58085344a2235730cee3e2f477d2d07/Sources/osaurus_macos_use/Accessibility.swift#L790-L866)
对已运行应用等待窗口出现。
[OpenComputerUse](https://github.com/IAmJSD/OpenComputerUse/blob/c0133f943833cfcfe3d06aa6de694efd86d82800/crates/ocu-macos/src/session.rs#L200-L230)
可以关闭启动时的激活选项，但按应用路径启动仍可能在检查 PID 后遇到用户退出并重拉客户端。

本机关闭最后一个窗口后，旧 AX 句柄失效。WindowServer 仍报告一个离屏窗口，
在它的边界内采样九个位置均只命中菜单栏。向原 PID 发送 `kAEOpenApplication`
没有建窗，发送 `kAEReopenApplication` 则建窗并激活了 Gemini。
验收以 NSWorkspace 激活事件为准，即使事后恢复前台也计为失败。

| 实机探针 | 观察结果 |
| --- | --- |
| `NSWorkspace.OpenConfiguration` 设置 `activates=false`、`hides=true` | 打开已运行的应用和打开新会话 URL 均复用了原 PID，但都触发前台激活 |
| AX 菜单的发起新对话、最近测试会话、查看所有对话、智能体 | 均创建了主窗口并触发前台激活 |
| 将 `AXHidden` 设为 false | 无激活，窗口数仍为零。此时再请求重开仍激活应用 |
| 迷你对话 | 未记录前台应用切换，但显示了输入面板，且无主窗口侧栏可供核验目标会话。切到完整应用时触发激活 |

**⌘W 关闭最后一个窗口后，零抢焦点自动建窗尚未解决。** 以上探针没有接入运行时。需要持续后台派发时，
用 ⌘H 隐藏或 ⌘M 最小化。若已关闭最后一个窗口，请在任务超时前从 Dock 恢复，
无需再次提交。只要使用 `app_only`，等待期间不会另选 CLI 或 API。

**零窗口退出保护通过。** 以 600 秒超时发起 `app_only`，等待约 305 秒后用户从
Dock 退出 Gemini，未打开窗口。等待中的请求随即返回 `app_closed`，同一 MCP 上
再次派发仍返回 `app_closed`，ping 正常。退出后观察 27.81 秒，157 次进程采样
和 NSWorkspace 通知均未发现 Gemini 重启。两次请求均未获取 UI 锁。

### v0.1.0 可选快捷键监听器验收

- 用户在 Gemini 单主窗口按 ⌘W 后，应用进入隐藏状态，PID 不变，
  AXWindows 仍为 1。监听器只绑定 Gemini PID，独立 AppKit 测试应用收到
  ⌘W 并正常关窗。当前用户的 LaunchAgent 已验证停用、重新加载和绑定。
- 多窗口和 ⌘Q 有自动化断言，**启用监听器后的多窗口和 ⌘Q 实机复测尚未完成**。
  上文退出保护记录来自启用监听器之前。此次也未通过注销再登录验证登录项。
- 该功能只在按键时保留窗口。已关闭最后一个窗口的情形仍需手动恢复。

其余待验项目包括 27.3+ 按应用授权、熄屏与屏保、模型切换回滚、
真实 CLI/API 认证与真实锁屏降级。
