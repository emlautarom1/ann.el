# ann.el — project conventions

Annotations on regions of any Emacs buffer, listed in one place and exported as text or through an Elisp API. Read `docs/architecture.md` for the design of the core, `docs/integrations.md` for the integrations and `docs/references.md` for the prior art.

## Hard rules

- **Target Emacs 30+ only.** No backwards-compatibility code: no `defalias`/`fset` shims, no feature-detection fallbacks, no obsolete aliases.
- **No "history" comments.** Never describe how code "used to" work or what it "replaces" — Git holds the history.
- **The core has no dependencies and knows no consumer.** `ann.el` uses only what ships with Emacs. An integration with another package lives in its own `ann-<package>.el`, which requires that package and `ann`; the core never requires or names it.
- **No persistence.** Annotations live as long as their buffer; the export can be written to a file, but nothing is ever read back.
- **Naming:** `ann-` for public symbols, `ann--` for internals.

## Architecture

- **The registry is the source of truth.** Overlays in annotated buffers and the `*Annotations*` buffer are views rebuilt from it; no state is ever read back from a view.
- **Every operation is a plain function.** Create, edit, resolve, reopen, delete and query all work from Elisp without the UI; commands are thin wrappers over them.
- **One matcher, behind one function.** A region is found again by GNU patch's hunk search over a W3C-style selector (`docs/architecture.md`, "Finding a region again"). Only that internal function, `ann--locate`, searches; selectors hold only text and line numbers, so the matcher can be replaced without touching anything else.
- **Providers describe, never search.** Anything specific to some buffers (Magit, `diff-mode`) is a provider: methods on the `ann-anchor-*` generics, specialized on the major mode and kept in that integration's file. They describe the buffer's segments, scope ranks, annotatable regions, locations and language; the core does the capturing and the finding.

## Workflow

- **Test-first.** Add or extend ERT tests in `test/` before or alongside each feature; `ann-<x>.el` is tested by `test/ann-<x>-tests.el`.
- **Verify with `make`:** `make compile` (warnings are errors), `make lint` (checkdoc) and `make test` must stay green. An integration is built and tested only when the package it integrates is installed with package.el. They run automatically through the `Stop` hook (`scripts/compile-and-test.sh`); every edited `.el` file is reindented by the `PostToolUse` hook (`scripts/format-and-clean.sh`).
- Keep `docs/` current whenever behavior changes.
