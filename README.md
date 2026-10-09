# ann.el

Annotate regions of any Emacs buffer — source files, Magit diffs, help buffers — list the annotations in one place, and export them as text or through an Elisp API.

> Status: early. Targets **Emacs 30+**.

## Usage

```elisp
(require 'ann)
(keymap-global-set "C-c a" 'ann-command-map)
(require 'ann-diff)            ; diff-mode and *vc-diff*
(require 'ann-magit)           ; Magit's status, diff and revision buffers
```

`C-c a a` annotates the region or the current line, `C-c a l` lists every annotation, and `C-c a w` copies them as Markdown.

## Documentation

- [`docs/architecture.md`](docs/architecture.md) — the design of the core.
- [`docs/integrations.md`](docs/integrations.md) — the integrations with other packages.
- [`docs/references.md`](docs/references.md) — the prior art it draws on.

## Development

```sh
make compile   # byte-compile with warnings as errors
make lint      # checkdoc
make test      # run the ERT suite
```

An integration is built and tested only when the package it integrates is installed with package.el.
