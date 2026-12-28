# ADR-0006：标准化插件包、显式安装流程与 Credential Vault

- **状态**：已采纳（Phase 1–4 已完成，2026-12-23）
- **关联文档**：[`ADR-0005`](0005-external-process-extension-protocol.md)、[`ADR-0001`](0001-backend-layers-and-adapters.md)、[`ADR-0002`](0002-gui-layers-and-narrow-repositories.md)、[`ADR-0003`](0003-cross-stack-contracts-and-testing.md)、[`docs/PLUGIN_LIFECYCLE.md`](../PLUGIN_LIFECYCLE.md)

## 背景
[`ADR-0005`](0005-external-process-extension-protocol.md) 确立了 `sa-ext/v1` 外置独立进程协议与四层抗洪峰护栏，但当前插件体系仍假设本机已预装外部 CLI 与登录态：
- `superagent plugin install` 仅支持本地目录拷贝，不支持压缩包 / Git / npm 分发、私有依赖安装或开发期软链接；
- `plugin.yaml` 缺少兼容性声明、系统级前置环境探测（`prerequisites`）、私有安装步骤（`setup`）与鉴权向导元数据（`auth`）；
- 运行态虽预留了 `auth_required` 与 `capabilities.auth`，但缺少针对缺失二进制/环境的 `setup_required` 状态、交互式 OAuth RPC 以及独立于 `integrations.yaml` / `hub.db` 的动态凭据托管（Credential Vault）。

同时，`initialize` 在启动、热重载与 `dryRun` 测试时都会高频调用，必须保持毫秒级纯握手，严禁在 `initialize` 阶段静默安装依赖或阻塞等待人类登录。

## 决策

1. **标准化插件包结构（`sa-plugin` v1，向后兼容现有 `plugin.yaml`）**
   - 目录规范：`<plugin-id>/` 下包含 `plugin.yaml`（唯一必需清单）、可选 `OVERVIEW.md`（目录/详情说明）、可选 `assets/`（图标/截图）及任意语言实现。
   - 在既有字段（`id`、`name`、`version`、`sourceName`、`humanChannel`、`display`、`entry`、`capabilities`、`configSchema`）基础上，新增 4 个可选区块：
     - `requirements`：`protocol`（`sa-ext/v1`）、`hub`（SemVer 范围）、`os`（`darwin`/`linux`/`win32`）。
     - `prerequisites`：外部工具/运行时静态探测项（`id`、`label`、`kind: binary | runtime`、`command`、`checkArgs`、`minVersion`、`install` 分平台提示命令与 `manualUrl`），无需拉起插件进程即可预检。
     - `setup`：插件目录内私有准备步骤（`steps: [{ label, command, args, timeoutSec }]`），如 `npm ci --omit=dev --ignore-scripts` 或创建 `.venv`。
     - `auth`：鉴权交互声明（`mode: external_cli | device_code | browser_redirect | none`、`loginCommand`、`description`）。
   - 区分两种安装形态：
     - **托管安装（`managed`）**：落盘 `<hubDir>/plugins/<id>/` 并写入 `install.json`（`{ mode: "managed", source, version, checksum, installedAt }`），`update` 替换，`remove` 清理整个托管目录。
     - **本地开发链接（`link`，跨平台指针方案）**：不依赖 OS 符号链接（避免 Windows 无开发者模式/管理员权限限制），改为在 `<hubDir>/plugins/<id>/` 下写入 `install.json` 指针文件（`{ mode: "link", sourceDir: "<absPath>", linkedAt }`）。`discovery.ts` 读取指针后从 `sourceDir` 加载 `plugin.yaml` 并按 `sourceDir` 解析相对 `entry.args`；`remove` 仅删除 `<hubDir>/plugins/<id>/` 指针目录，绝不触碰用户源码目录。

2. **多源获取与两段式信任闸门（Preview → Confirm → Execute）**
   - 支持本地目录（含 `--link`）、离线 `.tgz` 归档、`github:owner/repo[@ref][:subdir]`、`npm:<pkg>[@ver]`，并预留静态 `registry.json` 索引（类似 Homebrew Tap，无需中心化服务端）。
   - 插件为无沙箱可信代码：安装/更新时**强制**先返回预览清单（申请的 `capabilities`、将执行的 `setup.steps`、缺失的 `prerequisites` 与建议安装命令），经用户显式确认后才执行；npm 拉取默认禁用隐式 `postinstall` 脚本，仅跑 `plugin.yaml` 显式声明的步骤。
   - 私有 `setup.steps` 仅在插件自身目录内执行；系统级 `prerequisites` 缺失时，预览/确认弹窗同时展示可复制命令，并支持用户显式勾选**「由 SuperAgent 代为执行」**（二次确认后由 Hub 代跑声明的安装命令）。全程输出流式持久化至插件专属 `install.log`。
   - **热更新（`update` 免重启 Hub）**：采用 3 步原子切换——① 在 `<hubDir>/plugins/.staging/<id>-<ts>/` 预构建并执行 `setup.steps` 与 `dryRun` 自检（失败则清理 staging，线上旧子进程零受影响）；② 对引用该插件的运行中实例发 `shutdown` 优雅停旧，将旧目录暂移 `.backup` 并原子 `rename` 新目录落位，更新 `install.json`；③ 立即触发 `reloadPlugin` 拉起新子进程（切换间隙出站经 `outbox` 自动重试，拉起失败自动从 `.backup` 回滚）。`--link` 开发插件通过 `superagent plugin reload <id>` 即时热重启子进程。

3. **`sa-ext/v1` 协议增量扩展（向后兼容）**
   - 运行态新增 `setup_required`（连同可选结构化 `remediation: { missing, installCommand?, loginCommand?, docUrl?, summary }`）。与 `auth_required` 相同，Hub 收到 `setup_required` 后立即停止无意义的指数退避重连，等待用户修复后点「重新检测」。
   - `initialize` 仍严格保持无副作用纯握手；运行期探测失败在 `initialized` 后或 `health/check` 中上报。
   - 新增可选鉴权 RPC：`auth/begin`（返回 `verificationUrl`/`userCode` 或 `authorizationUrl`）、`auth/poll`、`auth/complete`、`auth/logout`，以及向插件进程注入 Vault token 的受控通道。

4. **Hub Credential Vault（`src/adapters/vault/`）**
   - 动态轮转的 `access_token` / `refresh_token` **严禁**写入 `integrations.yaml`（避免触发 `fs.watch` 热重载）或 `hub.db`（避免污染只读排障导出与快照）。
   - 定义统一 `CredentialVault` 端口：macOS 优先使用系统 Keychain，无 Keychain 或非 macOS 环境自动降级为 `<hubDir>/vault/<integrationId>.enc`（mode `0600` 加密文件）。
   - 按 `integrationId` 强隔离；删除对应 integration 实例时联动清理 Vault 记录。

5. **跨端零重启管理（Hub API + CLI + GUI）**
   - Hub API 新增 `/api/v1/plugins/*`（列表、安装预览、确认安装、重跑 setup、查看日志、更新、卸载）与 `/api/v1/integrations/auth/*`（发起/轮询/完成/注销鉴权 + OAuth 本地回调端点）。
   - CLI 扩展为 `superagent plugin <list|install|setup|test|logs|update|remove>`，与 GUI 共用同一套 Hub 安装与探测引擎。
   - GUI「外部接入」页新增已安装插件管理与安装预览抽屉，并在插件实例卡片上为 `setup_required` / `auth_required` 提供「修复环境 / 去登录 / 查看日志 / 重新检测」动作条。

## 约束与验证
- 遵守 [`ADR-0001`](0001-backend-layers-and-adapters.md) / [`ADR-0002`](0002-gui-layers-and-narrow-repositories.md) / [`ADR-0003`](0003-cross-stack-contracts-and-testing.md)：新增端点同步更新 `src/api/routes/`、`clients/gui/lib/core/protocol/superagent_client.dart`、`clients/gui/lib/core/models/hub_models.dart` 及黄金 JSON 契约测试；`src/hub/` 零直连 SQL、零 `node:http`。
- 禁止在 `initialize` 阶段执行安装、网络下载或阻塞登录；所有外部安装命令必须经过用户显式确认闸门且完整留痕。
- 验证矩阵：清单解析与 `prerequisites` 探测单测、多源安装器/回滚/`--link` 测试、`CredentialVault` 隔离与清理测试、伪造 `setup_required`/`device_code`/`browser_redirect` 插件 E2E 测试、以及 Flutter GUI 安装预览与状态卡片 Widget 测试。
