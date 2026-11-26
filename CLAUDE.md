# ann.el

Annotations on regions of any Emacs buffer, listed in one place and exported as text or through an Elisp API. `DESIGN.md` holds the concepts, the architecture and the design decisions; changes follow it.

## Code

- **Keep it simple.** When a behavior needs a long explanation, simplify the behavior.
- **Emacs 30+ only.** No compatibility shims, feature detection or obsolete aliases. The local Emacs is 31.1, so check that what you use exists in 30.1.
- **Use what Emacs already has.** Built-in functions, Emacs hooks, modes, faces and the conventions of built-in packages (outline, diff-mode, occur, xref) come before a design of our own; check how they solve the problem first, and adopt one only for what it actually provides.
- **State lives in memory and changes through Emacs hooks.** Don't add timers, polling, caches, advice, or files of our own (temp or marker files). If only such a design is accurate, present it to the user and ask for confirmation first.
- **No new concepts.** Reuse an existing identifier, option, term or mechanism before adding one.
- **Design for the expected case.** Ask before handling an unusual edge case.
- **Keep the UI quiet:** show each fact once, and style it with existing faces rather than new colors.
- An integration lives in `ann-<package>.el`, tested by `test/ann-<package>-tests.el`.

## Tests

- Test core behavior a user would notice breaking, not faces, layout, keymaps, loading or configuration defaults.
- Drive the public API and the providers and assert single facts, never private state, call counts or stubbed private helpers.
- Cover a use case that spans several features with one scenario or integration test rather than many unit tests. Extend existing tests and reuse the test helpers before writing new ones.

## Docs

- `DESIGN.md` stays high-level: concepts, decisions and trade-offs, with no internal symbols, key bindings or measured Emacs behavior.
- Docstrings and comments say only what the code does not. A comment explains a non-obvious why; when in doubt, leave it out.
- No cross-references between documents. Update docs in the same change that makes them stale.

## Git

- Commit on the current branch; never create one unless asked.
- One commit per logical change. Land review fixes as fixups or commits of their own, never as one "review fixes" commit.
- From a review, fix immediate issues directly; bring only major changes, such as to the architecture, the UX or the scope, to the user.
