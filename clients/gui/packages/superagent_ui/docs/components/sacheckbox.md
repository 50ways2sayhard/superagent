# SaCheckbox — 复选框规范

> 所属家族：表单控件（Form Controls）  
> 交互展板：`html/AtomicBusinessControlsBatch3Specimen.html`（`02 · SaSwitch & SaCheckbox`）

---

## 1. 定位与适用场景

用于多选列表、批量操作勾选或任务清单（支持「未选」「已选」「半选 Indeterminate」三种状态）。

- **适用**：批量选择文件/计划、全选表头（半选态）、表单多选协议。
- **不适用**：即时生效的开关偏好（改用 `SaSwitch`）。

---

## 2. 结构解剖（Anatomy）

1. **Box（选框）**：`w-4 h-4 rounded-xs`（`16×16px`，`4px` 圆角），内置 `12px` 图标（已选为 `check`，半选为 `remove`）。
2. **Label（标签，可选）**：右侧 `font-body text-body-sm`，与选框保持 `8px`（`gap-sm`）间距。

---

## 3. 语义 Token（Light / Dark）

| 状态 | 浅色模式（Light） | 深色模式（Dark） |
| --- | --- | --- |
| 未选 | `bg-light-surface border border-light-outline` | `dark:bg-dark-surface dark:border-white/30` |
| 已选 / 半选 | `bg-light-primary border-light-primary text-light-on-primary` | `dark:bg-dark-primary dark:border-dark-primary dark:text-dark-on-primary` |
| 禁用态 | `opacity-45 cursor-not-allowed` | `opacity-45 cursor-not-allowed` |

---

## 4. 交互与无障碍规范

- 支持 `aria-checked="true|false|mixed"`（半选态为 `mixed`）。
- 支持 `Space` 切换，状态切换过渡 `140ms linear`。
