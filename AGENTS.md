# AGENTS.md — SuperAgent 仓库指南

SuperAgent（当前为 v0.6 单节点控制面 + Role 协作层）接收来自 GitHub、CLI、GUI、Cron 与 Agent 内部事件的请求，将其转化为 `Ticket`，经主会话（Router）评估路由、Role 协作编排，并交给本机编码 Agent（Claude Code、Codex、pi）执行与交叉审查。核心领域术语遵循 [`ARCHITECTURE.md`](ARCHITECTURE.md) §0。

---

## 工作前必读（文档索引）

修改任何代码前，请先阅读与你改动范围对应的文档：

| 文档 | 内容与用途 |
| :--- | :--- |
| [`GLOSSARY.md`](GLOSSARY.md) | 统一领域术语与架构模块词汇（与 `ARCHITECTURE.md` §0 同步） |
| [`docs/adr/README.md`](docs/adr/README.md) | 架构决策记录（ADR）索引：分层目录、契约校验与防劣化约束 |
| [`docs/ARCHITECTURE_OPTIMIZATION_PLAN.md`](docs/ARCHITECTURE_OPTIMIZATION_PLAN.md) | 全栈分层与模块化优化路线（Phase 0–4） |
| [`docs/HARNESS_EFFICIENCY_ROADMAP.md`](docs/HARNESS_EFFICIENCY_ROADMAP.md) | Harness 效率与 Inbox-Outbox 正交优化路线图（P1–P8 / Wave 1–3） |
| [`docs/AGENT_WORKFLOW.md`](docs/AGENT_WORKFLOW.md) | 编码原则、工作流程、独立 Review、Subagent 路由与 Postmortem 规范（原 `CLAUDE.md` 主体规则） |
| [`docs/postmortems/README.md`](docs/postmortems/README.md) | 各模块 Standing rules（改哪块就先读对应区域的规则） |
| [`ARCHITECTURE.md`](ARCHITECTURE.md) | 整体架构设计、术语表、§14 里程碑进度与设计偏差表 |
| [`docs/DEVELOPMENT.md`](docs/DEVELOPMENT.md) | 后端开发环境约束、模块概述与测试分层说明 |
| [`docs/GUI.md`](docs/GUI.md) | GUI 客户端架构设计、布局规范与 G1–G7 里程碑规划 |
| [`src/AGENTS.md`](src/AGENTS.md) | **服务端（Node.js TypeScript 后端与 CLI）专属指南** |
| [`clients/gui/AGENTS.md`](clients/gui/AGENTS.md) | **GUI 客户端（Flutter + Forui + BLoC）专属指南** |

---

## 仓库目录结构

```text
superagent/
├── AGENTS.md                   # 本文件：仓库总览、功能索引与全局规范
├── CLAUDE.md                   # Claude Code 入口（通过 @AGENTS.md 引入本指南）
├── ARCHITECTURE.md             # 总体设计文档与 §14 里程碑/偏差记录
├── package.json                # Node.js >= 24 ESM 后端与 `superagent` CLI 入口
├── tsconfig.json               # TypeScript 严格检查配置（erasableSyntaxOnly + noEmit）
├── GLOSSARY.md                 # 统一领域与架构术语表
├── .oxlintrc.json              # 后端 Oxlint 静态检查规则（原生支持 TS 7.0）
├── .oxfmtrc.json               # 后端 Oxfmt 代码格式化配置（与 .oxlintrc.json 忽略规则一致）
├── .editorconfig               # 跨编辑器缩进与换行规范（TypeScript / Dart）
├── .githooks/pre-commit        # 原生 Git pre-commit 钩子（对暂存区内容跑 oxfmt/oxlint/dart format）
├── config/examples/            # capabilities / roles / workers / hub 配置示例模板
├── src/                        # 服务端源码（详见 src/AGENTS.md）
│   ├── protocol/               # Hub ↔ Runner ↔ Client 纯契约与 WS/Report 校验
│   ├── domain/                 # Source-neutral Trigger 与 Source 端口定义
│   ├── config/                 # 统一配置 Schema、默认值、SA_* ENV 与 YAML 读写
│   ├── hub/                    # Hub 控制面（hub.ts / shared / repos / store / services / engine / inspect / session / orchestration / control）
│   ├── adapters/               # 可插拔适配器层（sources / runner / sessions / terminal）
│   ├── api/                    # 对外 HTTP / WS 网关层（http.ts / fs-browse.ts / routes/*，零 SQL）
│   └── server/                 # 进程启动与总装配根
├── clients/
│   ├── cli/                    # `superagent` 命令行客户端
│   └── gui/                    # Flutter 3.47.9 跨平台 GUI（详见 clients/gui/AGENTS.md）
├── plugins/                    # 官方插件（github / gitlab / lark-cli / webhook，纳入 oxfmt 格式化与 oxlint 静态检查）
├── scripts/                    # 构建与钩子辅助脚本（run-dart / run-flutter / setup-githooks，纳入 oxfmt 格式化与 oxlint 静态检查）
├── test/                       # 后端与 E2E 测试（architecture / adapters / hub / runner / server / sources / cli / e2e / support）
└── docs/                       # AGENT_WORKFLOW.md、DEVELOPMENT.md、GUI.md、postmortems/
```

> 注：本地运行或测试残留的 `work/`、`hub.db`、`superagent.db` 等运行时文件不属于源码提交内容。

---

## 跨栈功能索引（Feature Index）

| 核心功能 | 服务端路径（`src/`） | GUI 路径（`clients/gui/`） | 验证与测试入口 |
| :--- | :--- | :--- | :--- |
| **工单接入、Eval 路由与生命周期** | `src/hub/engine/{intake,eval,assignments,reports,context,journal}.ts` | `lib/features/tickets/{state,ui}/`、`lib/features/connect/state/connection_bloc.dart`、`lib/features/shell/ui/sidebar/`、`lib/features/conversation/{state,ui}/` | `test/hub/hub.test.ts`、`test/hub/restart.test.ts`、`test/e2e/m1.test.ts` |
| **主会话（Router）与 Role 协作 / 交叉审查** | `src/hub/session/main-session.ts`、`src/adapters/sessions/`、`src/hub/orchestration/roles.ts` | `lib/features/main_session/{state,ui}/`（主会话流与时间线）、`lib/features/conversation/{state,ui,ui/cards}/`（投影、气泡与卡片）、`lib/features/governance/{state/governance_bloc.dart,ui/roles/}`（角色管理） | `test/hub/main-session.test.ts`、`test/hub/roles.test.ts`、`test/hub/review.test.ts`、`test/hub/relay.test.ts`、`test/e2e/m6.test.ts` |
| **项目管理与 `@project` 工作区** | `src/hub/shared/projects.ts`、`src/api/fs-browse.ts`、`src/config/projects.ts` | `lib/features/governance/{state/governance_bloc.dart,ui/projects/}`、`lib/features/shell/ui/{center/project_mention.dart,dialogs/directory_picker_dialog.dart}`、`lib/core/platform/directory_picker.dart` | `test/hub/projects.test.ts`、`test/widget_test.dart` |
| **本地 Runner、Placement 与 Agent 适配** | `src/adapters/runner/{runner,runtime,archive,skill-cache}.ts`、`src/adapters/runner/agents/`、`src/hub/engine/placement.ts` | `lib/features/governance/ui/{roles,executors}/`（角色与本机执行器配置视图） | `test/hub/placement.test.ts`、`test/runner/*.test.ts` |
| **Client HTTP/WS API 与 CLI** | `src/api/{http,fs-browse}.ts`、`src/api/routes/*`、`src/adapters/sources/{cli,gui}.ts`、`src/hub/store/users.ts`、`clients/cli/` | `lib/core/protocol/superagent_client.dart`、`lib/core/models/hub_models.dart` | `test/hub/client-api.test.ts`、`test/cli/*.test.ts` |
| **事件源（GitHub / Cron / Internal）** | `src/adapters/sources/github/`、`src/hub/services/cron.ts`、`src/hub/shared/{internal,policy}.ts` | — | `test/sources/github-webhook.test.ts`、`test/hub/cron.test.ts`、`test/hub/internal.ts` |
| **可观测性、暂停、反馈回测与决策库** | `src/hub/inspect/`、`src/hub/services/{pause,decision-log}.ts` | `lib/features/tickets/ui/inspector/`、`lib/features/insights/{state/insights_bloc.dart,ui/}`（Inspector、记忆/决策库、观测大盘） | `test/hub/observability.test.ts`、`test/e2e/control.test.ts`、`test/e2e/m4.test.ts`、`test/e2e/m5.test.ts` |
| **服务端配置与启动装配** | `src/config/*`、`src/server/{main,serve}.ts` | `lib/features/connect/ui/connect_view.dart`、`lib/core/storage/connection_storage.dart` | `test/server/hub-config.test.ts`、`test/cli/init.test.ts` |

---

## 常用开发与验证命令

### 服务端与 CLI（仓库根目录，Node.js ≥ 24）

```bash
npm install                                   # 安装依赖并通过 prepare 自动配置 core.hooksPath=.githooks
npm run format                                # 一键格式化全部 TypeScript（oxfmt）与 Dart（dart format）代码
npm run format:check                          # 严格检查双端代码格式（失败返回非零退出码）
npm run format:ts                             # 仅格式化 JS/TS（oxfmt src clients/cli plugins scripts test）
npm run format:ts:check                       # 仅检查 JS/TS 格式（oxfmt --check src clients/cli plugins scripts test）
npm run typecheck                             # tsc --noEmit 严格类型检查
npm run lint                                  # oxlint --deny-warnings 静态检查（覆盖 src / clients/cli / plugins / scripts / test，含 import/no-cycle，warning 同样失败）
npm run audit:deps                            # 审计生产依赖高危/严重漏洞（npm audit --omit=dev --audit-level=high）
npm test                                      # 全量测试（node --test，含黄金 JSON 契约、package-lock.json 依赖同步与 hasInstallScript 白名单校验、clients/gui/pubspec.lock 一致性及 https://pub.dev 源校验、.fvmrc 与 CI/Release 工作流 Flutter SDK 及 npm ci --ignore-scripts 校验）
npm install --package-lock-only               # 修改 package.json 依赖后同步更新 package-lock.json
npm run verify                                # 双端全量校验（format:check + typecheck + lint + test + gui:analyze + gui:test；自动按 FLUTTER_BIN → fvm → ~/fvm/versions/3.47.9/bin/flutter → flutter 解析，干净检出时自动补跑 pub get --enforce-lockfile）
node --test test/hub/hub.test.ts              # 运行单个测试文件
node --test --test-name-pattern="xxx" test/hub/hub.test.ts  # 过滤单个用例
node --test --test-timeout=10000 --test-reporter=spec --test-shard=1/3 'test/**/*.test.ts'  # 运行单个 CI 分片（1/3、2/3、3/3）
npm run superagent -- <args>                  # 从源码直接运行 CLI
actionlint                                    # 校验 GitHub Actions 工作流语法、表达式与内联 Shell（需本机安装 actionlint 与 shellcheck）
sh -n .githooks/pre-commit && shellcheck .githooks/pre-commit  # 校验 .githooks/pre-commit 的 POSIX sh 语法与 ShellCheck 规范
```

> **Git Pre-commit 钩子（`.githooks/pre-commit`）**：运行 `npm install` 会自动执行 `prepare` 脚本（`scripts/setup-githooks.mjs`，在非 Git 目录中安全跳过）设置 `git config core.hooksPath .githooks`。提交时钩子通过 `git checkout-index` 仅校验暂存区（staged index）内容，不读取也不修改未暂存的工作区文件，未通过时阻断提交并提示本地修复命令。
>
> **`--ignore-scripts` 与 `node-pty` 规则**：若在 macOS 上使用 `npm ci --ignore-scripts` 或 `npm install --ignore-scripts`（会跳过根目录 `postinstall`），**必须**随后执行 `node scripts/fix-node-pty.mjs` 为 `node_modules/node-pty/prebuilds/darwin-*/spawn-helper` 赋予执行权限（详见 [`docs/postmortems/2026-12-30-node-pty-spawn-helper-mode.md`](docs/postmortems/2026-12-30-node-pty-spawn-helper-mode.md)）；如需本地 Git hooks，亦需补跑 `node scripts/setup-githooks.mjs`。

### GUI 客户端（`clients/gui/`，Flutter `3.47.9` / Dart `^3.13.7`）

以下根脚本通过 `scripts/run-flutter.mjs` / `scripts/run-dart.mjs` 自动按 `FLUTTER_BIN`/`DART_BIN` → `fvm` → `~/fvm/versions/3.47.9/bin/` → `PATH` 顺序解析 SDK；当 `clients/gui/.dart_tool/package_config.json` 缺失时自动先执行 `pub get --enforce-lockfile`，已存在时保持 `--no-pub` 支持离线快速校验：

```bash
npm run gui:format                            # 格式化 GUI Dart 代码（dart format lib test tool）
npm run gui:format:check                      # 严格检查 GUI Dart 格式（dart format --output=none --set-exit-if-changed lib test tool）
npm run gui:analyze                           # 静态分析与 Lint 检查（支持干净检出自动 pub get --enforce-lockfile）
npm run gui:test                              # 全量 Flutter 单测与 Widget 测试
npm run gui:test -- --plain-name "xxx"        # 运行匹配用例
npm run gui:build:web                         # 构建 Flutter Web Release 产物（flutter build web --release，校验 Web 条件导入与产物）
npm run gui:build:macos                       # 在 macOS 上构建 Flutter macOS Release 产物（flutter build macos --release）
cd clients/gui/macos && xcodebuild test -workspace Runner.xcworkspace -scheme Runner -configuration Debug -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO  # 在 macOS 上运行原生 RunnerTests（需先执行 flutter build macos --config-only --debug --no-pub）
npm run gui:pub-get                           # 修改 pubspec.yaml 后显式刷新 Flutter 依赖
PUB_HOSTED_URL=https://pub.dev npm run gui:pub-get  # 本地配置了镜像 PUB_HOSTED_URL 时，强制以 https://pub.dev 重新生成可提交的 clients/gui/pubspec.lock
```

> 本地开发可继续使用镜像 `PUB_HOSTED_URL`，但提交到仓库的 `clients/gui/pubspec.lock` 必须全部指向 `https://pub.dev`（`npm test` 中的 `test/lockfile.test.ts` 会离线校验直接依赖覆盖与 `https://pub.dev` 源地址）。

### CI 自动化门禁（[`.github/workflows/ci.yml`](.github/workflows/ci.yml)）

对 `master` 的每次 `pull_request` 和 `push` 都会并行运行工作流与脚本静态检查、后端、拆分的 GUI 检查以及按路径触发的 macOS 检查作业（PR 推送新提交时自动取消旧的在途运行，`master` 分支推送不互相取消）：

- **`ci-lint`**（`ubuntu-latest`）：运行 `raven-actions/actionlint`（启用 `shellcheck`）校验 `.github/workflows/*.yml`（含本地复合 Action 引用）的语法、表达式与内联 Shell，并执行 `sh -n .githooks/pre-commit` 与 `shellcheck .githooks/pre-commit`（本地复现：`actionlint`、`sh -n .githooks/pre-commit && shellcheck .githooks/pre-commit`）
- **后端并行作业**（`ubuntu-latest`，共享复合 Action [`.github/actions/setup-node/action.yml`](.github/actions/setup-node/action.yml) 配置 Node.js `24`、启用 `npm` 缓存并执行 `npm ci --ignore-scripts`；权衡说明：`node-pty@1.1.0` 仅内置 `darwin-*`/`win32-*` 预编译产物，`--ignore-scripts` 会跳过其 Linux `node-gyp rebuild`，因此 Linux CI 上 `test/hub/terminal.test.ts` 的 `real node-pty smoke test` 会按 `available: false` 预期跳过，其余终端管理与诊断单测照常执行；若后续在 macOS Runner 上使用 `npm ci --ignore-scripts`，须补跑 `node scripts/fix-node-pty.mjs`）：
  - **`backend-static`**：`npm run format:ts:check` → `npm run typecheck` → `npm run lint`（本地复现：`npm run format:ts:check && npm run typecheck && npm run lint`）
  - **`backend-test (1/3)` / `backend-test (2/3)` / `backend-test (3/3)`**（`fail-fast: false`，使用 Node.js 原生 `--test-shard` 将 `test/**/*.test.ts` 拆分为 3 个并行分片）：`node --test --test-timeout=10000 --test-reporter=spec --test-shard="${SHARD_INDEX}/${SHARD_TOTAL}" 'test/**/*.test.ts'`（本地复现全量：`npm test`；复现单个分片：`node --test --test-timeout=10000 --test-reporter=spec --test-shard=1/3 'test/**/*.test.ts'`）
- **`backend-verify`**（轻量聚合门禁，`needs: [backend-static, backend-test]`，`if: always()`）：仅当 `backend-static` 与全部 `backend-test` 分片均为 `success` 时通过，否则失败，保持对外统一状态检查名称。
- **GUI 并行作业**（`ubuntu-latest`，默认工作目录 `clients/gui`，共享复合 Action [`.github/actions/setup-flutter/action.yml`](.github/actions/setup-flutter/action.yml) 从根目录 `.fvmrc` 动态读取 Flutter 版本 / Dart `^3.13.7`、启用 `subosito/flutter-action` 内置缓存并执行 `flutter pub get --enforce-lockfile`）：
  - **`gui-static`**：`dart format --output=none --set-exit-if-changed lib test tool` → `flutter analyze --no-pub`（本地复现：`npm run gui:format:check` 与 `npm run gui:analyze`）
  - **`gui-test (1/2)` / `gui-test (2/2)`**（`fail-fast: false`，按 `find test -type f -name '*_test.dart' | sort` 索引取模确定性分片，空分片直接失败）：`flutter test --no-pub <shard_tests>`（本地复现：`npm run gui:test`）
  - **`gui-web-build`**：`flutter build web --release --no-pub` 并校验 `build/web/index.html` 与 `build/web/main.dart.js`（本地复现：`npm run gui:build:web` 或 `cd clients/gui && flutter build web --release --no-pub`）
- **`gui-verify`**（轻量聚合门禁，`needs: [gui-static, gui-test, gui-web-build]`，`if: always()`）：仅当上述全部 GUI 作业（含所有分片）均为 `success` 时通过，否则失败，保持对外统一状态检查名称。
- **`gui-macos-changes`**（`ubuntu-latest`）：在 `pull_request` 事件上检测 `clients/gui/**`、`.fvmrc`、`scripts/run-flutter.mjs`、`.github/workflows/ci.yml` 路径改动并输出 `should_run`；在 `master` 分支 `push` 上恒定输出 `should_run=true`。
- **`gui-macos-verify`**（`macos-15`，通过根目录 `working-directory: .` 步骤从 `.fvmrc` 动态读取 Flutter 版本，默认工作目录 `clients/gui`，仅在 `should_run == 'true'` 时运行）：`flutter pub get --enforce-lockfile` → `flutter build macos --config-only --debug --no-pub` → 在 `clients/gui/macos` 下运行 `xcodebuild test -workspace Runner.xcworkspace -scheme Runner -configuration Debug -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO` 执行原生 `RunnerTests` → `flutter build macos --release --no-pub` 并对 `SuperAgent.app`、`App.framework`（Mach-O `arm64`）与 `Release.entitlements` 执行冒烟检查（本地复现可运行 `npm run gui:build:macos` 及上述 `xcodebuild test` 命令）。
- **`gui-macos-gate`**（`ubuntu-latest`，`if: always()`，依赖 `gui-macos-changes` 与 `gui-macos-verify`）：稳定的分支保护门禁状态检查；当 `gui-macos-verify` 通过或因无 macOS 相关改动被跳过时返回 `0`，若 `gui-macos-changes` 或 `gui-macos-verify` 失败或被取消则返回非零退出码。

### 依赖安全审计（[`.github/workflows/dependency-audit.yml`](.github/workflows/dependency-audit.yml)）

配合 [`.github/dependabot.yml`](.github/dependabot.yml) 以独立定时与手动触发方式运行（每日 UTC 03:00 定时巡检及 `workflow_dispatch` 手动触发，不作为 PR 或 Release 硬门禁，避免 npm audit API 故障/限流或新传递依赖公告阻塞无关 PR、热修与紧急发布）：

- **`npm-audit`**（`ubuntu-latest`，只读 `contents: read`，Node.js `24`）：`npm ci --ignore-scripts` → `npm run audit:deps`（本地复现：`npm run audit:deps`）

### 发布流水线与本地 Release 校验（[`.github/workflows/release.yml`](.github/workflows/release.yml)）

推送符合严格 SemVer 的版本标签（`v*.*.*`）会自动触发发布流水线；手动触发 `workflow_dispatch` 会执行完整干跑校验与打包并在 `package-checksums` 上传产物后结束、跳过 `publish`（默认只读 `contents: read`，仅标签触发的 `publish` 作业持有 `contents: write`、`id-token: write` 与 `attestations: write`）：

1. **`prepare`**（`ubuntu-latest`）：严格校验 SemVer 标签与提交 SHA，派生 `--build-name` / `--build-number`、`is_prerelease` 与 `should_publish`，并从 `.fvmrc` 动态读取与输出 `flutter_version`（非法标签在此阶段秒级失败，不启动后续校验与构建 Runner）。
2. **并行校验门禁**（`needs: [prepare]`，`ubuntu-latest`，各 `timeout-minutes: 15`，与 `.github/workflows/ci.yml` 对齐）：
   - **`verify-backend`**：`npm ci --ignore-scripts` → `npm run format:ts:check` → `npm run typecheck` → `npm run lint` → `npm test`。
   - **`verify-gui-static`**（复用复合 Action [`.github/actions/setup-flutter/action.yml`](.github/actions/setup-flutter/action.yml)）：`dart format --output=none --set-exit-if-changed lib test tool` → `flutter analyze --no-pub`。
   - **`verify-gui-test (1/2)` / `verify-gui-test (2/2)`**（`fail-fast: false`，复用 `./.github/actions/setup-flutter`，按 `LC_ALL=C` 排序索引取模确定性 2 分片，空分片直接失败）：`flutter test --no-pub <shard_tests>`。
3. **`build-macos`**（`macos-15`）与 **`build-web`**（`ubuntu-latest`）并行构建（`needs: [prepare, verify-backend, verify-gui-static, verify-gui-test]`）：复用 `prepare` 作业从 `.fvmrc` 动态读取并输出的 `flutter_version` 与发布元数据（由 `npm test` 中的 `test/lockfile.test.ts` 强制校验各工作流无硬编码版本号及 Release 校验门禁），先执行 `flutter pub get --enforce-lockfile` 锁定依赖；其中 `build-macos` 会先执行 `flutter build macos --debug --no-pub` 并在 `clients/gui/macos` 运行原生 `xcodebuild test`（`RunnerTests`），再以 `--no-pub` 构建 macOS Release（`build-web` 同样以 `--no-pub` 构建 Web Release），注入 `--dart-define=SA_COMMIT=<sha>` 与 `--dart-define=SA_DIRTY=clean`，对 `SuperAgent.app` 执行 Release AOT（`App.framework`）、`plutil -lint "$APP_BUNDLE/Contents/Info.plist"` 与 `Release.entitlements` 冒烟检查，并分别打包为 `superagent-macos-arm64-vX.Y.Z.zip` 与 `superagent-web-vX.Y.Z.tar.gz`。
4. **`package-checksums`**（`ubuntu-latest`，`needs: [prepare, build-macos, build-web]`，继承只读 `contents: read`）：在标签触发与 `workflow_dispatch` 干跑中均运行，汇总产物生成并自检 `SHA256SUMS.txt`，上传 `release-checksums-<tag>` 产物。
5. **`publish`**（`ubuntu-latest`，`needs: [prepare, package-checksums]`，仅在 `needs.prepare.outputs.should_publish == 'true'` 的标签触发时运行，独占 `contents: write`、`id-token: write` 与 `attestations: write`）：重新下载产物与 `SHA256SUMS.txt` 并再次执行 `sha256sum -c SHA256SUMS.txt` 校验，随后调用 `actions/attest-build-provenance` 生成 SLSA 构建溯源证明并发布 GitHub Release（附带自动生成的发布说明）。

本地复现与验证发布产物（与 `.github/workflows/release.yml` 保持完全一致）：

```bash
# 1. 发布前全量验证（要求工作区干净，SA_DIRTY=clean）
npm run verify

# 2. 推导版本与提交元数据（示例标签 v0.6.0）
RELEASE_TAG="v0.6.0"
BUILD_NAME="0.6.0"
BUILD_NUMBER="6000.1.0"
COMMIT_SHA="$(git rev-parse HEAD)"

# 3. 本地运行 macOS Debug 构建与原生 RunnerTests，并构建 macOS / Web Release（按需在对应平台执行）
node scripts/run-flutter.mjs build macos --debug --no-pub
(cd clients/gui/macos && xcodebuild test -workspace Runner.xcworkspace -scheme Runner -configuration Debug -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO)
node scripts/run-flutter.mjs build macos --release --no-pub \
  --build-name="$BUILD_NAME" --build-number="$BUILD_NUMBER" \
  --dart-define="SA_COMMIT=$COMMIT_SHA" --dart-define="SA_DIRTY=clean"
node scripts/run-flutter.mjs build web --release --no-pub \
  --build-name="$BUILD_NAME" --build-number="$BUILD_NUMBER" \
  --dart-define="SA_COMMIT=$COMMIT_SHA" --dart-define="SA_DIRTY=clean"

# 4. 打包产物并生成 / 校验 SHA256SUMS.txt
mkdir -p dist
ditto -c -k --sequesterRsrc --keepParent \
  clients/gui/build/macos/Build/Products/Release/SuperAgent.app \
  "dist/superagent-macos-arm64-${RELEASE_TAG}.zip"
tar -czf "dist/superagent-web-${RELEASE_TAG}.tar.gz" -C clients/gui/build/web .
(cd dist && sha256sum "superagent-macos-arm64-${RELEASE_TAG}.zip" "superagent-web-${RELEASE_TAG}.tar.gz" > SHA256SUMS.txt && sha256sum -c SHA256SUMS.txt)

# 5. 下载发布产物后校验完整性与构建溯源证明（macOS 可用 shasum -a 256 -c SHA256SUMS.txt）
sha256sum -c SHA256SUMS.txt
gh attestation verify "superagent-macos-arm64-${RELEASE_TAG}.zip" --repo 50ways2sayhard/superagent
gh attestation verify "superagent-web-${RELEASE_TAG}.tar.gz" --repo 50ways2sayhard/superagent
gh attestation verify SHA256SUMS.txt --repo 50ways2sayhard/superagent
```

---

## 全局最佳实践与工程红线

1. **先读规范与规则再动代码**：动手前按 [`docs/AGENT_WORKFLOW.md`](docs/AGENT_WORKFLOW.md) 评估范围、风险与验证方案，并查阅 [`docs/postmortems/README.md`](docs/postmortems/README.md) 中对应区域的 Standing rules。
2. **严格隔离不可信文本**：外部消息正文绝不拼进 prompt、RoleCard 或 `journal`；Worker 只通过 `context.json` 获取正文，Main Session 与 Role Session 只通过受控读工具按需读取。
3. **v0.6 单节点边界与显式报错**：本地 `Runner` 是唯一的 `Executor`；废弃的远程节点/旧配置键（如 `mode`、`bootstrap_node`、`skills`、`SA_EXECUTOR=remote`、`SA_SKILLS`）必须在启动时显式报错拒绝，所有接受的配置项都必须被真实执行。
4. **不可削弱架构与里程碑守卫**：
   - `test/architecture.test.ts` 强制校验 `src/` 模块间导入方向，禁止绕过边界。
   - `test/e2e/milestones.test.ts` 校验 `ARCHITECTURE.md` §14 中所有 `✅` / `🚧` 里程碑均存在对应的 `test/e2e/m<N>.test.ts` 验收测试。
   - 严禁在同一改动中调松守卫、阈值或删减断言来“凑绿”；与设计文档存在出入时，必须更新 `ARCHITECTURE.md` §14 的偏差表。
5. **跨栈协议变更须双端同步**：改动 `/api/v1/*` 请求/响应字段或枚举（尤其是 `TicketPhase`、Conversation、Roles、Projects、Trace 等）时，同步更新 `src/api/http.ts`、`clients/gui/lib/core/models/hub_models.dart` 与 `clients/gui/lib/core/protocol/superagent_client.dart`，并同时运行两端测试。
6. **触发 Postmortem 时务必闭环**：满足 [`docs/AGENT_WORKFLOW.md`](docs/AGENT_WORKFLOW.md#postmortems) 触发条件时，必须补写 postmortem、补充回归测试并更新 [`docs/postmortems/README.md`](docs/postmortems/README.md) 的 Standing rules 表。
7. **提交前人工确认**：未经用户明确确认绝不执行 commit、push 或破坏性操作；提交前须核对完整 diff，保留无关的本地工作区改动。
8. **排障禁止直连 SQLite（统一走只读诊断工具）**：
   - 排查 Hub 状态、工单、队列、事件流或运行日志时，**禁止**直接使用 `sqlite3`、`node:sqlite` 或读取 `hub.db` / `superagent.db`。
   - 统一使用 `superagent doctor --json`、`superagent debug <journal|triggers|queues|ticket|assignment|state|bundle> --json`；Hub 不可达时加 `--offline --dir <hubDir>`（只读 `PRAGMA query_only = ON`）。
   - 外部 Agent（Claude Code、Codex、Cursor）接入排查时，应先用管理员签发最小权限只读令牌 `superagent user add <name> --readonly-debug`，再通过 CLI `--json` 或注册只读 MCP Server（`superagent mcp --hub <url> --token <token>`）调用 `sa_debug_*` 工具。
