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
  (ann-diff--reanchor))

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

(defun ann-diff-test-texts (segment)
  "Return the text of each line of SEGMENT."
  (mapcar #'ann--line-text (ann-segment-starts segment)))

(ert-deftest ann-diff-a-hunk-is-its-old-and-its-new-text ()
  (ann-diff-test-with ann-diff-test-base ann-diff-test-with-c
    (pcase-let ((`(,old ,new) (ann-anchor-segments)))
      (should (equal '("new/f.c" old nil) (ann-segment-scope old)))
      (should (equal '("new/f.c" new nil) (ann-segment-scope new)))
      (should (= 5 (ann-segment-line old)))
      (should (= 5 (ann-segment-line new)))
      (should (equal '("int b() {" "  return 2;" "}")
                     (ann-diff-test-texts old)))
      (should (equal '("int b() {" "  return 2;" "}" "" "int c() {"
                       "  return 3;" "}")
                     (ann-diff-test-texts new))))))

(ert-deftest ann-diff-a-region-is-whole-lines-of-one-hunk ()
  (ann-diff-test-with ann-diff-test-base ann-diff-test-with-c
    (let ((annotation (ann-create (current-buffer)
                                  (+ 3 (ann-diff-test-line "+int c() {"))
                                  (+ 2 (ann-diff-test-line "+  return 3;"))
                                  "Note.")))
      (should (equal "+int c() {\n+  return 3;\n" (ann-test-text annotation))))
    (should-error (ann-create (current-buffer) 1 5 "Note.") :type 'user-error)))

(ert-deftest ann-diff-a-region-cannot-span-hunks ()
  (let ((old (ann-test-lines 20))
        (new (ann-test-lines 20 '((2 . "two") (19 . "nineteen")))))
    (ann-diff-test-with old new
      (should-error (ann-create (current-buffer) (ann-diff-test-line "+line two")
                                (ann-diff-test-line "+line nineteen")
                                "Note.")
                    :type 'user-error))))

(ert-deftest ann-diff-annotations-survive-a-re-aligned-diff ()
  (let ((edited (replace-regexp-in-string "return 2;" "return 20;"
                                          ann-diff-test-with-c)))
    (ann-diff-test-with ann-diff-test-base ann-diff-test-with-c
      (let ((signature (ann-diff-test-annotate "+int c() {"))
            (brace (ann-diff-test-annotate "+}")))
        (ann-diff-test-show ann-diff-test-base edited)
        (should (string-suffix-p "+}\n+\n+int c() {\n+  return 3;\n }\n"
                                 (buffer-string)))
        (should (equal "+int c() {\n" (ann-test-text signature)))
        (should (= (ann-diff-test-line " }" 2) (ann-annotation-beg brace)))
        (should-not (ann-annotation-fallback signature))
        (should-not (ann-annotation-fallback brace))))))

(ert-deftest ann-diff-a-removed-line-is-found-on-the-old-side ()
  (let ((removed (replace-regexp-in-string "  return 1;\n" ""
                                           ann-diff-test-base)))
    (ann-diff-test-with ann-diff-test-base removed
      (let ((annotation (ann-diff-test-annotate "-  return 1;")))
        (ann-diff-test-show ann-diff-test-base (concat "// f.c\n" removed))
        (should (equal "-  return 1;\n" (ann-test-text annotation)))
        (should (equal "new/f.c:2 (old)" (ann-anchor-location annotation)))))))

(ert-deftest ann-diff-a-modified-line-is-found-on-both-sides ()
  (let ((edited (replace-regexp-in-string "return 2;" "return 20;"
                                          ann-diff-test-base)))
    (ann-diff-test-with ann-diff-test-base edited
      (let ((annotation (ann-diff-test-annotate "-  return 2;" "+  return 20;")))
        (should (equal '(old new) (mapcar (lambda (selector)
                                            (nth 1 (ann--selector-scope selector)))
                                          (ann-annotation-anchor annotation))))
        (ann-diff-test-show ann-diff-test-base (concat "// f.c\n// c\n" edited))
        (should (equal "-  return 2;\n+  return 20;\n" (ann-test-text annotation)))
        (should (equal "new/f.c:8 (new)" (ann-anchor-location annotation)))))))

(ert-deftest ann-diff-an-edited-line-falls-back-on-its-side ()
  (let ((edited (replace-regexp-in-string "return 2;" "return 20;"
                                          ann-diff-test-base)))
    (ann-diff-test-with ann-diff-test-base edited
      (let ((annotation (ann-diff-test-annotate "+  return 20;")))
        (ann-diff-test-show ann-diff-test-base
                            (replace-regexp-in-string "return 2;" "return 21;"
                                                      ann-diff-test-base))
        (should (ann-annotation-fallback annotation))
        (should (equal "+  return 21;\n" (ann-test-text annotation)))))))

(ert-deftest ann-diff-scopes-rank-a-staged-line-after-the-same-diff ()
  (should (eql 0 (ann-diff-scope-rank '("f" new unstaged) '("f" new unstaged))))
  (should (eql 1 (ann-diff-scope-rank '("f" new unstaged) '("f" new staged))))
  (should-not (ann-diff-scope-rank '("f" new unstaged) '("f" old unstaged)))
  (should-not (ann-diff-scope-rank '("f" new unstaged) '("g" new unstaged))))

(ert-deftest ann-diff-exports-the-diff-lines ()
  (ann-diff-test-with ann-diff-test-base ann-diff-test-with-c
    (ann-diff-test-annotate "+int c() {" "+  return 3;")
    (should (string-search (concat "`new/f.c:9-10 (new)`\n\n"
                                   "```diff\n+int c() {\n+  return 3;\n```\n")
                           (ann-export)))))

(ert-deftest ann-diff-reanchors-after-vc-diff ()
  (require 'vc)
  (should (memq #'ann-diff--reanchor vc-diff-finish-functions))
  (should (memq #'vc-shrink-buffer-window vc-diff-finish-functions)))

(provide 'ann-diff-tests)
;;; ann-diff-tests.el ends here
