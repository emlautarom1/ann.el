;;; ann-claude-code-tests.el --- Tests for ann-claude-code -*- lexical-binding: t; -*-

;;; Commentary:
;; ERT suite for ann-claude-code.el.  Skipped when claude-code.el is not
;; installed.  Run with `make test'.

;;; Code:

(require 'ert)
(require 'ann-tests)
(when (require 'claude-code-mcp nil t)
  (require 'ann-claude-code))

(defmacro ann-claude-code-test-with-projects (&rest body)
  "Run BODY with the directories `one' and `two', each holding a file f.txt."
  (declare (indent 0) (debug t))
  `(progn
     (skip-unless (featurep 'ann-claude-code))
     (ann-test-with-registry
       (let* ((one (file-name-as-directory (make-temp-file "ann-one" t)))
              (two (file-name-as-directory (make-temp-file "ann-two" t))))
         (unwind-protect
             (progn
               (dolist (dir (list one two))
                 (write-region (ann-test-lines 5) nil
                               (expand-file-name "f.txt" dir) nil 'silent))
               ,@body)
           (dolist (dir (list one two))
             (when-let* ((buffer (find-buffer-visiting
                                  (expand-file-name "f.txt" dir))))
               (kill-buffer buffer))
             (delete-directory dir t)))))))

(ert-deftest ann-claude-code-annotate-annotates-lines-of-a-file ()
  (ann-claude-code-test-with-projects
    (let ((default-directory one))
      (should (equal "Created annotation #1"
                     (ann-claude-code--annotate "f.txt" "2" "3" "Look.")))
      (let ((annotation (ann-get 1)))
        (should (eq 'claude (ann-annotation-author annotation)))
        (should (equal "line 2\nline 3\n" (ann-test-text annotation))))
      (should-error (ann-claude-code--annotate "f.txt" "3" "2" "Back."))
      (should-error (ann-claude-code--annotate "f.txt" "5" "6" "Past."))
      (should-error (ann-claude-code--annotate "f.txt" "x" "2" "Nan.")))))

(ert-deftest ann-claude-code-a-session-sees-its-own-project ()
  (ann-claude-code-test-with-projects
    (let ((default-directory two))
      (ann-claude-code--annotate "f.txt" "1" "1" "In two."))
    (let ((default-directory one))
      (should (equal "No active annotations." (ann-claude-code--annotations)))
      (ann-claude-code--annotate "f.txt" "4" "4" "In one.")
      (should (string-search "## #2 · claude · " (ann-claude-code--annotations)))
      (should-not (string-search "#1" (ann-claude-code--annotations)))
      (should-error (ann-claude-code--resolve "1"))
      (should (equal "Resolved annotation #2" (ann-claude-code--resolve "2")))
      (should (eq 'resolved (ann-annotation-status (ann-get 2))))
      (should (equal "No active annotations." (ann-claude-code--annotations))))))

(ert-deftest ann-claude-code-registers-its-tools ()
  (skip-unless (featurep 'ann-claude-code))
  (dolist (name '("annotations" "annotate" "resolve_annotation"))
    (should (gethash name claude-code--mcp-tools))))

(provide 'ann-claude-code-tests)
;;; ann-claude-code-tests.el ends here
