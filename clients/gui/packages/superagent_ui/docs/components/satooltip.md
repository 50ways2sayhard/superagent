# SaTooltip — 轻量气泡提示规范

> 所属家族：通用浮层与反馈（Overlay & Feedback）  
> 交互展板：`html/AtomicBusinessControlsBatch4Specimen.html`（`02 · SaTooltip`）

---

## 1. 定位与适用场景

用于解释纯图标按钮的语义，或展示操作对应的键盘快捷键。

- **适用**：工具栏图标按钮说明、快捷键提示（`⌘K`、`@`、`Esc`）。
- **不适用**：承载可点击链接、按钮或长段落说明（改用 `SaPopover`）。

---

## 2. 结构解剖（Anatomy）

1. **Bubble（气泡胶囊）**：`px-2.5 py-1 rounded-sm whitespace-nowrap flex items-center gap-1.5`，`font-label text-label-sm`。
2. **Shortcut Badge（快捷键角标，可选）**：`<kbd>` 元素，`px-1 py-0.5 rounded-xs font-mono text-[10px] leading-none bg-white/15 dark:bg-white/10`。
3. **Placement（四向定位）**：支持 `Top`（默认）、`Bottom`、`Left`、`Right`，与触发元素保持 `8px`（`mb-2` / `mt-2` / `mr-2` / `ml-2`）间距。

---

## 3. 语义 Token（Light / Dark）

| 属性 | 浅色模式（Light） | 深色模式（Dark） |
| --- | --- | --- |
| 背景 | `bg-light-primary`（高对比墨色胶囊） | `dark:bg-dark-surface-container-high` |
| 文字 | `text-light-on-primary` | `dark:text-dark-on-surface` |
| 描边 | 无 | `dark:border dark:border-white/15` |
| 阴影 | `shadow-md` | `dark:shadow-[0_10px_24px_rgba(0,0,0,0.85)]` |

---

## 4. 交互与无障碍规范

- **触发方式**：同时支持鼠标悬停（`group-hover:opacity-100`）与键盘聚焦（`group-focus-within:opacity-100`）。
- **防遮挡**：气泡层设置 `pointer-events-none`，避免鼠标移入气泡自身造成闪烁。
- **无障碍**：使用 `role="tooltip"`，触发按钮通过 `aria-describedby` 关联。
- **动效**：透明度过渡 `140ms linear`。
