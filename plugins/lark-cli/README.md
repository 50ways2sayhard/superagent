# 飞书机器人外置插件（`lark-cli`，`sa-ext/v1`）

这是 SuperAgent 内置 `lark_bot` 的独立外置进程实现，通过 `sa-ext/v1`（JSON-RPC 2.0 over stdio NDJSON）与 Hub 通信，零外部依赖，可与内置 `lark_bot` 在同一 Hub 上并行共存。

## 前置条件
- 已安装并登录 `lark-cli`（默认路径 `/opt/homebrew/bin/lark-cli`），且机器人身份可用（`lark-cli auth status` 显示 `identities.bot.available: true`）。

## 安装与自检
```bash
superagent plugin install ./plugins/lark-cli
superagent plugin list
superagent plugin test lark-cli
```

## 在 GUI 中启用
1. 打开 **设置 → 外部接入 → 新增外部接入**。
2. 选择 **扩展插件** → 选中 **飞书机器人 (lark-cli 外置插件)** 模板。
3. 按需调整 `触发范围 (chatMode)`、`群聊按话题回复`、`lark-cli 路径`、`Profile`，并在 **高级配置** 中填写 `policy.allowedSenders`（允许触发的 `open_id`）与 `policy.actorLogin`。
4. 点击 **测试连接** 确认状态就绪后保存（零重启热插拔）。

## 认证失效恢复
当 `lark-cli` 报告鉴权或权限错误时，插件会上报 `status/update { state: "auth_required" }` 并停止退避重连；在终端重新执行 `lark-cli auth login` 后点击「立即同步」即可恢复。
