# GeminiRider

GeminiRider 是一个面向 macOS 的 CLI 和 MCP 服务器。它让 Claude Code、Antigravity、Cursor、Codex 或终端把任务交给本机 Gemini.app，随后查询进度、读取结果或继续追问。

默认使用已登录的 Gemini.app。GeminiRider 通过 macOS 辅助功能操作会话，通过项目内的文件收取结果。桌面派发不需要 API Key，也不使用剪贴板。多个任务依次提交到不同会话，提交后可以并行执行。

[下载 v0.1.1](https://github.com/Drswith/gemini-rider/releases/tag/v0.1.1) · [首次派发](#首次派发) · [配置 MCP 宿主](#配置-mcp-宿主) · [常见问题](#常见问题)

## 系统要求

| 项目 | 要求 |
| --- | --- |
| 系统与硬件 | **macOS 15.0 Sequoia 或更高版本，Apple Silicon（arm64）**。不支持 Intel Mac 或 macOS 13、14 |
| 默认桌面通道 | 安装 [Gemini.app](https://gemini.google/mac/)，登录账号，能使用任务模式并关联项目文件夹。[Google 官方系统要求](https://support.google.com/gemini/answer/17011627) |
| 权限 | 仅桌面派发需要辅助功能权限。当前用户需可读写项目目录 |
| 开发工具 | 使用发布包无需编译。源码构建需要 Swift 6 工具链，`setup` 需要 Git |

## 安装

### 一键安装

```sh
curl -fsSL https://raw.githubusercontent.com/Drswith/gemini-rider/b3d014655d3fe71f706f728f7f1f36e3a01d39e8/install.sh | /bin/bash
```

安装器检查系统和架构，下载 `geminirider-macos-arm64` 与 `SHA256SUMS`，校验散列、签名和版本后再替换 `~/.local/bin/geminirider`。下载或校验失败会保留旧文件。无需 sudo。二进制使用 ad hoc 签名，未经 Apple 公证。

默认检测已安装的 Claude Code、Antigravity、Cursor 和 Codex，调用 [setup](#配置-mcp-宿主) 注册可用宿主并更新 Git 忽略规则。若安装目录尚未加入 PATH，脚本会更新 zsh 或 Bash 的启动文件。打开新终端，或在当前终端执行：

```sh
export PATH="$HOME/.local/bin:$PATH"
geminirider --version
```

如需指定选项，把一键命令末尾的 `/bin/bash` 换成 `/bin/bash -s --` 并追加参数。例如，只安装命令行程序、跳过桌面授权和宿主配置：

```sh
curl -fsSL https://raw.githubusercontent.com/Drswith/gemini-rider/b3d014655d3fe71f706f728f7f1f36e3a01d39e8/install.sh | /bin/bash -s -- --headless --host none
```

| 参数 | 用途 |
| --- | --- |
| `--host claude` | 仅注册指定宿主。也支持 `antigravity`、`cursor`、`codex`、`all`、`auto`（默认）和 `none`（跳过注册和 Git 配置） |
| `--headless` | 跳过桌面权限引导。调用时仍需显式指定 `route: headless_only` |
| `--no-path` | 不修改 Shell 启动文件 |
| `--from-dir DIR` | 从本地目录读取二进制和校验文件，适合离线安装 |

安装器不创建登录项，也不修改快捷键。更换安装路径后请重新注册宿主。更新后如果已有 MCP 进程仍在运行，重新加载宿主。

### 本地构建与安装

在当前源码仓库根目录运行以下命令。构建需要 Swift 6 工具链。发布文件生成在 `.build/dist/`，不包含源码或文档压缩包。

```sh
swift test
./scripts/package.sh
./scripts/test-install.sh
./install.sh --from-dir .build/dist
```

只想编译调试时，使用 `swift build -c release` 后直接运行 `.build/release/geminirider --help`。

## 首次派发

### 1. 授权与检查

1. 打开 Gemini.app 并登录。在「设置 → 关联的文件夹」添加准备使用的项目目录。首次使用建议选择内容简单、没有敏感数据的测试项目。
2. 安装器仅在桌面权限缺失时询问是否打开系统设置和 Finder。已授权时跳过，非交互运行时只打印提示。也可以手动在「系统设置 → 隐私与安全性 → 辅助功能」允许当前安装的 `geminirider`。点「+」后可按 ⇧⌘G 输入 `~/.local/bin/geminirider`。
3. 保持 Mac 解锁，打开 Gemini 主窗口和会话侧栏，确保输入框没有未发送的草稿。

```sh
geminirider doctor
```

检查输出中的 `ax_trusted` 为 `true`，且 `connected_folders` 包含目标项目或其父目录。仅看退出码不足以确认文件夹已关联。报告会列出本机目录和账号别名，公开分享前请脱敏。

### 2. 准备一个任务会话

在终端进入上一步关联的项目目录，再执行以下命令。下文的 `$PWD` 均指这个项目的绝对路径。

```sh
geminirider prepare-pool "$PWD"
geminirider pool_status
```

每次 `prepare-pool` 都会在 Gemini 中新建一个任务会话，选择已授权的文件夹并发送一条真实的预热请求。看到 `idle` 表示会话可用。首次使用准备一个即可；若要在同一关联目录下并发执行三个任务，总共准备三个。已有空闲会话时直接复用。

### 3. 提交、查看结果、追问

在同一个终端中运行。示例使用 macOS 自带的 `plutil` 把项目路径写入 JSON，路径含空格也可使用。

```sh
request=$(printf '%s' '{"prompt":"只读查看项目顶层文件，用三句话概括项目用途。不要修改项目源码。"}' |
  plutil -insert project -string "$PWD" -o - -)
reply=$(geminirider dispatch "$request")
printf '%s\n' "$reply"
```

CLI 的 `dispatch` 会等待本轮结束。确认返回的 `state` 为 `completed` 后，提取任务 ID 并查看结果。

```sh
task_id=$(printf '%s' "$reply" | plutil -extract task_id raw -o - -)
geminirider status "$task_id"
cat ".gemini-task/$task_id/result.md"
```

追问沿用同一任务 ID，结果追加到同一文件。只有已完成的任务可以追问。

```sh
geminirider followup "{\"task_id\":\"$task_id\",\"prompt\":\"根据刚才的概括，建议先读哪三个文件？\"}"
cat ".gemini-task/$task_id/result.md"
```

项目内的 `.gemini-task/<task_id>/` 保存任务说明 `brief.md`、追问 `followup-N.md` 和结果 `result.md`。末行单独的 `DONE` 是本轮完成标记。仅用 CLI 且未运行 `setup` 时，请自行将 `.gemini-task/` 加入 Git 忽略规则，避免提交任务内容。

## 配置 MCP 宿主

安装器默认自动注册检测到的宿主。只在终端使用或已完成注册时可以跳过本节。手动注册或更新路径时，执行对应命令。

| 宿主 | 命令 | 默认配置文件 |
| --- | --- | --- |
| Claude Code | `geminirider setup --host claude` | `~/.claude.json` |
| Antigravity | `geminirider setup --host antigravity` | `~/.gemini/config/mcp_config.json` |
| Cursor | `geminirider setup --host cursor` | `~/.cursor/mcp.json` |
| Codex | `geminirider setup --host codex` | `~/.codex/config.toml`，支持 `CODEX_HOME` |

`setup` 使用当前可执行文件的绝对路径，合并 MCP 配置，修改已有文件前创建带 UUID 的备份，并在全局 Git 忽略文件中补充 `.gemini-task/`。Codex 需要 `codex` 命令在 PATH 中。要一次配置四个宿主可用 `--host all`，中途失败时已写入的配置会保留。

如果希望手动配置，支持 JSON 的宿主可将下列条目合并到现有配置。把示例路径改成 `command -v geminirider` 输出的绝对路径。

```json
{
  "mcpServers": {
    "geminirider": {
      "command": "/Users/yourname/.local/bin/geminirider",
      "args": ["mcp"]
    }
  }
}
```

重新加载宿主的 MCP 配置或重启宿主。确认能看到以下四个工具，再让宿主调用。例如：

> 使用 geminirider 查看会话池，然后把当前项目的 README 审阅交给 Gemini。只列出三条改进建议，不改文件。等任务完成后告诉我结果。

| 工具 | 必填参数 | 可选参数 |
| --- | --- | --- |
| `gemini_pool_status` | 无 | 无 |
| `gemini_dispatch` | `project`（绝对路径）、`prompt` | `route`、`model`、`timeout` |
| `gemini_status` | 无 | `task_id`、`wait_seconds` |
| `gemini_followup` | `task_id`、`prompt` | `route`、`model`、`timeout` |

MCP 派发和追问会先返回任务 ID。保持连接，在同一连接上用 `gemini_status` 查询；可设置 `wait_seconds` 等待进度变化。关闭 MCP 进程会取消其活动任务。CLI 可用 `geminirider status` 查看全部任务。

### Antigravity Desktop 与 CLI

Desktop 与 CLI 共用上表中的用户配置。Desktop 在新会话中可逐次批准工具调用。
使用 `agy -p` 非交互运行时，默认权限可能拒绝 MCP 请求，即使进程退出码为 0。
以下示例只给本次命令授权派发和状态查询。请在已关联的临时目录中运行，先准备一个空闲会话。

```sh
agy --settings '{"permissions":{"allow":["mcp(geminirider/gemini_dispatch)","mcp(geminirider/gemini_status)"]}}' \
  -p "仅调用 geminirider。用 gemini_dispatch 向项目 $PWD 派发一次任务，要求仅返回 OK。用 gemini_status 等待完成，报告 task_id 和最终状态。"
```

用 `geminirider status <task_id>` 核对状态，并检查项目下的结果文件。

## 选择执行通道

`dispatch` 和 `followup` 接受可选的 `route`。默认超时 `timeout` 为 600 秒。

| 路由 | 行为 |
| --- | --- |
| `app_only`（默认） | 仅使用 Gemini.app。不会自动启动已退出的应用，也不会自动调用 API |
| `auto_fallback` | 新任务优先使用桌面。在确认尚未发送且遇到密码锁屏、会话池满载重试耗尽或应用退出时，可切换到已配置的无头通道 |
| `headless_only` | 跳过桌面，直接使用 Gemini CLI 或 API，无需桌面预热 |

无头通道需要在**启动 GeminiRider 的进程环境**中提供已完成非交互认证的 `gemini` 命令或 `GEMINI_API_KEY`。新任务优先选择 CLI。API 只接收任务文本和追问历史，无法读取本机项目文件。切换通道可能使用不同的账号、配额或计费方式。真实锁屏降级仍待实机验证。

## 窗口行为

GeminiRider 保留 Gemini.app 原生快捷键。要持续后台派发，请用 ⌘H 隐藏或 ⌘M 最小化。⌘W 关闭最后一个窗口后，桌面请求等待手动恢复。⌘Q 退出后不会自动重拉应用。

如果之前为 v0.1.0 手动安装了快捷键监听登录项，升级 CLI 不会自动卸载独立的旧服务。可参考[迁移说明](docs/M3-VALIDATION.md#迁移旧登录项)。

## 常见问题

| 现象 | 处理方法 |
| --- | --- |
| `accessibility_denied` | 核对实际运行的二进制路径和辅助功能授权，更新后必要时移除旧条目再添加 |
| `unprepared` 或池中没有可用会话 | 核对当前 Gemini 账号及关联目录，再在目标项目运行 `prepare-pool` |
| `mount_mismatch` | 会话的目录标签与目标不匹配，该会话已被隔离。检查关联目录后重新预热 |
| `waiting_for_window` | 超时前从 Dock 打开主窗口即可继续，不必重发。逾期会返回 `window_timeout` |
| `MAYBE_SENT` | 请求可能已发送。先查状态和结果文件，避免重复派发 |
| `app_closed` | 手动启动 Gemini.app，确认已登录且窗口可用 |
| 终端与宿主看到的任务不同 | 对齐 `GEMINIRIDER_STATE_DIR`。默认是 `/tmp/geminirider-state`，自定义时使用当前用户独占的绝对路径（权限 700） |

进一步阅读：[架构与协议](docs/ARCHITECTURE.md) · [验收记录](docs/M3-VALIDATION.md) · [Agent 分流示例](docs/AGENTS-snippet.md) · [Skill 模板](docs/SKILL.md)

[MIT 许可证](LICENSE) · [第三方声明](NOTICE)
