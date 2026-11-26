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

(ert-deftest ann-diff-a-region-is-whole-lines-of-one-hunk ()
  (ann-diff-test-with ann-diff-test-base ann-diff-test-with-c
    (let ((annotation (ann-create (current-buffer)
                                  (+ 3 (ann-diff-test-line "+int c() {"))
                                  (+ 2 (ann-diff-test-line "+  return 3;"))
                                  "Note.")))
      (should (equal "+int c() {\n+  return 3;\n" (ann-test-text annotation))))
    (should-error (ann-create (current-buffer) 1 5 "Note.") :type 'user-error)))

(ert-deftest ann-diff-a-location-is-on-the-side-the-region-shows ()
  (let ((edited (replace-regexp-in-string "return 2;" "return 20;"
                                          ann-diff-test-with-c)))
    (ann-diff-test-with ann-diff-test-base edited
      (should (equal "new/f.c:6 (old)"
                     (ann-anchor-location (ann-diff-test-annotate "-  return 2;"))))
      (should (equal "new/f.c:6 (new)"
                     (ann-anchor-location (ann-diff-test-annotate "+  return 20;"))))
      (should (equal "new/f.c:5-6 (new)"
                     (ann-anchor-location
                      (ann-diff-test-annotate " int b() {" "+  return 20;")))))))

(ert-deftest ann-diff-a-hunk-is-located-from-the-hunks-up-to-it ()
  (let ((old (ann-test-lines 20))
        (new (ann-test-lines 20 '((2 . "two") (19 . "nineteen")))))
    (ann-diff-test-with old new
      (let ((annotation (ann-diff-test-annotate "+line two")))
        (should (equal "+line two\n" (ann-test-text annotation)))
        (should (equal "new/f.c:2 (new)" (ann-anchor-location annotation)))
        (should (= 2 (length (ann-diff--hunks))))
        (should (= 1 (length (ann-diff--hunks (ann-annotation-end annotation)))))))))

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

(ert-deftest ann-diff-an-annotation-is-found-in-the-new-diff ()
  (let ((edited (replace-regexp-in-string "return 2;" "return 20;"
                                          ann-diff-test-with-c)))
    (ann-diff-test-with ann-diff-test-base ann-diff-test-with-c
      (let ((annotation (ann-diff-test-annotate "+int c() {")))
        (ann-diff-test-show ann-diff-test-base (concat "// f.c\n" edited))
        (should (equal "+int c() {\n" (ann-test-text annotation)))
        (should (eq 'current (ann-status annotation)))
        (should (equal "new/f.c:10 (new)" (ann-anchor-location annotation)))))))

(ert-deftest ann-diff-a-removed-line-is-found-on-the-old-side ()
  (let ((removed (replace-regexp-in-string "  return 1;\n" ""
                                           ann-diff-test-base)))
    (ann-diff-test-with ann-diff-test-base removed
      (let ((annotation (ann-diff-test-annotate "-  return 1;")))
        (ann-diff-test-show ann-diff-test-base (concat "// f.c\n" removed))
        (should (equal "-  return 1;\n" (ann-test-text annotation)))
        (should (eq 'current (ann-status annotation)))
        (should (equal "new/f.c:2 (old)" (ann-anchor-location annotation)))))))

(ert-deftest ann-diff-a-modified-line-is-found-again ()
  (let ((edited (replace-regexp-in-string "return 2;" "return 20;"
                                          ann-diff-test-base)))
    (ann-diff-test-with ann-diff-test-base edited
      (let ((annotation (ann-diff-test-annotate "-  return 2;" "+  return 20;")))
        (ann-diff-test-show ann-diff-test-base (concat "// f.c\n// c\n" edited))
        (should (equal "-  return 2;\n+  return 20;\n" (ann-test-text annotation)))
        (should (eq 'current (ann-status annotation)))
        (should (equal "new/f.c:8 (new)" (ann-anchor-location annotation)))))))

(ert-deftest ann-diff-a-note-stays-in-its-hunk ()
  (let ((old (ann-test-lines 20))
        (closed '((18 . "18\n}"))))
    (ann-diff-test-with old (ann-test-lines 20 closed)
      (let ((annotation (ann-diff-test-annotate "+}")))
        (ann-diff-test-show old (ann-test-lines 20 (cons '(2 . "2\n}") closed)))
        (should (eq 'current (ann-status annotation)))
        (should (equal "new/f.c:20 (new)" (ann-anchor-location annotation)))))))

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

(ert-deftest ann-diff-an-edited-line-is-outdated-until-it-is-back ()
  (let ((edited (replace-regexp-in-string "return 2;" "return 20;"
                                          ann-diff-test-base)))
    (ann-diff-test-with ann-diff-test-base edited
      (let ((annotation (ann-diff-test-annotate "+  return 20;")))
        (ann-diff-test-show ann-diff-test-base
                            (replace-regexp-in-string "return 2;" "return 21;"
                                                      ann-diff-test-base))
        (should (eq 'outdated (ann-status annotation)))
        (ann-diff-test-show ann-diff-test-base edited)
        (should (equal "+  return 20;\n" (ann-test-text annotation)))
        (should (eq 'current (ann-status annotation)))))))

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

(ert-deftest ann-diff-exports-the-diff-lines ()
  (ann-diff-test-with ann-diff-test-base ann-diff-test-with-c
    (ann-diff-test-annotate "+int c() {" "+  return 3;")
    (should (string-search (concat "`new/f.c:9-10 (new)`\n\n"
                                   "```diff\n+int c() {\n+  return 3;\n```\n")
                           (ann-export)))))

(ert-deftest ann-diff-the-list-numbers-lines-on-their-side ()
  (let ((edited (replace-regexp-in-string "return 2;" "return 20;"
                                          ann-diff-test-with-c)))
    (ann-diff-test-with ann-diff-test-base edited
      (let ((header (save-excursion (goto-char (point-min))
                                    (re-search-forward "^@@")
                                    (pos-bol))))
        (should (equal '(nil 3 4 5 6 6 7 8 9 10 11)
                       (ann-anchor-line-numbers header (point-max)))))
      (ann-diff-test-annotate "-  return 2;" "+  return 20;")
      (ann-list)
      (should (string-search "   6  -  return 2;\n   6  +  return 20;\n"
                             (ann-test-list))))))

(ert-deftest ann-diff-the-list-follows-a-hunk-header ()
  (ann-diff-test-with ann-diff-test-base ann-diff-test-with-c
    (ann-diff-test-annotate "+int c() {")
    (save-current-buffer
      (ann-list))
    (should (string-search "   9  +int c() {\n" (ann-test-list)))
    (goto-char (point-min))
    (search-forward "+5,7")
    (replace-match "+15,7")
    (ann-test-settle)
    (should (string-search "  19  +int c() {\n" (ann-test-list)))))

(ert-deftest ann-diff-vc-keeps-its-own-diff-finish-functions ()
  (require 'vc)
  (should (memq #'ann-diff--refresh vc-diff-finish-functions))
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
                (should (eq 'current (ann-status annotation)))
                (should (= 1 (length (ann-test-overlays 'ann-annotation)))))))
        (dolist (buffer (list (get-buffer "*vc-diff*") (find-buffer-visiting file)))
          (when buffer
            (kill-buffer buffer)))
        (delete-directory dir t)))))

(ert-deftest ann-diff-loads-once-ann-and-diff-mode-are ()
  (dolist (features '((diff-mode ann) (ann diff-mode)))
    (should (equal '(nil t)
                   (ann-test-after-autoloads
                    `(mapcar (lambda (feature)
                               (require feature)
                               (featurep 'ann-diff))
                             ',features))))))

(provide 'ann-diff-tests)
;;; ann-diff-tests.el ends here
