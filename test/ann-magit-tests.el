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

(ert-deftest ann-magit-an-annotation-survives-edits-and-a-re-aligned-diff ()
  (ann-magit-test-with-repo
    (let ((annotation (ann-diff-test-annotate "+int c() {")))
      (ann-magit-test-write
       (concat "// f.c\n" (replace-regexp-in-string "return 2;" "return 20;"
                                                    ann-diff-test-with-c)))
      (magit-refresh)
      (should (equal "+int c() {\n" (ann-test-text annotation)))
      (should (eq 'current (ann-status annotation)))
      (should (equal "f.c:10 (new)" (ann-anchor-location annotation)))
      (let ((ann-location-directory (file-name-parent-directory
                                     default-directory)))
        (should (equal (format "%s/f.c:10 (new)"
                               (file-name-nondirectory
                                (directory-file-name default-directory)))
                       (ann-anchor-location annotation)))))))

(ert-deftest ann-magit-a-staged-line-is-found-in-the-staged-changes ()
  (ann-magit-test-with-repo
    (let ((annotation (ann-diff-test-annotate "+int c() {")))
      (magit-stage-files '("f.c"))
      (should (equal "+int c() {\n" (ann-test-text annotation)))
      (should (eq 'current (ann-status annotation)))
      (should (< (ann-diff-test-line "Staged changes (1)")
                 (ann-annotation-beg annotation))))))

(ert-deftest ann-magit-an-edited-line-is-outdated-until-it-is-back ()
  (ann-magit-test-with-repo
    (let ((annotation (ann-diff-test-annotate "+  return 3;")))
      (ann-magit-test-write (replace-regexp-in-string "return 3;" "return 30;"
                                                      ann-diff-test-with-c))
      (magit-refresh)
      (should (eq 'outdated (ann-status annotation)))
      (should-not (ann-test-overlays 'ann--view))
      (ann-magit-test-write ann-diff-test-with-c)
      (magit-refresh)
      (should (eq 'current (ann-status annotation)))
      (should (equal "+  return 3;\n" (ann-test-text annotation))))))

(ert-deftest ann-magit-a-removed-line-survives-a-refresh ()
  (ann-magit-test-with-repo
    (ann-magit-test-write (replace-regexp-in-string "  return 1;\n" ""
                                                    ann-diff-test-base))
    (magit-refresh)
    (let ((annotation (ann-diff-test-annotate "-  return 1;")))
      (ann-magit-test-write (concat "// f.c\n" (replace-regexp-in-string
                                                "  return 1;\n" ""
                                                ann-diff-test-base)))
      (magit-refresh)
      (should (equal "-  return 1;\n" (ann-test-text annotation)))
      (should (eq 'current (ann-status annotation)))
      (should (equal "f.c:2 (old)" (ann-anchor-location annotation))))))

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

(ert-deftest ann-magit-a-note-whose-line-above-is-edited-stays-in-its-file ()
  (ann-magit-test-with-repo
    (dolist (file '("e.c" "g.c"))
      (write-region (ann-test-lines 12) nil file nil 'silent))
    (ann-magit-test-git "add" "e.c" "g.c")
    (ann-magit-test-git "commit" "-q" "-m" "Add e and g")
    (write-region (ann-test-lines 12 '((9 . "9\n  return x;\n}\n")))
                  nil "e.c" nil 'silent)
    (write-region (ann-test-lines 12 '((5 . "5\n  return x;\n}\n")))
                  nil "g.c" nil 'silent)
    (magit-refresh)
    (let ((annotation (ann-diff-test-annotate "+}")))
      (write-region (ann-test-lines 12 '((9 . "9\n  return y;\n}\n")))
                    nil "e.c" nil 'silent)
      (magit-refresh)
      (should (eq 'current (ann-status annotation)))
      (should (equal "e.c:11 (new)" (ann-anchor-location annotation))))))

(ert-deftest ann-magit-other-magit-buffers-get-the-defaults ()
  (skip-unless (featurep 'ann-magit))
  (ann-test-with-buffer ""
    (magit-process-mode)
    (rename-buffer "process" t)
    (let ((inhibit-read-only t))
      (insert (ann-test-lines 9)))
    (let ((annotation (ann-create (current-buffer) (ann-test-pos 5 2)
                                  (ann-test-pos 5 4) "Note.")))
      (should (equal "ne" (ann-test-text annotation)))
      (should (equal (format "%s:5" (buffer-name))
                     (ann-anchor-location annotation))))))

(ert-deftest ann-magit-only-hunk-lines-are-annotated ()
  (ann-magit-test-with-repo
    (should-error (ann-diff-test-annotate "modified   f.c") :type 'user-error)))

(ert-deftest ann-magit-a-collapsed-section-keeps-its-annotations ()
  (ann-magit-test-with-repo
    (let ((annotation (ann-diff-test-annotate "+int c() {")))
      (goto-char (ann-diff-test-line "modified   f.c"))
      (magit-section-hide (magit-current-section))
      (magit-refresh)
      (should (equal "+int c() {\n" (ann-test-text annotation)))
      (should (eq 'current (ann-status annotation))))))

(ert-deftest ann-magit-exports-the-diff-lines ()
  (ann-magit-test-with-repo
    (ann-diff-test-annotate "+int c() {")
    (should (string-search "`f.c:9 (new)`\n\n```diff\n+int c() {\n```\n"
                           (ann-export)))))

(ert-deftest ann-magit-the-list-numbers-lines-on-their-side ()
  (ann-magit-test-with-repo
    (let ((line (ann-diff-test-line "+int c() {")))
      (should (equal '(9 10) (ann-anchor-line-numbers
                              line (save-excursion (goto-char line)
                                                   (pos-bol 3))))))))

(ert-deftest ann-magit-an-annotated-revision-buffer-is-locked ()
  (ann-magit-test-with-repo
    (ann-magit-test-git "commit" "-q" "-a" "-m" "Add c")
    (magit-show-commit "HEAD")
    (let ((revision (magit-get-mode-buffer 'magit-revision-mode)))
      (with-current-buffer revision
        (ann-diff-test-annotate "+int c() {")
        (should magit-buffer-locked-p))
      (magit-show-commit "HEAD~1")
      (should-not (eq revision (magit-get-mode-buffer 'magit-revision-mode)))
      (should (buffer-live-p revision))
      (should (equal "+int c() {\n" (ann-test-text (ann-get 1)))))))

(ert-deftest ann-magit-a-buffer-showing-a-locked-value-is-not-locked ()
  (ann-magit-test-with-repo
    (ann-magit-test-git "commit" "-q" "-a" "-m" "Add c")
    (magit-show-commit "HEAD")
    (let ((locked (magit-get-mode-buffer 'magit-revision-mode)))
      (with-current-buffer locked
        (magit-toggle-buffer-lock))
      (magit-show-commit "HEAD~1")
      (magit-show-commit "HEAD")
      (let ((unlocked (magit-get-mode-buffer 'magit-revision-mode)))
        (should-not (eq locked unlocked))
        (with-current-buffer unlocked
          (should (equal (with-current-buffer locked (magit-buffer-value))
                         (magit-buffer-value)))
          (ann-diff-test-annotate "+int c() {")
          (should-not magit-buffer-locked-p))
        (should (buffer-live-p unlocked))
        (should (equal "+int c() {\n" (ann-test-text (ann-get 1))))))))

(ert-deftest ann-magit-loads-once-ann-and-magit-are ()
  (skip-unless (featurep 'ann-magit))
  (dolist (features '((magit ann) (ann magit)))
    (should (equal '(nil t)
                   (ann-test-after-autoloads
                    `(mapcar (lambda (feature)
                               (require feature)
                               (featurep 'ann-magit))
                             ',features))))))

(provide 'ann-magit-tests)
;;; ann-magit-tests.el ends here
