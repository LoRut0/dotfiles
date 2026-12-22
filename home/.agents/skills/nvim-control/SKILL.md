---
name: nvim-control
description: >-
  Open or control terminal Neovim through nvim-ctl. Use for requests to launch nvim
  in Zellij, arrange workspace folders, show files, diffs or review findings in the
  editor, or prepare a persistent Arc PR worktree for Neovim alongside a review.
  Открой nvim, добавь папки в workspace, покажи замечания в редакторе, подготовь
  окружение для PR. Ordinary code edits or a review alone do not request editor control.
---

# Neovim control

Run `nvim-ctl --help` for syntax. Use `--json` for results and check the exit code.
This CLI uses local RPC. Run on the editor's host with its user account and Neovim profile.

## Choose the editor

- From the embedded Codex chat, omit the target to operate on the parent. From elsewhere
  the default match is the caller's exact cwd against editor cwd or workspace roots.
- Use `nvim-ctl --json list` and `nvim-ctl --json --target PID status` to disambiguate.
  A directory, name or PID can select a target. If several fit the request equally, ask.
  A busy editor can time out. Inspect the result before repeating a command.
- For a new editor run `nvim-ctl --json launch "$dir" --name task`. This opens a new
  tab in Codex's Zellij session. The same default applies to PR open and resume.
  If the session is unavailable or ambiguous, report it. Only use `--zellij window`
  for a requested separate macOS window or `--zellij auto` for an explicitly allowed
  window fallback. Keep the returned PID for later calls.
  Editors started before installation need a restart for discovery. Don't quit them.

## Work in an editor

Paths resolve against the editor cwd. Prefer absolute paths. Examples use a shell array.

```bash
ctl=(nvim-ctl --json --target "$pid")
"${ctl[@]}" workspace set "$service" "$library"
"${ctl[@]}" open "$service/src/handler.cpp:128"
"${ctl[@]}" open "$service/tests/test.py:21" --vsplit
"${ctl[@]}" explorer
"${ctl[@]}" reveal "$library"
```

`workspace set` replaces roots in memory. Use `workspace add DIR` or `workspace remove DIR`
for incremental changes. An existing saved workspace requires explicit intent to edit
the file and `--persist`. Use `workspace open FILE` or `workspace save FILE` on request.
Never silently switch the user's active workspace to work around a write refusal.

For a guided tour, send an ordered JSON array to `quickfix load --stdin --title "Codex"`.
Each entry has `path`, 1-based `line`, optional 1-based byte `column`, and `text`.
This creates a new list. Mention `:copen`, `]q` and `[q`. Do not replace modified buffers
or automate keystrokes to dismiss dialogs.

## Arc PR environment

Use this workflow only when asked to open a PR in Neovim. Coordinate with the requested
review skill. Keep its temporary mounts separate. The parent agent owns this environment.
Resolve `helper` to the absolute path of `scripts/review.py` beside this SKILL.md.
Run it from a normal mounted Arc checkout outside the review worktree.

1. Reuse the review's exact PR ID, iteration, diff set ID, base and merge. If needed, use
   `ya tool arcanum pr diffs --id "$pr" --json` for iteration mapping and
   `pr active-diff --id "$pr" --json` or `pr diff-info --diff-id "$diff_id" --json`.
   Confirm the PR ID. An iteration number differs from a diff set ID. If the merge
   revision is missing or conflicted, report this and keep the review independent.
2. Inspect `arc diff --name-only "$base" "$merge"` from the checkout root or use the
   review's file list. Group changes by service, library, tests and schema directories.
   Include relevant dependencies. Use existing parents for deletions. Avoid the whole
   monorepo. Choose the main service first and a meaningful surviving changed file.
3. Start the editor as soon as the snapshot and roots are known. Supply checkout-relative
   paths. Repeat `--folder` as needed. Omit `--file` for deletion-only changes.

```bash
python3 "$helper" open --pr "$pr" --iteration "$iteration" --diff-id "$diff_id" \
  --base "$base" --merge "$merge" --folder "$service" --folder "$library" \
  --file "$changed_file"
```

The helper creates a leased, hook-free worktree at merge, verifies HEAD and pins the
editor's diff to base. Use `diff changes` for the workspace changes picker. Later
`python3 "$helper" list` shows saved metadata and `resume pr-12345678-i3` restores the
initial workspace. Keep this numeric name for the same snapshot. Use a new iteration
for a new diff. If setup fails, inspect the saved record and `arc-wt list --porcelain
--verbose NAME` before retrying. Do not reset a checkout or steal a lease.

**Optional clangd setup.** Only on explicit request to run arc-compdb or regenerate the
database, observe the user's build approval rules. It invokes ya make. Once the editor
is open, run
`python3 "$helper" compdb "$name" "$target"` with the review name and the exact
checkout-relative directories requested, each containing ya.make. Keep working on
the review while it runs. The helper calls arc-compdb sequentially, then restarts
clangd if C/C++ buffers are open. Compare `generated` with `active` before claiming
that clangd has attached. With no C++ file open, selection happens on first use. Report partial failures without closing the editor or abandoning review.

**Results.** When reviewing together with an editor, send confirmed findings as a
quickfix list named for the PR and iteration. Verify the same instance and revision,
map files under the review worktree and check line numbers against local edits.
Keep deleted lines, stale positions and uncertain findings in chat. Skip empty lists.
Do not publish to Arcanum.

**Cleanup.** The workspace is temporary in memory. The worktree survives closing the
editor. Only on explicit request, check for unsaved buffers and other users of the mount
(including terminals and editors outside discovery), then run
`python3 "$helper" remove pr-12345678-i3` from outside it. Respect refusals. Never
force removal, discard work or invoke bulk cleanup.
