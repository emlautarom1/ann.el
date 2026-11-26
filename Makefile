EMACS ?= emacs

## The packages installed with package.el, which the integrations need.
INIT := --eval '(package-initialize)'

## An integration is built only when the package it integrates is installed.
INTEGRATIONS := $(shell $(EMACS) -Q --batch $(INIT) --eval '(pcase-dolist (`(,package . ,file) (quote (("magit" . "ann-magit.el") ("claude-code" . "ann-claude-code.el")))) (when (locate-library package) (princ (concat file " "))))' 2>/dev/null)

SRC   := ann.el ann-diff.el $(INTEGRATIONS)
TESTS := $(patsubst %.el,test/%-tests.el,$(SRC))

## Everything needed to load the package and the suite into a batch Emacs.
## A source edited since `make compile' outranks its stale .elc.
ERT_LOAD := $(INIT) --eval '(setq load-prefer-newer t)' \
	    -L . -L test -l ert $(foreach t,$(TESTS),-l $(t))

.PHONY: all compile test lint clean

all: compile lint test

## Byte-compile with warnings promoted to errors.
compile:
	$(EMACS) -Q --batch $(INIT) \
	  --eval '(setq byte-compile-error-on-warn t)' \
	  -L . -f batch-byte-compile $(SRC)

## Run the ERT suite in batch mode.
test:
	$(EMACS) -Q --batch $(ERT_LOAD) -f ert-run-tests-batch-and-exit

## Run checkdoc over the sources, failing the build on any diagnostic.
## `checkdoc-file' only prints and never signals, so we count every error it
## reports (via `checkdoc-create-error', the one chokepoint) and exit non-zero.
## The experimental verb check, off by default from Emacs 31, is off on every
## version.
lint:
	$(EMACS) -Q --batch -L . --eval '(progn (require (quote checkdoc)) (setq checkdoc-verb-check-experimental-flag nil) (defvar ann-lint-errors 0) (advice-add (quote checkdoc-create-error) :before (lambda (&rest _) (setq ann-lint-errors (1+ ann-lint-errors)))) (dolist (f (list $(foreach s,$(SRC),"$(s)"))) (checkdoc-file f)) (kill-emacs (if (> ann-lint-errors 0) 1 0)))'

clean:
	rm -f *.elc test/*.elc
