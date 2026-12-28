# 2026-12-07 Markdown code selection rows overlap

- **Severity**: user-facing
- **Commits**: working tree

## What happened
In the Flutter GUI conversation view, selecting multiple lines inside a Markdown fenced code block showed adjacent highlight rectangles overlapping. The user screenshot showed a tree-shaped shell snippet whose selected rows visibly collided instead of forming cleanly separated line highlights.

## Root cause
`MarkdownMessageBody` builds a markdown-scoped `material_ui` theme through Forui's `toApproximateMaterialTheme()`. That conversion deliberately forces every `TextTheme` style — including `bodyMedium` — to `height: 1` because some Material widgets overflow otherwise. `gpt_markdown`'s `CodeField` then builds its code `TextStyle` with font family, size, and color but no explicit `height`, so fenced code inherits the `bodyMedium` line height of `1.0`. At the configured 13px code size the line pitch was exactly 13px. Real macOS font fallback glyphs used by CJK text and box-drawing/tree characters can have tight selection boxes taller than that pitch; because selectable geometry uses tight boxes, adjacent rows then overlap when `UniformSelectionArea` repaints them. Existing Markdown tests checked that blocks rendered without exceptions but never measured line pitch or selection geometry.

## Fix
The markdown-scoped `material_ui` theme now overrides only `bodyMedium` to `height: 1.55`, restoring readable line pitch for fenced code while leaving the rest of the markdown style sheet unchanged. In the regression geometry test the code-line pitch moves from 13px to about 20.15px while tight glyph boxes remain about 13px high in the test font, so adjacent selection rows no longer overlap.

Regression test: `clients/gui/test/shell_helpers_test.dart` — `MarkdownMessageBody code block lines use readable non-overlapping line spacing` renders a three-line fenced block, requires each line pitch to be at least 18px, and asserts adjacent tight selection boxes do not overlap.

## Related paths checked
- The Markdown light/dark theme adaptation and rich-block rendering tests still pass.
- `UniformSelectionArea` selection/quote/copy behavior is unchanged; this was a source line-layout defect, not a painter composition defect.
- Inline code chips use a separate `InlineCodeStyle` path and are not affected.

## Rules adopted
- Selectable fenced code must not inherit a `height: 1` compatibility text theme: set and geometry-test an explicit readable line height for markdown code blocks (`clients/gui`).
