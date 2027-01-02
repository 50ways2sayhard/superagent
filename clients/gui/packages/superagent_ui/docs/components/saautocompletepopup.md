# SaAutocompletePopup — 搜索过滤与 @ 引用补全弹层规范

> 所属家族：核心业务控件（SuperAgent Composite Controls）  
> 交互展板：`html/SuperAgentControlsSpecimen.html`（`06 · 搜索过滤与 @ 引用补全弹层`）

---

## 1. 定位与适用场景

用于高频输入场景的即时联想补全：
- **6A · 搜索过滤补全（Search Filter）**：在命令面板或搜索框输入关键词时向下展开（`top-full`），展示结构化过滤条件与匹配结果。
- **6B · `@` 引用补全（Mention Popup）**：在底部多行输入框输入 `@` 时向上展开（`bottom-full`），快速挂载文件、计划或会话上下文。

---

## 2. 定位与布局铁律

- **绝对定位叠加（Overlay）**：弹层必须使用 `position: absolute`（`top-full mt-1.5` 或 `bottom-full mb-1.5`）叠加在父容器之上，**严禁撑开文档流**或顶动输入框上方已锚定的 `@plan:plansession` 作用域条。
- **作用域条锚定**：`@plan:plansession` 等已挂载上下文条必须位于底部输入框 Dock 内部且紧邻 `textarea` 上方，与向上弹出的 `@` 补全菜单互不挤压。

---

## 3. 语义 Token（Light / Dark）

| 层级 / 元素 | 浅色模式（Light） | 深色模式（Dark） |
| --- | --- | --- |
| 弹层表面 | `bg-light-surface` | `dark:bg-dark-surface-container-high` |
| 弹层描边 | `border-light-outline-variant` | `dark:border-white/15` |
| 弹层阴影 | `shadow-xl` | `dark:shadow-[0_18px_42px_rgba(0,0,0,0.85),0_0_0_1px_rgba(255,255,255,0.06)]` |
| 激活/高亮行 | `bg-light-surface-container border-light-outline-variant` | `dark:bg-white/[0.08] dark:border-white/20` |
| 分组小标题 | `text-light-on-surface-variant` | `dark:text-dark-on-surface-variant` |

---

## 4. 交互与键盘导航

- 支持 `↑` / `↓` 切换高亮候选项、`Tab` / `Enter` 选中插入、`Esc` 关闭弹层。
- 深色模式下必须保持足够的表面层级与描边对比度，避免与 `#0D0D0D` / `#141416` 背景融为一体。
