#!/usr/bin/env bash
# Format Emacs Lisp: strip trailing whitespace and reindent.
#
# Plain mode: formats all tracked and untracked (not ignored) *.el files.
# --hook mode: Claude Code `PostToolUse` hook; reads the tool JSON on stdin and
# formats only the edited file, and only when it is an *.el file.
set -uo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.." || exit 1

hook=0
[[ "${1:-}" == "--hook" ]] && hook=1

emacs_bin="${EMACS:-emacs}"

files=()
if [[ $hook -eq 1 ]]; then
  # Read tool_input.file_path with a real JSON parser; the payload travels via
  # an env var so it is never interpolated into the Elisp.
  json=$(cat)
  f=$(ANN_HOOK_JSON="$json" "$emacs_bin" -Q --batch --eval '
    (let* ((o (ignore-errors
                (json-parse-string (getenv "ANN_HOOK_JSON")
                                   :object-type (quote hash-table))))
           (ti (and o (gethash "tool_input" o)))
           (fp (and ti (gethash "file_path" ti))))
      (when (stringp fp) (princ fp)))' 2>/dev/null)
  [[ -n "$f" ]] && files+=("$f")
else
  while IFS= read -r f; do files+=("$f"); done \
    < <(git ls-files --cached --others --exclude-standard '*.el')
fi
for f in "${files[@]}"; do
  [[ "$f" =~ ^[A-Za-z0-9._/-]+\.el$ ]] || continue
  [[ -f "$f" ]] || continue
  # The filename reaches Emacs as data through the environment, never spliced
  # into the `--eval' form.
  #
  # The package and its tests are loaded first because `indent-region' honours
  # a macro's `declare (indent N)' spec only while that macro is defined.  Each
  # load is optional, so a file that is mid-edit and unparsable, or whose
  # integrated package is not installed, still gets formatted.
  ANN_FMT_FILE="$f" "$emacs_bin" -Q --batch -L . -L test \
    --eval '(dolist (file (append (file-expand-wildcards "ann*.el")
                                  (file-expand-wildcards "test/*-tests.el")))
              (ignore-errors (require (intern (file-name-base file)) nil t)))' \
    --eval '(with-current-buffer (find-file-noselect (getenv "ANN_FMT_FILE"))
              (setq-local indent-tabs-mode nil)
              (delete-trailing-whitespace)
              ;; indent-region rewrites a line only when its column changes,
              ;; so a tab already at the right column would survive it.
              (untabify (point-min) (point-max))
              (indent-region (point-min) (point-max))
              (when (buffer-modified-p) (save-buffer)))' 2>/dev/null
done
exit 0
