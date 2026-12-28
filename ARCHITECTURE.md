# SuperAgent：整体架构与流程设计（v0.6）

> **v0.6 变更**（单节点化 + 角色层）
>
> 1. **单机部署**：放弃 BYOM 多 Node 模型，Hub 与 Runner 同机同进程，Runner 固定为 in-process Executor。删除 Node / Fleet / Dispatcher / 租约 / 迁移 / enroll / Node API；`runner.yaml` 改为本机的 `workers.yaml`（`hub.yaml` 的 `runner_config` 指向它）。旧 `hub.yaml` 里的 `mode` / `bootstrap_node` / `skills` 会让 Hub 拒绝启动，不会被静默忽略。原 §8 的 BYOM 设计整体作废，重写为「角色与 Worker」。
> 2. **角色（Role）层**：Router 不再直接派 worker，而是派给**角色**——一个有名字、提示词、模型、可用 worker 列表和协作模式的 Session（每个 Ticket 一个，§8.2）。角色自己拆活、派 worker、验收，再把结果报回 Router。参考 [Noop](https://huacnlee.github.io/noop/)。
> 3. **Worker report 路径变化**：worker → 角色 → Router → 人，保持「出口只有一个」。角色不能直接对人说话。
> 4. **Placement 两级**：accept 时选角色（规则 / 默认 / Router hint）；每个 Assignment 在 launch 时由 Engine 按 Capability Class + Data Class 从本机 Profile 里选（§8.4，已实现）。
> 5. **Data Class 保留**：单机仍有「数据能发给哪个 provider」的问题；删掉 Node 维度，保留 provider 检查。

> **v0.5 变更**（参考：卡兹克开源的 [agent-autoloop](https://github.com/KKKKhazix/agent-autoloop)，下称 **[AAL]**；LobeHub 的 [SuperAgent 实践](https://x.com/arvin17x/status/2117610979051856194) 及 [lobehub/lobehub](https://github.com/lobehub/lobehub) 源码，下称 **[LH]**）
>
> 1. **可观测性**单独成节（§17）：全链路关联 id、只追加的 `journal`、Agent 运行留档、`superagent trace` / `superagent why` / `superagent status` 排障命令。基础部分提前到 **M1.5**，在多 Node 之前落地。
> 2. **Worker 执行的可靠性**（M1 已实现）：外部文本只进 context 文件不进提示词；session id 预分配 + `accepted` 标记；失败分类与独立的重试预算；回执读不懂时只让它重写回执；`dropped` 静默结束（§7.3、§8.2、§12）。
> 3. **研判拆成两问**：「归不归我管」（规则命中，决定授权）和「现在介入有没有价值」（只影响要不要出声）（§6.1）。
> 4. cron 规则可以选 **长期 Ticket**，让定时任务迭代同一张工单；Agent 可以用 `later` 自己约下次复查（§6.3）。
> 5. **验收循环**：`ready` 附验收证据，验收失败退回返工而不是交付失败（§10）。
> 6. 剩余问题新增：**资源与产物的归属**（§15）。
>
> **v0.4 变更**
>
> 1. 已拍板：BYOM = Bring Your Own Machine；personal Node 不接别人的 Ticket；Node 离线时只迁移 Ticket，工作区和 session 不迁，环境不允许就等机器回来；Runner 先用长轮询；技术栈 TypeScript。
> 2. **Agent 产生的事件**：新增 `internal` Source 和 Agent 产出物（Deliverable / Inbox）的处理方式（§6.3）。
> 3. **Profile 由 Node 上报**：中台只定义能力等级（Capability Class）和数据约束（§8.3）。
> 4. **Skill 分发配置化**：按 Node 的 trust、标签、组织做可见性控制，公司流程不下发到个人机（§9）。
> 5. **pi-durable 适用性评估**（§16）。
>
> **v0.3 变更**
>
> 1. 术语改用 DeepSeek dsh-superagent（下称 **[DS]**）的命名：Source / Trigger / Thread / Eval / Decision / Mandate / Ticket / Assignment / Subscription / Executor / Report / Input / Channel / Policy。
> 2. Router 改为以 [DS] 的 Eval 为主：确定性 Gate 加主 Session（LLM）研判；卡兹克（下称 **[KZ]**）的 `rules.json` 降级为 Policy 规则和 Placement 提示。
> 3. 新增 **可插拔 Worker / BYOM**：公司电脑、个人电脑、服务器、云主机都能以 Node 身份接入，自带 Agent、订阅额度和模型凭据。
> 4. 新增 **Skill 注入**：既支持固定分配，也支持动态注入。
>
> 参考：[dsh-superagent-prototype](https://github.com/deepseek-ai/dsh-superagent-prototype)（README，`docs/000`–`008`）；[卡兹克《Agent 自动化系统》](https://x.com/Khazix0918/status/2117054043868860521)。

---

## 0. 术语表与组件映射

### 0.1 术语（与 [DS] 一致，中文名取自其 glossary）

| 术语 | 中文 | 含义 |
|---|---|---|
| Source | 来源 | 事件流。Source kind 是一种可复用实现（如 GitHub、飞书、Cron、Webhook）；Source instance 是它的一份具体配置 |
| Trigger | 触发 | 一条不可变事件，带来源自己的元数据（actor、是否 @ 了 Agent 等） |
| Thread | 线程 | 按时间排列的一串 Trigger，由 Source 定义怎么归组，比如一个 Issue 的评论流、一个飞书话题。同一 Thread 上同一时刻最多跑一个 Eval |
| Correlation | 关联 | 同一 Trigger 所属的多个 Thread 之间的关系，**只补充上下文，不参与路由** |
| Eval | 评估 | 对一批 Trigger 做判断，分两层：**Gate**（代码里的确定性准入）和 **Assessment**（模型研判） |
| Decision | 决定 | Eval 的结果：`accept` / `stop` / `ignore` / `unavailable`，另有路由动作 `attach` |
| Mandate | 授权 | accept 时授予的东西：Policy 版本、范围、强度、命中的规则、发起者身份。创建后不可变 |
| **Ticket** | 工单 | 一个获得授权的工作目标，**即你最初定义的 "Thread"**。可以跨多个 Assignment 完成 |
| Assignment | 派工 | 把 Ticket 交给某个 Executor 实例的一次绑定；一个 Ticket 会有多次 |
| Subscription | 订阅 | Ticket 和 Thread 之间的多对多关系。被订阅 Thread 上的新 Trigger 会扇出给 Ticket |
| Executor | 执行器 | 跑 Assignment 的端口。本设计里实现为**本机 Runner**（in-process） |
| Report | 报告 | Assignment 回报的状态：`progress` / `waiting` / `ready` / `blocked` / `failed` / `dropped`。本设计允许 `ready` 附带 **Deliverable**（给人看的产出物，如摘要、报告、链接） |
| Input | 输入 | 投递给 Ticket 的上下文：扇出的 Trigger、Policy 变更、恢复说明、note |
| Attention | 待人工决定 | Ticket 上等人回答的一个问题 |
| Channel | 渠道 | Thread 的写入方向（回复、评论、卡片），统一经过 Outbox |
| Policy | 策略 | 版本化的规则：谁能发起工作、准入表、bot 名单、accept mode、主动工作规则 |

本设计新增的术语（[DS] 原型里没有）：

| 术语 | 含义 |
|---|---|
| **Role（角色）** | 一份角色配置加上它为每个 Ticket 开的 Agent Session（§8.2），有名字、提示词、模型、可分配的 worker 列表和协作模式。Router 把 Ticket 派给角色；角色自己拆活、派 worker、验收，把结果报回 Router。用户可配置（`roles.yaml`）。参考 Noop 的「团队成员」 |
| **Runner** | 本机的执行器实现：workspace、run archive、skill 缓存、Agent Adapter。单节点后就是 Hub 的 in-process Executor，不再是远程代理 |
| **Capability Class** | 能力等级，由中台定义的抽象工种，如 `coder.high`、`reviewer.readonly`、`researcher.browser`。角色 spawn 时给出 Class，Engine 按 Class 选 Profile |
| **Profile** | 本机配置的具体 Worker 规格：Agent adapter + 模型供应商 + 模型 + 推理强度 + 工具权限 + 满足哪些 Capability Class。写在 `workers.yaml` 的 `profiles:`，不再由 Node 上报 |
| **Placement** | 两级：accept 时为 Ticket 选角色；每个 Assignment launch 时由 Engine 在角色的 `workers` 里按 Capability Class + Data Class 选 Profile（角色只说要哪类活，不点名 Profile） |
| **Skill** | 版本化的 SOP 包（`SKILL.md` + 参考资料 + 脚本），可以固定绑定，也可以动态注入 |
| **Plan（计划）** | 一等公民任务编排容器（`plan` / `plan_step` / `plan_step_dep`，物化整数状态码 `0–6`）：由 `/plan` 在宿主层 `read-only-mode` 下起草方案正文与 DAG 步骤清单，审批后可按依赖图自动编排或生成 Backlog Ticket，并支持主会话 `@plan:<slug>` 自动分配与项目本地 Markdown 导出 |
| **Read-Only Mode** | 跨 Role（`src/hub/session/read-only-mode.ts`）与 Worker Adapter（`AssignmentSpec.readOnly`）的统一宿主层只读守卫，供 Plan 模式与 Reviewer 角色共用 |

### 0.2 你的 7 个组件 ↔ 本设计

| 你的组件 | 落地为 |
|---|---|
| Trigger | Source 插件 → Trigger（内部事件也走 Source，比如 `internal`、`ci`、`watchdog`） |
| Filter | ① Source `scope`（是否在监听范围、是否 bot 自身、去重）② Policy `gate`（白名单、准入表、bot 名单 → explicit / inferred / 不准入） |
| Router / Orchestrator | Intake 扇出（跟进消息不经过 Eval）+ Eval（Gate + 主 Session 研判）+ Placement（选角色） |
| Role | 每个 Ticket 一个的 Agent Session：接 Router 派的 Ticket，自己拆活、spawn worker、验收，把结果报回 Router |
| Worker | Executor = 本机 Runner + Agent Adapter，由角色通过 spawn 调用 |
| Thread（你的定义） | **Ticket**（+ Mandate + Subscriptions + Assignments） |
| Watchdog | Effects 重试、Health Board、超时、重启对账 |
| Session / Durable | Store：Trigger、Thread、Decision、Ticket、Assignment、Effect、Outbox、Skill 注册表；transcript 和 session 存本机 |

---

## 1. 设计原则

1. **注意力是预算。** Agent 只在被请求，或团队写下的规则允许时才行动；只在有人必须行动或有结果可用时才说话。主动工作先跑 `observe`，确认可靠后再切 `auto`。[DS][KZ]
2. **规则写在代码里，判断交给模型。** 身份、准入、Mandate、工具校验、角色可用的 worker 列表由宿主强制执行。外部文本（消息、评论、Skill 内容）只是数据或指令，永远不能扩大授权。[DS]
3. **一切皆不可变事件，id 稳定。** 重复接收返回 `duplicate`；读游标在落库之后才推进。[DS]
4. **每种状态只有一个写入者。** 领域状态只能由 Engine 写；Skill 注册表只由 Skills 写。[DS]
5. **先存再做。** 派发、投递、回复都先进 `effects` 或 `outbox`，事务提交后再执行，失败按退避重试。[DS]
6. **Router 不干活，角色不对人。** Router 只路由和说话；角色只对 Router 汇报，永远不直接对人发言。找人一律通过 Router（主会话），按 Ticket 和会话保序——出口只有一个。[KZ][DS]

---

## 2. 整体架构

```mermaid
flowchart LR
    subgraph EXT["外部世界"]
        FS["飞书"]
        GH["GitHub"]
        CRON["Cron"]
        HOOK["Webhook / 告警"]
    end

    subgraph HUB["Hub（单机，单进程）"]
        direction TB
        SRC["Source 插件<br/>Trigger 翻译 / scope / Channel / 游标"]
        ENG["Core Engine（唯一写入者）<br/>Intake / Evals / Tickets / Assignments / Replies"]
        POL["Policy<br/>gate / revalidate / 规则 / 版本"]
        MAIN["主 Session / Router<br/>研判 / route / dispatch / 只路由不等待"]
        ROLES["角色层<br/>每个（角色, Ticket）一个 Session<br/>拆活 / spawn worker / 验收 / 汇报"]
        PLC["Placement<br/>accept 选角色；spawn 选 Profile"]
        SK["Skill Registry<br/>版本化 / 绑定规则 / 解析"]
        EFF[("Effects")]
        OUT["Outbox"]
        HB["Health Board + 面板"]
    end

    subgraph WORKERS["Worker（本机 Runner 拉起）"]
        A1["Claude Code"]
        A2["Codex"]
        A3["pi / 其他"]
    end

    subgraph DUR["Durable（本机）"]
        DB[("Store<br/>领域表 / effects / outbox / skills")]
        SES[("Session 存档<br/>router / 各角色 / run archives")]
    end

    XWD["外部巡检<br/>跑在 Hub 之外"]

    FS & GH & CRON & HOOK --> SRC --> ENG
    ENG <--> POL
    ENG -- "候选 / worker 汇报" --> MAIN
    MAIN -- "route / dispatch" --> ENG
    ENG -- "accept 后" --> PLC
    PLC <--> SK
    PLC --> ENG
    ENG -- "派给角色的卡片" --> ROLES
    ROLES -- "spawn / report" --> ENG
    ENG --> EFF --> WORKERS
    WORKERS -- "report / activity / ended" --> ENG
    ENG --> OUT --> FS & GH
    ENG <--> DB
    MAIN & ROLES <--> SES
    EFF & OUT & SRC -.-> HB
    XWD -.-> HUB
```

---

## 3. 领域模型

```mermaid
erDiagram
    SOURCE ||--o{ TRIGGER : "产生"
    TRIGGER }o--o{ THREAD : "归属（首个为主 Thread）"
    THREAD ||--o{ EVAL : "同时最多一个"
    EVAL ||--|| DECISION : "产出"
    DECISION ||--o| TICKET : "accept 创建"
    TICKET ||--|| MANDATE : "授权"
    TICKET }o--o{ THREAD : "Subscription"
    TICKET ||--o{ ASSIGNMENT : "多次派工"
    TICKET ||--o{ INPUT : "上下文"
    TICKET ||--o{ ATTENTION : "待人决定"
    TICKET ||--o{ SKILL_BINDING : "固定 + 动态"
    ASSIGNMENT ||--o{ REPORT : "回报"
    ASSIGNMENT }o--|| PROFILE : "按规格"
    TICKET }o--|| ROLE : "派给"
    ROLE ||--o{ ASSIGNMENT : "spawn"
    PROFILE }o--o{ SKILL : "基础 Skill"
    SKILL_BINDING }o--|| SKILL : "引用（锁定版本）"

    TRIGGER {
        string id PK "稳定 id"
        string source
        json   actor "来源原生身份 + human 标记"
        string addressed "mention / direct / 无"
        string text
        json   channel "回复地址"
        json   meta "来源私有字段，不可信"
    }
    MANDATE {
        string policy_version
        string scope
        string strength "explicit / inferred"
        json   matched_rules
        json   basis "addressed / followup / admission / bot"
    }
    TICKET {
        string id PK
        string short_name "目录 / 分支名"
        string role "派给哪个角色"
        json   follows "绑定的 PR，关闭即结束"
        json   ended
    }
    ROLE {
        string name PK
        string prompt
        json   model "provider{name,kind} + modelId"
        json   workers "可用的 Profile id"
        string collaboration "solo / delegate / review"
    }
    ASSIGNMENT {
        string id PK
        string status "pending / running / ended"
        string profile_id FK "launch 时 Engine 在角色 workers 里选的 Profile"
        string role "work / review（协作模式内的分工）"
        string spawned_by "发起它的角色；Engine 发起的审查为空"
        string agent_session_ref "resume 用"
    }
    PROFILE {
        string id PK "本机配置，如 claude-opus / private-coder"
        string agent "claude_code / codex / pi"
        string provider_kind "private / approved_saas / any"
        string model
        string effort
        json   satisfies "满足的 Capability Class"
    }
    SKILL {
        string name
        string version "内容哈希"
        string scope "global / team / repo / personal"
        json   compat "可用于哪些 Agent"
    }
    SKILL_BINDING {
        string mode "fixed / dynamic"
        string origin "profile / source / rule / repo / assessment / worker_request / human"
        string pinned_version
    }
```

**关键规则**（来自 [DS] 001/002）：

- 一个 Thread 上可以有多个 Ticket。
- 只有 Eval 能创建 Ticket。
- 只有 Subscription 参与路由，Correlation 只提供上下文。
- Mandate 只在三种情况下变化：accept 创建、人主动 stop 撤回、Policy 重新校验失败时吊销。
- Ticket 结束后仍保留订阅，人发一句跟进就能在原授权下恢复。
- 被人 stop 的 Ticket 不再接收任何东西。

---

## 4. 主流程

```mermaid
sequenceDiagram
    autonumber
    participant U as 用户（飞书 / GitHub）
    participant S as Source
    participant E as Engine
    participant P as Policy.gate
    participant M as Router（主 Session）
    participant PL as Placement
    participant R as 角色（本 Ticket 的 Session）
    participant W as Worker（本机 Runner）
    participant X as Outbox

    U->>S: @agent 修一下 #123
    S->>E: receive(trigger)
    alt 不在范围 / 重复
        E-->>S: filtered / duplicate
    else 是被订阅 Thread 上的人类跟进
        E->>R: 扇出为 Input，steer 给该 Ticket 的角色
    else 新请求
        E->>P: gate
        P-->>E: explicit
        E->>E: Thread 排队，合批，开始 Eval
        E->>M: 候选卡片（可多条）
        M->>E: route [accept / attach / stop / ignore] + 选角色
        E->>PL: 为新 Ticket 定角色（规则 / hint / 默认）
        PL-->>E: role=coder
        E->>E: 同一事务：Ticket + Mandate + 订阅 + ack
        E->>X: ack
        E->>R: dispatch 卡片（ticketId + brief）
    end
    R->>R: 拆活（按协作模式：solo / delegate / review）
    R->>E: spawn(class?, prompt, context) → Assignment(pending)
    E->>E: launch 时 Placement：workers ∩ satisfies(class) ∩ 数据分级允许 → profile
    E->>W: launch effect → 启动或 resume Agent session
    loop 执行中
        W->>E: activity / report(progress)
        E->>R: steer（worker 终态回执、订阅 Thread 上的新 Input；progress 只进 journal，见 §15）
    end
    W->>E: report(ready, PR #456)
    E->>R: relay 卡片（worker 回执摘要）
    R->>R: 验收（delegate / review 模式可多轮）
    R->>E: report(ticketId, ready, summary, deliverable)
    E->>M: relay 卡片（角色回执）
    M->>E: deliver(reportId, 人听得懂的话)
    E->>X: result
```

---

## 5. Filter：Source scope + Gate

```mermaid
flowchart TD
    A["原始事件"] --> B{"Source scope：在监听范围内？"}
    B -- 否 --> F1["filtered（记录原因，不建 Thread）"]
    B -- 是 --> C{"Agent 自己发的？"}
    C -- 是 --> F2["不产生 Trigger"]
    C -- 否 --> D{"稳定 id 已存在？"}
    D -- 是 --> F3["duplicate"]
    D -- 否 --> E["Trigger 落库，归入 Thread"]
    E --> FO{"Thread 被存活 Ticket 订阅？"}
    FO -- 是 --> FAN["扇出给所有订阅的 Ticket"]
    FAN --> HUM{"人类消息？"}
    HUM -- 是 --> OWN["归 Ticket 的 Executor 判断<br/>不进入 Eval；超出范围就 hand back"]
    HUM -- "否：bot / CI" --> GATE
    FO -- 否 --> GATE{"Policy.gate"}
    GATE -- "白名单内的人 @ 或私聊" --> EXP["explicit"]
    GATE -- "准入表规定 / 名单内 bot / 名单外的人跟进" --> INF["inferred"]
    GATE -- 其他 --> NA["不准入"]
    INF --> MODE{"accept mode"}
    MODE -- off --> NA
    MODE -- "observe / auto" --> EVAL["进入 Eval"]
    EXP --> EVAL
```

---

## 6. Router：以 [DS] 的 Eval 为主

### 6.1 Eval 流程

Router 的核心就是 Eval：先由代码里的 Gate 定强度，再交给主 Session（LLM）研判。

- **explicit** 候选：主 Session 可以直接 `route accept / attach / ignore / stop`，不需要完整研判。
- **inferred** 候选：必须调用 `eval` 拿上下文，对每条启用的 Policy 规则逐条判断，至少命中一条才能 accept。唯一的捷径是候选卡片明显与任何规则无关时可以直接 ignore（记为 `ignoredFromCard`）。
- **研判分两问，分别记录**（v0.5，来自 [LH] 的回测经验：只按「职责匹配分」调阈值，要么漏掉值得接的话，要么放进闲聊）：
  1. **归不归我管**：命中哪些规则。这一问决定**能不能**接，写进 Mandate。
  2. **现在介入有没有价值**：比如别人在追问 Agent 刚发过的内容、能顺手查清的问题。这一问只决定 accept 之后**要不要出声、怎么出声**，**永远不能扩大授权**：没有命中规则，价值再高也只能 ignore，并在 Decision 上记 `valuable_but_unauthorized`，留给人看是否该加规则。
- 每次 Eval 都写一条 **Decision 记录**：候选快照、strength / basis、决定、note、两问的结果、Policy 版本、关联的 Ticket。它是回测（§17.6）的原材料。M1 已实现前几项。

```mermaid
flowchart TD
    Q["Thread 有排队的 Trigger"] --> B["合批：一个 Thread 同时只跑一个 Eval<br/>评估期间新到的 Trigger 进入下一批"]
    B --> G["Gate：强度 + basis"]
    G --> C["候选卡片投递给主 Session<br/>（投递成功后才开始计时）"]
    C --> T{"主 Session 处理"}
    T -- explicit --> RT["orchestrator_route<br/>一次可处理 1 到 20 条决定"]
    T -- inferred --> AS["orchestrator_eval：读有限上下文<br/>Thread 窗口 / 相关 Ticket / Policy 版本"]
    AS --> JUD["对每条启用的规则逐条判断<br/>至少命中一条，且有意图证据"]
    JUD --> RT
    RT --> O{"Decision"}
    O -- accept --> ACC["新 Ticket + Mandate<br/>记录命中规则 → 进入 Placement"]
    O -- "attach（消息明确指向某 Ticket）" --> ATT["订阅该 Thread，由 Executor 判断"]
    O -- stop --> STP["撤回 Mandate"]
    O -- ignore --> IGN["记录原因<br/>observe 模式下记为 would accept"]
    T -- 超时 --> RQ{"连续过期次数"}
    RQ -- "未满 2 次" --> Q
    RQ -- "第 3 次" --> UNA["unavailable，进入面板"]
```

**主 Session 的约束**（[DS] 004）：

- 只路由，不做技术判断；routing note 不超过 30 字。
- 从不等待：宿主拒绝 `sleep`、超过 30s 的 shell、超过 5s 的 job wait。
- 只凭显式引用 attach，主题相似不算（仅针对共享线程和 `inferred` 候选；一对一直聊 `addressed === 'direct'` 下，主 Session 可结合 `evalContext` 提供的最近工单与主会话消息流识别自然追问并 `attach`，受 `fork` 与 `handbackFrom` 守卫约束）。
- Policy 变更时，正在进行的 Eval 作废并重新排队。

**Router 的工具**（v0.6；实现在 `src/hub/session/tools.ts`）：

| 工具 | 作用 |
|---|---|
| `eval(triggerId)` | 读候选的真实上下文（文本、Thread 窗口、规则、Policy 版本） |
| `route(decisions)` | accept / attach / ignore / stop，批量 1–20 |
| `dispatch(role, ticketId, brief)` | 把已 accept 的 Ticket 派给角色；开（或续）该角色为这个 Ticket 的 Session，steer 一张卡片 |
| `reply(threadId, text)` | 在 Thread 说话 |
| `report(reportId)` / `deliver(reportId, text)` | 读角色回执，用自己的话发给人；空文本即有意沉默 |
| `read_plan` / `execute_plan` / `start_plan_backlog` / `revise_plan` | 读取 `@plan:<slug>` 详情与进度、按依赖图展开或启动 Backlog 任务、或将修订指令路由回只读规划角色 |
| `instruct`（被动） | 人通过 `gui` Source / CLI 下的指令（支持 `/plan` 触发计划模式），作为 explicit Trigger 走正常 Eval |

`dispatch` 与 `route` 分离：`route accept` 只决定「这活接」，`dispatch` 决定「给谁做」——可以在 accept 的同一次调用里连续做（默认走 Placement 自动选角色），也可以稍后再派（Ticket 留在 `queued`）——两个写入者的问题待定，见 §15 剩余问题 3。

### 6.2 Policy 规则（吸收 [KZ] 的 `rules.json`）

在 [DS] 里，规则描述「一类允许的主动工作」，作为研判依据，命中后写进 Mandate，并把规则说明下发给 Executor。这里在规则上额外挂 **Placement 提示** 和 **Skill 绑定**，把 [KZ] 的 `to / cwd / skill / group / parallel / tell` 吸收进来：

```yaml
# policy.rules（属于 Policy 版本的一部分）
- id: hub-feedback
  name: 中台意见
  instruction: 同事对中台提的新意见、补充，以及我拍过板的决定，按 hub-feedback skill 中「被中台叫起来的」一节处理
  match_hint: { source: virxact-hub, types: [feedback.new, feedback.followup, feedback.decided] }
  placement:                     # 提示，不是授权
    role: coder                  # 派给哪个角色；默认 default_role
    group: "feedback:{subject}"  # 同一个 group 同时只有一个存活 Ticket，后续事件 attach 上去
    parallel: 3
  skills: { fixed: [hub-feedback] }
  tell: needed                   # 只在需要决策时找人
```

**为什么规则不直接做路由**：[DS] 的立场是「行为写成 prompt，授权写成代码」。规则命中由主 Session 研判，Gate 和 Mandate 由代码强制执行；`placement` 和 `skills` 只影响 accept **之后**怎么执行，不影响**能不能**执行。这样既保留了 [DS] 的灵活性，又保留了 [KZ]「加一条规则就能接一种新事件」的便利。

### 6.3 Agent 产生的事件（cron / loop 类 Agent）

你的想法是合理的：定期升级 Skill、抓文章给人读这类 Agent，确实会产生需要后续处理的东西。[DS] 原型没有把 Worker 的产出当成 Trigger，它的理由有两条：

- **防回环**：Agent 的产出再触发 Agent，容易无限循环、刷屏。
- **防授权洗白**：Agent 不能借「自己发一条事件」给自己批更大的权限。[DS] 明确规定「Executor 不能声称某人要求停止」，只有 Eval 能决定。

所以不应一刀切。按「这件事接下来要谁处理」分三条路：

| Agent 的产出 | 接下来由谁处理 | 走法 | 例子 |
|---|---|---|---|
| **给人看或给人决定** | 人 | **Report `ready` 附 Deliverable**，或带 `human_action` 生成 **Attention**，经 Channel 投递到人的收件箱（飞书话题）。不产生 Trigger | 每日文章摘要；「Skill X 有新版本，是否升级？」 |
| **人看完后要继续干** | 人发起 | 人在该话题里回复，就是一条**人类 Trigger**。这个话题已被原 Ticket 订阅，所以按跟进处理，归原 Ticket；超出范围就 hand back 给 Eval 开新 Ticket | 回复「第 3 篇展开写一份调研」 |
| **要别的 Agent 接着干** | Agent | 调用 Worker 工具 `emit`，产生一条 **`internal` Source 的 Trigger**，进入 Eval | 升级 Skill 的 Agent 产出 PR 后，请求另一个 Agent 跑回归验证 |

**`internal` Source 的规则**（保证安全）：

- **actor 是产出它的 Ticket**（`agent:<ticket id>`），`human: false`，在 Gate 眼里等同名单内的 bot：**最多是 inferred，永远不是 explicit**。因此必须有一条启用的 Policy 规则覆盖它，并且受 accept mode 约束（先 observe，再 auto）。
- **授权不放大**：新 Ticket 的 Mandate 不继承源 Ticket 的范围，只按命中的规则授权。
- **防回环**：Trigger 带来源链（`origin_ticket`、`depth`）；超过最大深度（默认 3）不准入；同一 group 合并去重；每条规则有速率限制。Ticket 不能 `emit` 到自己订阅的 Thread。
- **id 稳定**：`emit` 带 `key`，用 `internal:<ticket>:<key>` 生成 Trigger id。Agent 重试时不会重复产生事件。
- **超深度仍然记录**（[AAL]）：超过最大深度的 Trigger 照常落库、标 `not_admitted: depth`，并对源 Ticket 的 owner 通知一次，而不是静默丢掉。

**Agent 自己约下次复查：`later`**（[AAL]）。Report 可以附 `later: { key, at, about }`，到期时由 `internal` Source 产生一条 Trigger，**直接扇出给原 Ticket**（等同订阅 Thread 上的跟进，不进 Eval、不产生新授权）。同一 Ticket 同一 `key` 只保留最新的一条。用途：等 CI、等合并、等发布——「等不到结果」不算失败，也不该占着 Assignment 干等。

**长期 Ticket**（[LH]：P95 日报由同一个 Task 跑了一个多月，口径自己迭代到 v13）。cron 规则可选：

| `ticket` | 行为 | 适合 |
|---|---|---|
| `per_run`（默认） | 每次触发 accept 一个新 Ticket | 互不相关的批处理 |
| `long_lived` | 第一次 accept 建 Ticket，之后每次触发作为 Input 扇出给它；session、产出、人给的反馈都延续 | 需要越做越好的日报、巡检 |

长期 Ticket 仍受 Mandate 约束：Policy 变更时重新校验，失败就吊销；session 过长时按交接摘要开新 session（待设计，§8.2）。

**cron 本身就是一个 Source**（[DS] 原话：需要等待的条件就做成一个普通 Source，Eval 从不等待）。定时任务的完整链路：

```mermaid
flowchart LR
    CR["cron Source<br/>job: daily-digest，08:00"] -- "Trigger（actor=cron，非人类）" --> G["Gate：按准入表或 bot 名单<br/>得到 inferred"]
    G --> EV["Eval：命中规则 daily-digest<br/>auto 模式"]
    EV --> TK["Ticket（每次触发一个）<br/>Thread = cron:daily-digest，同一 job 的历史在一起"]
    TK --> EX["Executor：抓取、筛选、写摘要"]
    EX -- "Report ready + Deliverable" --> CH["Channel：投到飞书「每日阅读」话题"]
    CH --> H["人阅读"]
    H -- "回复（人类 Trigger，跟进）" --> TK
    EX -- "emit internal Trigger（可选）" --> EV
```

规则示例（cron 类规则也写在 Policy 里）：

```yaml
- id: daily-digest
  name: 每日文章摘要
  instruction: 抓取订阅源，按我的兴趣筛选 5 篇，写摘要，投到「每日阅读」话题；没有值得读的就 dropped，不发消息
  match_hint: { source: cron, job: daily-digest }
  placement: { capability: researcher.browser }
  skills: { fixed: [digest-sop] }
  tell: always            # 产出物本身就是给人看的
  mode: auto

- id: skill-upgrade
  name: Skill 定期升级
  instruction: 检查 Skill 上游更新，生成升级 PR，并说明变更影响；合并需要人批准
  match_hint: { source: cron, job: weekly-skill-upgrade }
  tell: needed            # 只在需要批准时找人
  mode: observe           # 先观察一阵
```

---

## 7. Ticket 与 Assignment 生命周期

### 7.1 Ticket 阶段（按顺序取第一条匹配的，[DS] 003）

| 阶段 | 条件 |
|---|---|
| `archived` | Ticket 已归档（`ticket.archived IS NOT NULL`；`dropped` 自动归档或人手动归档） |
| `ended` | Ticket 已结束但未归档（`ticket.ended IS NOT NULL`：普通非 `long_lived` 任务 `ready`、PR 全部关闭或人 `close`） |
| `person/delivery` | Input 投递失败（2s 起退避，最长 1min） |
| `person/answer` | 有 Attention，或最新 Report 为 `waiting` 且未设 `later`（含 `unplaced` / `escalation`） |
| `person/review` | 最新 Report 为 `ready` 且仍需人决定：存在未关闭的关联 PR、审查未完结，或回执显式声明 `needsDecision: true` |
| `person/blocked` · `failed` | 最新 Report 为 blocked / failed（或 10 次重试放弃），且之后没有人发消息 |
| `working/queued` | 没有 Assignment，或 Assignment 为 pending（等角色 spawn、等 launch） |
| `idle` | 最新 Report 为 `waiting` 且已设 `later`、`long_lived` 任务 `ready` 待命，或 Assignment 已结束 |
| `working` | 其他情况 |

> **v0.6**：本表和 §7.3 的「Report」在角色层接入后指**角色**的 `report`。worker 的 Report 只更新它的 Assignment（`ready` + PR 时仍由 Engine 绑定、订阅 PR Thread），然后以 relay 卡片交给角色，不改变 Ticket 阶段、不发给人；角色等 worker 期间 Ticket 为 `working`。角色层接入前，worker 的 Report 仍直接按本表推进。

```mermaid
stateDiagram-v2
    [*] --> open: accept
    state open {
        [*] --> queued
        queued --> working: Assignment 启动
        working --> idle: Report waiting + later / long_lived ready
        idle --> working: Input / later 到期
        working --> person_answer: Report waiting（提问） / Attention / unplaced
        person_answer --> working: 人回答
        working --> person_review: Report ready 且 (开着 PR / 审查未决 / needsDecision)
        person_review --> working: review 意见到达 / 人回复
        working --> person_blocked: Report blocked / failed
        person_blocked --> working: 人发消息 / retry
    }
    open --> ended: 普通单次 Ticket ready / 绑定的 PR 全部关闭 / 人 close
    open --> archived: Report dropped（自动结束并归档） / 人从 person/* archive
    ended --> archived: 人 archive
    archived --> ended: 人 unarchive
    ended --> open: reopen / reply / Router attach
    archived --> open: reopen / reply / Router attach
```

### 7.2 Assignment

```mermaid
stateDiagram-v2
    [*] --> pending: accept / retry / 恢复
    pending --> running: Runner 启动成功
    pending --> ended: 启动失败（非瞬时错误）
    running --> running: Input / progress
    running --> ended: 一轮结束 / 交给人 / retry / 宿主重启
    ended --> [*]
```

Assignment 另有两个字段（v0.5，M1 已实现）：

- **`accepted`**：Agent 是否已经收下提示词（Runner 看到第一个事件即置位）。重启或失败后，**已收下的接回原 session 继续，没收下的在新 session 里原样重跑**，避免同一件事做两遍（[AAL]）。
- **`attempt`**：同一轮工作的第几次尝试。重试 +1；quota 等待不加；新的人类 Input 开始新一轮，从 1 计。

### 7.3 Report 的处理

| Report | Hub 的动作 |
|---|---|
| `ready` + PR | 绑定 PR，订阅 PR Thread，进入 `person/review`，发结果（Plan 步骤工单除外：见下注） |
| `ready` 无 PR | 发结果；存在未完结审查或回执声明 `needsDecision: true` 时停在 `person/review` 等人处理，`long_lived` 回到 `idle`，其余单次 Ticket 自动进入 `ended`（`reason: 'ready'`，可在已结束区回看或跟进） |
| `waiting` / `blocked` / `failed` | 把 summary 发给人（`waiting` 无 `later` 进 `person/answer`，`blocked` / `failed` 进对应待处理阶段） |
| `dropped` | **静默结束并自动归档**（`ended` + `archived`，不发消息；[LH]：「沉默是金」，醒了也可以选择不开口） |
| 读不懂（缺少或不合法的回执块） | Adapter 在**同一 session** 里只要求重写最后一条消息，「不要重做、不要调用工具」，最多 2 次；仍失败按 `blocked` 上报并附上原文（[AAL]） |

> **Plan 步骤工单例外**：归属 Plan 且非 `mode: 'plan'` 的步骤工单（`typeof placement.planId === 'number' && placement.mode !== 'plan'`）在回报 `ready` + PR 时**不绑定** `ticket.follows` 与 PR Thread 订阅，也不因 `openFollows` 停留在 `person/review`（`report.pr` 仍保留在回执数据中供 Plan 产物与结项汇总读取），以免多步共用同一 PR 时阻塞下游 `dependsOn` 或重复唤醒旧步骤；PR 生命周期与人工验收由 `PlanSession` 统一协调。

后续收紧（M4，[AAL]）：「需要人」统一走 `human_action` / Attention；`failed` 只留给可以自动重试的失败。

---

## 8. 角色与 Worker

### 8.1 目标

- **单机运行**：Hub 与 Runner 同机同进程，Runner 是 in-process Executor。没有 Node、租约、迁移、enroll——v0.6 起 BYOM 整体作废。
- **角色层**：Router 不直接派 worker，而是派给**角色**。角色是一份配置（名字、提示词、模型、可用 worker 列表、协作模式）；Router 每把一个 Ticket 交给某个角色，就开一个该角色的 Session 专管这个 Ticket，它拆活、派 worker、验收，把结果报回 Router。
- **按能力派工**：每个 Assignment 按 Capability Class 和 Data Class 选本机 Profile（§8.4），不写死在代码里。
- **出口只有一个**：worker → 角色 → Router → 人。角色永远不直接对人发言。

### 8.2 分层

```mermaid
flowchart TB
    subgraph ROUTER["Router（主 Session）"]
        R1["研判 / route<br/>dispatch(role, brief)<br/>deliver（对人发言）"]
    end
    subgraph ROLES["角色层（每个（角色, Ticket）一个 Session）"]
        direction TB
        RC["coder<br/>model: opus, workers: [claude-opus, pi-fast]<br/>collaboration: review"]
        RV["reviewer<br/>model: gpt-5.5, workers: [codex-review, pi-fast]<br/>collaboration: solo"]
        RS["researcher<br/>model: sonnet, workers: [pi-fast]<br/>collaboration: solo"]
    end
    subgraph ENG["Engine（唯一写入者）"]
        ASN["Assignment 队列<br/>launch / cancel / report"]
    end
    subgraph RUNNER["Runner（本机）"]
        WSM["工作区管理<br/>prepare / worktree / 清理"]
        SKC["Skill 缓存"]
        ADP["Agent Adapter"]
        WSM --> ADP
        SKC --> ADP
    end
    subgraph AGENTS["Agent 适配器"]
        CC["Claude Code"]
        CX["Codex"]
        PI["pi / 其他"]
    end
    R1 -- "dispatch / relay" --> ENG
    ENG -- "角色卡片 / worker 回执" --> ROLES
    ROLES -- "spawn / report" --> ENG
    ENG --> ASN --> RUNNER
    ADP --> CC & CX & PI
```

**角色与 Router 的关系**：

- Router 面对人的世界（Source、Thread、Ticket 的 accept / attach / ignore），角色面对活的世界（拆活、派工、验收）。
- Router 通过 `dispatch(role, ticketId, brief)` 把 Ticket 交给角色，这本质上是开（或续）该角色为这个 Ticket 的 Session 并 steer 一张卡片；角色用 `spawn(class?, prompt, context)` 创建 Assignment（`class` 缺省为 `default_class`；Profile 由 Engine 在角色的 `workers` 里选，§8.4），用 `report(ticketId, status, summary, deliverable)` 把结果交回 Engine，Engine 再以 relay 卡片还给 Router。
- **一个 Ticket 一个角色 Session**（v0.6 定）：角色配置是模板，Router 把 Ticket 交给某个角色时，Engine 为这一对（角色, Ticket）开一个 Session（pi-durable，id 由 Engine 预分配并记在 Ticket 上）。它看到这个 Ticket 的所有 worker 回执和跟进，保持对这件活的连续理解；重启后 resume；Ticket 结束时 Session 停止接卡片但保留，Ticket 被 reopen（`reply` / `attach` / 人跟进）时重新校验 Mandate 和 Data Class 后 resume 同一个 Session（不通过时冻结进 `person/*`，见 §15 剩余问题 3 的 ratchet）；`long_lived` Ticket 的 Session 过长时按交接摘要开新 Session（待设计）。
  - **为什么不是一个角色一个常驻 Session**：并发的 Ticket 会在同一个 Session 里排队；更要紧的是一个 Ticket 的外部文本（worker 回执里转述的 issue 内容）会留在处理另一个 Ticket 的上下文里，违反「外部文本只经本次运行的 `context.json` 送达」的规则（[postmortem 2026-11-04](docs/postmortems/2026-11-04-untrusted-text-in-prompts.md)）。
  - 跨 Ticket 的角色记忆（「这个仓库的测试要先 `make setup`」）不靠共享 Session：后续如需要，做成角色级的显式笔记，由人或角色写入、按 scope 注入，单独设计。
- **代价**：每个 Ticket 比 v0.5 多两次 LLM 往返（Router → 角色、角色 → Router）。不设绕过角色的捷径（出口只有一个）；简单的活配 `solo` 角色，把角色这一跳压到最轻。

**协作模式**（`collaboration`，角色如何对待一个 Ticket）：

| 模式 | 含义 |
|---|---|
| `solo` | 独立完成 / 单 worker 直通：工作角色（非 `review.role`）可绑定工单工作区直接使用 `read` / `write` / `edit` / `bash` 完成并验证交付、直接调用 `report`，`workers` 允许为空；若配置了 `workers`，也可按需最多 spawn 一个 worker（或在 worker 失败后直接接手兜底）。`review.role`（`reviewer`）仍强制使用只读审查 worker |
| `delegate` | 角色拆活成一个或多个 worker 任务 spawn 出去，收齐回执后自己汇总验收再 report（适合编码、多步骤任务） |
| `review` | 同 `delegate`，外加 §10 的交叉审查：worker `ready` 后由 Engine 向 `review.role`（缺省 `reviewer`，`solo` 模式）的（角色, Ticket）Session 发 `review_request` 卡片，轮次上限 `review.max_rounds` 由宿主计数；`reviewer` 角色每轮 spawn 一个只读审查 worker（在 `reviewer.workers` 内按 `review.capability` + Data Class 选 Profile），拿到回执后向 Engine `report(verdict: approve \| changes)`；`coder` 和 `reviewer` 都不能跳过或加轮（适合改动 PR、风险操作）。未配 `roles.yaml` 时 Engine 仍直接起 `review.capability` 类的审查 Assignment |

**Adapter 接口**（Runner 内实现，同 v0.5 约定不变）：

```ts
interface AgentAdapter {
  kind: 'claude_code' | 'codex' | 'pi' | string
  probe(): Promise<{ version: string; models: string[]; authed: boolean }>
  start(ctx: AssignmentContext): Promise<SessionHandle>
  deliver(h: SessionHandle, inputs: Input[]): Promise<void>
  events(h: SessionHandle): AsyncIterable<AgentEvent>
  installSkills(dir: string, skills: ResolvedSkill[]): Promise<void>
  cancel(h: SessionHandle): Promise<void>
}
```

**Adapter 硬性约定**（不变）：外部文本不进提示词；session id 预分配；每轮新内容放用户提示词；禁用挪走 session 的工具；剥掉继承的会话变量；取消停整个进程组；错误分类 `quota` / `transient`。

Worker 回报工具仍由 Runner 以 MCP server 提供：`read` / `ack` / `report` / `handback` / `follow` / `unrelated` / `emit` / `skill_load`。

### 8.3 配置：Profile 写在 `workers.yaml`，角色写在 `roles.yaml`

Profile 是本机的静态配置（不再由 Node 上报，没有 probe / approval 流程——机器就是你的，写错就是自己负责）。它在 `workers.yaml`，由 `hub.yaml` 的 `runner_config` 指向（`sa init` 两份都写好）：

```yaml
# workers.yaml
profiles:
  - id: claude-opus
    agent: claude_code
    provider: { name: anthropic, kind: approved_saas }
    model: opus
    effort: high
    satisfies: [coder.high]
    capabilities: [tools:write, network:git]
    # bin: claude; args: []
  - id: codex-review
    agent: codex
    provider: { name: openai, kind: approved_saas }
    model: gpt-5.5
    satisfies: [reviewer.readonly]
    capabilities: [tools:readonly]
  - id: pi-fast
    agent: pi
    provider: { name: corp-llm, kind: private }
    model: corp-coder-70b
    satisfies: [coder.high, reviewer.readonly]
    capabilities: [tools:write, network:git]

workspace:
  root: ~/superagent/work
  # prepare: |
  #   git -C ~/src/app worktree add -b "agent/$SA_NAME" "$SA_DIR" origin/main

# skills: { local: [{ path: ~/my-skills, bind: match, when: { capability: researcher.browser } }] }
```

工作区隔离不是一个开关：每个 Ticket 一个目录，要 git worktree 就写在 `prepare` 里（§8.6）。`satisfies` 至少列一个 Capability Class，否则启动报错。

角色由用户配置，放在 `roles.yaml`：

```yaml
roles:
  - name: coder
    prompt: |
      你是资深工程师。Router 派来的 Ticket 先读懂目标，拆成 worker
      可执行的小任务 spawn 出去；收齐回执后自己跑一遍验收，
      再向 Router 汇报结果和留下的坑。
    model: { provider: { name: anthropic, kind: approved_saas }, modelId: claude-opus-5-5 }
    workers: [claude-opus, pi-fast]      # 可 spawn 的 worker profile id
    collaboration: review                 # 每个 worker 的结果过 §10 交叉审查
  - name: reviewer
    prompt: |
      你是独立的审查者。读取作者汇报和代码改动，每轮派一个只读审查 worker
      去跑检查并给出依据，再向 Engine 汇报 approve 或 changes 及具体问题。
    model: { provider: { name: openai, kind: approved_saas }, modelId: gpt-5.5 }
    workers: [codex-review, pi-fast]      # 只选满足 review.capability 的只读 Profile
    collaboration: solo                   # 每轮 review_request 只 spawn 一个只读 worker
  - name: researcher
    prompt: 你负责查证和写作，派一个 worker 去做，核对后汇报。
    model: { provider: { name: anthropic, kind: approved_saas }, modelId: claude-sonnet-5-5 }
    workers: [pi-fast]
    collaboration: solo
```

**审查者是一个角色**（2026-11-18 定）：`review` 配置为 `review: { role: reviewer, capability: reviewer.readonly, max_rounds: 2 }`（`role` 缺省为 `reviewer`）。`collaboration: review` 的角色其 worker `ready` 后，Engine 为（`review.role`, Ticket）开或续一个角色 Session 并 steer `review_request` 卡片（只带 id 与轮次，不带外部文本；作者回执由 Engine 自动挂进审查 worker 的 `context.json`，`reviewer` 也可经 `report` 工具读取）。`reviewer` 角色本身是 `solo` 模式（无工作区、不自己动手），每轮必须先 spawn 一个 `review.capability` 类的只读 worker（在 `reviewer.workers` 内选 Profile），收到 worker 回执后再用 `report` 给 verdict（`approve` / `changes` + 意见）。未配 `roles.yaml` 时 Engine 退回直接按 `review.capability` 起审查 Assignment。角色暂不带 Skill（§9 现状）。

**角色配置的宿主强制项**（规则写在代码里）：

- `workers` 只能列 `workers.yaml` 里存在的 profile id；`delegate` / `review` 角色与 `review.role`（`reviewer`）不能为空，普通工作 `solo` 角色可留空以直接独立完成。
- `spawn` 不点名 Profile：Engine 只在 `workers` 内、按 Class 和 Data Class 选（§8.4）。`solo` 时每次角色派单只能 spawn 一次（工作角色每个 Ticket 一次，Engine 的 retry 和跟进续同一个 worker；`reviewer` 角色每轮 `review_request` 一次，未拿到该轮审查 worker 的 `ready` 回执前 Engine 拒绝其 `report` verdict）。
- `review` 时角色收到的 worker 回执已经过 §10 审查；`max_rounds` 由 Engine 计数（按当前审查轮链计数而非全 Ticket 历史累加），coder 角色和 reviewer 角色都不能跳过或加轮。
- 启动时 `default_class` 和 `review.capability` 都要至少有一个 Profile 能满足，否则拒绝启动并说明是哪个 Class（2026-11-18）。启用 `roles.yaml` 且配置了 `review`（或有角色声明 `collaboration: review`）时，`review.role` 必须在 `roles.yaml` 中存在、`collaboration` 为 `solo`、其 `workers` 中至少有一个 Profile 满足 `review.capability`，且 `model.provider.kind` 至少被一个 `data_classes` 级别允许，否则拒绝启动。
- `model` 带 `provider: { name, kind }`（与 Profile 同形），决定角色 Session 把 Ticket 内容发给谁——Data Class 同样约束它（§8.5）：`model.provider.kind` 不在该级别允许集合内的角色不能接这个 Ticket。
- 角色 Session 的 prompt 由「角色系统提示（宿主写死：你只对 Router 汇报、spawn 是你的工具）+ 用户 prompt」拼成，用户部分只是补充人格和 SOP。

### 8.4 Placement：选角色、选 Profile

```mermaid
flowchart TD
    A["accept 的 Ticket<br/>命中规则 + Mandate + 数据分级"] --> P1{"角色来源"}
    P1 -- "规则 placement.role" --> PF["确定角色"]
    P1 -- "Router 在 route 时给出 role" --> PF
    P1 -- "都没有" --> DEF["默认角色<br/>default_role 配置"]
    DEF --> PF
    PF --> C1{"该角色的 model 允许<br/>Ticket 的 dataClass？"}
    C1 -- 否 --> ALT["不换角色：Ticket 进 person/answer<br/>Attention 说明哪个角色的模型不允许该级别<br/>人改配置后回复即重走 Placement，或 stop"]
    C1 -- 是 --> ASN["Ticket.role 记下<br/>dispatch 卡片 steer 给角色 Session"]
    ASN --> SP["每个 Assignment launch 时<br/>Engine 在角色的 workers 里按 satisfies +<br/>provider.kind ∈ 允许集合 选 Profile"]
```

- **亲和**：一个 Ticket 的角色定下后不再换；后续 Assignment（跟进、retry、返工）优先回到同一（Ticket, 角色）上次用的 Profile（审查轮由 `review.role` 角色的 Session 处理，其每轮 spawn 的审查 Assignment 在 `review.role` 的 `workers` 内按 `review.capability` + Data Class 选新 session；若 `review.role` 的 `model.provider.kind` 或其 `workers` 不被该 Ticket 的 `dataClass` 允许，记 `review.unplaced` 并随已完成的作者回执交回工作角色 → Router 通知发起人，Ticket 进 `person/review`），续 session 的**只能**回到开它的 Profile（`--resume` 跨 Profile 无意义）。
- **没有迁移**：单机后不再存在「Ticket 迁到别的 Node」。进程重启按 §12 的 reconcile 处理（已 accepted 的 resume，没 accepted 的重跑）。

### 8.5 数据分级（Data Class）

**它解决什么问题**：Ticket 里的内容**能被发给哪个模型供应商**。单机后没有「哪台机器」和「回复到哪个渠道之外的渠道」，但仍有「公司内容不能被发到个人模型」的问题。

**级别**（不变）：`personal` / `company` / `secret`（后续）。

**分级推导**（不变）：Source 默认 → scope 映射 → 内容探测（可选） → 规则下限 → Ticket ratchet 只升不降；`emit` 的 internal Trigger 继承源 Ticket 级别。

**执行点**（删掉 Node 维度，加角色维度）：

| 执行点 | 检查 |
|---|---|
| **Router / Eval** | 研判模型也是一个出口；`company` 候选只能交给 provider 允许的 Router |
| **Placement 选角色** | 角色的 `model.provider.kind` ∈ 该 Ticket 级别允许集合 |
| **Assignment launch** | Engine 选的 Profile 的 `provider.kind` ∈ 允许集合（已实现，选不到记 `placement.waiting`） |
| **Skill 下发** | 与级别无关（Skill 是指令，不是数据），走 §9 的可见性规则 |
| **Outbox** | Channel 的级别 ≥ Ticket 的级别 |
| **transcript / session 存档** | 本机存储，无上传维度 |

配置示例：

```yaml
data_classes:
  levels: [personal, company]
  providers:
    personal: [any]
    company: [private, approved_saas]
approved_saas: [anthropic, openai]

sources:
  github:
    default: personal
    scopes: { "acme/*": company }
  feishu-acme: { default: company }
```

### 8.6 安全模型

| 边界 | 措施 |
|---|---|
| 模型凭据 | 只在本机（订阅登录或环境变量），不出这台机器 |
| 数据去向 | Ticket 的数据分级决定允许的 `provider.kind`（Router、角色、worker 都查） |
| 外部系统凭据 | 本机 CLI 垫片（`gh`、`lark-cli`）用代理账号，屏蔽个人账号命令 |
| 隔离 | 每个 Ticket 一个工作目录；git worktree 由 `workers.yaml` 的 `workspace.prepare` 建；容器隔离未做 |
| 角色越权 | `workers` 白名单、`spawn` 工具可用性、`deliver` 只在 Router——由宿主在工具层强制 |

---


---

## 9. Skill：配置化的分配与分发

### 9.1 Skill 从哪来

Skill 是版本化的 SOP 包（`SKILL.md` + references + scripts），以**内容哈希**作为版本，每个 Skill 声明兼容哪些 Agent。单机后来源简化成两类：

| 类别 | 存放 | 例子 |
|---|---|---|
| **Registry Skill** | Hub 的 Skill Registry（本地 git 或目录同步进来） | `code-review-3-rounds`、`digest-sop` |
| **Local Skill** | 本机文件系统路径，直接引用 | `~/my-skills/release-checklist` |

可见性不再按 Node / org / trust 划分（没有第二台机器）；保留**按 scope / 角色 / Capability Class 匹配**的绑定规则。

> **v0.6 现状**（2026-11-17）：只有本机 Skill 生效——`workers.yaml` 的 `skills.local`，由 Runner 装进工作区。Hub 侧的 Registry、`skills.yaml` 绑定和动态注入随 BYOM 一起断开，`hub.yaml` 写 `skills:` 会拒绝启动；`src/hub/skills/` 的解析代码留作重接时的起点。下面 9.2–9.3 是重接后的目标设计；本机否决（`refuse`）随单机取消——机器是你自己的，不想用的 Skill 不绑定即可。

### 9.2 绑定配置

`skills.yaml`（版本化设置）：

```yaml
packs:
  - name: hub
    source: registry
  - name: acme-ops
    source: git@git.corp.internal:platform/agent-skills.git#v12

bindings:                      # 固定分配：按条件挑 Skill，所有匹配项合并
  - when: { repo: "acme/*", role: coder }
    fixed: [acme-ops/code-style, acme-ops/security-baseline]
  - when: { capability: reviewer.readonly }
    fixed: [hub/code-review-3-rounds]
  - when: { rule: daily-digest }
    fixed: [hub/digest-sop]
  - when: { role: researcher }
    fixed: [hub/research-sop]

dynamic:                       # 动态注入可选的范围
  allow: ["hub/*"]
  deny: ["acme-ops/*"]         # 公司包只走固定分配，不允许 Agent 自行加载

```

本机 Skill 不在 `skills.yaml`，而在 `workers.yaml` 的 `skills.local`（`path` / `bind: always | match` / `when.capability`）。

### 9.3 解析流程

```mermaid
flowchart TD
    A["Ticket 定下角色，角色 spawn worker"] --> F["固定绑定<br/>skills.yaml bindings（按 role / repo / Class / rule / Source 匹配）<br/>+ 规则 skills.fixed"]
    A --> DY["动态绑定<br/>Router hint + 角色请求 + 人工追加"]
    F --> M["合并去重"]
    DY --> DF{"在 dynamic.allow 内且不在 deny 内？"}
    DF -- 是 --> M
    DF -- 否 --> DROP["丢弃，并在 Ticket 上记录原因"]
    M --> V{"Agent 兼容性检查"}
    V -- 不通过 --> DROP
    V -- 通过 --> PIN["锁定版本（内容哈希）<br/>写入 Ticket.skill_bindings"]
    PIN --> SHIP["随 Assignment 下发清单"]
    SHIP --> RC{"Runner 缓存命中？"}
    RC -- 否 --> DL["拉取：Registry / git / 本地路径"]
    RC -- 是 --> INS
    DL --> INS["安装 Skill"]
    INS --> AD["Adapter.installSkills<br/>Claude Code：.claude/skills/<br/>Codex：AGENTS.md 引用<br/>pi：skills 目录 / extension"]
    AD --> RUN["Agent 运行"]
    RUN -- "skill_load(name)" --> DF
```

**安装方式的备选**（[LH]，M3 评估）：Claude Code ≥ 2.0.20 可以用 `--plugin-dir` 按次加载 Skill，不写进工作目录、不碰 `~/.claude`，比写 `.claude/skills/` 更干净，也不会被 Agent 误提交。按 Agent 版本探测后选用。

### 9.4 原则

- **版本锁定**：一个 Ticket 内 Skill 版本固定，retry、恢复都用同一版本，保证可复现。升级只能由人或 Policy 变更触发，以 note 类 Input 送达。
- **Skill 不扩大授权**：Skill 只是指令，不能改变 Gate、Mandate、工具权限、数据分级或角色的 worker 白名单。
- **缺了就不跑**：固定 Skill 装不上（不兼容、拉取失败）时这次绑定记为 dropped 并告知 Router，而不是带着缺失的 Skill 去执行。

---


---

## 10. 多次派工协作：跟进、交回、交叉审查

```mermaid
sequenceDiagram
    autonumber
    participant GH as GitHub
    participant E as Engine
    participant M as Router
    participant C as 角色 coder（review 模式）
    participant R as 角色 reviewer（solo 模式）
    participant W1 as Worker（claude-opus）
    participant W2 as Worker（codex-review）
    participant H as 人

    GH->>E: @agent 修 #123（explicit）
    E->>M: 候选
    M->>E: accept，role=coder
    E->>C: dispatch(T1, brief)
    C->>E: spawn(coder.high, prompt, context)
    E->>W1: Assignment 1（Placement 选 claude-opus）
    W1->>GH: 开 PR #456，推送分支
    W1->>E: report ready + 绑定 PR
    loop 最多 review.max_rounds 轮（Engine 计数）
        E->>R: review_request(T1, round, pr, authorReportId)
        R->>E: spawn(reviewer.readonly, prompt)
        E->>W2: 审查 Assignment（在 reviewer.workers 中选 codex-review，新 session，只读；自动附作者回执 context）
        W2->>E: report(ready, findings)
        E->>R: relay（审查 worker 回执）
        R->>E: report(T1, ready, verdict: changes / approve, summary)
        E->>W1: changes 且未满轮次时作为 Input 退回同一 session 返工
    end
    Note over E,W1: 无 PR 的原地工作（inPlace）在 approve 后先由 E 续跑 W1 收尾，再交给 coder
    E->>C: relay（已审回执；满轮次仍 changes 或 review.unplaced 时附原因请人决定）
    C->>E: report(T1, ready, summary, deliverable)
    E->>M: relay（角色回执）
    M->>E: deliver → H
    H->>GH: 顺便改 README，另外 #789 也看看
    E->>C: Input：跟进归 T1
    C->>E: handback（#789 超出范围）
    E->>M: 候选，附交回原因
    M->>E: accept T2，role=coder
    GH->>E: PR #456 merged
    E->>E: T1 绑定的 PR 全部关闭，T1 结束
```

> 启用 `roles.yaml` 后按上图由 `reviewer` 角色主持审查、spawn 只读审查 worker 并给 verdict；未配置 `roles.yaml` 时（当前 M3 实现），Engine 在 `W1` `ready` 后直接按 `review.capability` 起 `W2`，不经过 `C` / `R` 角色 Session。

**验收循环**（v0.5，参考 [LH] 的 [lobehub/acceptance](https://github.com/lobehub/acceptance)）：「Agent 说做完了」不等于完成。

- 规则或 Ticket 可以声明**验收标准**；`ready` 的 Report 附**验收证据**（测试输出、截图、录屏、日志、运行地址），作为 Deliverable 存档。
- 新增 Capability Class `acceptance`，由另一个 Agent（最好是另一个 Profile）按标准逐条判定，每条记 `pass / fail + 原因 + 证据`。
- **验收失败不等于交付失败**：判定结果作为 Input 退回原 Ticket 返工，按轮次记录；人只在最后「打回或通过」。
- 与交叉审查共用「最多 N 轮」的上限，超过就交给人。

---

## 11. 人在回路：票拟 / 批红

```mermaid
sequenceDiagram
    autonumber
    participant W as Executor
    participant L as 决策记录
    participant E as Engine
    participant M as Router（主会话）
    participant H as 人

    W->>L: 查「已定的事」和「定了不做的事」
    alt 已有定论
        L-->>W: 原话 + 日期，照办
    else 属于必须问人的类别
        W->>E: report(blocked, human_action：问题 + 选项 + 建议)
        E->>M: relay → Router 向人提问（票拟）
        H->>M: 点击 / 回复（批红）
        M->>E: 卡片回调 Trigger
        E->>L: 记录决定（原话、日期、Ticket）
        E->>W: Input：人的回答（回到同一 Ticket 的角色 / session）
        M->>H: 卡片改为结论
    end
```

**默认必须问人的类别**（[KZ]）：删数据、停服、花钱、对外发消息、改产品方向、新建或轮换密钥、修改权限。

**Attention 的细节**（v0.5，M4）：

- **按 `key` 去重**（[AAL]）：同一 Ticket 内同一个 `key` 的问题还开着，就不再发卡片。
- **`fyi`**：仅告知的卡片，创建即结案，不进入 `person/answer`。
- **由 Agent 结案**：下一轮可以 `resolve` 本 Ticket 内、领活前就存在的 Attention，必须附核实依据；越界的请求记 `rejected`。
- **每轮注入「待决 / 已决」两份列表**，防止重复提问。
- **审批带版本**（[LH]）：卡片回调携带 Attention 的版本和请求哈希，过期或重复的点击被拒绝；结论先进 Outbox，断线也能送达。

---

## 12. Watchdog

```mermaid
flowchart TB
    subgraph L1["L1 副作用：Effects"]
        E1["launch / deliver：2s 起退避，最长 60s<br/>reply：5s 起退避，最长 300s"]
        E2["瞬时错误（408 / 429 / 5xx / 网络）重试 3 次"]
    end
    subgraph L2["L2 时间：超时"]
        T1["Eval 超时：重排 2 次，第 3 次 unavailable"]
        T3["后台 job 每轮最多 30min"]
        T4["Attention / 排队超过 SLA：提醒"]
        T5["Assignment 启动后长时间无事件：标 unknown，提醒"]
    end
    subgraph L3["L3 Worker 健康"]
        N3["某 Profile 连续启动失败：暂停该 Profile，提醒"]
        N4["quota / 未登录：该 Profile 暂停到恢复"]
    end
    subgraph L4["L4 状态：对账与恢复"]
        R1["Hub 重启：运行中 Assignment 记为 host restarted<br/>accepted 的 resume session，未 accepted 的重跑"]
        R3["Ticket 结束：未读的人类跟进交还给 Eval"]
        R4["角色 Session：重启后 resume（pi-durable storage）"]
    end
    subgraph L5["L5 外部巡检"]
        X1["每小时 status：0 正常 / 1 重启 / 2 部件错误 / 3 等待配置"]
    end
    PAUSE["暂停开关：停止派发、Eval、投递、回复<br/>Source 继续记录"]
    L1 & L2 & L3 & L4 --> HB["Health Board：每部件一个条目，只报需要人处理的问题"]
    HB --> L5
    L5 -. "告警 / 重启" .-> PAUSE
```

**Agent 运行失败的分类与预算**（v0.5；M1 已实现 `transient` 和 `quota`，其余 M2）。[LH] 的四分类 + [AAL] 的退避节奏：

| 类别 | 例子 | 处理 | 是否占重试预算 |
|---|---|---|---|
| `transient` | 网络中断、进程崩溃、5xx | 同一 session 重试，5min 起翻倍、最长 1h；第 3 次告诉人；第 10 次停止，进入 `person/failed` | 是 |
| `quota` | 订阅额度用完、限流 | 等到重置时间（不知道就 1h）再试；该 Profile 暂停（§12 N4） | 否 |
| `environment` | 未登录、仓库拉不下来、工具缺失 | 不重试，立刻告诉人哪里坏了；连续发生则暂停该 Profile | 否 |
| `judgment` | Agent 认为需要人判断 | 走 Attention | 否 |

重试等待期间有人发来跟进，立即在原 session 里处理，跟进优先。Outbox 和 Effects 的 HTTP 重试（408 / 429 / 5xx）是另一套预算，见上面 L1。

完整的排障手段见 §17。

---

## 13. 存储

| 表 | 写入者 |
|---|---|
| `trigger`、`disposition`、`trigger_thread`、`thread`、`decision`、`ticket`（含 Mandate、Inputs、Assignments、skill_bindings、role） | Engine |
| `effect` | Effects |
| `outbox` | Outbox |
| `role`（name、prompt、model、workers、collaboration） | 配置（启动时载入） |
| `capability`、`data_class` 配置 | Settings |
| `skill`（名称、版本哈希、包、兼容性）、`skill_binding` 配置 | Skills |
| `decision_log`（已定 / 不做，原话 + 日期） | Engine |
| `decision`（每次 Eval：候选快照、两问结果、Policy 版本） | Engine |
| `journal`（只追加的事件流水，§17.2） | 各写入者各写自己的事件 |
| `settings`、`prompts`（版本化快照） | Settings / Prompts |
| transcript、run archive、角色 / Router session | 本机文件系统 + pi-durable storage |

**起步**：单个 SQLite 文件（[DS]）。所有状态在本机，没有跨进程一致性问题。

---

## 14. MVP 路线

| 阶段 | 范围 | 验收 |
|---|---|---|
| **M1 单机闭环** ✅ | Hub + SQLite；GitHub Source；Gate（白名单 + explicit）；主 Session route；**本机 Runner**（同进程或 localhost），只接 Claude Code；Outbox；Effects。v0.5 补：context 文件、session 预分配 + `accepted`、失败分类重试、回执修复、Decision 记录 | Issue 里 @agent → ack → PR → 合并后 Ticket 结束；Hub 重启后能续跑 |
| **M1.5 可观测基础** ✅ | `journal` + 全链路关联 id；filtered / not_admitted 原因落库；Agent 运行留档（stream-json、argv、退出码、耗时、用量）；`superagent trace` / `superagent why` / `superagent status`；结构化日志（§17）。已完成，`superagent tail` 留到 M2（需要 Runner 实时上报） | 任意一条 webhook，都能用一条命令回答「它后来怎样了、为什么」；不需要翻进程日志 |
| **M2 远程 Node（BYOM）** ~~✅~~ ⛔ | Runner 独立进程，enroll / 证书 / **HTTP 长轮询**；`runner.yaml`；Node 上报 Profile + probe；Capability Class + 数据分级；Placement（标签 + 亲和 + personal 硬规则）；心跳和租约；只迁移 portable 的 Ticket | v0.6 起已废弃并删除代码，仅历史记录 |
| **M3 Skill + 多 Agent** ✅ | Skill Registry + Org 包可见性；`skills.yaml` 固定绑定；Node 本地 Skill；动态注入（allow / deny）；Codex / pi Adapter；交叉审查最多 3 轮 | 一个 Profile 写、另一个审查类 Profile 在同一工作区审，最多 `max_rounds` 轮。v0.6：Org / Node 维度删除，Hub Skill 待重接（§9 现状），验收收窄为单机交叉审查（`test/e2e/m3.test.ts`） |
| **M4 飞书 + 人在回路 + 主动工作** 🚧 | 飞书 Source；票拟 / 批红；`decision_log`；cron Source + `internal` Source（`emit`）；Deliverable；inferred 候选 + observe 模式 | 每日摘要投到飞书，回复即可让 Agent 继续；`emit` 的事件深度超过 3 被拒 |
| **M5 可观测** ✅ | Health Board；面板（Fleet 页：Node 状态、槽位、Profile 可用性和审批）；外部巡检；暂停开关；WebSocket 连接；用量与成本报表；Decision 回测 | `status` 只报需要人处理的项，含「没有 Profile 能接」（`assignment_unplaced`）；暂停；WebSocket；用量；回测。v0.6：Fleet 维度删除，面板重写为 Noop 风格（G7，`docs/GUI.md`） |
| **M6 单节点化 + 角色层 + Noop 风格 GUI** ✅ | 删除 BYOM：Node / Fleet / Dispatcher / 远程 Runner / enroll / 租约 / 迁移全部下线；Profile 写在 `workers.yaml`（`runner_config` 指向）；新增 `roles.yaml`，每个（角色, Ticket）一个 Session（pi-durable），accept 时定 `Ticket.role` → 角色 `spawn`/`steer`/`report`/`handback`；协作模式 `solo`（单 worker）/ `delegate` / `review`（§10 审查，由 `reviewer` 角色主持）；Placement 两级「选角色 + 按 Class 和数据分级选 Profile」；新 `gui` Source 提供 `instruct` / `conversation` API；GUI 接入 G7 主会话与角色气泡（见 `docs/GUI.md` G7） | 单机能跑通 M1 的验收；配置一个 `coder`（review）和一个 `researcher`（solo），@agent 的活经 Router → 角色 → worker 完成闭环；worker report 经角色汇总再由 Router deliver；GUI 主会话能看到人/Router/角色气泡 |

---

### 14.1 M2 实现与设计的出入（2026-11-05）

| 设计 | 实现 | 原因 / 后续 |
|---|---|---|
| mTLS + 每 Node 证书（§8.4、§8.6） | 一次性 enroll token 换 Node 专属密钥，Hub 只存哈希，请求带 Bearer；TLS 由反向代理负责 | 已确认的取舍；mTLS 随 M5 的 WebSocket 一起做 |
| pinned 由规则 `portable: false`、本地 Skill、本地标签推导（§8.5） | 由 `capabilities.yaml` 的 `sources.<src>.pinned`、规则 `portable: false`、以及绑定了 Node 本地 Skill（`skills.local`）共同推导（2026-11-10） | 本地标签推导在后续按需补充 |
| probe 实际调用一次模型（§8.3） | Claude Code 只检查 `claude --version` | 未登录等问题会在运行时以失败暴露；真实调用的成本和时机待定 |
| Placement 在 accept 时决定（§8.5 流程图） | 在 Node 领活时决定，只有全局最合适的 Node 能领到；得分相同时正在领活的 Node 优先 | Node 随时上下线，领活时决定不需要额外的重新分配逻辑 |
| Node 状态 suspect → offline | 45 秒无调用为 suspect，超过租约（60 秒）为 offline，再次调用即恢复 online | — |
| drain（主人主动下线） | 状态已预留，尚无命令 | M5 面板 |
| Outbox 按数据分级检查 Channel（§8.7） | 未实现：M2 的回复总是回到 Trigger 所在的同一 Channel | 接入飞书（M4）后需要 |
| team / shared 的管理员审批 | 只有 owner 审批（`superagent approve-profile`） | 按 §15 的决定保留为扩展点 |

### 14.2 M3 实现与设计的出入（2026-11-06）

| 设计 | 实现 | 原因 / 后续 |
|---|---|---|
| 审查是独立 Ticket（T1-review），由 internal Source 触发（§10 图） | 同一 Ticket 内的审查轮：Assignment 带 `role=review`，用 `capabilities.yaml` 的 `review.capability`，新 session；verdict 为 changes 时作为 Input 退回作者原 session；最多 `max_rounds` 轮后交给人 | 已确认的取舍；M4 有 internal Source 后再评估是否拆开 |
| 审查对象是 PR（§10） | 不产生 PR 的 Source（`Trigger.inPlace`，目前是 CLI）也审查：审查员在作者的工作区里看改动，固定在作者所在的 Node 上跑；approve 后作者原 session 再跑一轮收尾（commit、按要求 push、清理临时文件），其 ready 才结束 Ticket；满轮次仍 changes 时停在 `person/review` 交给人（2026-11-09） | 审查运行去掉写文件的工具（Claude `--disallowedTools Edit,Write,NotebookEdit`、Codex `-s read-only`、pi `--exclude-tools edit,write`），Claude 和 pi 仍可用 shell 跑检查，shell 不受沙箱限制；见 [postmortem](docs/postmortems/2026-11-09-review-for-in-place-work.md) |
| 审查「最好是另一个 Profile」 | 只按 Class 选：reviewer.readonly 的 Profile 自然和写代码的不同，但没有强制「不同 Agent / 不同模型」 | 需要时在 Placement 加 avoid 规则 |
| Skill 包来源：Registry / 公司 git / node-fetch（§9.2） | 只支持 Hub 本地目录（`skills.yaml` 的 `packs[].path`）；`source: git…` 和 `content: node-fetch` 未实现 | 已确认的取舍 |
| 动态注入（主 Session hint、人工、`skill_load`） | 解析逻辑和 allow / deny 已实现，但还没有入口把动态 Skill 传进来 | 随 MCP Worker 工具（`skill_load`）和主 Session 运行时一起接 |
| Node 本地 Skill（§9.2 `skills.local`） | `runner.yaml` 的 `skills.local` 支持 `bind: always \| match`（按 `when.capability`）与 `report: name_and_hash \| none`；派发时自动将 Ticket 标为 `portable: false`（pinned），并在 `report: name_and_hash` 时记录 `skill.local_bound`（`report: none` 时隐去名称和内容哈希，只上报存在满足条件的本地绑定以推导 `pinned`）（2026-11-10） | 已完成 |
| `installSkills` 写到 Agent 识别的位置 | Claude：临时 `--plugin-dir`（Skill 名为 `superagent:<pack>-<skill>`）；Codex：工作区 `.agents/skills/`，加 `*` 的 .gitignore；pi：`--skill <dir>` | Codex 没有不写工作区的方式；pi 的 `--skill` 接受目录还是文件未验证 |
| M1 本地执行器 | 不下发 Skill（只有远程 Dispatcher 解析 Skill） | 本地模式只用于开发 |
| 用量「结束时累计 − 开始时累计」（§17.3） | Claude（≥ 2.1.277）和 Codex 上报的是会话累计值，运行摘要标 `cumulative: true` 原样记录；还没有按会话相减 | 需要按 session 记录上一次累计值 |
| Codex resume 的 sandbox | `codex exec resume` 不接受 `-s`，改用 `-c sandbox_mode="workspace-write"` | 配置键名未对照源码验证 |

### 14.3 M4 实现与设计的出入（2026-11-09，进行中）

| 设计 | 实现 | 原因 / 后续 |
|---|---|---|
| inferred 候选由主 Session 对规则逐条研判（§6.1） | 规则用 `match`（Trigger 的 source 和 meta 字段逐项相等）确定性命中，Eval 在代码里决定：`auto` accept，`observe` 记 `ignore` + `would_accept`；Mandate 记命中的规则 | 主 Session 运行时未定（§16.4）；规则写在 `rules.yaml`，缺省 `mode: observe`，`owner` 缺省为管理员 |
| 飞书 Source、票拟 / 批红、卡片回调 | 挂起 | 用户决定：暂不接飞书（2026-11-09） |
| `decision_log`（已定 / 不做，§5.3、§11、§13） | `decision_log` 表记录 `decided` / `wont_do`、主题、原话、决定人、scope 与关联 Ticket（`superagent decide` / `superagent decisions`）；每次 work Assignment 启动时将匹配 scope 的定论注入 `context.json`（`source: decision_log`）（2026-11-10） | 飞书批红卡片回调接入后同样写此表 |
| cron 产出投到飞书话题（§6.3 图） | 投到 CLI 收件箱：每次运行一个 thread `cli:cron:<job>:<时间槽>`，`superagent messages` / `reply` 可看、可续 | 飞书接入后改为话题 |
| 人在话题里回复即跟进原 Ticket | 对已结束的 CLI Ticket `reply` 会重新打开它（同 `reopen` 的权限） | 摘要类 Ticket 在 ready 后结束，回复要能接上 |
| cron 错过的触发 | 停机后只补最近一个时间槽；Hub 第一次见到 job 之前的时间槽不补 | — |
| `long_lived` 长期 Ticket（§6.3） | 规则 `ticket: long_lived`：第一次 accept 建 Ticket（Mandate 记 `longLived`），之后命中作为 Input 扇出给这个仍开着的 Ticket，续同一 session；ready 不结束 Ticket，阶段为 `idle` | 规则改为 off 或删除后不再扇出，但已开的 Ticket 不会自动吊销（要 `close`）；session 过长时的交接摘要未实现 |
| `emit` / `later` 是 Worker 工具（§6.3） | 是回执里的字段：`emit: [{key, topic, text}]` 产生 `internal:<ticket>:<key>` Trigger（规则按 `topic` 命中，深度超过 3 记 `not_admitted: depth` 并通知一次）；`later: {key, at \| after_seconds, about}` 到期扇出给原 Ticket，同 key 只留最新 | MCP 工具基础设施之后再加；emit 的同 group 合并、每条规则的速率限制未实现。深度记在每次运行上（首次运行取开 Ticket 的 Trigger，跟进取输入里最深的，人的消息为 0，提醒带设它的那次运行的深度，其余沿用上一次运行），只有人的消息会把链归零；长期 Ticket 按规则 + 人各一个；emit 出的 Ticket 以链首的人为 initiator（不是规则 owner），数据分级和 pinned 不低于来源 Ticket；Hub 对 Node 发来的回执再校验一次（`protocol/report.ts`） |
|| 主 Session 运行时 spike（§16.4）：先 pi-durable | `spike/main-session/`：pi-durable 1.5.1 实现 `MainSessionRuntime` + 假 Engine + orchestrator 扩展 + 场景脚本 S1–S7。S1–S7 全过（local-gateway `gpt-5.6-sol`，S6 真实切到 deepseek）：kill -9 中重启不丢候选、不重复 route；inferred 逐条规则研判并写 assessment；requestId 幂等；outbox 恰好一次 | 出入：卡片只带 id 和元数据（不落正文，遵守 untrusted-text 规则），内容由 `eval` 工具返回；消息类型加了 `directive`（宿主的受信指令通道，S7 驱动用）；接口加了 `setModel`（数据分级切 provider）；`tools` 由 Engine 注入而不是运行时自带。Claude Agent SDK 原型未做（§15 剩余问题 1 仍开着）（2026-11-10） |
|| 主 Session 接入 Hub（2026-11-10） | pi-durable 实现落进 `src/hub/session/`：`pi.ts`（`PiMainSession`，实现既有 `MainSession` 端口）、`tools.ts`（orchestrator 扩展，从 spike 上移）、`models.ts`（读 `~/.pi/agent`）、`engine.ts`（`sessionEngine(c)` 引擎门面）、`types.ts`。接线：`hub.yaml` 的 `main_session.model: "provider/modelId"`（或 `SA_MAIN_SESSION`）启用，缺省仍是 `ExplicitAcceptSession`；会话存 `<db>-session/session.sqlite`；decision 经 `applyDecision`（从 `runEval` 提取，按 trigger disposition 幂等）落地，route 工具直接写，eval 路径只补漏；`timing.eval_wait_ms`（默认 120s）是等决定的上限 | 出入：本步只接 explicit（人）候选，inferred 仍按代码规则判定（上一条出入）；`note` 工具没带进来（decision.note 已覆盖）；`attach` 实现为订阅 + input 扇入：目标 Ticket 没有活动运行时立即起 follow-up（续 writer session、同一工作区），已结束的 Ticket 由 attach 重新打开（`ticket.reopened`，同 `reply` 语义），route 校验 ticketId 存在，发起方收到一句回执（2026-11-10）；`stop` 只置 disposition，吊销已开 Ticket 的 mandate 未做；reply 经 Outbox 内容键幂等（`hub_state` 表） |
|| Worker 的结果消息直接经 Outbox 发给人（§7.3「发结果」） | 实现为 relay：Engine 存 `relay` + `relay_deadline`（`timing.relay_wait_ms`，默认 120s）两个 effect，relay 向主 Session steer 一张 `{kind:'relay', reportId, ticketId, status, role}` 卡片；主 Session 用 `report` 工具读回执内容，用 `deliver` 工具以自己的话发给 Ticket 的 Channel（可汇总、可沉默——空文本即有意不说）。`deliver` 与 fallback 共用 `hub_state` 的 `report_delivered:<id>` 标记，恰好投递一次；主 Session 未实现 `relay`（如 `ExplicitAcceptSession`）时 Engine 直接发原文（2026-11-12） | 出口只有一个：话术和沉默由 router 决定；fallback 保证消息不丢。Engine 自己写的服务性通知（ack、关闭、重试告警）仍直接发 |

### 14.4 M5 实现与设计的出入（2026-11-10）

| 设计 | 实现 | 原因 / 后续 |
|---|---|---|
| 面板 Web UI（Fleet 页、Health Board、用量页，§12） | 由 CLI 与 HTTP/WebSocket API 提供：`superagent status`（Health Board：只报需要人处理的项，正常、suspect、draining、从未连过的预注册 Node 不报）、`superagent nodes`（含 `busySlots` / `freeSlots`）、`superagent profiles`、`superagent node drain\|cordon\|uncordon`、`superagent pause\|resume`、`superagent usage [ticket]`、`superagent metrics`、`superagent feedback`、`superagent replay` | 自用阶段 CLI 即运维面板；API 契约与 Web 面板一致 |
| 累积用量按会话相减（§14.2、§17.3） | `usage` / `metrics` 在汇总 `assignment.ended` 时，对 `cumulative: true` 的运行按 `(ticket_id, session_ref)` 只取最新一次累计值，单次运行（非 cumulative）正常累加 | 解决多轮会话恢复时的重复计费，无需依赖前序运行是否成功上报 |
| WebSocket 连接（§8.4、§17.4） | Hub 暴露 `/api/v1/ws`（客户端）和 `/v1/ws`（Node），零依赖 RFC 6455 实现（`protocol/ws.ts`），支持与 HTTP 相同的全部操作 | CLI 和 Runner 默认仍走 HTTP 长轮询，需要持久连接时可直接连 WebSocket |
| Decision 反馈与回测（§17.6） | `feedback` 表记录人工标注（`correct` / `false_wake` / `missed_wake` / `bad_output`）；`superagent replay [--policy <rules.yaml>]` 用历史 `decision.candidate` 快照重跑候选规则，对比结论变化并结合标注判定 `fixed_false_wake` / `fixed_missed_wake` / `regressed`（有回归时退出码为 1） | 明确请求（explicit）的研判走主 Session，回测对其保持原结论，只重算规则驱动的候选 |
| `idle` 覆盖所有 `waiting` Report（§7.1） | 最新 Report 为 `waiting` 且未设 `later` 时阶段为 `person/answer`，`status` 报 `ticket_needs_person`；设了 `later` 的是自己定闹钟，仍为 `idle`（2026-11-10） | `waiting` 报信本质是向人提问，只标 `idle` 会在 status / 面板上沉底 |

### 14.5 M6 实现与设计的出入（2026-11-18）

| 设计 | 实现 | 原因 / 后续 |
|---|---|---|
| 删除 BYOM（§8.1） | Node / Fleet / Dispatcher / 远程 Runner / enroll / Node API 及其测试删除；只验证被删行为的用例随之删除，其余（M3 交叉审查、M5 状态与 WebSocket、控制面）改成单机后保留 | 见 [postmortem](docs/postmortems/2026-11-17-drop-byom.md)：第一版删掉了 Fleet 里的 Placement 和仍有效的测试 |
| Profile 选择（§8.4） | Engine 在 launch 时按 Capability Class + Data Class 从 Executor 的 Profile 里选（`src/hub/engine/placement.ts`）：同（Ticket, 角色）上次的 Profile 优先，续 session 的只能回到开它的 Profile；选不到记 `placement.waiting` 并结束为 `unplaced`、把原因发给发起人，Ticket 进 `person/answer`（审查进 `person/review`），`status` 报 `assignment_unplaced` 和每个 Profile 的原因；人改好 `workers.yaml` 重启后回复即重试。启动时 `default_class` / `review.capability` 没有 Profile 能满足就拒绝启动（2026-11-18） | 不再等 `unplaced_after_ms`：单机上 Profile 不会自己上线，等下去也选不到，只有改配置能解 |
| `review.capability` 在本地模式 | 以前本地模式不按 Class 选，审查跑在唯一的 agent 上；现在只有 `satisfies` 了该 Class 的 Profile 能审 | 配了 `review` 却只有写代码 Profile 的机器，会直接得到「No reviewer could take the review」。角色层接入后：配了 `roles.yaml` 时只有 `collaboration: review` 的角色的 Ticket 走 §10（未配 `roles.yaml` 时仍按 `hub.yaml` 的 `review:` 生效）；审查由 `review.role`（`reviewer`）主持并从 `reviewer.workers` 按 Class + Data Class 选只读 worker，若 `reviewer` 模型或 `workers` 均不满足则记 `review.unplaced` 并随未审结果交回工作角色 → Router 告诉人，Ticket 进 `person/review` |
| `workspace.isolation` | 删除；隔离靠每 Ticket 一个目录 + `prepare` | 原字段从未被读取 |
| Skill（§9） | 只剩本机 `skills.local`；Hub 侧断开，`hub.yaml` 的 `skills:` 拒绝启动 | §9 现状 |
| 角色层、`gui` Source、G7 GUI | 1. 角色层：`src/server/config.ts` 加载 `roles.yaml`；`openHub` 启动校验角色 `workers` / 模型 `provider` 数据分级与 `review.role`；`applyDecision` 按「规则 `role` > `route` hint > `default_role`」定 `Ticket.role`；`src/hub/roles.ts`（`RoleEngine` + `AutoRoleSessions`）与 `src/hub/session/role-pi.ts` + `role-tools.ts`（`PiRoleSessions`，每 `(role, ticketId)` 独立 `pi-durable` SQLite、`read_report` / `spawn` / `steer` / `report` / `handback`）落地 `solo` / `delegate` / `review` 守卫、`max_rework` 上限（缺省 3）、ratchet 模型/Profile 重校验与 `reviewer` 审查闭环（2026-11-18）。<br/>2. `gui` Source 与客户端 API：`src/hub/clients/gui-source.ts` 与 `store.ts` `conversation` 表承载主会话 `person` / `role` / `router` 气泡；`http.ts` 暴露 `instruct`、`conversation`、`roles`；CLI 增加 `superagent instruct` / `conversation [--follow]`。<br/>3. G7 GUI：`clients/gui/` 接入 `instruct` / `conversation` / `roles`，兼容单机模式移除 fleet 端点后的 404，并在主舞台、工单详情与配置页渲染角色气泡、工单 `role` 徽章与 `roles.yaml` 角色卡片（2026-11-18） | 侧边栏分四栏「记忆 / 排队 / 进行中 / 最近」与长轮询切换留作后续 UI 迭代 |
| Ticket 阶段解耦与「待你决定」收敛（§7.1、§7.3） | 1. 新增独立 `archived` 列与 `archived` 阶段，将 `ended`（已结束，仍可见与快速跟进）同 `archived`（已归档，默认折叠）彻底解耦；`dropped` 自动结束并归档，支持从 `ended` 或 `person/*` 归档及 `unarchive` 退回 `ended`，对 `ended` / `archived` 工单执行 `reopen` / `reply` / Router `attach` 均清除双状态重新激活。<br/>2. 协议与回执新增 `Report.needsDecision?: boolean`：非 `long_lived` 普通任务报告 `ready` 且无未闭环 PR/审查与 `needsDecision: true` 时自动转入 `ended`（不再误报 `person/review` 警报）。<br/>3. 新增客户端端点 `/api/v1/archive`、`/api/v1/unarchive` 及 `superagent archive` / `unarchive` CLI；GUI 侧边栏与看板统一为 4 组（`待你决定` / `进行中` / `已结束` / `已归档`），并暴露一键归档与取消归档操作（2026-11-24） | `metrics().tickets` 拆分为 `{ total, open, ended, archived }`，旧 `docs/postmortems/README.md` #36 规则已同步更新 |
| 一对一直聊追问自动识别（§6.1） | 共享线程与 `inferred` 候选维持「仅显式引用 Ticket ID 才 attach」；直聊场景（`actor.human && addressed === 'direct'`）由 `evalContext` 提供发起人最近的非归档工单摘要（`recentTickets`，进行中工单标记 `hasActiveWorker: true` 且隐藏过期 `lastOutcome`）与主会话最近消息流（`recentConversation`，含 `agoSec` 与同用户 Router 澄清气泡）及 `fork`/`handbackFrom`/`replyTo` 信号，主 Session 据此将明确追问 `attach` 到原工单（含自动重开 `ended` 工单并续跑角色/Worker 会话），禁止用排除法将裸收尾/无指代指令误挂到 `working` 工单；歧义场景经 `reply()`（GUI 下直接写入主会话 `conversation`）+ `route(ignore)` 澄清且不重复追加 `dropped` 气泡，同时在 `route()` 与 `applyDecision()` 禁止 `handbackFrom` 回环 attach 与 `fork` 误附着（2026-11-27，2026-12-01 补充） | 避免每条 GUI/CLI 追问因独立 `threadId` 导致上下文隔离而误开新单，也防止排除法误派到进行中工单；仅向直聊暴露，不跨用户泄漏 |
| `solo` 工作角色支持直接独立执行（§8.2、§8.3） | 非 `review.role` 的 `solo` 角色在 `PiRoleSessions` 中绑定工单工作区 `cwd`（本地项目目录或 `<workRoot>/<shortName>`）并开放 `read`/`write`/`edit`/`bash` 工具，允许 `workers` 为空且无需 worker `ready` 回执即可直接调用 `report`（由 Engine 补写 `solo_direct` Assignment 保持关联链完整）；配置了 `workers` 时仍可选 spawn 单个 worker 或在 worker 失败后直接接手交付。`delegate`/`review` 与 `reviewer` 仍禁止直接改文件并强制经 worker 完成（2026-11-28） | 对齐 GUI「独立完成（直接交付结果）」语义，消除角色自身具备代码能力却被 `report` 闸口卡死、在 worker 不可用时无法独立交付的冲突 |

## 15. 已确认的决策与剩余问题

**已确认**

| 问题 | 决定 |
|---|---|
| 部署形态 | ~~BYOM 多 Node~~ → **单机单进程**（v0.6）：Runner 是 in-process Executor，Profile 写在 `workers.yaml`；旧的 `mode` / `bootstrap_node` / `skills` 配置拒绝启动 |
| 技术栈 | TypeScript（Hub + Runner） |
| 角色 | 每个（角色, Ticket）一个 Session（pi-durable），Ticket 结束时保留、reopen 时续上，不跨 Ticket 积累上下文；配置在 `roles.yaml`；协作模式 `solo` / `delegate` / `review`；Router 不直接派 worker（v0.6，§8.2） |
| 审查 | §10 的宿主强制交叉审查是唯一机制：何时审、审几轮由 Engine 决定和计数；`collaboration: review` 为该角色的 Ticket 打开它。审查者是 `review.role`（缺省 `reviewer` 角色，`solo` 模式，每轮 `review_request` 派一个只读审查 worker 后给 verdict，v0.6，§8.2、§8.3、§10） |
| Profile | 本机配置（`workers.yaml` 的 `profiles:`），中台定义 Capability Class 和数据分级；launch 时 Placement 按二者选 Profile（§8.3、§8.4） |
| Agent 产生的事件 | 给人的产出走 Report / Deliverable / Attention；要别的 Agent 接着干，走 `internal` Source（§6.3） |
| Skill 分发 | 按 scope / 角色 / Capability Class 绑定（§9）；v0.6 只有本机 `skills.local` 生效，Hub 侧待重接 |
| 主 Session 运行时 | pi-durable（M4 spike 已选，§16.4）；角色复用同一运行时 |
| 数据分级 | 分层推导，只升不降；约束 Router / 角色 / worker 的 provider.kind（§8.5） |

**剩余问题**

1. ~~角色的 session 管理~~ → 已定：每个（角色, Ticket）一个 Session（上表「角色」）。
2. ~~`review` 协作模式和 §10 的合并~~ → 已定：保留 §10 为通用机制（上表「审查」）。
3. ~~**角色层实现前要定的细节**~~ → **已定（2026-11-18）**：
   - ~~**reviewer 角色怎么接**~~ → **已定（2026-11-18）**：配置为 `review: { role: reviewer, capability: reviewer.readonly, max_rounds: 2 }`（`role` 缺省 `reviewer`；未配 `roles.yaml` 时仍直接起 `review.capability` worker）。启用 `roles.yaml` 时，Engine 仍在作者 worker `ready` 后发起审查、按当前审查轮链计 `max_rounds`，把只含 id 与轮次的 `review_request` 卡片 steer 给（`review.role`, Ticket）Session；`reviewer` 为 `solo` 模式，每轮 `review_request` 必须 spawn 一个只读审查 worker（在 `reviewer.workers` 内按 `review.capability` + Data Class 选 Profile，Engine 自动把作者回执附进其 `context.json`），拿到 worker `ready` 回执后才能向 Engine `report(verdict: approve | changes)`。`changes` 时由 Engine 将意见写入 `input` 退回作者 worker；`inPlace` 无 PR 时 `approve` 先跑作者 worker 收尾再把已审结果交给 `coder`；若 `reviewer` 模型或 `reviewer.workers` 不被 Ticket 的 `dataClass` 允许，记 `review.unplaced` 并随未审结果与原因交回 `coder` → Router 通知人，Ticket 留 `person/review`（启动时检查 `review.role` 存在且为 `solo`、其 `workers` 满足 `review.capability`、其模型至少被一个数据级别允许）。已同步更新 §8.2 / §8.3 / §8.4 / §10 / §14.5 与 `roles.example.yaml`。
   - ~~`dispatch` 与 accept 时定角色是两个写入者~~ → **已定（2026-11-18）**：`route accept` 带可选 `role` hint，Engine 在 `applyDecision` 同一事务按「规则 `role` > `route` hint > `default_role`」定下 `Ticket.role` 并派发给角色 Session，去掉独立的 `dispatch` 工具与「稍后再派」。
   - ~~返工的上限~~ → **已定（2026-11-18）**：角色可配 `max_rework`（缺省 3），由宿主按 worker 链计数，超限拒绝继续打回；`collaboration: review` 下角色每次 `spawn` 出的写工作区任务在 `ready` 后各自走 §10 交叉审查。
   - ~~角色给已有 worker 返工 / 跟进的工具~~ → **已定（2026-11-18）**：角色用 `steer(assignmentId, text)` 续跑已有 worker session；人的跟进 Input 与 Attention 回答先扇入给工作角色 Session，由角色决定 `steer`、`spawn` 或 `handback(ticketId, reason)` 退回 Router。
   - ~~唤醒事件范围~~ → **已定（2026-11-18）**：只有终态回执（`ready` / `waiting` / `blocked` / `failed` / `dropped`）和人的跟进 Input 唤醒角色 Session，`progress` / activity 只进数据库与 GUI。
   - ~~Ticket 级别中途升级（ratchet）~~ → **已定（2026-11-18）**：ratchet 升级时重新校验角色模型和已钉住的 worker Profile，不允许的记 `unplaced` 冻结进 `person/answer`；启动时检查 Router / 角色模型的 `provider` 满足其对应级别策略。
   - ~~命名~~ → **已定（2026-11-18）**：`Assignment` 的 `'work' | 'review'` 语义以 `kind` 区分 `Ticket.role`；读回执工具称 `read_report(reportId)`，向上汇报称 `report`。
4. **资源与产物的归属**（[LH]）：单机后问题简化为「Agent 在代表谁做事」——发起者就是主人，但 worker 跑 `gh` / 访问 MCP 时仍要分清凭据来源。
5. **Worker 遇到权限需求时的升级路径**（2026-11-12）：worker 一律以全权限运行（`bypassPermissions`），权限一收紧就卡死。待办：worker 需要一个「需要更高权限」的出口，回执声明后经角色 → Router 问用户。

---

## 16. pi-durable 在本场景中是否合适

参考：[`@earendil-works/pi-durable` README](https://github.com/badlogic/pi-mono/tree/main/packages/durable)（pi 仓库 `packages/durable`）。

### 16.1 它是什么

pi-durable 是一个**持久化的 Agent harness**：对话、模型轮次、工具调用、自定义状态都先提交到存储再展示；进程中途死掉，重新打开存储就从断点继续。主要能力：

| 能力 | 说明 |
|---|---|
| Conversation / Entry / Commit | 不可变 transcript，原子提交；支持 fork、reset（带交接说明）、compaction |
| Submission | `submit` 带 `requestId` 去重；对话忙时可以 `steer`（插入当前轮次），也可以 follow-up（下一轮再处理） |
| Task | 持久状态机，每步都有 checkpoint；`sleepUntil` 持久休眠；子任务等待（`allSettled` / `failFast`）；task graph |
| 崩溃保护 | 中途崩溃的模型请求算一次失败重试；`restartLimit` 防止崩溃死循环；结果通过 `onReport` 上报 |
| 工具 | 每次调用是一个持久任务；`replay: "safe"` 才会重放；`beforeTool` hook 可以拦截 |
| 存储 | Memory / SQLite / JSONL / IndexedDB / Cloudflare Durable Object；**一个存储同一时刻只由一个进程拥有，不做跨进程加锁** |
| 模型 | 基于 pi-ai，多供应商统一接口 |
| 限制 | README 标明 **Experimental，API 会在版本间无预告变化**；pi **没有内置权限系统**，需要自己用容器或沙箱隔离 |

### 16.2 与我们需求的对照

| 我们的需求 | pi-durable 的对应能力 | 契合度 |
|---|---|---|
| Executor 进程崩溃或机器重启后续跑（[DS] 恢复说明） | 持久 transcript + `resume()`，从 checkpoint 继续 | 高 |
| 向运行中的 Executor 投递 Input（跟进、review、批红） | `submit` 的 `steer` / follow-up，`requestId` = Input id 天然幂等 | 高，几乎一一对应 [DS] 的 delivery 语义 |
| 「Input 是否已读」（[DS] `inputsRead`，决定 Ticket 结束时哪些跟进要交还 Eval） | Submission 状态（done / unanswered）+ 提交事件可观察 | 中高，需要做映射 |
| 交接和恢复说明 | `reset(handoffNote)`、工具返回 `control.handoff` | 高 |
| 公司机器只能用私有模型 | pi-ai 多供应商；私有 OpenAI 兼容端点是否可直接配置 | **待验证** |
| Runner 里的定时和 SLA | `sleepUntil` 持久休眠 | 中，Hub 侧已有 Effects |
| 用量和成本统计 | `pi.usage` 文档、telemetry 指标 | 中高 |
| Hub 的领域状态（Trigger / Thread / Ticket，单写入者，跨聚合事务） | 它以对话和任务为中心，不是关系型领域存储 | **低** |
| Hub 高可用 / 多实例 | 一个存储只能由一个进程拥有 | **低** |
| Claude Code / Codex 的 Executor | 这两者有各自的 session 机制，pi-durable 包不了 | 不适用 |
| Worker 隔离 | 无权限系统，需要 Gondolin、Docker 或 OpenShell | 需要另外补 |

### 16.3 建议：用在边上，不用在核心

> v0.6：单机，下文的 Node 维度作废，仅作历史。

```mermaid
flowchart LR
    subgraph HUB["Hub"]
        ENG["Core Engine + Store<br/>自建 SQLite 表 + Effects（照 DS）<br/>不使用 pi-durable"]
        MAIN["主 Session 运行时<br/>候选①：pi-durable<br/>候选②：Claude Agent SDK<br/>（M1 spike 二选一）"]
    end
    subgraph NODE["Node / Runner"]
        AD1["Claude Code Adapter<br/>持久化靠 --resume + Assignment"]
        AD2["Codex Adapter"]
        AD3["pi Adapter = pi-durable<br/>每个 Ticket 一个 Conversation<br/>Node 本地 SQLite"]
    end
    ENG <--> MAIN
    ENG <-- "Assignment 协议" --> AD1 & AD2 & AD3
```

1. **推荐：作为 `pi` Executor 的实现（M3）**。每个 Node 一个 SQLite，每个 Ticket 一个 Conversation。Input 通过 `submit(steer / follow-up, requestId = input id)` 投递；`report` / `handback` / `emit` 等 Worker 工具直接写成 pi extension，不必绕 MCP；`beforeTool` hook 用来执行 blocked commands。这正好适合**公司机器上的私有模型**：Claude Code 和 Codex 绑定各自厂商的模型，pi 可以接任意供应商。
2. **可选：作为主 Session 的运行时（M1 spike）**。[DS] 的主 Session 依赖 DeepSeek Harness 提供的 Session、inbox 和工具注册，我们在 TS 里需要一个等价物。pi-durable 的 steer / inbox 可以承载候选和 relay，`beforeTool` 可以实现「不等待」守卫，持久化让 Hub 重启后主 Session 不丢上下文。另一个候选是 Claude Agent SDK：模型能力强、生态贴合，但持久化要自己做。建议两个都做一个最小原型再定。
3. **不推荐：作为 Hub 核心存储或工作流引擎**。领域模型是多聚合、单写入者、跨表事务；pi-durable 是以对话为中心的存储，且一个存储只能由一个进程拥有。把核心绑在一个实验性 API 上风险过高。Hub 核心照 [DS] 自建（SQLite + Effects + Outbox）。

**风险控制**：pi-durable 只出现在 Adapter 或主 Session 运行时这一层，放在我们自己的接口后面（`AgentAdapter` / `MainSessionRuntime`），锁定精确版本，升级前跑契约测试。如果 API 变动太大，可以退回 pi 的 RPC / JSON 模式，或者换掉这一层。

### 16.4 主 Session 运行时原型：pi-durable vs Claude Agent SDK

**做法**：先定义统一接口 `MainSessionRuntime`，两个实现各花 2–3 天，跑同一套场景脚本，按下表打分后二选一。Hub 核心（Engine、Store、Effects）在原型期间用内存假实现，只验证主 Session 这一层。

```ts
interface MainSessionRuntime {
  open(sessionId: string): Promise<void>            // 打开或恢复（进程重启后）
  steer(msg: Candidate | Relay | Notice, requestId: string): Promise<void>  // 运行中插入，幂等
  tools: MainSessionTools                           // route / eval / eval_read / reply / note ...
  onTurnEnd(cb: () => void): void
  close(): Promise<void>
}
```

**场景脚本**（两个实现跑同一份）：

| # | 场景 | 通过标准 |
|---|---|---|
| S1 | 5 条 explicit 候选连续到达，其中 3 条在一个轮次中途到达 | 中途到达的被插入当前轮次；一次 `route` 批量处理；同一 requestId 重复投递只处理一次 |
| S2 | 在工具调用中途 `kill -9`，然后重启 | 恢复后不丢候选、不重复执行 `route`（或重复执行被 Engine 的幂等挡住） |
| S3 | 模型尝试 `sleep 60` 或长时间等待 job | 被 hook 拒绝，并提示「报告会自动到达」 |
| S4 | inferred 候选：读上下文 → 按规则逐条判断 → 决定 | 每条规则都有判断；输出符合结构化 schema |
| S5 | 连续运行 200 个候选 | 自动 compaction 后仍遵守规则；token 成本可统计 |
| S6 | `company` 级候选 | 能切换到允许的 provider（私有模型 / 指定 SaaS），或走脱敏卡片 |
| S7 | Hub 重启时主 Session 正在回复 | 回复只发一次（依靠 Outbox 幂等） |

**评估维度**：

| 维度 | 权重 | pi-durable 预期 | Claude Agent SDK 预期 |
|---|---|---|---|
| 崩溃恢复（S2、S7） | 高 | 强：持久任务 + checkpoint 是它的核心能力 | 中：session 可以 resume，但工具调用中途崩溃要自己处理 |
| 运行中插入（S1） | 高 | 强：`steer` / follow-up + requestId | 中：streaming input 可以追加消息，幂等要自己做 |
| 守卫和 hook（S3） | 中 | `beforeTool` hook | `PreToolUse` hook |
| 研判质量（S4、S5） | 高 | 取决于所选模型 | 强：Claude 原生，提示词和工具调用调优充分 |
| 多供应商（S6） | 中 | 强：pi-ai | 弱：绑定 Claude |
| 认证方式 | 中 | 需验证能否用订阅登录，或只能用 API key | Claude Code 的登录方式 |
| API 稳定性 | 中 | 弱：Experimental，版本间无预告变化 | 中高：官方 SDK |
| 代码量和心智负担 | 中 | 概念较多（Harness / Task / Doc / Extension） | 较少 |

**决策规则**：S2 和 S4 两项必须通过。两者都通过时，比较总分；分差不大时，优先选择 API 稳定性更高的一方。未选中的一方保留适配器骨架，作为 pi Executor（§16.3 第 1 点）或备用。

---

## 17. 可观测性与排障（v0.5 新增）

### 17.1 目标与原则

**目标**：出了问题，只看 Hub 的数据（加上 Runner 的运行留档）就能回答下面这些问题，不需要临时加日志、也不需要复现：

- 这条 webhook 后来怎样了？为什么没被接下 / 为什么被接下了？
- 这个 Ticket 现在卡在哪？在等谁、等什么、等了多久？
- Agent 这一轮做了什么、花了多少、为什么失败？
- 为什么没回复？为什么回复了两次？
- Hub 重启那一刻发生了什么，恢复时做了哪些决定？

**原则**：

1. **记 id 和原因，不记正文。** 观测数据只放标识符、状态、原因和数字；消息原文留在 `trigger` 和 context 文件里，受数据分级（§8.7）约束。这样观测数据可以放心地导出、上传、给别人看。
2. **和状态变更同一个事务。** journal 与它描述的状态变更一起提交，不存在「状态变了但没记」或「记了但没变」。
3. **观测失败不影响执行。** 运行留档写不进去只记一条错误，Agent 照常跑。
4. **一切按关联 id 串起来**，从任意一端（GitHub 链接、Trigger、Ticket、Assignment）都能找到整条链路。

### 17.2 关联 id 与 journal

**关联链**：

```
GitHub delivery id → trigger_id → decision_id → ticket_id → assignment_id → session_ref
                                                         ↘ report / effect / outbox id
（v0.6 起再加 ticket.role、assignment.profile_id、assignment.spawned_by）
```

**`journal` 表**：只追加，每条一个事件。

| 字段 | 说明 |
|---|---|
| `seq` | 自增序号，全局顺序 |
| `at` | Hub 时钟 |
| `kind` | 事件类型，见下表 |
| `trigger_id` / `ticket_id` / `assignment_id` / `ref` | 关联 id，按需填写；`ref` 指向 effect、outbox 或 report 的 id |
| `data` | 小 JSON：原因、前后状态、次数、错误类别等，不放正文 |

**事件类型**：

| 范围 | 事件 |
|---|---|
| Intake | `trigger.received`、`trigger.filtered`（附原因：不在范围 / bot 自身 / 未处理的事件类型）、`trigger.duplicate`、`trigger.not_admitted`（附原因：不在白名单 / 没有 @ / 非人类）、`trigger.fanned_out` |
| Eval | `eval.queued`、`eval.decided`（附 decision id）、`eval.expired` |
| Ticket | `ticket.created`、`ticket.phase_changed`（前 → 后）、`ticket.pr_bound`、`ticket.ended`（附原因）、`ticket.archived`、`ticket.unarchived`、`ticket.reopened` |
| Assignment | `assignment.created`（附 attempt、是否 resume）、`assignment.launched`、`assignment.accepted`、`assignment.ended`（附结果和错误类别）、`assignment.recovered`（重启对账时的处理） |
| Report | `report.received`、`report.repaired`（重写了几次）、`report.ignored_late` |
| 重试 | `retry.scheduled`（附时间和类别）、`retry.stale`、`retry.gave_up` |
| 副作用 | `effect.failed` / `effect.gave_up`、`outbox.sent` / `outbox.failed` / `outbox.gave_up` / `outbox.dropped`（数据分级不允许） |
| Hub | `hub.opened`（版本、Policy 版本）、`hub.reconciled`（处理了哪些 Assignment 和 effect） |
| 角色 | `role.dispatched`、`role.spawn`（附 worker profile）、`role.report`、`assignment.unknown` |

`ticket.phase_changed` 由 Engine 在每次写入后对比前后阶段生成，所以「Ticket 在什么时候进了哪个阶段」不需要事后推算。

### 17.3 Agent 运行留档

每个 Assignment 一个目录 `<workRoot>/.runs/<assignment>/`：

| 文件 | 内容 |
|---|---|
| `context.json` | 这一轮交给 Agent 的资料（已有，§8.2） |
| `invocation.json` | argv（脱敏）、环境变量的**名字**（不含值）、cwd、Adapter 版本、Agent 版本 |
| `stream.jsonl` | Agent 原始输出（Claude Code 的 stream-json），每次重写回执单独分段 |
| `stderr.log` | 标准错误 |
| `summary.json` | 退出码、错误类别、时间点（启动 → 第一个事件 → 结束）、回执重写次数、用量 |

`assignment` 表上同步记录 `started_at`、`first_event_at`、`ended_at`、`exit`、`usage`，排障时先看表，再按需打开留档。

**用量**：Claude Code 的 `total_cost_usd` 是会话累计值，本轮用量 = 结束时累计 − 开始时累计；没上报的字段记为空，不当成 0（[AAL]）。

**回链到 GitHub**：Runner 注入 `SA_TICKET`、`SA_ASSIGNMENT`；Worker 提示词要求提交信息和 PR 描述带 `SuperAgent-Ticket: T-xxx` trailer。这样从任何一个 commit 或 PR 都能反查 Ticket。

留档保留在本机 `<workRoot>/.runs/`；`secret` 级可按配置只留 `summary.json`，不留 stream。

### 17.4 排障命令

`superagent` 是 Hub 的客户端，只通过客户端 API（`/api/v1/*`，用户令牌，Hub 只存哈希）访问 Hub，不直接读写数据库；Hub 连不上时 `superagent status` 以 2 退出。同一个 `superagent` 还负责派活（`ask` / `reply` / `messages`，经内置的 CLI Source 进入正常流程，回复存在 Hub）和管理（`user add`、`role reload`、`close`、`archive`、`unarchive`、`reopen`，部分仅限发起人或 admin）。`superagent init` 一次写好 `hub.yaml`（含 `workers:`，探测本机 Agent）和 `roles.yaml` 模板，并直接登录。`superagent serve` 运行 Hub，是 `superagent` 里唯一不经 API 的命令。会改状态的排障操作（`superagent retry`、`superagent close` / `archive` / `unarchive`）走 Engine 的接口，在 journal 里记 `actor=human`。

| 命令 | 回答的问题 |
|---|---|
| `superagent trace <ticket \| trigger \| GitHub 链接>` | 这件事从头到尾发生了什么（合并 journal、Decision、Report、Outbox 的时间线） |
| `superagent why <trigger \| GitHub 链接>` | 为什么没接 / 为什么接了：被哪一层挡下、哪条原因 |
| `superagent status` | 现在有什么需要人处理；退出码沿用 §12 L5（0 正常 / 1 重启 / 2 部件错误 / 3 等待配置） |
| `superagent tickets [--phase …]` | 按阶段列出 Ticket，附在该阶段停留了多久 |
| `superagent run <assignment>` / `superagent tail <ticket>` | 打开某一轮的留档 / 跟随正在运行的一轮 |
| `superagent instruct <text>` | 向主会话发指令（GUI `instruct` API 的 CLI 等价物）；走 `gui` Source，经 Eval → route → dispatch |
| `superagent conversation [--follow]` | 主会话消息流（人 / Router / 角色） |

`superagent trace` 的输出示例：

```
$ superagent trace T-3f2a91c0
T-3f2a91c0  acme/app#123  phase=person/review (12m)  initiator=alice  policy=4be1c2
 +0.0s    trigger.received     github:comment:1001  delivery=8f1e…  → queued
 +0.0s    eval.decided         accept  explicit  basis=addressed
 +0.1s    outbox.sent          ack
 +0.2s    assignment.launched  A-91c0  attempt=1  session=6b0e…（新建）
 +3.1s    assignment.accepted  A-91c0
 +4m12s   assignment.ended     A-91c0  error/transient: connection reset
 +4m12s   retry.scheduled      +5m
 +9m12s   assignment.launched  A-77d3  attempt=2  session=6b0e…（resume）
 +31m05s  report.received      ready  pr=acme/app#456  repaired=1
 +31m05s  ticket.phase_changed working → person/review
 +31m06s  outbox.sent          ready
```

`superagent status` 至少检查：放弃了的 effect 和 outbox、`person/failed` / `blocked` 的 Ticket、超过阈值没有任何事件的 running Assignment、积压的 pending launch、等待中的重试和 quota、Ticket 在某个阶段停留超过 SLA。M5 的 Health Board 用的是同一组查询，只是换成面板展示。

### 17.5 日志与指标

- **结构化日志**：每条 journal 事件和每个异常输出一行 JSON 到 stdout，带上关联 id。日志只是 journal 的实时镜像，权威数据在库里。
- **指标从 journal 推导**（先做成 SQL 视图，M5 再按需暴露 `/metrics`）：各 disposition 的数量、从收到到 ack 的时间、Eval 耗时、Assignment 耗时、重试率与放弃率、quota 等待时长、Outbox 失败率、每个 Ticket 的用量与成本。

### 17.6 回测与反馈（M4 / M5）

- **反馈**：对我们发出的评论和卡片，人的表情回应（👍 / 👎 / 😂）和显式标注，作为只追加的 label 挂到对应的 Decision 或 Report 上：`correct` / `false_wake` / `missed_wake` / `bad_output`（[LH]）。
- **回测**：`superagent replay --policy <新版本>` 用 Decision 里的候选快照重跑研判，列出决定有变化的条目。改 Policy 之前跑一遍：原来该接的仍然接，标成 `false_wake` 的不再接。
- **定期总结**：每天汇总误唤醒、漏唤醒、失败和放弃，作为一条 Deliverable 发给 owner。

### 17.7 落地顺序

> v0.6：单机，M2 一行的 Fleet / Node 部分作废。

| 阶段 | 内容 |
|---|---|
| **M1.5** | `journal` 和关联 id；filtered / not_admitted 原因落库（§5 要求，M1 尚未做）；记录 GitHub delivery id；运行留档；`superagent trace` / `superagent why` / `superagent status` / `superagent tickets`；结构化日志；commit / PR trailer。**已完成**，`superagent tail` 除外（M2 随 Runner 实时上报一起做）；`status` 的「静默」暂以 30 分钟内无 journal 事件判断，M2 改用心跳；用量里的 `costUsd` 目前按每个进程上报值相加，是否为会话累计值未验证 |
| **M2** | Fleet 事件进 journal；Runner 侧事件带序号上报，Hub 按序合并；Node 时间与 Hub 时间都记录；留档上传 |
| **M4** | 反馈 label；`superagent replay` 回测 |
| **M5** | Health Board、指标端点、用量与成本报表、外部巡检 |
