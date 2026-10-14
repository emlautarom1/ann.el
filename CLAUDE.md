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
- **Every operation is a plain function.** Create, edit, delete, refresh and query all work from Elisp without the UI; commands are thin wrappers over them.
- **An annotation is about its snapshot.** It is `current` while its region holds the snapshot and `outdated` otherwise; the status is computed, never stored. Markers follow edits, so an edit to its text leaves it where it is, outdated, and never deletes it; nothing re-anchors an edited buffer. In a rebuilt buffer it goes where `ann-refresh` finds its snapshot, which can be an identical text elsewhere.
- **Only `ann-refresh` searches,** when a provider says a buffer was rebuilt. An annotation whose region no longer holds its snapshot is found again by its exact snapshot at the same column; of several matches, the one with the most of the region's `ann-context-lines` neighboring lines on each side unchanged wins, then the one nearest where it was last found (`docs/architecture.md`, "Rebuilt buffers").
- **Providers describe.** Anything specific to some buffers (Magit, `diff-mode`) is a provider: methods on the `ann-anchor-*` generics, specialized on the major mode and kept in that integration's file. They describe the buffer's annotatable regions, locations and language, and call `ann-refresh` after rebuilding a buffer.

## Workflow

- **Test-first.** Add or extend ERT tests in `test/` before or alongside each feature; `ann-<x>.el` is tested by `test/ann-<x>-tests.el`.
- **Verify with `make`:** `make compile` (warnings are errors), `make lint` (checkdoc) and `make test` must stay green. An integration is built and tested only when the package it integrates is installed with package.el. They run automatically through the `Stop` hook (`scripts/compile-and-test.sh`); every edited `.el` file is reindented by the `PostToolUse` hook (`scripts/format-and-clean.sh`).
- Keep `docs/` current whenever behavior changes.
