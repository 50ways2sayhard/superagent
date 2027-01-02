# SaChip & SaDisclosure — 上下文芯片与过程折叠行规范

> 所属家族：业务原子控件（Business Atoms）  
> 交互展板：`html/AtomicBusinessControlsBatch2Specimen.html`（`02 · 过程折叠行` & `03 · 上下文芯片`）

---

## 1. 定位与适用场景

- **`SaDisclosure`（过程折叠行）**：默认收敛工具调用、思考过程、命令输出等过程噪音，仅展示状态图标 + 动作摘要 + 等宽耗时，点击后平滑展开详情。
- **`SaChip`（上下文芯片）**：用于在输入框作用域条或消息头中标识绑定的文件、计划或会话对象（如 `@plan:plansession`、`src/routes/error-map.ts`）。

---

## 2. 结构解剖与 Token

### `SaDisclosure`
- **Header Row**：`w-full px-md py-sm flex items-center justify-between gap-sm`，左侧 `chevron_right`（展开时旋转 `90deg`）+ 动作标题，右侧等宽状态/耗时（`font-mono text-mono-sm`）。
- **Collapsible Panel**：遵循 `docs/MOTION.md` 的 `240ms cubic-bezier(0.32, 0.72, 0, 1)` 展开/收起过渡；`prefers-reduced-motion: reduce` 下取消过渡。

### `SaChip`
- **Container**：`inline-flex items-center gap-xs h-6 px-2 rounded-full border`，浅色 `bg-light-surface-container border-light-outline-variant`，深色 `dark:bg-dark-surface-container-high dark:border-white/15`。
- **Text & Remove**：标签使用 `font-mono text-mono-sm`，可移除芯片右侧附带 `12px` `close` 按钮。
