;;; ann-magit.el --- Annotations in Magit diffs -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Lautaro Emanuel

;; Author: Lautaro Emanuel
;; URL: https://github.com/emlautarom1/ann.el

;;; Commentary:

;; The provider for Magit's status, diff and revision buffers.  Their hunks are
;; read from Magit's sections and handed to `ann-diff'; the annotations are
;; found again after each refresh; and a diff or revision buffer is locked to
;; its value when it gets its first annotation, so Magit does not reuse it for
;; another.  See docs/integrations.md.

;;; Code:

(require 'ann)
(require 'ann-diff)
(require 'magit)

(defun ann-magit--diff-p ()
  "Return non-nil if the current buffer is a Magit buffer showing diffs."
  (derived-mode-p '(magit-status-mode magit-diff-mode)))

(defun ann-magit--hunks ()
  "Return the hunks of the current Magit buffer."
  (let (hunks)
    (when magit-root-section
      (magit-map-sections
       (lambda (section)
         (when-let* (((magit-section-match 'hunk section))
                     ((oref section to-range))
                     ((not (oref section combined)))
                     (file (oref section parent))
                     (diff (oref file parent)))
           (push (ann-diff-hunk-create
                  :beg (ann-magit--position (oref section content))
                  :end (ann-magit--position (oref section end))
                  :old (car (oref section from-range))
                  :new (car (oref section to-range))
                  :file (oref file value)
                  :diff (oref diff type))
                 hunks)))))
    (sort hunks (lambda (a b) (< (ann-diff-hunk-beg a) (ann-diff-hunk-beg b))))))

(defun ann-magit--position (position)
  "Return POSITION, a marker or an integer, as an integer."
  (if (markerp position) (marker-position position) position))

(cl-defmethod ann-anchor-region (beg end &context (major-mode magit-mode))
  "Return BEG..END as whole lines of one hunk, when MAJOR-MODE shows diffs."
  (if (ann-magit--diff-p)
      (ann-diff-region beg end (ann-magit--hunks))
    (cl-call-next-method)))

(cl-defmethod ann-anchor-segments (&context (major-mode magit-mode)
                                            &optional beg end)
  "Return the two sides of the hunks around BEG..END, or of every hunk.
This is the method when MAJOR-MODE shows diffs."
  (if (ann-magit--diff-p)
      (ann-diff-segments (ann-magit--hunks) beg end)
    (cl-call-next-method)))

(cl-defmethod ann-anchor-scope-rank (wanted found &context (major-mode magit-mode))
  "Rank FOUND for WANTED as `ann-diff-scope-rank', when MAJOR-MODE shows diffs."
  (if (ann-magit--diff-p)
      (ann-diff-scope-rank wanted found)
    (cl-call-next-method)))

(cl-defmethod ann-anchor-location (annotation &context (major-mode magit-mode))
  "Return ANNOTATION's file, lines and side, when MAJOR-MODE shows diffs."
  (if (ann-magit--diff-p)
      (ann-diff-location annotation (ann-magit--hunks))
    (cl-call-next-method)))

(cl-defmethod ann-anchor-language (&context (major-mode magit-mode))
  "Return \"diff\" when MAJOR-MODE shows diffs."
  (if (ann-magit--diff-p) "diff" (cl-call-next-method)))

(defun ann-magit--reanchor ()
  "Find the annotations of the current Magit buffer again."
  (ann-reanchor (current-buffer)))

(add-hook 'magit-refresh-buffer-hook #'ann-magit--reanchor)

(defun ann-magit--lock (operation annotation)
  "Lock ANNOTATION's diff or revision buffer, if OPERATION created it.
A buffer already locked, or whose value another buffer is locked to,
is left alone."
  (when (eq operation 'create)
    (with-current-buffer (ann-annotation-buffer annotation)
      (when-let* (((derived-mode-p 'magit-diff-mode))
                  ((not magit-buffer-locked-p))
                  (value (magit-buffer-value))
                  ((not (magit-get-mode-buffer major-mode value))))
        (magit-toggle-buffer-lock)))))

(add-hook 'ann-change-functions #'ann-magit--lock)

(provide 'ann-magit)
;;; ann-magit.el ends here
