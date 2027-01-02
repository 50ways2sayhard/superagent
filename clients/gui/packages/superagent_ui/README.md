# superagent_ui

SuperAgent 统一设计规范（[`../../DESIGN.md`](../../DESIGN.md)）与全部 18 份组件设计文档（[`docs/components/`](docs/components/)）的纯 `package:flutter/widgets.dart` 实现（零 `material.dart` / `cupertino.dart` 依赖，图标基于 `lucide_icons_flutter`）。

## 目录结构

- `lib/src/theme/`：`SaTokens`（Light / Dark 与半透明语义着色）、`SaTypography`（`PingFang SC` + `JetBrains Mono`、`even` 行高分布、显式字重令牌）、`SaMotion`（`easePanel` / `easeOutCubic` / `t = 0.5` 交叠与 `150ms linear` 减弱动态效果）、`SaTheme`（基于 `InheritedTheme`，可直接嵌入 `WidgetsApp`、`FTheme`、`CupertinoApp` 或 `MaterialApp`）。
- `lib/src/atoms/`：`SaIcon`（基于 `lucide_icons_flutter` 的纯线性图标）、`SaAvatar`（角色头像）、`SaStatusDot`、`SaBadge`、`SaQuietTag`、`SaInlineCode`、`SaChip`（上下文芯片）、`SaKeycap` / `SaKeycapCombo`（快捷键键帽）、`SaDivider`（发丝线分割线）、`SaCopyButton` / `SaCommandChip`（复制按钮与命令芯片）、`SaSpinner` / `SaProgress`（加载与进度）。
- `lib/src/base/`：`SaButton`、`SaIconButton`、`SaTextField`（基于 `EditableText`）、`SaCard`、`SaCallout`、`SaCheckbox`（三态复选框）、`SaSwitch`（胶囊开关）、`SaListGroup` / `SaListTile`（分组列表行）、`SaTooltip`（四向气泡提示）。
- `lib/src/composites/`：`SaDispatchStrip`、`SaDecisionGate`、`SaToolDisclosure`（别名 `SaDisclosure`）、`SaSegmentedTabs`、`SaArtifactList`、`SaComposer`、`SaAutocomplete`（自动上下弹出）、`SaSelect`、`SaPopover` / `SaMenu`、`SaDialog`（`showSaDialog`）、`SaToast`（`SaToastController` / `SaToastHost`，最多堆叠 3 条）、`SaEmptyState` / `SaErrorState`（极简空状态与错误占位）、`SaSidebarShell`。
- `example/`：纯 `WidgetsApp` 可交互预览与验收 Demo（支持明暗切换、减弱动态效果、侧栏 `580ms` 折叠与全部控件状态测试）。

## 验证命令

```bash
# 在 clients/gui/packages/superagent_ui 目录下
flutter pub get
dart format --output=none --set-exit-if-changed lib test example/lib
flutter analyze
flutter test

# 预览验收 Demo
cd example
flutter pub get
flutter run -d macos   # 或 -d chrome
```
