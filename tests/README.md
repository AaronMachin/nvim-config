# Tests

Specs for the modules in `lua/`, run headless with plenary.nvim's busted.

```sh
make test                              # every tests/*_spec.lua, side by side (~10s)
make test FILE=tests/notes_spec.lua    # one file
```

`tests/run.sh` does the work. Plugins come from the real lazy folder (`~/.local/share/nvim/lazy`, or `NVIM_TEST_LAZY`); nothing is installed.

## What's isolated

Each run makes a throwaway folder and deletes it afterwards:

- `XDG_DATA_HOME`, `XDG_STATE_HOME`, `XDG_CACHE_HOME` and `TMPDIR` point into it, and `tests/minimal_init.lua` refuses to start if they don't. It doesn't run `init.lua` (lazy.nvim and base46's cache would want the real data folder): it puts `lua/` and the plugins the modules use on the runtimepath.
- Each test (`H.isolate()` in `tests/helpers.lua`) points the floatterm settings file, `vim.g.floatterm_placement_dir`, `vim.g.floatterm_tabs_dir`, grepmask's `state_path`, the worktrees sessions folder and the notes folder at a fresh temp folder, and cds into a fresh start folder.
- `claude`, `gh`, `docker`, `lazygit`, `sail` and `phpstan` are guard scripts first on `PATH`: if anything runs one, the run fails and says what ran. Specs that need one put their own fake first on `PATH` (a fake `claude` for Claude's notes and restore, `php` for routes, `gh` for the GitHub link, `vendor/bin/sail` in a fixture for PHPStan).
- git uses a config of its own (`GIT_CONFIG_GLOBAL`, no system config), so your hooks and signing don't apply. Repos are built per test from a bare "origin" in the temp folder.
- Terminal tabs run `sleep` (the default shell is a script that runs `sleep`), and are stopped after each test.
- The run fails if `~/.config/nvim/.nvim` appears.

Restore and the remembered placement need a fresh nvim per case, so those specs start a child nvim (`H.child`) with the same isolation.

## Files

| File | Covers |
| --- | --- |
| `floatterm_spec.lua` | settings, tab records and events, placements (docked, box, full, split), moves, tab bar and notes room, previous/next/move tab, force-close, unwrapped copy |
| `groups_spec.lua` | tabs under a parent: `g` and loops refused, the tree in both bar layouts, `za`, next/previous and moves, group headings, the `.superpowers` suggestion (owner from a transcript, asking once, a new group), WORKSTREAMS and "part of" in the large view, saving and restoring the links |
| `tabbar_spec.lua` | the bar's lines down the left and along the top, fitting and truncating, Claude's summary under the bar (follows the selection, the setting, the top bar's second row), labels on tabs (drawing, d, t, your own, the settings list), the bookmark, the key hints popup (follows the selection, goes on leaving the bar) |
| `config_page_spec.lua` | a row per setting, changing values with the page's keys |
| `finder_spec.lua` | the palette on Ctrl+Opt+p: rows in order with nothing typed (open tabs, actions, closed sessions, the button last), row text, a number or A number first, every word, transcripts of open tabs and closed sessions, the title naming the tab actions apply to (or no tab), going to a tab, the button starting an Ask with what you typed, a closed session whose folder is gone, the keys, the Tabs, Sessions and Decisions filters and their Alt keys, decision rows, their preview and Enter |
| `numbers_spec.lua` | tab numbers and A numbers for Asks |
| `asks_spec.lua` | Asks: a Claude tab under the Asks heading at the top, in the asking tab's folder, its arguments and system prompt (decisions included), folding as you come and go, unread Asks kept in view, telling it to offer the tabs it finds, the heading going with the last Ask, closing 4 hours after the last answer and keeping one with p, remembering it, and `bin/floatterm-goto` |
| `actions_spec.lua` | the palette's action list: which actions apply to which tab (Keep only on an Ask, Delete group only on a group you made, none that need a tab without one), close by its other words and asking first for a Claude tab, Go to Asks, marks, rename, move, new group, Ask Claude with typed text, a new Claude tab |
| `menu_spec.lua` | `<leader>o` keys and their descriptions with shortcuts, the panel |
| `claude_spec.lua` | hook events to record fields, which Claude a tab listens to |
| `claude_notes_spec.lua` | drawing the dossier (widths, columns, folds, no emoji, a narrow column), a summary for every Claude tab, its plain-text copy, older shapes, redaction, reading the turn, the run's guards, the badges, bar, pills, headings, link and plan colours as highlight spans, WORKSTREAMS and part of |
| `notes_spec.lua` | paths, opening and closing (Ctrl+Shift+e, twice to close), Ctrl+Enter to the terminal, the notes path script and skill link, captures without opening (into notes another nvim changed too), notes never deleted for you, Claude's sheet reloading, Claude's pop-up, the dossier in the pane and the large view (Tab, Enter, `d`/`t`, clicks, fold state per note), sharing with another nvim, the picker's filtering |
| `overview_spec.lua` | the Claude overview's order, row text, preview and the link Ctrl+o opens, children grouped under their parent |
| `decisions_spec.lua` | decisions waiting per tab from the decisions mod's files (states, sections, sessions, new and answered, no mod), and every decision listed for the palette (waiting first, newest first, no replay folders, read again only when changed) |
| `remote_spec.lua` | files offered in a pop-up (straight away or on arriving, each choice, several in turn, keys ignored as it appears), tabs and closed sessions offered from an Ask (go, open, stay), tabs opened from a tab (under, beside, Claude with its prompt), bin/floatterm-offer, bin/floatterm-offer-tab and bin/floatterm-tab |
| `restore_spec.lua` | saved sets per nvim, saving, migration, the picker, another nvim's tabs, the 10-set cap |
| `sessions_spec.lua` | closed Claude sessions read from transcripts (newest first, title from the summary or first prompt, leaving out open tabs, subagents and replay folders, marking Asks) and reopening one with `claude --resume`, an Ask with its system prompt again |
| `grepmask_spec.lua`, `testrun_spec.lua`, `git_spec.lua` (gitkeys, pins), `phpstan_spec.lua`, `dbkeys_spec.lua`, `laravel_spec.lua`, `worktrees_spec.lua`, `localenv_spec.lua` | the smaller modules |

`fixtures/laravel` is a small Laravel-shaped project for the routes spec; it's copied to the temp folder before use.
