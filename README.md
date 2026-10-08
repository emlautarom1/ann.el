# ann.el

Annotate regions of any Emacs buffer — source files, Magit diffs, help buffers — list the annotations in one place, and export them as text or through an Elisp API.

> Status: design. Nothing usable yet. Targets **Emacs 30+**.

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
