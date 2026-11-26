# Architecture

ann.el attaches notes to regions of any buffer, shows them in place and in one `*Annotations*` buffer, and exports the current ones as text. This document is the design of the core; the integrations with other packages are in [`integrations.md`](integrations.md), and the prior art it draws on is in [`references.md`](references.md).

The core is one file, `ann.el`, using only what ships with Emacs. It knows nothing of the programs that consume annotations: they work through the public API.

```
Model        ann-annotation structs, the registry, the mutation API, ann-change-functions
   │
Anchors      markers and the snapshot; regions and locations described by providers
   │
Views        overlays in annotated buffers · the *Annotations* buffer
   │
Input        reading an annotation's text: minibuffer · edit buffer · inline preview
   │
Export       current annotations as text: the kill ring, a file, the API
```

## Terms

- **Annotation** — a note attached to a region of a buffer.
- **Author** — who wrote it: `user`, or an author a tool defines (see [Authors](#authors)).
- **Snapshot** — the annotated text, taken when the annotation is created.
- **Current** / **outdated** — an annotation's status: current while its region holds its snapshot, outdated otherwise. The status follows the buffer's text and is never set; deleting is the only way to remove an annotation.
- **Rebuilt buffer** — a buffer whose text is erased and inserted again rather than edited: Magit buffers, `*vc-diff*`, `*Help*`, compilation buffers. Every other buffer is edited in place, whether it visits a file or not (`*scratch*`, a shell). A file buffer is not rebuilt by reverting, because it reverts delicately (see [Reverts](#reverts)).
- **Header** — the note as drawn above its region.

## The model

An annotation is an `ann-annotation` struct:

| Slot             | Holds                                                                              |
|------------------|------------------------------------------------------------------------------------|
| `id`             | an integer, unique for the session, never reused, increasing with creation         |
| `buffer`         | the annotated buffer                                                               |
| `beg`/`end`      | markers into `buffer`                                                              |
| `text`           | the note                                                                           |
| `author`         | a symbol naming a defined [author](#authors)                                       |
| `snapshot`       | the annotated text                                                                 |
| `line`/`column`  | the number of the line the region started on when it was last found, and how many characters into it, for [rebuilt buffers](#rebuilt-buffers) |
| `lines`          | the texts of the lines the region was on when it was last found, for [the list](#the-annotations-buffer) |
| `above`/`below`  | the texts of the lines above and below the region when it was last found, nearest first, for [rebuilt buffers](#rebuilt-buffers) |

An annotation lives as long as its buffer: killing the buffer deletes its annotations, through `kill-buffer-hook`. A buffer killed without running its hooks, as `with-temp-buffer` kills its own, has its annotations deleted the next time they are read.

The registry maps ids to structs. It is the only source of truth: the overlays and the `*Annotations*` buffer are views rebuilt from it, and nothing is ever read back from them. Killing `*Annotations*` loses nothing, the API never parses buffer text, and the views cannot disagree.

Every operation is a plain function; commands are thin wrappers:

```elisp
(ann-create BUFFER BEG END TEXT &optional AUTHOR)  ; => annotation; AUTHOR defaults to `user'
(ann-edit ANNOTATION TEXT)
(ann-delete ANNOTATION)
(ann-get ID)
(ann-status ANNOTATION)                            ; => `current' or `outdated'
(ann-annotations &key buffer status author)        ; in order, see below
(ann-refresh BUFFER)                               ; after BUFFER was rebuilt
```

`ann-create` refuses an empty region, as given or as `ann-anchor-region` returns it, with a `user-error`. `ann-status` compares the text between the markers with the snapshot each time it is called, so an outdated annotation is current again as soon as its text is back, by undo or by typing it again.

Each mutation runs the abnormal hook `ann-change-functions` with the operation (`create`, `edit`, `delete`) and the annotation. Killing a buffer runs `delete` for each of its annotations. A change of status and a refresh moving an annotation are not mutations and run no hook. The views subscribe to the hook, and so can an integration. Killing a buffer deletes many annotations at once; the hook still runs for each, but the buffer and the list are redrawn once, at the end.

**Order.** Annotations are ordered by buffer name, and within a buffer by position: the start of the region, then its end, then the id. The list, `next-error`, the export, `ann-annotations` and in-buffer navigation all follow this one order.

## Anchors

An annotation's region is a pair of markers in its buffer. A buffer's text changes by edits, by reverts or by rebuilds; markers follow the first, delicate reverting keeps them in place through the second, and a provider has the snapshot looked for after the third. An edit or a revert that changes an annotation's own text leaves it where it is, outdated; after a rebuild, an identical text elsewhere can take it.

### Edits

The start marker advances over text inserted at it and the end marker does not, so text typed at either edge stays outside the region, and lines added or removed around it leave it current. Markers rather than overlays, because they survive what overlays do not: measured in Emacs 31.1, deleting text that contains a region and undoing the deletion puts markers back exactly where they were, while an overlay stays collapsed at the deletion point. Deleting all of a region's text leaves it empty at the deletion point, outdated until undone.

Replacing all of a region's text — killing a line and typing another in its place, say — is a deletion followed by an insertion at the deletion point, which leaves the start after the end (measured). The markers are put back in order around the new text, which is outdated unless it is the snapshot. Such a region is never searched for, so an identical text elsewhere in the buffer cannot take the note.

### Reverts

A revert is how changes made outside Emacs reach a buffer: another program writes the file, then `auto-revert-mode` or the user reverts. A plain revert keeps only what the old and new contents share at the start and the end, so a file changed on both sides of a region would replace it, and outdate it, although its own lines did not change. A buffer holding annotations therefore reverts through `revert-buffer-insert-file-contents-delicately`, which replaces only what differs. It is set as the buffer-local `revert-buffer-insert-file-contents-function` while that is at its default, and set again after a change of major mode, which kills local variables. Measured on a region of lines 15–16 with the file changed at lines 3 and 28:

| Revert     | Changed lines | Region after the revert                    |
|------------|---------------|--------------------------------------------|
| plain      | 3, 28         | inverted: start at line 28, end at line 3  |
| delicately | 3, 28         | lines 15–16                                |
| plain      | 3, 15, 28     | inverted                                   |
| delicately | 3, 15, 28     | lines 15–16, holding the new line 15       |

Delicate reverting gives up after `revert-buffer-with-fine-grain-max-seconds` (2 s by default) and falls back to a plain replacement.

### Rebuilt buffers

Each way of rebuilding a buffer breaks markers (measured, Emacs 31.1):

- A Magit refresh is an `erase-buffer` and a full re-insert. Overlays shrink to empty ones at the start of the buffer and stay there, accumulating over refreshes, since Magit deletes only its own; markers end up inverted, even when nothing changed.
- `*Help*` also runs `delete-all-overlays`; a compilation buffer's `recompile` collapses overlays to its start.
- `g` in `*vc-diff*` swaps the text into a clone and kills the clone, so markers end up in no buffer and overlays are deleted, while the buffer stays alive; no change in it follows for a hook to notice.

**Refreshing** finds a rebuilt buffer's annotations again. It is the only search, and runs when a provider calls `(ann-refresh BUFFER)`, right after the buffers it handles are rebuilt (see [`integrations.md`](integrations.md#diffs)). An annotation whose region still holds its snapshot stays. Any other goes to a match, where the buffer holds its snapshot exactly, starting at the column the region started at. Of several matches, the one with the most of its neighbors unchanged wins, then the one nearest the line where it was last found, then the first: identical lines, such as a `+}` in a diff, are common, and a rebuild can bring one nearer, so what surrounds a match tells more than where it is. Its neighbors are the `ann-context-lines` lines (3 by default) above its first line and below its last where it was last found. Each is compared with the line at the same distance from the match and counts on its own, so editing the line next to a region leaves those beyond it counting; one the region lacked, at the start or the end of the buffer, counts only where the match lacks it too. With no match, it goes, empty and outdated, to the start of the line where it was last found, and is looked for again at the next refresh, so it is current once the buffer shows its text again. Where an annotation was last found, its line, its lines' texts and its neighbors, is recorded when it is created and at each refresh that leaves it current.

- An annotation is found wherever the rebuild moved its text: measured in a Magit status buffer, an untracked file appearing moved an annotated line from line 10 to 11, and an edit above it in the same file to line 15.
- A note on a common line keeps to its own line when the rebuild brings an identical one nearer, as long as its own kept more of its neighbors.
- A note whose own text is gone takes an identical text elsewhere in the buffer, which may be unrelated: in a Magit status buffer, which shows every file, another file's hunk. So does a note whose own neighbors changed more than those of an identical text elsewhere, however far.
- A buffer no provider refreshes, such as `*Help*` or a compilation buffer, leaves its annotations outdated at its first rebuild.

**Hooks.** They are buffer-local, added when a buffer gets its first annotation. `after-change-functions` notes that the buffer changed; once the current command, timer or process output has finished, its overlays are compared with the registry and redrawn if they differ. A `kill-buffer-hook` deletes the buffer's annotations. Their functions are marked `permanent-local-hook`, which keeps them through a change of major mode (verified in Emacs 31.1), and `after-change-major-mode-hook` adds them again: while the global `after-change-functions` is empty, Emacs 31.1 skips the local one after a change of major mode until it is set again (measured).

### Providers

Anything specific to some buffers is a provider: methods on four generic functions, specialized with `&context (major-mode …)`, which matches derived modes (verified: a method on `special-mode` answers in a `help-mode` buffer). A specializer names one mode (measured: `(major-mode text-mode diff-mode)` matches neither), so a provider for several modes specializes on a common parent and calls `cl-call-next-method` elsewhere.

```elisp
(ann-anchor-region BEG END)          ; => the region to annotate, (BEG . END), or a user-error
(ann-anchor-location ANNOTATION)     ; => where the region is, for the export
(ann-anchor-line-numbers BEG END)    ; => the number of each line starting in BEG..END, or nil, for the list
(ann-anchor-language)                ; => the tag fencing the buffer's text in the export
```

The default methods take the region as it is, locate a region by its buffer's file and line numbers, or by buffer name when there is no file, number lines as the buffer does, and tag the text with the major mode's name (`elisp` for Emacs Lisp, `python` for `python-ts-mode`). `*Annotations*` refuses to be annotated: it is rebuilt after every change, so its annotations would be outdated at once. A provider for rebuilt buffers also calls `ann-refresh` after each rebuild.

## Views

### In the annotated buffer

A current annotation is drawn with two overlays, the pair lgtm.el uses:

- A **region overlay** tinting the region's whole lines in its author's color, as `hl-line` highlights the current line. Where the regions of two annotations share a line, one tint shows.
- A **header**: a zero-width overlay at the beginning of the region's first line, whose `before-string` is the note, headed by its author's label when it has one. Each line of the note starts with a bar in the author's color and is aligned to the region's indentation, on the author's tint to the window edge. It is drawn in the buffer's `default` face, whatever the face of the text below it. Several annotations starting on one line share one header, stacked in order.

**Colors.** A face cannot hold a translucent color, so the tint and the colors of the note and the label are computed from the author's [color](#authors) and the buffer's own colors each time the buffer is drawn. That keeps them right in any theme: the tint stays faint, and the note is dimmed like a comment but stays readable. Annotated buffers are redrawn when a theme changes or an author is redefined.

Overlays follow edits on their own, but not always where the markers go: a newline typed at the start of the line leaves the header above an empty line, joining the line to the one before strands it mid-line, and undoing a deletion leaves the region overlay collapsed. So once a command has changed an annotated buffer, its overlays are compared with the registry and redrawn if they differ, which also removes those of an annotation that became outdated.

Both overlays have an explicit `priority`, above `hl-line` and below the active region, so that other overlays do not paint over them and a selection still shows. Outdated annotations are not drawn. Commands find the annotation at point from the registry, never from the overlays.

`ann-toggle-display` hides every annotation in the current buffer, or shows them again. Hiding is a state of the buffer's view, not of its annotations: the list, navigation and the export are unaffected, and `ann-add` in a hidden buffer shows them again, so a new note is never invisible.

Overlays need no buffer text, so they work alike in read-only buffers, non-file buffers and rebuilt buffers.

### The `*Annotations*` buffer

One buffer per session, created by `ann-list` and rebuilt, while it exists, after every change to an annotation and whenever the lines it shows of one change; while no window shows it, the rebuild waits until one does, or until `next-error` steps through it. It is in `ann-list-mode`, derived from `special-mode`, so it is read-only, and keeps no undo history.

Annotations are grouped under a heading per buffer, with its name and a count, in order. Each entry is the note, then an excerpt of the buffer: the whole lines of the region, tinted as in the buffer, and `ann-list-context-lines` lines (0 by default) above and below, with their faces. A gutter holds the id beside the note and each line's number beside the line, from `ann-anchor-line-numbers` ([Providers](#providers)).

An outdated annotation says so, and shows its lines as a diff does: the lines its region was on when it was last found, prefixed `-`, over those it is on now, prefixed `+`, what differs highlighted word by word through `smerge-refine-regions`, which needs the `diff` program. Text typed on those lines outside the region, such as at the start of an annotated line, shows on the `+` side only, and a region whose whole lines were deleted shows only `-` lines, where they were. In a file's buffer with Font Lock on, the `-` lines are fontified in its major mode.

**Folding** is `outline-minor-mode`'s: a buffer's heading folds its entries, and a note's first line folds the rest of its entry. Folded headings stay folded across rebuilds, and point and each window's start stay on the same line of the same entry.

The keys act on the entry at point:

| Key                    | Action                                                                     |
|------------------------|----------------------------------------------------------------------------|
| `RET`/`o`              | visit the line at point, or the region from its note, in this or another window |
| `TAB` / `S-TAB`        | fold or unfold this entry, or the buffer on its heading / cycle every heading: buffers, notes, everything |
| `n`/`p`                | next / previous entry, skipping those in folded buffers                    |
| `N`/`P`, `}`/`{`       | next / previous buffer                                                     |
| `+`/`=`, `-`           | one more / one fewer line around each region                               |
| `e`                    | edit the note                                                              |
| `k`                    | delete, after confirmation                                                 |
| `w`/`W`                | copy this annotation, unless outdated / every current one                  |
| `g`                    | rebuild                                                                    |

Visiting an outdated annotation's note goes to its edited text, or, in a rebuilt buffer, to the line where it was last found.

The buffer is also a `next-error` source, like `*occur*`: `M-g n` and `M-g p` from any buffer step through annotations in order, across buffers, folded ones included.

### Navigation in the annotated buffer

`ann-next` and `ann-previous` move to the next or previous current annotation in the current buffer, or in its narrowed region, wrapping around at the ends, and are repeatable through `repeat-mode`.

## Authors

An annotation is styled by its **author**, which says where the note came from: the user, or a tool that wrote it. That is the distinction worth seeing at a glance — the user's notes are for a tool to act on, a tool's notes are for the user to read — and it is the only one: there are no kinds or categories.

An author is a symbol defined with a label and a color:

```elisp
(ann-define-author NAME &key label color)
```

The color is a face, or a list of faces whose colors are mixed. The `ansi-color-*` faces, which every theme sets to its own palette, keep an author recognizable across themes. The core defines `user`, with no label and `ansi-color-blue`. A tool defines its own author and passes it to `ann-create`; creating an annotation for an undefined author is an error, and so is defining one whose color is not a face, so a misspelt name cannot add an unstyled one. The label heads the note, so a tool's notes are told apart from the user's by more than color; the list and the export name every annotation's author. An annotation's author is set when it is created and does not change when its note is edited.

## Input

`ann-add` annotates the region, or the current line when there is no active region, as `user`, and deactivates the mark as region commands do; an empty region, such as the empty line at the end of a buffer, is refused. The region is captured as markers and a snapshot before any text is read, and the snapshot stays the text the note was written about: if that text changes while the note is written, the annotation is outdated when committed, and if the buffer is rebuilt meanwhile, it is found at the next refresh.

`ann-edit-at-point` and `ann-delete-at-point` act on the annotation at point: the entry's in `*Annotations*`, and elsewhere the smallest current annotation on whose lines point is.

The text is read by `ann-read-function`, called with a prompt, the initial text (the old note, when editing), the annotation (not yet registered when it is new), and a callback that takes the text. It is a callback because an edit buffer returns after the command that opened it has finished. The note is trimmed and stored without text properties, and a blank one changes nothing. Three readers ship:

- **Minibuffer** (the default): `read-string`; `C-q C-j` enters a newline.
- **Edit buffer**: a buffer in the major mode `ann-edit-major-mode` (a user option, `text-mode` by default) with the minor mode `ann-edit-mode`, the convention reviewer.el, lgtm.el and code-review share — `C-c C-c` commits, `C-c C-k` aborts, a header line names the keys, the window configuration is restored, and `ann-edit-display-action` places it. A banner overlay at the top names the target (`ann.el:12-15`) without becoming part of the text, and the region's lines stay tinted in its author's color while the note is written, so the source window is the context, as the diff is for Magit's commit message. `ann-edit-mode` comes back after a change of major mode, so the note can be written in any. Empty text aborts.
- **Inline preview**: the minibuffer, with the header drawn live in the annotated buffer, in its author's style, as the note is typed — the note appears before the region while it is written, without the buffer's text changing.

Editing the note as real text in the annotated buffer is ruled out: it would modify the buffer (undo history, the modified flag, everything on `after-change-functions` such as an LSP client or auto-save), fail in read-only buffers, and be wiped by the next rebuild. No package in the survey does it.

## Export

`ann-format-function` turns a list of annotations into text; the default writes Markdown. `(ann-export &optional ANNOTATIONS)` returns that text, for every current annotation by default; an outdated one is left out, since its location no longer holds its snapshot. `ann-copy` puts it on the kill ring and `ann-write` writes it to a file; with a prefix argument, both take the current buffer's annotations only. The file is written and never read back. Each annotation becomes its id, author and location, its whole snapshot in a fenced block tagged by `ann-anchor-language`, and the note.

````markdown
## #3 · user · `lisp/ann.el:12-15`

```elisp
(defun ann--redraw (buffer)
  ...)
```

The overlays are rebuilt on every keystroke.
````

The location comes from `ann-anchor-location` at export time, called in the widened buffer, so line numbers are never stale. It names a buffer's file through `ann-location-file-name`: relative to `ann-location-directory`, by true names, while a program binds it; otherwise relative to the project root, or abbreviated outside any project. A buffer with no file is named by its buffer name, and then the quoted region is the only context. The id lets a reader refer to an annotation and a program reach it through `ann-get`. A fence is longer than any run of backticks inside it.

## Keys

`ann-command-map` holds the commands for a prefix key:

| Key | Command               |
|-----|-----------------------|
| `a` | `ann-add`             |
| `e` | `ann-edit-at-point`   |
| `k` | `ann-delete-at-point` |
| `l` | `ann-list`            |
| `n` | `ann-next`            |
| `p` | `ann-previous`        |
| `t` | `ann-toggle-display`  |
| `w` | `ann-copy`            |
| `W` | `ann-write`           |

`ann-next` and `ann-previous` repeat with `n` and `p` under `repeat-mode`.

## Decisions

1. **The registry, not a buffer, holds the annotations.** `*Annotations*` is one of two views.
2. **An annotation belongs to a buffer and dies with it.**
3. **An annotation is about its snapshot:** current while its region holds it, outdated otherwise, and left in place by an edit to its text.
4. **Providers describe; only `ann-refresh` searches,** in a buffer a provider says was rebuilt ([Rebuilt buffers](#rebuilt-buffers)).
5. **Delete is final, and the only way to remove an annotation.**
6. **Annotations are styled by author**, from a registry tools add to; there are no kinds.
7. **One order everywhere:** by buffer name, then by position.
8. **The note is drawn as a header before its region**, in its author's color, with its author's label.
9. **The annotated buffer's text is never modified**, which rules out inline editing.
10. **No persistence.** The export can be written to a file, but nothing is ever read back.
11. **The package binds no global keys.** It provides `ann-command-map` for the user to put on a prefix such as `C-c a`.
12. **The core knows no consumer.** Programs reach annotations through the public API; integrations live in files of their own.
