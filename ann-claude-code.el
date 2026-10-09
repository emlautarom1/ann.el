;;; ann-claude-code.el --- Annotations for Claude Code sessions -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Lautaro Emanuel

;; Author: Lautaro Emanuel
;; URL: https://github.com/emlautarom1/ann.el

;;; Commentary:

;; Defines the author `claude' and registers the MCP tools through which a
;; Claude Code session run by claude-code.el reads, writes and resolves
;; annotations.  A session sees the annotations whose buffer's
;; `default-directory' lies inside its own directory, and a call from a
;; session claude-code.el does not know is refused.  See
;; docs/integrations.md.

;;; Code:

(require 'ann)
(require 'claude-code-mcp)

(defface ann-claude-code-header
  '((((class color) (background light))
     :background "#e8f0fe" :foreground "#1a4a8a" :extend t)
    (((class color) (background dark))
     :background "#1f2a3a" :foreground "#a8c8f0" :extend t)
    (t :inherit shadow :extend t))
  "Face of a note by Claude, drawn above its region."
  :group 'ann)

(defface ann-claude-code-region
  '((((class color) (background light)) :background "#dbe7fb" :extend t)
    (((class color) (background dark)) :background "#26354a" :extend t)
    (t :inherit highlight :extend t))
  "Face of a region annotated by Claude."
  :group 'ann)

(ann-define-author 'claude :label "Claude"
                   :header-face 'ann-claude-code-header
                   :region-face 'ann-claude-code-region)

(defun ann-claude-code--root ()
  "Return the directory of the calling session, or signal an error."
  (if claude-code--mcp-session-cwd
      (file-name-as-directory (expand-file-name claude-code--mcp-session-cwd))
    (error "No working directory known for the calling session")))

(defun ann-claude-code--in-scope (root &optional status)
  "Return the annotations with STATUS in buffers under the directory ROOT."
  (seq-filter (lambda (annotation)
                (when-let* ((directory (buffer-local-value
                                        'default-directory
                                        (ann-annotation-buffer annotation))))
                  (file-in-directory-p directory root)))
              (ann-annotations :status status)))

(defun ann-claude-code--number (string)
  "Return the positive integer STRING spells, or signal an error."
  (unless (string-match-p "\\`[1-9][0-9]*\\'" string)
    (error "Not a positive integer: %s" string))
  (string-to-number string))

(defun ann-claude-code--annotations ()
  "Return the export of the active annotations in scope.
Files are named relative to the session's directory."
  (let ((root (ann-claude-code--root)))
    (if-let* ((annotations (ann-claude-code--in-scope root 'active)))
        (let ((ann-location-directory root))
          (ann-export annotations))
      "No active annotations.")))

(defun ann-claude-code--annotate (file start-line end-line text)
  "Annotate lines START-LINE to END-LINE of FILE with TEXT, as `claude'.
FILE is relative to the session's directory, as the export names it,
and lies in it.  Visit it if no buffer does, and kill that buffer if
the annotation cannot be made."
  (let* ((first (ann-claude-code--number start-line))
         (last (ann-claude-code--number end-line))
         (root (ann-claude-code--root))
         (path (expand-file-name file root)))
    (when (< last first)
      (error "End line %d is before start line %d" last first))
    (unless (file-in-directory-p path root)
      (error "%s is outside %s" file root))
    (unless (file-regular-p path)
      (error "No file %s" file))
    (let* ((visited (find-buffer-visiting path))
           (buffer (or visited (find-file-noselect path)))
           (done nil))
      (unwind-protect
          (pcase-let ((`(,beg . ,end)
                       (or (ann-claude-code--lines buffer first last)
                           (error "%s has no line %d" file last))))
            (prog1 (format "Created annotation #%d"
                           (ann-annotation-id
                            (ann-create buffer beg end text 'claude)))
              (setq done t)))
        (unless (or done visited)
          (kill-buffer buffer))))))

(defun ann-claude-code--lines (buffer first last)
  "Return lines FIRST to LAST of BUFFER as (BEG . END), or nil if it has fewer."
  (with-current-buffer buffer
    (save-excursion
      (save-restriction
        (widen)
        (goto-char (point-min))
        (when (and (zerop (forward-line (1- last))) (not (eobp)))
          (let ((end (pos-bol 2)))
            (goto-char (point-min))
            (forward-line (1- first))
            (cons (point) end)))))))

(defun ann-claude-code--resolve (id)
  "Resolve the annotation in scope whose id is ID."
  (let ((annotation (ann-get (ann-claude-code--number id))))
    (unless (memq annotation (ann-claude-code--in-scope
                              (ann-claude-code--root)))
      (error "No annotation #%s in this project" id))
    (ann-resolve annotation)
    (format "Resolved annotation #%s" id)))

(claude-code-mcp-make-tool
 :name "annotations"
 :description
 "Return the user's active annotations on this project's buffers, as Markdown.
Each has an id, its author, where it is (a file and lines, `(old)' or `(new)'
for a side of a diff), the text it was written about, and the note.  Resolve
one with resolve_annotation once it is addressed."
 :handler #'ann-claude-code--annotations)

(claude-code-mcp-make-tool
 :name "annotate"
 :description
 "Annotate lines of a file in the user's Emacs with a note, shown above them.
Use it to point the user at code: a question, a finding, a proposed change."
 :args (list (list :name "file" :type 'string
                   :description "The file, relative to the session's \
directory, as annotations names it")
             (list :name "start_line" :type 'string
                   :description "The first line, counting from 1")
             (list :name "end_line" :type 'string
                   :description "The last line, at or after start_line")
             (list :name "text" :type 'string
                   :description "The note"))
 :handler #'ann-claude-code--annotate)

(claude-code-mcp-make-tool
 :name "resolve_annotation"
 :description
 "Resolve an annotation, by its id, once what it asks for is done.
The user can still reopen it."
 :args (list (list :name "id" :type 'string
                   :description "The annotation's id, without the #"))
 :handler #'ann-claude-code--resolve)

(provide 'ann-claude-code)
;;; ann-claude-code.el ends here
