# SaDialog — 模态确认弹窗规范

> 所属家族：通用浮层与反馈（Overlay & Feedback）  
> 交互展板：`html/AtomicBusinessControlsBatch3Specimen.html`（`04 · SaDialog`）

---

## 1. 定位与适用场景

用于需要用户明确确认的高风险或不可逆操作（如重置工作区、丢弃未提交补丁、删除会话）。

- **适用**：二元确认、短文本说明、单一步骤决策。
- **不适用**：多步骤复杂表单（改用抽屉或独立视图）、非阻塞式状态通知（改用 `SaToast`）。

---

## 2. 结构解剖（Anatomy）

`SaDialog` 采用**单一整体表面**结构，不做内容区与底部按钮区的分割线或背景分层，避免精简内容时视觉重心偏向底部按钮。

1. **Backdrop（遮罩层）**：居中承载弹窗卡片，阻断底层页面交互。
2. **Dialog Card（弹窗容器）**：`max-w-md`、`p-lg`（`24px`）、`flex-col gap-md`（`16px`）。
3. **Header + Body（标题与说明区）**：
   - 左侧 `flex-col gap-xs`：标题（`font-headline text-label-lg font-semibold`）+ 1–2 行精简说明（`font-body text-body-sm`）。
   - 右侧关闭按钮：`w-7 h-7 rounded-sm`，`16px` `close` 图标。
4. **Actions（右对齐操作区）**：`flex items-center justify-end gap-sm`，使用紧凑尺寸按钮（`h-7 px-3 text-label-sm`），次要操作在左、主操作在右。

---

## 3. 语义 Token（Light / Dark）

| 层级 / 元素 | 浅色模式（Light） | 深色模式（Dark） |
| --- | --- | --- |
| 卡片背景 | `bg-light-surface` | `dark:bg-dark-surface-container-high` |
| 卡片描边 | `border-light-outline-variant` | `dark:border-white/15` |
| 卡片阴影 | `shadow-xl` | `dark:shadow-[0_22px_50px_rgba(0,0,0,0.9),0_0_0_1px_rgba(255,255,255,0.08)]` |
| 标题文字 | `text-light-on-surface` | `dark:text-dark-on-surface` |
| 说明文字 | `text-light-on-surface-variant` | `dark:text-dark-on-surface-variant` |
| 取消按钮 | `border-light-on-surface/20 bg-transparent` | `dark:border-dark-on-surface/20 bg-transparent` |
| 确认按钮 | `bg-light-primary text-light-on-primary` | `dark:bg-dark-primary text-dark-on-primary` |

---

## 4. 交互状态、无障碍与动效

- **无障碍属性**：卡片需带 `role="dialog"`、`aria-modal="true"` 与 `aria-labelledby`；关闭按钮需带 `aria-label`。
- **键盘导航**：打开后焦点自动落入弹窗；`Esc` 触发关闭/取消；`Tab` 焦点锁定在弹窗内部。
- **动效**：遵循 `docs/MOTION.md`，入场/退场使用 `240ms cubic-bezier(0.32, 0.72, 0, 1)`，按钮悬停使用 `140ms linear`，尊重 `prefers-reduced-motion: reduce`。

---

## 5. 约束与反模式

- **禁止底部按钮分层**：不要在操作按钮上方添加 `border-t` 分割线或更换底栏背景色。
- **禁止大号按钮**：弹窗内操作按钮统一保持紧凑高度（`h-7` / `28px`），确保视觉重心留在标题与说明文案上。
