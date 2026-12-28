# 2026-12-10 File Browser search click stayed stuck on search results

- **Severity**: user-facing
- **Commits**: (uncommitted local fix)

## What happened

In the Right Dock File Browser (`FileBrowserTab`), searching for files and clicking a search result did not open the file preview; the pane stayed on the search results list.

## Root cause

1. **Wide mode (`constraints.maxWidth >= 540`)**: `_buildPreviewPane` unconditionally returned `_buildSearchResults(theme)` whenever `!showBackButton && _searchController.text.trim().isNotEmpty`. Clicking a search hit (or a tree row, or an external `openFilePreview` jump) loaded `_preview`, but never cleared `_searchController`, so the preview pane stayed permanently overlaid by `_buildSearchResults`.
2. **Narrow mode (`constraints.maxWidth < 540`)**: `build()` checked `if (_selectedFilePath != null)` before `_buildDrillDownList`, so typing a search query while already previewing a file never showed search results. In addition, `_loadPreview` returned early when `_selectedFilePath == path && _preview?.path == path`, which would leave narrow search view stuck if a user re-selected the already-cached file.
3. **Stale async search responses**: `_onSearchChanged` had no request sequence guard, allowing late `searchFiles` responses to overwrite cleared or navigated state.

Existing tests missed this because `clients/gui/test/widget_test.dart` entered a search query in narrow mode and asserted the hit text appeared without ever tapping a search hit in either wide or narrow mode.

## Fix

- In `clients/gui/lib/features/shell/widgets/inspector/file_browser_tab.dart`:
  - Wide mode now renders `_buildSearchResults` in the left navigation pane (`210px`) when a search query is active, leaving the right `Expanded` pane dedicated to `_buildPreviewPane` at all times.
  - Narrow mode tracks `_narrowViewingSearch` so typing a query switches to search results even while previewing a file, and `_loadPreview` / `didUpdateWidget` clears `_narrowViewingSearch` before the cached-preview early return so tapping any hit (including the already-cached file) opens the preview.
  - Added `_searchSeq` to drop stale async `searchFiles` responses, highlighted the active file in search results, and added a clear (`×`) button (`shell.fileBrowser.clearSearch`) matching `right_inspector_pane.dart`.
- Regression tests added in `clients/gui/test/file_browser_regression_test.dart` (`group('file browser search', ...)`), verified failing before the fix and passing after; updated the wide-mode search step in `clients/gui/test/widget_test.dart`.

## Related paths checked

- `clients/gui/lib/features/shell/widgets/inspector/right_inspector_pane.dart`: ticket search already has a clear button and filters the list inline without blocking detail views.
- `clients/gui/lib/features/shell/widgets/center/workbench_composer.dart`: `@file:` search popup dismisses on selection.
- `src/hub/clients/fs-browse.ts` & `src/hub/clients/http.ts`: `fs/search` returns absolute `path` values accepted directly by `fs/read`; no backend defect.

## Rules adopted

- In two-pane file/list browsers (`FileBrowserTab`), search results must replace the navigation/list pane rather than overlaying the preview pane; in single-pane narrow mode, track explicit search-view state that enters on query input and exits on selection before any cached-item early return, and guard async searches with a sequence counter.
