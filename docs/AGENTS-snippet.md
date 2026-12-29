## GeminiRider 分流

由主 Agent 负责架构、跨模块修改、权限决策、合并与最终验证。已获用户授权的独立单文件修复、
补测试、注释与文档、只读仓内检索可分流。仅传入必要的工作区、文件范围、验收命令和预期产物。
避免同一文件被两个任务同时修改，不向其他通道传出密钥、个人信息或未获授权的代码。

1. 直接派发，已授权目录按需自动准备会话。需要指定模型时用 gemini_list_models 获取名称。遇到 folder_not_connected 时转达指引，等待用户授权。
2. gemini_dispatch 传 project 绝对路径和 prompt，默认 app_only。只有允许切换账号与费用时
   使用 auto_fallback。headless_only 直接使用已配置的 CLI 或 API。
3. 保存 task_id，继续独立工作。用 gemini_status 查询，必要时传 wait_seconds 等待进度。
   MAYBE_SENT 禁止重发。完成后读取该任务 result.md 和实际 diff，运行验收命令。
4. 使用同一 task_id 和新的 prompt 调用 gemini_followup。需要保留无头路由时显式传 route。
   最终由主 Agent 汇报改动、测试和未验证的边界。
