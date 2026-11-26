# ann.el — project conventions

Annotations on regions of any Emacs buffer, listed in one place and exported as text or through an Elisp API. `DESIGN.md` holds the concepts, the architecture and the design decisions; changes follow it.

## Hard rules

- **Target Emacs 30+ only.** No backwards-compatibility code: no `defalias`/`fset` shims, no feature-detection fallbacks, no obsolete aliases.
- **No "history" comments.** Never describe how code "used to" work or what it "replaces" — Git holds the history.
- **The core has no dependencies and knows no consumer.** `ann.el` uses only what ships with Emacs. An integration with another package lives in its own `ann-<package>.el`, which requires that package and `ann` and loads itself through an autoload cookie; the core never requires or names it.
- **Naming:** `ann-` for public symbols, `ann--` for internals.

## Workflow

- **Test-first.** Add or extend ERT tests in `test/` before or alongside each feature; `ann-<x>.el` is tested by `test/ann-<x>-tests.el`.
- **Verify with `make`:** `make compile` (warnings are errors), `make lint` (checkdoc) and `make test` must stay green. An integration is built and tested only when the package it integrates is installed with package.el. They run automatically through the `Stop` hook (`scripts/compile-and-test.sh`); every edited `.el` file is reindented by the `PostToolUse` hook (`scripts/format-and-clean.sh`).

## Docs

- `DESIGN.md` stays high-level: concepts, decisions and trade-offs, with no internal symbols, key bindings or measured Emacs behavior.
- Docstrings and comments say only what the code does not. A comment explains a non-obvious why; when in doubt, leave it out.
- No cross-references between documents. Update docs in the same change that makes them stale.
