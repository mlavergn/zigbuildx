# Docs

> Two kinds of docs site from Zig source: Zig's autodoc, and an Apple-style DocC site.

| Entry point | Result | Needs |
| --- | --- | --- |
| `Docs.includePrivate` | Zig's autodoc, private declarations included | Zig |
| `Docs.addSite` | DocC site | Apple's `docc` |
| `Docs.addServe` | Either site, served on loopback | Zig |

## DocC pipeline

```
src/*.zig → SymbolCollector → SymbolGraph → docc convert → static site
```

| File | Role |
| --- | --- |
| `symbol_collector.zig`, `symbol_target.zig` | Finds modules and declarations, resolves names |
| `symbol.zig`, `symbol_kind.zig` | One declaration, and what it is |
| `symbol_fragments.zig`, `symbol_fragment.zig`, `symbol_fragment_kind.zig` | Signatures, with linked types |
| `symbol_comment.zig` | Doc comments → DocC Markdown |
| `symbol_graph.zig` | Symbol graph JSON, front page and module pages |
| `docs_site.zig` | `docs-site` command: runs the above, then `docc` |

## Decisions and tradeoffs

| Decision | Why | Cost |
| --- | --- | --- |
| Feed `docc` a symbol graph | Apple's own pages, search and sidebar; no front end to maintain | Needs Xcode or a Swift toolchain |
| Parse with `std.zig.Ast` | Sees private and undocumented code; no compile needed | No semantic analysis: types made by generic functions may not link |
| List everything by default | Internal docs are the point | Exposes private names; use `public_only` to publish |
| Public = `pub`, in `pub` types only | Simple, visible in the source | Ignores whether the root re-exports it |
| Private shown only by a missing `pub` | No extra labels | Easy to miss; a `pub` function in a private type looks public |
| Module = directory with a `module.zig` | Matches the project layout | Other layouts are listed flat |
| One page per declaration, where it is defined | No duplicates from barrels | A re-export has no page, unless renamed |
| Skip imports, `Self`, scoped loggers, and all below `// Unit Tests` | Noise | Relies on the divider comment |
| README tagline and `## Overview` on the front page | Keeps the module list near the top | The rest of the README is left out |
| Separate `site` step | `docs` still works without `docc` | Two sites to know about |
| Fail when `docc` is missing | No silent gaps | `site` cannot build there |
| Fail when `exclude` names no directory | A typo would publish what it should hide | A removed directory must be removed there too |
| Always rerun | Zig does not track files inside a directory argument | No caching |

## DocC workarounds

- Unknown kinds are dropped silently: modules are sent as `namespace`, error sets as `enum`, each with its own label.
- Some list headings keep Apple's wording: "Type Methods", "Variables".
- `<x>` (except in a README, where it is HTML), a leading `@` and double backticks are escaped.
- The site's root page is empty: `docs-site` writes a redirect.

## Before publishing

- Set `public_only`.
- Delete `zig-out/site` and rebuild: installing never removes old pages, private ones included.
