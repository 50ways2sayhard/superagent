# SaSwitch — 胶囊开关规范

> 所属家族：表单控件（Form Controls）  
> 交互展板：`html/AtomicBusinessControlsBatch3Specimen.html`（`02 · SaSwitch & SaCheckbox`）

---

## 1. 定位与适用场景

用于**即时生效**的二元状态切换（开启 / 关闭），如「自动执行基线检查」「沙箱联网权限」「深色模式」。

- **适用**：切换后立即生效的偏好设置与功能开关。
- **不适用**：需要配合表单提交按钮才生效的多选勾选（改用 `SaCheckbox`）。

---

## 2. 结构解剖（Anatomy）

1. **Track（轨道）**：胶囊形（`rounded-full`），标准尺寸 `w-9 h-5`（`36×20px`），内边距 `p-0.5`（`2px`）。
2. **Thumb（滑块）**：`w-4 h-4 rounded-full`（`16×16px`），关闭态位于左侧 `translate-x-0`，开启态向右平移 `translate-x-4`。
3. **Label Row（关联标签行，可选）**：左侧标题 + 右侧 `SaSwitch`，整行可点击或由开关独立触发。

---

## 3. 语义 Token（Light / Dark）

| 状态 / 元素 | 浅色模式（Light） | 深色模式（Dark） |
| --- | --- | --- |
| 开启态轨道 | `bg-light-primary`（`#18181B`） | `dark:bg-dark-primary`（`#FFFFFF`） |
| 开启态滑块 | `bg-light-on-primary`（`#FFFFFF`） | `dark:bg-dark-on-primary`（`#0D0D0D`） |
| 关闭态轨道 | `bg-light-surface-container-high border border-light-outline-variant` | `dark:bg-dark-surface-container-high dark:border-white/15` |
| 关闭态滑块 | `bg-light-on-surface-variant` | `dark:bg-dark-on-surface-variant` |
| 禁用态 | `opacity-45 cursor-not-allowed` | `opacity-45 cursor-not-allowed` |

---

## 4. 交互与无障碍规范

- 使用原生 `<button type="button" role="switch" aria-checked="true|false">`。
- 支持 `Space` / `Enter` 切换状态，滑块位移使用 `140ms linear`。
