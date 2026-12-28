# 2026-12-21 Mermaid flowchart failed on HTML entity `&lt;` in pipe edge label

- **Severity**: user-facing
- **Commits**: working tree

## What happened
Rendering a flowchart containing `AR -->|节流 &lt;30s| LIGHT[reconcile + ensureStartTokens]` in the GUI Markdown viewer failed with:

> `Mermaid 语法暂无法渲染：MermaidParseException at line 15: unterminated "|" label in "AR -->|节流 &lt"`

The exact same diagram rendered cleanly in Mermaid's official preview page.

## Root cause
In `mermaid_core` `0.8.0` (`lib/src/diagrams/flowchart/flow_parser.dart`), `_splitStatements` splits flowchart statements at `;` whenever `depth == 0` and `!inQuote`. It tracks `[...]`, `(...)`, `{...}` and `"..."`, but does **not** track `|...|` edge labels, and its `_endsEntityCode` guard only recognizes Mermaid `#name;` / `#digits;` entity codes (starting with `#`), not HTML character references (`&lt;`, `&gt;`, `&amp;`, `&#60;`, `&#x3c;`, etc. starting with `&`). Because `decodeLabelEntities` already decodes both `#...;` and `&...;`, valid official Mermaid syntax containing HTML entities or literal `;` at top level failed before reaching label decoding. Initial Mermaid widget tests only covered plain text labels and never exercised HTML entities or semicolons in flowchart labels.

## Fix
Added `normalizeMermaidSourceForRender(String source)` in `clients/gui/lib/core/widgets/mermaid_code_block.dart` and invoked it only when passing source into `mermaid_core.Mermaid(...).render(...)` (keeping `widget.source` untouched for the source view and copy button):
- Restricts rewriting strictly to `flowchart` / `flowchart-elk` / `graph` sources (preserving YAML frontmatter and `%%{...}%%` directives verbatim).
- Leaves non-flowchart diagrams untouched (e.g. `sequenceDiagram`, which does not decode `#lt;`).
- At `depth == 0` outside quotes/comments, converts recognized HTML character references to Mermaid `#name;` / `#codePoint;` forms (mapping common code points such as `&#60;` to `#lt;` so they stay valid even directly after `:`), and quotes (or `#59;`-escapes when quotes/backticks prevent wrapping) unquoted `|...|` edge labels that still contain bare semicolons.

Regression tests: `clients/gui/test/mermaid_code_block_test.dart` (`flowchart HTML entity and semicolon normalization` group) verifies the user's exact diagram renders `节流 <30s` while keeping `&lt;30s` in raw source view, plus hex/decimal entities, literal semicolons, `x:; y`, text-form links, asymmetric nodes, bare subgraphs, frontmatter/`%%{init}%%`/`style fill:#123;`, multi-statements, parallel `&` edges, and untouched `sequenceDiagram`.

## Related paths checked
- `stateDiagram-v2` and `classDiagram` in `mermaid_core 0.8.0` already accept `&lt;` natively.
- `sequenceDiagram` does not decode `#lt;`; skipping non-flowchart sources avoids injecting visible `#lt;` tokens.
- `style A fill:#123;`, multi-statement `A --> B; B --> C`, and parallel `A & B --> C` remain intact and are pinned by tests.
- `mermaid_core` itself is an external pub dependency (out of scope to fork/patch in-tree).

## Rules adopted
- Normalize flowchart/graph-only HTML character references and unquoted `|...|` semicolons strictly before calling `mermaid_core.Mermaid.render(...)` without mutating the original source shown or copied (`clients/gui`).
