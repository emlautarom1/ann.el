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
       (dolist (name '("*Annotations*" "*ann-edit*"))
         (when-let* ((buffer (get-buffer name)))
           (kill-buffer buffer))))))

(defmacro ann-test-with-buffer (text &rest body)
  "Run BODY in a fresh buffer holding TEXT, with an empty registry."
  (declare (indent 1) (debug t))
  `(ann-test-with-registry
     (with-temp-buffer
       (insert ,text)
       (goto-char (point-min))
       ,@body)))

(defun ann-test-lines (n &optional replacements)
  "Return lines \"line 1\" to \"line N\".
REPLACEMENTS is an alist mapping a line's number to the text after
\"line \"."
  (mapconcat (lambda (i) (format "line %s\n" (alist-get i replacements i)))
             (number-sequence 1 n) ""))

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

(defun ann-test-header ()
  "Return the text of the only header in the current buffer."
  (let ((headers (ann-test-overlays 'ann--header)))
    (should (= 1 (length headers)))
    (substring-no-properties (overlay-get (car headers) 'before-string))))

(defun ann-test-reader (text)
  "Return a reader that answers TEXT at once."
  (lambda (_prompt _initial _annotation callback)
    (funcall callback text)))

;;;; Model

(ert-deftest ann-create-annotates-a-region ()
  (ann-test-with-buffer "alpha beta gamma\n"
    (let ((annotation (ann-create (current-buffer) 11 7 "Rename.")))
      (should (= 1 (ann-annotation-id annotation)))
      (should (eq 'user (ann-annotation-author annotation)))
      (should (eq 'active (ann-annotation-status annotation)))
      (should (equal "Rename." (ann-annotation-text annotation)))
      (should (equal "beta" (ann-annotation-snapshot annotation)))
      (should (equal "beta" (ann-test-text annotation)))
      (should (eq annotation (ann-get 1)))
      (should-not (ann-changed-p annotation)))))

(ert-deftest ann-ids-increase-and-are-never-reused ()
  (ann-test-with-buffer "alpha\n"
    (ann-delete (ann-create (current-buffer) 1 3 "First."))
    (should (= 2 (ann-annotation-id (ann-create (current-buffer) 1 3 "Second."))))
    (should-not (ann-get 1))))

(ert-deftest ann-create-refuses-an-undefined-author ()
  (ann-test-with-buffer "alpha\n"
    (should-error (ann-create (current-buffer) 1 3 "Note." 'nobody))
    (should (= 1 (ann-annotation-id (ann-create (current-buffer) 1 3 "Note."))))))

(ert-deftest ann-mutations-run-the-change-functions ()
  (ann-test-with-buffer "alpha\nbeta\n"
    (let* ((log nil)
           (ann-change-functions
            (cons (lambda (operation annotation)
                    (push (cons operation (ann-annotation-id annotation)) log))
                  (default-value 'ann-change-functions)))
           (annotation (ann-create (current-buffer) 1 3 "Note.")))
      (ann-edit annotation "Edited.")
      (ann-move annotation 7 9)
      (ann-resolve annotation)
      (ann-reopen annotation)
      (ann-delete annotation)
      (should (equal '((create . 1) (edit . 1) (move . 1) (resolve . 1)
                       (reopen . 1) (delete . 1))
                     (nreverse log))))))

(ert-deftest ann-edit-keeps-the-author-and-move-takes-a-new-snapshot ()
  (ann-test-with-buffer "alpha\nbeta\n"
    (let ((ann--authors (copy-alist ann--authors)))
      (ann-define-author 'tool)
      (let ((annotation (ann-create (current-buffer) 1 3 "Note." 'tool)))
        (ann-edit annotation "Edited.")
        (should (eq 'tool (ann-annotation-author annotation)))
        (ann-move annotation 7 11)
        (should (equal "beta" (ann-annotation-snapshot annotation)))))))

(ert-deftest ann-resolve-keeps-the-region ()
  (ann-test-with-buffer "alpha\n"
    (let ((annotation (ann-create (current-buffer) 1 3 "Note.")))
      (ann-resolve annotation)
      (should (eq 'resolved (ann-annotation-status annotation)))
      (should (equal "al" (ann-test-text annotation)))
      (ann-reopen annotation)
      (should (eq 'active (ann-annotation-status annotation))))))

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
            (ann-resolve (ann-create b 1 4 "b1"))
            (ann-create a 5 8 "a2" 'tool)
            (ann-create a 1 8 "a1 long")
            (ann-create a 1 4 "a1")
            (should (equal '("a1" "a1 long" "a2" "b1" "b2")
                           (mapcar #'ann-annotation-text (ann-annotations))))
            (should (equal '("b2")
                           (mapcar #'ann-annotation-text
                                   (ann-annotations :buffer b :status 'active))))
            (should (equal '("a2")
                           (mapcar #'ann-annotation-text
                                   (ann-annotations :author 'tool)))))
        (kill-buffer a)
        (kill-buffer b)))))

(ert-deftest ann-killing-a-buffer-deletes-its-annotations ()
  (ann-test-with-registry
    (let* ((buffer (generate-new-buffer "doomed"))
           (log nil)
           (ann-change-functions
            (cons (lambda (operation _) (push operation log))
                  (default-value 'ann-change-functions))))
      (with-current-buffer buffer
        (insert "alpha\n"))
      (ann-create buffer 1 3 "Note.")
      (kill-buffer buffer)
      (should-not (ann-annotations))
      (should (eq 'delete (car log))))))

(ert-deftest ann-a-buffer-killed-without-its-hooks-loses-its-annotations ()
  (ann-test-with-buffer "alpha\n"
    (let* ((log nil)
           (ann-change-functions
            (cons (lambda (operation annotation)
                    (push (cons operation (ann-annotation-id annotation)) log))
                  (default-value 'ann-change-functions))))
      (with-temp-buffer
        (insert "gone\n")
        (ann-create (current-buffer) 1 5 "Gone."))
      (ann-create (current-buffer) 1 6 "Here.")
      (should (equal '("Here.") (mapcar #'ann-annotation-text (ann-annotations))))
      (should (equal '(delete . 1) (car log)))
      (should-not (ann-get 1))
      (should (ann-get 2)))))

(ert-deftest ann-the-api-finds-broken-annotations-first ()
  (ann-test-with-buffer (ann-test-lines 5)
    (let ((last (ann-create (current-buffer) (ann-test-pos 4) (ann-test-pos 5)
                            "Last."))
          (first (ann-create (current-buffer) (ann-test-pos 2) (ann-test-pos 3)
                             "First.")))
      (ann-test-regenerate (ann-test-lines 5))
      (should (ann--broken-p first))
      (should (eq first (ann-get 2)))
      (should (= 2 (ann-test-line first)))
      (ann-test-regenerate (ann-test-lines 5))
      (should (equal (list first last) (ann-annotations)))
      (ann-test-regenerate (ann-test-lines 5))
      (goto-char (point-min))
      (ann-next)
      (should (= (ann-test-pos 2) (point)))
      (ann-test-regenerate (ann-test-lines 5))
      (goto-char (ann-test-pos 4 2))
      (should (eq last (ann--at-point))))))

;;;; Anchors

(ert-deftest ann-text-typed-at-either-edge-stays-outside ()
  (ann-test-with-buffer "alpha beta gamma\n"
    (let ((annotation (ann-create (current-buffer) 7 11 "Note.")))
      (goto-char 7)
      (insert "[")
      (goto-char (ann-annotation-end annotation))
      (insert "]")
      (should (equal "alpha [beta] gamma\n" (buffer-string)))
      (should (equal "beta" (ann-test-text annotation))))))

(ert-deftest ann-editing-the-region-makes-it-changed ()
  (ann-test-with-buffer "alpha beta gamma\n"
    (let ((annotation (ann-create (current-buffer) 7 11 "Note.")))
      (goto-char 8)
      (insert "e")
      (should (ann-changed-p annotation))
      (should (equal "beta" (ann-annotation-snapshot annotation))))))

(ert-deftest ann-undoing-a-deletion-restores-the-region-and-its-overlay ()
  (ann-test-with-buffer (ann-test-lines 5)
    (buffer-enable-undo)
    (let ((annotation (ann-create (current-buffer) (ann-test-pos 2)
                                  (ann-test-pos 4) "Note.")))
      (undo-boundary)
      (delete-region (ann-test-pos 1) (ann-test-pos 5))
      (primitive-undo 1 buffer-undo-list)
      (should (equal "line 2\nline 3\n" (ann-test-text annotation)))
      (ann-test-settle)
      (let ((region (car (ann-test-overlays 'ann-annotation))))
        (should (= (overlay-start region) (ann-test-pos 2)))
        (should (= (overlay-end region) (ann-test-pos 4)))))))

(ert-deftest ann-a-region-typed-over-is-placed-on-its-line ()
  (ann-test-with-buffer (ann-test-lines 9)
    (let ((annotation (ann-create (current-buffer) (ann-test-pos 5 5)
                                  (ann-test-pos 5 6) "Note.")))
      (goto-char (point-min))
      (insert "new\nnew\n")
      (let ((beg (marker-position (ann-annotation-beg annotation))))
        (delete-region beg (ann-annotation-end annotation))
        (goto-char beg)
        (insert "five"))
      (ann-test-settle)
      (should (= 7 (ann-test-line annotation)))
      (should (equal "line five\n" (ann-test-text annotation)))
      (should (ann-annotation-fallback annotation))
      (should (ann-changed-p annotation)))))

(ert-deftest ann-a-region-typed-over-with-the-same-text-is-found ()
  (ann-test-with-buffer (ann-test-lines 9)
    (let ((annotation (ann-create (current-buffer) (ann-test-pos 5 5)
                                  (ann-test-pos 5 6) "Note.")))
      (delete-region (ann-test-pos 5 5) (ann-test-pos 5 6))
      (goto-char (ann-test-pos 5 5))
      (insert "5")
      (ann-test-settle)
      (should (= (ann-test-pos 5 5) (ann-annotation-beg annotation)))
      (should (equal "5" (ann-test-text annotation)))
      (should-not (ann-annotation-fallback annotation)))))

(ert-deftest ann-a-file-buffer-reverts-delicately ()
  (ann-test-with-registry
    (let* ((file (make-temp-file "ann-test" nil ".txt" (ann-test-lines 30)))
           (buffer (find-file-noselect file)))
      (unwind-protect
          (with-current-buffer buffer
            (let ((annotation (ann-create buffer (ann-test-pos 15)
                                          (ann-test-pos 17) "Note.")))
              (fundamental-mode)
              (should (eq #'revert-buffer-insert-file-contents-delicately
                          revert-buffer-insert-file-contents-function))
              (with-temp-file file
                (insert (ann-test-lines 30 '((3 . "three")
                                             (28 . "twenty-eight")))))
              (revert-buffer t t t)
              (should (= 15 (ann-test-line annotation)))
              (should (equal "line 15\nline 16\n" (ann-test-text annotation)))))
        (kill-buffer buffer)
        (delete-file file)))))

(ert-deftest ann-the-hooks-survive-a-change-of-major-mode ()
  (ann-test-with-buffer (ann-test-lines 5)
    (let ((annotation (ann-create (current-buffer) (ann-test-pos 2)
                                  (ann-test-pos 3) "Note.")))
      (text-mode)
      (ann-test-regenerate (concat "new\n" (ann-test-lines 5)))
      (ann-test-settle)
      (should (= 3 (ann-test-line annotation))))))

(ert-deftest ann-the-last-annotation-deleted-removes-the-hooks ()
  (ann-test-with-buffer "alpha\n"
    (ann-delete (ann-create (current-buffer) 1 3 "Note."))
    (should-not (memq #'ann--after-change after-change-functions))))

;;;;; Finding a region again

(ert-deftest ann-a-regenerated-buffer-finds-its-regions-again ()
  (ann-test-with-buffer (ann-test-lines 9)
    (let ((annotation (ann-create (current-buffer) (ann-test-pos 4 2)
                                  (ann-test-pos 5 3) "Note.")))
      (ann-test-regenerate (concat "new 1\nnew 2\n" (ann-test-lines 9)))
      (ann-test-settle)
      (should (= 6 (ann-test-line annotation)))
      (should (equal "ne 4\nlin" (ann-test-text annotation)))
      (should-not (ann-changed-p annotation))
      (should-not (ann-annotation-fallback annotation)))))

(ert-deftest ann-context-tells-identical-quotes-apart ()
  (ann-test-with-buffer "a\nb\nc\nsame\nd\ne\nf\n"
    (let ((annotation (ann-create (current-buffer) (ann-test-pos 4)
                                  (ann-test-pos 5) "Note.")))
      (ann-test-regenerate "x\ny\nz\nsame\nw\nv\nu\na\nb\nc\nsame\nd\ne\nf\n")
      (ann-test-settle)
      (should (= 11 (ann-test-line annotation))))))

(ert-deftest ann-the-outer-context-may-change ()
  (ann-test-with-buffer "a\nb\nc\nsame\nd\ne\nf\n"
    (let ((annotation (ann-create (current-buffer) (ann-test-pos 4)
                                  (ann-test-pos 5) "Note.")))
      (ann-test-regenerate "new\nA\nB\nc\nsame\nd\nE\nF\n")
      (ann-test-settle)
      (should (= 5 (ann-test-line annotation)))
      (should-not (ann-annotation-fallback annotation)))))

(ert-deftest ann-the-inner-context-must-match ()
  (ann-test-with-buffer "a\nb\nc\nsame\nd\ne\nf\n"
    (let ((annotation (ann-create (current-buffer) (ann-test-pos 4)
                                  (ann-test-pos 5) "Note.")))
      (ann-test-regenerate "a\nb\nC\nsame\nd\ne\nf\n")
      (ann-test-settle)
      (should (ann-annotation-fallback annotation)))))

(ert-deftest ann-less-fuzz-beats-a-nearer-match ()
  (ann-test-with-buffer "a\nb\nc\nsame\nd\ne\nf\n"
    (let ((annotation (ann-create (current-buffer) (ann-test-pos 4)
                                  (ann-test-pos 5) "Note.")))
      (ann-test-regenerate "X\nY\nc\nsame\nd\nY\nX\na\nb\nc\nsame\nd\ne\nf\n")
      (ann-test-settle)
      (should (= 11 (ann-test-line annotation))))))

(ert-deftest ann-the-nearest-of-equal-matches-wins ()
  (let ((block "a\nb\nc\nsame\nd\ne\nf\n"))
    (ann-test-with-buffer block
      (let ((annotation (ann-create (current-buffer) (ann-test-pos 4)
                                    (ann-test-pos 5) "Note.")))
        (ann-test-regenerate (concat "new\n" block block))
        (ann-test-settle)
        (should (= 5 (ann-test-line annotation)))))))

(ert-deftest ann-a-lost-region-keeps-its-selectors ()
  (ann-test-with-buffer (ann-test-lines 9)
    (let ((annotation (ann-create (current-buffer) (ann-test-pos 5)
                                  (ann-test-pos 6) "Note.")))
      (ann-test-regenerate (ann-test-lines 9 '((5 . "V"))))
      (ann-test-settle)
      (should (ann-annotation-fallback annotation))
      (should (equal "line V\n" (ann-test-text annotation)))
      (ann-test-regenerate (concat "new\n" (ann-test-lines 9)))
      (ann-test-settle)
      (should-not (ann-annotation-fallback annotation))
      (should (= 6 (ann-test-line annotation))))))

(ert-deftest ann-selectors-are-taken-again-before-their-text-is-removed ()
  (ann-test-with-buffer (ann-test-lines 9)
    (let ((annotation (ann-create (current-buffer) (ann-test-pos 5)
                                  (ann-test-pos 6) "Note.")))
      (goto-char (point-min))
      (insert "new\nnew\n")
      (ann-test-regenerate (concat "new\nnew\n"
                                   (ann-test-lines 9 '((5 . "V")))))
      (ann-test-settle)
      (should (ann-annotation-fallback annotation))
      (should (equal "line V\n" (ann-test-text annotation))))))

(ert-deftest ann-a-buffer-refilled-with-other-text-keeps-its-annotations ()
  (ann-test-with-buffer (ann-test-lines 9)
    (let ((annotation (ann-create (current-buffer) (ann-test-pos 8)
                                  (ann-test-pos 9) "Note.")))
      (ann-test-regenerate "other\ntext\n")
      (ann-test-settle)
      (should (equal "text\n" (ann-test-text annotation)))
      (should (ann-changed-p annotation)))))

(ert-deftest ann-reanchor-finds-markers-left-in-no-buffer ()
  (ann-test-with-buffer (ann-test-lines 9)
    (let ((buffer (current-buffer))
          (annotation (ann-create (current-buffer) (ann-test-pos 5)
                                  (ann-test-pos 6) "Note.")))
      (with-temp-buffer
        (insert "new\n" (ann-test-lines 9))
        (buffer-swap-text buffer))
      (should-not (marker-buffer (ann-annotation-beg annotation)))
      (ann-reanchor buffer)
      (should (= 6 (ann-test-line annotation)))
      (should (= 1 (length (ann-test-overlays 'ann-annotation)))))))

(ert-deftest ann-reanchor-finds-every-annotation-of-a-buffer ()
  (ann-test-with-buffer (ann-test-lines 9)
    (let ((first (ann-create (current-buffer) (ann-test-pos 3)
                             (ann-test-pos 4) "First."))
          (second (ann-create (current-buffer) (ann-test-pos 7)
                              (ann-test-pos 8) "Second.")))
      (ann-test-regenerate (concat "new\n" (ann-test-lines 9)))
      (ann-reanchor (current-buffer))
      (should (= 4 (ann-test-line first)))
      (should (= 8 (ann-test-line second))))))

(ert-deftest ann-the-default-segment-can-cover-only-a-region ()
  (ann-test-with-buffer (ann-test-lines 20)
    (let ((beg (ann-test-pos 10 2))
          (end (ann-test-pos 11 3)))
      (pcase-let ((`(,segment) (ann-anchor-segments beg end)))
        (should (= 7 (ann-segment-line segment)))
        (should (= (ann-test-pos 7) (aref (ann-segment-starts segment) 0)))
        (should (= 8 (length (ann-segment-starts segment)))))
      (should (equal (ann--capture beg end (ann-anchor-segments))
                     (ann--capture beg end))))))

(ert-deftest ann-a-capture-around-a-region-is-the-whole-buffer-s ()
  (dolist (text '("" "one" "one\n" "\n\n" "a\nb\nc\nd\ne\nf\ng\nh\ni"
                  "a\n\nb\n\n\nc\nd\ne\nf\ng\n"))
    (with-temp-buffer
      (insert text)
      (let ((all (ann-anchor-segments)))
        (cl-loop for beg from (point-min) to (point-max) do
                 (cl-loop for end from beg to (point-max) do
                          (should (equal (ann--capture beg end all)
                                         (ann--capture beg end)))))))))

(ert-deftest ann-a-removal-captures-around-the-annotations-it-touches ()
  (ann-test-with-buffer (ann-test-lines 20)
    (let ((first (ann-create (current-buffer) (ann-test-pos 5) (ann-test-pos 6)
                             "First."))
          (second (ann-create (current-buffer) (ann-test-pos 8) (ann-test-pos 9)
                              "Second."))
          (calls nil))
      (cl-letf* ((segments (symbol-function 'ann-anchor-segments))
                 ((symbol-function 'ann-anchor-segments)
                  (lambda (&rest args)
                    (push (mapcar (lambda (pos) (line-number-at-pos pos t)) args)
                          calls)
                    (apply segments args))))
        (delete-region (ann-test-pos 5 2) (ann-test-pos 8 2)))
      (should (equal '((5 9)) calls))
      (should (ann-annotation-anchor first))
      (should (ann-annotation-anchor second)))))

;;;;; Providers

(define-derived-mode ann-test-scoped-mode special-mode "Scoped"
  "Lines \"SCOPE|text\"; each scope is a file numbered from line 1.")

(cl-defmethod ann-anchor-segments (&context (major-mode ann-test-scoped-mode)
                                            &optional _beg _end)
  "Return a segment for each run of lines of one scope."
  (let (segments)
    (save-excursion
      (goto-char (point-min))
      (while (re-search-forward "^\\([a-z][0-9]\\)|" nil t)
        (let ((scope (match-string 1))
              (starts (list (point))))
          (forward-line 1)
          (while (looking-at (concat (regexp-quote scope) "|"))
            (push (match-end 0) starts)
            (forward-line 1))
          (push (ann-segment-create :scope scope
                                    :starts (vconcat (nreverse starts)))
                segments))))
    (nreverse segments)))

(cl-defmethod ann-anchor-scope-rank (wanted found
                                            &context (major-mode ann-test-scoped-mode))
  "Rank FOUND 0 when it is WANTED, and 1 when only its digit differs."
  (cond ((equal wanted found) 0)
        ((eq (aref wanted 0) (aref found 0)) 1)))

(defmacro ann-test-with-scoped (text &rest body)
  "Run BODY in a fresh `ann-test-scoped-mode' buffer holding TEXT."
  (declare (indent 1) (debug t))
  `(ann-test-with-buffer ,text
     (ann-test-scoped-mode)
     (let ((inhibit-read-only t))
       ,@body)))

(ert-deftest ann-a-region-has-a-selector-for-each-segment-it-covers ()
  (ann-test-with-scoped "a1|one\na1|two\nb1|three\n"
    (let ((annotation (ann-create (current-buffer) (ann-test-pos 2)
                                  (ann-test-pos 3 5) "Note.")))
      (should (equal '(("a1" ("two") 0 7) ("b1" ("three") 0 5))
                     (mapcar (lambda (selector)
                               (list (ann--selector-scope selector)
                                     (ann--selector-quote selector)
                                     (ann--selector-beg-col selector)
                                     (ann--selector-end-col selector)))
                             (ann-annotation-anchor annotation)))))))

(ert-deftest ann-a-region-outside-every-segment-is-refused ()
  (ann-test-with-scoped "header\na1|one\n"
    (should-error (ann-create (current-buffer) 1 4 "Note.") :type 'user-error)))

(ert-deftest ann-a-worse-scope-is-used-and-a-skipped-one-is-not ()
  (ann-test-with-scoped "a1|x\na1|foo\na1|y\n"
    (let ((annotation (ann-create (current-buffer) (ann-test-pos 2)
                                  (ann-test-pos 3) "Note.")))
      (ann-test-regenerate "b1|x\nb1|foo\nb1|y\na2|x\na2|foo\na2|y\n")
      (ann-reanchor (current-buffer))
      (should (equal "a2|foo\n" (ann-test-text annotation)))
      (should (= 5 (ann-test-line annotation)))
      (should (equal '("a2") (mapcar #'ann--selector-scope
                                     (ann-annotation-anchor annotation)))))))

(ert-deftest ann-the-best-ranked-scope-beats-a-nearer-match ()
  (ann-test-with-scoped "a1|x\na1|foo\na1|y\n"
    (let ((annotation (ann-create (current-buffer) (ann-test-pos 2)
                                  (ann-test-pos 3) "Note.")))
      (ann-test-regenerate "a2|x\na2|foo\na2|y\na1|x\na1|foo\na1|y\n")
      (ann-reanchor (current-buffer))
      (should (equal "a1|foo\n" (ann-test-text annotation)))
      (should-not (ann-changed-p annotation)))))

(ert-deftest ann-a-removal-before-a-mode-is-set-up-keeps-the-selectors ()
  (ann-test-with-scoped "a1|x\na1|foo\na1|y\n"
    (let ((annotation (ann-create (current-buffer) (ann-test-pos 2)
                                  (ann-test-pos 3) "Note.")))
      (kill-all-local-variables)
      (ann--before-change (point-min) (point-max))
      (should (equal '("a1") (mapcar #'ann--selector-scope
                                     (ann-annotation-anchor annotation)))))))

(ert-deftest ann-a-removal-after-a-change-of-mode-takes-its-selectors ()
  (ann-test-with-scoped "a1|x\na1|foo\na1|y\n"
    (let ((annotation (ann-create (current-buffer) (ann-test-pos 2)
                                  (ann-test-pos 3) "Note.")))
      (text-mode)
      (ann--before-change (ann-test-pos 2) (ann-test-pos 3))
      (should (equal '((nil ("a1|foo")))
                     (mapcar (lambda (selector)
                               (list (ann--selector-scope selector)
                                     (ann--selector-quote selector)))
                             (ann-annotation-anchor annotation)))))))

(ert-deftest ann-a-scope-that-is-gone-falls-back-to-the-first-line ()
  (ann-test-with-scoped "a1|foo\n"
    (let ((annotation (ann-create (current-buffer) 1 (point-max) "Note.")))
      (ann-test-regenerate "header\nb1|foo\n")
      (ann-reanchor (current-buffer))
      (should (equal "header\n" (ann-test-text annotation)))
      (should (ann-annotation-fallback annotation)))))

;;;; Views

(ert-deftest ann-an-annotation-is-drawn-as-a-region-and-a-header ()
  (ann-test-with-buffer "  alpha beta\n"
    (ann-create (current-buffer) 9 13 "Rename\nit.")
    (let ((region (car (ann-test-overlays 'ann-annotation)))
          (header (car (ann-test-overlays 'ann--header))))
      (should (eq 'ann-region (overlay-get region 'face)))
      (should (= 9 (overlay-start region)))
      (should (numberp (overlay-get region 'priority)))
      (should (= 1 (overlay-start header) (overlay-end header)))
      (should (equal "  Rename\n  it.\n" (ann-test-header)))
      (should (eq 'ann-header (get-text-property
                               3 'face (overlay-get header 'before-string)))))))

(ert-deftest ann-annotations-starting-on-one-line-share-a-header ()
  (ann-test-with-buffer "alpha beta\n"
    (ann-create (current-buffer) 7 11 "Second.")
    (ann-create (current-buffer) 1 6 "First.")
    (should (equal "First.\nSecond.\n" (ann-test-header)))))

(ert-deftest ann-an-author-labels-and-styles-its-notes ()
  (ann-test-with-buffer "alpha\n"
    (let ((ann--authors (copy-alist ann--authors)))
      (ann-define-author 'tool :label "tool" :header-face 'bold
                         :region-face 'italic)
      (ann-create (current-buffer) 1 6 "Hi." 'tool)
      (should (equal "tool: Hi.\n" (ann-test-header)))
      (should (eq 'italic (overlay-get (car (ann-test-overlays 'ann-annotation))
                                       'face))))))

(ert-deftest ann-resolved-annotations-are-not-drawn ()
  (ann-test-with-buffer "alpha\n"
    (let ((annotation (ann-create (current-buffer) 1 6 "Note.")))
      (ann-resolve annotation)
      (should-not (ann-test-overlays 'ann--view))
      (ann-reopen annotation)
      (should (= 2 (length (ann-test-overlays 'ann--view)))))))

(ert-deftest ann-toggle-display-hides-and-shows-the-annotations ()
  (ann-test-with-buffer "alpha\nbeta\n"
    (ann-create (current-buffer) 1 6 "Note.")
    (ann-toggle-display)
    (should-not (ann-test-overlays 'ann--view))
    (should (= 1 (length (ann-annotations))))
    (ann-toggle-display)
    (should (ann-test-overlays 'ann--view))
    (ann-toggle-display)
    (let ((ann-read-function (ann-test-reader "Another.")))
      (ann-add 7 11))
    (should (= 2 (length (ann-test-overlays 'ann-annotation))))))

(ert-deftest ann-a-header-follows-its-line ()
  (ann-test-with-buffer "alpha\nbeta\n"
    (ann-create (current-buffer) 7 11 "Note.")
    (goto-char 7)
    (insert "\n")
    (ann-test-settle)
    (should (= 8 (overlay-start (car (ann-test-overlays 'ann--header)))))))

(ert-deftest ann-many-annotations-changed-at-once-are-drawn-once ()
  (ann-test-with-registry
    (let ((buffer (generate-new-buffer "many"))
          (draws 0)
          (renders 0))
      (with-current-buffer buffer
        (insert (ann-test-lines 5))
        (dotimes (i 3)
          (ann-create buffer (ann-test-pos (1+ i)) (ann-test-pos (+ 2 i)) "Note.")))
      (ann-list)
      (cl-letf* ((draw (symbol-function 'ann--draw))
                 (render (symbol-function 'ann--list-render))
                 ((symbol-function 'ann--draw)
                  (lambda (buffer) (cl-incf draws) (funcall draw buffer)))
                 ((symbol-function 'ann--list-render)
                  (lambda () (cl-incf renders) (funcall render))))
        (ann-reanchor buffer)
        (should (equal '(1 1) (list draws renders)))
        (kill-buffer buffer)
        (should (equal '(2 2) (list draws renders))))
      (should-not (ann-annotations)))))

(ert-deftest ann-buffers-found-again-together-render-the-list-once ()
  (ann-test-with-two-buffers
    (dolist (buffer (list a b))
      (ann-create buffer 1 7 "Note."))
    (ann-list)
    (let ((renders 0))
      (cl-letf* ((render (symbol-function 'ann--list-render))
                 ((symbol-function 'ann--list-render)
                  (lambda () (cl-incf renders) (funcall render))))
        (dolist (buffer (list a b))
          (with-current-buffer buffer
            (ann-test-regenerate (ann-test-lines 4))))
        (ann-export)
        (should (= 1 renders))
        (dolist (buffer (list a b))
          (with-current-buffer buffer
            (ann-test-regenerate (ann-test-lines 4))))
        (ann-test-settle)
        (should (= 2 renders))))))

(ert-deftest ann-a-regenerated-buffer-does-not-accumulate-overlays ()
  (ann-test-with-buffer (ann-test-lines 5)
    (ann-create (current-buffer) (ann-test-pos 2) (ann-test-pos 3) "Note.")
    (dotimes (_ 3)
      (ann-test-regenerate (ann-test-lines 5))
      (ann-test-settle))
    (should (= 2 (length (ann-test-overlays 'ann--view))))))

;;;; The list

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

(defun ann-test-list ()
  "Return the text of the list."
  (with-current-buffer "*Annotations*"
    (buffer-substring-no-properties (point-min) (point-max))))

(ert-deftest ann-list-groups-the-annotations-by-buffer ()
  (ann-test-with-two-buffers
    (ann-create b 1 7 "Third.")
    (ann-create a 8 22 "Second.")
    (ann-create a 1 7 "First.\nMore.")
    (ann-list)
    (should (equal (concat "a-buf (2)\n"
                           "  #3 1 user: First.\n"
                           "    More.\n"
                           "  #2 2-3 user: Second.\n"
                           "\n"
                           "b-buf (1)\n"
                           "  #1 1 user: Third.\n")
                   (ann-test-list)))))

(ert-deftest ann-list-flags-changed-and-hides-resolved-annotations ()
  (ann-test-with-two-buffers
    (let ((changed (ann-create a 1 7 "Changed.")))
      (ann-resolve (ann-create b 1 7 "Resolved."))
      (with-current-buffer a
        (goto-char 2)
        (insert "x"))
      (ann-list)
      (should (ann-changed-p changed))
      (should (equal "a-buf (1)\n  #1 1 user changed: Changed.\n" (ann-test-list)))
      (with-current-buffer "*Annotations*"
        (ann-list-toggle-resolved)
        (should (string-search "#2 1 user: Resolved." (ann-test-list)))
        (should (member :strike-through
                        (flatten-tree (get-text-property
                                       (ann--list-find (ann-get 2)) 'face))))))))

(ert-deftest ann-list-keeps-point-on-its-annotation ()
  (ann-test-with-two-buffers
    (ann-create a 1 7 "First.")
    (ann-create a 8 14 "Second.")
    (ann-list)
    (with-current-buffer "*Annotations*"
      (ann-list-next 2)
      (should (eq (ann-get 2) (get-text-property (point) 'ann-annotation)))
      (ann-create a 1 3 "Before.")
      (should (eq (ann-get 2) (get-text-property (point) 'ann-annotation))))))

(ert-deftest ann-list-visits-and-acts-on-the-entry-at-point ()
  (ann-test-with-two-buffers
    (ann-create a 8 14 "First.")
    (ann-list)
    (with-current-buffer "*Annotations*"
      (ann-list-next)
      (ann-resolve-at-point (ann--at-point))
      (should (eq 'resolved (ann-annotation-status (ann-get 1))))
      (ann-list-toggle-resolved)
      (goto-char (ann--list-find (ann-get 1)))
      (ann-list-visit))
    (should (equal (list a 8) (list (window-buffer) (window-point))))))

(ert-deftest ann-next-error-steps-through-annotations-across-buffers ()
  (ann-test-with-two-buffers
    (ann-create b 1 7 "Third.")
    (ann-create a 8 14 "Second.")
    (ann-create a 1 7 "First.")
    (ann-list)
    (with-current-buffer a
      (next-error nil t)
      (should (equal (list a 1) (list (window-buffer) (window-point))))
      (next-error)
      (should (equal (list a 8) (list (window-buffer) (window-point))))
      (next-error)
      (should (equal (list b 1) (list (window-buffer) (window-point))))
      (should-error (next-error)))))

;;;; Navigation

(ert-deftest ann-next-and-previous-wrap-around ()
  (ann-test-with-buffer (ann-test-lines 5)
    (ann-create (current-buffer) (ann-test-pos 2) (ann-test-pos 3) "First.")
    (ann-create (current-buffer) (ann-test-pos 4) (ann-test-pos 5) "Second.")
    (ann-next)
    (should (= (ann-test-pos 2) (point)))
    (ann-next)
    (should (= (ann-test-pos 4) (point)))
    (ann-next)
    (should (= (ann-test-pos 2) (point)))
    (ann-previous)
    (should (= (ann-test-pos 4) (point)))))

(ert-deftest ann-next-stays-in-the-narrowed-region ()
  (ann-test-with-buffer (ann-test-lines 5)
    (ann-create (current-buffer) (ann-test-pos 2) (ann-test-pos 3) "First.")
    (ann-create (current-buffer) (ann-test-pos 4) (ann-test-pos 5) "Second.")
    (narrow-to-region (point-min) (ann-test-pos 3))
    (ann-next)
    (should (= (ann-test-pos 2) (point)))
    (ann-next)
    (should (= (ann-test-pos 2) (point)))
    (narrow-to-region (ann-test-pos 5) (point-max))
    (should-error (ann-next) :type 'user-error)))

;;;; Input

(ert-deftest ann-add-annotates-the-region-or-the-line ()
  (ann-test-with-buffer "one\ntwo\n"
    (let ((ann-read-function (ann-test-reader "  Note.\n"))
          (transient-mark-mode t))
      (goto-char 6)
      (call-interactively #'ann-add)
      (should (equal "two\n" (ann-test-text (ann-get 1))))
      (should (equal "Note." (ann-annotation-text (ann-get 1))))
      (set-mark 1)
      (goto-char 3)
      (call-interactively #'ann-add)
      (should (equal "on" (ann-test-text (ann-get 2))))
      (should deactivate-mark))))

(ert-deftest ann-add-ignores-a-blank-note ()
  (ann-test-with-buffer "one\n"
    (let ((ann-read-function (ann-test-reader " \n")))
      (ann-add 1 4)
      (should-not (ann-annotations)))))

(ert-deftest ann-add-finds-its-region-again-if-rebuilt-while-writing ()
  (ann-test-with-buffer (ann-test-lines 5)
    (let* ((commit nil)
           (ann-read-function (lambda (_prompt _initial _annotation callback)
                                (setq commit callback))))
      (ann-add (ann-test-pos 3) (ann-test-pos 4))
      (ann-test-regenerate (concat "new\n" (ann-test-lines 5)))
      (funcall commit "Note.")
      (should (= 4 (ann-test-line (ann-get 1)))))))

(ert-deftest ann-add-commits-a-note-once ()
  (ann-test-with-buffer "one\n"
    (let* ((commit nil)
           (ann-read-function (lambda (_prompt _initial _annotation callback)
                                (setq commit callback))))
      (ann-add 1 4)
      (funcall commit "First.")
      (should-error (funcall commit "Second."))
      (should (equal '(1) (mapcar #'ann-annotation-id (ann-annotations))))
      (ann-delete (ann-get 1))
      (should (zerop (hash-table-count ann--registry))))))

(ert-deftest ann-add-keeps-the-text-a-note-was-written-about ()
  (ann-test-with-buffer "alpha\nbeta\ngamma\n"
    (let* ((commit nil)
           (ann-read-function (lambda (_prompt _initial _annotation callback)
                                (setq commit callback))))
      (ann-add 7 12)
      (ann-test-regenerate "other\ntext\nhere\n")
      (funcall commit "Note.")
      (let ((annotation (ann-get 1)))
        (should (equal "beta\n" (ann-annotation-snapshot annotation)))
        (should (ann-annotation-fallback annotation))
        (should (ann-changed-p annotation))))))

(ert-deftest ann-edit-at-point-starts-from-the-old-note ()
  (ann-test-with-buffer "alpha\n"
    (let* ((initial nil)
           (ann-read-function (lambda (_prompt old _annotation callback)
                                (setq initial old)
                                (funcall callback "New."))))
      (ann-create (current-buffer) 1 6 "Old.")
      (goto-char 3)
      (call-interactively #'ann-edit-at-point)
      (should (equal "Old." initial))
      (should (equal "New." (ann-annotation-text (ann-get 1)))))))

(ert-deftest ann-the-edit-buffer-commits-and-aborts ()
  (ann-test-with-buffer "one\ntwo\n"
    (let ((ann-read-function #'ann-read-edit-buffer)
          (source (current-buffer)))
      (set-window-buffer nil source)
      (ann-add 1 4)
      (with-current-buffer "*ann-edit*"
        (should (derived-mode-p 'text-mode))
        (should ann-edit-mode)
        (should (seq-some (lambda (overlay)
                            (string-prefix-p "Note on "
                                             (or (overlay-get overlay 'before-string)
                                                 "")))
                          (overlays-in (point-min) (point-min))))
        (should (seq-some (lambda (overlay) (eq 'ann-region (overlay-get overlay 'face)))
                          (with-current-buffer source (overlays-in 1 4))))
        (insert "Written.")
        (ann-edit-commit))
      (should-not (get-buffer "*ann-edit*"))
      (should (eq source (window-buffer)))
      (should (equal "Written." (ann-annotation-text (ann-get 1))))
      (should-not (seq-some (lambda (overlay)
                              (and (eq 'ann-region (overlay-get overlay 'face))
                                   (not (overlay-get overlay 'ann--view))))
                            (overlays-in 1 4)))
      (ann-add 5 8)
      (with-current-buffer "*ann-edit*"
        (insert "Dropped.")
        (ann-edit-abort))
      (should (= 1 (length (ann-annotations)))))))

(ert-deftest ann-the-inline-reader-draws-the-note-as-it-is-typed ()
  (ann-test-with-buffer "  one\n"
    (let ((ann-read-function #'ann-read-inline)
          (source (current-buffer))
          (preview nil))
      (cl-letf (((symbol-function 'read-string)
                 (lambda (&rest _)
                   (with-temp-buffer
                     (run-hooks 'minibuffer-setup-hook)
                     (insert "Typed")
                     (setq preview
                           (with-current-buffer source
                             (seq-some (lambda (overlay)
                                         (overlay-get overlay 'before-string))
                                       (overlays-in 1 1))))
                     "Typed"))))
        (ann-add 1 7))
      (should (equal "  Typed\n" (substring-no-properties preview)))
      (should (equal "  Typed\n" (ann-test-header))))))

(ert-deftest ann-the-readers-draw-in-the-author-s-style ()
  (ann-test-with-buffer "one\n"
    (let ((ann--authors (copy-alist ann--authors))
          (source (current-buffer))
          (preview nil))
      (ann-define-author 'tool :label "tool" :header-face 'bold
                         :region-face 'italic)
      (ann-create source 1 4 "Old." 'tool)
      (cl-letf (((symbol-function 'read-string)
                 (lambda (&rest _)
                   (with-temp-buffer
                     (run-hooks 'minibuffer-setup-hook)
                     (insert "Typed")
                     (setq preview
                           (with-current-buffer source
                             (seq-some (lambda (overlay)
                                         (unless (overlay-get overlay 'ann--view)
                                           (overlay-get overlay 'before-string)))
                                       (overlays-in 1 1))))
                     "Typed"))))
        (let ((ann-read-function #'ann-read-inline))
          (ann-edit-at-point (ann-get 1))))
      (should (equal "tool: Typed\n" (substring-no-properties preview)))
      (should (eq 'bold (get-text-property 0 'face preview)))
      (let ((ann-read-function #'ann-read-edit-buffer))
        (set-window-buffer nil source)
        (ann-edit-at-point (ann-get 1))
        (should (seq-some (lambda (overlay)
                            (and (eq 'italic (overlay-get overlay 'face))
                                 (not (overlay-get overlay 'ann--view))))
                          (with-current-buffer source (overlays-in 1 4))))
        (with-current-buffer "*ann-edit*"
          (ann-edit-abort))))))

(ert-deftest ann-the-edit-buffer-survives-a-change-of-major-mode ()
  (ann-test-with-buffer "one\ntwo\n"
    (let ((ann-read-function #'ann-read-edit-buffer)
          (source (current-buffer)))
      (set-window-buffer nil source)
      (ann-add 1 4)
      (with-current-buffer "*ann-edit*"
        (prog-mode)
        (should ann-edit-mode)
        (should (eq #'ann-edit-commit (key-binding (kbd "C-c C-c"))))
        (should header-line-format)
        (insert "Written.")
        (ann-edit-commit))
      (should (equal "Written." (ann-annotation-text (ann-get 1))))
      (ann-add 5 8)
      (with-current-buffer "*ann-edit*"
        (prog-mode)
        (kill-buffer))
      (should-not (seq-some (lambda (overlay)
                              (and (overlay-get overlay 'face)
                                   (not (overlay-get overlay 'ann--view))))
                            (overlays-in 5 8))))))

(ert-deftest ann-the-edit-commands-need-a-note-being-written ()
  (with-temp-buffer
    (ann-edit-mode)
    (insert "Unsaved.")
    (should-error (ann-edit-commit) :type 'user-error)
    (should (buffer-live-p (current-buffer)))))

(ert-deftest ann-a-note-is-stored-without-text-properties ()
  (ann-test-with-buffer "one\n"
    (let ((ann-read-function (ann-test-reader (propertize "Note." 'face 'bold))))
      (ann-add 1 4)
      (should-not (text-properties-at 0 (ann-annotation-text (ann-get 1)))))))

;;;; Export

(ert-deftest ann-export-writes-markdown ()
  (ann-test-with-buffer "(defun f ()\n  1)\n"
    (emacs-lisp-mode)
    (rename-buffer "f.el" t)
    (ann-create (current-buffer) 1 (point-max) "Simplify.")
    (ann-create (current-buffer) 15 16 "One.")
    (should (equal (concat "## #1 · user · `f.el:1-2`\n\n"
                           "```elisp\n(defun f ()\n  1)\n```\n\n"
                           "Simplify.\n"
                           "\n"
                           "## #2 · user · `f.el:2`\n\n"
                           "```elisp\n1\n```\n\n"
                           "One.\n")
                   (ann-export)))))

(ert-deftest ann-export-quotes-the-snapshot ()
  (ann-test-with-buffer "alpha\n"
    (text-mode)
    (rename-buffer "notes" t)
    (ann-create (current-buffer) 1 6 "Note.")
    (goto-char 1)
    (insert "x")
    (should (string-search "```text\nalpha\n```" (ann-export)))))

(define-derived-mode ann-test-lang-ts-mode text-mode "Lang"
  "A mode whose name ends as tree-sitter modes' do.")

(ert-deftest ann-export-tags-the-text-with-its-mode ()
  (with-temp-buffer
    (ann-test-lang-ts-mode)
    (should (equal "ann-test-lang" (ann-anchor-language)))
    (lisp-interaction-mode)
    (should (equal "elisp" (ann-anchor-language)))))

(ert-deftest ann-export-fences-are-longer-than-any-backticks ()
  (ann-test-with-buffer "a ```` b\n"
    (ann-create (current-buffer) 1 9 "Note.")
    (should (string-search "\n`````fundamental\na ```` b\n`````\n" (ann-export)))))

(ert-deftest ann-location-is-relative-to-the-project ()
  (ann-test-with-registry
    (let* ((root (file-name-as-directory (make-temp-file "ann-project" t)))
           (file (expand-file-name "lisp/x.el" root))
           buffer)
      (unwind-protect
          (progn
            (make-directory (expand-file-name ".git" root))
            (make-directory (file-name-directory file))
            (write-region "one\n" nil file)
            (setq buffer (find-file-noselect file))
            (let ((annotation (ann-create buffer 1 4 "Note.")))
              (with-current-buffer buffer
                (should (equal "lisp/x.el:1" (ann-anchor-location annotation)))
                (let ((ann-location-directory (file-name-directory file)))
                  (should (equal "x.el:1" (ann-anchor-location annotation)))))))
        (when buffer
          (kill-buffer buffer))
        (delete-directory root t)))))

(ert-deftest ann-a-location-directory-names-files-by-their-true-names ()
  (let* ((base (file-name-as-directory (make-temp-file "ann-links" t)))
         (real (expand-file-name "real/" base))
         (link (expand-file-name "link" base)))
    (unwind-protect
        (progn
          (make-directory real)
          (make-symbolic-link real link)
          (let ((ann-location-directory real))
            (should (equal "f.txt" (ann-location-file-name
                                    (expand-file-name "link/f.txt" base))))
            (should (equal "../g.txt" (ann-location-file-name
                                       (expand-file-name "g.txt" base))))))
      (delete-directory base t))))

(ert-deftest ann-copy-and-write-export-the-active-annotations ()
  (ann-test-with-two-buffers
    (ann-create a 1 7 "In a.")
    (ann-create b 1 7 "In b.")
    (ann-resolve (ann-create b 8 14 "Resolved."))
    (with-current-buffer a
      (ann-copy)
      (should (equal (ann-export (ann-annotations :status 'active))
                     (current-kill 0)))
      (ann-copy t)
      (should (equal (ann-export (list (ann-get 1))) (current-kill 0))))
    (let ((file (make-temp-file "ann-export")))
      (unwind-protect
          (progn
            (ann-write file)
            (should (equal (ann-export)
                           (with-temp-buffer
                             (insert-file-contents file)
                             (buffer-string)))))
        (delete-file file)))))

(ert-deftest ann-export-and-visit-find-broken-annotations-first ()
  (ann-test-with-buffer (ann-test-lines 5)
    (rename-buffer "lines" t)
    (set-window-buffer nil (current-buffer))
    (let ((annotation (ann-create (current-buffer) (ann-test-pos 2)
                                  (ann-test-pos 3) "Note."))
          (buffer (current-buffer)))
      (ann-test-regenerate (concat "new\n" (ann-test-lines 5)))
      (should (ann--broken-p annotation))
      (should (string-search "`lines:3`" (ann-export)))
      (ann-test-regenerate (concat "new\nnew\n" (ann-test-lines 5)))
      (ann-list)
      (with-current-buffer "*Annotations*"
        (goto-char (ann--list-find annotation))
        (ann-list-visit))
      (should (equal (list buffer (with-current-buffer buffer (ann-test-pos 4)))
                     (list (window-buffer) (window-point)))))))

(ert-deftest ann-the-list-cannot-be-annotated ()
  (ann-test-with-buffer "one\n"
    (ann-create (current-buffer) 1 4 "Note.")
    (ann-list)
    (with-current-buffer "*Annotations*"
      (should-error (ann-add (point-min) (point-max)) :type 'user-error))))

(provide 'ann-tests)
;;; ann-tests.el ends here
