# References

Prior art for ann.el. Each entry says how the package is built and what ann.el takes from it or avoids. The cross-cutting conclusions are in [What the survey settles](#what-the-survey-settles). All packages were read from source at their latest commit (October 2026); nothing was executed from them.

## Annotation packages

### annotate.el

[bastibe/annotate.el](https://github.com/bastibe/annotate.el) — the most mature prior art: v2.5.0, one 4,671-line file, NonGNU ELPA and MELPA, maintained since 2015 (last commit 2026-05-14), no tests. `annotate-mode` annotates files without modifying them and keeps the annotations in a sexp database.

- **Model.** An annotation is a *chain* of overlays, one per line of the region (newlines are never covered), each carrying the text, faces, an id, its index in the chain, a placement policy and a reply-to; overlapping annotations are refused. Settings live on each overlay, so changing the colour on any line but the last changes nothing visible.
- **Anchor.** Plain overlays, plus `annotate-before-change-fn`, which deletes an annotation whenever an edit begins exactly at its start — inserting before the text or deleting its first character removes it. On reload, integer offsets are checked against a snapshot of the annotated text and searched for ±2 lines (`annotate-search-region-lines-delta`).
- **Display.** Neither `before-string` nor the margin: a font-lock matcher finds the newline after the chain's last line and gives it a `display` property of padding + text + `"\n"` (`annotate--annotation-builder`). Placement (`annotate-annotation-position-policy`) is `:margin` (padded out to column 85 and word-wrapped to the window), `:new-line` (a block below the line) or `:by-length` (choose by text length). The cost is the README's list of known bugs: it needs font-lock and a trailing newline, misaligns with variable-pitch fonts, and confuses `scroll-down-line`. The text always appears after the region, never before it. `annotate-use-echo-area` shows it through `help-echo` instead.
- **Input.** `read-from-minibuffer` with the old text as initial input when editing; empty text deletes. Without a region it annotates the symbol at point, and the whole line at end of line.
- **Categories.** None; a colour index into two parallel face lists, picked to differ from the neighbours, cycled with `C-c C-c`.
- **Navigation.** `annotate-goto-next-annotation`/`-previous-annotation` (`C-c ]`/`C-c [`), no wrap-around.
- **Summary.** `annotate-show-annotation-summary` saves every annotated buffer, then renders the *database on disk* into a read-only `outline-mode` buffer (`* File:` → `** Annotated text:` → note, plus delete/replace buttons), filterable with a small query language. Entries link back by `find-file` and an integer position, so non-file buffers can never appear; a deleted entry is shown struck through.
- **Export.** `annotate-export-annotations` turns annotations into comment lines (`~~~` under the annotated columns, then `ANNOTATION: text`, in the buffer's comment syntax) and shows the result as a unified diff against the original; `annotate-integrate-annotations` writes the same comments into the buffer itself. There is no plain-text or kill-ring export.
- **Magit.** None; a refresh would erase the overlays.

Take: the text snapshot, both to quote in exports and to notice that the annotated text changed; the old text as initial input; the symbol/line fallbacks for "no region"; comments inside a diff as one export format. Avoid: drawing through font-lock and the newline's `display` property; one overlay per line; deleting on edits at the start; a list rendered from disk; file-only links.

### org-remark (via [chiply.dev: annotate in place](https://www.chiply.dev/post-annotate-in-place))

The post (May 2026) argues for highlighting text where you read it and keeping commentary in a separate notes file; the implementation is [org-remark](https://github.com/nobiot/org-remark) (ELPA, v1.3.0) plus the author's pens for elfeed, mu4e and others. Despite the title, nothing is edited in place: "in place" means the highlight stays visible in the source.

- **Model.** A highlight is an overlay in the buffer-local `org-remark-highlights` (id = 8 characters of a UUID, *pen* label, *type* `nil`/`line`) mirrored by an Org heading in the notes file (excerpt as title, a drawer with offsets, link and original text, the note as body).
- **Anchor.** A `:front-advance` overlay during the session; on load, saved offsets are checked against the stored original text and re-searched nearby (`org-remark-highlights-adjust-positions`), with a `(d)` indicator when a highlight drifted. Deleting the highlighted text drops the highlight (`org-remark-highlights-housekeep`).
- **Display.** A face on the range, an `after-string` icon when notes exist, `help-echo` with the first 200 characters. *Line* highlights are a zero-length overlay at the beginning of the line with a `before-string`, kept on the line through `insert-in-front-hooks`.
- **Input.** Marking takes no prompt (region, or word at point). Notes are written in an indirect clone of the notes file in a side window; the overlays reload on save.
- **Categories.** Three separate notions: *pen*/*label* (face and properties), Org `CATEGORY` (the semantic tag) and *type* (anchor geometry). The author dropped a third pen because colour alone could not tell pens apart.
- **Navigation.** `org-remark-next`/`-prev` over a position-sorted list, wrapping around, repeatable through `set-transient-map`.
- **Removal.** `org-remark-remove` keeps the notes but drops the anchor; `org-remark-delete` removes both.
- **Magit.** Refuses any `special-mode` buffer without a file-name provider.

Take: short ids; a snapshot of the annotated text to find it again; an explicit overlay `priority` (the author had to raise it over symbol-overlay); a drift indicator; a label or glyph alongside colour; wrap-around navigation with repeat. Avoid: two sources of truth synchronized by reloading on save.

### reviewer.el

[SreenivasVRao/reviewer.el](https://github.com/SreenivasVRao/reviewer.el) — one file, 551 lines, no tests; last commit 2026-08-23. The closest match to ann.el: annotate any buffer without modifying it, then hand the notes to another program — an agent, in its case.

- **Model.** The overlay *is* the annotation: note, author, time, status (always `"open"`) and a thread id as overlay properties.
- **Anchor.** `make-overlay` with `evaporate`, so deleting the text deletes the note and a Magit refresh deletes all of them. The target of a note being written is held as integer positions.
- **Display.** Only a face on the region; the note is invisible until `reviewer-show-annotation-at-point` shows it in a posframe or the echo area.
- **Input.** A dedicated `*reviewer-annotation*` buffer (`reviewer-annotation-edit-mode`, from `text-mode`): `C-c C-c` saves, `C-c C-k` aborts, a header line shows the keys, the window configuration is restored, placement comes from `reviewer-annotation-edit-buffer-action`, and empty text deletes. It shows no context from the annotated region. Without a region it annotates the word at point.
- **Categories.** None.
- **Export.** `reviewer-render` writes a per-file read-only Org buffer whose entries do not link back. Its layout is the useful part: a header with repo, branch and HEAD, then per annotation a `* Lines N-M` heading, the region in a source block tagged with the major mode's language, and the note. Every render also writes `/tmp/reviewer-<base>.org`; `reviewer-yank-render` and `reviewer-yank-render-file-name` put the text or that path on the kill ring — which is the entire agent hand-off.
- **Magit.** The README says it annotates "a file, diff, or any Emacs buffer". In Magit buffers, the render adds the repo, branch, HEAD and commit, labels each note with `magit-file-at-point`, and tags the quote as `diff`. Nothing re-anchors after a refresh, though: an `evaporate` overlay on a hunk line is gone after one `magit-refresh-buffer` (measured with the same overlay, without loading reviewer.el). Its line numbers are lines of the Magit buffer, and its quoted text keeps the `+`/`-` prefixes.

Take: the edit-buffer mechanics; the export layout (location, fenced region, note); handing over a path as a by-reference alternative to pasting text. Avoid: the overlay as the model; `evaporate`; integer positions for a pending note; notes that are invisible inline; diff-buffer line numbers reported as source lines.

### chai

[yibie/chai](https://github.com/yibie/chai) — a reading workflow over a library of Org "books": highlights, comments, full-text search and model answers with checked citations. Ten files, about 5,600 lines, 166 tests; last commit 2026-09-24.

- **Model.** Annotations are Org text in the file itself (`[[chai:TYPE:NOTE][TEXT]]` links, `#+BEGIN_CHAI` blocks), parsed on demand into normalized plists (`chai--collect-entries`).
- **Anchor.** The text is the anchor, so it survives everything — at the price of modifying the buffer, which rules out read-only buffers, Magit and anything that is not Org.
- **Display.** A per-type face on the highlight; the note as a zero-width `after-string` overlay whose face inherits the type's face and overrides a few attributes; faces with separate light and dark backgrounds.
- **Input.** Type by `completing-read`, note by `read-string`.
- **Categories.** Called **type** (`chai-highlight-types`, twelve values such as important, idea, question, critical); *kind* is reserved for the entity class (highlight or comment).
- **Listing.** The search buffer is the pattern worth copying: a `special-mode` derivative, the entry's plist as a text property, `n`/`p` by `next-single-property-change`, `RET` to visit.
- **Export.** Org entries with a `:SOURCE:` link, nested under the source's heading path, scoped to region, subtree or buffer. Model answers number their passages `[1]…[N]` and turn the citations in the reply back into links. The user's own notes never reach the model.

Take: a type → face table with light and dark specs; ids in the export so a reader can cite "#3"; export scoped to a region or buffer; the enclosing context (heading path, or the defun for code) per entry. Avoid: annotations stored as buffer text.

### org-annotate-file ([EmacsWiki: OrgAnnotateFile](https://www.emacswiki.org/emacs/OrgAnnotateFile))

`lisp/org-annotate-file.el` in [org-contrib](https://git.sr.ht/~bzg/org-contrib) — 163 lines, essentially frozen. EmacsWiki answers automated readers with an HTTP 402 challenge, so this entry is from the source alone. One command, `org-annotate-file`, switches to a central Org file (`~/.org-annotate-file.org`), finds or creates a heading linking to the current file, optionally a subheading `[[file:x.el::LINE TEXT]]` for the current line, and narrows to it. The user then types free-form Org.

- No Lisp model and nothing displayed in the source buffer; the Org file is the store, the list and the editor.
- The anchor is the file path plus Org's text search for the whole line: it survives the line moving and breaks when the line is edited.
- Requires `buffer-file-name`, so no Magit, `*scratch*` or other non-file buffer.

Take: the file → location → note outline, as the layout of the list and the export. Avoid: file-only anchors; line-text anchors; a store the user edits directly.

### annotation-mode.el ([chewxy: annotation mode](https://blog.chewxy.com/2021/09/08/annotation-mode/))

[chewxy/annotation-mode.el](https://github.com/chewxy/annotation-mode.el) — 183 lines from 2021 for labelling NLP datasets: select a region with the mouse, pick a class, append `{"class":"bug","region_start":[3,4],"region_end":[5,10]}` to a JSON file.

- No live anchor (a snapshot of 0-based line and display column), no display, no list, no annotation text — only a **class**, from a closed list via `completing-read` with REQUIRE-MATCH or free text.
- The trigger is a global `:after` advice on `mouse-set-region`; the author found `activate-mark-hook` fires before the region is drawn.

Take: a closed vocabulary through `completing-read` with REQUIRE-MATCH; that hook-timing lesson, should a mouse fast path ever be wanted. Otherwise a counter-example.

### Magnus Therning: [annotate projects in Emacs](https://magnus.therning.org/2022-09-24-annotate-projects-in-emacs.html)

About 35 lines of configuration (September 2022) that give org-annotate-file one Org file per Projectile project instead of one in `$HOME`, with links relative to the project root, and open it in a split to the right. A function on `org-create-file-search-functions` makes `org-store-link` produce `file:path::NN` line-number links, though the headings org-annotate-file creates itself still use line text. The post rejects annotate.el and org-annotate-file for storing centrally, and a per-file notes file as "too much".

Take: project-relative `path:line` references, computed at export time from live positions, so they cannot go stale. Avoid: stored line numbers.

## Code-review packages

These matter mostly for one question: how a comment made in a diff stays attached to the code.

### lgtm.el

[travitch/lgtm.el](https://github.com/travitch/lgtm.el) — a pull-request reviewer built on ediff; about 2,900 lines plus tests; last commit 2026-08-15. The changeset is checked out on disk and each file is reviewed in ediff, so comments sit on real file buffers.

- **Model.** `lgtm-comment`: an immutable ref (the hash key), server data, a location, published flag, author, timestamps, parent and content; threads are trees indexed three ways.
- **Anchor.** `(version file start-line start-column end-line end-column)`, where *version* is `base` or `current` — GitHub's LEFT/RIGHT side. No markers: positions are recomputed from line numbers.
- **Display.** Two overlays per thread — a region overlay and a zero-width header at the beginning of the line with a `before-string` (author, time, `[DRAFT]`, then the body fontified through the comment major mode), on faces with `:extend t` and a light background, plus a distinct face for the selected thread. This is ann.el's display sketch almost exactly.
- **Input.** A `*lgtm-comment*` buffer in a bottom side window; the "Editing a new comment" banner is an overlay at `point-min`, so it is never part of the text. `C-c C-c` commits and closes with `quit-restore-window`, `C-c C-k` aborts. No region context.
- **Navigation.** One ordering function (by start line) shared by rendering and `M-n`/`M-p`.
- **Categories.** None; only draft vs published. Resolution is not modelled.
- **Export.** Drafts live in GitHub's pending review, posted as `path`/`start_line`/`line`/`side`.

Take: the region-plus-header overlay pair; fontifying the body through a major mode; the banner as an overlay; one ordering for display and navigation; (path, side, line) as the diff anchor. Avoid: line numbers as the only anchor; reading `(mark)` without `use-region-p`; creating the comment before the user commits it.

### code-review

[wandersoncferreira/code-review](https://github.com/wandersoncferreira/code-review) — GitHub/GitLab/Bitbucket review in a `magit-section` buffer of its own; about 5,000 lines; last commit 2022-12-09, and its EmacSQL dependency has probably moved on without it (unverified).

- **Model.** Local comments are stored (SQLite) in the same shape as GitHub's review nodes, so one render path handles drafts and remote comments alike; sections are EIEIO classes (`code-review-local-comment-section`, `…-reply-…`, `…-outdated-…`).
- **Anchor.** GitHub's legacy diff *position*, computed from buffer line numbers minus the lines of comments already rendered above point — fragile.
- **Display.** Comments are inserted as real sections between diff lines, by overriding `magit-diff-wash-hunk` and `magit-diff-insert-file-section` with advice and re-running Magit's washer; every mutation rebuilds the whole buffer from the database.
- **Input.** A `markdown-mode` comment buffer, `C-c C-c`/`C-c C-k`, prefilled with an instruction line that is regex-stripped on commit; `C-c C-s` prefills the current line as a suggestion block. What is being edited travels in a dozen global flags.
- **Categories.** Section class plus flags (`local?`, `reply?`, `outdated?`); the review verdict is APPROVE, REQUEST_CHANGES or COMMENT. Resolution is not modelled.
- **Export.** The pending review is submitted by walking the rendered buffer, not the database.

Take: `cl-defmethod` dispatch on what is at point; capturing the line type (added, removed, context) with the anchor. Avoid: anchors from buffer-line arithmetic; advice over Magit internals; payloads scraped from rendered text; global flags.

### github-review

[charignon/github-review](https://github.com/charignon/github-review) — 665 lines; dormant since 2021-10-28. Downloads a PR's `.diff`, opens it in a `diff-mode` derivative, and lets the user type comments into it: a line starting with `# ` comments on the diff line above, `~ ` lines are context. On submit, `github-review-parse-review-lines` recomputes every comment's diff position from the text.

Take: the format. A unified diff with comment lines interleaved is a self-contained payload a model reads directly, and recomputing anchors from text instead of storing them is what lets comments sit between diff lines. Avoid: a user-editable buffer as the source of truth; GitHub's deprecated `position`.

## Anchoring techniques

The established ways of finding annotated text again after it moved. ann.el takes a simple one: the exact text, and among identical texts the one with the most of the same neighboring lines, then the one nearest where it was last found (see [`architecture.md`](architecture.md#rebuilt-buffers)).

### GNU patch

[patch(1)](https://man7.org/linux/man-pages/man1/patch.1.html) applies a hunk whose line numbers are wrong by searching for its context, in this order:

1. At the line the hunk names, adjusted by the offset the previous hunk needed.
2. Forwards and backwards for a place where all of the context matches.
3. With fuzz 1, ignoring the first and last line of context.
4. With fuzz 2, ignoring the first two and the last two.

The default maximum fuzz is 2, and unified diffs carry three lines of context.

Take: the exact block, nearest the expected line, as the search in a rebuilt buffer; context on each side, three lines by default as in a unified diff, to rank identical blocks. Avoid: fuzz; context ranks the exact matches of an annotation's text, and never makes one.

### diff-mode

Emacs relates a hunk to its file in `diff-find-source-location`, behind `diff-goto-source` and vc's `*vc-diff*`. `diff-hunk-text` extracts the hunk's old and new text. `diff-find-text` takes the nearest exact occurrence of either from the line the `@@` header names, and `diff-find-approx-text` retries ignoring whitespace.

Take: each side of a hunk numbered from its header, for locations.

### W3C Web Annotation selectors and Hypothesis

The [W3C Web Annotation Data Model](https://www.w3.org/TR/annotation-model/) describes the text a note targets with a *TextQuoteSelector* (`exact`, `prefix`, `suffix`) and a *TextPositionSelector* (`start`, `end`); a target may carry both. [Hypothesis](https://github.com/hypothesis/client), the web annotation client, re-anchors with them in `matchQuote`:

- it searches approximately for the quote (`approx-string-match`, allowing errors up to half the quote's length, capped at 256);
- it scores each candidate on quote, prefix, suffix and position similarity, weighted 50, 20, 20 and 2.

Take: the quote with a position, as what ann.el records, and a prefix and suffix, as the neighboring lines, weighing more than the position. Avoid: approximate matching, which finds a quote that was edited; ann.el shows it as outdated instead. Avoid: character offsets as the position, for text that is edited in lines.

## What the survey settles

|                   | Anchor                       | Note shown in the buffer       | Input                   | Grouping called       | Non-file buffers | Magit buffers          |
|-------------------|------------------------------|--------------------------------|-------------------------|-----------------------|------------------|------------------------|
| annotate.el       | overlay chain, text snapshot | newline `display`, after       | minibuffer              | colour index          | display only     | lost on refresh        |
| org-remark        | overlay, text snapshot       | icon, `help-echo`              | notes file, side window | pen, `CATEGORY`       | via a provider   | refused                |
| reviewer.el       | overlay, `evaporate`         | on demand (posframe)           | edit buffer             | —                     | yes              | lost on refresh        |
| chai              | Org text in the file         | `after-string`                 | minibuffer              | type                  | no               | no                     |
| org-annotate-file | file + line text             | —                              | the Org store           | —                     | no               | no                     |
| annotation-mode   | line/column snapshot         | —                              | minibuffer              | class                 | —                | no                     |
| lgtm.el           | side + file + line + column  | header `before-string`, before | edit buffer             | —                     | files on disk    | own section buffer     |
| code-review       | diff position                | sections inserted in the diff  | edit buffer             | section class + flags | —                | own washed-diff buffer |
| github-review     | diff position, from the text | typed into the diff            | the diff file           | new / reply           | —                | no                     |

- **No package keeps an annotation in a buffer Magit regenerates.** Those that touch Magit either render a buffer of their own (code-review, lgtm.el's overview) or lose everything on the next refresh, which wraps `erase-buffer` (reviewer.el, and annotate.el and org-remark if they were let in; measured in [`architecture.md`](architecture.md#rebuilt-buffers) and [`integrations.md`](integrations.md#diffs)). What survives a changing diff is an anchor derived from content rather than stored as an offset: lgtm.el's file, side and line, github-review's positions recounted from the text at submit, and outside Emacs, patch's context search ([Anchoring techniques](#anchoring-techniques)).
- **The overlay is a view, not a record.** The packages that make the overlay the annotation (reviewer.el, annotate.el) lose annotations to ordinary edits and scatter per-annotation state over overlays; those that keep a struct and draw from it (lgtm.el, code-review) do not.
- **The header overlay is proven.** lgtm.el's zero-width overlay at the beginning of the line with a `before-string`, plus a region overlay, on light `:extend` backgrounds, is ann.el's sketch; org-remark keeps such an overlay on its line from `insert-in-front-hooks`, which misses a line joined to the one before, so ann.el redraws from its markers instead. annotate.el's font-lock route is the source of its documented display bugs.
- **The edit buffer is a settled convention:** `C-c C-c` commits, `C-c C-k` aborts, a header line names the keys, the window configuration is restored, the placement is a customizable display action, and empty text means abort or delete (reviewer.el, lgtm.el, code-review, and Emacs's own `string-edit`). None of them shows the annotated region as context.
- **Nobody edits inline.** Every "in place" in this survey (the chiply post, reviewer.el's README) turns out to be a separate buffer, and chai, the one package that does write into the source, can only do so because its annotations *are* the file's text.
- **Colour alone does not tell styles apart** (org-remark): each needs a label or glyph as well.
- **Nobody models resolution.** lgtm.el and code-review never fetch GitHub's `isResolved`; org-remark's soft removal drops the anchor. ann.el does not either: an annotation is current or outdated, as GitHub marks a review comment whose lines changed, and deleted once dealt with.
- **Categories are each package's own invention; authors are not.** The grouping has no shared name — *type* (chai; Flymake, where it is a severity), *class* (annotation-mode), *pen*/*label*/`CATEGORY` (org-remark), *colour* (annotate.el) — while the packages that review code with other people record an author (reviewer.el, lgtm.el). ann.el styles by author and has no categories ([`architecture.md`](architecture.md#authors)).
- **The hand-off is text.** reviewer.el puts Org text or a file path on the kill ring; its layout — location, the region in a fenced block, the note — together with ids a reader can cite (chai) and comments interleaved with a diff (github-review, annotate.el) are the export formats worth offering.
