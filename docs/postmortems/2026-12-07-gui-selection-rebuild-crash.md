# 2026-12-07 GUI selection crashes when fragmented markdown rebuilds

- **Severity**: user-facing
- **Commits**: working tree

## What happened
A newly rendered chat reply crashed the Flutter GUI while its text was being selected. The report was:

```text
RangeError (length): Invalid value: Not in inclusive range 0..21: 22
MultiSelectableSelectionContainerDelegate.getSelectionGeometry
...
_SelectableFragment(textInsideRange: 都不用再跨出项目边界了。)
```

The message contained inline pills/code such as `@PlanOrchestrator` and `plans/`, so its paragraph was split into multiple `_SelectableFragment`s by placeholder spans.

## Root cause
This is the release-build form of flutter/flutter#195521. When a fragmented `RenderParagraph` is rebuilt (streaming text or the markdown reveal animation), its text setter removes every fragment and synchronously registers replacement fragments. The `StaticSelectionContainerDelegate` keeps cached drag-edge positions across those removals. During the post-frame `_flushAdditions`, it calls `ensureChildUpdated` while the merged selectable list is still half-built; replaying the stale edges there corrupts `currentSelectionStartIndex` / `currentSelectionEndIndex`. Debug builds fail in `_initSelection`; release builds continue with mixed old/new indices and later read past the end of `selectables` in `getSelectionGeometry`, producing the user's `RangeError`.

Existing selection tests covered highlight geometry and copy/quote behavior, but none rebuilt a `WidgetSpan`-fragmented paragraph while a selection was active. Simple whole-widget removal tests do not reproduce this because the corruption needs the remove+re-add burst of paragraph fragments.

## Fix
The first registrar-level workaround was rejected after a real run exposed a second framework hazard: dispatching `ClearSelectionEvent` during a structural rebuild can mutate the same selectable list that `handleClearSelection` is iterating, producing `ConcurrentModificationError`. That workaround was therefore removed rather than layered with more special cases.

The shipped mitigation is simpler: `MarkdownMessageBody` uses `GptMarkdownAnimation.none`. The reveal animation is the application-controlled source of repeated fragmented-paragraph re-registration; without it, static assistant messages do not rebuild their selectable fragments under an active selection. This trades the wave reveal for selection stability and crash avoidance. Streaming-induced rewrites remain an upstream Flutter risk and must not be papered over with registrar-level synthetic events.

Regression coverage: `shell_helpers_test.dart` now pins `GptMarkdownAnimation.none`; existing selection quote/copy/highlight tests verify that stable-text selection behavior is unchanged.

## Related paths checked
- The upstream framework bug remains open as flutter/flutter#195521; the ideal fix is inside Flutter's merge/replay ordering, but the GUI cannot ship a patched framework.
- `Text.rich` can create an additional private `_SelectableTextContainerDelegate` that this registrar cannot interpose below. The crashing markdown path here uses `BidiText`/`RichText` for inline-code/mention spans, whose fragments register directly with `UniformSelectionRegistrar`, so the guard covers the reported production path.
- Bare removal cases related to flutter/flutter#196102 are a different failure mode and are not claimed as fixed here.

## Rules adopted
- Do not use reveal animations that repeatedly re-register fragmented selectable text inside selectable markdown; animation is a visual nicety, but selection stability and not crashing are userspace behavior (`clients/gui`, `MarkdownMessageBody`).
