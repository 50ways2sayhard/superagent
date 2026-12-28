# SuperAgent 全栈用户体验重构计划（UX Overhaul Plan）

> 核心原则：**复杂应该留给我们系统，不要留给用户，用户体验至高无上。**
>
> 八条审查准则：
> 1. 系统能判断的，不留给用户
> 2. 此刻没用的，就不出现
> 3. 能替人做的，就直接做
> 4. 同一件事，处处一样
> 5. 按下去有回应，再按能收回
> 6. 不打断人手上的事
> 7. 常用的好做，会丢东西的难误碰
> 8. 界面自己说明自己

---

## 已确认的设计决策

1. **停止运行（`POST /api/v1/stop`）后的工单阶段**：复用现有 `person/answer`，附带 `statusReason: 'stopped'`（前端展示为「已停止 · 等待下一步」），严守 Standing Rule #29（任何需人介入状态必用 `person/*`），不破坏既有协议与测试。
2. **高危操作保护策略**：
   - 删项目 / 删角色 / 断开连接 / 清空历史 / 暂停 Hub / 结束运行中工单 → **弹窗确认**；
   - 归档工单 / 结束已完成工单 → **直接执行 + 5 秒「撤销」Toast**。
3. **增量执行与验收方式**：按 **Phase 1 → Phase 6** 逐阶段完成，每阶段运行全量类型检查与测试验绿后汇报，不私自 commit。

---

## 阶段总览

| 阶段 | 主题 | 状态 | 验证命令 |
| :--- | :--- | :--- | :--- |
| **Phase 1** | Hub 安全刹车、消灭对话黑洞与状态诚实化 | 已完成 | `npm run typecheck && npm test` |
| **Phase 2** | Hub 统一接口、防误伤与自推断配置后端 | 已完成 | `npm run typecheck && npm test` |
| **Phase 3** | CLI 与 Server 配置/初始化体验重塑 | 已完成 | `npm run typecheck && npm test` |
| **Phase 4** | GUI P0 止血（防丢稿、防误碰、即时反馈、去废弃 Fleet） | 待开始 | `cd clients/gui && flutter analyze && flutter test` |
| **Phase 5** | GUI P1 体验跃升（说人话、多行输入与草稿保护、智能表单与一键化） | 待开始 | `cd clients/gui && flutter analyze && flutter test` |
| **Phase 6** | GUI P2 视觉统一、快捷键与精细打磨 | 待开始 | 全栈回归 |

---

## Phase 1：Hub 安全刹车、消灭对话黑洞与状态诚实化

### 1.1 安全刹车（`POST /api/v1/stop`）与修复 `close` 漏关 Role 会话
- [x] `src/hub/roles.ts`：`RoleSessions` 接口增加 `cancel?(ticketId: string)`；激活工单工作时清除 `ticket_stopped:<id>`。
- [x] `src/hub/session/role-pi.ts`：实现 `PiRoleSessions.cancel(ticketId)`，安全关闭匹配 `-${ticketId}` 的会话并清理 `activeByKey`，避免取消引发误报 `sessionFailed`。
- [x] `src/hub/engine/assignments.ts`：新增 `stopTicket`（取消活跃/排队 assignment、标记清理待执行 `role_card`/`retry`/`review_deadline`/`relay_deadline`、清理 `review_cycle`/`role_session_active`、写入 `ticket_stopped:<id>`、保留工单开放供随时续接）；修复 `closeTicket`/`archiveTicket` 同步关闭 Role 会话；`createAssignment`/`deliverFollowUp`/`reopenTicket` 恢复工作时清除 `ticket_stopped:<id>`。
- [x] `src/hub/inspect/views.ts` & `src/hub/inspect/index.ts`：`TicketView` 新增 `statusReason` / `retryAt` / `retryAttempt`；`phaseOf` 对 `ticket_stopped:<id>` 返回 `person/answer`；新增单行查询 `inspect.ticket(id)`。
- [x] `src/hub/hub.ts` & `src/hub/clients/http.ts`：暴露并注册 `POST /api/v1/stop`（发起人或管理员可调用）。

### 1.2 消灭对话流黑洞、过时提示与错误归属
- [x] `src/hub/engine/eval.ts`：`failEval` 向 `conversation` 写入清晰失败提示，消除悬空气泡；创建工单时同步写入清洗后的首句标题到 `ticket_title:<id>`（消除 `T-xxxxxxxx` 闪烁）；修正 `roleUnplaced` 过时的 `"Update roles.yaml, restart the hub"` 文案并写入 `conversation`。
- [x] `src/hub/engine/intake.ts`：修正 `raiseDataClass` 过时文案并写入 `conversation`；GUI 来源被 `allowlist` 拦截时向 `conversation` 写入明确提示。
- [x] `src/hub/engine/reports.ts` & `src/hub/engine/assignments.ts`：带 Role 工单的 Worker 调度失败（unplaced）与 3 次重试失败提示同步写入 `conversation`。
- [x] `src/hub/roles.ts`：自动返工中的中间 `changes` 评审与 `handback` 改为记录到 `activity`，仅终局/需人介入时进入主对话流。
- [x] `src/hub/clients/gui-source.ts`：`hydrateConversationRows` 仅在 `!parsed.triggerId` 时才走 `(author, text)` 历史兜底，防止重复短文本错挂旧工单。

### 1.3 O(1) 单工单快照、事件驱动长轮询与 WS 主动推送
- [x] `src/protocol/ws.ts`：支持 `onClose`/`onOpen` 回调以便管理 WS 订阅生命周期。
- [x] `src/hub/engine/context.ts`、`src/hub/engine/journal.ts`、`src/hub/hub.ts`：增加轻量内存变更广播 `subscribeChanges`。
- [x] `src/hub/clients/http.ts`：`snapshot()` 改用 `inspect.ticket(id)`；`updates` 与 `conversation` 长轮询改用事件唤醒替代 50ms 全表扫描；`clientWs` 推送 `{ event: 'hub.changed', kind, ticketId }`。
- [x] 测试与验证：补充单测并运行 `npm run typecheck && npm test` 全绿。

---

## Phase 2：Hub 统一接口、防误伤与自推断配置后端

- [x] 统一 `reply`：支持任意来源工单（含 GitHub/Cron 自动挂载订阅）并对已结束/归档工单自动重开（兼容保留 `reopen`）。
- [x] 统一 `requestId`（缺省自动生成 UUID，非法值统一 400）、统一读路由 `GET` 支持、必填参数缺失返回 400（避免 `"undefined"` 变 404）、`405` 返回 JSON 错误体。
- [x] `messages` 对非 CLI/GUI 工单回退合并已发送的 `outbox` 回复。
- [x] `archiveTicket` 允许直接归档 `idle` 工单（自动结束后归档）。
- [x] `users/add` 重名默认返回 `409`，仅传 `rotate: true` 时轮换 Token。
- [x] `decision-log` 新增 `decision-log/update` 与 `decision-log/delete`（管理员可改可撤）。
- [x] `setRoles` 删除被活跃工单引用的角色时拒绝并告知受影响工单（支持 `force: true`），并返回受影响的 `clearedProjectOwners`。
- [x] 健康状态保留组件错误语义同时为异常项补充 `id` 与 `title`（`/api/v1/status`）；新增 `health/retry` 与 `health/dismiss`；`usage` 附带工单 `title`。
- [x] `/api/v1/roles` 与 `/api/v1/models` 返回真实可用模型目录与默认模型，改进 `models.ts` 默认模型回退；`roles/save` 自动补全缺省字段并校验模型有效。
- [x] `projects/save` 自动推断 `local`/`git` 并校验本地目录存在（返回 `warnings`）；`fs/search` 不存在项目返回 404。
- [x] `eval.ts` 保留既定 `projectOwnerRole` 路由优先级（已由 `test/hub/projects.test.ts` 显式约束），不擅自破坏既有设计契约。
- [x] `@file:` 相对路径单本地项目或唯一命中时自动归属；显式无效附件即时在提交响应返回 `fileWarnings`。
- [x] 验证：`npm run typecheck && npm test`。

---

## Phase 3：CLI 与 Server 配置/初始化体验重塑

- [x] 按子命令隔离选项 schema，彻底修复 `user add --admin` 冲突并拒绝当前命令不支持的 flag；支持 `superagent <cmd> --help` 与分层精简帮助；`UsageError` 仅打印错误 + 当前命令用法。
- [x] `ask`/`instruct`/`reply`/`reopen`/`decide` 自动拼接多余 positional 参数，防止未加引号截断首词；`--json` 全命令一致实现。
- [x] 新增 `stop <ticket>`、`--version`/`-v`、`whoami`、`logout`、`projects`、`roles`、`messages --follow`、交互/stdin 隐藏输入 Token 登录。
- [x] `client.ts` 安全解析非 JSON 响应与损坏 `client.json`；未初始化引导 `superagent init`；连不上本机 Hub 提示 `superagent serve`。
- [x] `--wait` 即时回显、心跳耗时与 `Ctrl+C` 友好提示；空列表输出清晰空态；`close` 运行中工单/`pause` 在 TTY 下确认并输出可恢复提示；格式化修复（`--timeout 5m`、本地日期、移除 `duration=+`）。
- [x] `run` 命令改从 Hub `/api/v1/run` 返回归档列表；共享规则解析到 `src/protocol/rules.ts` 修复 `replay --policy` 字段缺失。
- [x] `init` 自动探测 `pi`（`~/.pi/agent`）与报告失败原因、自动生成 `main_session`、0 profile 时允许降级启动、`init --force` 自动备份、校验 `--port`、`--dir` 提示一致且不误覆写全局登录。
- [x] 统一 `superagent serve` 与 `src/server/main.ts`（支持 `--port`、`SA_HUB_CONFIG`、`EADDRINUSE` 友好提示、`SIGINT` 提示、能力摘要）。
- [x] 配置加载强校验：未知 YAML 键建议修正、缺失显式文件报错、`SA_*` 相对路径按 cwd 解析、半套 GitHub 配置报错、补齐 `SA_RULES`、同目录自动发现全部 YAML、`workers.yaml` 缺省自推断、全配置兼容 `provider/modelId` 简写；新增 `hub.example.yaml`、修复 `roles.example.yaml` 并清理无效 `skills.example.yaml`。
- [x] 轻量本地后台管理 `superagent daemon <start|stop|status>`。
- [x] 验证：`npm run typecheck && npm test`（含 `architecture.test.ts`）。

---

## Phase 4：GUI P0 止血（防丢稿、防误碰、即时反馈、下线废弃 Fleet）

- [x] 发送消息支持乐观展示与失败保留草稿/重试，解除 5 秒盲冻，发送中按钮 spinner、空输入禁用；接入「停止」按钮（`POST /api/v1/stop`）。
- [x] 切换工单立即清空旧消息/活动/Trace 并 `isLoading: true`，4 个 RPC 改 `Future.wait` 并行拉取；轮询同步感知外部 `inputs`/`trace`。
- [x] `ErrorNotificationBanner` 增加 `×` 关闭按钮；`HubUnreachableBanner` 重试按钮加加载态；`PauseBanner` 出现时隐藏顶栏重复控制。
- [x] `GovernanceBloc` / `InsightsBloc` 补齐加载/保存态与内联失败保留，服务端确认成功后再关表单/清输入；补全角色与定论前端校验；统一异常人话解包。
- [x] 高危操作弹窗确认（删项目/角色、断开登录、清空历史、暂停 Hub、结束运行中工单）与视觉隔离；归档/结束已完成工单即刻执行 + 5 秒撤销 Toast；Inspector 反馈高亮已选态与提示。
- [x] 下线 v0.6 废弃多节点 Fleet 面板、必错按钮「生成接入令牌」与无关节点/批准控件，聚焦「本机执行器」。
- [x] 验证：`cd clients/gui && flutter analyze && flutter test`。

---

## Phase 5：GUI P1 体验跃升（说人话、多行输入与草稿保护、智能表单与一键化）

- [x] 建立全界面中文词汇与枚举映射表（消灭 `Router`/`Eval`/`Worker`/`Code 0`/`wont_do`/`false_wake`/`Satisfies`/`context.json`/`SocketException` 等），统一动作命名与单套验收控件；非管理员显示只读视图提示。
- [x] Inspector 改为「过程诊断 · 全过程/执行记录/详情与反馈」，补齐时间戳、映射人话事件、原始 JSON 折叠、未选工单隐藏 Tab。
- [x] 连接页移除 `v0.5` 徽章、URL 自动补 `http://`、回车跳 Token、自动重连不闪登录页、网络报错转中文指引。
- [x] Composer 升级为 1–6 行自适应多行输入（`Enter` 发送、`Shift+Enter` 换行、兼容中文输入法）；按会话保存独立草稿；`prefillAndFocus` 不覆盖现有草稿；增加显式 `@`/`📎` 按钮；`@file:` 空结果保留提示；`Escape` 取消引用；项目范围常驻输入框旁。
- [x] 切导航 Tab 保留各 Stage 未保存草稿；表单关闭/切项增加未保存 `isDirty` 检查。
- [x] 侧栏与看板同步显示并可一键清除搜索词与项目筛选，修复隐形筛选与误导空态；看板展示每项目计数与修复徽章溢出。
- [x] 项目表单自动识别本地/Git 并智能填名（不覆盖自定义名）；角色表单按协作模式显隐返工次数、使用后端真实模型目录、修复跟随执行器逻辑；观测页与告警支持指标卡、按工单排行与一键跳转/恢复/重试；决策页补齐项目归属/筛选/日期/可点工单与改撤；工单 PR 链接可点击且支持引用回复与清洗原文。
- [x] 验证：`cd clients/gui && flutter analyze && flutter test`。

---

## Phase 6：GUI P2 视觉统一、快捷键与精细打磨

- [x] 抽取共用二级页壳层（`maxWidth: 920` 居中、统一空态卡、可复制 `SelectableText`）与统一消息气泡样式（Markdown、选中、时间戳、复制/引用）。
- [x] 修复 Compact (`< 600px`) 钻取返回键与 `⋯` 全功能菜单；修复 `openTicketId != null && selected == null` 错跌回主会话。
- [x] 主题默认跟随系统亮度并持久化主题与侧栏状态；`routerHistory` 按 `hubUrl` 隔离存储。
- [x] 导航栏增加「待你决定」未读角标；聊天区上滑展示悬浮「↓ 回到底部 / 有新回复」；长对话跨页引用跳转。
- [x] 保留用户手动展开的进度条状态与允许展开长步骤；目录弹窗支持直接输入/粘贴路径与清晰切换文案。
- [x] 全量桌面快捷键（`⌘K`、`⌘\`、`⌘1–6`）与全量纯图标 `Tooltip` / 悬停手型反馈 / 外链失败提示。
- [x] 全栈回归：`npm run typecheck && npm test` 与 `cd clients/gui && flutter analyze && flutter test`。
