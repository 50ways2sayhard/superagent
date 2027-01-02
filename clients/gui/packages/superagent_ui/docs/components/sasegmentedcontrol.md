# SaSegmentedControl — 分段切换器规范

> 所属家族：业务原子控件（Business Atoms）  
> 交互展板：`html/AtomicBusinessControlsBatch2Specimen.html`（`01 · 分段切换器`）

---

## 1. 定位与适用场景

用于 2–3 个高频互斥视图或筛选条件的平铺切换（如「执行 / 蓝图」「计划产出 10 / 上下文」「全部 / 待确认 / 已归档」）。

- **适用**：2–3 项平铺切换、右侧栏收敛页签（可带等宽计数）。
- **不适用**：超过 4 个选项或长文本标签（改用 `SaSelect`）。

---

## 2. 结构解剖（Anatomy）

1. **Track（轨道容器）**：`inline-flex items-center p-0.5 rounded-sm border`，包裹全部选项。
2. **Tab Item（分段按钮）**：`px-sm` 或 `px-md py-1 rounded-xs font-label text-label-sm`，可选右侧等宽计数（`font-mono text-mono-sm`）。

---

## 3. 语义 Token（Light / Dark）

| 元素 / 状态 | 浅色模式（Light） | 深色模式（Dark） |
| --- | --- | --- |
| 轨道底色与描边 | `bg-light-surface-container border-light-outline-variant` | `dark:bg-dark-surface-container dark:border-dark-outline-variant` |
| 激活项底色与阴影 | `bg-light-surface text-light-on-surface shadow-sm` | `dark:bg-dark-surface-bright dark:text-dark-on-surface shadow-sm` |
| 未激活项文字 | `text-light-on-surface-variant hover:text-light-on-surface` | `dark:text-dark-on-surface-variant dark:hover:text-dark-on-surface` |

---

## 4. 交互与无障碍规范

- 容器使用 `role="tablist"`，每项使用 `role="tab"` 与 `aria-selected="true|false"`。
- 颜色与状态过渡 `140ms linear`。
