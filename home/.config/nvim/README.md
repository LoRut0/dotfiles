# 💤 LazyVim

A starter template for [LazyVim](https://github.com/LazyVim/LazyVim).
Refer to the [documentation](https://lazyvim.github.io/installation) to get started.

Markdown and MDX buffers show their source markup, including code fences and
inline delimiters. Markdown rendering and syntax concealment are disabled.

## Search

The leader key is `\`.

| Shortcut | Search scope |
| --- | --- |
| `\sg` | Search workspace files on disk with ripgrep, including saved edits and new, non-ignored files. |
| `\sG` | Search indexed trunk with `ya grep --remote` in each Arcadia workspace folder. |
| `\sA` | Enter an Arcadia directory to search on trunk. The prompt starts at the checkout root. Accept it to search all of Arcadia, or enter a subdirectory. |

Workspace folders come from `:WorkspaceOpen` or `:WorkspaceAdd`. With no
active workspace, `\sg` and `\sG` use the current window's working directory
(`:pwd`). To search locally from an Arcadia mount, select a service or library
folder. Local search skips the mount root.

Inside Arcadia, `\/` searches trunk at the project root (`:LazyRoot`).
Word and file searches also use the checkout's `ya grep --remote`. Each
remote query returns up to 1,000 results. Opening a result opens the file
in your checkout.

File search (`\ff` for cwd, `\fF` or `\<Space>` for the root) waits for a
query instead of scanning the checkout. Type a path fragment; space-separated
fragments match in order.
Outside Arc checkouts, the usual Snacks search backends remain in use.

When saving Python, C/C++, Go, YAML, or JSON files inside an Arc checkout,
Neovim runs that checkout's `ya style` on the buffer before writing it. This
uses the normal LazyVim autoformat toggle and keeps the edited file in sync
with what is saved.

## Explorer

`\e` opens the selected workspace folders, or the current working directory
when no workspace is active. `\E` opens the project root. Both shortcuts
expand the tree to the file in the focused editor and select it. If the file
is outside the view's roots, the sidebar opens at its containing directory for
that invocation. Press the same shortcut again to close the sidebar.

In Arcadia, the tree marks files reported by `arc status`, including staged
changes and untracked files. Collapsed folders show a marker when they contain
changes. Use `]g` and `[g` to jump between changed files, or `u` to refresh
after running Arc commands in another terminal.

- `:WorkspaceAdd /path/to/folder` adds a folder. The first addition starts a
  temporary workspace for the Neovim session. Omit the path for a prompt with
  directory completion.
- `:WorkspaceSave ~/workspaces/example.code-workspace` saves a temporary workspace.
- `:WorkspaceOpen ~/workspaces/example.code-workspace` opens a saved VS Code
  workspace. Neovim reads its local folder entries and their display names.
- `:WorkspaceRemove` lets you select a folder to remove from the workspace.
  For a saved workspace, adding and removing entries updates its `folders`
  array on disk.
- `:WorkspaceClose` closes the active workspace.

The sidebar opens files using their original paths. Workspace commands keep
Neovim's working directory separate, so clangd can select each service's
compilation database by file path.

Press `/` to filter the tree, then `Enter` to focus the results. Use `n` and `N`
to jump to the next or previous match. Use `j` and `k` to move through every row.
The query remains active while you expand or collapse directories with `l`/`h`
or `Enter`, and while you open files. Press `/` again to edit the query.
Press `Esc` in the search field or in the filtered results to hide the field,
clear the filter, and keep the cursor on the same file or folder in the tree.

## Codex

In terminal Neovim, install the Codex CLI on the machine running Neovim.
`\ax` opens or hides the Codex split on the right, including from the chat
prompt. Hiding the split keeps the session running. If the chat is visible in
another tab, `\ax` focuses it there. `:Codex` opens the chat in
Neovim's current working directory (`:pwd`) or shows the existing session.
`\ab` adds the current file, and visual `\as` adds the selected line range.
Both use `:CodexHere`.

With Codex Vim mode enabled, press `Esc` once, then `Ctrl+w` followed by
`h`, `j`, `k`, or `l` to focus the neighboring Neovim window. Use `Ctrl+w p`
to return to the previous window. The chat stays visible. In Insert mode,
`Ctrl+w` keeps its Codex word-deletion behavior.

In Codex Normal mode, `:` opens the Neovim command line. Use `:q` to close
the chat split and `\ax` to reopen it. In Insert mode, `:` types a colon.

This prototype recognizes the live `Vim: Normal` footer. If Codex hides it
or a layout change makes it unrecognizable, Codex receives the keys.

In VS Code, the same shortcuts use the Codex extension (`openai.chatgpt`).
`\ax` opens its sidebar, `\ab` adds the current file to the chat, and visual
`\as` adds the selected line range. Select code with `v` or `V` and type
`\as` without leaving Visual mode.

## OpenAPI

OpenAPI YAML and JSON files support `gd` on a `$ref` value. The OpenAPI
navigator follows both local `#/components/...` pointers and relative links to
other files, including shared `docs/yaml/definitions.yaml` schema files,
alongside the existing YAML language server. Use `Ctrl+O` to jump back after
following a definition.

In terminal Neovim, `:LspRestart` restarts the language servers attached to the
current buffer; `:LspRestart yamlls` restarts a named client. It is an alias
for Neovim 0.12's `:lsp restart` command.

## Changes

The bottom-left statusline shows the Git or Arc branch just after the mode.
It follows the active file, the folder in Explorer, or the Codex working directory.

When you open a text file in Arcadia, the gutter marks added, changed, and
deleted lines relative to the current branch's `HEAD`. Signs update as you
type and include staged changes. New, untracked files show added lines.
Use `]h` and `[h` to jump between changes.

Press `\ug` to open the **Git / Arc** UI group. `\ugs` toggles Git gutter
signs and `\ugo` toggles the inline diff overlay in an Arc buffer.
Indent guides are available under `\u|`.

`\gs` shows changes in the workspace or current checkout as a folder tree by
default. Press `t` to switch between the tree and a flat list. Neovim remembers
the view for the session. In the tree, `Enter` expands or collapses a folder.
Press `/` to search by path, including files inside collapsed folders.
Use `\ugb` to toggle comparison with the merge base against `trunk` in
Arcadia or the default branch in Git. Use `\ugr` to choose a revision.

Press `c` to mark a file as reviewed or clear its mark. On a folder, `c`
marks all changed files inside it, including files hidden by a filter or fold.
Press it on a fully reviewed folder to clear those marks. A check mark (✓)
shows a completed file or folder, and ◐ shows a partially reviewed folder.
The title counts reviewed files out of all changed files in the comparison.
Marks last for the Neovim session and are tracked separately for each checkout
and comparison base. Refreshing or reopening the picker clears a file’s mark
if its status, size, or modification time changed.

Move with `j`/`k` to preview changes. On a file, `Enter` or `o` opens it for
editing and `d` opens its side-by-side diff. Press `\gs` in the diff to return
to the same file in the picker. Press `r` to refresh the changes.

The Arc working view includes staged, unstaged, and untracked files. For
unstaged changes the left pane shows the index. Staged-only changes use
`HEAD`, and untracked files have an empty left pane. The working file on
the right can be edited and saved.

`\gB` shows committed branch changes. In Arcadia it opens the same picker
against the trunk merge base. In Git it opens Diffview against the default
base branch. Use `:DiffviewClose` to close Diffview.

## Surround shortcuts

In both terminal Neovim and VS Code, type `\W` followed by a surrounding
character to wrap the word under the cursor, or the selection in visual mode.
For example, `\W"` produces `"word"`. Opening brackets add padding (`\W(` →
`( word )`); closing brackets do not (`\W)` → `(word)`). The same distinction
applies to square, curly and angle brackets. Escape cancels the operation.
Existing mini.surround shortcuts (`gsa`, `gsd`, `gsr`, etc.) are preserved.

## VS Code

See the [navigation cheat sheet in Russian](VSCODE-CHEATSHEET.md) for
definitions, references, incoming calls, search, and movement shortcuts.

The same configuration supports `asvetliakov.vscode-neovim`. The installed
LazyVim automatically imports its VS Code extra when `vim.g.vscode` is set.
That extra filters out LSP, completion, formatter, debugger and UI plugins;
editing plugins such as mini.ai and mini.surround remain available.

Local overrides keep Treesitter parsing/textobjects but disable its highlighting,
indent and folds in VS Code. `config.keymaps` loads `config.vscode-keymaps` in
that mode, using the extension's clipboard instead of the terminal's OSC52.
VS Code editor settings are managed separately and are not changed here.

The leader is `\` in both modes. VS Code mappings:

| Keys | Action |
| --- | --- |
| `\y{motion}`, visual `\y` | Copy to clipboard |
| `\yy` | Copy line to clipboard |
| `\ff` | Find files |
| `\sg` | Search in files |
| `\e` | Focus Explorer |
| `\bd` | Close current editor tab |
| `\br` / `\bl` | Close tabs to the right / left in the current editor group |
| `\bo` | Close other tabs in the current editor group |
| `\bi` | Close inactive tabs across all groups, keeping each group's visible tab |
| `\ca` | Code action |
| `\cr` | Rename |
| `\cf` | Format document, or selection in visual mode |
| `\ax` | Open Codex sidebar |
| `\ab` | Add current file to Codex |
| visual `\as` | Add selected line range to Codex |

Buffer shortcuts operate on VS Code tabs and use its normal save prompts.
`\bi` uses the [VS Code tab API](https://code.visualstudio.com/api/references/vscode-api#TabGroups)
through [VS Code Neovim's asynchronous JavaScript API](https://github.com/vscode-neovim/vscode-neovim#vscodeeval_asynccode-opts)
to preserve the visible tab in every split editor group.

After changing the configuration, run **Neovim: Restart Extension** in VS Code.
Regular terminal Neovim retains its existing plugins, OSC52 mappings and
Treesitter behavior.

In VS Code, `gd` invokes VS Code's Go to Definition; the Neovim OpenAPI
navigator stays disabled there. Install the 42Crunch OpenAPI Editor extension
in VS Code to follow OpenAPI `$ref` values across YAML files.

### Which Key hints in VS Code

Install the standalone [Which Key extension](https://marketplace.visualstudio.com/items?itemName=VSpaceCode.whichkey)
alongside VS Code Neovim, on the local machine (also for Remote SSH):

```sh
code --install-extension VSpaceCode.whichkey
```

In Normal or Visual mode, press `\` and pause to see the available commands.
Pausing after a group prefix such as `\b` or `\c` opens that submenu directly.
Type the next key to select a group/action, or press Escape to dismiss the menu.
The popup uses VS Code's Quick Pick UI. Only commands supported in the current
mode appear; Visual mode includes code actions, selection formatting, copying
and adding the selection to Codex.

`vscode-whichkey.lua` builds the menus from the same mappings and descriptions
in `vscode-keymaps.lua`, including LazyVim's VS Code search/terminal aliases.
There is no separate `whichkey.bindings` JSON configuration. Navigation such as
`gd` and native Vim operators keep their existing behavior and have no popup.

Complete key sequences still execute directly in Neovim. The popup appears
after Neovim's existing `timeoutlen` (LazyVim defaults to 1000 ms in VS Code),
without adding a second delay or changing the timeout for other mappings.
After choosing `y` in the Normal-mode menu, enter a motion, or `y` to copy a line;
Visual-mode `y` copies the selection. Direct `\y{motion}` and `\yy` also work.
If Which Key is absent, complete mappings still work; pausing at a menu prefix
shows an installation reminder. Restart the Neovim extension after installation
or configuration changes.
