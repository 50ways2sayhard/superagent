# GitLab 外置插件（`plugins/gitlab`，`sa-ext/v1`）

独立零依赖的 GitLab 插件，默认复用本机 `glab` 登录态，兼顾内网无公网轮询与被动 Webhook 接入。

## 安装与自检
```bash
superagent plugin install ./plugins/gitlab
superagent plugin test gitlab
```

## 常用配置
- **本机 `glab` 登录态（默认）**：确认已执行 `glab auth login --hostname <your-gitlab-host>`，填入 `host` 以及 `projects`（如 `ios/app`）或 `watchedMrs`（如 `ios/app!908`）。
- **Private Token**：切换 `authMode` 为 `token`，在高级配置填写 `token`。
- **仅 Webhook**：切换 `authMode` 为 `webhook_only`，按需填写 `webhookSecret` 校验 `X-Gitlab-Token`。
