;;; ann.el --- Annotate regions of any buffer -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Lautaro Emanuel

;; Author: Lautaro Emanuel
;; Version: 0.1.0
;; Package-Requires: ((emacs "30.1"))
;; Keywords: convenience, tools
;; URL: https://github.com/emlautarom1/ann.el

;;; Commentary:

;; Attach annotations to regions of any buffer, list them in the
;; `*Annotations*' buffer, and export the current ones as text or through the
;; API.  The design is described in docs/architecture.md.

;;; Code:

(require 'cl-lib)
(require 'project)
(require 'subr-x)

(defgroup ann nil
  "Annotate regions of any buffer."
  :group 'tools
  :prefix "ann-")

(defface ann-region
  '((((class color) (background light)) :background "#fff4c2" :extend t)
    (((class color) (background dark)) :background "#4b4220" :extend t)
    (t :inherit highlight :extend t))
  "Face of a region annotated by `user'.")

(defface ann-header
  '((((class color) (background light))
     :background "#fff9de" :foreground "#6b5900" :extend t)
    (((class color) (background dark))
     :background "#3a3420" :foreground "#e6d394" :extend t)
    (t :inherit shadow :extend t))
  "Face of a note by `user', drawn above its region.")

(defcustom ann-read-function #'ann-read-minibuffer
  "Function that reads the note of an annotation.
It is called with a prompt, the initial text or nil, the annotation,
not yet registered when it is new, and a callback that takes the text.
It may return before calling the callback."
  :type '(choice (function-item ann-read-minibuffer)
                 (function-item ann-read-edit-buffer)
                 (function-item ann-read-inline)
                 function))

(defcustom ann-edit-major-mode #'text-mode
  "Major mode of the buffer in which `ann-read-edit-buffer' reads a note."
  :type 'function)

(defcustom ann-edit-display-action
  '((display-buffer-reuse-window display-buffer-below-selected)
    (window-height . 10))
  "Display action for the buffer in which `ann-read-edit-buffer' reads a note."
  :type 'sexp)

(defcustom ann-format-function #'ann-format-markdown
  "Function that turns a list of annotations into the text of the export."
  :type 'function)

(defcustom ann-context-lines 3
  "Number of lines above and below a region that tell identical texts apart.
When a rebuilt buffer is refreshed, of the texts identical to an
annotation's, the one with the most of these lines unchanged wins.  More
lines tell them apart better and fewer make a refresh faster; 0 ranks
them by distance alone."
  :type 'natnum)

(defvar ann-location-directory nil
  "Directory a location names files relative to, or nil for their projects'.
A program binds it around `ann-export' to name files from where it runs.")

;;;; Model

(cl-defstruct (ann-annotation (:constructor ann--make-annotation)
                              (:copier nil))
  "A note attached to a region of a buffer."
  (id nil :documentation "An integer, unique for the session.")
  (buffer nil :documentation "The annotated buffer.")
  (beg nil :documentation "A marker at the start of the region.")
  (end nil :documentation "A marker at the end of the region.")
  (text nil :documentation "The note.")
  (author 'user :documentation "A symbol naming a defined author.")
  (snapshot nil :documentation "The annotated text.")
  (line nil :documentation "The line the region started on when last found.")
  (column nil :documentation "Where the region starts in its first line.")
  (above nil :documentation "Lines above the region when last found, nearest first.")
  (below nil :documentation "Lines below the region when last found, nearest first."))

(defvar ann--registry (make-hash-table)
  "Every annotation, by id.")

(defvar ann--last-id 0
  "The id of the last annotation created.")

(defvar ann-change-functions nil
  "Abnormal hook run after an annotation is created, edited or deleted.
Each function is called with the operation, one of `create', `edit' and
`delete', and the annotation.")

(defvar ann--authors nil
  "Alist of the defined authors, (NAME . PLIST); see `ann-define-author'.")

(cl-defun ann-define-author (name &key label (header-face 'ann-header)
                                  (region-face 'ann-region))
  "Define the author NAME, whose notes are drawn with its LABEL and faces.
LABEL is a string shown before each note, or nil.  HEADER-FACE draws the
note above its region and REGION-FACE the region."
  (setf (alist-get name ann--authors)
        (list :label label :header-face header-face :region-face region-face))
  name)

(ann-define-author 'user)

(defun ann--author (name property)
  "Return PROPERTY of the author NAME."
  (plist-get (alist-get name ann--authors) property))

(defun ann-create (buffer beg end text &optional author)
  "Annotate BEG..END in BUFFER with the note TEXT, written by AUTHOR.
AUTHOR defaults to `user' and must be defined with `ann-define-author'.
Return the annotation."
  (setq author (or author 'user))
  (unless (assq author ann--authors)
    (error "Undefined author: %S" author))
  (let ((annotation (ann--new buffer beg end)))
    (setf (ann-annotation-text annotation) text
          (ann-annotation-author annotation) author)
    (ann--register annotation)))

(defun ann--new (buffer beg end)
  "Return an annotation of BEG..END in BUFFER, with no note and no id."
  (with-current-buffer buffer
    (save-restriction
      (widen)
      (pcase-let* ((`(,beg . ,end) (ann--region beg end))
                   (annotation (ann--make-annotation
                                :buffer buffer
                                :beg (copy-marker beg t) :end (copy-marker end)
                                :snapshot (buffer-substring-no-properties beg end)
                                :column (- beg (ann--bol beg)))))
        (ann--remember annotation)
        annotation))))

(defun ann--register (annotation)
  "Give ANNOTATION an id and add it to the registry; return it."
  (setf (ann-annotation-id annotation) (cl-incf ann--last-id))
  (puthash ann--last-id annotation ann--registry)
  (with-current-buffer (ann-annotation-buffer annotation)
    (ann--attach))
  (ann--changed 'create annotation)
  annotation)

(defun ann-edit (annotation text)
  "Replace the note of ANNOTATION with TEXT."
  (setf (ann-annotation-text annotation) text)
  (ann--changed 'edit annotation))

(defun ann-delete (annotation)
  "Delete ANNOTATION."
  (let ((id (ann-annotation-id annotation))
        (buffer (ann-annotation-buffer annotation)))
    (when (eq (gethash id ann--registry) annotation)
      (remhash id ann--registry)
      (ann--changed 'delete annotation)
      (set-marker (ann-annotation-beg annotation) nil)
      (set-marker (ann-annotation-end annotation) nil)
      (when (and (buffer-live-p buffer) (null (ann--in buffer)))
        (with-current-buffer buffer
          (ann--detach))))))

(defun ann-get (id)
  "Return the annotation whose id is ID, or nil.
One whose buffer was killed without running its hooks is deleted."
  (when-let* ((annotation (gethash id ann--registry)))
    (if (buffer-live-p (ann-annotation-buffer annotation))
        (progn (ann--order annotation)
               annotation)
      (ann-delete annotation)
      nil)))

(cl-defun ann-annotations (&key buffer status author)
  "Return the annotations in BUFFER, with STATUS, by AUTHOR, in order.
A nil BUFFER, STATUS or AUTHOR matches any; STATUS is a value of
`ann-status'.  The order is by buffer name, then by the start of the
region, its end and the id.  The annotations of buffers killed without
running their hooks are deleted first."
  (ann--prune)
  (ann--select buffer status author))

(defun ann--select (buffer status author)
  "Return the annotations of live buffers in BUFFER, with STATUS, by AUTHOR.
Return them in order, with their markers in order."
  (let (annotations)
    (maphash (lambda (_ annotation)
               (let ((in (ann-annotation-buffer annotation)))
                 (when (and (buffer-live-p in)
                            (or (null buffer) (eq buffer in))
                            (or (null author)
                                (eq author (ann-annotation-author annotation))))
                   (ann--order annotation)
                   (when (or (null status) (eq status (ann-status annotation)))
                     (push annotation annotations)))))
             ann--registry)
    (sort annotations :key #'ann--sort-key :in-place t)))

(defun ann-status (annotation)
  "Return `current' if ANNOTATION's region holds its snapshot, else `outdated'."
  (let ((beg (ann-annotation-beg annotation))
        (end (ann-annotation-end annotation))
        (snapshot (ann-annotation-snapshot annotation)))
    (if (and (ann--in-buffer-p annotation)
             (= (length snapshot) (abs (- end beg)))
             (with-current-buffer (ann-annotation-buffer annotation)
               (save-restriction
                 (widen)
                 (equal snapshot (buffer-substring-no-properties beg end)))))
        'current
      'outdated)))

(defun ann--sort-key (annotation)
  "Return the buffer name, start, end and id of ANNOTATION, its order."
  (list (buffer-name (ann-annotation-buffer annotation))
        (marker-position (ann-annotation-beg annotation))
        (marker-position (ann-annotation-end annotation))
        (ann-annotation-id annotation)))

(defun ann--in (buffer)
  "Return the annotations of BUFFER, in no particular order."
  (let (annotations)
    (maphash (lambda (_ annotation)
               (when (eq buffer (ann-annotation-buffer annotation))
                 (push annotation annotations)))
             ann--registry)
    annotations))

(defun ann--changed (operation annotation)
  "Run `ann-change-functions' with OPERATION and ANNOTATION."
  (run-hook-with-args 'ann-change-functions operation annotation))

(defvar ann--batching nil
  "Non-nil while a batch of changes runs; its views are redrawn after it.")

(defvar ann--batched nil
  "The buffers whose annotations the running batch changed.")

(defun ann--batch (function)
  "Call FUNCTION, then redraw each buffer its changes touched, and the list."
  (if ann--batching
      (funcall function)
    (let ((ann--batching t)
          (ann--batched nil))
      (unwind-protect (funcall function)
        (when ann--batched
          (ann--redraw ann--batched))))))

(defun ann--prune ()
  "Delete the annotations of buffers killed without running their hooks.
`with-temp-buffer' kills its buffer so, which `ann--kill-buffer' misses."
  (let (dead)
    (maphash (lambda (_ annotation)
               (unless (buffer-live-p (ann-annotation-buffer annotation))
                 (push annotation dead)))
             ann--registry)
    (when dead
      (ann--batch (lambda () (mapc #'ann-delete dead))))))

;;;; Anchors

(cl-defgeneric ann-anchor-region (beg end)
  "Return the region the current buffer annotates for BEG..END.
Return it as (BEG . END), or signal a `user-error' if it cannot be
annotated."
  (cons beg end))

(cl-defmethod ann-anchor-region (_beg _end &context (major-mode ann-list-mode))
  "Refuse to annotate when MAJOR-MODE is the list's.
The list is rebuilt after every change, so its annotations would be
outdated at once."
  (user-error "The list of annotations cannot be annotated"))

(cl-defgeneric ann-anchor-location (annotation)
  "Return where the region of ANNOTATION is, for the export.
It is called in ANNOTATION's buffer, widened, with its markers placed."
  (format "%s:%s"
          (if-let* ((file (buffer-file-name)))
              (ann-location-file-name file)
            (buffer-name))
          (ann--lines annotation)))

(cl-defgeneric ann-anchor-language ()
  "Return the tag that fences the current buffer's text in the export."
  (if (derived-mode-p 'emacs-lisp-mode)
      "elisp"
    (replace-regexp-in-string "\\(?:-ts\\)?-mode\\'" ""
                              (symbol-name major-mode))))

(defun ann--bol (pos)
  "Return the start of the line at POS."
  (save-excursion (goto-char pos) (pos-bol)))

(defun ann-location-file-name (file)
  "Return the name a location gives FILE.
While `ann-location-directory' is bound, it is FILE relative to that
directory, both by their true names.  Otherwise it is FILE relative to
its project's root, or abbreviated when it is in no project."
  (if ann-location-directory
      (file-relative-name (file-truename file)
                          (file-truename ann-location-directory))
    (if-let* ((project (project-current nil (file-name-directory file))))
        (file-relative-name file (project-root project))
      (abbreviate-file-name file))))

(defun ann--lines (annotation)
  "Return the line numbers ANNOTATION's region spans, as \"3\" or \"3-5\"."
  (let* ((beg (marker-position (ann-annotation-beg annotation)))
         (end (marker-position (ann-annotation-end annotation)))
         (first (line-number-at-pos beg t))
         (last (line-number-at-pos (if (and (< beg end) (= end (ann--bol end)))
                                       (1- end)
                                     end)
                                   t)))
    (if (= first last)
        (number-to-string first)
      (format "%d-%d" first last))))

(defun ann--neighbors (beg end)
  "Return the lines above and below BEG..END, (ABOVE . BELOW).
Each lists up to `ann-context-lines' lines, (BOL . EOL), nearest first,
fewer at the start or the end of the buffer.  A region ending at the
start of a line ends on the line before, as in `ann--lines'."
  (save-excursion
    (cons (progn (goto-char beg)
                 (cl-loop repeat ann-context-lines
                          while (zerop (forward-line -1))
                          collect (cons (point) (pos-eol))))
          (progn (goto-char end)
                 (unless (and (< beg end) (bolp))
                   (forward-line 1))
                 (cl-loop repeat ann-context-lines
                          while (< (point) (point-max))
                          collect (cons (point) (pos-eol))
                          do (forward-line 1))))))

(defun ann--line-text (line)
  "Return the text of LINE, (BOL . EOL)."
  (buffer-substring-no-properties (car line) (cdr line)))

(defun ann--line-reads-p (line text)
  "Return non-nil if LINE, (BOL . EOL) or nil, reads TEXT, a string or nil."
  (if line
      (and text
           (= (length text) (- (cdr line) (car line)))
           (string= text (ann--line-text line)))
    (null text)))

(defun ann--region (beg end)
  "Return BEG..END as the current buffer annotates it, (BEG . END)."
  (when (= beg end)
    (user-error "The region is empty"))
  (let ((region (ann-anchor-region (min beg end) (max beg end))))
    (when (= (car region) (cdr region))
      (user-error "The region is empty"))
    region))

(defun ann--place (annotation beg end)
  "Put the markers of ANNOTATION at BEG and END in its buffer."
  (let ((buffer (ann-annotation-buffer annotation)))
    (set-marker (ann-annotation-beg annotation) beg buffer)
    (set-marker (ann-annotation-end annotation) end buffer)))

(defun ann--in-buffer-p (annotation)
  "Return non-nil if both markers of ANNOTATION are in its buffer."
  (let ((buffer (ann-annotation-buffer annotation)))
    (and (eq buffer (marker-buffer (ann-annotation-beg annotation)))
         (eq buffer (marker-buffer (ann-annotation-end annotation))))))

(defun ann--order (annotation)
  "Put the markers of ANNOTATION in order, in its live buffer.
Text that replaces a whole region leaves its start after its end, around
the new text.  Markers in no buffer go to the start of the line the
region was last found on, unless ANNOTATION was deleted."
  (let ((id (ann-annotation-id annotation))
        (beg (ann-annotation-beg annotation))
        (end (ann-annotation-end annotation)))
    (cond ((not (ann--in-buffer-p annotation))
           (when (or (null id) (eq annotation (gethash id ann--registry)))
             (ann--park annotation)))
          ((> beg end)
           (let ((pos (marker-position end)))
             (set-marker end beg)
             (set-marker beg pos))))))

(defun ann--park (annotation)
  "Put the markers of ANNOTATION at the start of the line it was last found on."
  (with-current-buffer (ann-annotation-buffer annotation)
    (save-excursion
      (save-restriction
        (widen)
        (goto-char (point-min))
        (forward-line (1- (ann-annotation-line annotation)))
        (ann--place annotation (point) (point))))))

(defun ann--remember (annotation)
  "Record the line ANNOTATION's region starts on and the lines around it."
  (let ((beg (marker-position (ann-annotation-beg annotation))))
    (pcase-let ((`(,above . ,below)
                 (ann--neighbors beg (ann-annotation-end annotation))))
      (setf (ann-annotation-line annotation) (line-number-at-pos beg t)
            (ann-annotation-above annotation) (mapcar #'ann--line-text above)
            (ann-annotation-below annotation) (mapcar #'ann--line-text below)))))

(defun ann--kept (annotation beg end)
  "Return how many of ANNOTATION's neighboring lines are around BEG..END.
The Nth line above or below counts when it reads the Nth recorded on that
side, or when neither exists, for N up to `ann-context-lines'."
  (pcase-let ((`(,above . ,below) (ann--neighbors beg end))
              (recorded-above (ann-annotation-above annotation))
              (recorded-below (ann-annotation-below annotation)))
    (cl-loop repeat ann-context-lines
             count (ann--line-reads-p (pop above) (pop recorded-above))
             count (ann--line-reads-p (pop below) (pop recorded-below)))))

(defun ann--find (annotation)
  "Return where the current buffer holds ANNOTATION's snapshot, (BEG . END).
The match starts at the column the region did.  Of several, it is the
one with the most of the region's neighboring lines unchanged, then the
one nearest the line the region was last found on, then the first.
Return nil when there is none."
  (let ((case-fold-search nil)
        (line (ann-annotation-line annotation))
        (match-bol (point-min))
        (match-line (line-number-at-pos (point-min) t))
        best best-kept best-distance)
    (save-excursion
      (goto-char (point-min))
      (catch 'unbeatable
        (while (search-forward (ann-annotation-snapshot annotation) nil t)
          (let* ((beg (match-beginning 0))
                 (end (match-end 0))
                 (bol (ann--bol beg)))
            (when (= (ann-annotation-column annotation) (- beg bol))
              (setq match-line (+ match-line (count-lines match-bol bol))
                    match-bol bol)
              (let ((kept (ann--kept annotation beg end))
                    (distance (abs (- line match-line))))
                (when (or (null best) (< best-kept kept)
                          (and (= best-kept kept) (< distance best-distance)))
                  (setq best (cons beg end)
                        best-kept kept
                        best-distance distance))
                ;; Later matches are farther, and none keeps more neighbors.
                (when (and (= best-kept (* 2 ann-context-lines))
                           (<= line match-line) (<= best-distance distance))
                  (throw 'unbeatable nil))))
            (goto-char (1+ beg))))))
    best))

(defun ann--location (annotation)
  "Return where the region of ANNOTATION is, from `ann-anchor-location'."
  (ann--order annotation)
  (with-current-buffer (ann-annotation-buffer annotation)
    (save-restriction
      (widen)
      (ann-anchor-location annotation))))

(defun ann-refresh (buffer)
  "Find the annotations of BUFFER again, after its text was rebuilt.
An annotation whose region holds its snapshot stays.  Any other goes
where BUFFER holds its snapshot, starting at the same column, with the
most of its neighboring lines unchanged, nearest the line it was last
found on; or, outdated, to the start of that line."
  (save-match-data
    (when-let* ((annotations (and (buffer-live-p buffer) (ann--in buffer))))
      (with-current-buffer buffer
        (save-excursion
          (save-restriction
            (widen)
            (dolist (annotation annotations)
              (ann--order annotation)
              (if (or (eq 'current (ann-status annotation))
                      (when-let* ((region (ann--find annotation)))
                        (ann--place annotation (car region) (cdr region))
                        t))
                  (ann--remember annotation)
                (ann--park annotation))))))
      (ann--redraw (list buffer)))))

;;;;; Hooks of annotated buffers

(defvar ann--unsettled nil
  "The annotated buffers changed since they were last settled.")

(defvar ann--settle-timer nil
  "The timer that settles `ann--unsettled', when one is pending.")

(defconst ann--buffer-hooks
  '((after-change-functions . ann--after-change)
    (after-change-major-mode-hook . ann--attach)
    (kill-buffer-hook . ann--kill-buffer))
  "The hooks of an annotated buffer, kept through a change of major mode.")

(pcase-dolist (`(,_ . ,function) ann--buffer-hooks)
  (put function 'permanent-local-hook t))

(defun ann--attach ()
  "Add the hooks of an annotated buffer to the current buffer.
A change of major mode adds them again: it keeps them, but while the
global `after-change-functions' is empty Emacs skips the local one until
it is set again."
  (pcase-dolist (`(,hook . ,function) ann--buffer-hooks)
    (add-hook hook function nil t))
  (ann--revert-delicately))

(defun ann--detach ()
  "Remove the hooks of an annotated buffer from the current buffer."
  (pcase-dolist (`(,hook . ,function) ann--buffer-hooks)
    (remove-hook hook function t))
  (when (eq revert-buffer-insert-file-contents-function
            #'revert-buffer-insert-file-contents-delicately)
    (kill-local-variable 'revert-buffer-insert-file-contents-function)))

(defun ann--revert-delicately ()
  "Make the current file buffer revert delicately, keeping its markers."
  (when (and buffer-file-name
             (eq revert-buffer-insert-file-contents-function
                 (default-value 'revert-buffer-insert-file-contents-function)))
    (setq-local revert-buffer-insert-file-contents-function
                #'revert-buffer-insert-file-contents-delicately)))

(defun ann--after-change (&rest _)
  "Settle the current buffer once the current command has finished."
  (unless (memq (current-buffer) ann--unsettled)
    (push (current-buffer) ann--unsettled)
    (unless ann--settle-timer
      (setq ann--settle-timer (run-at-time 0 nil #'ann--settle)))))

(defun ann--settle ()
  "Redraw the changed buffers whose views are stale, and the list if it is."
  (setq ann--settle-timer nil)
  (let ((buffers (seq-filter #'buffer-live-p
                             (prog1 ann--unsettled (setq ann--unsettled nil)))))
    (dolist (buffer buffers)
      (with-demoted-errors "ann: %S"
        (when (ann--view-stale-p buffer)
          (ann--draw buffer))))
    (with-demoted-errors "ann: %S"
      (when (ann--list-stale-p buffers)
        (ann--list-update)))))

(defun ann--kill-buffer ()
  "Delete the annotations of the current buffer."
  (ann--batch (lambda () (mapc #'ann-delete (ann--in (current-buffer))))))

;;;; Views

(defconst ann--priority 50
  "Priority of the overlays: over `hl-line', under the active region.")

(defvar-local ann--hidden nil
  "Non-nil when the annotations of the current buffer are hidden.")
(put 'ann--hidden 'permanent-local t)

(defun ann--draw (buffer)
  "Draw the current annotations of BUFFER from the registry."
  (with-current-buffer buffer
    (save-restriction
      (widen)
      (remove-overlays (point-min) (point-max) 'ann--view t)
      (unless ann--hidden
        (let (lines)
          (dolist (annotation (ann--shown buffer))
            (let ((overlay (make-overlay (ann-annotation-beg annotation)
                                         (ann-annotation-end annotation)
                                         nil t nil)))
              (overlay-put overlay 'ann--view t)
              (overlay-put overlay 'ann-annotation annotation)
              (overlay-put overlay 'priority ann--priority)
              (overlay-put overlay 'face
                           (ann--author (ann-annotation-author annotation)
                                        :region-face)))
            (push annotation
                  (alist-get (ann--bol (ann-annotation-beg annotation)) lines)))
          (pcase-dolist (`(,bol . ,annotations) lines)
            (let ((overlay (make-overlay bol bol))
                  (indent (save-excursion (goto-char bol)
                                          (current-indentation))))
              (setq annotations (nreverse annotations))
              (overlay-put overlay 'ann--view t)
              (overlay-put overlay 'ann--header annotations)
              (overlay-put overlay 'priority ann--priority)
              (overlay-put overlay 'before-string
                           (mapconcat
                            (lambda (annotation)
                              (ann--header-text
                               indent (ann-annotation-text annotation)
                               (ann-annotation-author annotation)))
                            annotations "")))))))))

(defun ann--shown (buffer)
  "Return the annotations to draw in BUFFER, in order."
  (unless (buffer-local-value 'ann--hidden buffer)
    (ann--select buffer 'current nil)))

(defun ann--header-text (indent text author)
  "Return the note TEXT by AUTHOR as drawn above a region at INDENT columns."
  (let ((label (ann--author author :label))
        (face (ann--author author :header-face))
        (margin (make-string indent ?\s)))
    (mapconcat (lambda (line)
                 (concat margin (propertize (concat line "\n") 'face face)))
               (split-string (if label (concat label ": " text) text) "\n")
               "")))

(defun ann--view-stale-p (buffer)
  "Return non-nil if the overlays of BUFFER no longer match its annotations."
  (with-current-buffer buffer
    (save-restriction
      (widen)
      (let ((shown (ann--shown buffer))
            regions headers)
        (dolist (overlay (overlays-in (point-min) (point-max)))
          (when (overlay-get overlay 'ann--view)
            (if (overlay-get overlay 'ann--header)
                (push (overlay-start overlay) headers)
              (push overlay regions))))
        (or (/= (length regions) (length shown))
            (seq-some (lambda (overlay)
                        (let ((annotation (overlay-get overlay 'ann-annotation)))
                          (or (not (memq annotation shown))
                              (/= (overlay-start overlay)
                                  (ann-annotation-beg annotation))
                              (/= (overlay-end overlay)
                                  (ann-annotation-end annotation)))))
                      regions)
            (not (equal (sort headers #'<)
                        (sort (seq-uniq
                               (mapcar (lambda (annotation)
                                         (ann--bol (ann-annotation-beg
                                                    annotation)))
                                       shown))
                              #'<))))))))

(defun ann--update-views (_operation annotation)
  "Redraw the buffer of ANNOTATION and the list after a change to it.
In a batch, leave it for the end of the batch."
  (if ann--batching
      (cl-pushnew (ann-annotation-buffer annotation) ann--batched)
    (ann--redraw (list (ann-annotation-buffer annotation)))))

(defun ann--redraw (buffers)
  "Redraw the live ones of BUFFERS, then the list."
  (dolist (buffer buffers)
    (when (buffer-live-p buffer)
      (ann--draw buffer)))
  (ann--list-update))

(add-hook 'ann-change-functions #'ann--update-views)

(defun ann-toggle-display ()
  "Hide the annotations of the current buffer, or show them again."
  (interactive)
  (setq ann--hidden (not ann--hidden))
  (ann--draw (current-buffer))
  (message (if ann--hidden "Annotations hidden" "Annotations shown")))

;;;;; The list

(defconst ann--list-buffer-name "*Annotations*"
  "Name of the buffer that lists the annotations.")

(defvar-local ann--list-statuses nil
  "A hash table of the status the list shows for each annotation.")

(defvar-keymap ann-list-mode-map
  "RET" #'ann-list-visit
  "o" #'ann-list-visit-other-window
  "n" #'ann-list-next
  "p" #'ann-list-previous
  "e" #'ann-edit-at-point
  "k" #'ann-delete-at-point
  "w" #'ann-list-copy
  "W" #'ann-copy)

(define-derived-mode ann-list-mode special-mode "Annotations"
  "Major mode of the list of annotations.
\\{ann-list-mode-map}"
  (setq-local revert-buffer-function #'ann--list-revert
              next-error-function #'ann-list-next-error))

;;;###autoload
(defun ann-list ()
  "List the annotations in the `*Annotations*' buffer."
  (interactive)
  (let ((buffer (get-buffer-create ann--list-buffer-name)))
    (with-current-buffer buffer
      (unless (derived-mode-p 'ann-list-mode)
        (ann-list-mode))
      (ann--list-render))
    (setq next-error-last-buffer buffer)
    (pop-to-buffer buffer)))

(defun ann--list-update ()
  "Rebuild the list of annotations, if it exists."
  (when-let* ((buffer (get-buffer ann--list-buffer-name)))
    (with-current-buffer buffer
      (when (derived-mode-p 'ann-list-mode)
        (ann--list-render)))))

(defun ann--list-stale-p (buffers)
  "Return non-nil if the list shows a wrong status for an annotation of BUFFERS."
  (when-let* ((list (get-buffer ann--list-buffer-name))
              (shown (buffer-local-value 'ann--list-statuses list)))
    (seq-some (lambda (buffer)
                (seq-some (lambda (annotation)
                            (not (eq (gethash annotation shown)
                                     (ann-status annotation))))
                          (ann--in buffer)))
              buffers)))

(defun ann--list-revert (&rest _)
  "Rebuild the list of annotations."
  (ann--list-render))

(defun ann--list-render ()
  "Fill the current buffer with the list of annotations.
Point, in the buffer and in its windows, stays on the same annotation."
  (let* ((inhibit-read-only t)
         (current (get-text-property (point) 'ann-annotation))
         (line (line-number-at-pos))
         (windows (mapcar (lambda (window)
                            (cons window (get-text-property
                                          (window-point window)
                                          'ann-annotation)))
                          (get-buffer-window-list nil nil t)))
         (annotations (ann--select nil nil nil)))
    (setq ann--list-statuses (make-hash-table :test #'eq))
    (erase-buffer)
    (unless annotations
      (insert "No annotations.\n"))
    (while annotations
      (let* ((buffer (ann-annotation-buffer (car annotations)))
             (group (seq-take-while (lambda (annotation)
                                      (eq buffer (ann-annotation-buffer
                                                  annotation)))
                                    annotations)))
        (setq annotations (nthcdr (length group) annotations))
        (unless (bobp)
          (insert "\n"))
        (insert (propertize (format "%s (%d)" (buffer-name buffer)
                                    (length group))
                            'face 'bold)
                "\n")
        (mapc #'ann--list-insert group)))
    (goto-char (or (ann--list-find current)
                   (progn (goto-char (point-min))
                          (forward-line (1- line))
                          (point))))
    (pcase-dolist (`(,window . ,annotation) windows)
      (when-let* ((pos (ann--list-find annotation)))
        (set-window-point window pos)))))

(defun ann--list-insert (annotation)
  "Insert the entry of ANNOTATION."
  (let ((start (point))
        (lines (split-string (ann-annotation-text annotation) "\n"))
        (status (ann-status annotation)))
    (puthash annotation status ann--list-statuses)
    (insert (format "  #%d %s %s"
                    (ann-annotation-id annotation)
                    (with-current-buffer (ann-annotation-buffer annotation)
                      (save-restriction
                        (widen)
                        (ann--lines annotation)))
                    (ann-annotation-author annotation)))
    (when (eq 'outdated status)
      (insert " " (propertize "outdated" 'face 'warning)))
    (insert ": " (car lines) "\n")
    (dolist (line (cdr lines))
      (insert "    " line "\n"))
    (put-text-property start (point) 'ann-annotation annotation)))

(defun ann--list-find (annotation)
  "Return where the entry of ANNOTATION starts in the list, or nil."
  (when annotation
    (let ((pos (point-min)))
      (while (and pos (not (eq annotation
                               (get-text-property pos 'ann-annotation))))
        (setq pos (next-single-property-change pos 'ann-annotation)))
      pos)))

(defun ann--list-starts ()
  "Return where each entry of the list starts."
  (let ((pos (point-min))
        starts)
    (while pos
      (when (get-text-property pos 'ann-annotation)
        (push pos starts))
      (setq pos (next-single-property-change pos 'ann-annotation)))
    (nreverse starts)))

(defun ann-list-next (&optional n)
  "Move to the Nth next entry of the list."
  (interactive "p")
  (setq n (or n 1))
  (let ((starts (ann--list-starts)))
    (dotimes (_ (abs n))
      (goto-char (or (if (< 0 n)
                         (seq-find (lambda (pos) (< (point) pos)) starts)
                       (seq-find (lambda (pos) (< pos (point)))
                                 (reverse starts)))
                     (user-error "No more annotations"))))))

(defun ann-list-previous (&optional n)
  "Move to the Nth previous entry of the list."
  (interactive "p")
  (ann-list-next (- (or n 1))))

(defun ann-list-visit (&optional other-window)
  "Visit the region of the annotation at point.
With OTHER-WINDOW non-nil, visit it in another window."
  (interactive)
  (let ((annotation (ann--at-point)))
    (funcall (if other-window
                 #'switch-to-buffer-other-window
               #'pop-to-buffer-same-window)
             (ann-annotation-buffer annotation))
    (ann--goto annotation)))

(defun ann-list-visit-other-window ()
  "Visit the region of the annotation at point in another window."
  (interactive)
  (ann-list-visit t))

(defun ann-list-copy ()
  "Copy the export of the annotation at point, unless it is outdated."
  (interactive)
  (let ((annotation (ann--at-point)))
    (when (eq 'outdated (ann-status annotation))
      (user-error "Annotation #%d is outdated" (ann-annotation-id annotation)))
    (kill-new (ann-export (list annotation)))
    (message "Copied 1 annotation")))

(defun ann-list-next-error (&optional n reset)
  "Visit the Nth next annotation in the list, from the first when RESET.
This is the `next-error-function' of the list."
  (interactive "p")
  (setq n (prefix-numeric-value n))
  (with-current-buffer (if (next-error-buffer-p (current-buffer))
                           (current-buffer)
                         (next-error-find-buffer
                          nil nil (lambda () (derived-mode-p 'ann-list-mode))))
    (when reset
      (goto-char (point-min)))
    (unless (zerop n)
      (ann-list-next n))
    (when-let* ((window (get-buffer-window (current-buffer) t)))
      (set-window-point window (point)))
    (let ((annotation (ann--at-point))
          (list (current-buffer)))
      (pop-to-buffer (ann-annotation-buffer annotation))
      (ann--goto annotation)
      (next-error-found list (current-buffer)))))

(defun ann--goto (annotation)
  "Move point to the start of ANNOTATION's region, widening if needed."
  (ann--order annotation)
  (let ((pos (marker-position (ann-annotation-beg annotation))))
    (unless (<= (point-min) pos (point-max))
      (widen))
    (goto-char pos)))

;;;;; Navigation

(defun ann-next (&optional n)
  "Move to the Nth next annotation in the current buffer, wrapping around."
  (interactive "p")
  (ann--step (or n 1)))

(defun ann-previous (&optional n)
  "Move to the Nth previous annotation in the current buffer, wrapping around."
  (interactive "p")
  (ann--step (- (or n 1))))

(defun ann--step (n)
  "Move to the Nth next annotation, or the -Nth previous one, wrapping around.
Only the annotations starting in the accessible portion count."
  (let ((starts (seq-uniq
                 (cl-loop for annotation in (ann-annotations
                                             :buffer (current-buffer)
                                             :status 'current)
                          for pos = (marker-position
                                     (ann-annotation-beg annotation))
                          unless (or (< pos (point-min)) (< (point-max) pos))
                          collect pos))))
    (unless starts
      (user-error (if (buffer-narrowed-p)
                      "No annotations in the narrowed region"
                    "No annotations in this buffer")))
    (dotimes (_ (abs n))
      (goto-char (if (< 0 n)
                     (or (seq-find (lambda (pos) (< (point) pos)) starts)
                         (car starts))
                   (or (seq-find (lambda (pos) (< pos (point)))
                                 (reverse starts))
                       (car (last starts))))))))

(defvar-keymap ann-repeat-map
  :doc "Repeat map of `ann-next' and `ann-previous'."
  :repeat t
  "n" #'ann-next
  "p" #'ann-previous)

;;;; Input

(defun ann--region-or-line ()
  "Return the active region, or the current line, as a list (BEG END)."
  (if (use-region-p)
      (list (region-beginning) (region-end))
    (list (pos-bol) (min (point-max) (1+ (pos-eol))))))

;;;###autoload
(defun ann-add (beg end)
  "Annotate the region from BEG to END as `user'.
Interactively, annotate the active region, or the current line."
  (interactive (ann--region-or-line))
  (let ((pending (ann--new (current-buffer) beg end)))
    (setq deactivate-mark t)
    (when ann--hidden
      (setq ann--hidden nil)
      (ann--draw (current-buffer)))
    (ann--read (format "Note on %s: " (ann--location pending))
               nil pending
               (lambda (text)
                 (ann--commit pending text)))))

(defun ann--commit (pending text)
  "Register the PENDING annotation with the note TEXT.
Its snapshot stays the text the note was written about, so it is
outdated if that text changed while the note was written."
  (when (ann-annotation-id pending)
    (error "The note of annotation #%d was already committed"
           (ann-annotation-id pending)))
  (unless (buffer-live-p (ann-annotation-buffer pending))
    (user-error "The annotated buffer was killed"))
  (setf (ann-annotation-text pending) text)
  (ann--register pending))

(defun ann-edit-at-point (annotation)
  "Edit the note of ANNOTATION, the annotation at point."
  (interactive (list (ann--at-point)))
  (ann--read (format "Note #%d on %s: " (ann-annotation-id annotation)
                     (ann--location annotation))
             (ann-annotation-text annotation) annotation
             (lambda (text)
               (when (eq annotation (ann-get (ann-annotation-id annotation)))
                 (ann-edit annotation text)))))

(defun ann-delete-at-point (annotation)
  "Delete ANNOTATION, the annotation at point, after confirmation."
  (interactive (list (ann--at-point)))
  (when (y-or-n-p (format "Delete annotation #%d? "
                          (ann-annotation-id annotation)))
    (ann-delete annotation)))

(defun ann--at-point ()
  "Return the annotation at point, or signal a `user-error'.
In an annotated buffer, it is the smallest current annotation containing
point or starting on its line."
  (or (if (derived-mode-p 'ann-list-mode)
          (get-text-property (point) 'ann-annotation)
        (let ((bol (pos-bol))
              (eol (pos-eol)))
          (car (sort (seq-filter
                      (lambda (annotation)
                        (let ((beg (ann-annotation-beg annotation))
                              (end (ann-annotation-end annotation)))
                          (or (and (<= beg (point)) (< (point) end))
                              (<= bol beg eol))))
                      (ann-annotations :buffer (current-buffer)
                                       :status 'current))
                     (lambda (a b)
                       (< (- (ann-annotation-end a) (ann-annotation-beg a))
                          (- (ann-annotation-end b)
                             (ann-annotation-beg b))))))))
      (user-error "No annotation at point")))

(defun ann--read (prompt initial annotation callback)
  "Read a note for ANNOTATION with `ann-read-function'; pass it to CALLBACK.
PROMPT and INITIAL are passed on.  A blank note is ignored, and the
note is trimmed and stripped of text properties."
  (funcall ann-read-function prompt initial annotation
           (lambda (text)
             (if (string-blank-p text)
                 (message "Empty note, nothing changed")
               (funcall callback (substring-no-properties (string-trim text)))))))

(defun ann-read-minibuffer (prompt initial _annotation callback)
  "Read a note in the minibuffer and pass it to CALLBACK.
PROMPT and INITIAL are as for `read-string'.  A newline is entered
with `quoted-insert'."
  (funcall callback (read-string prompt initial)))

(defun ann-read-inline (prompt initial annotation callback)
  "Read a note in the minibuffer, drawing it above ANNOTATION as typed.
PROMPT and INITIAL are as for `read-string'.  Pass the note to CALLBACK."
  (pcase-let* ((buffer (ann-annotation-buffer annotation))
               (`(,bol . ,indent)
                (with-current-buffer buffer
                  (save-excursion
                    (save-restriction
                      (widen)
                      (goto-char (ann-annotation-beg annotation))
                      (cons (pos-bol) (current-indentation))))))
               (preview (make-overlay bol bol buffer))
               (text nil))
    (overlay-put preview 'priority ann--priority)
    (unwind-protect
        (setq text (minibuffer-with-setup-hook
                       (lambda ()
                         (let ((draw (lambda (&rest _)
                                       (overlay-put
                                        preview 'before-string
                                        (ann--header-text
                                         indent
                                         (minibuffer-contents-no-properties)
                                         (ann-annotation-author annotation))))))
                           (funcall draw)
                           (add-hook 'after-change-functions draw nil t)))
                     (read-string prompt initial)))
      (delete-overlay preview))
    (funcall callback text)))

(defvar-local ann--edit-state nil
  "The callback, window configuration and highlight of a note being written.")
(put 'ann--edit-state 'permanent-local t)

(defvar-keymap ann-edit-mode-map
  "C-c C-c" #'ann-edit-commit
  "C-c C-k" #'ann-edit-abort)

(define-minor-mode ann-edit-mode
  "Minor mode of the buffer in which a note is written.
\\<ann-edit-mode-map>\\[ann-edit-commit] commits the note and \
\\[ann-edit-abort] aborts it."
  :lighter " Note"
  (if ann-edit-mode
      (setq header-line-format
            (substitute-command-keys
             "\\<ann-edit-mode-map>\\[ann-edit-commit] commits, \
\\[ann-edit-abort] aborts"))
    (kill-local-variable 'header-line-format)))

(defun ann-read-edit-buffer (prompt initial annotation callback)
  "Read a note in a buffer of its own and pass it to CALLBACK.
The buffer is in `ann-edit-major-mode' and `ann-edit-mode', starts with
INITIAL, and is headed by PROMPT.  ANNOTATION's region stays highlighted
while the note is written."
  (let ((windows (current-window-configuration))
        (highlight (make-overlay (ann-annotation-beg annotation)
                                 (ann-annotation-end annotation)
                                 (ann-annotation-buffer annotation)))
        (edit (generate-new-buffer "*ann-edit*")))
    (overlay-put highlight 'face (ann--author (ann-annotation-author annotation)
                                              :region-face))
    (overlay-put highlight 'priority ann--priority)
    (with-current-buffer edit
      (funcall ann-edit-major-mode)
      (ann-edit-mode)
      (setq ann--edit-state (list callback windows highlight))
      (overlay-put (make-overlay (point-min) (point-min)) 'before-string
                   (propertize (concat (string-remove-suffix ": " prompt) "\n")
                               'face 'shadow))
      (when initial
        (insert initial))
      (add-hook 'after-change-major-mode-hook #'ann--edit-restore nil t)
      (add-hook 'kill-buffer-hook #'ann--edit-cleanup nil t))
    (pop-to-buffer edit ann-edit-display-action)))

(defun ann-edit-commit ()
  "Commit the note being written."
  (interactive)
  (ann--edit-finish (buffer-string)))

(defun ann-edit-abort ()
  "Abort the note being written."
  (interactive)
  (ann--edit-finish nil))

(defun ann--edit-finish (text)
  "Close the buffer of the note being written and pass TEXT on, unless nil."
  (unless ann--edit-state
    (user-error "No note is being written in this buffer"))
  (pcase-let ((`(,callback ,windows ,_) ann--edit-state))
    (ann--edit-cleanup)
    (setq ann--edit-state nil)
    (kill-buffer)
    (set-window-configuration windows)
    (when text
      (funcall callback text))))

(defun ann--edit-restore ()
  "Turn `ann-edit-mode' on again after a change of major mode."
  (when ann--edit-state
    (ann-edit-mode)))

(defun ann--edit-cleanup ()
  "Remove the highlight of the region whose note is being written."
  (when ann--edit-state
    (delete-overlay (nth 2 ann--edit-state))))

(put 'ann--edit-restore 'permanent-local-hook t)
(put 'ann--edit-cleanup 'permanent-local-hook t)

;;;; Export

(defun ann-export (&optional annotations)
  "Return ANNOTATIONS, by default every current one, as text.
The text is made by `ann-format-function'."
  (funcall ann-format-function
           (or annotations (ann-annotations :status 'current))))

(defun ann-format-markdown (annotations)
  "Return ANNOTATIONS as Markdown."
  (mapconcat #'ann--markdown annotations "\n"))

(defun ann--markdown (annotation)
  "Return ANNOTATION as Markdown: its id, author, location, snapshot and note."
  (let* ((snapshot (ann-annotation-snapshot annotation))
         (fence (make-string (max 3 (1+ (ann--longest-backticks snapshot)))
                             ?`)))
    (with-current-buffer (ann-annotation-buffer annotation)
      (concat (format "## #%d · %s · `%s`\n\n"
                      (ann-annotation-id annotation)
                      (ann-annotation-author annotation)
                      (ann--location annotation))
              fence (ann-anchor-language) "\n"
              snapshot (if (string-suffix-p "\n" snapshot) "" "\n")
              fence "\n\n"
              (ann-annotation-text annotation) "\n"))))

(defun ann--longest-backticks (string)
  "Return the length of the longest run of backticks in STRING."
  (let ((start 0)
        (longest 0))
    (while (string-match "`+" string start)
      (setq longest (max longest (- (match-end 0) (match-beginning 0)))
            start (match-end 0)))
    longest))

(defun ann--to-export (current-only)
  "Return the current annotations, of the current buffer if CURRENT-ONLY."
  (or (ann-annotations :buffer (and current-only (current-buffer))
                       :status 'current)
      (user-error "No current annotations")))

(defun ann-copy (&optional current-only)
  "Copy the export of every current annotation to the kill ring.
With CURRENT-ONLY, interactively a prefix argument, copy only those of
the current buffer."
  (interactive "P")
  (let ((annotations (ann--to-export current-only)))
    (kill-new (ann-export annotations))
    (message "Copied %d annotations" (length annotations))))

(defun ann-write (file &optional current-only)
  "Write the export of every current annotation to FILE.
With CURRENT-ONLY, interactively a prefix argument, write only those of
the current buffer."
  (interactive (list (read-file-name "Write annotations to: ")
                     current-prefix-arg))
  (let* ((annotations (ann--to-export current-only))
         (text (ann-export annotations)))
    (with-temp-file file
      (insert text))
    (message "Wrote %d annotations to %s" (length annotations) file)))

;;;; Keys

;;;###autoload (autoload 'ann-command-map "ann" nil t 'keymap)
(defvar-keymap ann-command-map
  :doc "Commands of ann.el, for a prefix key such as \\`C-c a'."
  "a" #'ann-add
  "e" #'ann-edit-at-point
  "k" #'ann-delete-at-point
  "l" #'ann-list
  "n" #'ann-next
  "p" #'ann-previous
  "t" #'ann-toggle-display
  "w" #'ann-copy
  "W" #'ann-write)
(fset 'ann-command-map ann-command-map)

(provide 'ann)
;;; ann.el ends here
