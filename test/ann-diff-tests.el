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

(ert-deftest ann-diff-a-capture-takes-only-the-hunk-around-it ()
  (let ((old (ann-test-lines 20))
        (new (ann-test-lines 20 '((2 . "two") (19 . "nineteen")))))
    (ann-diff-test-with old new
      (let ((beg (ann-diff-test-line "+line nineteen"))
            (end (ann-diff-test-line " line 20")))
        (should (= 4 (length (ann-anchor-segments))))
        (should (equal (mapcar #'ann-segment-line (ann-anchor-segments beg end))
                       '(16 16)))
        (should (equal (ann--capture beg end (ann-anchor-segments))
                       (ann--capture beg end)))))))

(ert-deftest ann-diff-a-hunk-is-located-from-the-hunks-up-to-it ()
  (let ((old (ann-test-lines 20))
        (new (ann-test-lines 20 '((2 . "two") (19 . "nineteen")))))
    (ann-diff-test-with old new
      (let ((annotation (ann-diff-test-annotate "+line two")))
        (should (equal "+line two\n" (ann-test-text annotation)))
        (should (equal "new/f.c:2 (new)" (ann-anchor-location annotation)))
        (let ((hunks (ann-diff--hunks)))
          (should (= 2 (length hunks)))
          (should (= 1 (length (ann-diff--hunks (ann-annotation-end annotation)))))
          (should (= 2 (length (ann-diff-segments
                                hunks nil (ann-annotation-end annotation)))))
          (should (= 2 (length (ann-diff-segments hunks (point-max) nil)))))))))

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

(ert-deftest ann-diff-a-side-not-found-is-searched-for-again ()
  (let ((edited (replace-regexp-in-string "return 2;" "return 20;"
                                          ann-diff-test-base)))
    (ann-diff-test-with ann-diff-test-base edited
      (let ((annotation (ann-diff-test-annotate "-  return 2;" "+  return 20;")))
        (ann-diff-test-show ann-diff-test-base
                            (replace-regexp-in-string "return 2;" "return 21;"
                                                      ann-diff-test-base))
        (should (equal "-  return 2;\n+  return 21;\n" (ann-test-text annotation)))
        (should (ann-annotation-fallback annotation))
        (should (equal '(old new) (mapcar (lambda (selector)
                                            (nth 1 (ann--selector-scope selector)))
                                          (ann-annotation-anchor annotation))))
        (ann-diff-test-show ann-diff-test-base edited)
        (should (equal "-  return 2;\n+  return 20;\n" (ann-test-text annotation)))
        (should-not (ann-annotation-fallback annotation))))))

(ert-deftest ann-diff-a-side-not-found-keeps-one-selector ()
  (let ((edited (replace-regexp-in-string "return 2;" "return 20;"
                                          ann-diff-test-base))
        (again (replace-regexp-in-string "return 2;" "return 21;"
                                         ann-diff-test-base)))
    (ann-diff-test-with ann-diff-test-base edited
      (let ((annotation (ann-diff-test-annotate " int b() {" "+  return 20;")))
        (dotimes (_ 2)
          (ann-diff-test-show ann-diff-test-base again)
          (should (equal " int b() {\n-  return 2;\n+  return 21;\n"
                         (ann-test-text annotation)))
          (should (equal '((old ("int b() {" "  return 2;"))
                           (new ("int b() {" "  return 20;")))
                         (mapcar (lambda (selector)
                                   (list (nth 1 (ann--selector-scope selector))
                                         (ann--selector-quote selector)))
                                 (ann-annotation-anchor annotation)))))))))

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

(ert-deftest ann-diff-a-narrowed-diff-is-located-whole ()
  (ann-diff-test-with ann-diff-test-base ann-diff-test-with-c
    (let* ((prompts nil)
           (ann-read-function (lambda (prompt _initial _annotation callback)
                                (push prompt prompts)
                                (funcall callback "Note."))))
      (goto-char (ann-diff-test-line "+int c() {"))
      (narrow-to-region (pos-bol) (point-max))
      (ann-add (pos-bol) (pos-bol 2))
      (ann-edit-at-point (ann-get 1))
      (should (equal '("Note #1 on new/f.c:9 (new): " "Note on new/f.c:9 (new): ")
                     prompts)))))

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

(ert-deftest ann-diff-vc-keeps-its-own-diff-finish-functions ()
  (require 'vc)
  (should (memq #'ann-diff--reanchor vc-diff-finish-functions))
  (should (memq #'vc-shrink-buffer-window vc-diff-finish-functions)))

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
      ;; The erase in `vc-setup-buffer' runs the local hook only when the
      ;; global one is not empty, as in most sessions.
      (add-hook 'before-change-functions #'ignore)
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
                (should-not (ann-annotation-fallback annotation))
                (should (equal '(("f.c" new nil))
                               (mapcar #'ann--selector-scope
                                       (ann-annotation-anchor annotation)))))))
        (remove-hook 'before-change-functions #'ignore)
        (dolist (buffer (list (get-buffer "*vc-diff*") (find-buffer-visiting file)))
          (when buffer
            (kill-buffer buffer)))
        (delete-directory dir t)))))

(provide 'ann-diff-tests)
;;; ann-diff-tests.el ends here
