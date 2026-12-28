# 2026-11-13 Selection highlight loses a whole middle block on bottom-up drag

- **Severity**: user-facing
- **Commits**: working tree

## What happened
In the Flutter GUI ticket conversation, dragging a text selection bottom-up over an agent reply left an unhighlighted hole: the `## 技术栈` heading and its paragraph showed no selection highlight while the blocks above and below were highlighted. Screenshot provided by the user.

## Root cause
`UniformSelectionArea` hides each text leaf's own highlight and repaints `Selectable.value.selectionRects` itself. A leaf whose `selectionRects` is empty paints nothing. Framework internals make that state reachable mid-drag: `RenderParagraph` disposes and re-registers all `_SelectableFragment`s whenever its `text` setter decides the span changed (`RenderComparison.layout`), which `gpt_markdown`'s reveal animation can trigger on every tick. A fragment that re-registers during a selection is only back-filled by `ensureChildUpdated` when its merge lands strictly inside the tracked selection index range (`MultiSelectableSelectionContainerDelegate._flushAdditions`); a merge outside the range — wrong `boundingBoxes`/`getTransformTo` at merge time — leaves the leaf with null edges and empty `selectionRects` permanently, because subsequent edge-update sweeps only visit the edge selectables, not the middle. Widget tests (mouse drags over `GptMarkdown` including during an active reveal) could not be made to drop the events deterministically, so the fix targets the invariant rather than the exact racy merge: a leaf strictly inside the selected span is fully selected by construction.

## Fix
`UniformSelectionPainter.paint` now resolves the enclosing `SelectionContainerDelegate`'s selection span (the global y positions of the two edge baselines) and passes it to the new `healedSelectionRects`: when a leaf reports empty `selectionRects` but its `boundingBoxes` lie strictly inside the span, its bounding boxes (already `.max`-height) are painted. `UniformSelectionRegistrar` gained a `parent` getter. Regression tests in `clients/gui/test/widget_test.dart` (`healedSelectionRects` group) cover: reported rects pass through, no span → empty, inside → healed, edge-touching → not healed.

## Related paths checked
- Forward/top-down and bottom-up drags both produce correct geometry on every registered leaf in widget tests; the hole needs the mid-selection re-registration merge to land outside the index range, which the tests could not reproduce — the heal is order-independent, so it covers both directions.
- Edge selectables that contain a selection edge point are intentionally not healed (their bounds are not strictly inside the span, and partial coverage cannot be reconstructed) — they always receive the edge events by construction.
- `boundingBoxes`/`selectionRects` may still be stale for one frame after a relayout with unchanged endpoints; documented limitation on `UniformSelectionRegistrar`, unchanged.

## Rules adopted
- When repainting framework selection geometry yourself, never treat a leaf's `selectionRects` as authoritative for coverage: heal leaves strictly inside the enclosing region's selected span from their `boundingBoxes` (`clients/gui`, `UniformSelectionArea`).
