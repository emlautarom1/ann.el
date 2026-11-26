;;; ann-magit-tests.el --- Tests for ann-magit -*- lexical-binding: t; -*-

;;; Commentary:
;; ERT suite for ann-magit.el, on real repositories.  Skipped when Magit is
;; not installed.  Run with `make test'.

;;; Code:

(require 'ert)
(require 'ann-tests)
(require 'ann-diff-tests)
(when (require 'magit nil t)
  (require 'ann-magit))

(defun ann-magit-test-git (&rest args)
  "Run git with ARGS in `default-directory'."
  (should (zerop (apply #'call-process "git" nil nil nil args))))

(defun ann-magit-test-write (text)
  "Write TEXT to the repository's file f.c."
  (write-region text nil "f.c" nil 'silent))

(defmacro ann-magit-test-with-repo (&rest body)
  "Run BODY in a repository whose commit holds `ann-diff-test-base'.
Its file f.c holds `ann-diff-test-with-c', and BODY runs in its status
buffer."
  (declare (indent 0) (debug t))
  `(progn
     (skip-unless (and (featurep 'ann-magit) (executable-find "git")))
     (ann-test-with-registry
       (let* ((dir (file-name-as-directory (make-temp-file "ann-magit" t)))
              (default-directory dir)
              (process-environment
               (append '("GIT_CONFIG_GLOBAL=/dev/null" "GIT_CONFIG_NOSYSTEM=1"
                         "GIT_AUTHOR_NAME=ann" "GIT_AUTHOR_EMAIL=ann@example.invalid"
                         "GIT_COMMITTER_NAME=ann"
                         "GIT_COMMITTER_EMAIL=ann@example.invalid")
                       process-environment)))
         (unwind-protect
             (progn
               (ann-magit-test-git "init" "-q")
               (ann-magit-test-write ann-diff-test-base)
               (ann-magit-test-git "add" "f.c")
               (ann-magit-test-git "commit" "-q" "-m" "Base")
               (ann-magit-test-write ann-diff-test-with-c)
               (magit-status-setup-buffer dir)
               (with-current-buffer (magit-get-mode-buffer 'magit-status-mode)
                 ,@body))
           (dolist (buffer (buffer-list))
             (when (with-current-buffer buffer
                     (and (derived-mode-p 'magit-mode)
                          (file-in-directory-p default-directory dir)))
               (kill-buffer buffer)))
           (delete-directory dir t))))))

(ert-deftest ann-magit-a-diff-region-is-whole-lines-of-a-hunk ()
  (ann-magit-test-with-repo
    (should-error (ann-diff-test-annotate "modified   f.c") :type 'user-error)
    (let ((line (ann-diff-test-line "+int c() {")))
      (should (equal '(9 10) (ann-anchor-line-numbers
                              line (save-excursion (goto-char line)
                                                   (pos-bol 3))))))
    (ann-diff-test-annotate "+int c() {")
    (should (string-search "`f.c:9 (new)`\n\n```diff\n+int c() {\n```\n"
                           (ann-export)))
    (with-temp-buffer
      (magit-process-mode)
      (let ((inhibit-read-only t))
        (insert (ann-test-lines 9)))
      (let ((annotation (ann-create (current-buffer) (ann-test-pos 5 2)
                                    (ann-test-pos 5 4) "Note.")))
        (should (equal "ne" (ann-test-text annotation)))
        (should (equal (format "%s:5" (buffer-name))
                       (ann-anchor-location annotation)))))))

(ert-deftest ann-magit-annotations-are-found-after-each-refresh ()
  (ann-magit-test-with-repo
    (let* ((new (replace-regexp-in-string
                 "  return 1;\n" ""
                 (replace-regexp-in-string "return 2;" "return 20;"
                                           ann-diff-test-with-c)))
           (added (ann-diff-test-annotate "+int c() {"))
           (all (list added)))
      (ann-magit-test-write new)
      (magit-refresh)
      (push (ann-diff-test-annotate "-  return 2;" "+  return 20;") all)
      (push (ann-diff-test-annotate "-  return 1;") all)
      ;; A line added above them.
      (ann-magit-test-write (concat "// f.c\n" new))
      (magit-refresh)
      (should (equal '(current current current) (mapcar #'ann-status all)))
      (should (equal '("f.c:2 (old)" "f.c:6 (new)" "f.c:9 (new)")
                     (mapcar #'ann-anchor-location all)))
      ;; An edited line, then back.
      (ann-magit-test-write (replace-regexp-in-string "return 20;" "return 21;" new))
      (magit-refresh)
      (should (equal '(current outdated current) (mapcar #'ann-status all)))
      (ann-magit-test-write new)
      (magit-refresh)
      (should (equal '(current current current) (mapcar #'ann-status all)))
      ;; A collapsed file section.
      (goto-char (ann-diff-test-line "modified   f.c"))
      (magit-section-hide (magit-current-section))
      (magit-refresh)
      (should (equal '(current current current) (mapcar #'ann-status all)))
      ;; Staged.
      (magit-stage-files '("f.c"))
      (should (equal '(current current current) (mapcar #'ann-status all)))
      (should (< (ann-diff-test-line "Staged changes (1)")
                 (ann-annotation-beg added))))))

(ert-deftest ann-magit-a-note-stays-in-its-file ()
  (ann-magit-test-with-repo
    (write-region (ann-test-lines 12) nil "e.c" nil 'silent)
    (ann-magit-test-git "add" "e.c")
    (ann-magit-test-git "commit" "-q" "-m" "Add e")
    (let ((annotation (ann-diff-test-annotate "+}")))
      (write-region (ann-test-lines 12 '((9 . "9\n}"))) nil "e.c" nil 'silent)
      (magit-refresh)
      (should (eq 'current (ann-status annotation)))
      (should (equal "f.c:11 (new)" (ann-anchor-location annotation))))))

(ert-deftest ann-magit-an-annotated-revision-buffer-is-locked ()
  (ann-magit-test-with-repo
    (ann-magit-test-git "commit" "-q" "-a" "-m" "Add c")
    (magit-show-commit "HEAD")
    (let ((locked (magit-get-mode-buffer 'magit-revision-mode)))
      (with-current-buffer locked
        (ann-diff-test-annotate "+int c() {")
        (should magit-buffer-locked-p))
      (magit-show-commit "HEAD~1")
      (let ((other (magit-get-mode-buffer 'magit-revision-mode)))
        (should-not (eq locked other))
        ;; Locking a buffer showing the value another is locked to would
        ;; kill it.
        (magit-show-commit "HEAD")
        (should (eq other (magit-get-mode-buffer 'magit-revision-mode)))
        (should (equal (with-current-buffer locked (magit-buffer-value))
                       (with-current-buffer other (magit-buffer-value))))
        (with-current-buffer other
          (ann-diff-test-annotate "+int c() {")
          (should-not magit-buffer-locked-p))
        (should (equal '(t t) (mapcar #'buffer-live-p (list locked other))))
        (should (equal '("+int c() {\n" "+int c() {\n")
                       (mapcar #'ann-test-text (ann-annotations))))))))

(provide 'ann-magit-tests)
;;; ann-magit-tests.el ends here
