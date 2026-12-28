# 飞书机器人（lark-cli）

通过本机 `lark-cli` 长连接接入飞书私聊与群聊 `@机器人` 消息，以机器人身份双向回复（`sa-ext/v1` 独立子进程）。

- **鉴权模式**：`external_cli`（复用本机 `lark-cli auth login` 登录态）
- **能力**：双向渠道（支持群聊话题回复）、`setup_required` / `auth_required` 修复提示
- **前置依赖**：`lark-cli`（缺失时支持在安装确认向导中一键代装或手动执行 `brew install larksuite/tap/lark-cli`）
