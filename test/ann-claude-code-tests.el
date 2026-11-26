;;; ann-claude-code-tests.el --- Tests for ann-claude-code -*- lexical-binding: t; -*-

;;; Commentary:
;; ERT suite for ann-claude-code.el.  Skipped when claude-code.el is not
;; installed.  Run with `make test'.

;;; Code:

(require 'ert)
(require 'ann-tests)
(require 'ann-diff-tests)
(when (require 'claude-code-mcp nil t)
  (require 'ann-claude-code))

(defmacro ann-claude-code-test-with-projects (&rest body)
  "Run BODY with the projects `one' and `two', each holding a file f.txt.
`one' also holds lisp/g.txt."
  (declare (indent 0) (debug t))
  `(progn
     (skip-unless (featurep 'ann-claude-code))
     (ann-test-with-registry
       (let* ((one (file-name-as-directory (make-temp-file "ann-one" t)))
              (two (file-name-as-directory (make-temp-file "ann-two" t)))
              (files (list (expand-file-name "f.txt" one)
                           (expand-file-name "f.txt" two)
                           (expand-file-name "lisp/g.txt" one))))
         (unwind-protect
             (progn
               (dolist (dir (list one two))
                 (make-directory (expand-file-name ".git" dir)))
               (make-directory (expand-file-name "lisp" one))
               (dolist (file files)
                 (write-region (ann-test-lines 5) nil file nil 'silent))
               ,@body)
           (dolist (file files)
             (when-let* ((buffer (find-buffer-visiting file)))
               (kill-buffer buffer)))
           (dolist (dir (list one two))
             (delete-directory dir t)))))))

(defmacro ann-claude-code-test-in (dir &rest body)
  "Run BODY as a tool call from a session in DIR."
  (declare (indent 1) (debug t))
  `(let* ((claude-code--mcp-session-cwd ,dir)
          (default-directory (or claude-code--mcp-session-cwd default-directory)))
     ,@body))

(ert-deftest ann-claude-code-annotate-annotates-lines-of-a-file-in-scope ()
  (ann-claude-code-test-with-projects
    (write-region "--- a/x\n+++ b/x\n@@ -1 +1 @@\n-a\n+b\n" nil
                  (expand-file-name "x.diff" one) nil 'silent)
    (ann-claude-code-test-in one
      (should (equal "Created annotation #1"
                     (ann-claude-code--annotate "f.txt" "2" "3" "Look.")))
      (should (eq 'claude (ann-annotation-author (ann-get 1))))
      (should (equal "line 2\nline 3\n" (ann-test-text (ann-get 1))))
      (pcase-dolist (`(,file ,start ,end)
                     `(("f.txt" "3" "2") ("f.txt" "5" "6") ("f.txt" "x" "2")
                       ("missing.txt" "1" "1")
                       (,(expand-file-name "f.txt" two) "1" "1")
                       ("lisp/g.txt" "6" "6")
                       ("x.diff" "1" "1")))
        (should-error (ann-claude-code--annotate file start end "Refused.")))
      (should (find-buffer-visiting (expand-file-name "f.txt" one)))
      (dolist (file '("missing.txt" "lisp/g.txt" "x.diff"))
        (should-not (find-buffer-visiting (expand-file-name file one))))
      (should (equal '(1) (mapcar #'ann-annotation-id (ann-annotations)))))))

(ert-deftest ann-claude-code-a-location-passes-back-to-annotate ()
  (ann-claude-code-test-with-projects
    (with-temp-buffer
      (insert "--- a/lisp/g.txt\n+++ b/lisp/g.txt\n"
              "@@ -1,2 +1,2 @@\n line 1\n-old\n+line 2\n")
      (setq default-directory (expand-file-name "lisp/" one))
      (diff-mode)
      (ann-create (current-buffer) (ann-diff-test-line "+line 2")
                  (point-max) "In the diff.")
      (dolist (session (list default-directory (file-name-parent-directory one)))
        (with-temp-buffer
          (ann-claude-code-test-in session
            (let ((export (ann-claude-code--annotations)))
              (should (string-match "`\\([^`]+\\):2 (new)`" export))
              (ann-claude-code--annotate (match-string 1 export) "2" "2" "Here.")
              (should (equal "line 2\n" (ann-test-text
                                         (car (last (ann-annotations)))))))))))
    (ann-claude-code-test-in (expand-file-name "lisp/" one)
      (should-error (ann-claude-code--annotate "../f.txt" "1" "1" "Above.")))))

(ert-deftest ann-claude-code-a-session-sees-its-own-project ()
  (ann-claude-code-test-with-projects
    (ann-claude-code-test-in two
      (ann-claude-code--annotate "f.txt" "1" "1" "In two."))
    (ann-claude-code-test-in one
      (should (equal "No current annotations." (ann-claude-code--annotations)))
      (ann-claude-code--annotate "f.txt" "4" "4" "In one.")
      (should (string-search "## #2 · claude · " (ann-claude-code--annotations)))
      (should-not (string-search "#1" (ann-claude-code--annotations)))
      (with-current-buffer (ann-annotation-buffer (ann-get 2))
        (goto-char (1+ (ann-annotation-beg (ann-get 2))))
        (insert "x")
        (unwind-protect
            (should (equal "No current annotations."
                           (ann-claude-code--annotations)))
          (set-buffer-modified-p nil))))
    (ann-claude-code-test-in nil
      (let ((default-directory one))
        (should-error (ann-claude-code--annotations))
        (should-error (ann-claude-code--annotate "f.txt" "2" "2" "Who?"))))))

(provide 'ann-claude-code-tests)
;;; ann-claude-code-tests.el ends here
