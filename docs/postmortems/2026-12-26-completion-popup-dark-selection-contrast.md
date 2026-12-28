# 2026-12-26 Completion popup dark-mode selection contrast vanished

- **Severity**: user-facing
- **Commits**: (uncommitted working tree fix)

## What happened
In dark mode, opening the autocomplete dropdown on `StructuredSearchBar` (e.g. typing `s` in the Tasks search field) showed the selected row (`状态 status:`) blended almost invisibly into the popup background, making keyboard selection (`↑`/`↓`) difficult to see.

## Root cause
`AppVisualTokens.dark` defines:
- `elevated`: `Color(0xFF2F2F2F)`
- `active`: `Color(0xFF2E2E2E)` (1 RGB step below `elevated`, WCAG contrast ratio `1.017`)
- `hover`: `Color(0xFF262626)` (darker than `elevated`)
- `hairline`: `Color(0xFF2E2E2E)` (1 RGB step below `elevated`)

`ComposerMentionPopup` had previously applied a local workaround (`Color.lerp(tokens.elevated, tokens.textPrimary, 0.07)!` + `tokens.borderFocus` border) guarded by `clients/gui/test/composer_mentions_test.dart`, while the newly extracted `StructuredSearchBar` reused raw `tokens.active`, `tokens.hover`, and `tokens.hairline` directly on `tokens.elevated`. Existing widget tests checked behavior and keys rather than dark-mode fill contrast.

## Fix
- Extracted shared autocomplete popup primitives into `clients/gui/lib/core/widgets/completion_popup.dart`:
  - `CompletionPopupColors` derives dark `selectedFill` (`elevated` → `textPrimary` 7%), `hoverFill` (4%), and `divider` (`borderSubtle`), while keeping light mode on `active`/`hover`/`hairline`.
  - `CompletionPopupSurface`, `CompletionPopupSectionHeader`, and `CompletionPopupRow` encapsulate popup elevation, border, dividers, hover fill, and focus-bordered selection (with a transparent unselected border to prevent 1px jitter).
- Migrated both `StructuredSearchBar` (`clients/gui/lib/core/widgets/structured_search_bar.dart`) and `ComposerMentionPopup` (`clients/gui/lib/features/shell/ui/center/composer_mentions.dart`) onto those shared widgets.
- Added regression tests in `clients/gui/test/completion_popup_test.dart` (verifying WCAG contrast >= `1.12`, focus border, hover fill, and divider distinction across both dark and light themes) alongside `clients/gui/test/composer_mentions_test.dart`.

## Related paths checked
- `clients/gui/lib/features/shell/ui/center/composer_mentions.dart` (`ComposerMentionPopup`): migrated onto `CompletionPopupSurface` + `CompletionPopupRow`.
- `clients/gui/lib/core/widgets/structured_search_bar.dart` (`StructuredSearchBar`): covers Artifacts, Tasks, Board, Plans, Memories, Skills, MCPs, and Plugins — all migrated.
- No other custom `elevated` completion popups were found in `clients/gui/lib/`.

## Rules adopted
- Any autocomplete/completion popup rendered on `AppVisualTokens.elevated` must use `CompletionPopupSurface` / `CompletionPopupRow` (`core/widgets/completion_popup.dart`) instead of raw `tokens.active`/`hover`/`hairline`, because dark `active`/`hairline` (`#2E2E2E`) differ by only 1/255 from `elevated` (`#2F2F2F`).
