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
;; API.

;;; Code:

(require 'ansi-color)
(require 'cl-lib)
(require 'color)
(require 'outline)
(require 'project)
(require 'subr-x)

(declare-function smerge-refine-regions "smerge-mode"
                  (beg1 end1 beg2 end2 props-c &optional preproc props-r props-a))

(defgroup ann nil
  "Annotate regions of any buffer."
  :group 'tools
  :prefix "ann-")

(defcustom ann-read-function #'ann-read-minibuffer
  "Function that reads the note of an annotation.
It is called with a prompt, the initial text or nil, the annotation,
not yet registered when it is new, and a callback that takes the text.
It may return before calling the callback, as an edit buffer does."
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
More lines tell them apart better and fewer make a refresh faster; with
0, the nearest wins.  See `ann-refresh'."
  :type 'natnum)

(defcustom ann-list-context-lines 0
  "Number of lines the list shows above and below each region."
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
  (line nil :documentation "The number of the line the region started on when last found.")
  (column nil :documentation "How many characters into its line the region starts.")
  (lines nil :documentation "The texts of the lines the region was on when last found.")
  (above nil :documentation "The texts of the lines above the region when last found, nearest first.")
  (below nil :documentation "The texts of the lines below the region when last found, nearest first."))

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

(cl-defun ann-define-author (name &key label (color 'ansi-color-blue))
  "Define the author NAME, whose notes are drawn with its LABEL and COLOR.
LABEL is a string shown before each note, or nil.  COLOR is a face whose
foreground is the author's color, or a list of faces whose foregrounds
are mixed in equal parts; the `ansi-color-*' faces suit any theme.
Redefining an author redraws its notes."
  (unless (and color (seq-every-p #'facep (ensure-list color)))
    (error "Not a face or a list of faces: %S" color))
  (let ((redefined (assq name ann--authors)))
    (setf (alist-get name ann--authors) (list :label label :color color))
    (when redefined
      (ann--recolor-later)))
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
                                ;; Text typed at either edge stays outside.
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
  "Return the key ANNOTATION is ordered by."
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

(cl-defgeneric ann-anchor-line-numbers (beg end)
  "Return the numbers the list gives the lines starting in BEG..END.
It is called in the annotated buffer, widened; a line without a number
has nil."
  (let ((first (line-number-at-pos beg t)))
    (number-sequence first (+ first (count-lines beg end) -1))))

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

(defun ann--last-line-pos (beg end)
  "Return a position on the last line of BEG..END.
A region ending at the start of a line ends on the line before."
  (if (and (< beg end) (= end (ann--bol end)))
      (1- end)
    end))

(defun ann--lines (annotation)
  "Return the line numbers ANNOTATION's region spans, as \"3\" or \"3-5\"."
  (let* ((beg (marker-position (ann-annotation-beg annotation)))
         (end (marker-position (ann-annotation-end annotation)))
         (first (line-number-at-pos beg t))
         (last (line-number-at-pos (ann--last-line-pos beg end) t)))
    (if (= first last)
        (number-to-string first)
      (format "%d-%d" first last))))

(defun ann--neighbors (beg end)
  "Return the lines above and below BEG..END, (ABOVE . BELOW).
Each lists up to `ann-context-lines' lines, (BOL . EOL), nearest first,
fewer at the start or the end of the buffer."
  (save-excursion
    (cons (progn (goto-char beg)
                 (cl-loop repeat ann-context-lines
                          while (zerop (forward-line -1))
                          collect (cons (point) (pos-eol))))
          (progn (goto-char (ann--last-line-pos beg end))
                 (forward-line 1)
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
  "Record the line ANNOTATION's region starts on, its lines and those around."
  (let ((beg (marker-position (ann-annotation-beg annotation))))
    (pcase-let ((`(,above . ,below)
                 (ann--neighbors beg (ann-annotation-end annotation)))
                (`(,first . ,after) (ann--line-span annotation)))
      (setf (ann-annotation-line annotation) (line-number-at-pos beg t)
            (ann-annotation-lines annotation)
            (split-string (string-remove-suffix
                           "\n" (buffer-substring-no-properties first after))
                          "\n")
            (ann-annotation-above annotation) (mapcar #'ann--line-text above)
            (ann-annotation-below annotation) (mapcar #'ann--line-text below)))))

(defun ann--kept (annotation beg end)
  "Return how many of ANNOTATION's neighbors `ann-refresh' counts around BEG..END."
  (pcase-let ((`(,above . ,below) (ann--neighbors beg end))
              (recorded-above (ann-annotation-above annotation))
              (recorded-below (ann-annotation-below annotation)))
    (cl-loop repeat ann-context-lines
             count (ann--line-reads-p (pop above) (pop recorded-above))
             count (ann--line-reads-p (pop below) (pop recorded-below)))))

(defun ann--find (annotation)
  "Return the match `ann-refresh' takes for ANNOTATION, (BEG . END), or nil.
It searches the current buffer."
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
An annotation whose region holds its snapshot stays.  Any other goes to
a match, where BUFFER holds its snapshot exactly, starting at the same
column: of several, the one with the most of its neighbors unchanged,
then the one nearest the line it was last found on, then the first.
With none, it goes, empty and outdated, to the start of that line.

Its neighbors are the `ann-context-lines' lines above and below its
region where it was last found: when created, or at the last refresh
that left it current.  Each counts on its own: when the line at the
same distance from the match reads it, or when neither exists, at the
start or the end of the buffer."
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
  "Make the current file buffer revert delicately, keeping its markers.
A plain revert replaces everything from the first change to the last,
outdating any region between two changes."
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

(defun ann--rgb (color)
  "Return COLOR as a list of red, green and blue from 0 to 1.
Return nil for anything that is not a color, such as `unspecified' or
\"unspecified-bg\"."
  (when-let* (((stringp color))
              (values (or (color-values-from-color-spec color)
                          (color-values color))))
    (mapcar (lambda (value) (/ value 65535.0)) values)))

(defun ann--hex (rgb)
  "Return RGB as a color string, #RRGGBB."
  (apply #'color-rgb-to-hex `(,@rgb 2)))

(defun ann--spec-rgb (spec attribute)
  "Return the color of ATTRIBUTE in SPEC, as RGB, or nil.
SPEC is a face, a plist of face attributes, or a list of them, the
first taking precedence, as in `face-remapping-alist'."
  (cond ((null spec) nil)
        ((symbolp spec)
         (and (facep spec) (ann--rgb (face-attribute spec attribute nil t))))
        ((keywordp (car spec))
         (or (ann--rgb (plist-get spec attribute))
             (ann--spec-rgb (plist-get spec :inherit) attribute)))
        (t (seq-some (lambda (each) (ann--spec-rgb each attribute)) spec))))

(defun ann--default-rgb (attribute)
  "Return ATTRIBUTE of `default' in the current buffer, as RGB.
ATTRIBUTE is `:background' or `:foreground'."
  (or (ann--spec-rgb (list (alist-get 'default face-remapping-alist) 'default)
                     attribute)
      (if (xor (eq (frame-parameter nil 'background-mode) 'dark)
               (eq attribute :foreground))
          '(0.0 0.0 0.0)
        '(1.0 1.0 1.0))))

(defun ann--legible (from to over)
  "Return FROM moved toward TO until it contrasts 3:1 with OVER, or TO.
Contrast is as WCAG defines it, and the colors are RGB."
  (cl-flet ((luminance (rgb)
              (cl-loop for value in rgb
                       for weight in '(0.2126 0.7152 0.0722)
                       sum (* weight (if (<= value 0.04045)
                                         (/ value 12.92)
                                       (expt (/ (+ value 0.055) 1.055) 2.4))))))
    (let ((under (luminance over)))
      (cl-loop for percent from 0 to 100 by 5
               for color = (ann--blend to from (/ percent 100.0))
               for above = (luminance color)
               until (>= (/ (+ (max above under) 0.05) (+ (min above under) 0.05))
                         3.0)
               finally return color))))

(defun ann--style (author)
  "Return the colors AUTHOR is drawn in, in the current buffer.
They are a plist of #RRGGBB strings: `:color', the author's own, from
the foregrounds of its faces; `:tint', under its notes and regions;
`:label' and `:note', the colors of its label and its notes.  A face
cannot be translucent, so they are mixed with the buffer's own colors."
  (let* ((foreground (ann--default-rgb :foreground))
         (colors (mapcar (lambda (face)
                           (or (ann--spec-rgb face :foreground) foreground))
                         (ensure-list (ann--author author :color))))
         (color (apply #'cl-mapcar
                       (lambda (&rest values) (/ (apply #'+ values) (length values)))
                       colors))
         (tint (ann--blend color (ann--default-rgb :background) 0.08)))
    (list :color (ann--hex color)
          :tint (ann--hex tint)
          :label (ann--hex (ann--legible color foreground tint))
          :note (ann--hex (ann--legible (ann--blend foreground tint 0.5)
                                        foreground tint)))))

(defun ann--blend (a b alpha)
  "Return the RGB colors A and B mixed, ALPHA parts of A to 1 - ALPHA of B."
  (cl-mapcar (lambda (x y) (+ (* alpha x) (* (- 1 alpha) y))) a b))

(defun ann--region-face (style)
  "Return the face of a region annotated in STYLE, a value of `ann--style'."
  `(:background ,(plist-get style :tint) :extend t))

(defun ann--line-span (annotation)
  "Return the whole lines ANNOTATION's region is on, as (BEG . END).
END is the start of the line after them, or the end of the buffer."
  (let ((beg (ann-annotation-beg annotation)))
    (cons (ann--bol beg)
          (save-excursion
            (goto-char (ann--last-line-pos beg (ann-annotation-end annotation)))
            (pos-bol 2)))))

(defun ann--draw (buffer)
  "Draw the current annotations of BUFFER from the registry."
  (with-current-buffer buffer
    (save-restriction
      (widen)
      (remove-overlays (point-min) (point-max) 'ann--view t)
      (unless ann--hidden
        (let (styles lines)
          (cl-flet ((style (author)
                      (or (alist-get author styles)
                          (setf (alist-get author styles) (ann--style author)))))
            (dolist (annotation (ann--shown buffer))
              (pcase-let* ((`(,beg . ,end) (ann--line-span annotation))
                           (overlay (make-overlay beg end nil t nil)))
                (overlay-put overlay 'ann--view t)
                (overlay-put overlay 'ann-annotation annotation)
                (overlay-put overlay 'priority ann--priority)
                (overlay-put overlay 'face
                             (ann--region-face
                              (style (ann-annotation-author annotation)))))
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
                                (let ((author (ann-annotation-author annotation)))
                                  (ann--header-text
                                   indent (ann-annotation-text annotation)
                                   author (style author))))
                              annotations ""))))))))))

(defun ann--shown (buffer)
  "Return the annotations to draw in BUFFER, in order."
  (unless (buffer-local-value 'ann--hidden buffer)
    (ann--select buffer 'current nil)))

(cl-defun ann--header-text (indent text author style
                                   &key (lead "") (first-lead lead) badge)
  "Return the note TEXT by AUTHOR as drawn above a region at INDENT columns.
STYLE is AUTHOR's, a value of `ann--style'.  Each line starts with LEAD
before its bar, the first with FIRST-LEAD, and BADGE heads the note."
  ;; An overlay string takes the attributes its faces leave unspecified from
  ;; the `face' property of the text at the overlay, so each face here starts
  ;; from `default'.
  (let* ((label (ann--author author :label))
         (tint (plist-get style :tint))
         (face `(:inherit default :foreground ,(plist-get style :note)
                          :background ,tint :extend t))
         (bar (ann--bar style))
         (margin (propertize " " 'display `(space :align-to (,(max indent 1) . width))
                             'face face)))
    (apply #'concat
           (cl-loop for line in (split-string text "\n")
                    for first = t then nil
                    collect (concat (if first first-lead lead) bar margin
                                    (when (and first badge)
                                      (propertize
                                       (concat badge " ")
                                       'face `(:inherit (warning default)
                                                        :background ,tint)))
                                    (when (and first label)
                                      (propertize
                                       (concat label ": ")
                                       'face `(:inherit default
                                                        :foreground ,(plist-get style :label)
                                                        :background ,tint
                                                        :weight bold)))
                                    (propertize (concat line "\n") 'face face))))))

(defun ann--bar (style)
  "Return the bar that starts each line of a note in STYLE."
  (propertize " " 'display '(space :width (0.4 . width))
              'face `(:inherit default :background ,(plist-get style :color))))

(defun ann--view-stale-p (buffer)
  "Return non-nil if the overlays of BUFFER no longer match its annotations.
Some edits move overlays away from the markers: a newline typed at the
start of a region's first line leaves its header above the new empty
line, and undoing a deletion leaves the region's overlay collapsed."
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
                              (not (equal (cons (overlay-start overlay)
                                                (overlay-end overlay))
                                          (ann--line-span annotation))))))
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
  "Redraw the live ones of BUFFERS, then the list.
An error drawing the list is reported, so the change stands."
  (dolist (buffer buffers)
    (when (buffer-live-p buffer)
      (ann--draw buffer)))
  (with-demoted-errors "ann: %S"
    (ann--list-update)))

(add-hook 'ann-change-functions #'ann--update-views)

(defvar ann--recolor-timer nil
  "The timer of a pending `ann--recolor', or nil.")

(defun ann--recolor-later (&rest _)
  "Recolor the annotated buffers once the current command has finished.
A command that changes colors many times, as `load-theme' does,
recolors them once."
  (unless ann--recolor-timer
    (setq ann--recolor-timer (run-at-time 0 nil #'ann--recolor))))

(defun ann--recolor ()
  "Redraw every annotated buffer and the list in the current colors.
An error drawing one is reported, and the others are still drawn."
  (setq ann--recolor-timer nil)
  (dolist (buffer (seq-uniq (mapcar #'ann-annotation-buffer
                                    (hash-table-values ann--registry))))
    (when (buffer-live-p buffer)
      (with-demoted-errors "ann: %S"
        (ann--draw buffer))))
  (with-demoted-errors "ann: %S"
    (ann--list-update)))

(add-hook 'enable-theme-functions #'ann--recolor-later)
(add-hook 'disable-theme-functions #'ann--recolor-later)

(defun ann-toggle-display ()
  "Hide the annotations of the current buffer, or show them again.
Hidden annotations are still listed and exported."
  (interactive)
  (setq ann--hidden (not ann--hidden))
  (ann--draw (current-buffer))
  (message (if ann--hidden "Annotations hidden" "Annotations shown")))

;;;;; The list

(defconst ann--list-buffer-name "*Annotations*"
  "Name of the buffer that lists the annotations.")

(defvar-local ann--list-shown nil
  "A hash table of each annotation's excerpt in the list, by `ann--list-excerpt'.")

(defvar-local ann--list-pending nil
  "Non-nil when the list is out of date, to be rebuilt once a window shows it.")

(defvar ann--list-changes (make-hash-table :test #'equal)
  "What `ann--list-refine' found to differ, by the texts it compared.")

(defvar ann--list-changes-used nil
  "While the list is rebuilt, what it takes from `ann--list-changes'.
Only that is kept for the next rebuild.")

(defvar-keymap ann-list-mode-map
  "RET" #'ann-list-visit
  "o" #'ann-list-visit-other-window
  "TAB" #'ann-list-cycle
  "<backtab>" #'ann-list-cycle-all
  "n" #'ann-list-next
  "p" #'ann-list-previous
  "N" #'ann-list-next-buffer
  "P" #'ann-list-previous-buffer
  "}" #'ann-list-next-buffer
  "{" #'ann-list-previous-buffer
  "+" #'ann-list-more-context
  "=" #'ann-list-more-context
  "-" #'ann-list-less-context
  "e" #'ann-edit-at-point
  "k" #'ann-delete-at-point
  "w" #'ann-list-copy
  "W" #'ann-copy)

(define-derived-mode ann-list-mode special-mode "Annotations"
  "Major mode of the list of annotations.
\\{ann-list-mode-map}"
  ;; Undo works in a read-only buffer, and would take back a rebuild.
  (buffer-disable-undo)
  (setq-local revert-buffer-function #'ann--list-revert
              next-error-function #'ann-list-next-error
              truncate-lines nil
              word-wrap t
              outline-search-function #'ann--list-search-heading
              outline-level #'ann--list-heading-level
              outline-minor-mode-cycle nil
              outline-minor-mode-use-buttons nil
              outline-minor-mode-highlight nil)
  (add-hook 'window-buffer-change-functions #'ann--list-on-show nil t)
  (outline-minor-mode))

;;;###autoload
(defun ann-list ()
  "List the annotations in the `*Annotations*' buffer.
\\[next-error] steps through them from any buffer."
  (interactive)
  (let ((buffer (get-buffer-create ann--list-buffer-name)))
    (with-current-buffer buffer
      (unless (derived-mode-p 'ann-list-mode)
        (ann-list-mode))
      (ann--list-render))
    (setq next-error-last-buffer buffer)
    (pop-to-buffer buffer)))

(defun ann--list-update ()
  "Rebuild the list of annotations, if it exists.
While no window shows it, leave that until one does."
  (when-let* ((buffer (get-buffer ann--list-buffer-name)))
    (with-current-buffer buffer
      (when (derived-mode-p 'ann-list-mode)
        (if (get-buffer-window buffer t)
            (ann--list-render)
          (setq ann--list-pending t))))))

(defun ann--list-on-show (window)
  "Rebuild the list in WINDOW if it is out of date."
  (with-current-buffer (window-buffer window)
    (when ann--list-pending
      (with-demoted-errors "ann: %S"
        (ann--list-render)))))

(defun ann--list-stale-p (buffers)
  "Return non-nil if the list shows an annotation of BUFFERS as it no longer is.
While no window shows the list, return t: it is then only marked out of date."
  (when-let* ((list (get-buffer ann--list-buffer-name))
              (shown (buffer-local-value 'ann--list-shown list)))
    (or (not (get-buffer-window list t))
        (let ((context (buffer-local-value 'ann-list-context-lines list)))
          (seq-some (lambda (buffer)
                      (seq-some (lambda (annotation)
                                  (not (equal (gethash annotation shown)
                                              (ann--list-excerpt annotation context))))
                                (ann--in buffer)))
                    buffers)))))

(defun ann--list-revert (&rest _)
  "Rebuild the list of annotations."
  (ann--list-render))

(defun ann--list-render ()
  "Fill the current buffer with the list of annotations.
The list is made before the buffer is erased, so an error leaves it as
it was.  Folded headings stay folded, and point and the start and point
of each window stay on the same line of the same entry."
  (let* ((ann--list-changes-used (make-hash-table :test #'equal))
         (context ann-list-context-lines)
         (annotations (ann--select nil nil nil))
         (styles (mapcar (lambda (author) (cons author (ann--style author)))
                         (seq-uniq (mapcar #'ann-annotation-author annotations))))
         (text (ann--list-text (mapcar (lambda (annotation)
                                         (cons annotation
                                               (ann--list-rows annotation context)))
                                       annotations)
                               styles))
         (shown (make-hash-table :test #'eq))
         (folded (ann--list-folded))
         (here (ann--list-anchor (point)))
         (windows (mapcar (lambda (window)
                            (list window
                                  (ann--list-anchor (window-start window))
                                  (ann--list-anchor (window-point window))))
                          (get-buffer-window-list nil nil t)))
         (inhibit-read-only t))
    (dolist (annotation annotations)
      (puthash annotation (ann--list-excerpt annotation context) shown))
    (erase-buffer)
    (insert text)
    (setq ann--list-shown shown
          ann--list-pending nil
          ann--list-changes ann--list-changes-used)
    (ann--list-fold folded)
    (goto-char (ann--list-position here))
    (pcase-dolist (`(,window ,start ,point) windows)
      (set-window-start window (ann--list-position start) t)
      (set-window-point window (ann--list-position point)))))

(defun ann--list-text (entries styles)
  "Return the list of ENTRIES, each an annotation and its rows.
STYLES maps each author to its style."
  (with-temp-buffer
    (if (null entries)
        (insert "No annotations.\n")
      (let ((gutter (ann--list-gutter-width entries)))
        (while entries
          (let* ((buffer (ann-annotation-buffer (caar entries)))
                 (group (seq-take-while (lambda (entry)
                                          (eq buffer (ann-annotation-buffer
                                                      (car entry))))
                                        entries)))
            (setq entries (nthcdr (length group) entries))
            (ann--list-insert-heading buffer (length group))
            (pcase-dolist (`(,annotation . ,rows) group)
              (ann--list-insert annotation rows gutter
                                (alist-get (ann-annotation-author annotation)
                                           styles)))))))
    (buffer-string)))

(defun ann--list-insert-heading (buffer count)
  "Insert the heading of BUFFER's COUNT entries."
  (let ((start (point)))
    (insert (propertize (buffer-name buffer) 'face 'bold)
            (propertize (format "  %d" count) 'face 'shadow))
    ;; Outline would take a heading whose newline has the property to go on
    ;; into the next line, and so miss a heading right below it.
    (add-text-properties start (point) `(ann--heading 1 ann--buffer ,buffer))
    ;; The space above a heading parts buffers whose entries are folded.
    (insert (if (= start (point-min))
                "\n"
              (propertize "\n" 'line-height 1.6)))))

(defun ann--list-insert (annotation rows gutter style)
  "Insert the entry of ANNOTATION: its note over ROWS, from `ann--list-rows'.
The note's first line is a heading, with the id in a gutter GUTTER
columns wide, where each row has its number.  STYLE is its author's."
  (let ((start (point))
        (lead (make-string gutter ?\s))
        (region-face (ann--region-face style)))
    (insert (ann--header-text
             (1+ gutter) (ann-annotation-text annotation)
             (ann-annotation-author annotation) style
             :lead lead
             :first-lead (ann--list-gutter (format "#%d" (ann-annotation-id annotation))
                                           gutter '(line-number-current-line bold))
             :badge (and (eq 'outdated (ann-status annotation)) "outdated")))
    (put-text-property start (point) 'wrap-prefix
                       (concat lead (ann--bar style)
                               (propertize " " 'display '(space :width (0.6 . width))
                                           'face region-face)))
    (put-text-property start (save-excursion (goto-char start) (pos-eol))
                       'ann--heading 2)
    (pcase-dolist (`(,kind ,number ,text ,offset) rows)
      (let ((line (point)))
        (insert (ann--list-gutter (if number (number-to-string number) "")
                                  gutter 'line-number)
                (pcase kind
                  ('removed (propertize "-" 'face 'diff-indicator-removed))
                  ('added (propertize "+" 'face 'diff-indicator-added))
                  (_ " "))
                text "\n")
        (add-text-properties line (point)
                             `(wrap-prefix ,(propertize " " 'display
                                                        `(space :width ,(1+ gutter)))
                                           ann--offset ,offset))
        (when-let* ((face (pcase kind
                            ('region region-face)
                            ('removed '(diff-removed (:extend t)))
                            ('added '(diff-added (:extend t))))))
          (add-face-text-property (+ line gutter) (point) face t))))
    (insert "\n")
    (put-text-property start (point) 'ann-annotation annotation)))

(defun ann--list-gutter (label gutter face)
  "Return LABEL in FACE, right-aligned in a gutter GUTTER columns wide."
  (concat (propertize (string-pad label (1- gutter) nil t) 'face face) " "))

(defun ann--list-gutter-width (entries)
  "Return the width of a gutter holding the ids and numbers of ENTRIES."
  (1+ (apply #'max 4
             (mapcan (lambda (entry)
                       (cons (length (format "#%d" (ann-annotation-id (car entry))))
                             (mapcar (lambda (row)
                                       (length (format "%s" (or (nth 1 row) ""))))
                                     (cdr entry))))
                     entries))))

;;;;;; Excerpts

(defun ann--list-bounds (annotation context)
  "Return the lines the list shows of ANNOTATION, with CONTEXT lines around.
Return them as (FROM BEG END TO): BEG..END are the whole lines of its
region, none when they were deleted, and FROM..TO add the context."
  (pcase-let ((`(,beg . ,end)
               (let ((pos (marker-position (ann-annotation-beg annotation))))
                 (if (and (= pos (ann-annotation-end annotation))
                          (= pos (ann--bol pos))
                          (string-suffix-p "\n" (ann-annotation-snapshot annotation)))
                     (cons pos pos)
                   (ann--line-span annotation)))))
    (save-excursion
      (list (progn (goto-char beg) (forward-line (- context)) (point))
            beg end
            ;; `forward-line' with 0 would go back to the start of a last
            ;; line without a newline.
            (if (zerop context)
                end
              (goto-char end)
              (forward-line context)
              (point))))))

(defun ann--list-excerpt (annotation context)
  "Return what the list shows of ANNOTATION's buffer, with CONTEXT lines.
That is the lines' numbers and text, and where the region is in them."
  (with-current-buffer (ann-annotation-buffer annotation)
    (save-excursion
      (save-restriction
        (widen)
        (ann--order annotation)
        (pcase-let ((`(,from ,_ ,_ ,to) (ann--list-bounds annotation context)))
          (list (ann-anchor-line-numbers from to)
                (- (ann-annotation-beg annotation) from)
                (- (ann-annotation-end annotation) from)
                (buffer-substring-no-properties from to)))))))

(defun ann--list-rows (annotation context)
  "Return the rows of ANNOTATION's entry, with CONTEXT lines around its region.
Each row is (KIND NUMBER TEXT OFFSET).  KIND is `context' or `region',
or for an outdated annotation `removed', for the lines its region was
on when last found, and `added', for those it is on.  NUMBER comes
from `ann-anchor-line-numbers', and OFFSET counts lines from the
region's first; a removed row has neither."
  (with-current-buffer (ann-annotation-buffer annotation)
    (save-excursion
      (save-restriction
        (widen)
        (ann--order annotation)
        (pcase-let* ((`(,from ,beg ,end ,to) (ann--list-bounds annotation context))
                     (numbers (ann-anchor-line-numbers from to))
                     (outdated (eq 'outdated (ann-status annotation))))
          (when font-lock-mode
            (font-lock-ensure from to))
          (let* ((above (ann--list-lines from beg))
                 (region (ann--list-lines beg end))
                 (refined (if outdated
                              (ann--list-refine (ann--list-old-lines annotation)
                                                region)
                            (cons nil region)))
                 (offset (- (length above))))
            (cl-flet ((row (kind text)
                        (prog1 (list kind (pop numbers) text offset)
                          (cl-incf offset))))
              (append (mapcar (lambda (text) (row 'context text)) above)
                      (mapcar (lambda (text) (list 'removed nil text nil))
                              (car refined))
                      (mapcar (lambda (text) (row (if outdated 'added 'region) text))
                              (cdr refined))
                      (mapcar (lambda (text) (row 'context text))
                              (ann--list-lines end to))))))))))

(defun ann--list-lines (beg end)
  "Return the lines starting in BEG..END, as `ann--list-copy' copies them."
  (save-excursion
    (goto-char beg)
    (let (lines)
      (while (< (point) end)
        (push (ann--list-copy (point) (pos-eol)) lines)
        (forward-line 1))
      (nreverse lines))))

(defun ann--list-copy (beg end)
  "Return BEG..END with the faces it shows, as `occur' copies a line."
  (let ((text (buffer-substring beg end))
        (pos 0))
    (remove-list-of-text-properties
     0 (length text)
     `(fontified wrap-prefix line-prefix ,@occur-excluded-properties) text)
    ;; `font-lock-face' shows only where Font Lock mode is on.
    (while (setq pos (text-property-not-all pos (length text) 'font-lock-face nil text))
      (let ((next (next-single-property-change pos 'font-lock-face text (length text))))
        (add-face-text-property pos next (get-text-property pos 'font-lock-face text)
                                t text)
        (setq pos next)))
    text))

(defun ann--list-old-lines (annotation)
  "Return the lines ANNOTATION's region was on when it was last found.
In a file's buffer, they are fontified in its major mode."
  (let ((lines (ann-annotation-lines annotation)))
    ;; The major mode is turned on in a temporary buffer: a file's is made
    ;; for any text, while another, as a terminal's, may start a process.
    (if (and buffer-file-name font-lock-mode)
        (split-string (ann--list-fontify (string-join lines "\n") major-mode) "\n")
      lines)))

(defun ann--list-fontify (text mode)
  "Return TEXT as MODE fontifies it, without running MODE's hooks.
Return TEXT as it is if turning MODE on changes it."
  (with-temp-buffer
    (insert text)
    (delay-mode-hooks (funcall mode))
    (font-lock-ensure)
    (if (string= text (buffer-string))
        (ann--list-copy (point-min) (point-max))
      text)))

(defun ann--list-refine (removed added)
  "Return the lines REMOVED and ADDED with what differs highlighted.
Return them as (REMOVED . ADDED).  They are compared word by word, as
`diff-refine-hunk' compares a hunk's, once for each pair of texts."
  ;; `smerge-mode' loads `diff-mode', whose faces the rows use.
  (require 'smerge-mode)
  (if (not (and removed added))
      (cons removed added)
    (with-temp-buffer
      ;; `smerge-refine-regions' looks at the character before a change, so a
      ;; change at the start of the buffer would signal `beginning-of-buffer'.
      (insert "\n")
      (let* ((start (point))
             (middle (progn (insert (string-join removed "\n") "\n") (point)))
             (key (progn (insert (string-join added "\n") "\n")
                         (cons middle (buffer-substring-no-properties start (point)))))
             (changes (or (gethash key ann--list-changes)
                          (ann--list-diff start middle))))
        (when ann--list-changes-used
          (puthash key changes ann--list-changes-used))
        (pcase-dolist (`(,beg ,end ,face) changes)
          (add-face-text-property beg end face)))
      (let ((lines (cdr (split-string (buffer-string) "\n"))))
        (cons (seq-take lines (length removed))
              (seq-take (nthcdr (length removed) lines) (length added)))))))

(defun ann--list-diff (start middle)
  "Return what differs between START..MIDDLE and MIDDLE..the end, word by word.
Return a list of (BEG END FACE)."
  ;; The `diff' program runs in `default-directory', which must exist.
  (let ((default-directory temporary-file-directory))
    (smerge-refine-regions start middle middle (point-max) nil nil
                           '((face . diff-refine-removed))
                           '((face . diff-refine-added))))
  (seq-keep (lambda (overlay)
              (when-let* ((face (overlay-get overlay 'face)))
                (list (overlay-start overlay) (overlay-end overlay) face)))
            (overlays-in (point-min) (point-max))))

;;;;;; Folding and moving

(defun ann--list-search-heading (&optional bound move backward looking-at)
  "Find a heading of the list, as `outline-search-function' does.
BOUND, MOVE, BACKWARD and LOOKING-AT are as for that function."
  (outline-search-text-property 'ann--heading nil bound move backward looking-at))

(defun ann--list-heading-level ()
  "Return the level of the heading at point: 1 for a buffer, 2 for a note."
  (get-text-property (point) 'ann--heading))

(defun ann--list-property (key)
  "Return the text property marking the heading or entry of KEY.
KEY is a buffer, for its heading, or an annotation, for its entry."
  (if (bufferp key) 'ann--buffer 'ann-annotation))

(defun ann--list-key-at (pos)
  "Return the buffer whose heading, or annotation whose entry, POS is on."
  (or (get-text-property pos 'ann--buffer)
      (get-text-property pos 'ann-annotation)))

(defun ann--list-find (key)
  "Return where the heading or entry of KEY starts in the list, or nil.
KEY is as for `ann--list-property'."
  (when key
    (let ((property (ann--list-property key))
          (pos (point-min)))
      (while (and pos (not (eq key (get-text-property pos property))))
        (setq pos (next-single-property-change pos property)))
      pos)))

(defun ann--list-folded ()
  "Return the buffers and annotations whose headings show folded."
  (let (folded)
    (outline-map-region (lambda ()
                          (when (and (not (outline-invisible-p))
                                     (outline-invisible-p (pos-eol)))
                            (push (ann--list-key-at (point)) folded)))
                        (point-min) (point-max))
    folded))

(defun ann--list-fold (folded)
  "Fold the headings of the buffers and annotations in FOLDED."
  (when folded
    (outline-map-region (lambda ()
                          (when (memq (ann--list-key-at (point)) folded)
                            (outline-hide-subtree)))
                        (point-min) (point-max))))

(defun ann--list-anchor (pos)
  "Return where POS is in the list, for `ann--list-position'.
Return (KEY OFFSET LINES LINE): the heading or entry of KEY POS is on,
the `ann--offset' of its row, how many lines into the heading or entry
it is, and its line."
  (save-excursion
    (goto-char pos)
    (forward-line 0)
    (let ((key (ann--list-key-at (point))))
      (list key
            (get-text-property (point) 'ann--offset)
            (and key (count-lines (ann--list-find key) (point)))
            (line-number-at-pos)))))

(defun ann--list-position (anchor)
  "Return where ANCHOR, from `ann--list-anchor', is in the rebuilt list.
It is on the row of the same entry with the same offset, or else as
many lines into the same heading or entry, but not past it; without
either, it is on the same line."
  (pcase-let ((`(,key ,offset ,lines ,line) anchor))
    (save-excursion
      (if-let* ((start (ann--list-find key)))
          (let ((end (or (next-single-property-change start (ann--list-property key))
                         (point-max))))
            (or (and offset (text-property-any start end 'ann--offset offset))
                (let ((last (progn (goto-char (1- end)) (pos-bol))))
                  (goto-char start)
                  (forward-line lines)
                  (min (point) last))))
        (goto-char (point-min))
        (forward-line (1- line))
        (point)))))

(defun ann-list-cycle ()
  "Fold or unfold the entry point is in, or the heading point is on.
Point goes to the entry's heading, which stays visible."
  (interactive nil ann-list-mode)
  (condition-case nil
      (outline-back-to-heading)
    (outline-before-first-heading (user-error "No annotations")))
  (outline-cycle))

(defun ann-list-cycle-all ()
  "Cycle every heading: buffers only, then notes too, then everything.
Point goes up to the heading it is under, when its own line is folded."
  (interactive nil ann-list-mode)
  (outline-cycle-buffer)
  (when (outline-invisible-p)
    (outline-back-to-heading t)
    (while (outline-invisible-p)
      (outline-up-heading 1 t))))

(defun ann--list-starts (property)
  "Return where each run of PROPERTY starts in the list."
  (let ((pos (point-min))
        starts)
    (while pos
      (when (get-text-property pos property)
        (push pos starts))
      (setq pos (next-single-property-change pos property)))
    (nreverse starts)))

(defun ann--list-move (starts n what)
  "Move to the Nth next of STARTS, or the -Nth previous; WHAT names them."
  (dotimes (_ (abs n))
    (goto-char (or (if (< 0 n)
                       (seq-find (lambda (pos) (< (point) pos)) starts)
                     (seq-find (lambda (pos) (< pos (point))) (reverse starts)))
                   (user-error "No more %s" what)))))

(defun ann-list-next (&optional n)
  "Move to the Nth next entry of the list that is not folded away."
  (interactive "p" ann-list-mode)
  (ann--list-move (seq-remove #'invisible-p (ann--list-starts 'ann-annotation))
                  (or n 1) "annotations"))

(defun ann-list-previous (&optional n)
  "Move to the Nth previous entry of the list that is not folded away."
  (interactive "p" ann-list-mode)
  (ann-list-next (- (or n 1))))

(defun ann-list-next-buffer (&optional n)
  "Move to the heading of the Nth next buffer in the list."
  (interactive "p" ann-list-mode)
  (ann--list-move (ann--list-starts 'ann--buffer) (or n 1) "buffers"))

(defun ann-list-previous-buffer (&optional n)
  "Move to the heading of the Nth previous buffer in the list."
  (interactive "p" ann-list-mode)
  (ann-list-next-buffer (- (or n 1))))

(defun ann-list-more-context (&optional n)
  "Show N more lines around each region in the list."
  (interactive "p" ann-list-mode)
  (with-current-buffer (or (get-buffer ann--list-buffer-name)
                           (user-error "No list of annotations"))
    (setq-local ann-list-context-lines
                (max 0 (+ ann-list-context-lines (or n 1))))
    (ann--list-render)))

(defun ann-list-less-context (&optional n)
  "Show N fewer lines around each region in the list."
  (interactive "p" ann-list-mode)
  (ann-list-more-context (- (or n 1))))

(defun ann-list-visit (&optional other-window)
  "Visit the line at point, or the region of the note at point.
With OTHER-WINDOW non-nil, visit it in another window."
  (interactive nil ann-list-mode)
  (let ((annotation (ann--at-point))
        (offset (get-text-property (point) 'ann--offset)))
    (funcall (if other-window
                 #'switch-to-buffer-other-window
               #'pop-to-buffer-same-window)
             (ann-annotation-buffer annotation))
    (ann--goto annotation offset)))

(defun ann-list-visit-other-window ()
  "Visit the line at point, or the region of the note at point, in another window."
  (interactive nil ann-list-mode)
  (ann-list-visit t))

(defun ann-list-copy ()
  "Copy the export of the annotation at point, unless it is outdated."
  (interactive nil ann-list-mode)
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
    (when ann--list-pending
      (ann--list-render))
    (when reset
      (goto-char (point-min)))
    (unless (zerop n)
      (ann--list-move (ann--list-starts 'ann-annotation) n "annotations"))
    (when-let* ((window (get-buffer-window (current-buffer) t)))
      (set-window-point window (point)))
    (let ((annotation (ann--at-point))
          (list (current-buffer)))
      (pop-to-buffer (ann-annotation-buffer annotation))
      (ann--goto annotation)
      (next-error-found list (current-buffer)))))

(defun ann--goto (annotation &optional lines)
  "Move point to the start of ANNOTATION's region, widening if needed.
With LINES, move to the start of the line that many lines from it."
  (ann--order annotation)
  (let ((pos (save-excursion
               (save-restriction
                 (widen)
                 (goto-char (ann-annotation-beg annotation))
                 (unless (memq lines '(nil 0))
                   (forward-line lines))
                 (point)))))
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
In an annotated buffer, it is the smallest current annotation on whose
lines point is."
  (or (if (derived-mode-p 'ann-list-mode)
          (get-text-property (point) 'ann-annotation)
        (let ((bol (pos-bol)))
          (car (sort (seq-filter
                      (lambda (annotation)
                        (pcase-let ((`(,beg . ,end) (save-restriction
                                                      (widen)
                                                      (ann--line-span annotation))))
                          (and (<= beg bol) (< bol end))))
                      (ann-annotations :buffer (current-buffer)
                                       :status 'current))
                     (lambda (a b)
                       (< (- (ann-annotation-end a) (ann-annotation-beg a))
                          (- (ann-annotation-end b)
                             (ann-annotation-beg b))))))))
      (user-error "No annotation at point")))

(defun ann--read (prompt initial annotation callback)
  "Read a note for ANNOTATION with `ann-read-function'; pass it to CALLBACK.
PROMPT and INITIAL are passed on.  A blank note is ignored."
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
               (author (ann-annotation-author annotation))
               (`(,bol ,indent ,style)
                (with-current-buffer buffer
                  (save-excursion
                    (save-restriction
                      (widen)
                      (goto-char (ann-annotation-beg annotation))
                      (list (pos-bol) (current-indentation) (ann--style author))))))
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
                                         indent (minibuffer-contents-no-properties)
                                         author style)))))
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
INITIAL, and is headed by PROMPT.  The lines of ANNOTATION's region stay
highlighted while the note is written."
  (let ((windows (current-window-configuration))
        (highlight (with-current-buffer (ann-annotation-buffer annotation)
                     (save-restriction
                       (widen)
                       (pcase-let* ((`(,beg . ,end) (ann--line-span annotation))
                                    (overlay (make-overlay beg end)))
                         (overlay-put overlay 'face
                                      (ann--region-face
                                       (ann--style (ann-annotation-author annotation))))
                         overlay))))
        (edit (generate-new-buffer "*ann-edit*")))
    (overlay-put highlight 'priority ann--priority)
    (with-current-buffer edit
      (funcall ann-edit-major-mode)
      (ann-edit-mode)
      (setq ann--edit-state (list callback windows highlight))
      (overlay-put (make-overlay (point-min) (point-min)) 'before-string
                   (propertize (concat (string-remove-suffix ": " prompt) "\n")
                               'face '(shadow default)))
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
