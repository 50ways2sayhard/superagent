# SaSelect — 紧凑选择器规范

> 所属家族：表单控件（Form Controls）  
> 交互展板：`html/AtomicBusinessControlsBatch3Specimen.html`（`03 · SaSelect & SaPopover / SaMenu`）

---

## 1. 定位与适用场景

用于从有限互斥枚举值中选择一项（如运行模型、输出格式、排序方式）。

- **适用**：3–10 个预设选项的单选切换。
- **不适用**：仅 2–3 个高频切换且需平铺展示时（改用分段器 `SegmentedControl`）；需要执行动作命令时（改用 `SaPopover / SaMenu`）。

---

## 2. 结构解剖（Anatomy）

1. **Trigger（触发器）**：`h-8 px-sm rounded-sm border flex items-center justify-between gap-md`，右侧固定 `16px` `expand_more` 图标。
2. **Dropdown Panel（下拉浮层）**：`absolute top-full left-0 right-0 mt-1.5 p-1 rounded-DEFAULT z-20`，复用 `SaPopover` 的高对比浮层表面。
3. **Option Row（选项行）**：`h-8 px-2.5 rounded-sm flex items-center justify-between`，当前选中项右侧带 `14px` `check` 图标。

---

## 3. 语义 Token（Light / Dark）

| 元素 / 状态 | 浅色模式（Light） | 深色模式（Dark） |
| --- | --- | --- |
| 触发器底色与边框 | `bg-light-surface border-light-outline-variant` | `dark:bg-dark-surface dark:border-white/15` |
| 下拉浮层底色 | `bg-light-surface` | `dark:bg-dark-surface-container-high` |
| 下拉浮层边框与阴影 | `border-light-outline-variant shadow-lg` | `dark:border-white/15 dark:shadow-[0_18px_42px_rgba(0,0,0,0.85)]` |
| 选中项底色 | `bg-light-surface-container` | `dark:bg-white/[0.08]` |

---

## 4. 交互与无障碍规范

- 触发器带 `aria-haspopup="listbox"` 与 `aria-expanded`；浮层使用 `role="listbox"`，选项使用 `role="option"` 与 `aria-selected`。
- 必须通过 `absolute` 定位叠加显示，禁止撑开下方表单布局。
