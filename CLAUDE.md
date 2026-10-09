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
- **An annotation is about its snapshot.** It is `current` while its region holds the snapshot and `outdated` otherwise; the status is computed, never stored, and an edit to its text never moves or deletes it. Markers follow edits; nothing re-anchors an edited buffer.
- **Only `ann-refresh` searches.** A rebuilt buffer's annotations are found again by their exact snapshot, nearest where they were last found (`docs/architecture.md`, "Rebuilt buffers"), when a provider says the buffer was rebuilt.
- **Providers describe.** Anything specific to some buffers (Magit, `diff-mode`) is a provider: methods on the `ann-anchor-*` generics, specialized on the major mode and kept in that integration's file. They describe the buffer's annotatable regions, locations and language, and call `ann-refresh` after rebuilding a buffer.

## Workflow

- **Test-first.** Add or extend ERT tests in `test/` before or alongside each feature; `ann-<x>.el` is tested by `test/ann-<x>-tests.el`.
- **Verify with `make`:** `make compile` (warnings are errors), `make lint` (checkdoc) and `make test` must stay green. An integration is built and tested only when the package it integrates is installed with package.el. They run automatically through the `Stop` hook (`scripts/compile-and-test.sh`); every edited `.el` file is reindented by the `PostToolUse` hook (`scripts/format-and-clean.sh`).
- Keep `docs/` current whenever behavior changes.
