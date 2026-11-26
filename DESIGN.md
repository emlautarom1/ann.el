# Design

ann.el attaches notes to regions of any Emacs buffer, draws them in place, lists them in one buffer and exports them as text for a person or a program to read.

## Concepts

- **Annotation**: a note on a region of a buffer. It lives as long as its buffer, unless it is deleted first.
- **Author**: who wrote a note: the user, or a tool that defines an author of its own. Each author has a color and a label.
- **Snapshot**: the annotated text, taken before the note is written, so the note stays about the text the user saw.
- **Status**: *current* while the region holds the snapshot, *outdated* otherwise. It is read from the buffer whenever asked, never stored.
- **Rebuilt buffer**: a buffer whose text is erased and inserted again rather than edited, as Magit's and `*vc-diff*` are. Every other buffer, visiting a file or not, is edited in place.
- **Provider**: what an integration tells the core about the buffers of some major modes: which regions can be annotated, how to name a region's location and number its lines, which language the text is in, and when a buffer was rebuilt.
- **Export**: the current annotations as text, each with its id, author, location, snapshot and note.

## Architecture

The core is one file that uses only what ships with Emacs and knows nothing of its consumers. Each integration with another package is a file of its own that requires the core and that package, and loads itself once that package is loaded. The core never names an integration.

**Registry and views.** The registry holds every annotation and is the only source of truth. The overlays in annotated buffers and the `*Annotations*` list are views redrawn from it after each change, and nothing is read back from them, so killing a view loses nothing and two views cannot disagree. The list groups annotations by buffer and shows each note over the lines it annotates.

**Plain functions.** Creating, editing, deleting, querying, refreshing and exporting annotations are Elisp functions that need no UI; commands are thin wrappers over them. A hook announces each creation, edit and deletion, for the views and for integrations.

**Providers.** A provider is a set of methods on the core's generic functions, specialized on major modes. The core's defaults suit any buffer edited in place; an integration's methods cover the buffers of its package.

## Decisions

### An annotation is about its snapshot

A region is a pair of markers, so it follows the edits around it: text typed at either edge stays outside, and undoing a deletion puts the region back. An edit to the annotated text itself leaves the annotation where it is, outdated, until the text is back. An edit never deletes an annotation or moves it to other text; deleting it is the user's call.

A file buffer with annotations reverts by replacing only the text that changed, so a file edited outside Emacs keeps its annotations in place.

An outdated annotation is listed with the change that outdated it, but it is neither drawn in its buffer nor exported, since its location no longer holds what the note is about.

### Only a rebuilt buffer is searched

A rebuild breaks markers, so when a provider reports one, the buffer's annotations are looked for again by their exact snapshot. Identical copies are common in a diff, so the copy whose surrounding lines best match those around the region when it was last found wins, and the nearest breaks a tie. A note whose text is gone waits, outdated, where it was last found, and is current again once a later rebuild brings the text back.

No other buffer is ever searched, so an edit never sends a note to text that only looks like its own. The cost falls on rebuilds: a note whose own text is gone can take an identical copy elsewhere, even in another file of a Magit status buffer, and a buffer no provider covers leaves its notes outdated at its first rebuild. Matching is never approximate, because an edited text is outdated, not found.

### Notes are drawn, never inserted

The annotated buffer's text is never changed. A note is drawn above its tinted region, so annotations work alike in read-only buffers, buffers without a file and rebuilt buffers, and leave undo, the modified flag and change hooks such as an LSP client's alone. That rules out editing a note inline: it is written in the minibuffer, optionally previewed above its region, or in a buffer of its own.

### Authors, not categories

The distinction worth seeing at a glance is who wrote a note: the user's notes are for a tool to act on, and a tool's notes are for the user to read. Notes are styled by author and by nothing else. An author's color comes from a face, by default one of the theme's ANSI colors, so it suits any theme. Its label heads its notes, since color alone does not tell authors apart.

### One order

Annotations are ordered by buffer, then by position. The list, navigation and the export all follow that order.

### No persistence

Annotations live and die with their buffers. The export can be written to a file, but nothing is ever read back.

## Integrations

### Diffs

Two providers cover `diff-mode`, including `*vc-diff*`, and Magit's status, diff and revision buffers. They share how a region is snapped to a hunk and located.

- An annotation made in a diff belongs to the diff buffer, since removed lines exist nowhere else.
- A region is whole lines within one hunk, and its snapshot is the diff lines with their prefixes. A line git re-aligns, from added to context or back, is therefore outdated.
- A region's location is the file and lines on its side of the diff, old or new.
- Both kinds of buffer are rebuilt, so each provider reports every rebuild.
- Magit shows each commit or range in a buffer it reuses for the next one, so a buffer that gets an annotation is locked to what it shows.
- Regions spanning hunks, combined diffs and binary diffs are not supported.

### claude-code.el

A Claude Code session gets two MCP tools: one reads the export, and the other annotates lines of a file as the author `claude`. A session sees only the annotations in buffers under its own directory. Both tools name files relative to that directory, so a location read from one passes back to the other unchanged.

## Prior art

No annotation package below keeps a note through a Magit refresh: each renders a buffer of its own, refuses Magit's buffers or loses its notes.

- [lgtm.el](https://github.com/travitch/lgtm.el): a region overlay with a zero-width header overlay above it, the display ann.el uses, and a comment buffer whose banner is an overlay.
- [reviewer.el](https://github.com/SreenivasVRao/reviewer.el): the edit buffer's conventions, and an export of location, fenced region and note. Its overlays are its model, so edits and refreshes delete its notes.
- [annotate.el](https://github.com/bastibe/annotate.el): a snapshot of the annotated text, to quote it and to notice edits. It draws through font-lock and the newline's `display` property, which causes its known display bugs.
- [org-remark](https://github.com/nobiot/org-remark): an explicit overlay priority, and a label beside each color, since its author found that color alone could not tell pens apart.
- [chai](https://github.com/yibie/chai): ids in the export, so a reader can cite a note. Its notes are the file's own text, which rules out read-only and rebuilt buffers.
- [github-review](https://github.com/charignon/github-review): diff lines with notes among them, a format a model reads directly.
- [code-review](https://github.com/wandersoncferreira/code-review): what to avoid: anchors from buffer-line arithmetic, and advice over Magit's internals.
- [Magnus Therning's project notes](https://magnus.therning.org/2022-09-24-annotate-projects-in-emacs.html): project-relative `path:line` locations, computed at export time rather than stored.
- [GNU patch](https://man7.org/linux/man-pages/man1/patch.1.html) and [Hypothesis](https://github.com/hypothesis/client): finding moved text by its content, and telling identical copies apart by what surrounds them, without patch's fuzz or Hypothesis's approximate search.
