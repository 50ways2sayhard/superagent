# 2026-12-21 macOS Release SIGSEGV on fullscreen/zoom (Dart 3.13.7 AOT LICM null dereference)

- **Severity**: user-facing
- **Commits**: (uncommitted working tree)

## What happened
Launching the macOS Release build (`SuperAgent.app`, Flutter `3.47.9` / Dart `3.13.7`) and zooming/fullscreening the window (`MainFlutterWindow.swift:154` `window.performZoom(nil)`) immediately crashed with `EXC_BAD_ACCESS / SIGSEGV`:

```text
Exception Type:    EXC_BAD_ACCESS (SIGSEGV)
Exception Subtype: KERN_INVALID_ADDRESS at 0x000000000001f1cb
Triggered by Thread: 0, Dispatch Queue: com.apple.main-thread
0   App  0x11e30bed0 kDartSnapshotText + 8912592
...
258 SuperAgent 0x102c6b6f0 closure #5 in MainFlutterWindow.awakeFromNib() + 604 (MainFlutterWindow.swift:154)
```

Before zooming, the window width was `< 1024px` (`WindowSizeClass.medium`), so `RightDockPane` / `RightInspectorPane` was not mounted inline. Crossing `>= 1024px` (`WindowSizeClass.expanded`) mounted `_RightInspectorPaneState.build` with `selected == null` (Workspace Overview mode), crashing immediately.

## Root cause
Symbolicating `App.framework` (UUID `A3B5D28F-E3B7-C7BB-8DE7-3F30A79FEE8B`) with `App.framework.dSYM` in `lldb` placed the faulting PC `0x11e30bed0` (offset `0x883ed0`) inside `_RightInspectorPaneState.build` at `clients/gui/lib/features/tickets/ui/inspector/right_inspector_pane.dart:584`:

```dart
for (final tab in visibleTabs)
  Padding(
    ...
    showLiveDot:
        selected != null &&
        tab == InspectorTab.execution &&
        selected.phase.isWorking,
```

Dart `3.13.7`'s AOT LICM optimizer hoisted both `final`-field loads (`selected.phase` at `[x2, #0x4f]` and `phase.raw` at `[x4, #0x17]`) into the `for (final tab in visibleTabs)` loop preheader **ahead of** the `selected != null` check (`cmp x6, x22; b.eq`):

```asm
App[0x883ec0] <+3504>: ldur   x2, [x29, #-0x20]     ; x2 = selected (0x11b808081 = Dart null)
App[0x883ecc] <+3516>: ldur   x4, [x2, #0x4f]       ; UNGUARDED hoisted load of selected.phase -> 0x1f1b4
App[0x883ed0] <+3520>: ldur   x5, [x4, #0x17]       ; CRASH! far = 0x1f1cb (SIGSEGV)
App[0x883ed4] <+3524>: stur   x5, [x29, #-0xd8]
App[0x883ed8] <+3528>: mov    x7, #0x0              ; loop index starts AFTER the hoisted loads
```

Register state matched the disassembly exactly: `x2 = 0x11b808081` (Dart `null`), `x4 = 0x1f1b4`, `far = 0x1f1cb`.

Existing tests did not catch this because `flutter test` runs on Dart JIT rather than Release AOT, so the unsafe AOT LICM hoist never executed during unit or widget tests.

## Fix
1. Hoisted `final showExecutionLiveDot = selected != null && selected.phase.isWorking;` before the `for (final tab in visibleTabs)` loop in [`right_inspector_pane.dart`](../../clients/gui/lib/features/tickets/ui/inspector/right_inspector_pane.dart), and replaced the loop-body condition with `showExecutionLiveDot && tab == InspectorTab.execution`.
2. Fixed the sibling miscompiled site in [`plan_steps_graph.dart`](../../clients/gui/lib/features/plans/ui/plan_steps_graph.dart) by hoisting `final hasActiveStep = activeStep != null;` and `final activeDependsOn = activeStep?.dependsOn ?? const <String>[];` before `buildGraphStack`'s `for (final entry in nodeRects.entries)` loop.
3. Added a static guard test in [`architecture_test.dart`](../../clients/gui/test/architecture_test.dart) (`loops never guard an invariant nullable variable with != null before a chained/delayed field dereference (Dart 3.13.7 AOT LICM guard)`). Verified red before the fix (flagged exactly `plan_steps_graph.dart:265` and `right_inspector_pane.dart:584`) and green after.
4. Added a resize widget regression test in [`widget_test.dart`](../../clients/gui/test/widget_test.dart) verifying the shell resizes cleanly from `900x760` (`medium`) to `1440x900` (`expanded`) with `rightInspectorOpen = true` and `selected == null`.
5. Rebuilt `SuperAgent.app` in Release mode (new arm64 UUID `DA552073-4F19-CE6D-8B3E-860B13910A17`) and verified via `lldb` disassembly:
   - `_RightInspectorPaneState.build` (`0x88393c..0x883974`) checks `cmp x5, x22; b.eq 0x883964` **before** loading `[x5, #0x4f]` and `[x1, #0x17]`; the `visibleTabs` loop preheader (`0x883f40..0x883f80`) contains zero loads from `selected` and only tests the hoisted boolean (`ldur x4, [x29, #-0xc0]; tbnz w4, #0x4`).
   - `_PlanStepsGraphViewState.build` (`0x842a24..0x842a44`) checks `cmp x0, x22; b.ne 0x842a34` **before** loading `[x0, #0x37]`, falling back to `const <String>[]`; `buildGraphStack`'s loop preheader (`0x844d10..0x844d50`) reads the hoisted non-nullable `activeDependsOn` list directly.

## Related paths checked
Scanned all `for` / `while` loops under `clients/gui/lib/` for loop-invariant nullable dereferences guarded by `!= null &&`. Only one sibling miscompiled site was found and fixed:
- `clients/gui/lib/features/plans/ui/plan_steps_graph.dart:265` (`_PlanStepsGraphViewState.build.buildGraphStack`): pre-fix disassembly showed an unguarded preheader load `ldur x6, [x5, #0x37]; stur x6, [x29, #-0x18]` ahead of `activeStep != null`.

All other matches (`governance_models.dart:749`, `inline_question_card.dart:493`, `plans_bloc.dart:123`, `attention_summary.dart:325/339`, `execution_log_dialog.dart:210`, `left_sidebar_pane.dart:965`) were direct single-hop checks, property-level `!`, ternary expressions, or non-dereferencing comparisons, and passed the new `architecture_test.dart` guard with zero false positives.

## Rules adopted
- Never dereference a loop-invariant nullable variable inside a Dart `for` loop behind `x != null && ...` (especially with an intermediate condition or chained field read); hoist it to non-nullable locals before the loop so Dart 3.13.7 AOT LICM cannot speculatively dereference `null` in Release builds (guarded by `architecture_test.dart` and verified in Release AOT disassembly).
