# 2026-12-03 Context window denominator guessed from model name

- **Severity**: user-facing
- **Commits**: pending user confirmation

## What happened
The GUI's main-session Token water card showed `27.9k / 128.0k` (21.8%) for `deepseek-v4-flash`, even though the local pi model catalog declared `contextWindow: 1048576` for that model. With the declared window, the same estimate is only about 2.7%.

## Root cause
`loadPiModels()` read the declared `contextWindow` into the runtime pi-ai model objects, but discarded it when building the smaller `ModelCatalog` consumed by the Hub and clients. Separately, `/api/v1/context` calculated the displayed denominator with `contextWindowForModel(modelId)`: a hard-coded name heuristic (`gemini` → 1M, Claude/GPT/Codex → 200k, everything else → 128k). The DeepSeek model did not match a special case, so the UI fell back to 128k.

This also meant the display disagreed with execution: pi-durable compaction uses the runtime model object's real `contextWindow`, not the inspection heuristic. Existing tests covered the presence of a `contextWindow` field, but did not pass a catalog-declared non-default window through main-session and ticket-role inspection.

## Fix
- `ModelCatalog` entries now carry optional `contextWindow`, and `loadPiModels()` populates the same effective value used in the runtime model object (declared value or the conservative 128k default).
- `Hub.inspectContext()` resolves the denominator through `modelContextWindow()` for both the main session and a ticket's Role session. The model-name heuristic was removed; missing/unknown catalog metadata falls back to 128k.
- `/api/v1/models` exposes the catalog metadata, and the GUI `ModelCatalogEntryView` parses it.
- Regression coverage: `test/hub/context-inspect.test.ts` failed before the fix with actual `128000` vs expected `1048576` and now passes for both main-session and ticket-role paths; `test/spike/models.test.ts` covers catalog loading, `test/hub/client-api.test.ts` covers API exposure, and `clients/gui/test/shell_helpers_test.dart` covers GUI parsing.

## Related paths checked
- Main-session inspection and ticket Role inspection both used the same defective helper and both are fixed.
- pi-durable compaction already reads `resolved.contextWindow` from the runtime model object; no compaction behavior was changed.
- Unknown models and catalogs without metadata intentionally remain at the conservative 128k fallback instead of guessing from names.

## Rules adopted
- Client-facing runtime capacity or limit metadata must come from the same model catalog used to construct runtime model objects, never from model-name heuristics; absent metadata falls back conservatively.
