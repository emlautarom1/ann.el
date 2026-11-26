;;; ann-magit.el --- Annotations in Magit diffs -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Lautaro Emanuel

;; Author: Lautaro Emanuel
;; URL: https://github.com/emlautarom1/ann.el

;;; Commentary:

;; The provider for Magit's status, diff and revision buffers.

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
                     (file (oref section parent)))
           (push (ann-diff-hunk-create
                  :beg (ann-magit--position (oref section content))
                  :end (ann-magit--position (oref section end))
                  :old (car (oref section from-range))
                  :new (car (oref section to-range))
                  :file (oref file value))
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

(cl-defmethod ann-anchor-location (annotation &context (major-mode magit-mode))
  "Return ANNOTATION's file, lines and side, when MAJOR-MODE shows diffs."
  (if (ann-magit--diff-p)
      (ann-diff-location annotation (ann-magit--hunks))
    (cl-call-next-method)))

(cl-defmethod ann-anchor-line-numbers (beg end &context (major-mode magit-mode))
  "Return the numbers of the lines in BEG..END on their side.
That is when MAJOR-MODE shows diffs."
  (if (ann-magit--diff-p)
      (ann-diff-line-numbers beg end (ann-magit--hunks))
    (cl-call-next-method)))

(cl-defmethod ann-anchor-language (&context (major-mode magit-mode))
  "Return \"diff\" when MAJOR-MODE shows diffs."
  (if (ann-magit--diff-p) "diff" (cl-call-next-method)))

;; A hunk's section identity holds its `@@' ranges, which change with any edit
;; above it or any staging, so it cannot replace the search.
(defun ann-magit--refresh ()
  "Find the annotations of the current Magit buffer again."
  (ann-refresh (current-buffer)))

(add-hook 'magit-refresh-buffer-hook #'ann-magit--refresh)

(defun ann-magit--lock (operation annotation)
  "Lock ANNOTATION's diff or revision buffer, if OPERATION created it.
Magit would show the next commit or range in the same buffer, and the
refresh would look for ANNOTATION there.  A buffer whose value another
buffer is locked to is left alone, since locking would kill it."
  (when (eq operation 'create)
    (with-current-buffer (ann-annotation-buffer annotation)
      (when-let* (((derived-mode-p 'magit-diff-mode))
                  ((not magit-buffer-locked-p))
                  (value (magit-buffer-value))
                  ((not (magit-get-mode-buffer major-mode value))))
        (magit-toggle-buffer-lock)))))

(add-hook 'ann-change-functions #'ann-magit--lock)

;;;###autoload (with-eval-after-load 'ann (with-eval-after-load 'magit (require 'ann-magit)))

(provide 'ann-magit)
;;; ann-magit.el ends here
