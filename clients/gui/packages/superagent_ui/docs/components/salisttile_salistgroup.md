# SaListTile / SaListGroup — 分组列表与单行条目规范

> 所属家族：列表与容器（List & Surface）  
> 交互展板：`html/AtomicBusinessControlsBatch3Specimen.html`（`01 · SaListTile / SaListGroup`）

---

## 1. 定位与适用场景

用于承载设置项、会话条目、模型列表、计划条目等高密度单行或双行列表。

- **适用**：配置面板分组列表、侧边栏导航列表、下拉/浮层选项行。
- **不适用**：需要多列横向对比的宽表格（使用 GFM 表格或计划列表）。

---

## 2. 结构解剖（Anatomy）

1. **SaListGroup（分组容器）**：`rounded-DEFAULT border overflow-hidden`，内部条目之间使用 `divide-y` `1px` hairline 分割线，不堆叠多层边框卡片。
2. **SaListTile（单行条目）**：`w-full px-md py-sm flex items-center justify-between gap-md text-left`：
   - **Leading（前置图标/状态，可选）**：`16px` Material Symbols 图标或状态点。
   - **Content（主标题 + 副标题）**：主标题 `font-body text-body-sm font-medium`，可选副标题 `text-label-sm text-*-on-surface-variant` 或等宽元数据（`font-mono text-mono-sm`）。
   - **Trailing（后置控件/提示，可选）**：开关、状态标签、等宽快捷键或 `chevron_right`。

---

## 3. 语义 Token（Light / Dark）

| 状态 / 元素 | 浅色模式（Light） | 深色模式（Dark） |
| --- | --- | --- |
| 容器背景 | `bg-light-surface` | `dark:bg-dark-surface` |
| 容器与分割线 | `border-light-outline-variant` / `divide-light-outline-variant` | `dark:border-dark-outline-variant` / `dark:divide-dark-outline-variant` |
| 默认行悬停 | `hover:bg-light-surface-container-low` | `dark:hover:bg-white/[0.04]` |
| 选中态底色 | `bg-light-surface-container` | `dark:bg-white/[0.08]` |
| 选中态标题 | `text-light-on-surface font-medium` | `dark:text-dark-on-surface font-medium` |
| 禁用态 | `opacity-45 cursor-not-allowed` | `opacity-45 cursor-not-allowed` |

---

## 4. 交互与无障碍规范

- 可点击行使用原生 `<button type="button">` 或带 `role="option"` / `aria-selected` 的可聚焦元素。
- 悬停态背景切换使用 `140ms linear`。
