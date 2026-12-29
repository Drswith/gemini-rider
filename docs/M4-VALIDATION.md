# M4 · GeminiRider v0.1.2 验收

2026-12-29，Apple Silicon，macOS 27.2.1。使用真实 Gemini.app、临时空项目、独立的 GEMINIRIDER_STATE_DIR 和 JSON-RPC stdio 连接。以下为发布前的本地验收。

## P0 与 P1 实机记录

| 场景 | 操作与观测 |
| --- | --- |
| 首次派发 | 已关联父目录，新建子目录，初始池为空。未调用 prepare-pool。后台首轮自动预热后提交，返回 M4-background 和 DONE。首次预热的旧 30 秒上限曾返回 notReady，改为最多 90 秒，仍受请求总超时约束。 |
| 恢复与追问 | 移走临时池文件，保留受管副本。新进程用原 task_id 追问，命中原会话，sequence 为 1。文件保留首轮并追加 M4-follow 和第二个 DONE。恢复范围限于登记过的会话 ID。 |
| 目录授权 | 改用未关联的临时目录，返回 folder_not_connected、路径、手动授权步骤与退出码 13。未显示系统授权窗口。 |
| 模型 | 查询得到 Carbon、Helium、Neon。默认 Neon 生效。无效名称在发送前失败，返回可用列表，查询仍为 Neon。发行构建显式 Carbon 覆盖默认 Helium。保持 MCP 进程运行，在独立 HOME 中设置及清除默认模型，均在下一次查询生效。 |
| 并发 | 第一条追问在执行时，第二个 MCP 进程提交独立任务。自动扩到两个不同 ID，分别写入预期内容，无串话。结束后主槽位 idle，弹性槽位 standby。回收指释放租约并停止优先调度，保留 Gemini 会话。 |
| 焦点 | 使用 NSWorkspace.didActivateApplicationNotification 监测。第一次前台试验不计入后台验收。切回 Codex 后的建槽、派发、追问与扩容期间没有 Gemini 激活事件。18:08:41 用户确认主动切换，复查期间曾报 model_restore_failed。切回其他应用后连续三次枚举均回到 Neon。未覆盖所有 Space 或手动干预时的回滚。 |

## 宿主与交付

使用临时 HOME 运行本地安装两次。七份配置覆盖 Claude Code、Antigravity Desktop 与 CLI、Cursor Agent CLI、Codex CLI、OpenCode Desktop 与 CLI、Pi 和 DeepSeek Harness Desktop。核对旧配置保留与重复注册。

- Claude Code 和 OpenCode 报告已连接。OpenCode 需等待服务加载，隔离服务使用独立端口。
- Pi 与 Cursor 列出五个工具。Cursor 新配置需批准 MCP 后才能列举。
- Codex、Antigravity CLI 读取已启用的注册项。DeepSeek Harness 的配置合成结果包括 geminirider。
- 本轮验证注册和 MCP 通道。九个宿主的逐一模型调用属于 v0.1.1 实测，本轮没有将其重复计为 v0.1.2 的端到端测试。

复查命令在仓库根目录执行。

```sh
swift test --no-parallel
./scripts/package.sh
./scripts/test-install.sh
(cd .build/dist && shasum -a 256 -c SHA256SUMS)
```

真实锁屏降级仍归 DRS-374，未执行。
