# 插件全生命周期流程图（`sa-plugin` v1 / `sa-ext/v1`）

本文档为 [`ADR-0006`](adr/0006-plugin-packaging-install-and-auth.md) 的配套图示，展示标准化插件包从获取、安装准备、运行握手、异常恢复、登录鉴权到更新/卸载的完整生命周期。

---

## 图 1：插件包与运行实例全生命周期状态机

> 明确区分「退避自动重连」与「暂停重连等待人工处理」的状态边界。

```mermaid
stateDiagram-v2
  [*] --> Uninstalled: 发现来源(本地/tgz/GitHub/npm)

  state "包生命周期" as pkg {
    Uninstalled --> Previewing: 请求安装(拉取与静态预检)
    Previewing --> Uninstalled: 取消或 requirements 不兼容
    Previewing --> Installing: 用户显式确认(可选代跑 prerequisites)
    Installing --> Installed: setup 成功与 dryRun 自检完成
    Installing --> InstallFailed: setup 或前置安装失败(保留 install.log)
    InstallFailed --> Previewing: 重试或修复后重新安装
    Installed --> Updating: update(新版本/新 ref)
    Updating --> Installed: Staging 预构建->停旧->原子切换->热重启子进程(免重启 Hub)
    Installed --> Uninstalled: remove(托管删目录/link 仅删指针)
  }

  state "实例运行态(plugins.yaml 启用后)" as rt {
    Idle --> Handshaking: 启动子进程(initialize 纯握手)
    Handshaking --> Connected: initialized 完成且流就绪
    Handshaking --> SetupRequired: 缺命令/缺依赖(暂停退避重连)
    Handshaking --> AuthRequired: 缺登录态/Token 失效(暂停退避重连)
    Handshaking --> ErrorBackoff: 临时异常/进程退出(指数退避重连)

    Connected --> SetupRequired: 运行期依赖损坏(暂停退避重连)
    Connected --> AuthRequired: 401/403/Token 过期(暂停退避重连)
    Connected --> ErrorBackoff: 断线/崩溃(指数退避重连)
    Connected --> CircuitOpen: L4 限流或协议错误超阈值(杀进程/停重启)

    ErrorBackoff --> Handshaking: 退避定时器到期(2s->5s->10s->30s)
    SetupRequired --> Handshaking: 用户修复环境后点重新检测
    AuthRequired --> Handshaking: 用户完成登录或 OAuth 后重连
    CircuitOpen --> Handshaking: 用户排障后点重置/同步

    Connected --> Disabled: 停用(shutdown 优雅退出)
    SetupRequired --> Disabled: 停用
    AuthRequired --> Disabled: 停用
    ErrorBackoff --> Disabled: 停用
    CircuitOpen --> Disabled: 停用
    Disabled --> Handshaking: 重新启用(热重载零重启)
  }

  Installed --> Idle: 新增并启用实例
  Connected --> [*]: 删除实例(同步清理 Vault)
  Disabled --> [*]: 删除实例(同步清理 Vault)
```

---

## 图 2：显式安装与环境准备时序图（Preview → Confirm → Execute）

> `initialize` 绝不执行安装或下载；所有依赖准备和系统 CLI 安装均在用户确认后发生，并写入 `install.log`。

```mermaid
sequenceDiagram
  autonumber
  actor User as 用户(CLI / GUI)
  participant Hub as Hub 安装引擎
  participant Source as 包来源(本地/tgz/GitHub/npm)
  participant Host as 本机环境 / Shell
  participant Plugin as 插件进程(dryRun)

  User->>Hub: 发起安装(source, mode=managed 或 link)
  Hub->>Source: 拉取包或读取本地目录(npm 禁用隐式 postinstall)
  Source-->>Hub: plugin.yaml + OVERVIEW.md + 代码
  Hub->>Hub: 校验 plugin.yaml 与 requirements(protocol/hub/os)
  Hub->>Host: 静态探测 prerequisites(PATH / checkArgs / minVersion)
  Host-->>Hub: 缺失项清单与对应平台安装命令
  Hub-->>User: 返回安装预览(capabilities + setup.steps + 缺失 prerequisites)

  alt 用户取消
    User-->>Hub: 取消安装
    Hub->>Hub: 清理临时下载目录
  else 用户显式确认(可勾选由 SuperAgent 代跑 prerequisites)
    User->>Hub: 确认安装(runPrerequisites=true/false)
    alt mode = managed
      Hub->>Hub: 落盘 plugins/<id>/ 并写入 install.json(mode=managed)
    else mode = link(跨平台指针)
      Hub->>Hub: 仅写入 plugins/<id>/install.json(mode=link, sourceDir)
    end
    opt 勾选了由 SuperAgent 代跑缺失 prerequisites
      Hub->>Host: 执行声明的系统级安装命令(流式写 install.log)
      Host-->>Hub: 退出码与日志输出
    end
    opt 存在 setup.steps
      Hub->>Host: 在插件目录内执行 setup.steps(流式写 install.log)
      Host-->>Hub: 退出码与日志输出
    end
    Hub->>Plugin: spawn + initialize(dryRun=true)
    Plugin-->>Hub: plugin meta + capabilities
    Hub->>Plugin: health/check
    Plugin-->>Hub: ok 或 setup_required / auth_required
    Hub->>Plugin: shutdown
    Hub-->>User: 返回安装结果(已就绪 / 待登录 / 查看 install.log)
  end
```

---

## 图 3：运行期登录鉴权与 Credential Vault 时序图

> 动态 OAuth `access_token` / `refresh_token` 严禁写入 `plugins.yaml`、`mcps.yaml` 或 `hub.db`，统一由 `CredentialVault` 按 `integrationId` 隔离托管。

```mermaid
sequenceDiagram
  autonumber
  actor User as 用户(GUI / CLI)
  participant Hub as Hub 控制面 & 驱动
  participant Vault as CredentialVault(Keychain / 0600 文件)
  participant Plugin as 插件进程
  participant IdP as 外部鉴权服务(OAuth / CLI)

  Plugin-->>Hub: status/update(auth_required, detail, remediation)
  Hub->>Hub: 暂停指数退避重连，卡片展示去登录动作条

  alt auth.mode = external_cli(如 lark-cli)
    User->>IdP: 终端执行 loginCommand 完成授权
    IdP-->>User: 写入外部 CLI 本地登录态
    User->>Hub: 点击重新检测 / 重新连接
    Hub->>Plugin: spawn + initialize + health/check
    Plugin-->>Hub: status/update(connected)
  else auth.mode = device_code
    User->>Hub: 点击去登录
    Hub->>Plugin: auth/begin(mode=device_code)
    Plugin->>IdP: 申请 device code
    IdP-->>Plugin: verificationUrl + userCode + interval
    Plugin-->>Hub: 返回 verificationUrl 与 userCode
    Hub-->>User: 展示验证码并打开授权页
    loop 轮询直到授权完成或过期
      Hub->>Plugin: auth/poll(sessionId)
      Plugin->>IdP: 检查授权状态
    end
    IdP-->>Plugin: access_token + refresh_token
    Plugin-->>Hub: 返回 tokens(仅内存传递)
    Hub->>Vault: save(integrationId, tokens)
    Hub->>Plugin: 注入 token 并重启/恢复连接
    Plugin-->>Hub: status/update(connected)
  else auth.mode = browser_redirect(OAuth2 + PKCE)
    User->>Hub: 点击去登录
    Hub->>Plugin: auth/begin(redirectUri, state)
    Plugin-->>Hub: authorizationUrl
    Hub-->>User: 打开浏览器授权页
    User->>IdP: 确认授权
    IdP-->>Hub: 回调 /api/v1/integrations/auth/callback(code, state)
    Hub->>Plugin: auth/complete(code, state)
    Plugin->>IdP: 换取 tokens
    IdP-->>Plugin: access_token + refresh_token
    Plugin-->>Hub: 返回 tokens
    Hub->>Vault: save(integrationId, tokens)
    Hub->>Plugin: 注入 token 并恢复连接
    Plugin-->>Hub: status/update(connected)
  end
```

---

## 图 4：托管安装 vs `--link` 目录布局与卸载清理边界

> `--link` 使用纯 JSON 指针文件 `install.json` 而非 OS 符号链接，保证 macOS / Linux / Windows 行为一致。

```mermaid
flowchart LR
  subgraph hub["<hubDir>/ (~/.superagent)"]
    subgraph managed["plugins/slack-bot/ (mode: managed)"]
      m_meta["install.json(mode=managed, checksum)"]
      m_log["install.log"]
      m_yaml["plugin.yaml"]
      m_code["实现代码与私有依赖"]
    end

    subgraph linked["plugins/my-dev-plugin/ (mode: link)"]
      l_meta["install.json(mode=link, sourceDir)"]
      l_log["install.log"]
    end

    vault["vault/<integrationId>.enc (或系统 Keychain)"]
  end

  subgraph dev["用户源码目录 (/Users/.../my-dev-plugin)"]
    d_yaml["plugin.yaml"]
    d_code["源码与开发依赖"]
  end

  l_meta -.->|"discovery 按 sourceDir 解析"| d_yaml
  l_meta -.->|"相对 entry.args 基于 sourceDir"| d_code

  rm_m["remove slack-bot"] -->|"删除整个目录"| managed
  rm_l["remove my-dev-plugin"] -->|"仅删除指针目录(保留源码)"| linked
  rm_i["deleteIntegration(id)"] -->|"联动清理凭据"| vault
```
