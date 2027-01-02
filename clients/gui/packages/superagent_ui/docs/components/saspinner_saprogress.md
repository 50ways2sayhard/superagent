# SaSpinner / SaProgress — 加载指示器与进度条规范

> 所属家族：通用浮层与反馈（Overlay & Feedback）  
> 交互展板：`html/AtomicBusinessControlsBatch3Specimen.html`（`05 · SaSpinner & SaProgress`）

---

## 1. 定位与适用场景

用于表达任务执行中（不定长等待）与确定性进度（百分比推进）的状态反馈。

- **`SaSpinner`**：适用于工具调用中、按钮提交加载态、局部数据拉取。
- **`SaProgress`**：适用于多步骤计划执行进度、文件校验/基线门禁完成率。

---

## 2. 尺寸与结构解剖

### `SaSpinner`（环形加载）
- `sm`：`14px`（`w-3.5 h-3.5`），用于按钮内联或单行列表尾部。
- `md`：`18px`（`w-[18px] h-[18px]`），用于卡片或面板局部加载。
- `lg`：`24px`（`w-6 h-6`），用于空画布或整页初始化。
- 线条：`border-2`，轨道色 `outline-variant`，高亮弧 `border-t-light-primary dark:border-t-dark-primary`；按钮内联反白时使用 `border-white/30 border-t-white`（深色主按钮为 `border-black/25 border-t-black`）。

### `SaProgress`（线性进度条）
- **Label Row（可选）**：左侧状态文案（`font-label text-label-sm`）+ 右侧等宽百分比（`font-mono text-mono-sm`）。
- **Track & Fill**：`h-1.5 w-full rounded-full overflow-hidden`，轨道 `bg-light-surface-container-high dark:bg-dark-surface-container-high`，填充条默认 `bg-light-primary dark:bg-dark-primary`（完成门禁通过态可用 `bg-light-secondary dark:bg-dark-secondary`）。

---

## 3. 动效与无障碍规范

- `SaSpinner` 旋转周期 `750ms linear infinite`，在 `prefers-reduced-motion: reduce` 下停止旋转。
- `SaProgress` 进度变化使用 `240ms cubic-bezier(0.32, 0.72, 0, 1)`，带 `role="progressbar"`、`aria-valuenow`、`aria-valuemin="0"`、`aria-valuemax="100"`。
