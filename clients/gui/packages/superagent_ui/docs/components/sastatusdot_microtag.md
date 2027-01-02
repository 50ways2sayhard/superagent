# SaStatusDot / MicroTag — 状态指示点与微标签规范

> 所属家族：业务原子控件（Business Atoms）  
> 交互展板：`html/AtomicBusinessControlsSpecimen.html`

---

## 1. 定位与适用场景

用于在并行任务列表、计划节点与对话流中以最小视觉噪音传达执行状态与分类信息。

- **Status Dot**：`8px`（`w-2 h-2 rounded-full`）微圆点，替代大面积色块胶囊。
- **Micro Tag / Dry-Run Banner**：克制的半透明语义叠层标签与高信号提示条。

---

## 2. 状态语义与 Token（Light / Dark）

| 状态 | 视觉形态 | 浅色 Token | 深色 Token |
| --- | --- | --- | --- |
| `Running`（运行中） | `8px` 实心点 + `1600ms` 脉冲扩散环 | `bg-light-secondary` | `dark:bg-dark-secondary` |
| `Verified`（已验证） | `8px` 实心点（无脉冲） | `bg-light-secondary` | `dark:bg-dark-secondary` |
| `Pending`（待你决定） | `8px` 实心点（人工门禁） | `bg-light-tertiary` | `dark:bg-dark-tertiary` |
| `Blocked`（异常阻塞） | `8px` 实心点（校验失败） | `bg-light-error` | `dark:bg-dark-error` |
| `Idle`（静默待命） | `8px` 实心点 `opacity-60` | `bg-light-outline` | `dark:bg-dark-outline` |

---

## 3. 动效与无障碍规范

- 脉冲动画周期为 `1600ms cubic-bezier(0.33, 1, 0.68, 1)`，在 `prefers-reduced-motion: reduce` 下停止扩散并保持 `opacity: 0.35` 静态外环。
- 指示点自身带 `aria-hidden="true"`，必须紧邻可读文本标签（如「运行中」「待你决定」）。
