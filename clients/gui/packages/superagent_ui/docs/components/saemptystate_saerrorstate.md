# SaEmptyState / SaErrorState — 空状态与错误占位规范

> 所属家族：通用原子控件（Utility Atoms）  
> 交互展板：`html/AtomicBusinessControlsBatch5Specimen.html`（`03 · SaEmptyState & SaErrorState`）

---

## 1. 定位与适用场景

- **`SaEmptyState`**：当列表、计划产出或搜索结果为空时展示，引导用户发起下一步操作（如「新建主会话」）。
- **`SaErrorState`**：当沙箱连接失败、数据拉取异常时展示，明确错误原因并提供恢复动作（如「重新连接」「查看诊断日志」）。

---

## 2. 结构与视觉约束

- **零插画原则**：遵循极简工具美学，不使用大型装饰性插画，仅用 `36×36px`（`w-9 h-9 rounded-DEFAULT`）微图标容器承载 `18px` 语义图标。
- **信息层级**：图标容器 + 一行标题（`font-headline text-label-lg font-medium`）+ 1–2 行说明（`font-body text-body-sm`，错误码使用 `font-mono`）+ 1–2 个紧凑操作按钮（`h-7`）。

---

## 3. 语义 Token（Light / Dark）

| 类型 | 容器边框 | 图标容器底色与图标色 | 主操作按钮 |
| --- | --- | --- | --- |
| `SaEmptyState` | `border-dashed border-light-outline-variant dark:border-white/15` | `bg-light-surface-container dark:bg-dark-surface-container-high` | 次要描边按钮（`h-7 px-3`） |
| `SaErrorState` | `border-light-outline-variant dark:border-white/15` | `bg-light-error-container dark:bg-dark-error-container/50` + `text-*-error` | 主高对比按钮（`h-7 px-3`）+ 幽灵次操作 |
