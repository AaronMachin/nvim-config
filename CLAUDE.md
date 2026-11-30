# Rules for this repo

## Works on macOS and Linux

Everything in this config has to work on both macOS and Linux.

- Keys: no Cmd-only shortcuts. A key has to reach nvim on both, so use Ctrl, Ctrl+Shift or Ctrl+Opt (Ctrl+Alt on Linux) combinations. Terminal apps keep many Cmd keys for themselves (Warp's own palette is Cmd+Shift+P).
- Commands: no macOS-only flags or tools (`sed -i ''`, `pbcopy`, `open`, BSD `stat` or `date` flags) without a Linux branch, and the other way round. Prefer doing it in Lua (`vim.uv`, `vim.fn`) over shelling out.
- Paths: build them from `vim.fn.stdpath`, `vim.fn.expand "~"` or `$HOME`, never `/Users/…` or `/home/…`.
- When something can only work on one, say so in the README next to the feature, with what to do on the other.

## Tests

- Run them with `make test`, or `make test FILE=tests/<name>_spec.lua` for one file. It isolates nvim's data, state and cache folders, so your live state (saved tabs, settings, grepmask, sessions) is never touched. Never run headless nvim against the real `~/.local/share/nvim`, and never delete or overwrite anything there.
- Every change gets a test in `tests/<module>_spec.lua`, using the helpers in `tests/helpers.lua`. A new spec file gets a row in `tests/README.md`.
- `claude`, `gh` and other outside tools are guard scripts in tests: put a fake first on `PATH` (`H.fake_bin`, `H.script`) when a test needs one.

## Changes reach the live nvim only on restart

Never reload modules or run code in the running nvim to try a change. Say it needs an nvim restart. Reading the live nvim's state (through `$NVIM`) is fine.

## Commit and push

Commit each piece of work and push straight away; this repo always pushes. Commit messages are one plain sentence saying what changed for the user ("Find a tab by its number, its name or what was said in it"), no prefixes, with the reason in the body when it isn't obvious.

## Tabs never rearrange themselves

Adding information on its own is fine: an emoji, a colour, a label the small Claude picks. Moving, folding, sorting or renaming tabs on their own isn't, unless A has asked for that exact behaviour. Offer it as a key instead. Anything A sets by hand (a mark, a group) stays until A changes it.

## Keys are shown where they're used

Every keybinding has to be easy to discover: show it in the UI where it does something (a hint line, a popup, a chip, a title, a row's key column), not only in the README. A new key with nowhere on screen that names it isn't finished.

## Writing

- Every feature gets a line in the README's section for it, saying what it does and which keys, in plain UK English, no em dashes.
- Each module opens with a comment saying what it does from the user's side, and functions get a short comment saying what they're for. Explain the why where it isn't obvious.
- Lua is formatted with `stylua` (`.stylua.toml`: 2 spaces, 120 columns, double quotes, no call parentheses for single string or table arguments).

## From a Claude tab

When running in a tab of the floating terminal, offer a file for A to look at with `bin/floatterm-offer <path>`, never `nvim --remote-tab`, and flag something A needs to see with `bin/floatterm-look "<line>"`. The `floatterm` skill has the details.
