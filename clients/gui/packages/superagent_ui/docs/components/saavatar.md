# SaAvatar — 角色头像规范

> 所属家族：通用原子控件（Utility Atoms）  
> 交互展板：`html/AtomicBusinessControlsBatch5Specimen.html`（`02 · SaAvatar`）

---

## 1. 定位与适用场景

用于在主会话消息流、协作者列表与子任务派发条中快速区分「人类用户」「主 Agent」与「Subagent / 工具节点」。

---

## 2. 形态与尺寸规范

通过几何形状直观区分角色类型：
- **User（人类用户）**：圆形（`rounded-full`），支持 `sm`（`24px`）、`md`（`32px`）、`lg`（`40px`），展示首字母或照片。
- **Main Agent（主中枢）**：圆角矩形（`rounded-sm`，`32×32px`），高对比实底（`bg-light-primary dark:bg-dark-primary`），右下角可叠加 `10px` 在线状态点（带 `ring-2` 表面描边）。
- **Subagent（子执行器）**：圆角矩形（`rounded-sm`，`28×28px`），中性表面底色 + `1px` 描边，内置 `15px` 功能图标（如 `terminal`）。

---

## 3. 语义 Token（Light / Dark）

| 角色 | 浅色模式（Light） | 深色模式（Dark） |
| --- | --- | --- |
| User 头像 | `bg-light-surface-container-high border-light-outline-variant text-light-on-surface` | `dark:bg-dark-surface-container-high dark:border-white/15 dark:text-dark-on-surface` |
| Main Agent | `bg-light-primary text-light-on-primary` | `dark:bg-dark-primary dark:text-dark-on-primary` |
| Subagent | `bg-light-surface-container border-light-outline-variant text-light-on-surface-variant` | `dark:bg-dark-surface-container-high dark:border-white/15 dark:text-dark-on-surface-variant` |
