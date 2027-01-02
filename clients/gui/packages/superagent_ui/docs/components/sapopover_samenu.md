# SaPopover / SaMenu — 浮层菜单与上下文操作规范

> 所属家族：通用浮层与反馈（Overlay & Feedback）  
> 交互展板：`html/AtomicBusinessControlsBatch3Specimen.html`（`03 · SaSelect & SaPopover / SaMenu`）

---

## 1. 定位与适用场景

用于承载锚定在触发器旁的轻量上下文菜单、分组操作列表或筛选浮层。

- **适用**：行内更多操作（`⋯`）、模型/模式切换下拉、带快捷键提示的动作菜单。
- **不适用**：需要阻断底层交互的强确认（改用 `SaDialog`）、纯文本提示（改用 `SaTooltip`）。

---

## 2. 结构解剖（Anatomy）

1. **Trigger（触发按钮）**：带 `aria-expanded` 与 `aria-haspopup="menu"`，点击切换浮层显隐。
2. **Popover Surface（浮层容器）**：`absolute` 锚定（如 `top-full mt-1.5 right-0`），不撑开周围文档流；`p-1.5 rounded-DEFAULT`。
3. **Menu Item（菜单项）**：`h-8 px-2.5 rounded-sm flex items-center justify-between gap-md`，左侧 `15px` 图标 + `text-body-sm` 标签，右侧可选等宽快捷键提示（`font-mono text-mono-sm`）。
4. **Hairline Divider（分组分割线）**：`my-1 border-t` 分隔常规操作与危险操作（如归档/删除）。

---

## 3. 语义 Token（Light / Dark）

| 层级 / 元素 | 浅色模式（Light） | 深色模式（Dark） |
| --- | --- | --- |
| 浮层背景 | `bg-light-surface` | `dark:bg-dark-surface-container-high` |
| 浮层描边 | `border-light-outline-variant` | `dark:border-white/15` |
| 浮层阴影 | `shadow-lg` | `dark:shadow-[0_18px_42px_rgba(0,0,0,0.85),0_0_0_1px_rgba(255,255,255,0.06)]` |
| 菜单项悬停 | `hover:bg-light-surface-container` | `dark:hover:bg-white/[0.08]` |
| 选中态底色 | `bg-light-surface-container` | `dark:bg-white/[0.08]` |
| 危险操作项 | `text-light-error` | `dark:text-dark-error` |

---

## 4. 交互状态、无障碍与动效

- **定位规则**：必须使用 `position: absolute` 叠加于父容器之上，禁止通过流式插入撑开相邻布局。
- **键盘导航**：支持 `↑` / `↓` 移动高亮项、`Enter` 确认执行、`Esc` 或点击外部区域关闭。
- **动效**：悬停态过渡 `140ms linear`，浮层展开收起 `240ms cubic-bezier(0.32, 0.72, 0, 1)`。

---

## 5. 约束与反模式

- **禁止深色模式隐形**：深色模式下浮层不得使用与页面相同的 `#0D0D0D` / `#141416` 底色，必须使用提升后的 `surface-container-high` 配合 `white/15` 描边与深投影。
