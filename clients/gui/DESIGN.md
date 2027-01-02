---
name: "SuperAgent — Unified Visual Tokens"
description: "Calm, high-contrast monochrome desktop & AI workbench design system with unified light and dark mode tokens."
---

## Overview

> **核心定位：** SuperAgent 是你的 AI 中枢——在一个主会话分配并行任务，查收已验证的结果，关键决策由你下决定。

**SuperAgent** is a calm, editorial-grade AI command hub—**not** a traditional admin dashboard or CRUD back-office. Everything centers on a single primary session where you dispatch parallel agent tasks, inspect verified outcomes, and step in only for high-signal decisions. Its visual identity balances crisp monochrome structure with restrained semantic accents, keeping chrome quiet so agent plans, diffs, verified evidence, and human decisions remain the focal point.

- **Product & UX Guardrails (Anti-Dashboard):**
  - **Main-Session First:** Dispatching parallel tasks, tracking verified results, and resolving approvals anchor around the **Main Session** and lightweight **Right Inspector**—never turn the home view into KPI card walls, analytics charts, or heavy multi-tab admin portals.
  - **Signal Over Telemetry:** Surface *verified outcomes* and *pending human decisions*; keep raw execution logs, intermediate tool chatter, and secondary metadata tucked into collapsible disclosures, compact status lines, or inspector tabs.
  - **Restrained Chrome, High-Signal Decisions:** Prefer borderless `1px` hairline rows and quiet tonal surfaces for lists and navigation; reserve bordered cards and semantic accents (`tertiary` / `error`) strictly for actionable approvals, diffs, and critical conflicts.
- **Style:** Minimalist Technical Utility — flat tonal surfaces, 1px hairline borders, tight typographic hierarchy, and zero decorative clutter.
- **Theme Polarity:** Dual-mode by design. **Light Mode** pairs warm off-white workspace chrome (`#F9F9F8`) with pure white content surfaces (`#FFFFFF`) and zinc-black ink (`#18181B`). **Dark Mode** pairs deep charcoal (`#0D0D0D`) with layered graphite containers (`#141416`–`#242428`) and crisp white primary actions (`#FFFFFF`).

## Colors

The palette anchors on near-black and pure-white monochrome ink for maximum legibility, supported by three semantic accents used strictly for status, diffs, and confirmation signals:

- **Primary:** High-contrast ink (`#18181B` in light, `#FFFFFF` in dark) for primary CTAs, active states, and headings.
- **Secondary (Success / Passed):** Emerald (`#006C49` in light, `#4EDEA3` in dark) for passing checks, connected MCP tools, and diff additions.
- **Tertiary (Warning / Pending):** Amber (`#B45309` in light, `#FFB77D` in dark) for pending permissions, unverified states, and attention badges.
- **Error (Destructive / Conflict):** Red (`#DC2626` in light, `#FFB4AB` in dark) for port conflicts, validation failures, and destructive actions.
- **Info:** Cobalt (`#2563EB`) for document match highlights and informational links.

```yaml
colors:
  info: "#2563EB"
  light:
    primary: "#18181B"
    on-primary: "#FFFFFF"
    primary-container: "#F4F4F5"
    on-primary-container: "#18181B"
    secondary: "#006C49"
    on-secondary: "#FFFFFF"
    secondary-container: "#DCFCE7"
    on-secondary-container: "#005236"
    tertiary: "#B45309"
    on-tertiary: "#FFFFFF"
    tertiary-container: "#FEF3C7"
    on-tertiary-container: "#6E3900"
    error: "#DC2626"
    on-error: "#FFFFFF"
    error-container: "#FEE2E2"
    on-error-container: "#991B1B"
    background: "#F9F9F8"
    on-background: "#18181B"
    surface: "#FFFFFF"
    surface-dim: "#F4F4F5"
    surface-bright: "#FFFFFF"
    surface-container-lowest: "#FFFFFF"
    surface-container-low: "#F9F9F8"
    surface-container: "#F4F4F5"
    surface-container-high: "#ECECEF"
    surface-container-highest: "#E4E4E7"
    on-surface: "#18181B"
    on-surface-variant: "#52525B"
    outline: "#71717A"
    outline-variant: "#E4E4E7"
  dark:
    primary: "#FFFFFF"
    on-primary: "#0D0D0D"
    primary-container: "#27272A"
    on-primary-container: "#FAFAFA"
    secondary: "#4EDEA3"
    on-secondary: "#003824"
    secondary-container: "#064E3B"
    on-secondary-container: "#6EE7B7"
    tertiary: "#FFB77D"
    on-tertiary: "#4D2600"
    tertiary-container: "#451A03"
    on-tertiary-container: "#FCD34D"
    error: "#FFB4AB"
    on-error: "#690005"
    error-container: "#7F1D1D"
    on-error-container: "#FECACA"
    background: "#0D0D0D"
    on-background: "#FAFAFA"
    surface: "#141416"
    surface-dim: "#0D0D0D"
    surface-bright: "#27272A"
    surface-container-lowest: "#0A0A0B"
    surface-container-low: "#141416"
    surface-container: "#1C1C1F"
    surface-container-high: "#242428"
    surface-container-highest: "#2E2E33"
    on-surface: "#FAFAFA"
    on-surface-variant: "#A1A1AA"
    outline: "#71717A"
    outline-variant: "#27272A"
```

## Opacity & Translucent Tints

Semantic containers and overlays use explicit opacity levels rather than opaque dark-brown, deep-crimson, or heavy saturated fills—especially in **Dark Mode**, where `100%` `dark.tertiary-container` (`#451A03`) or `dark.error-container` (`#7F1D1D`) on `#141416` reads overly heavy.

- **Callouts, Warning & Error Banners:** Pair `tertiary-container` / `error-container` with `40%`–`45%` opacity in light mode (`bg-light-tertiary-container/40`, `bg-light-error-container/45`) and `30%` opacity in dark mode (`bg-dark-tertiary-container/30`, `bg-dark-error-container/30`). Keep body prose in `on-surface` (`#18181B` / `#FAFAFA`) and reserve `tertiary` (`#B45309` / `#FFB77D`) or `error` (`#DC2626` / `#FFB4AB`) for the `3px`–`4px` left border, title, and icon.
- **Warning & Error Badges / Danger Hover:** In dark mode, use `45%`–`50%` `dark.tertiary-container` / `dark.error-container` with `dark.tertiary` (`#FFB77D`) or `dark.error` (`#FFB4AB`) text instead of solid `#451A03` or `#7F1D1D`.
- **Scrims & States:** Modal/drawer backdrops use `scrim-light` (`40%`) and `scrim-dark` (`52%`); disabled controls use `45%` opacity.

```yaml
opacity:
  hover-overlay: "0.06"
  tint-subtle: "0.08"
  tint-callout: "0.30"
  tint-callout-light: "0.40"
  disabled: "0.45"
  tint-badge: "0.50"
  scrim-light: "0.40"
  scrim-dark: "0.52"
```

## Typography

A dual-family system built for dense technical interfaces: **Inter** handles all UI chrome, headings, prose, and labels with clean geometric proportions, while **JetBrains Mono** renders code blocks, diff lines, JSON payloads, port numbers, and file paths with tabular clarity.

```yaml
typography:
  display-lg:
    fontFamily: "Inter"
    fontSize: 36px
    fontWeight: 600
    lineHeight: 44px
    letterSpacing: -0.02em
  display-lg-mobile:
    fontFamily: "Inter"
    fontSize: 28px
    fontWeight: 600
    lineHeight: 34px
    letterSpacing: -0.02em
  headline-lg:
    fontFamily: "Inter"
    fontSize: 24px
    fontWeight: 600
    lineHeight: 30px
    letterSpacing: -0.015em
  headline-md:
    fontFamily: "Inter"
    fontSize: 20px
    fontWeight: 600
    lineHeight: 26px
    letterSpacing: -0.01em
  title-lg:
    fontFamily: "Inter"
    fontSize: 16px
    fontWeight: 600
    lineHeight: 22px
    letterSpacing: -0.01em
  title-md:
    fontFamily: "Inter"
    fontSize: 14px
    fontWeight: 600
    lineHeight: 20px
    letterSpacing: 0px
  body-lg:
    fontFamily: "Inter"
    fontSize: 15px
    fontWeight: 400
    lineHeight: 24px
    letterSpacing: 0px
  body-md:
    fontFamily: "Inter"
    fontSize: 13px
    fontWeight: 400
    lineHeight: 20px
    letterSpacing: 0px
  body-sm:
    fontFamily: "Inter"
    fontSize: 12px
    fontWeight: 400
    lineHeight: 18px
    letterSpacing: 0px
  label-lg:
    fontFamily: "Inter"
    fontSize: 13px
    fontWeight: 500
    lineHeight: 18px
    letterSpacing: 0px
  label-md:
    fontFamily: "Inter"
    fontSize: 12px
    fontWeight: 500
    lineHeight: 16px
    letterSpacing: 0.01em
  label-sm:
    fontFamily: "Inter"
    fontSize: 12px
    fontWeight: 500
    lineHeight: 14px
    letterSpacing: 0.02em
  mono-md:
    fontFamily: "JetBrains Mono"
    fontSize: 12px
    fontWeight: 400
    lineHeight: 18px
    letterSpacing: 0px
  mono-sm:
    fontFamily: "JetBrains Mono"
    fontSize: 12px
    fontWeight: 400
    lineHeight: 16px
    letterSpacing: 0px
```

## Layout & Spacing

Desktop-first multi-pane workbench architecture: a fixed `240px` navigation sidebar paired with a fluid main workspace (constrained to a `768px`–`960px` reading column for chat/settings and full-width split panes for diffs and inspector panels). Spacing follows a strict `4px` base unit (`4px`, `8px`, `12px`, `16px`, `24px`, `32px`), keeping internal component padding compact (`8px`–`12px`) and section/panel gutters generous (`16px`–`24px`).

```yaml
spacing:
  xs: 4px
  sm: 8px
  md: 12px
  lg: 16px
  xl: 24px
  2xl: 32px
  section: 48px
  page-margin: 24px
  sidebar-width: 240px
```

### Responsive & Container-Adaptive Layout

- **Container-first adaptation (drawer-aware):** Multi-column list rows (e.g. Plans) must adapt to the **remaining main-pane width** (via CSS Container Queries or drawer-open state) rather than viewport width alone. Whenever a `360px`–`400px` detail drawer or inspector is open—or main-pane width drops below `~840px`—progressively collapse secondary columns (`Roles`, `Diff`, `Updated`) so primary title, status, and progress remain unclipped with zero horizontal overflow.
- **Viewport breakpoints:**
  - **`>= 1120px` (Desktop Workbench):** Docked `240px` sidebar + fluid main workspace + docked right inspector/detail drawer.
  - **`< 1120px` (Compact Desktop / Tablet):** Right inspector and plan detail drawers overlay the workspace as floating sheets (`shadow-float`) instead of squeezing the center column.
  - **`< 900px` (Narrow / Mobile):** Left sidebar becomes a `min(84vw, 360px)` slide-over drawer over a scrim; multi-column tables collapse to 2-column summary rows; settings sub-navigation switches to a horizontal scrollable strip.

## Elevation & Depth

Hierarchy relies on **tonal surface contrast** and **1px hairline borders** (`outline-variant`) rather than heavy drop shadows.

- **Workspace Panels:** Flat `surface-container-low` sidebars separated from `surface` main panes by a `1px` vertical border.
- **Lists, Tool Panels & Secondary Notifications:** Prefer borderless, hairline-separated rows (`outline-variant` dividers) with subtle hover highlights over stacked bordered cards. Reserve full bordered cards for high-signal focal points (confirmation prompts, code diffs, and active dialogs).
- **Cards & Code Blocks:** Flat `surface` or `surface-container` with a `1px` `outline-variant` border.
- **Modals & Floating Popovers:** Elevated `surface` over a `40%` scrim, using a soft ambient shadow (`0 16px 40px -12px rgba(0,0,0,0.16)` in light mode, `0 16px 40px -12px rgba(0,0,0,0.55)` in dark mode) paired with a `1px` `outline-variant` ring.

## Shapes

Controlled, compact corner radii keep the utility aesthetic sharp without feeling harsh:

- **`4px` (`xs`):** Status badges, inline code chips, diff rows, checkboxes.
- **`6px` (`sm`):** Compact buttons, sidebar nav items, form inputs, dry-run banners.
- **`8px` (`DEFAULT`):** Standard buttons, cards, list rows, segmented controls.
- **`10px` (`md`):** Code/JSON editors, command preview blocks.
- **`12px` (`lg`):** Modals, dialogs, floating composer bars.
- **`16px` (`xl`):** Top-level desktop application frames.
- **`9999px` (`full`):** Toggle switches, status dots, avatars, pill tags.

```yaml
rounded:
  xs: 4px
  sm: 6px
  DEFAULT: 8px
  md: 10px
  lg: 12px
  xl: 16px
  full: 9999px
```

## Motion & Micro-interaction

Motion is calibrated around the left sidebar's calm, weighted deceleration—pairing a `Cubic(0.32, 0.72, 0, 1)` shell curve for structural panels with crisp `linear` micro-transitions for pointer feedback. Honours `prefers-reduced-motion` using a `150ms` linear opacity crossfade with instant width snapping (rather than `0ms` hard cuts). Full choreography details live in `docs/MOTION.md`.

```yaml
motion:
  sidebar-shell:
    duration: 580ms
    timingFunction: cubic-bezier(0.32, 0.72, 0, 1)
  compact-drawer:
    duration: 580ms
    timingFunction: cubic-bezier(0.32, 0.72, 0, 1)
  workspace-panel:
    duration: 420ms
    timingFunction: cubic-bezier(0.32, 0.72, 0, 1)
  disclosure:
    duration: 240ms
    timingFunction: cubic-bezier(0.32, 0.72, 0, 1)
  nav-row:
    duration: 140ms
    timingFunction: linear
  resize-handle:
    duration: 120ms
    timingFunction: linear
  reduced-motion:
    duration: 150ms
    timingFunction: linear
  status-ripple:
    duration: 1600ms
    timingFunction: cubic-bezier(0.33, 1, 0.68, 1)
```

## Voice & Content Strategy

- **Tone:** Direct, technical, and calm. State outcomes and next actions clearly without filler.
- **Capitalisation:** Sentence case for descriptions, settings, and toast messages; concise title case for modal titles and primary navigation items.
- **Action Labels:** Specific verb + noun phrases (`Confirm & Apply`, `Import 2 Servers`, `Request Permission`, `Test Hook`) rather than generic `OK` or `Submit`.
- **Technical Metadata:** Always pair timestamps, exit codes, line counts (`+14 -4`), and file paths (`src/routes/error-map.ts`) in `JetBrains Mono` with muted `on-surface-variant` tone.

## Markdown Rendering (GitHub Style)

Agent replies, plans, and deliverables render **GitHub Flavored Markdown (GFM)** using the project's monochrome surface hierarchy and dual-mode contrast rules (see `html/GitHubMarkdownSpecimen.html`):

- **Headings:** `H1` (`headline-lg`) and `H2` (`headline-md`) carry a `1px` bottom hairline divider (`outline-variant`); `H3` (`title-lg`) sits directly above its section without a divider.
- **Inline Code & Links:** Inline code uses `JetBrains Mono` on `surface-container` with `4px` (`xs`) radius and subtle `outline-variant` border. Links use `info` (`#2563EB`) in light mode and high-contrast `dark-primary` (`#FFFFFF`, underlined) in dark mode so WCAG AA (`>= 4.5:1`) holds in both polarities.
- **Blockquotes & GitHub Alerts:** Standard blockquotes use a `4px` left border (`outline-variant`) with `on-surface-variant` text. `[!NOTE]` pairs a `4px` `info` border over `surface-container-low` with an `info` (`#2563EB`) title in light mode and high-contrast `dark-primary` (`#FFFFFF`) title in dark mode (`>= 4.5:1`). `[!WARNING]` pairs a `4px` `tertiary` border (`#B45309` / `#FFB77D`) with a translucent `tertiary-container` wash (`40%` opacity in light mode, `30%` opacity in dark mode), `tertiary` title/icon, and `on-surface` body text.
- **GFM Tables (Zebra Striping):** `1px` `outline-variant` outer border and row dividers. In **Light Mode**, alternate `surface` (`#FFFFFF`) and `surface-container-low` (`#F9F9F8`); in **Dark Mode**, alternate `surface` (`#141416`) and `surface-container` (`#1C1C1F`) (avoid `dark-surface-container-low`, which matches `dark-surface` at `#141416`).
- **Fenced Code Blocks & Task Lists:** Code blocks sit in `surface-container-low` (light) / `surface-container-lowest` (dark) with a compact header bar showing language + copy action. Task lists use semantic `secondary` filled checkboxes for completed items.

---

# SuperAgent — 动效规范

本规范以当前左侧栏的动效手感为基准，提炼出一套克制、沉稳且响应明确的工作台动效体系。核心原则是：**用物理感充足的减速曲线承载空间结构变化，用短促线性过渡承载高频微交互，并在减弱动态效果下保留可感知的柔和淡入淡出。**

---

## 1. 核心缓动曲线（Easing Curves）

| Token | 曲线定义 | 适用场景 | 体感特征 |
| :--- | :--- | :--- | :--- |
| `ease-panel` | `cubic-bezier(0.32, 0.72, 0, 1)` | 左侧栏折叠/展开、紧凑模式抽屉、右侧工作区、活跃计划子列表/箭头 | 起步干脆、中后段顺滑收束，适合面板与容器级位移 |
| `ease-out-cubic` | `cubic-bezier(0.33, 1, 0.68, 1)` | 活跃计划状态涟漪（循环） | 扩散初期明快、末端自然消散 |
| `linear` | `linear` | 导航行 hover/选中/焦点、宽度拖拽手柄、减弱动态效果下的透明度过渡 | 零拖沓、反馈均匀，适合指针高频微交互 |

---

## 2. 时长与组件参数总表

| 交互对象 | Token | 时长 | 缓动曲线 | 关键行为说明 |
| :--- | :--- | :--- | :--- | :--- |
| **左侧栏折叠 / 展开** | `motion-sidebar-shell` | `580ms` | `Cubic(0.32, 0.72, 0, 1)` | 宽度按曲线进度插值；标签淡出与 Icon Rail 淡入按原始进度 `t` 在 `0.5` 处交叠 |
| **紧凑模式抽屉** | `motion-compact-drawer` | `580ms` | `Cubic(0.32, 0.72, 0, 1)` | 宽度 `min(视口 × 84%, 360px)`，与桌面左侧栏保持一致的沉稳抽拉节奏 |
| **右侧工作区（邻近）** | `motion-workspace-panel` | `420ms` | `Cubic(0.32, 0.72, 0, 1)` | 邻近面板联动或右侧 Inspector 开关，略快于主侧栏以减少视觉滞后 |
| **活跃计划子列表 / 箭头** | `motion-disclosure` | `240ms` | `Cubic(0.32, 0.72, 0, 1)` | 展开/收起子列表高度与折叠箭头旋转，轻快且有呼吸感 |
| **导航行 hover / 选中 / 焦点** | `motion-nav-row` | `140ms` | `linear` | 背景色、文字对比度与焦点环的即时反馈 |
| **宽度拖拽手柄** | `motion-resize-handle` | `120ms` | `linear` | 分割线高亮提示（注：当前未适配减弱动态效果） |
| **活跃计划状态涟漪** | `motion-status-ripple` | `1600ms` (循环) | `easeOutCubic` | 用于运行中/活跃任务的呼吸脉冲提示 |
| **减弱动态效果** | `motion-reduced` | `150ms` | `linear` (仅透明度) | **非 `0ms` 瞬切**：宽度立即到位，透明度以 `150ms` 线性淡入淡出 |

---

## 3. 关键编排规则（Choreography）

### 3.1 左侧栏折叠/展开的 `t = 0.5` 交叠淡入淡出
在 `580ms` 的折叠/展开过程中，**容器宽度**与**内部内容显隐**采用不同的进度映射，避免文字在窄宽度下挤压折行或闪现：

- **宽度插值**：使用缓动进度 `eased = Cubic(0.32, 0.72, 0, 1)(t)` 进行插值，保证视觉位移顺滑收束。
- **内容交叠（以原始线性进度 `t ∈ [0, 1]` 计算）**：
  - **折叠方向**（展开 → Icon Rail）：
    - `t ∈ [0.0, 0.5]`：展开态标签/文字从 `opacity: 1` 淡出至 `0`（在宽度收缩至明显变窄前完成退场）。
    - `t ∈ [0.5, 1.0]`：Icon Rail 图标与紧凑状态从 `opacity: 0` 淡入至 `1`。
  - **展开方向**（Icon Rail → 展开）：
    - `t ∈ [0.0, 0.5]`：Icon Rail 淡出至 `0`。
    - `t ∈ [0.5, 1.0]`：展开态标签随容器空间就位从 `0` 淡入至 `1`。

### 3.2 邻近面板节奏差（`580ms` vs `420ms`）
主导航侧栏作为全局骨架使用 `580ms` 建立沉稳感；右侧邻近工作区（如 Inspector 面板或主内容区让位）使用 `420ms` 同曲线，确保用户视线回到核心工作区时内容已更快就绪。

---

## 4. 无障碍与减弱动态效果（Reduced Motion）

当系统开启 `prefers-reduced-motion: reduce` 时，SuperAgent **不采用生硬的 `0ms` 跳变**，而是执行降级过渡策略：

- **空间维度**：宽度、位移、缩放等几何变化**瞬切**至目标值（`0ms`）。
- **透明维度**：文字、Icon Rail、抽屉遮罩及面板内容的显隐保留 **`150ms` 线性淡入淡出**（`opacity 150ms linear`），既消除前庭眩晕风险，又保留清晰的视觉状态反馈。
- **待补齐项**：宽度拖拽手柄（`120ms linear`）目前未接入减弱动态效果判断，后续版本应统一纳入规范（或对极微弱的纯色彩/透明度提示保持 `<= 150ms` 线性过渡）。

---

## 5. 代码映射参考（CSS / Flutter）

```yaml
motion:
  curves:
    panel: "cubic-bezier(0.32, 0.72, 0, 1)"
    out-cubic: "cubic-bezier(0.33, 1, 0.68, 1)"
    linear: "linear"
  durations:
    sidebar-shell: 580ms
    compact-drawer: 580ms
    workspace-panel: 420ms
    disclosure: 240ms
    nav-row: 140ms
    resize-handle: 120ms
    reduced-motion: 150ms
    status-ripple: 1600ms
```

---

## 组件设计规范索引

全部独立组件规格（`Sa*`）已随 `superagent_ui` 控件库包维护，详见 [`packages/superagent_ui/docs/components/`](packages/superagent_ui/docs/components/)：

- [`saautocompletepopup.md`](packages/superagent_ui/docs/components/saautocompletepopup.md)
- [`saavatar.md`](packages/superagent_ui/docs/components/saavatar.md)
- [`sacheckbox.md`](packages/superagent_ui/docs/components/sacheckbox.md)
- [`sachip_sadisclosure.md`](packages/superagent_ui/docs/components/sachip_sadisclosure.md)
- [`sacopybutton_sacommandchip.md`](packages/superagent_ui/docs/components/sacopybutton_sacommandchip.md)
- [`sadialog.md`](packages/superagent_ui/docs/components/sadialog.md)
- [`sadivider.md`](packages/superagent_ui/docs/components/sadivider.md)
- [`saemptystate_saerrorstate.md`](packages/superagent_ui/docs/components/saemptystate_saerrorstate.md)
- [`sakeycap.md`](packages/superagent_ui/docs/components/sakeycap.md)
- [`salisttile_salistgroup.md`](packages/superagent_ui/docs/components/salisttile_salistgroup.md)
- [`sapopover_samenu.md`](packages/superagent_ui/docs/components/sapopover_samenu.md)
- [`sasegmentedcontrol.md`](packages/superagent_ui/docs/components/sasegmentedcontrol.md)
- [`saselect.md`](packages/superagent_ui/docs/components/saselect.md)
- [`saspinner_saprogress.md`](packages/superagent_ui/docs/components/saspinner_saprogress.md)
- [`sastatusdot_microtag.md`](packages/superagent_ui/docs/components/sastatusdot_microtag.md)
- [`saswitch.md`](packages/superagent_ui/docs/components/saswitch.md)
- [`satoast.md`](packages/superagent_ui/docs/components/satoast.md)
- [`satooltip.md`](packages/superagent_ui/docs/components/satooltip.md)
