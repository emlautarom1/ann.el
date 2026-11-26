# Integrations

Each integration is a file of its own that requires `ann` and the package it integrates, and uses only the core's public API and its [providers' protocol](architecture.md#providers). The core never requires or names any of them.

| File                 | Integrates             | Provides                            | Loads once these are loaded |
|----------------------|------------------------|-------------------------------------|-----------------------------|
| `ann-diff.el`        | `diff-mode` (built in) | a provider for diff buffers         | `ann` and `diff-mode`       |
| `ann-magit.el`       | Magit                  | a provider for Magit's diff buffers | `ann` and `magit`           |
| `ann-claude-code.el` | claude-code.el         | an author and MCP tools             | `claude-code-mcp`           |

**Loading.** Each integration loads itself through an autoload cookie in its own file, a `with-eval-after-load` on the features above that requires it. The cookie's form stays on the cookie's line, so it goes into the generated `ann-autoloads.el` and is never evaluated while the integration itself loads. A package manager generates that file and loads it at startup; a checkout that is only on `load-path` has none, and must require each integration itself.

- A provider waits for `ann` too, so a session that never annotates does not load ann for opening a diff. It is in place before the first annotation, since loading `ann` loads it when the package is already there.
- `ann-claude-code.el` waits only for `claude-code-mcp`, since a session can call `annotate` before the user has annotated anything.
- `magit` is a trigger every Magit buffer passes: the files behind `magit-diff-dwim` or `magit-show-commit` do not load it, but the functions that set up Magit's buffers require it before making one (measured).

## Diffs

`ann-diff.el` is the provider for `diff-mode`, and `ann-magit.el` for Magit's status, diff and revision buffers. Each finds a buffer's hunks its own way, and both snap regions to a hunk and locate them with the code in `ann-diff.el`, which needs nothing but `ann` since `diff-mode` is built in. Measurements are from Magit 20261005 and git on Emacs 31.1.

An annotation made in a diff belongs to the diff buffer, since removed lines exist nowhere else.

**Capturing.** A region in a diff is snapped to whole lines and must lie within one hunk (`ann-anchor-region`). Its snapshot is the diff lines themselves, prefixes included. `ann-add` deactivates the mark, which matters in Magit: a region inside a hunk is Magit's partial-staging selection, so `s` right after annotating would otherwise stage only those lines.

**Magit's hunks** are read from its sections rather than its text: a hunk section's `from-range` and `to-range` number its sides, and its parent file section's value names the file. The provider specializes on `magit-mode` and answers in status and diff buffers (revision, stash and merge-preview buffers derive from `magit-diff-mode`); other Magit buffers get the defaults.

**Refreshing.** Both kinds of buffer are rebuilt, so after each rebuild the provider has `ann-refresh` find their annotations' diff lines again ([`architecture.md`](architecture.md#rebuilt-buffers)):

- **Magit:** `magit-refresh-buffer-hook` runs in each Magit buffer after each refresh, after Magit has restored point, and also when the buffer is created. That is where `ann-magit.el` calls `ann-refresh`.
- **`*vc-diff*`:** `ann-diff.el` calls it from `vc-diff-finish-functions`, which runs once the diff is complete, after its text swap.

Magit's section identity cannot replace the search: a hunk's ident contains its `@@` ranges, so it changes as soon as the file is edited or the hunk is staged.

The tests run this on real git output, in `diff-mode` and in `magit-status` buffers. Annotated added, removed and modified lines are found again:

- after lines are added above them;
- after staging, in the staged changes;
- inside a collapsed file section;
- in their own hunk or file, when the rebuild brings identical lines from another nearer, or edits the line above them while another has the same lines.

An annotated line that was itself edited is outdated, and current again once the diff shows it as it was.

**Reused buffers.** Magit uses one revision buffer per repository for every commit it shows, and one diff buffer for every range. Measured: showing another commit keeps the same buffer object and runs the refresh hook, which would look for the first commit's annotations in the second's diff. `ann-magit.el` therefore locks such a buffer with `magit-toggle-buffer-lock` when it gets its first annotation, so it keeps its commit or range and Magit opens another buffer for the next one (tested). It does not when another buffer is already locked to the same value, since locking would then kill this one. The status buffer always shows the same repository and needs no lock.

**Collapsed sections** keep their text, hidden (measured in the status buffer), so their annotations are found again. An annotation inside a collapsed section is hidden with it.

**Accepted failures.**

- A note takes identical lines elsewhere in the buffer when its own diff lines are gone, or lost more of the lines around them than those did ([`architecture.md`](architecture.md#rebuilt-buffers)): a `+}` in another hunk, say, or in a Magit status buffer another file's.
- A line git re-aligns, from added to context or back, is outdated, since its snapshot is the diff line with its prefix.
- Regions spanning hunks, combined (`@@@`) diffs and binary diffs are not supported.

**Killing.**

- Magit's `q` buries its buffer, and only `C-u q` kills it, so a review in `magit-status` survives leaving it.
- Killing the buffer deletes its annotations, as for any buffer, and `magit-status` then makes a new buffer (measured), which starts without any.
- Unlocking a locked buffer kills it when an unlocked one already exists.

**Export.** The location is the file and the line on the region's side, each side's lines numbered from the hunk's `@@` header: `lisp/ann.el:40 (new)`, or `(old)` for removed lines. The file is looked for from the buffer's directory up, since git names files from the repository's root while `*vc-diff*` may run in a subdirectory, and is named through `ann-location-file-name` like any other; a file that is not found keeps the diff's name. The quoted snapshot is the diff lines themselves, prefixes included, in a `diff` fence, the interleaved format github-review showed a model reads directly.

**The list** numbers a diff's lines as a location does (`ann-anchor-line-numbers`): a line of a hunk by its number on the new side, or on the old side when it was removed, and a header line not at all.

## claude-code.el

`ann-claude-code.el` defines the author `claude`, labeled `Claude` and colored halfway between `ansi-color-red` and `ansi-color-yellow`, an orange in every theme, and registers two MCP tools through `claude-code-mcp-make-tool`, each a thin wrapper over the public API:

| Tool          | Arguments                                | Does                                                                                        |
|---------------|------------------------------------------|---------------------------------------------------------------------------------------------|
| `annotations` | —                                        | returns the export of the current annotations in scope, with their ids and authors          |
| `annotate`    | `file`, `start_line`, `end_line`, `text` | annotates those lines of the file's buffer as `claude`, visiting the file if no buffer does |

The catalog's argument types are strings and booleans, so line numbers travel as strings. The scope of a tool call is the calling session's directory, `claude-code--mcp-session-cwd`: the annotations whose buffer's `default-directory` lies inside it — file buffers of the project, and its Magit, compilation or shell buffers — so two sessions on two projects see only their own. A call under an id claude-code.el does not know is refused rather than given the directory of whatever buffer is current. An annotation whose text is edited, by the session or by the user, is outdated and leaves the export.

`annotations` and `annotate` both name files relative to the session's directory, `annotations` by binding `ann-location-directory`, so a location passes back unchanged wherever the projects lie under that directory. A diff's location names the file the diff changes, so passing it back annotates that line of the file. `annotate` refuses a file outside the scope, whose annotation the session could then not see, and a file that does not exist, and does not leave visited a file it visited for an annotation it could not make.
