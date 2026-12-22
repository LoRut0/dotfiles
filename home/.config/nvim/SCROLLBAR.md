# Neovim scrollbar

Start Neovim with `nvim`. The two columns show the cursor and changes.
They sit at the right edge with wrapping enabled and in the left gutter
with wrapping disabled. In a two-pane comparison, the marks show removals
and additions between the two revisions. In an ordinary window, they show
working changes from Gitsigns or MiniDiff.

Click a change to reveal its source line or click the empty track to center
the thumb there. Dragging keeps closed folds intact. Drag back to the row
where you grabbed the thumb to restore the starting view.

## Design

- The thumb moves over the track left after subtracting its own height.
  The calculation follows [VS Code’s ScrollbarState](https://github.com/microsoft/vscode/blob/main/src/vs/base/browser/ui/scrollbar/scrollbarState.ts).
- The mouse handler remembers the grab point and the original view, following
  [VS Code’s drag handling](https://github.com/microsoft/vscode/blob/main/src/vs/base/browser/ui/scrollbar/abstractScrollbar.ts).
  Neovim requires a visible cursor, so a drag keeps it near the middle of
  the visible text.
- Change markers share a cached layer separate from the cursor. Overlapping
  marks of the same type share a Braille glyph and retain their original
  line numbers. This follows [VS Code’s overview ruler](https://github.com/microsoft/vscode/blob/main/src/vs/editor/browser/viewParts/overviewRuler/decorationsOverviewRuler.ts).

## File opening

The display-row index measures blocks of up to 256 lines. Ordinary windows
process the initial layout and large sets of markers in short batches.
Each batch aims for 2 ms and finishes the current block before yielding.
The first frame can use line numbers while Neovim measures wrapped rows.
An early drag finishes any pending height measurements for accurate positioning.
Switching files or closing a window drops obsolete work.

Edits and changes to wrap padding update the affected blocks. A global
layout change can still require measuring the whole file. Managed reviews
reuse the diff layout. Native diff panes measure synchronously to keep both
views aligned.

## Maintenance

The configuration pins `petertriho/nvim-scrollbar` to `83b7e469ecc8`.
The rendering adapter uses that revision’s layout, store and mouse interfaces.
The local `scrollbar.wrap_padding` module overrides the
[pinned upstream implementation](https://github.com/petertriho/nvim-scrollbar/blob/83b7e469ecc8275ab702d4bc5b85c40dab80c2e6/lua/scrollbar/wrap_padding.lua)
and retains its MIT notice. It skips closed folds, restores padding when
folds reopen, limits reads after backward jumps and tracks changes to
visible padding. Check these differences and interfaces when upgrading.

## Verification

Run the following checks from the dotfiles repository root. The full mouse
check uses the installed Neovim configuration and its plugins.

```sh
(
  for test in tests/test_scrollbar*.lua tests/test_diff_scrollbar.lua; do
    nvim --headless -u NONE -i NONE -n -l "$test" || exit 1
  done
  SCROLLBAR_FULL=1 nvim --headless -u NONE -i NONE -n -l tests/test_scrollbar_mouse.lua
)
```

The benchmark measures cursor events and synchronous scrollbar updates
after warmup with 50,000 lines and 3,000 synthetic Git marks. It excludes
startup and terminal drawing. Set `SCROLLBAR_LONG=1` for wrapped text.

```sh
nvim --headless -u NONE -i NONE -n -l tests/bench_scrollbar.lua
```
