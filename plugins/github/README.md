# GitHub 外置插件（`plugins/github`，`sa-ext/v1`）

独立零依赖的 GitHub 插件，兼容现有内置 `githubSource` 行为，并额外支持 Device Flow OAuth（Credential Vault）与无公网 ETag 轮询。

## 安装与自检
```bash
superagent plugin install ./plugins/github
superagent plugin test github
```

## 常用配置
- **本机 `gh` CLI（默认）**：先执行 `gh auth login`，填入 `repos` 与 `botLogin`。
- **Device Flow（Vault）**：切换 `authMode` 为 `device_code`，在高级配置填入 GitHub OAuth App 的 `oauthClientId`，保存后点击卡片上的「去登录」。
- **Webhook 验签**：按需配置 `webhookSecret`（校验 `X-Hub-Signature-256`）。
