# Integrations

Each integration is a file of its own that requires `ann` and the package it integrates, and uses only the core's public API and its [anchor protocol](architecture.md#finding-a-region-again). The core never requires or names any of them.

| File                 | Integrates             | Provides                            |
|----------------------|------------------------|-------------------------------------|
| `ann-diff.el`        | `diff-mode` (built in) | a provider for diff buffers         |
| `ann-magit.el`       | Magit                  | a provider for Magit's diff buffers |
| `ann-claude-code.el` | claude-code.el         | an author and MCP tools             |

## Diffs

`ann-diff.el` is the provider for `diff-mode`, and `ann-magit.el` for Magit's status, diff and revision buffers. Each finds a buffer's hunks its own way, and both turn them into segments by their line prefixes, and locate regions and snap them to a hunk, with the code in `ann-diff.el`, which needs nothing but `ann` since `diff-mode` is built in. Measurements are from Magit 20261005 and git on Emacs 31.1.

An annotation made in a diff belongs to the diff buffer, since removed lines exist nowhere else.

**Segments.** Each hunk is two segments, as `diff-hunk-text` extracts them:

- its old-side text: context and removed lines;
- its new-side text: context and added lines.

Both are stripped of their prefixes and numbered from the `@@` header. The scope is the file, the side and the diff (unstaged changes, staged changes, or a buffer's range). A scope ranks 0 when it is the same, and 1 when only the diff differs, as for a line that was staged. Any other file or side is skipped. A capture gets only the segments of the hunks around its region, and a `diff-mode` buffer is read only up to that region.

Matching file text rather than diff text is what makes this work. Measured with git: editing `return 2;` in a function `b` made git re-align the diff, so the closing brace of the added function below it turned from an added line into a context line. The brace of `b` became the added one instead. The diff text changed; the file text and its line numbers did not. A prototype that matched diff lines with their prefixes lost the annotations at that point; matching each side's text found them.

This is how vc's own `diff-mode` relates a hunk to its file. `diff-find-source-location` starts at the line the `@@` header names and takes the nearest exact occurrence of the hunk's old or new text, then retries ignoring whitespace. ann.el uses the same texts and the same starting point, with patch's context fuzz in place of the whitespace retry.

**Capturing.** A region in a diff is snapped to whole lines and must lie within one hunk (`ann-anchor-region`). It is captured as one selector per side it covers; a modified line, removed and added, has both. `ann-add` deactivates the mark, which matters in Magit: a region inside a hunk is Magit's partial-staging selection, so `s` right after annotating would otherwise stage only those lines.

**Magit's hunks** are read from its sections rather than its text: a hunk section's `from-range` and `to-range` number its sides, its parent file section's value names the file, and that section's parent type (`unstaged`, `staged`, or the buffer's root) is the diff. The provider specializes on `magit-mode` and answers in status and diff buffers (revision, stash and merge-preview buffers derive from `magit-diff-mode`); other Magit buffers get the defaults.

**Re-finding.**

- **Magit:** `magit-refresh-buffer-hook` runs in each Magit buffer after each refresh, after Magit has restored point, and also when the buffer is created. That is where `ann-magit.el` calls `ann-reanchor`.
- **`*vc-diff*`:** `ann-diff.el` calls it from `vc-diff-finish-functions`, which runs once the diff is complete, after its text swap.

Each side is found as in the core, and the region is redrawn over the diff lines that show what was found. Magit's section identity cannot replace this: a hunk's ident contains its `@@` ranges, so it changes as soon as the file is edited or the hunk is staged.

The tests run this on real git output, in `diff-mode` and in `magit-status` buffers. Annotated added, removed and modified lines are found again:

- after lines are added above them;
- after the re-alignment above;
- after staging, in the staged changes, whose scope their selectors then take;
- inside a collapsed file section.

Annotated lines that were themselves edited fall back to their expected line on the same side.

**Reused buffers.** Magit uses one revision buffer per repository for every commit it shows, and one diff buffer for every range. Measured: showing another commit keeps the same buffer object, runs the refresh hook and collapses its markers. `ann-magit.el` therefore locks such a buffer with `magit-toggle-buffer-lock` when it gets its first annotation, so it keeps its commit or range and Magit opens another buffer for the next one (tested). It does not when another buffer is already locked to the same value, since locking would then kill this one. The status buffer always shows the same repository and needs no lock.

**Collapsed sections** keep their text, hidden (measured in the status buffer), so their annotations are found again. An annotation inside a collapsed section is hidden with it.

**Accepted failures.**

- Among identical blocks with identical context, the nearest wins.
- A line git re-aligns, from added to context or back, is found but shows as changed, since its snapshot is the diff line with its prefix.
- A line added or removed right next to an annotated line changes the context patch's search must match, the innermost line on each side, so the annotation falls back.
- Regions spanning hunks, combined (`@@@`) diffs and binary diffs are not supported.

**Killing.**

- Magit's `q` buries its buffer, and only `C-u q` kills it, so a review in `magit-status` survives leaving it.
- Killing the buffer deletes its annotations, as for any buffer, and `magit-status` then makes a new buffer (measured), which starts without any.
- Unlocking a locked buffer kills it when an unlocked one already exists.

**Export.** The location is the file and the line on the region's side: `lisp/ann.el:40 (new)`, or `(old)` for removed lines. The file is looked for from the buffer's directory up, since git names files from the repository's root while `*vc-diff*` may run in a subdirectory, and is named through `ann-location-file-name` like any other; a file that is not found keeps the diff's name. The quoted snapshot is the diff lines themselves, prefixes included, in a `diff` fence, the interleaved format github-review showed a model reads directly.

## claude-code.el

`ann-claude-code.el` defines the author `claude`, with its own label and faces, and registers three MCP tools through `claude-code-mcp-make-tool`, each a thin wrapper over the public API:

| Tool                 | Arguments                                | Does                                                                                        |
|----------------------|------------------------------------------|---------------------------------------------------------------------------------------------|
| `annotations`        | —                                        | returns the export of the active annotations in scope, with their ids and authors           |
| `annotate`           | `file`, `start_line`, `end_line`, `text` | annotates those lines of the file's buffer as `claude`, visiting the file if no buffer does |
| `resolve_annotation` | `id`                                     | resolves an annotation in scope                                                             |

The catalog's argument types are strings and booleans, so ids and line numbers travel as strings. The scope of a tool call is the calling session's directory, `claude-code--mcp-session-cwd`: the annotations whose buffer's `default-directory` lies inside it — file buffers of the project, and its Magit, compilation or shell buffers — so two sessions on two projects see only their own. A call under an id claude-code.el does not know is refused rather than given the directory of whatever buffer is current.

`annotations` and `annotate` both name files relative to the session's directory, `annotations` by binding `ann-location-directory`, so a location passes back unchanged wherever the projects lie under that directory. A diff's location names the file the diff changes, so passing it back annotates that line of the file. `annotate` refuses a file outside the scope, whose annotation the session could then neither see nor resolve, and a file that does not exist, and does not leave visited a file it visited for an annotation it could not make.
