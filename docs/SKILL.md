---
name: geminirider
description: 在已授权的本机工作区异步分流单文件修复、补测试、文档或只读检索，并核验 GeminiRider 结果。
---

遵循同目录 AGENTS-snippet.md 的分流边界和工具顺序。派发前确认宿主已连接 geminirider mcp，
且用户允许使用对应通道。示例请求如下，将目录与目标替换为本次已授权范围。

```json
{"name":"gemini_dispatch","arguments":{"project":"/absolute/project","prompt":"只读检查 README.md 的失效相对链接，逐项报告行号。","route":"app_only"}}
```

收到任务 ID 后，使用 gemini_status 等待本轮结束。以 result.md 最后一行独立 DONE 和任务终态
共同判断完成。缺少上下文时通过 gemini_followup 追问；不根据中间进度宣布成功。
