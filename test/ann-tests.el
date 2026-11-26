;;; ann-tests.el --- Tests for ann -*- lexical-binding: t; -*-

;;; Commentary:
;; ERT suite for ann.el.  Run with `make test'.

;;; Code:

(require 'ert)
(require 'ann)

;;;; Helpers

(defmacro ann-test-with-registry (&rest body)
  "Run BODY with an empty registry, and clean up after it."
  (declare (indent 0) (debug t))
  `(let ((ann--registry (make-hash-table))
         (ann--last-id 0)
         (ann--unsettled nil)
         (ann--settle-timer nil))
     (unwind-protect (progn ,@body)
       (when ann--settle-timer
         (cancel-timer ann--settle-timer))
       (when-let* ((buffer (get-buffer "*Annotations*")))
         (kill-buffer buffer)))))

(defmacro ann-test-with-buffer (text &rest body)
  "Run BODY in a fresh buffer holding TEXT, with an empty registry."
  (declare (indent 1) (debug t))
  `(ann-test-with-registry
     (with-temp-buffer
       (insert ,text)
       (goto-char (point-min))
       ,@body)))

(defmacro ann-test-with-two-buffers (&rest body)
  "Run BODY with buffers `a' and `b' holding four lines each."
  (declare (indent 0) (debug t))
  `(ann-test-with-registry
     (let ((a (generate-new-buffer "a-buf"))
           (b (generate-new-buffer "b-buf")))
       (unwind-protect
           (progn
             (dolist (buffer (list a b))
               (with-current-buffer buffer
                 (insert (ann-test-lines 4))))
             ,@body)
         (kill-buffer a)
         (kill-buffer b)))))

(defun ann-test-lines (n &optional replacements)
  "Return lines \"line 1\" to \"line N\".
REPLACEMENTS is an alist mapping a line's number to the text after
\"line \"."
  (mapconcat (lambda (i) (format "line %s\n" (alist-get i replacements i)))
             (number-sequence 1 n) ""))

(defun ann-test-word-lines (words)
  "Return WORDS, separated by spaces, one per line."
  (mapconcat (lambda (word) (concat word "\n")) (split-string words) ""))

(defun ann-test-pos (line &optional column)
  "Return the position of COLUMN, by default 0, on LINE."
  (save-excursion
    (goto-char (point-min))
    (forward-line (1- line))
    (+ (point) (or column 0))))

(defun ann-test-text (annotation)
  "Return the text of ANNOTATION's region."
  (with-current-buffer (ann-annotation-buffer annotation)
    (buffer-substring-no-properties (ann-annotation-beg annotation)
                                    (ann-annotation-end annotation))))

(defun ann-test-line (annotation)
  "Return the line ANNOTATION's region starts on."
  (with-current-buffer (ann-annotation-buffer annotation)
    (line-number-at-pos (ann-annotation-beg annotation) t)))

(defun ann-test-regenerate (text)
  "Replace the text of the current buffer with TEXT, erasing it first."
  (erase-buffer)
  (insert text))

(defun ann-test-settle ()
  "Let the settling that follows a command run."
  (should ann--settle-timer)
  (accept-process-output nil 0.001)
  (should-not ann--settle-timer))

(defun ann-test-overlays (property)
  "Return the overlays of ann.el in the current buffer having PROPERTY."
  (seq-filter (lambda (overlay)
                (and (overlay-get overlay 'ann--view)
                     (overlay-get overlay property)))
              (overlays-in (point-min) (point-max))))

;;;; Model

(ert-deftest ann-an-annotation-is-created-edited-and-deleted ()
  (ann-test-with-buffer "alpha beta gamma\n"
    (let* ((ann--authors (copy-alist ann--authors))
           (log nil)
           (ann-change-functions
            (cons (lambda (operation annotation)
                    (push (cons operation (ann-annotation-id annotation)) log))
                  (default-value 'ann-change-functions))))
      (ann-define-author 'tool)
      (let ((annotation (ann-create (current-buffer) 11 7 "Rename." 'tool)))
        (should (eq annotation (ann-get 1)))
        (should (equal "beta" (ann-annotation-snapshot annotation)))
        (should (equal "beta" (ann-test-text annotation)))
        (should (eq 'current (ann-status annotation)))
        (ann-edit annotation "Renamed.")
        (should (equal '("Renamed." tool "beta")
                       (list (ann-annotation-text annotation)
                             (ann-annotation-author annotation)
                             (ann-annotation-snapshot annotation))))
        (ann-delete annotation)
        (should-not (ann-get 1)))
      (should (eq 'user (ann-annotation-author
                         (ann-create (current-buffer) 1 6 "Unrelated."))))
      (should (equal '((create . 1) (edit . 1) (delete . 1) (create . 2))
                     (reverse log)))
      (should-error (ann-create (current-buffer) 1 6 "Note." 'nobody))
      (should-error (ann-create (current-buffer) 3 3 "Note.") :type 'user-error)
      (should (equal '(2) (mapcar #'ann-annotation-id (ann-annotations)))))))

(ert-deftest ann-annotations-are-ordered-by-buffer-then-position ()
  (ann-test-with-registry
    (let ((b (generate-new-buffer "b-buffer"))
          (a (generate-new-buffer "a-buffer"))
          (ann--authors (copy-alist ann--authors)))
      (ann-define-author 'tool)
      (unwind-protect
          (progn
            (dolist (buffer (list a b))
              (with-current-buffer buffer
                (insert "one\ntwo\n")))
            (ann-create b 5 8 "b2")
            (ann-create b 1 4 "b1")
            (ann-create a 5 8 "a2" 'tool)
            (ann-create a 1 8 "a1 long")
            (ann-create a 1 4 "a1")
            (with-current-buffer b
              (goto-char 2)
              (insert "x"))
            (should (equal '("a1" "a1 long" "a2" "b1" "b2")
                           (mapcar #'ann-annotation-text (ann-annotations))))
            (should (equal '("b2")
                           (mapcar #'ann-annotation-text
                                   (ann-annotations :buffer b :status 'current))))
            (should (equal '("b1")
                           (mapcar #'ann-annotation-text
                                   (ann-annotations :status 'outdated))))
            (should (equal '("a2")
                           (mapcar #'ann-annotation-text
                                   (ann-annotations :author 'tool)))))
        (kill-buffer a)
        (kill-buffer b)))))

(ert-deftest ann-an-annotation-lives-as-long-as-its-buffer ()
  (ann-test-with-buffer "alpha\n"
    (let* ((log nil)
           (ann-change-functions
            (cons (lambda (operation annotation)
                    (push (cons operation (ann-annotation-id annotation)) log))
                  (default-value 'ann-change-functions)))
           (killed (generate-new-buffer "killed")))
      (with-current-buffer killed
        (insert "gone\n"))
      (ann-create killed 1 5 "Killed.")
      (kill-buffer killed)
      (should (equal '(delete . 1) (car log)))
      (with-temp-buffer
        (insert "gone\n")
        (ann-create (current-buffer) 1 5 "Killed without its hooks."))
      (ann-create (current-buffer) 1 6 "Here.")
      (should (equal '("Here.") (mapcar #'ann-annotation-text (ann-annotations))))
      (should (equal '(delete . 2) (car log)))
      (should-not (ann-get 2)))))

;;;; Status

(ert-deftest ann-edits-around-a-region-leave-it-current ()
  (ann-test-with-buffer (ann-test-lines 9)
    (let ((annotation (ann-create (current-buffer) (ann-test-pos 5 2)
                                  (ann-test-pos 6 3) "Note.")))
      (goto-char (ann-annotation-beg annotation))
      (insert "[")
      (goto-char (ann-annotation-end annotation))
      (insert "]")
      (goto-char (point-min))
      (insert "new\nnew\n")
      (delete-region (ann-test-pos 10) (ann-test-pos 11))
      (delete-region (ann-test-pos 1) (ann-test-pos 2))
      (should (equal "li[ne 5\nlin]e 6\n"
                     (buffer-substring-no-properties (ann-test-pos 6) (ann-test-pos 8))))
      (should (equal "ne 5\nlin" (ann-test-text annotation)))
      (should (= 6 (ann-test-line annotation)))
      (should (eq 'current (ann-status annotation))))))

(ert-deftest ann-editing-a-region-outdates-it-until-its-text-is-back ()
  (ann-test-with-buffer (ann-test-lines 5)
    (buffer-enable-undo)
    (let ((annotation (ann-create (current-buffer) (ann-test-pos 2)
                                  (ann-test-pos 4) "Note.")))
      ;; An edit to the same length, then back.
      (goto-char (ann-test-pos 2 1))
      (delete-char 1)
      (insert "a")
      (should (eq 'outdated (ann-status annotation)))
      (delete-char -1)
      (insert "i")
      (should (eq 'current (ann-status annotation)))
      ;; A deletion of its lines, undone.
      (undo-boundary)
      (delete-region (ann-test-pos 1) (ann-test-pos 5))
      (should (eq 'outdated (ann-status annotation)))
      (primitive-undo 1 buffer-undo-list)
      (should (equal "line 2\nline 3\n" (ann-test-text annotation)))
      (should (eq 'current (ann-status annotation)))
      ;; Its lines typed over, then typed back.
      (delete-region (ann-test-pos 2) (ann-test-pos 4))
      (goto-char (ann-test-pos 2))
      (insert "other\n")
      (should (eq 'outdated (ann-status annotation)))
      (should (equal "other\n" (ann-test-text annotation)))
      (delete-region (ann-test-pos 2) (ann-test-pos 3))
      (insert "line 2\nline 3\n")
      (should (equal (list annotation) (ann-annotations :status 'current)))
      (should (= 2 (ann-test-line annotation))))))

(ert-deftest ann-a-file-buffer-reverts-delicately ()
  (ann-test-with-registry
    (let* ((file (make-temp-file "ann-test" nil ".txt" (ann-test-lines 30)))
           (buffer (find-file-noselect file)))
      (unwind-protect
          (with-current-buffer buffer
            (let ((annotation (ann-create buffer (ann-test-pos 15)
                                          (ann-test-pos 17) "Note.")))
              (fundamental-mode)
              (with-temp-file file
                (insert (ann-test-lines 30 '((3 . "three")
                                             (28 . "twenty-eight")))))
              (revert-buffer t t t)
              (should (= 15 (ann-test-line annotation)))
              (should (equal "line 15\nline 16\n" (ann-test-text annotation)))
              (should (eq 'current (ann-status annotation)))
              (with-temp-file file
                (insert (ann-test-lines 30 '((3 . "three") (15 . "fifteen")
                                             (28 . "twenty-eight")))))
              (revert-buffer t t t)
              (should (= 15 (ann-test-line annotation)))
              (should (eq 'outdated (ann-status annotation)))))
        (kill-buffer buffer)
        (delete-file file)))))

;;;; Rebuilt buffers

(ert-deftest ann-refresh-finds-the-annotations-of-a-rebuilt-buffer ()
  (ann-test-with-buffer (ann-test-lines 9)
    (let* ((buffer (current-buffer))
           (first (ann-create buffer (ann-test-pos 4 2) (ann-test-pos 5 3) "First."))
           (second (ann-create buffer (ann-test-pos 7) (ann-test-pos 8) "Second."))
           (both (list first second)))
      (ann-test-regenerate (concat "new 1\nnew 2\n" (ann-test-lines 9)))
      (should (eq 'outdated (ann-status first)))
      (ann-refresh buffer)
      (should (equal "ne 4\nlin" (ann-test-text first)))
      (should (equal '(6 9) (mapcar #'ann-test-line both)))
      (should (equal '(current current) (mapcar #'ann-status both)))
      ;; Swapping the text out, as `g' in `*vc-diff*' does, leaves the markers
      ;; in no buffer.
      (with-temp-buffer
        (insert "new\n" (ann-test-lines 9))
        (buffer-swap-text buffer))
      (should-not (marker-buffer (ann-annotation-beg first)))
      (ann-refresh buffer)
      (should (equal '(5 8) (mapcar #'ann-test-line both)))
      ;; A match starts at the column the region started at.
      (ann-test-regenerate "line 1\n  line 4\nline 5\n")
      (ann-refresh buffer)
      (should (eq 'outdated (ann-status first))))))

(ert-deftest ann-refresh-ranks-the-matches-by-their-neighbors-then-distance ()
  ;; Each case annotates lines FIRST to LAST of TEXT, then rebuilds it with
  ;; each step's text and expects the annotation on the step's line.
  (let ((case-fold-search t))
    (pcase-dolist (`(,context ,text (,first . ,last) . ,steps)
                   '(;; The most neighbors kept wins, each counting on its own.
                     (1 "a same b" (2 . 2)
                        ("x same y a same z" 5)
                        ("1 2 3 4 same 6 7 8 same z" 9))
                     (3 "a b c same d e f" (4 . 4)
                        ("1 2 c same d e 3 a b x same d e f" 11))
                     ;; One the region lacked at an end of the buffer counts
                     ;; only where the match lacks it too.
                     (3 "same a b c" (1 . 1) ("same a b x same a b c" 1))
                     (3 "a b c same" (4 . 4) ("a b c same x b c same" 8))
                     ;; Then the nearest to the line it was last found on,
                     ;; then the first.
                     (3 "a b c same d e f" (4 . 4)
                        ("new a b c same d e f a b c same d e f" 5)
                        ("a b c same d e f x a b c same d e f" 4))
                     (1 "x x x x a same b" (6 . 6) ("a same b x x same a same b" 8))
                     (3 "a b c same d e f" (4 . 4) ("a same c d e same f" 2))
                     (3 "a x x b" (2 . 3) ("x x x b" 2))
                     ;; Its neighbors are those around where it was last found.
                     (1 "a same b" (2 . 2) ("c same d" 2) ("a same b c same d" 5))
                     ;; With no match, it is outdated at the start of the line
                     ;; it was last found on, until the text is back.
                     (3 "a b c same d e f" (4 . 4)
                        ("new a b c same d e f" 5)
                        ("A B C SAME D E F" 5 outdated)
                        ("new new a b c same d e f" 6))))
      (let ((ann-context-lines context))
        (ann-test-with-buffer (ann-test-word-lines text)
          (let ((annotation (ann-create (current-buffer) (ann-test-pos first)
                                        (ann-test-pos (1+ last)) "Note.")))
            (pcase-dolist (`(,rebuilt ,line ,status) steps)
              (ann-test-regenerate (ann-test-word-lines rebuilt))
              (ann-refresh (current-buffer))
              (should (equal (list text rebuilt line (or status 'current))
                             (list text rebuilt (ann-test-line annotation)
                                   (ann-status annotation)))))))))))

(ert-deftest ann-refresh-records-where-edits-moved-an-annotation ()
  (ann-test-with-buffer (ann-test-word-lines "a same b c d e")
    (let ((annotation (ann-create (current-buffer) (ann-test-pos 2)
                                  (ann-test-pos 3) "Note.")))
      (insert (ann-test-word-lines "new new new"))
      (ann-refresh (current-buffer))
      (should (= 5 (ann-test-line annotation)))
      (ann-test-regenerate (ann-test-word-lines "a same b c d a same b c d"))
      (ann-refresh (current-buffer))
      (should (= 7 (ann-test-line annotation))))))

;;;; Views

(ert-deftest ann-the-overlays-cover-the-lines-of-the-current-annotations ()
  (ann-test-with-buffer (ann-test-lines 5)
    (buffer-enable-undo)
    (cl-flet ((drawn ()
                (sort (mapcar (lambda (overlay)
                                (list (line-number-at-pos (overlay-start overlay))
                                      (line-number-at-pos (overlay-end overlay))))
                              (ann-test-overlays 'ann--view)))))
      (ann-create (current-buffer) (ann-test-pos 2) (ann-test-pos 3) "Note.")
      (should (equal '((2 2) (2 3)) (drawn)))
      (text-mode)
      (goto-char (ann-test-pos 2))
      (insert "\n")
      (ann-test-settle)
      (should (equal '((3 3) (3 4)) (drawn)))
      (undo-boundary)
      (delete-region (ann-test-pos 2) (ann-test-pos 5))
      (ann-test-settle)
      (should-not (drawn))
      (primitive-undo 1 buffer-undo-list)
      (ann-test-settle)
      (should (equal '((3 3) (3 4)) (drawn)))
      (dotimes (_ 2)
        (ann-test-regenerate (buffer-string))
        (ann-refresh (current-buffer)))
      (should (equal '((3 3) (3 4)) (drawn))))))

(ert-deftest ann-the-list-shows-every-annotation-in-order ()
  (ann-test-with-two-buffers
    (ann-create b 1 7 "In b.")
    (ann-create a 8 15 "Edited.")
    (ann-create a 1 7 "First.")
    (with-current-buffer a
      (goto-char 9)
      (delete-char 1)
      (insert "a"))
    (ann-list)
    (should (string-match-p
             (rx "a-buf" (+ anything) "First." (+ anything) "line 1"
                 (+ anything) "outdated Edited." (+ anything) "-line 2"
                 (+ anything) "+lane 2"
                 (+ anything) "b-buf" (+ anything) "In b." (+ anything) "line 1")
             (with-current-buffer "*Annotations*"
               (buffer-substring-no-properties (point-min) (point-max)))))
    (with-current-buffer a
      (next-error nil t)
      (should (equal (list a 1) (list (window-buffer) (window-point))))
      (next-error)
      (should (equal (list a 8) (list (window-buffer) (window-point))))
      (next-error)
      (should (equal (list b 1) (list (window-buffer) (window-point)))))))

;;;; Commands

(ert-deftest ann-the-buffer-s-commands-act-on-its-current-annotations ()
  (ann-test-with-buffer (ann-test-lines 6)
    (let ((wide (ann-create (current-buffer) (ann-test-pos 2) (ann-test-pos 5) "Wide."))
          (narrow (ann-create (current-buffer) (ann-test-pos 3) (ann-test-pos 4)
                              "Narrow.")))
      (ann-create (current-buffer) (ann-test-pos 6) (ann-test-pos 7) "Outdated.")
      (goto-char (ann-test-pos 6 1))
      (insert "x")
      (goto-char (point-min))
      (dolist (line '(2 3 2))
        (ann-next)
        (should (= (ann-test-pos line) (point))))
      (ann-previous)
      (should (= (ann-test-pos 3) (point)))
      (cl-flet ((edit-at (line text)
                  (goto-char (ann-test-pos line))
                  (let* ((initial nil)
                         (ann-read-function (lambda (_prompt old _annotation callback)
                                              (setq initial old)
                                              (funcall callback text))))
                    (call-interactively #'ann-edit-at-point)
                    initial)))
        (should (equal "Narrow." (edit-at 3 "On line 3.")))
        (should (equal "Wide." (edit-at 4 "On line 4.")))
        (should-error (edit-at 6 "On line 6.") :type 'user-error))
      (should (equal '("On line 4." "On line 3.")
                     (mapcar #'ann-annotation-text (list wide narrow))))
      (let ((line-3 (ann-test-pos 3))
            (line-5 (ann-test-pos 5)))
        (narrow-to-region line-3 (point-max))
        (dotimes (_ 2)
          (ann-next)
          (should (= line-3 (point))))
        (narrow-to-region line-5 (point-max))
        (should-error (ann-next) :type 'user-error)))))

(ert-deftest ann-add-annotates-the-region-or-the-line-with-the-note-read ()
  (ann-test-with-buffer "one\ntwo\nthree\n"
    (let* ((commit nil)
           (ann-read-function (lambda (_prompt _initial _annotation callback)
                                (setq commit callback)))
           (transient-mark-mode t))
      (goto-char 6)
      (call-interactively #'ann-add)
      (funcall commit (propertize "  Note.\n" 'face 'bold))
      (should (equal "two\n" (ann-test-text (ann-get 1))))
      (should (equal-including-properties "Note." (ann-annotation-text (ann-get 1))))
      (should-error (funcall commit "Again."))
      (goto-char (point-max))
      (should-error (call-interactively #'ann-add) :type 'user-error)
      ;; The region's text changes while its note is written.
      (set-mark 1)
      (goto-char 3)
      (setq deactivate-mark nil)
      (call-interactively #'ann-add)
      (should deactivate-mark)
      (goto-char 2)
      (insert "x")
      (funcall commit "Region.")
      (should (equal "on" (ann-annotation-snapshot (ann-get 2))))
      (should (eq 'outdated (ann-status (ann-get 2))))
      (ann-add 1 4)
      (funcall commit " \n")
      (should (= 2 (length (ann-annotations)))))))

;;;; Export

(ert-deftest ann-export-writes-the-current-annotations-as-markdown ()
  (ann-test-with-buffer "(defun f ()\n  1)\n;; ````\n;; x\n"
    (emacs-lisp-mode)
    (rename-buffer "f.el" t)
    (ann-create (current-buffer) 1 (ann-test-pos 3) "Simplify.")
    (ann-create (current-buffer) (ann-test-pos 2 2) (ann-test-pos 2 3) "One.")
    (ann-create (current-buffer) (ann-test-pos 3) (ann-test-pos 4) "Fence.")
    (ann-create (current-buffer) (ann-test-pos 4) (ann-test-pos 5) "Outdated.")
    (goto-char (ann-test-pos 4 3))
    (insert "y")
    (should (equal (concat "## #1 · user · `f.el:1-2`\n\n"
                           "```elisp\n(defun f ()\n  1)\n```\n\n"
                           "Simplify.\n"
                           "\n"
                           "## #2 · user · `f.el:2`\n\n"
                           "```elisp\n1\n```\n\n"
                           "One.\n"
                           "\n"
                           "## #3 · user · `f.el:3`\n\n"
                           "`````elisp\n;; ````\n`````\n\n"
                           "Fence.\n")
                   (ann-export)))))

(ert-deftest ann-a-location-names-the-file-from-its-project-or-a-directory ()
  (ann-test-with-registry
    (let* ((root (file-name-as-directory (make-temp-file "ann-project" t)))
           (file (expand-file-name "lisp/x.el" root))
           (link (expand-file-name "link/" root))
           buffer)
      (unwind-protect
          (progn
            (make-directory (expand-file-name ".git" root))
            (make-directory (file-name-directory file))
            (make-symbolic-link (file-name-directory file) (directory-file-name link))
            (write-region "one\n" nil file)
            (setq buffer (find-file-noselect file))
            (let ((annotation (ann-create buffer 1 4 "Note.")))
              (with-current-buffer buffer
                (should (equal "lisp/x.el:1" (ann-anchor-location annotation)))
                (let ((ann-location-directory link))
                  (should (equal "x.el:1" (ann-anchor-location annotation)))))))
        (when buffer
          (kill-buffer buffer))
        (delete-directory root t)))))

(provide 'ann-tests)
;;; ann-tests.el ends here
