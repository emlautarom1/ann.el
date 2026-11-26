;;; ann-diff-tests.el --- Tests for ann-diff -*- lexical-binding: t; -*-

;;; Commentary:
;; ERT suite for ann-diff.el, on diffs made by git.  Run with `make test'.

;;; Code:

(require 'ert)
(require 'ann-tests)
(require 'ann-diff)

(defconst ann-diff-test-base
  "int a() {\n  return 1;\n}\n\nint b() {\n  return 2;\n}\n"
  "The old text of the file the tests diff.")

(defconst ann-diff-test-with-c
  (concat ann-diff-test-base "\nint c() {\n  return 3;\n}\n")
  "The base text with a function added at its end.")

(defun ann-diff-test-diff (old new)
  "Return git's diff from the text OLD to the text NEW of a file."
  (let ((dir (file-name-as-directory (make-temp-file "ann-diff" t)))
        (process-environment (append '("GIT_CONFIG_GLOBAL=/dev/null"
                                       "GIT_CONFIG_NOSYSTEM=1")
                                     process-environment)))
    (unwind-protect
        (let ((default-directory dir))
          (make-directory "old")
          (make-directory "new")
          (write-region old nil "old/f.c" nil 'silent)
          (write-region new nil "new/f.c" nil 'silent)
          (with-temp-buffer
            (call-process "git" nil t nil "diff" "--no-index" "--no-color"
                          "old/f.c" "new/f.c")
            (buffer-string)))
      (delete-directory dir t))))

(defmacro ann-diff-test-with (old new &rest body)
  "Run BODY in a `diff-mode' buffer showing git's diff from OLD to NEW."
  (declare (indent 2) (debug t))
  `(progn
     (skip-unless (executable-find "git"))
     (ann-test-with-buffer (ann-diff-test-diff ,old ,new)
       (diff-mode)
       (let ((inhibit-read-only t))
         ,@body))))

(defun ann-diff-test-show (old new)
  "Show git's diff from OLD to NEW instead, as `*vc-diff*' does on `g'."
  (ann-test-regenerate (ann-diff-test-diff old new))
  (ann-diff--refresh))

(defun ann-diff-test-line (text &optional n)
  "Return where the Nth line, by default the first, reading TEXT starts."
  (save-excursion
    (goto-char (point-min))
    (re-search-forward (concat "^" (regexp-quote text) "$") nil nil n)
    (pos-bol)))

(defun ann-diff-test-annotate (first &optional last)
  "Annotate the diff lines from the one reading FIRST to the one reading LAST."
  (ann-create (current-buffer) (ann-diff-test-line first)
              (save-excursion (goto-char (ann-diff-test-line (or last first)))
                              (pos-bol 2))
              "Note."))

(ert-deftest ann-diff-a-region-is-whole-lines-of-one-hunk-on-its-side ()
  (let ((old (ann-test-lines 20))
        (new (ann-test-lines 20 '((2 . "two\nline 2.5") (19 . "nineteen")))))
    (ann-diff-test-with old new
      (should (equal "-line 2\n+line two\n"
                     (ann-test-text
                      (ann-create (current-buffer)
                                  (+ 3 (ann-diff-test-line "-line 2"))
                                  (+ 2 (ann-diff-test-line "+line two"))
                                  "Note."))))
      (should-error (ann-create (current-buffer) 1 5 "Note.") :type 'user-error)
      (should-error (ann-diff-test-annotate "+line two" "+line nineteen")
                    :type 'user-error)
      (should (equal '("new/f.c:2 (old)" "new/f.c:2 (new)" "new/f.c:1-2 (new)")
                     (mapcar #'ann-anchor-location
                             (list (ann-diff-test-annotate "-line 2")
                                   (ann-diff-test-annotate "+line two")
                                   (ann-diff-test-annotate " line 1" "+line two")))))
      (should (equal '(nil 1 2 2 3 4 5 6 nil 17 18 19 19 20 21)
                     (ann-anchor-line-numbers
                      (save-excursion (goto-char (point-min))
                                      (re-search-forward "^@@")
                                      (pos-bol))
                      (point-max))))
      ;; A narrowed diff is located whole.
      (narrow-to-region (ann-diff-test-line "+line nineteen") (point-max))
      (ann-diff-test-annotate "+line nineteen" " line 20")
      (should (string-search (concat "`new/f.c:20-21 (new)`\n\n"
                                     "```diff\n+line nineteen\n line 20\n```\n")
                             (ann-export))))))

(ert-deftest ann-diff-a-location-names-the-file-the-diff-changes ()
  (let ((root (file-name-as-directory (make-temp-file "ann-tree" t))))
    (unwind-protect
        (progn
          (make-directory (expand-file-name ".git" root))
          (make-directory (expand-file-name "lisp" root))
          (write-region "line 1\nline two\n" nil (expand-file-name "lisp/g.txt" root))
          (ann-test-with-buffer (concat "--- a/lisp/g.txt\n+++ b/lisp/g.txt\n"
                                        "@@ -1,2 +1,2 @@\n line 1\n-line 2\n"
                                        "+line two\n")
            (setq default-directory (expand-file-name "lisp/" root))
            (diff-mode)
            (let ((annotation (ann-diff-test-annotate "+line two")))
              (should (equal "lisp/g.txt:2 (new)" (ann-anchor-location annotation)))
              (let ((ann-location-directory default-directory))
                (should (equal "g.txt:2 (new)" (ann-anchor-location annotation)))))))
      (delete-directory root t))))

(ert-deftest ann-diff-annotations-are-found-in-the-new-diff ()
  (let ((new (replace-regexp-in-string
              "  return 1;\n" ""
              (replace-regexp-in-string "return 2;" "return 20;"
                                        ann-diff-test-with-c))))
    (ann-diff-test-with ann-diff-test-base new
      (let* ((removed (ann-diff-test-annotate "-  return 1;"))
             (modified (ann-diff-test-annotate "-  return 2;" "+  return 20;"))
             (added (ann-diff-test-annotate "+int c() {"))
             (all (list removed modified added)))
        (ann-diff-test-show ann-diff-test-base (concat "// f.c\n" new))
        (should (equal '(current current current) (mapcar #'ann-status all)))
        (should (equal '("new/f.c:2 (old)" "new/f.c:6 (new)" "new/f.c:9 (new)")
                       (mapcar #'ann-anchor-location all)))
        (ann-diff-test-show ann-diff-test-base
                            (replace-regexp-in-string "return 20;" "return 21;" new))
        (should (equal '(current outdated current) (mapcar #'ann-status all)))
        (ann-diff-test-show ann-diff-test-base new)
        (should (equal '(current current current) (mapcar #'ann-status all)))))))

(ert-deftest ann-diff-a-note-whose-line-above-is-edited-stays-in-its-hunk ()
  (let* ((old (ann-test-lines 20))
         (later '(18 . "18\n  return x;\n}\n"))
         (new (ann-test-lines 20 (list '(2 . "2\n  return x;\n}\n") later)))
         (edited (ann-test-lines 20 (list '(2 . "2\n  return y;\n}\n") later))))
    (ann-diff-test-with old new
      (let ((annotation (ann-diff-test-annotate "+}")))
        (ann-diff-test-show old edited)
        (should (eq 'current (ann-status annotation)))
        (should (equal "new/f.c:4 (new)" (ann-anchor-location annotation)))))))

(defun ann-diff-test-vc-diff (thunk)
  "Call THUNK, which runs a `vc-diff', and wait for the diff to finish."
  (let* ((done nil)
         (finish (lambda () (setq done t))))
    (add-hook 'vc-diff-finish-functions finish t)
    (unwind-protect
        (with-timeout (10 (ert-fail "The diff did not finish"))
          (funcall thunk)
          (while (not done)
            (accept-process-output nil 0.05)))
      (remove-hook 'vc-diff-finish-functions finish))))

(ert-deftest ann-diff-annotations-survive-g-in-vc-diff ()
  (skip-unless (executable-find "git"))
  (require 'vc)
  (ann-test-with-registry
    (let* ((dir (file-name-as-directory (make-temp-file "ann-vc" t)))
           (default-directory dir)
           (process-environment
            (append '("GIT_CONFIG_GLOBAL=/dev/null" "GIT_CONFIG_NOSYSTEM=1"
                      "GIT_AUTHOR_NAME=ann" "GIT_AUTHOR_EMAIL=ann@example.invalid"
                      "GIT_COMMITTER_NAME=ann"
                      "GIT_COMMITTER_EMAIL=ann@example.invalid")
                    process-environment))
           (file (expand-file-name "f.c" dir)))
      (unwind-protect
          (progn
            (write-region ann-diff-test-base nil file nil 'silent)
            (dolist (args '(("init" "-q") ("add" "f.c") ("commit" "-q" "-m" "Base")))
              (should (zerop (apply #'call-process "git" nil nil nil args))))
            (write-region ann-diff-test-with-c nil file nil 'silent)
            (with-current-buffer (find-file-noselect file)
              (ann-diff-test-vc-diff (lambda () (vc-diff nil))))
            (with-current-buffer "*vc-diff*"
              (let ((annotation (ann-diff-test-annotate "+int c() {")))
                (ann-diff-test-vc-diff #'revert-buffer)
                (should (equal "+int c() {\n" (ann-test-text annotation)))
                (should (eq 'current (ann-status annotation))))))
        (dolist (buffer (list (get-buffer "*vc-diff*") (find-buffer-visiting file)))
          (when buffer
            (kill-buffer buffer)))
        (delete-directory dir t)))))

(provide 'ann-diff-tests)
;;; ann-diff-tests.el ends here
