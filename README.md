# ann.el

Annotate regions of any Emacs buffer (source files, diffs, Magit buffers), list the annotations in one place, and export them as text or through an Elisp API.

Early stage. Requires Emacs 30 or later.

## Usage

Install it with `M-x package-vc-install RET https://github.com/emlautarom1/ann.el`, then bind its commands to a prefix key:

```elisp
(keymap-global-set "C-c a" 'ann-command-map)
```

`C-c a a` annotates the region or the current line, `C-c a l` lists every annotation, and `C-c a w` copies them as Markdown. The integrations with `diff-mode`, Magit and claude-code.el load with the packages they integrate.

## Development

Run `make compile`, `make lint` and `make test`. An integration is built and tested only when the package it integrates is installed with package.el.
