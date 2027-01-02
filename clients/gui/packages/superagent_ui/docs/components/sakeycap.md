# SaKeycap — 快捷键键帽规范

> 所属家族：通用原子控件（Utility Atoms）  
> 交互展板：`html/AtomicBusinessControlsBatch5Specimen.html`（`01 · SaKeycap`）

---

## 1. 定位与适用场景

用于展示键盘快捷键、组合键与内联按键提示，常出现在命令面板、菜单尾部、气泡提示与空状态引导中。

---

## 2. 变体与结构解剖

1. **微立体键帽（Keycap Elevated）**：`min-w-[22px] h-[22px] px-1.5 rounded-xs border` + `1px` 底部微凸阴影，适用于独立键位展示与命令面板列表尾部。
2. **扁平内联键帽（Keycap Flat）**：`h-5 px-1.5 rounded-xs` 无边框纯底色，适用于 `SaTooltip` 或高密度文本行内。
3. **组合键间距**：多个键帽串联时使用 `gap-1`（`4px`），不额外插入 `+` 号以保持紧凑。

---

## 3. 语义 Token（Light / Dark）

| 变体 | 浅色模式（Light） | 深色模式（Dark） |
| --- | --- | --- |
| 微立体底色与描边 | `bg-light-surface-container-low border-light-outline-variant` | `dark:bg-dark-surface-container dark:border-white/15` |
| 微立体底部阴影 | `shadow-[0_1px_0_rgba(0,0,0,0.08)]` | `dark:shadow-[0_1px_0_rgba(255,255,255,0.06)]` |
| 扁平内联底色 | `bg-light-surface-container` | `dark:bg-dark-surface-container-high` |
| 字体与字号 | `font-mono text-[11px]` | `font-mono text-[11px]` |
