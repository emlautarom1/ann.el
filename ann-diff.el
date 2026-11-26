;;; ann-diff.el --- Annotations in diff buffers -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Lautaro Emanuel

;; Author: Lautaro Emanuel
;; URL: https://github.com/emlautarom1/ann.el

;;; Commentary:

;; The provider for `diff-mode' buffers, `*vc-diff*' among them, and the code
;; that turns hunks into regions and locations, which `ann-magit' shares.  An
;; annotation in a diff belongs to the diff buffer, and is located by the file
;; and the lines it shows on one side of the diff.  See docs/integrations.md.

;;; Code:

(require 'ann)
(require 'diff-mode)

(cl-defstruct (ann-diff-hunk (:constructor ann-diff-hunk-create)
                             (:copier nil))
  "A hunk of a unified diff, as a buffer shows it."
  (beg nil :documentation "Where the line after its `@@' header starts.")
  (end nil :documentation "Where the line after its last line starts.")
  (old nil :documentation "The number of its first line on the old side.")
  (new nil :documentation "The number of its first line on the new side.")
  (file nil :documentation "The file it changes."))

(defun ann-diff-region (beg end hunks)
  "Return BEG..END as whole lines of one of HUNKS, as (BEG . END).
Signal a `user-error' if those lines are not all in one hunk."
  (let* ((beg (save-excursion (goto-char beg) (pos-bol)))
         (end (save-excursion
                (goto-char end)
                (if (and (bolp) (< beg (point)))
                    (point)
                  (min (point-max) (pos-bol 2))))))
    (unless (seq-find (lambda (hunk)
                        (and (<= (ann-diff-hunk-beg hunk) beg)
                             (<= end (ann-diff-hunk-end hunk))))
                      hunks)
      (user-error "A region in a diff must lie within one hunk"))
    (cons beg end)))

(defun ann-diff-location (annotation hunks)
  "Return the file and lines of ANNOTATION's region in HUNKS, with their side.
The side is the new one when the region holds any of its lines."
  (let* ((beg (marker-position (ann-annotation-beg annotation)))
         (end (marker-position (ann-annotation-end annotation)))
         (hunk (ann-diff--hunk-at beg hunks))
         (lines (and hunk (ann-diff--lines hunk beg end))))
    (or (seq-some
         (pcase-lambda (`(,side . ,number))
           (when-let* ((numbers (delq nil (mapcar number lines))))
             (format "%s:%s (%s)"
                     (ann-diff--file-location (ann-diff-hunk-file hunk))
                     (if (cdr numbers)
                         (format "%d-%d" (car numbers) (car (last numbers)))
                       (car numbers))
                     side)))
         '((new . cdr) (old . car)))
        (buffer-name))))

(defun ann-diff-line-numbers (beg end hunks)
  "Return the number of each line starting in BEG..END, in a diff of HUNKS.
A line of a hunk has its number on the new side, or on the old side
when it was removed; any other line has nil."
  (save-excursion
    (goto-char beg)
    (let (numbers)
      (while (< (point) end)
        (if-let* ((hunk (ann-diff--hunk-at (point) hunks)))
            (let ((stop (min end (ann-diff-hunk-end hunk))))
              (pcase-dolist (`(,old . ,new) (ann-diff--lines hunk (point) stop))
                (push (or new old) numbers))
              (goto-char stop))
          (push nil numbers)
          (forward-line 1)))
      (nreverse numbers))))

(defun ann-diff--hunk-at (pos hunks)
  "Return the one of HUNKS whose lines POS is in, or nil."
  (seq-find (lambda (hunk)
              (and (<= (ann-diff-hunk-beg hunk) pos)
                   (< pos (ann-diff-hunk-end hunk))))
            hunks))

(defun ann-diff--lines (hunk beg end)
  "Return the numbers of each line of HUNK starting in BEG..END.
Each is (OLD . NEW), the line's number on each side, nil on a side it
is not on."
  (let ((old (ann-diff-hunk-old hunk))
        (new (ann-diff-hunk-new hunk))
        lines)
    (save-excursion
      (goto-char (ann-diff-hunk-beg hunk))
      (while (< (point) (min end (ann-diff-hunk-end hunk)))
        (let ((numbers (pcase (char-after)
                         ((or ?\s ?\n) (prog1 (cons old new)
                                         (cl-incf old)
                                         (cl-incf new)))
                         (?- (prog1 (cons old nil) (cl-incf old)))
                         (?+ (prog1 (cons nil new) (cl-incf new)))
                         (_ (cons nil nil)))))
          (when (<= beg (point))
            (push numbers lines)))
        (forward-line 1)))
    (nreverse lines)))

(defun ann-diff--file-location (name)
  "Return the name a location gives the file a diff calls NAME.
The file is looked for from `default-directory' up, since a diff names
files from the root of its tree; NAME stays as it is when none is found."
  (if-let* ((directory (and name
                            (locate-dominating-file
                             default-directory
                             (lambda (directory)
                               (file-regular-p
                                (expand-file-name name directory)))))))
      (ann-location-file-name (expand-file-name name directory))
    name))

;;;; diff-mode

(defun ann-diff--hunks (&optional end)
  "Return the hunks of the current `diff-mode' buffer, up to END if given."
  (save-excursion
    (goto-char (point-min))
    (let ((header (concat "^--- \\([^\t\n]+\\)\\|^\\+\\+\\+ \\([^\t\n]+\\)\\|"
                          diff-hunk-header-re-unified))
          hunks old-file file)
      (while (and (re-search-forward header nil t)
                  (or (null end) (<= (match-beginning 0) end)))
        (cond
         ((match-beginning 1)
          (setq old-file (match-string-no-properties 1)))
         ((match-beginning 2)
          (setq file (ann-diff--file-name (match-string-no-properties 2)
                                          old-file)))
         (t
          (let ((old (string-to-number (match-string 3)))
                (old-lines (if (match-beginning 4)
                               (string-to-number (match-string 4))
                             1))
                (new (string-to-number (match-string 5)))
                (new-lines (if (match-beginning 6)
                               (string-to-number (match-string 6))
                             1)))
            (forward-line 1)
            (let ((beg (point)))
              (ann-diff--skip-body old-lines new-lines)
              (push (ann-diff-hunk-create :beg beg :end (point) :old old
                                          :new new :file file)
                    hunks))))))
      (nreverse hunks))))

(defun ann-diff--file-name (new old)
  "Return the file a diff changes, from its NEW and OLD names."
  (replace-regexp-in-string "\\`[ab]/" ""
                            (if (and old (equal new "/dev/null")) old new)))

(defun ann-diff--skip-body (old new)
  "Move past the body of a hunk that holds OLD and NEW lines."
  (while (and (not (eobp))
              (memq (char-after) '(?\s ?\n ?- ?+ ?\\))
              (or (< 0 old) (< 0 new) (eq (char-after) ?\\)))
    (pcase (char-after)
      ((or ?\s ?\n) (cl-decf old) (cl-decf new))
      (?- (cl-decf old))
      (?+ (cl-decf new)))
    (forward-line 1)))

(cl-defmethod ann-anchor-region (beg end &context (major-mode diff-mode))
  "Return BEG..END as whole lines of one hunk, when MAJOR-MODE is a diff's."
  (ann-diff-region beg end (ann-diff--hunks end)))

(cl-defmethod ann-anchor-location (annotation &context (major-mode diff-mode))
  "Return ANNOTATION's file, lines and side, when MAJOR-MODE is a diff's."
  (ann-diff-location annotation
                     (ann-diff--hunks (ann-annotation-end annotation))))

(cl-defmethod ann-anchor-line-numbers (beg end &context (major-mode diff-mode))
  "Return the numbers of the lines in BEG..END on their side.
That is when MAJOR-MODE is a diff's."
  (ann-diff-line-numbers beg end (ann-diff--hunks end)))

(defun ann-diff--refresh ()
  "Find the annotations of the current diff buffer again."
  (ann-refresh (current-buffer)))

(with-eval-after-load 'vc
  (add-hook 'vc-diff-finish-functions #'ann-diff--refresh))

;;;###autoload (with-eval-after-load 'ann (with-eval-after-load 'diff-mode (require 'ann-diff)))

(provide 'ann-diff)
;;; ann-diff.el ends here
