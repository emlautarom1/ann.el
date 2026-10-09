;;; ann-diff.el --- Annotations in diff buffers -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Lautaro Emanuel

;; Author: Lautaro Emanuel
;; URL: https://github.com/emlautarom1/ann.el

;;; Commentary:

;; The provider for `diff-mode' buffers, `*vc-diff*' among them, and the code
;; that turns hunks into segments, regions and locations, which `ann-magit'
;; shares.  An annotation in a diff belongs to the diff buffer, and each hunk
;; is searched as its old and its new text.  See docs/integrations.md.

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
  (file nil :documentation "The file it changes.")
  (diff nil :documentation "The diff it is part of, among a buffer's diffs."))

(defun ann-diff-segments (hunks &optional beg end)
  "Return the old and the new side of each of HUNKS as segments.
With BEG or END, only those of the hunks around BEG..END.  A segment's
scope is the list (FILE SIDE DIFF)."
  (mapcan #'ann-diff--hunk-segments
          (seq-filter (lambda (hunk)
                        (and (or (null end) (<= (ann-diff-hunk-beg hunk) end))
                             (or (null beg) (<= beg (ann-diff-hunk-end hunk)))))
                      hunks)))

(defun ann-diff--hunk-segments (hunk)
  "Return the old and the new side of HUNK as segments."
  (let (old new)
    (save-excursion
      (goto-char (ann-diff-hunk-beg hunk))
      (while (< (point) (ann-diff-hunk-end hunk))
        (let ((start (if (eolp) (point) (1+ (point)))))
          (pcase (char-after)
            ((or ?\s ?\n) (push start old) (push start new))
            (?- (push start old))
            (?+ (push start new))))
        (forward-line 1)))
    (list (ann-diff--segment hunk 'old (ann-diff-hunk-old hunk) old)
          (ann-diff--segment hunk 'new (ann-diff-hunk-new hunk) new))))

(defun ann-diff--segment (hunk side line starts)
  "Return the SIDE of HUNK, from LINE, whose lines start at STARTS reversed."
  (ann-segment-create :scope (list (ann-diff-hunk-file hunk) side
                                   (ann-diff-hunk-diff hunk))
                      :line line
                      :starts (vconcat (nreverse starts))))

(defun ann-diff-scope-rank (wanted found)
  "Rank the scope FOUND for WANTED: 0 if the same, 1 if only the diff differs."
  (cond ((equal wanted found) 0)
        ((equal (butlast wanted) (butlast found)) 1)))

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
         (segments (ann-diff-segments hunks beg end)))
    (or (seq-some
         (lambda (side)
           (seq-some (lambda (segment)
                       (when (eq side (nth 1 (ann-segment-scope segment)))
                         (ann-diff--segment-location segment beg end)))
                     segments))
         '(new old))
        (buffer-name))))

(defun ann-diff--segment-location (segment beg end)
  "Return the location of the lines of SEGMENT starting in BEG..END, or nil."
  (when-let* ((lines (cl-loop for start across (ann-segment-starts segment)
                              for i from 0
                              for bol = (save-excursion (goto-char start)
                                                        (pos-bol))
                              when (and (<= beg bol) (< bol end))
                              collect (+ (ann-segment-line segment) i))))
    (format "%s:%s (%s)"
            (ann-diff--file-location (car (ann-segment-scope segment)))
            (if (cdr lines)
                (format "%d-%d" (car lines) (car (last lines)))
              (car lines))
            (nth 1 (ann-segment-scope segment)))))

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

(cl-defmethod ann-anchor-segments (&context (major-mode diff-mode)
                                            &optional beg end)
  "Return the two sides of the hunks around BEG..END, or of every hunk.
This is the method when MAJOR-MODE is a diff's."
  (ann-diff-segments (ann-diff--hunks end) beg end))

(cl-defmethod ann-anchor-scope-rank (wanted found &context (major-mode diff-mode))
  "Rank FOUND for WANTED as `ann-diff-scope-rank', in a diff's MAJOR-MODE."
  (ann-diff-scope-rank wanted found))

(cl-defmethod ann-anchor-location (annotation &context (major-mode diff-mode))
  "Return ANNOTATION's file, lines and side, when MAJOR-MODE is a diff's."
  (ann-diff-location annotation
                     (ann-diff--hunks (ann-annotation-end annotation))))

(defun ann-diff--reanchor ()
  "Find the annotations of the current diff buffer again."
  (ann-reanchor (current-buffer)))

(with-eval-after-load 'vc
  (add-hook 'vc-diff-finish-functions #'ann-diff--reanchor))

(provide 'ann-diff)
;;; ann-diff.el ends here
