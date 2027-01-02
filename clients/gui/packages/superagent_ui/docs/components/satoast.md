# SaToast — 轻量瞬时反馈条规范

> 所属家族：通用浮层与反馈（Overlay & Feedback）  
> 交互展板：`html/AtomicBusinessControlsBatch4Specimen.html`（`01 · SaToast`）

---

## 1. 定位与适用场景

用于向用户反馈异步操作结果或瞬时状态变化，不打断当前主任务流。

- **适用**：复制成功、计划已归档（附带「撤销」）、沙箱降级提醒、执行失败通知（附带「查看日志」）。
- **不适用**：需要用户必须二选一确认的操作（改用 `SaDialog`）、常驻页面顶部的全局公告。

---

## 2. 结构解剖（Anatomy）

单条 `SaToast` 采用紧凑横条结构（`px-3 py-2 rounded-DEFAULT flex items-center justify-between gap-sm`）：

1. **Semantic Icon（语义图标）**：`16px` Material Symbols，`shrink-0`。
2. **Message（反馈文案）**：`font-body text-body-sm`，单行 `truncate` 保持紧凑。
3. **Optional Action（轻量操作）**：可选单字/短词按钮（如 `撤销`、`查看日志`），`h-6 px-2 rounded-xs font-label text-label-sm`。
4. **Dismiss Button（关闭按钮）**：`w-6 h-6 rounded-xs`，`14px` `close` 图标。

---

## 3. 语义变体与 Token（Light / Dark）

容器底色统一采用高对比浮层表面（浅色 `bg-light-surface`，深色 `dark:bg-dark-surface-container-high` + `dark:border-white/15` + 深投影），仅通过左侧语义图标与可选操作色区分状态：

| 变体 | 图标 | 浅色语义色 | 深色语义色 | ARIA Role |
| --- | --- | --- | --- | --- |
| `Info` | `info` | `text-info` | `dark:text-dark-primary` | `role="status"` |
| `Success` | `check_circle` | `text-light-secondary` | `dark:text-dark-secondary` | `role="status"` |
| `Warning` | `warning` | `text-light-tertiary` | `dark:text-dark-tertiary` | `role="status"` |
| `Error` | `error` | `text-light-error` | `dark:text-dark-error` | `role="alert"` |

---

## 4. 堆叠与生命周期规则

- **堆叠上限**：同一角落同时最多展示 **3 条** `SaToast`，超出时自动移除最早一条。
- **自动消失**：常规与成功提示建议 `3000ms–4000ms` 自动收起；含「撤销」或错误提示可适当延长或保留手动关闭。
- **动效**：遵循 `docs/MOTION.md`，尊重 `prefers-reduced-motion: reduce`。
