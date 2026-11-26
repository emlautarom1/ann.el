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
         (ann--settle-timer nil)
         (ann--recolor-timer nil))
     (unwind-protect (progn ,@body)
       (dolist (timer (list ann--settle-timer ann--recolor-timer))
         (when timer
           (cancel-timer timer)))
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

(defun ann-test-recolor ()
  "Let the recoloring that follows a change of colors run."
  (should ann--recolor-timer)
  (accept-process-output nil 0.001)
  (should-not ann--recolor-timer))

(defun ann-test-overlays (property)
  "Return the overlays of ann.el in the current buffer having PROPERTY."
  (seq-filter (lambda (overlay)
                (and (overlay-get overlay 'ann--view)
                     (overlay-get overlay property)))
              (overlays-in (point-min) (point-max))))

(defun ann-test-visible (string)
  "Return STRING as it shows: a bar as ▌, an aligning space as spaces."
  (let ((column 0)
        (shown nil))
    (dotimes (i (length string))
      (let ((char (aref string i)))
        (pcase (get-text-property i 'display string)
          (`(space :width ,_)
           (push "▌" shown)
           (cl-incf column))
          (`(space :align-to (,to . width))
           (push (make-string (max 0 (- to column)) ?\s) shown)
           (setq column (max column to)))
          (_
           (push (string char) shown)
           (setq column (if (eq char ?\n) 0 (1+ column)))))))
    (apply #'concat (nreverse shown))))

(defun ann-test-header-string ()
  "Return the string of the only header in the current buffer."
  (let ((headers (ann-test-overlays 'ann--header)))
    (should (= 1 (length headers)))
    (overlay-get (car headers) 'before-string)))

(defun ann-test-header ()
  "Return the only header in the current buffer, as it shows."
  (ann-test-visible (ann-test-header-string)))

(defun ann-test-face (string position attribute)
  "Return ATTRIBUTE of the face at POSITION in STRING."
  (plist-get (get-text-property position 'face string) attribute))

(defun ann-test-tint ()
  "Return the background of the only region overlay in the current buffer."
  (let ((regions (ann-test-overlays 'ann-annotation)))
    (should (= 1 (length regions)))
    (plist-get (overlay-get (car regions) 'face) :background)))

(defun ann-test-colors (background foreground)
  "Make BACKGROUND and FOREGROUND the colors of the current buffer."
  (face-remap-add-relative 'default :background background
                           :foreground foreground))

(defface ann-test-red '((t :foreground "#ff0000"))
  "An author's color in the tests."
  :group 'ann)

(defface ann-test-yellow '((t :foreground "#ffff00"))
  "An author's color in the tests."
  :group 'ann)

(defface ann-test-white '((t :foreground "#ffffff"))
  "An author's color in the tests."
  :group 'ann)

(defface ann-test-blue '((t :foreground "#0000ee"))
  "An author's color in the tests."
  :group 'ann)

(defface ann-test-dark '((t :background "#102030"))
  "A background in the tests."
  :group 'ann)

(define-derived-mode ann-test-rewriting-mode fundamental-mode "Rewriting"
  "A major mode that rewrites its buffer when turned on."
  (save-excursion
    (goto-char (point-min))
    (insert "rewritten ")))

(defun ann-test-reader (text)
  "Return a reader that answers TEXT at once."
  (lambda (_prompt _initial _annotation callback)
    (funcall callback text)))

(defun ann-test-list ()
  "Return the text of the list, as it shows."
  (with-current-buffer "*Annotations*"
    (ann-test-visible (buffer-string))))

(defun ann-test-list-faces (text)
  "Return the faces of the first TEXT in the list, flattened."
  (with-current-buffer "*Annotations*"
    (save-excursion
      (goto-char (point-min))
      (search-forward text)
      (cl-loop for pos from (match-beginning 0) below (match-end 0)
               append (flatten-tree (get-text-property pos 'face))))))

(defun ann-test-list-row ()
  "Return the row of the list at point."
  (buffer-substring-no-properties (pos-bol) (pos-eol)))

(defun ann-test-after-autoloads (form)
  "Return the value of FORM in an Emacs that has loaded only ann's autoloads.
They are generated from ann's directory as package.el does, and that
Emacs shares this one's `load-path'."
  (let* ((dir (make-temp-file "ann-autoloads" t))
         (file (expand-file-name "ann-autoloads.el" dir)))
    (unwind-protect
        (let ((inhibit-message t))
          (loaddefs-generate (file-name-directory (locate-library "ann"))
                             file)
          (with-temp-buffer
            (should (zerop (call-process
                            (expand-file-name invocation-name invocation-directory)
                            nil '(t nil) nil "-Q" "--batch" "--eval"
                            (prin1-to-string
                             `(progn (setq load-path ',load-path)
                                     (load ,file nil t)
                                     (prin1 ,form))))))
            (car (read-from-string (buffer-string)))))
      (delete-directory dir t))))

;;;; Model

(ert-deftest ann-create-annotates-a-region ()
  (ann-test-with-buffer "alpha beta gamma\n"
    (let ((annotation (ann-create (current-buffer) 11 7 "Rename.")))
      (should (= 1 (ann-annotation-id annotation)))
      (should (eq 'user (ann-annotation-author annotation)))
      (should (eq 'current (ann-status annotation)))
      (should (equal "Rename." (ann-annotation-text annotation)))
      (should (equal "beta" (ann-annotation-snapshot annotation)))
      (should (equal "beta" (ann-test-text annotation)))
      (should (eq annotation (ann-get 1))))))

(ert-deftest ann-create-records-the-neighboring-lines ()
  (ann-test-with-buffer "a\nb\nc\nd\ne\n"
    (let ((ann-context-lines 2))
      (pcase-dolist (`(,beg ,end ,above ,below)
                     '((5 7 ("b" "a") ("d" "e")) (5 6 ("b" "a") ("d" "e"))
                       (3 5 ("a") ("c" "d")) (1 2 nil ("b" "c"))
                       (7 11 ("c" "b") nil)))
        (let ((annotation (ann-create (current-buffer) beg end "Note.")))
          (should (equal above (ann-annotation-above annotation)))
          (should (equal below (ann-annotation-below annotation))))))))

(ert-deftest ann-create-records-the-lines-of-the-region ()
  (ann-test-with-buffer "alpha\nbeta gamma\nthird"
    (pcase-dolist (`(,beg ,end ,lines)
                   '((1 7 ("alpha")) (8 11 ("beta gamma"))
                     (3 14 ("alpha" "beta gamma")) (19 23 ("third"))))
      (should (equal lines (ann-annotation-lines
                            (ann-create (current-buffer) beg end "Note.")))))))

(ert-deftest ann-ids-increase-and-are-never-reused ()
  (ann-test-with-buffer "alpha\n"
    (ann-delete (ann-create (current-buffer) 1 3 "First."))
    (should (= 2 (ann-annotation-id (ann-create (current-buffer) 1 3 "Second."))))
    (should-not (ann-get 1))))

(ert-deftest ann-create-refuses-an-undefined-author ()
  (ann-test-with-buffer "alpha\n"
    (should-error (ann-create (current-buffer) 1 3 "Note." 'nobody))
    (should (= 1 (ann-annotation-id (ann-create (current-buffer) 1 3 "Note."))))))

(ert-deftest ann-an-empty-region-is-refused ()
  (ann-test-with-buffer "alpha\n"
    (should-error (ann-create (current-buffer) 3 3 "Note.") :type 'user-error)
    (goto-char (point-max))
    (let ((ann-read-function (ann-test-reader "Note.")))
      (should-error (call-interactively #'ann-add) :type 'user-error))
    (should-not (ann-annotations))))

(ert-deftest ann-an-empty-region-from-a-provider-is-refused ()
  (ann-test-with-buffer "alpha\n"
    (cl-letf (((symbol-function 'ann-anchor-region)
               (lambda (beg _end) (cons beg beg))))
      (should-error (ann-create (current-buffer) 1 3 "Note.") :type 'user-error))
    (should-not (ann-annotations))))

(ert-deftest ann-mutations-run-the-change-functions ()
  (ann-test-with-buffer "alpha\nbeta\n"
    (let* ((log nil)
           (ann-change-functions
            (cons (lambda (operation annotation)
                    (push (cons operation (ann-annotation-id annotation)) log))
                  (default-value 'ann-change-functions)))
           (annotation (ann-create (current-buffer) 1 3 "Note.")))
      (ann-edit annotation "Edited.")
      (ann-delete annotation)
      (should (equal '((create . 1) (edit . 1) (delete . 1))
                     (nreverse log))))))

(ert-deftest ann-edit-keeps-the-author-and-the-snapshot ()
  (ann-test-with-buffer "alpha\nbeta\n"
    (let ((ann--authors (copy-alist ann--authors)))
      (ann-define-author 'tool)
      (let ((annotation (ann-create (current-buffer) 1 3 "Note." 'tool)))
        (ann-edit annotation "Edited.")
        (should (equal "Edited." (ann-annotation-text annotation)))
        (should (eq 'tool (ann-annotation-author annotation)))
        (should (equal "al" (ann-annotation-snapshot annotation)))))))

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

;;;; Status

(ert-deftest ann-text-typed-at-either-edge-stays-outside ()
  (ann-test-with-buffer "alpha beta gamma\n"
    (let ((annotation (ann-create (current-buffer) 7 11 "Note.")))
      (goto-char 7)
      (insert "[")
      (goto-char (ann-annotation-end annotation))
      (insert "]")
      (should (equal "alpha [beta] gamma\n" (buffer-string)))
      (should (equal "beta" (ann-test-text annotation)))
      (should (eq 'current (ann-status annotation))))))

(ert-deftest ann-lines-added-or-removed-around-a-region-leave-it-current ()
  (ann-test-with-buffer (ann-test-lines 9)
    (let ((annotation (ann-create (current-buffer) (ann-test-pos 5 2)
                                  (ann-test-pos 6 3) "Note.")))
      (goto-char (point-min))
      (insert "new\nnew\n")
      (delete-region (ann-test-pos 10) (ann-test-pos 11))
      (delete-region (ann-test-pos 1) (ann-test-pos 2))
      (should (= 6 (ann-test-line annotation)))
      (should (equal "ne 5\nlin" (ann-test-text annotation)))
      (should (eq 'current (ann-status annotation))))))

(ert-deftest ann-an-edited-region-is-outdated-until-its-text-is-back ()
  (ann-test-with-buffer "alpha beta gamma\n"
    (let ((annotation (ann-create (current-buffer) 7 11 "Note.")))
      (goto-char 8)
      (insert "e")
      (should (eq 'outdated (ann-status annotation)))
      (should (equal "beta" (ann-annotation-snapshot annotation)))
      (delete-char -1)
      (should (eq 'current (ann-status annotation))))))

(ert-deftest ann-a-region-edited-to-the-same-length-is-outdated ()
  (ann-test-with-buffer "alpha beta gamma\n"
    (let ((annotation (ann-create (current-buffer) 7 11 "Note.")))
      (goto-char 8)
      (delete-char 1)
      (insert "o")
      (should (equal "bota" (ann-test-text annotation)))
      (should (eq 'outdated (ann-status annotation))))))

(ert-deftest ann-undoing-a-deletion-restores-the-region-and-its-overlay ()
  (ann-test-with-buffer (ann-test-lines 5)
    (buffer-enable-undo)
    (let ((annotation (ann-create (current-buffer) (ann-test-pos 2)
                                  (ann-test-pos 4) "Note.")))
      (undo-boundary)
      (delete-region (ann-test-pos 1) (ann-test-pos 5))
      (should (eq 'outdated (ann-status annotation)))
      (primitive-undo 1 buffer-undo-list)
      (should (equal "line 2\nline 3\n" (ann-test-text annotation)))
      (should (eq 'current (ann-status annotation)))
      (ann-test-settle)
      (let ((region (car (ann-test-overlays 'ann-annotation))))
        (should (= (overlay-start region) (ann-test-pos 2)))
        (should (= (overlay-end region) (ann-test-pos 4)))))))

(ert-deftest ann-a-region-typed-over-is-outdated-where-it-is ()
  (ann-test-with-buffer "a\n  return nil;\nb\n  return nil;\n"
    (let ((annotation (ann-create (current-buffer) (ann-test-pos 2)
                                  (ann-test-pos 3) "Note.")))
      (delete-region (ann-test-pos 2) (ann-test-pos 3))
      (goto-char (ann-test-pos 2))
      (insert "  return t;\n")
      (ann-test-settle)
      (should (eq 'outdated (ann-status annotation)))
      (should (= 2 (ann-test-line annotation)))
      (should (equal "  return t;\n" (ann-test-text annotation)))
      (delete-region (ann-test-pos 2) (ann-test-pos 3))
      (goto-char (ann-test-pos 2))
      (insert "  return nil;\n")
      (ann-test-settle)
      (should (eq 'current (ann-status annotation)))
      (should (= 2 (ann-test-line annotation)))
      (should (= 2 (length (ann-test-overlays 'ann--view)))))))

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

(ert-deftest ann-the-hooks-survive-a-change-of-major-mode ()
  (ann-test-with-buffer (ann-test-lines 5)
    (ann-create (current-buffer) (ann-test-pos 2) (ann-test-pos 3) "Note.")
    (text-mode)
    (goto-char (ann-test-pos 2 1))
    (insert "x")
    (ann-test-settle)
    (should-not (ann-test-overlays 'ann--view))))

(ert-deftest ann-the-last-annotation-deleted-removes-the-hooks ()
  (ann-test-with-buffer "alpha\n"
    (ann-delete (ann-create (current-buffer) 1 3 "Note."))
    (should-not (memq #'ann--after-change after-change-functions))))

;;;; Rebuilt buffers

(ert-deftest ann-a-rebuilt-buffer-is-outdated-until-refreshed ()
  (ann-test-with-buffer (ann-test-lines 9)
    (let ((annotation (ann-create (current-buffer) (ann-test-pos 4 2)
                                  (ann-test-pos 5 3) "Note.")))
      (ann-test-regenerate (concat "new 1\nnew 2\n" (ann-test-lines 9)))
      (should (eq 'outdated (ann-status annotation)))
      (ann-refresh (current-buffer))
      (should (= 6 (ann-test-line annotation)))
      (should (equal "ne 4\nlin" (ann-test-text annotation)))
      (should (eq 'current (ann-status annotation)))
      (should (= 1 (length (ann-test-overlays 'ann-annotation)))))))

(ert-deftest ann-refresh-takes-the-match-nearest-the-last-line ()
  (let ((block "a\nb\nc\nsame\nd\ne\nf\n"))
    (ann-test-with-buffer block
      (let ((annotation (ann-create (current-buffer) (ann-test-pos 4)
                                    (ann-test-pos 5) "Note.")))
        (ann-test-regenerate (concat "new\n" block block))
        (ann-refresh (current-buffer))
        (should (= 5 (ann-test-line annotation)))
        (ann-test-regenerate (concat block "x\n" block))
        (ann-refresh (current-buffer))
        (should (= 4 (ann-test-line annotation)))))))

(ert-deftest ann-refresh-takes-the-first-match-on-a-tie ()
  (ann-test-with-buffer "a\nb\nc\nsame\nd\ne\nf\n"
    (let ((annotation (ann-create (current-buffer) (ann-test-pos 4)
                                  (ann-test-pos 5) "Note.")))
      (ann-test-regenerate "a\nsame\nc\nd\ne\nsame\nf\n")
      (ann-refresh (current-buffer))
      (should (= 2 (ann-test-line annotation))))))

(ert-deftest ann-refresh-keeps-a-note-on-its-line-among-identical-ones ()
  (let ((twins "a\n}\nb\n}\nc\n"))
    (ann-test-with-buffer twins
      (let ((annotation (ann-create (current-buffer) (ann-test-pos 4)
                                    (ann-test-pos 5) "Note.")))
        (ann-test-regenerate (concat "new\n" twins))
        (ann-refresh (current-buffer))
        (should (= 5 (ann-test-line annotation)))
        (ann-test-regenerate (concat "new\nnew\nnew\n" twins))
        (ann-refresh (current-buffer))
        (should (= 7 (ann-test-line annotation)))))))

(ert-deftest ann-refresh-takes-one-unchanged-neighbor-over-none ()
  (ann-test-with-buffer "a\nsame\nb\n"
    (let* ((ann-context-lines 1)
           (annotation (ann-create (current-buffer) (ann-test-pos 2)
                                   (ann-test-pos 3) "Note.")))
      (ann-test-regenerate "x\nsame\ny\na\nsame\nz\n")
      (ann-refresh (current-buffer))
      (should (= 5 (ann-test-line annotation)))
      (ann-test-regenerate "1\n2\n3\n4\nsame\n6\n7\n8\nsame\nz\n")
      (ann-refresh (current-buffer))
      (should (= 9 (ann-test-line annotation))))))

(ert-deftest ann-refresh-compares-the-neighbors-it-last-found ()
  (ann-test-with-buffer "a\nsame\nb\n"
    (let* ((ann-context-lines 1)
           (annotation (ann-create (current-buffer) (ann-test-pos 2)
                                   (ann-test-pos 3) "Note.")))
      (ann-test-regenerate "c\nsame\nd\n")
      (ann-refresh (current-buffer))
      (ann-test-regenerate "a\nsame\nb\nc\nsame\nd\n")
      (ann-refresh (current-buffer))
      (should (= 5 (ann-test-line annotation)))
      (goto-char (ann-test-pos 6))
      (insert "e\n")
      (ann-refresh (current-buffer))
      (ann-test-regenerate "c\nsame\nd\nc\nsame\ne\n")
      (ann-refresh (current-buffer))
      (should (= 5 (ann-test-line annotation))))))

(ert-deftest ann-refresh-counts-the-neighbors-beyond-an-edited-one ()
  (ann-test-with-buffer "a\nb\nc\nsame\nd\ne\nf\n"
    (let ((annotation (ann-create (current-buffer) (ann-test-pos 4)
                                  (ann-test-pos 5) "Note.")))
      (ann-test-regenerate "1\n2\nc\nsame\nd\ne\n3\na\nb\nx\nsame\nd\ne\nf\n")
      (ann-refresh (current-buffer))
      (should (= 11 (ann-test-line annotation))))))

(ert-deftest ann-refresh-keeps-a-note-whose-adjacent-line-was-edited ()
  (ann-test-with-buffer (concat "modified a.c\n+  return x;\n+}\n+\n"
                                "modified b.c\n+  return x;\n+}\n+\n")
    (let ((annotation (ann-create (current-buffer) (ann-test-pos 3)
                                  (ann-test-pos 4) "Note.")))
      (ann-test-regenerate (concat "modified a.c\n+  return y;\n+}\n+\n"
                                   "modified b.c\n+  return x;\n+}\n+\n"))
      (ann-refresh (current-buffer))
      (should (= 3 (ann-test-line annotation))))))

(ert-deftest ann-refresh-takes-the-nearest-match-keeping-every-neighbor ()
  (ann-test-with-buffer "x\nx\nx\nx\na\nsame\nb\n"
    (let* ((ann-context-lines 1)
           (annotation (ann-create (current-buffer) (ann-test-pos 6)
                                   (ann-test-pos 7) "Note.")))
      (ann-test-regenerate "a\nsame\nb\nx\nx\nsame\na\nsame\nb\n")
      (ann-refresh (current-buffer))
      (should (= 8 (ann-test-line annotation))))))

(ert-deftest ann-refresh-takes-more-unchanged-neighbors-over-a-later-nearer-match ()
  (ann-test-with-buffer "x\nx\nx\nx\na\nsame\nb\n"
    (let* ((ann-context-lines 1)
           (annotation (ann-create (current-buffer) (ann-test-pos 6)
                                   (ann-test-pos 7) "Note.")))
      (ann-test-regenerate "a\nsame\nc\nx\nx\nsame\nc\n")
      (ann-refresh (current-buffer))
      (should (= 2 (ann-test-line annotation))))))

(ert-deftest ann-refresh-finds-matches-overlapping-each-other ()
  (ann-test-with-buffer "a\nx\nx\nb\n"
    (let ((annotation (ann-create (current-buffer) (ann-test-pos 2)
                                  (ann-test-pos 4) "Note.")))
      (ann-test-regenerate "x\nx\nx\nb\n")
      (ann-refresh (current-buffer))
      (should (= 2 (ann-test-line annotation))))))

(ert-deftest ann-refresh-keeps-a-note-on-the-first-line-at-the-start ()
  (ann-test-with-buffer "same\na\nb\nc\n"
    (let ((annotation (ann-create (current-buffer) (ann-test-pos 1)
                                  (ann-test-pos 2) "Note.")))
      (ann-test-regenerate "same\na\nb\nx\nsame\na\nb\nc\n")
      (ann-refresh (current-buffer))
      (should (= 1 (ann-test-line annotation))))))

(ert-deftest ann-refresh-keeps-a-note-on-the-last-line-at-the-end ()
  (ann-test-with-buffer "a\nb\nc\nsame\n"
    (let ((annotation (ann-create (current-buffer) (ann-test-pos 4)
                                  (ann-test-pos 5) "Note.")))
      (ann-test-regenerate "a\nb\nc\nsame\nx\nb\nc\nsame\n")
      (ann-refresh (current-buffer))
      (should (= 8 (ann-test-line annotation))))))

(ert-deftest ann-refresh-without-context-lines-takes-the-nearest-match ()
  (ann-test-with-buffer "a\nsame\nb\n"
    (let ((annotation (ann-create (current-buffer) (ann-test-pos 2)
                                  (ann-test-pos 3) "Note."))
          (ann-context-lines 0))
      (ann-test-regenerate "x\nsame\ny\na\nsame\nb\n")
      (ann-refresh (current-buffer))
      (should (= 2 (ann-test-line annotation))))))

(ert-deftest ann-refresh-needs-the-same-column ()
  (ann-test-with-buffer "alpha beta\n"
    (let ((annotation (ann-create (current-buffer) 7 11 "Note.")))
      (ann-test-regenerate "beta\nalpha beta\n")
      (ann-refresh (current-buffer))
      (should (= 2 (ann-test-line annotation)))
      (should (equal "beta" (ann-test-text annotation)))
      (ann-test-regenerate "beta alpha\n")
      (ann-refresh (current-buffer))
      (should (eq 'outdated (ann-status annotation))))))

(ert-deftest ann-an-annotation-not-found-is-outdated-on-its-line ()
  (ann-test-with-buffer (ann-test-lines 9)
    (let ((annotation (ann-create (current-buffer) (ann-test-pos 5)
                                  (ann-test-pos 6) "Note."))
          (case-fold-search t))
      (ann-test-regenerate (upcase (ann-test-lines 9)))
      (ann-refresh (current-buffer))
      (should (eq 'outdated (ann-status annotation)))
      (should (= (ann-test-pos 5) (ann-annotation-beg annotation)))
      (should (= (ann-test-pos 5) (ann-annotation-end annotation)))
      (should-not (ann-test-overlays 'ann--view))
      (ann-test-regenerate (concat "new\n" (ann-test-lines 9)))
      (ann-refresh (current-buffer))
      (should (eq 'current (ann-status annotation)))
      (should (= 6 (ann-test-line annotation))))))

(ert-deftest ann-refresh-parks-an-annotation-where-it-was-last-found ()
  (ann-test-with-buffer (ann-test-lines 9)
    (let ((annotation (ann-create (current-buffer) (ann-test-pos 3)
                                  (ann-test-pos 4) "Note.")))
      (ann-test-regenerate (concat "new\nnew\nnew\n" (ann-test-lines 9)))
      (ann-refresh (current-buffer))
      (should (= 6 (ann-test-line annotation)))
      (ann-test-regenerate (ann-test-lines 12 '((3 . "three"))))
      (ann-refresh (current-buffer))
      (should (eq 'outdated (ann-status annotation)))
      (should (= 6 (ann-test-line annotation))))))

(ert-deftest ann-refresh-keeps-an-annotation-still-in-place ()
  (ann-test-with-buffer "x\nsame\ny\n"
    (let ((annotation (ann-create (current-buffer) (ann-test-pos 2)
                                  (ann-test-pos 3) "Note.")))
      (goto-char (point-min))
      (insert "same\n")
      (ann-refresh (current-buffer))
      (should (= 3 (ann-test-line annotation))))))

(ert-deftest ann-refresh-measures-from-where-edits-moved-an-annotation ()
  (ann-test-with-buffer "a\nsame\nb\nc\nd\ne\n"
    (let ((annotation (ann-create (current-buffer) (ann-test-pos 2)
                                  (ann-test-pos 3) "Note.")))
      (goto-char (point-min))
      (insert "new\nnew\nnew\n")
      (ann-refresh (current-buffer))
      (should (= 5 (ann-test-line annotation)))
      (ann-test-regenerate "a\nsame\nb\nc\nd\na\nsame\nb\nc\nd\n")
      (ann-refresh (current-buffer))
      (should (= 7 (ann-test-line annotation))))))

(ert-deftest ann-refresh-finds-markers-left-in-no-buffer ()
  (ann-test-with-buffer (ann-test-lines 9)
    (let ((buffer (current-buffer))
          (annotation (ann-create (current-buffer) (ann-test-pos 5)
                                  (ann-test-pos 6) "Note.")))
      (with-temp-buffer
        (insert "new\n" (ann-test-lines 9))
        (buffer-swap-text buffer))
      (should-not (marker-buffer (ann-annotation-beg annotation)))
      (should (eq 'outdated (ann-status annotation)))
      (ann-refresh buffer)
      (should (= 6 (ann-test-line annotation)))
      (should (= 1 (length (ann-test-overlays 'ann-annotation)))))))

(ert-deftest ann-markers-in-no-buffer-are-parked-unless-deleted ()
  (ann-test-with-buffer (ann-test-lines 5)
    (let ((buffer (current-buffer))
          (pending (ann--new (current-buffer) (ann-test-pos 2) (ann-test-pos 3)))
          (registered (ann-create (current-buffer) (ann-test-pos 3)
                                  (ann-test-pos 4) "Registered."))
          (deleted (ann-create (current-buffer) (ann-test-pos 4)
                               (ann-test-pos 5) "Deleted.")))
      (ann-delete deleted)
      (with-temp-buffer
        (insert (ann-test-lines 5))
        (buffer-swap-text buffer))
      (mapc #'ann--order (list pending registered deleted))
      (should (= 2 (ann-test-line pending)))
      (should (= 3 (ann-test-line registered)))
      (should-not (marker-buffer (ann-annotation-beg deleted)))
      (should-not (marker-buffer (ann-annotation-end deleted))))))

(ert-deftest ann-refresh-keeps-the-match-data ()
  (ann-test-with-buffer (ann-test-lines 5)
    (ann-create (current-buffer) (ann-test-pos 2) (ann-test-pos 3) "Note.")
    (ann-test-regenerate (concat "new\n" (ann-test-lines 5)))
    (string-match "line" "a line")
    (ann-refresh (current-buffer))
    (should (equal '(2 6) (match-data)))))

(ert-deftest ann-refresh-finds-every-annotation-of-a-buffer ()
  (ann-test-with-buffer (ann-test-lines 9)
    (let ((first (ann-create (current-buffer) (ann-test-pos 3)
                             (ann-test-pos 4) "First."))
          (second (ann-create (current-buffer) (ann-test-pos 7)
                              (ann-test-pos 8) "Second.")))
      (ann-test-regenerate (concat "new\n" (ann-test-lines 9)))
      (ann-refresh (current-buffer))
      (should (= 4 (ann-test-line first)))
      (should (= 8 (ann-test-line second))))))

;;;; Views

(ert-deftest ann-an-annotation-is-drawn-as-a-region-and-a-header ()
  (ann-test-with-buffer "  alpha beta\n"
    (ann-create (current-buffer) 9 13 "Rename\nit.")
    (let ((region (car (ann-test-overlays 'ann-annotation)))
          (header (car (ann-test-overlays 'ann--header))))
      (should (plist-get (overlay-get region 'face) :background))
      (should (plist-get (overlay-get region 'face) :extend))
      (should (numberp (overlay-get region 'priority)))
      (should (= 1 (overlay-start header) (overlay-end header)))
      (should (equal "▌ Rename\n▌ it.\n" (ann-test-header)))
      (should (plist-get (get-text-property 2 'face (overlay-get header 'before-string))
                         :extend)))))

(ert-deftest ann-a-region-is-drawn-on-its-whole-lines ()
  (ann-test-with-buffer "alpha\nbeta\ngamma\n"
    (ann-create (current-buffer) 3 9 "Across.")
    (let ((region (car (ann-test-overlays 'ann-annotation))))
      (should (= 1 (overlay-start region)))
      (should (= 12 (overlay-end region))))
    (ann-delete (ann-get 1))
    (ann-create (current-buffer) 7 12 "Ends at a line's start.")
    (let ((region (car (ann-test-overlays 'ann-annotation))))
      (should (= 7 (overlay-start region)))
      (should (= 12 (overlay-end region))))))

(ert-deftest ann-annotations-starting-on-one-line-share-a-header ()
  (ann-test-with-buffer "alpha beta\n"
    (ann-create (current-buffer) 7 11 "Second.")
    (ann-create (current-buffer) 1 6 "First.")
    (should (equal "▌First.\n▌Second.\n" (ann-test-header)))))

(ert-deftest ann-an-author-labels-and-colors-its-notes ()
  (ann-test-with-buffer "alpha\n"
    (let ((ann--authors (copy-alist ann--authors)))
      (ann-define-author 'tool :label "tool" :color 'ann-test-red)
      (ann-test-colors "#000000" "#ffffff")
      (ann-create (current-buffer) 1 6 "Hi." 'tool)
      (let ((header (overlay-get (car (ann-test-overlays 'ann--header))
                                 'before-string)))
        (should (equal "▌tool: Hi.\n" (ann-test-header)))
        (should (equal "#ff0000" (ann-test-face header 0 :background)))
        (should (equal "#ff0000" (ann-test-face header 2 :foreground)))
        (should (eq 'bold (ann-test-face header 2 :weight)))
        (should (equal "#140000" (ann-test-face header 8 :background)))
        (should (equal "#897f7f" (ann-test-face header 8 :foreground))))
      (should (equal "#140000" (ann-test-tint))))))

(ert-deftest ann-a-label-heads-only-the-first-line ()
  (ann-test-with-buffer "  alpha\n"
    (let ((ann--authors (copy-alist ann--authors)))
      (ann-define-author 'tool :label "tool")
      (ann-create (current-buffer) 3 8 "One.\nTwo." 'tool)
      (should (equal "▌ tool: One.\n▌ Two.\n" (ann-test-header))))))

(ert-deftest ann-a-header-starts-from-the-default-face ()
  (ann-test-with-buffer "  alpha\n"
    (let ((ann--authors (copy-alist ann--authors)))
      (ann-define-author 'tool :label "tool")
      (ann-create (current-buffer) 3 8 "One.\nTwo." 'tool)
      (let ((header (ann-test-header-string)))
        (dotimes (i (length header))
          (should (equal '(:inherit default)
                         (take 2 (get-text-property i 'face header)))))))))

(ert-deftest ann-a-region-on-the-last-line-without-a-newline-is-drawn ()
  (ann-test-with-buffer "alpha\nbeta"
    (ann-create (current-buffer) 7 11 "Last.")
    (let ((region (car (ann-test-overlays 'ann-annotation))))
      (should (= 7 (overlay-start region)))
      (should (= 11 (overlay-end region))))
    (should (equal "▌Last.\n" (ann-test-header)))))

(ert-deftest ann-an-author-s-color-can-mix-faces ()
  (ann-test-with-buffer "alpha\n"
    (let ((ann--authors (copy-alist ann--authors)))
      (ann-define-author 'tool :color '(ann-test-red ann-test-yellow))
      (ann-create (current-buffer) 1 6 "Hi." 'tool)
      (should (equal "#ff7f00" (ann-test-face (ann-test-header-string) 0 :background))))))

(ert-deftest ann-a-color-face-without-a-foreground-takes-the-buffer-s ()
  (ann-test-with-buffer "alpha\n"
    (let ((ann--authors (copy-alist ann--authors)))
      (ann-define-author 'tool :color 'bold)
      (ann-test-colors "#000000" "#ffffff")
      (ann-create (current-buffer) 1 6 "Hi." 'tool)
      (should (equal "#ffffff" (ann-test-face (ann-test-header-string) 0 :background))))))

(ert-deftest ann-a-note-is-raised-to-a-readable-contrast ()
  (ann-test-with-buffer "alpha\n"
    (let ((ann--authors (copy-alist ann--authors)))
      (ann-define-author 'tool :color 'ann-test-white)
      (ann-test-colors "#ffffff" "#606060")
      (ann-create (current-buffer) 1 6 "Hi." 'tool)
      (should (equal "#939393" (ann-test-face (ann-test-header-string) 2 :foreground))))))

(ert-deftest ann-a-label-is-raised-to-a-readable-contrast ()
  (ann-test-with-buffer "alpha\n"
    (let ((ann--authors (copy-alist ann--authors)))
      (ann-define-author 'tool :label "tool" :color 'ann-test-blue)
      (ann-test-colors "#000000" "#ffffff")
      (ann-create (current-buffer) 1 6 "Hi." 'tool)
      (let ((header (ann-test-header-string)))
        (should (equal "#0000ee" (ann-test-face header 0 :background)))
        (should (equal "#3f3ff2" (ann-test-face header 2 :foreground)))))))

(ert-deftest ann-colors-are-mixed-over-the-remapped-background ()
  (ann-test-with-buffer "alpha\n"
    (let ((ann--authors (copy-alist ann--authors)))
      (ann-define-author 'tool :color 'ann-test-white)
      (ann-create (current-buffer) 1 6 "Hi." 'tool)
      (let ((cookie (face-remap-add-relative 'default :inherit 'ann-test-dark)))
        (ann--draw (current-buffer))
        (should (equal "#233140" (ann-test-tint)))
        (face-remap-remove-relative cookie))
      (face-remap-add-relative 'default 'ann-test-red 'ann-test-dark)
      (ann--draw (current-buffer))
      (should (equal "#233140" (ann-test-tint))))))

(ert-deftest ann-an-unspecified-background-is-black-or-white ()
  (skip-unless (not (ann--rgb (face-background 'default nil t))))
  (with-temp-buffer
    (dolist (mode '((dark . (0.0 0.0 0.0)) (light . (1.0 1.0 1.0))))
      (cl-letf* ((parameter (symbol-function 'frame-parameter))
                 ((symbol-function 'frame-parameter)
                  (lambda (frame name)
                    (if (eq name 'background-mode)
                        (car mode)
                      (funcall parameter frame name)))))
        (should (equal (cdr mode) (ann--default-rgb :background)))))))

(ert-deftest ann-an-author-s-color-must-be-a-face ()
  (let ((ann--authors (copy-alist ann--authors)))
    (should-error (ann-define-author 'tool :color 'ann-test-no-such-face))
    (should-error (ann-define-author 'tool :color '(ann-test-red "#ff0000")))
    (should-error (ann-define-author 'tool :color nil))
    (should-not (assq 'tool ann--authors))))

(ert-deftest ann-redefining-an-author-redraws-its-notes ()
  (ann-test-with-buffer "alpha\n"
    (let ((ann--authors (copy-alist ann--authors)))
      (ann-define-author 'tool :color 'ann-test-red)
      (ann-create (current-buffer) 1 6 "Hi." 'tool)
      (ann-define-author 'tool :color 'ann-test-yellow)
      (ann-test-recolor)
      (should (equal "#ffff00" (ann-test-face (ann-test-header-string) 0 :background))))))

(ert-deftest ann-a-change-of-theme-redraws-the-annotations ()
  (ann-test-with-buffer "alpha\n"
    (let ((ann--authors (copy-alist ann--authors)))
      (make-face 'ann-test-changing)
      (unwind-protect
          (progn
            (set-face-foreground 'ann-test-changing "#ff0000")
            (ann-define-author 'tool :color 'ann-test-changing)
            (ann-create (current-buffer) 1 6 "Hi." 'tool)
            (dolist (change '((enable-theme-functions . "#00ff00")
                              (disable-theme-functions . "#0000ff")))
              (set-face-foreground 'ann-test-changing (cdr change))
              (run-hook-with-args (car change) 'ann-test-theme)
              (ann-test-recolor)
              (should (equal (cdr change)
                             (ann-test-face (ann-test-header-string) 0 :background)))))
        (set-face-foreground 'ann-test-changing 'unspecified)))))

(ert-deftest ann-a-buffer-failing-to-redraw-spares-the-others ()
  (ann-test-with-two-buffers
    (ann-create a 1 5 "In a.")
    (ann-create b 1 5 "In b.")
    (let ((drawn nil))
      (cl-letf* ((draw (symbol-function 'ann--draw))
                 ((symbol-function 'ann--draw)
                  (lambda (buffer)
                    (when (eq buffer a)
                      (error "Drawing failed"))
                    (push buffer drawn)
                    (funcall draw buffer))))
        (let ((inhibit-message t))
          (run-hook-with-args 'enable-theme-functions 'ann-test-theme)
          (ann-test-recolor)))
      (should (equal (list b) drawn)))))

(ert-deftest ann-changing-colors-many-times-in-a-command-redraws-once ()
  (ann-test-with-two-buffers
    (ann-create a 1 5 "In a.")
    (ann-create b 1 5 "In b.")
    (ann-list)
    (let ((ann--authors (copy-alist ann--authors))
          (draws 0)
          (lists 0))
      (cl-letf* ((draw (symbol-function 'ann--draw))
                 (update (symbol-function 'ann--list-update))
                 ((symbol-function 'ann--draw)
                  (lambda (buffer) (cl-incf draws) (funcall draw buffer)))
                 ((symbol-function 'ann--list-update)
                  (lambda () (cl-incf lists) (funcall update))))
        (run-hook-with-args 'disable-theme-functions 'ann-test-old)
        (run-hook-with-args 'enable-theme-functions 'ann-test-new)
        (run-hook-with-args 'enable-theme-functions 'user)
        (ann-define-author 'user)
        (should (= 0 draws))
        (ann-test-recolor))
      (should (equal '(2 1) (list draws lists))))))

(ert-deftest ann-outdated-annotations-are-not-drawn ()
  (ann-test-with-buffer "alpha\n"
    (ann-create (current-buffer) 1 6 "Note.")
    (goto-char 2)
    (insert "x")
    (ann-test-settle)
    (should-not (ann-test-overlays 'ann--view))
    (delete-char -1)
    (ann-test-settle)
    (should (= 2 (length (ann-test-overlays 'ann--view))))))

(ert-deftest ann-an-annotation-current-again-replaces-one-just-outdated ()
  (ann-test-with-buffer "alpha beta\n"
    (ann-create (current-buffer) 1 6 "First.")
    (let ((second (ann-create (current-buffer) 7 11 "Second.")))
      (goto-char 8)
      (insert "x")
      (ann-test-settle)
      (goto-char 2)
      (insert "y")
      (goto-char 10)
      (delete-char -1)
      (ann-test-settle)
      (let ((regions (ann-test-overlays 'ann-annotation)))
        (should (equal (list second)
                       (mapcar (lambda (overlay)
                                 (overlay-get overlay 'ann-annotation))
                               regions)))
        (should (= 1 (overlay-start (car regions))))
        (should (= 13 (overlay-end (car regions)))))
      (should (equal "▌Second.\n" (ann-test-header))))))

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
        (ann-refresh buffer)
        (should (equal '(1 1) (list draws renders)))
        (kill-buffer buffer)
        (should (equal '(2 2) (list draws renders))))
      (should-not (ann-annotations)))))

(ert-deftest ann-buffers-settled-together-render-the-list-once ()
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
            (goto-char 2)
            (insert "x")))
        (ann-test-settle)
        (should (= 1 renders))))))

(ert-deftest ann-settling-demotes-an-error-in-the-list ()
  (ann-test-with-buffer "alpha\n"
    (ann-create (current-buffer) 1 6 "Note.")
    (setq ann--unsettled (list (current-buffer)))
    (cl-letf (((symbol-function 'ann--list-stale-p)
               (lambda (_) (error "Broken list"))))
      (let ((debug-on-error nil))
        (ann--settle)))))

(ert-deftest ann-a-rebuilt-buffer-does-not-accumulate-overlays ()
  (ann-test-with-buffer (ann-test-lines 5)
    (ann-create (current-buffer) (ann-test-pos 2) (ann-test-pos 3) "Note.")
    (dotimes (_ 3)
      (ann-test-regenerate (ann-test-lines 5))
      (ann-refresh (current-buffer))
      (ann-test-settle))
    (should (= 2 (length (ann-test-overlays 'ann--view))))))

;;;; The list

(ert-deftest ann-list-groups-the-annotations-by-buffer ()
  (ann-test-with-two-buffers
    (ann-create b 1 7 "Third.")
    (ann-create a 8 22 "Second.")
    (ann-create a 1 7 "First.\nMore.")
    (ann-list)
    (should (equal (concat "a-buf  2\n"
                           "  #3 ▌First.\n"
                           "     ▌More.\n"
                           "   1  line 1\n"
                           "\n"
                           "  #2 ▌Second.\n"
                           "   2  line 2\n"
                           "   3  line 3\n"
                           "\n"
                           "b-buf  1\n"
                           "  #1 ▌Third.\n"
                           "   1  line 1\n"
                           "\n")
                   (ann-test-list)))))

(ert-deftest ann-list-shows-lines-around-each-region ()
  (ann-test-with-two-buffers
    (ann-create a 8 15 "Second.")
    (ann-create b 1 7 "First.")
    (ann-list)
    (let ((without (ann-test-list)))
      (with-current-buffer "*Annotations*"
        (ann-list-more-context)
        (should (equal (concat "a-buf  1\n"
                               "  #1 ▌Second.\n"
                               "   1  line 1\n"
                               "   2  line 2\n"
                               "   3  line 3\n"
                               "\n"
                               "b-buf  1\n"
                               "  #2 ▌First.\n"
                               "   1  line 1\n"
                               "   2  line 2\n"
                               "\n")
                       (ann-test-list)))
        (should (memq :background (ann-test-list-faces "line 2")))
        (should-not (ann-test-list-faces "line 1"))
        (ann-list-less-context 2)
        (should (= 0 ann-list-context-lines))
        (should (equal without (ann-test-list)))))))

(ert-deftest ann-list-shows-an-outdated-region-as-a-change ()
  (ann-test-with-two-buffers
    (ann-create a 8 15 "Edited.")
    (ann-create b 1 7 "Kept.")
    (ann-list)
    (with-current-buffer a
      (goto-char 9)
      (delete-char 1)
      (insert "a"))
    (ann-test-settle)
    (should (equal (concat "a-buf  1\n"
                           "  #1 ▌outdated Edited.\n"
                           "     -line 2\n"
                           "   2 +lane 2\n"
                           "\n"
                           "b-buf  1\n"
                           "  #2 ▌Kept.\n"
                           "   1  line 1\n"
                           "\n")
                   (ann-test-list)))
    (should (memq 'diff-refine-removed (ann-test-list-faces "line 2")))
    (should (memq 'diff-refine-added (ann-test-list-faces "lane 2")))))

(ert-deftest ann-list-shows-the-lines-an-outdated-region-was-on ()
  (ann-test-with-two-buffers
    (ann-create a 8 15 "Edited.")
    (ann-create a 22 24 "Partly.")
    (with-current-buffer a
      (goto-char 9)
      (delete-char 1)
      (insert "a")
      (goto-char 8)
      (insert "new ")
      (goto-char 26)
      (insert "x")
      (goto-char 28)
      (delete-char 1))
    (ann-list)
    (should (equal (concat "a-buf  2\n"
                           "  #1 ▌outdated Edited.\n"
                           "     -line 2\n"
                           "   2 +new lane 2\n"
                           "\n"
                           "  #2 ▌outdated Partly.\n"
                           "     -line 4\n"
                           "   4 +xlne 4\n"
                           "\n")
                   (ann-test-list)))))

(ert-deftest ann-list-shows-deleted-lines-as-removed ()
  (ann-test-with-two-buffers
    (ann-create a 8 15 "Deleted.")
    (with-current-buffer a
      (delete-region 8 15))
    (ann-list)
    (with-current-buffer "*Annotations*"
      (ann-list-more-context))
    (should (equal (concat "a-buf  1\n"
                           "  #1 ▌outdated Deleted.\n"
                           "   1  line 1\n"
                           "     -line 2\n"
                           "   2  line 3\n"
                           "\n")
                   (ann-test-list)))))

(ert-deftest ann-list-shows-a-parked-annotation-where-it-was-last-found ()
  (ann-test-with-two-buffers
    (ann-create a 8 15 "Parked.")
    (with-current-buffer a
      (ann-test-regenerate (ann-test-lines 4 '((2 . "two")))))
    (ann-refresh a)
    (ann-list)
    (with-current-buffer "*Annotations*"
      (ann-list-more-context))
    (should (equal (concat "a-buf  1\n"
                           "  #1 ▌outdated Parked.\n"
                           "   1  line 1\n"
                           "     -line 2\n"
                           "   2  line two\n"
                           "\n")
                   (ann-test-list)))))

(ert-deftest ann-list-shows-a-last-line-without-a-newline ()
  (ann-test-with-buffer "alpha\nbeta"
    (ann-create (current-buffer) 7 11 "Note.")
    (save-current-buffer
      (ann-list))
    (should (string-search "   2  beta\n" (ann-test-list)))
    (goto-char (point-max))
    (insert " gamma")
    (ann-test-settle)
    (should (string-search "   2  beta gamma\n" (ann-test-list)))))

(ert-deftest ann-list-shows-old-lines-plain-when-their-mode-rewrites-them ()
  (ann-test-with-registry
    (let* ((file (make-temp-file "ann-list" nil ".txt" "alpha\n"))
           (buffer (find-file-noselect file)))
      (unwind-protect
          (with-current-buffer buffer
            (ann-test-rewriting-mode)
            ;; A batch Emacs never turns Font Lock mode on.
            (setq-local font-lock-mode t)
            (ann-create buffer 1 17 "Note.")
            (goto-char 2)
            (insert "x")
            (ann-list)
            (should (string-search "     -rewritten alpha\n" (ann-test-list))))
        (with-current-buffer buffer
          (set-buffer-modified-p nil))
        (kill-buffer buffer)
        (delete-file file)))))

(ert-deftest ann-list-shows-the-lines-of-a-narrowed-buffer ()
  (ann-test-with-two-buffers
    (ann-create a 15 21 "Below.")
    (with-current-buffer a
      (narrow-to-region 1 8))
    (ann-list)
    (should (equal "a-buf  1\n  #1 ▌Below.\n   3  line 3\n\n" (ann-test-list)))))

(ert-deftest ann-list-copies-the-faces-of-the-lines ()
  (ann-test-with-buffer "alpha beta\n"
    (put-text-property 1 6 'font-lock-face 'bold)
    (put-text-property 7 11 'face 'italic)
    (ann-create (current-buffer) 1 12 "Note.")
    (ann-list)
    (should (memq 'bold (ann-test-list-faces "alpha")))
    (should (memq 'italic (ann-test-list-faces "beta")))))

(ert-deftest ann-list-fontifies-the-lines-an-outdated-region-held ()
  (ann-test-with-registry
    (let* ((file (make-temp-file "ann-list" nil ".el" "(defun f ()\n  1)\n"))
           (buffer (find-file-noselect file)))
      (unwind-protect
          (with-current-buffer buffer
            ;; A batch Emacs never turns Font Lock mode on.
            (setq-local font-lock-mode t)
            (ann-create buffer 1 13 "Note.")
            (goto-char 2)
            (delete-char 5)
            (insert "defmacro")
            (ann-list)
            (should (memq 'font-lock-keyword-face (ann-test-list-faces "defun")))
            (should (memq 'font-lock-keyword-face (ann-test-list-faces "defmacro"))))
        (with-current-buffer buffer
          (set-buffer-modified-p nil))
        (kill-buffer buffer)
        (delete-file file)))))

(ert-deftest ann-list-follows-edits-to-the-lines-it-shows ()
  (ann-test-with-two-buffers
    (ann-create a 8 15 "Note.")
    (ann-list)
    (with-current-buffer "*Annotations*"
      (ann-list-more-context))
    (with-current-buffer a
      (goto-char 15)
      (insert "x"))
    (ann-test-settle)
    (should (string-search "   3  xline 3\n" (ann-test-list)))
    (with-current-buffer a
      (goto-char 1)
      (insert "new\n"))
    (ann-test-settle)
    (should (string-search "   3  line 2\n" (ann-test-list)))))

(ert-deftest ann-list-keeps-point-on-its-line ()
  (ann-test-with-two-buffers
    (ann-create a 1 7 "First.")
    (ann-create a 8 22 "Second.")
    (ann-list)
    (with-current-buffer "*Annotations*"
      (ann-list-next 2)
      (forward-line 2)
      (should (equal "   3  line 3" (ann-test-list-row)))
      (ann-create a 1 3 "Before.")
      (should (eq (ann-get 2) (ann--at-point)))
      (should (equal "   3  line 3" (ann-test-list-row)))
      (ann-list-more-context)
      (should (equal "   3  line 3" (ann-test-list-row)))
      (ann-edit (ann-get 2) "Second.\nMore.")
      (should (equal "   3  line 3" (ann-test-list-row))))))

(ert-deftest ann-list-keeps-each-window-s-start ()
  (ann-test-with-two-buffers
    (ann-create a 1 7 "First.")
    (ann-create a 8 14 "Second.")
    (ann-list)
    (let ((window (get-buffer-window "*Annotations*")))
      (with-current-buffer "*Annotations*"
        (set-window-start window (save-excursion
                                   (goto-char (ann--list-find (ann-get 2)))
                                   (pos-bol 2))))
      (ann-create a 1 3 "Before.")
      (with-current-buffer "*Annotations*"
        (save-excursion
          (goto-char (window-start window))
          (should (equal "   2  line 2" (ann-test-list-row))))))))

(ert-deftest ann-list-ignores-edits-to-lines-it-does-not-show ()
  (ann-test-with-two-buffers
    (ann-create a 8 15 "Note.")
    (ann-list)
    (let ((renders 0))
      (cl-letf* ((render (symbol-function 'ann--list-render))
                 ((symbol-function 'ann--list-render)
                  (lambda () (cl-incf renders) (funcall render))))
        (with-current-buffer a
          (goto-char 23)
          (insert "x"))
        (ann-test-settle)
        (should (= 0 renders))))))

(ert-deftest ann-list-waits-to-be-shown-to-be-rebuilt ()
  (ann-test-with-two-buffers
    (ann-create a 1 7 "First.")
    (ann-list)
    (switch-to-buffer a)
    (let ((renders 0))
      (cl-letf* ((render (symbol-function 'ann--list-render))
                 ((symbol-function 'ann--list-render)
                  (lambda () (cl-incf renders) (funcall render))))
        (ann-create a 8 14 "Second.")
        (with-current-buffer a
          (goto-char 1)
          (insert "new\n"))
        (ann-test-settle)
        (should (= 0 renders))
        (switch-to-buffer "*Annotations*")
        (run-hook-with-args 'window-buffer-change-functions (selected-window))
        (should (= 1 renders))
        (should (string-search "#2" (ann-test-list)))))))

(ert-deftest ann-next-error-rebuilds-a-hidden-list ()
  (ann-test-with-two-buffers
    (ann-create a 8 14 "First.")
    (ann-list)
    (switch-to-buffer a)
    (ann-create a 1 7 "Before.")
    (next-error nil t)
    (should (equal (list a 1) (list (window-buffer) (window-point))))))

(ert-deftest ann-list-compares-an-outdated-region-once ()
  (require 'smerge-mode)
  (ann-test-with-two-buffers
    (ann-create a 8 15 "Edited.")
    (with-current-buffer a
      (goto-char 9)
      (insert "x"))
    (ann-list)
    (let ((compared 0))
      (cl-letf* ((refine (symbol-function 'smerge-refine-regions))
                 ((symbol-function 'smerge-refine-regions)
                  (lambda (&rest args) (cl-incf compared) (apply refine args))))
        (with-current-buffer a
          (goto-char 1)
          (insert "new\n"))
        (ann-test-settle)
        (should (string-search "   3 +lxine 2\n" (ann-test-list)))
        (should (memq 'diff-refine-added (ann-test-list-faces "lxine")))
        (should (= 0 compared))))))

(ert-deftest ann-list-context-commands-act-on-the-list ()
  (ann-test-with-two-buffers
    (ann-create a 8 15 "Note.")
    (ann-list)
    (with-current-buffer a
      (ann-list-more-context)
      (should (equal (ann-test-lines 4) (buffer-string))))
    (should (string-search "   1  line 1\n" (ann-test-list)))))

(ert-deftest ann-list-folds-under-its-headings-and-keeps-them-folded ()
  (ann-test-with-two-buffers
    (ann-create a 1 7 "First.\nMore.")
    (ann-create b 1 7 "Second.")
    (ann-list)
    (with-current-buffer "*Annotations*"
      (goto-char (ann--list-find (ann-get 1)))
      (outline-hide-subtree)
      (should (invisible-p (pos-eol)))
      (ann-create a 8 14 "Third.")
      (goto-char (ann--list-find (ann-get 1)))
      (should (invisible-p (pos-eol)))
      (goto-char (ann--list-find (ann-get 3)))
      (should-not (invisible-p (pos-eol))))))

(ert-deftest ann-list-tab-folds-wherever-point-is-in-an-entry ()
  (ann-test-with-two-buffers
    (ann-create a 1 7 "First.\nMore.")
    (ann-create a 8 14 "Second.")
    (ann-list)
    (with-current-buffer "*Annotations*"
      (should (eq 'ann-list-cycle (keymap-lookup ann-list-mode-map "TAB")))
      (should (eq 'ann-list-cycle-all (keymap-lookup ann-list-mode-map "<backtab>")))
      (dolist (line '(0 1 2))
        (goto-char (ann--list-find (ann-get 1)))
        (forward-line line)
        (ann-list-cycle)
        (should (= (ann--list-find (ann-get 1)) (point)))
        (should (invisible-p (pos-eol)))
        (ann-list-cycle)
        (should-not (invisible-p (pos-eol))))
      (goto-char (point-min))
      (ann-list-cycle)
      (should (invisible-p (pos-eol)))
      (ann-list-cycle)
      (should-not (invisible-p (pos-eol))))))

(ert-deftest ann-list-tab-in-an-empty-list-says-so ()
  (ann-test-with-registry
    (ann-list)
    (with-current-buffer "*Annotations*"
      (should-error (ann-list-cycle) :type 'user-error))))

(ert-deftest ann-list-s-tab-cycles-every-heading-from-anywhere ()
  (ann-test-with-two-buffers
    (ann-create a 1 7 "First.")
    (ann-create b 1 7 "Second.")
    (ann-list)
    (with-current-buffer "*Annotations*"
      (goto-char (ann--list-find (ann-get 1)))
      (forward-line 1)
      (ann-list-cycle-all)
      (should (bobp))
      (should (invisible-p (pos-eol)))
      (ann-list-cycle-all)
      (should-not (invisible-p (pos-eol)))
      (goto-char (ann--list-find (ann-get 1)))
      (should-not (invisible-p (point)))
      (should (invisible-p (pos-eol)))
      (ann-list-cycle-all)
      (should-not (invisible-p (pos-eol))))))

(ert-deftest ann-list-moves-by-entry-and-by-buffer ()
  (ann-test-with-two-buffers
    (ann-create a 1 7 "First.")
    (ann-create a 8 14 "Second.")
    (ann-create b 1 7 "Third.")
    (ann-list)
    (with-current-buffer "*Annotations*"
      (goto-char (point-min))
      (ann-list-next-buffer)
      (should (equal "b-buf  1" (ann-test-list-row)))
      (should-error (ann-list-next-buffer) :type 'user-error)
      (ann-list-previous-buffer)
      (should (bobp))
      (outline-hide-subtree)
      (ann-list-next)
      (should (eq (ann-get 3) (ann--at-point)))
      (should-error (ann-list-previous) :type 'user-error))))

(ert-deftest ann-list-visits-the-line-at-point ()
  (ann-test-with-two-buffers
    (ann-create a 8 22 "Note.")
    (ann-list)
    (with-current-buffer "*Annotations*"
      (ann-list-more-context))
    (pcase-dolist (`(,text . ,pos) '(("line 1" . 1) ("line 4" . 22) ("Note." . 8)))
      (with-current-buffer "*Annotations*"
        (goto-char (point-min))
        (search-forward text)
        (ann-list-visit))
      (should (equal (list a pos) (list (window-buffer) (window-point)))))))

(ert-deftest ann-list-visits-a-line-outside-the-narrowing ()
  (ann-test-with-two-buffers
    (ann-create a 8 15 "Note.")
    (with-current-buffer a
      (narrow-to-region 8 22))
    (ann-list)
    (with-current-buffer "*Annotations*"
      (ann-list-more-context)
      (goto-char (point-min))
      (search-forward "line 1")
      (ann-list-visit))
    (should (equal (list a 1) (list (window-buffer) (window-point))))
    (should-not (with-current-buffer a (buffer-narrowed-p)))))

(ert-deftest ann-list-keeps-no-undo-history ()
  (ann-test-with-two-buffers
    (ann-create a 1 7 "Note.")
    (ann-list)
    (with-current-buffer "*Annotations*"
      (should (eq t buffer-undo-list)))))

(ert-deftest ann-list-stays-as-it-was-when-it-fails-to-render ()
  (ann-test-with-two-buffers
    (ann-create a 1 7 "Note.")
    (ann-list)
    (let ((shown (ann-test-list))
          (debug-on-error nil)
          (inhibit-message t))
      (cl-letf (((symbol-function 'ann-anchor-line-numbers)
                 (lambda (&rest _) (error "Broken provider"))))
        (should (ann-annotation-p (ann-create b 1 7 "Another.")))
        (should (equal shown (ann-test-list)))
        (should-error (ann-list)))
      (should (= 2 (length (ann-annotations)))))))

(ert-deftest ann-list-refines-in-a-buffer-whose-directory-is-gone ()
  (ann-test-with-two-buffers
    (ann-create a 8 15 "Edited.")
    (with-current-buffer a
      (setq default-directory "/nonexistent-ann-directory/")
      (goto-char 9)
      (insert "x"))
    (ann-list)
    (should (string-search "   2 +lxine 2\n" (ann-test-list)))))

(ert-deftest ann-list-visits-and-acts-on-the-entry-at-point ()
  (ann-test-with-two-buffers
    (ann-create a 8 14 "First.")
    (ann-create b 1 7 "Outdated.")
    (with-current-buffer b
      (goto-char 2)
      (insert "x"))
    (ann-list)
    (with-current-buffer "*Annotations*"
      (goto-char (ann--list-find (ann-get 2)))
      (should-error (ann-list-copy) :type 'user-error)
      (goto-char (ann--list-find (ann-get 1)))
      (ann-list-copy)
      (should (equal (ann-export (list (ann-get 1))) (current-kill 0)))
      (ann-list-visit))
    (should (equal (list a 8) (list (window-buffer) (window-point))))))

(ert-deftest ann-next-error-steps-through-annotations-across-buffers ()
  (ann-test-with-two-buffers
    (ann-create b 1 7 "Third.")
    (ann-create a 8 14 "Second.")
    (ann-create a 1 7 "First.")
    (ann-list)
    (with-current-buffer "*Annotations*"
      (goto-char (point-min))
      (outline-hide-subtree))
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

(ert-deftest ann-the-buffer-s-commands-skip-outdated-annotations ()
  (ann-test-with-buffer (ann-test-lines 5)
    (ann-create (current-buffer) (ann-test-pos 2) (ann-test-pos 3) "First.")
    (ann-create (current-buffer) (ann-test-pos 4) (ann-test-pos 5) "Second.")
    (goto-char (ann-test-pos 2 1))
    (insert "x")
    (goto-char (point-min))
    (ann-next)
    (should (= (ann-test-pos 4) (point)))
    (ann-next)
    (should (= (ann-test-pos 4) (point)))
    (goto-char (ann-test-pos 2))
    (should-error (ann--at-point) :type 'user-error)))

(ert-deftest ann-the-annotation-at-point-is-the-smallest-on-its-lines ()
  (ann-test-with-buffer "alpha\nbeta gamma\nthird\n"
    (let ((wide (ann-create (current-buffer) 1 23 "Wide."))
          (narrow (ann-create (current-buffer) 3 9 "Narrow.")))
      (goto-char 14)
      (should (eq narrow (ann--at-point)))
      (goto-char 20)
      (should (eq wide (ann--at-point)))
      (narrow-to-region 18 24)
      (should (eq wide (ann--at-point)))
      (widen)
      (ann-delete wide)
      (goto-char 20)
      (should-error (ann--at-point) :type 'user-error))))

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
      (goto-char 8)
      (insert "x")
      (funcall commit "Note.")
      (let ((annotation (ann-get 1)))
        (should (equal "beta\n" (ann-annotation-snapshot annotation)))
        (should (eq 'outdated (ann-status annotation)))))))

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
    (let* ((ann-read-function #'ann-read-edit-buffer)
           (source (current-buffer))
           (highlighted
            (lambda ()
              (with-current-buffer source
                (seq-some (lambda (overlay)
                            (and (equal (ann--region-face (ann--style 'user))
                                        (overlay-get overlay 'face))
                                 (= 1 (overlay-start overlay))
                                 (= 5 (overlay-end overlay))
                                 (not (overlay-get overlay 'ann--view))))
                          (overlays-in 1 4))))))
      (set-window-buffer nil source)
      (ann-add 1 4)
      (with-current-buffer "*ann-edit*"
        (should (derived-mode-p 'text-mode))
        (should ann-edit-mode)
        (should (seq-some (lambda (overlay)
                            (let ((banner (or (overlay-get overlay 'before-string) "")))
                              (and (string-prefix-p "Note on " banner)
                                   (equal '(shadow default)
                                          (get-text-property 0 'face banner)))))
                          (overlays-in (point-min) (point-min))))
        (should (funcall highlighted))
        (insert "Written.")
        (ann-edit-commit))
      (should-not (get-buffer "*ann-edit*"))
      (should (eq source (window-buffer)))
      (should (equal "Written." (ann-annotation-text (ann-get 1))))
      (should-not (funcall highlighted))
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
      (should (equal "▌ Typed\n" (ann-test-visible preview)))
      (should (equal "▌ Typed\n" (ann-test-header))))))

(ert-deftest ann-the-inline-reader-draws-on-a-line-narrowed-away ()
  (ann-test-with-buffer "one\ntwo\n  three\n"
    (let ((ann-read-function #'ann-read-inline)
          (source (current-buffer))
          (preview nil))
      (ann-create source 9 17 "Old.")
      (narrow-to-region 1 5)
      (cl-letf (((symbol-function 'read-string)
                 (lambda (&rest _)
                   (with-temp-buffer
                     (run-hooks 'minibuffer-setup-hook)
                     (insert "Typed")
                     (with-current-buffer source
                       (save-restriction
                         (widen)
                         (dolist (overlay (overlays-in (point-min) (point-max)))
                           (unless (overlay-get overlay 'ann--view)
                             (setq preview
                                   (list (overlay-start overlay)
                                         (ann-test-visible
                                          (overlay-get overlay 'before-string))))))))
                     "Typed"))))
        (ann-list)
        (with-current-buffer "*Annotations*"
          (goto-char (ann--list-find (ann-get 1)))
          (call-interactively #'ann-edit-at-point)))
      (should (equal '(9 "▌ Typed\n") preview)))))

(ert-deftest ann-the-readers-draw-in-the-author-s-style ()
  (ann-test-with-buffer "one\ntwo\n"
    (let ((ann--authors (copy-alist ann--authors))
          (source (current-buffer))
          (preview nil))
      (ann-define-author 'tool :label "tool" :color 'ann-test-red)
      (ann-test-colors "#000000" "#ffffff")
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
      (should (equal "▌tool: Typed\n" (ann-test-visible preview)))
      (should (equal "#ff0000" (ann-test-face preview 0 :background)))
      (should (equal "#140000" (ann-test-face preview 8 :background)))
      (let ((ann-read-function #'ann-read-edit-buffer))
        (set-window-buffer nil source)
        (ann-edit-at-point (ann-get 1))
        (should (seq-some (lambda (overlay)
                            (and (equal "#140000" (plist-get (overlay-get overlay 'face)
                                                             :background))
                                 (= 1 (overlay-start overlay))
                                 (= 5 (overlay-end overlay))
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

(ert-deftest ann-export-leaves-out-outdated-annotations ()
  (ann-test-with-buffer "alpha\nbeta\n"
    (ann-create (current-buffer) 1 6 "Outdated.")
    (ann-create (current-buffer) 7 11 "Current.")
    (goto-char 2)
    (insert "x")
    (should (string-search "Current." (ann-export)))
    (should-not (string-search "Outdated." (ann-export)))))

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

(ert-deftest ann-copy-and-write-export-the-current-annotations ()
  (ann-test-with-two-buffers
    (ann-create a 1 7 "In a.")
    (ann-create b 1 7 "In b.")
    (ann-create b 8 14 "Outdated.")
    (with-current-buffer b
      (goto-char 9)
      (insert "x"))
    (with-current-buffer a
      (ann-copy)
      (should (equal (ann-export (ann-annotations :status 'current))
                     (current-kill 0)))
      (should-not (string-search "Outdated." (current-kill 0)))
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

(ert-deftest ann-the-list-cannot-be-annotated ()
  (ann-test-with-buffer "one\n"
    (ann-create (current-buffer) 1 4 "Note.")
    (ann-list)
    (with-current-buffer "*Annotations*"
      (should-error (ann-add (point-min) (point-max)) :type 'user-error))))

(provide 'ann-tests)
;;; ann-tests.el ends here
