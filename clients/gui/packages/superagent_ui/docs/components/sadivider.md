# SaDivider — 分割线规范

> 所属家族：通用原子控件（Utility Atoms）  
> 交互展板：`html/AtomicBusinessControlsBatch5Specimen.html`（`02 · SaDivider`）

---

## 1. 定位与适用场景

用于在面板、菜单、时间线和行内元数据之间建立轻量视觉分隔，严格使用 `1px` hairline 线宽。

---

## 2. 变体与结构

1. **Horizontal（水平分割线）**：`h-px w-full`。
2. **Labeled（带标签分割线）**：两侧 `h-px flex-1` 夹中间 `font-mono text-[11px]` 时间戳或分组标签（如 `今日 14:20`）。
3. **Vertical（行内垂直分割线）**：`w-px h-3.5`，用于顶部状态栏或面包屑元数据分隔。

---

## 3. 语义 Token（Light / Dark）

- 线条颜色统一使用：`bg-light-outline-variant dark:bg-dark-outline-variant`。
- 必须带 `role="separator"`（垂直形态增加 `aria-orientation="vertical"`）。
