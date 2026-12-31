# SaCopyButton / SaCommandChip — 复制按钮与命令行芯片规范

> 所属家族：通用原子控件（Utility Atoms）  
> 交互展板：`html/AtomicBusinessControlsBatch5Specimen.html`（`01 · SaCopyButton / SaCommandChip`）

---

## 1. 定位与适用场景

- **`SaCopyButton`**：用于代码块右上角、会话 ID、输出全文的一键复制按钮，支持纯图标（`w-7 h-7`）与带文字（`h-7 px-2.5`）两种形态。
- **`SaCommandChip`**：用于在对话流或文档中展示可直接点击复制的短命令（如 `$ git status -sb`），内置 `$` 提示符与尾部复制图标。

---

## 2. 语义 Token 与状态反馈（Light / Dark）

| 状态 | 浅色模式（Light） | 深色模式（Dark） |
| --- | --- | --- |
| 默认边框与底色 | `border-light-outline-variant bg-transparent` | `dark:border-white/15 bg-transparent` |
| 命令芯片底色 | `bg-light-surface-container-low` | `dark:bg-dark-surface-container` |
| 悬停态 | `hover:bg-light-on-surface/5` | `dark:hover:bg-white/[0.06]` |
| 复制成功图标色 | `text-light-secondary` | `dark:text-dark-secondary` |

---

## 3. 交互规范

- 点击后立即写入剪贴板，图标由 `content_copy` 切换为语义绿 `check`（带文字形态同步变为「已复制」），保持 **`1500ms`** 后自动恢复默认态。
- 纯图标形态必须提供明确的 `aria-label`。
