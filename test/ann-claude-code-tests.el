;;; ann-claude-code-tests.el --- Tests for ann-claude-code -*- lexical-binding: t; -*-

;;; Commentary:
;; ERT suite for ann-claude-code.el.  Skipped when claude-code.el is not
;; installed.  Run with `make test'.

;;; Code:

(require 'ert)
(require 'ann-tests)
(require 'ann-diff)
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

(ert-deftest ann-claude-code-annotate-annotates-lines-of-a-file ()
  (ann-claude-code-test-with-projects
    (ann-claude-code-test-in one
      (should (equal "Created annotation #1"
                     (ann-claude-code--annotate "f.txt" "2" "3" "Look.")))
      (let ((annotation (ann-get 1)))
        (should (eq 'claude (ann-annotation-author annotation)))
        (should (equal "line 2\nline 3\n" (ann-test-text annotation))))
      (should-error (ann-claude-code--annotate "f.txt" "3" "2" "Back."))
      (should-error (ann-claude-code--annotate "f.txt" "5" "6" "Past."))
      (should (find-buffer-visiting (expand-file-name "f.txt" one)))
      (should (ann-get 1))
      (should-error (ann-claude-code--annotate "f.txt" "x" "2" "Nan.")))))

(ert-deftest ann-claude-code-annotate-refuses-files-it-cannot-annotate ()
  (ann-claude-code-test-with-projects
    (ann-claude-code-test-in one
      (should-error (ann-claude-code--annotate "missing.txt" "1" "1" "No."))
      (should-not (find-buffer-visiting (expand-file-name "missing.txt" one)))
      (should-error (ann-claude-code--annotate (expand-file-name "f.txt" two)
                                               "1" "1" "Elsewhere."))
      (should-error (ann-claude-code--annotate "lisp/g.txt" "6" "6" "Past."))
      (should-not (find-buffer-visiting (expand-file-name "lisp/g.txt" one)))
      (should-not (ann-annotations)))))

(ert-deftest ann-claude-code-a-file-is-named-from-the-session-directory ()
  (ann-claude-code-test-with-projects
    (ann-claude-code-test-in (expand-file-name "lisp/" one)
      (ann-claude-code--annotate "g.txt" "2" "2" "Here.")
      (should (string-search "`g.txt:2`" (ann-claude-code--annotations)))
      (should-error (ann-claude-code--annotate "../f.txt" "1" "1" "Above.")))
    (let ((workspace (file-name-directory (directory-file-name one))))
      (ann-claude-code-test-in workspace
        (let ((file (file-relative-name (expand-file-name "f.txt" one)
                                        workspace)))
          (should (equal "Created annotation #2"
                         (ann-claude-code--annotate file "3" "3" "Nested.")))
          (should (string-search (format "`%s:3`" file)
                                 (ann-claude-code--annotations))))))))

(ert-deftest ann-claude-code-a-diff-location-passes-back-to-annotate ()
  (ann-claude-code-test-with-projects
    (ann-test-with-buffer (concat "--- a/lisp/g.txt\n+++ b/lisp/g.txt\n"
                                  "@@ -1,2 +1,2 @@\n line 1\n-old\n+line 2\n")
      (setq default-directory (expand-file-name "lisp/" one))
      (diff-mode)
      (ann-create (current-buffer) (ann-diff-test-line "+line 2")
                  (point-max) "In the diff.")
      (dolist (session (list default-directory
                             (file-name-parent-directory one)))
        (with-temp-buffer
          (ann-claude-code-test-in session
            (let ((export (ann-claude-code--annotations)))
              (should (string-match "`\\([^`]+\\):2 (new)`" export))
              (ann-claude-code--annotate (match-string 1 export) "2" "2"
                                         "Here.")
              (should (equal "line 2\n" (ann-test-text
                                         (car (last (ann-annotations)))))))))))))

(ert-deftest ann-claude-code-a-failed-annotate-leaves-no-buffer ()
  (ann-claude-code-test-with-projects
    (let ((file (expand-file-name "x.diff" one)))
      (write-region "--- a/x\n+++ b/x\n@@ -1 +1 @@\n-a\n+b\n" nil file nil 'silent)
      (unwind-protect
          (ann-claude-code-test-in one
            (should-error (ann-claude-code--annotate "x.diff" "1" "1" "Header."))
            (should-not (find-buffer-visiting file))
            (catch 'away
              (cl-letf (((symbol-function 'ann-create)
                         (lambda (&rest _) (throw 'away nil))))
                (ann-claude-code--annotate "f.txt" "1" "1" "Thrown.")))
            (should-not (find-buffer-visiting (expand-file-name "f.txt" one))))
        (when-let* ((buffer (find-buffer-visiting file)))
          (kill-buffer buffer))))))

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
          (set-buffer-modified-p nil))))))

(ert-deftest ann-claude-code-an-unknown-session-is-refused ()
  (ann-claude-code-test-with-projects
    (ann-claude-code-test-in one
      (ann-claude-code--annotate "f.txt" "1" "1" "In one."))
    (ann-claude-code-test-in nil
      (let ((default-directory one))
        (should-error (ann-claude-code--annotations))
        (should-error (ann-claude-code--annotate "f.txt" "2" "2" "Who?"))))))

(ert-deftest ann-claude-code-registers-its-tools ()
  (skip-unless (featurep 'ann-claude-code))
  (dolist (name '("annotations" "annotate"))
    (should (gethash name claude-code--mcp-tools))))

(ert-deftest ann-claude-code-loads-with-claude-code-mcp ()
  (skip-unless (featurep 'ann-claude-code))
  (should (equal '(nil t)
                 (ann-test-after-autoloads
                  '(list (featurep 'ann-claude-code)
                         (progn (require 'claude-code-mcp)
                                (featurep 'ann-claude-code)))))))

(provide 'ann-claude-code-tests)
;;; ann-claude-code-tests.el ends here
