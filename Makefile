EMACS ?= emacs
SRC   := ann.el
TESTS := test/ann-tests.el

## Everything needed to load the package and the suite into a batch Emacs.
ERT_LOAD := -L . -L test -l ert $(foreach t,$(TESTS),-l $(t))

.PHONY: all compile test lint clean

all: compile lint test

## Byte-compile with warnings promoted to errors.
compile:
	$(EMACS) -Q --batch \
	  --eval '(setq byte-compile-error-on-warn t)' \
	  -L . -f batch-byte-compile $(SRC)

## Run the ERT suite in batch mode.
test:
	$(EMACS) -Q --batch $(ERT_LOAD) -f ert-run-tests-batch-and-exit

## Run checkdoc over the sources, failing the build on any diagnostic.
## `checkdoc-file' only prints and never signals, so we count every error it
## reports (via `checkdoc-create-error', the one chokepoint) and exit non-zero.
lint:
	$(EMACS) -Q --batch -L . --eval '(progn (require (quote checkdoc)) (defvar ann-lint-errors 0) (advice-add (quote checkdoc-create-error) :before (lambda (&rest _) (setq ann-lint-errors (1+ ann-lint-errors)))) (dolist (f (list $(foreach s,$(SRC),"$(s)"))) (checkdoc-file f)) (kill-emacs (if (> ann-lint-errors 0) 1 0)))'

clean:
	rm -f *.elc test/*.elc
