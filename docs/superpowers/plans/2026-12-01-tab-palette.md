# Tab palette, Asks and groups Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Turn the tab finder into, on Ctrl+Opt+p (moved from Ctrl+Shift+t), a command palette over open tabs, closed sessions, actions and Ask tabs (Claude tabs per question that close themselves), and let A make groups in the tab bar.

**Architecture:** Small new modules beside the existing floatterm ones: `numbers` (tab and A numbers), `asks` (Ask tabs, the Asks group, expiry, history), `sessions` (closed Claude sessions), `actions` (the palette's Action rows). `groups` gains hand-made groups; `finder` becomes the palette over all of them; `tabbar`, `menu`, `restore` and `claude` get small hooks.

**Tech Stack:** Neovim Lua, Telescope (as lua/floatterm/notes and finder use it), ripgrep, plenary busted tests run by `make test`.

**Spec:** `docs/superpowers/specs/2026-12-01-tab-palette-design.md`

## Global Constraints

- Run tests with `make test` (or `make test FILE=tests/<name>_spec.lua`); it isolates live nvim state. Never touch `~/.local/share/nvim` state by hand.
- Commit after each task and `git push` (this repo always pushes).
- Every user-facing feature gets a README line in the floatterm section, in plain UK English, no em dashes.
- Never reload modules in the live nvim; behaviour is checked through tests.
- Keep test helpers in `tests/helpers.lua` (`H.isolate`, `H.sleep_tab`, `H.stub`, `H.fake_bin`, `H.script`, `H.wait`, `H.flush`).
- `remote_spec.lua` tests are known to fail on and off; a failure there alone isn't caused by this work unless it repeats in `make test FILE=tests/remote_spec.lua` three times.
- Everything must work on macOS and Linux (see `CLAUDE.md`): keys reach nvim on both, no macOS-only commands or paths.
- Not in this plan: changing `cleanupPeriodDays` in `~/.claude/settings.json` (needs A's separate OK).

## Review Focus

1. An Ask whose time runs out while A is in it, typing a follow-up: it must not close until A has left it.
2. nvim restarted with Asks open: the Asks group comes back first in the bar, each Ask keeps its A number order and its clock carries on from Claude's last answer.
3. A closed session whose folder no longer exists: Enter says so ("folder … is gone") instead of opening a tab in the wrong place.
4. Palette opened with no tab behind it (normal mode, float hidden): no tab-only Action rows, and the title says actions apply to no tab.
5. A question with quotes, `$` or newlines: it reaches Claude unchanged (argv, never a shell string).

---

### Task 1: Tab numbers and A numbers

**Files:**
- Create: `lua/floatterm/numbers.lua`
- Modify: `lua/floatterm/menu.lua:18-25` (`go_to_tab`), `lua/floatterm/tabbar.lua` (the bar's `1`-`9` keys)
- Test: `tests/numbers_spec.lua`

**Interfaces:**
- Consumes: `require("floatterm").tabs()`; a record is an Ask when `record.ask == true`; the Asks group heading is the record with `uid == "asks"`.
- Produces:
  - `numbers.label(record) -> string|nil`: `"23"`, `"A2"`, or nil for the Asks heading.
  - `numbers.find(text) -> record|nil`: `"23"`, `"a2"`/`"A2"`.
  - `numbers.all() -> { [record] = label }`.

- [ ] **Step 1: Write the failing tests** in `tests/numbers_spec.lua`:
  - `it("numbers tabs from 1 in bar order, skipping Asks")`: 3 tabs, then mark tab 2 `ask = true` with `ft.update`; assert labels `"1"`, `"A1"`, `"2"`.
  - `it("numbers Asks A1, A2 in bar order, oldest first")`: two asks → `"A1"`, `"A2"`.
  - `it("finds a tab by number or A number, any case")`: `numbers.find("2")` is the third tab, `numbers.find("a1")` the Ask, `numbers.find("9")` nil.
  - `it("gives the Asks heading no number")`: a group record with `uid = "asks"` via `ft.new_group { label = "Asks", uid = "asks" }` → `numbers.label` nil, and the tab after it is `"1"`.
- [ ] **Step 2: Run** `make test FILE=tests/numbers_spec.lua`; expect failures (module missing).
- [ ] **Step 3: Implement `lua/floatterm/numbers.lua`** (one pass over `tabs()`, two counters). Then make `menu.go_to_tab(n)` and the bar's `1`-`9` use `numbers.find(tostring(n))`.
- [ ] **Step 4: Run** `make test FILE=tests/numbers_spec.lua` and `make test FILE=tests/menu_spec.lua`; expect PASS.
- [ ] **Step 5: Commit** "Number tabs past the Asks, and Asks as A1, A2" and push.

### Task 2: Groups you make

**Files:**
- Modify: `lua/floatterm/groups.lua` (`tidy`, `pick_parent`, new functions), `lua/floatterm/tabbar.lua` (`close_selected`, key popup text), `lua/floatterm/restore.lua` (save and reopen `made_by`), `README.md`
- Test: `tests/groups_spec.lua`

**Interfaces:**
- Consumes: `ft.new_group(opts)`, `ft.remove_tab(buf)`, `groups.set_parent(buf, parent_buf)`.
- Produces:
  - `groups.new_group_for(buf, name) -> group_buf|nil`: a heading with `made_by = "you"` placed where `buf` was, `buf` under it.
  - `groups.delete_group(group_buf) -> boolean`: its children move up a level (to the heading's parent, or none), then the heading goes.
  - Group records may carry `made_by` (`"you"` or `"asks"`); `tidy` keeps an empty heading with `made_by == "you"`.

- [ ] **Step 1: Write the failing tests** in `tests/groups_spec.lua`, new `describe("groups you make")`:
  - `it("puts the tab under a new group named as you typed, where the tab was")`: tabs a, b, c; `new_group_for(b, "PR watches")`; tab order is a, heading, b, c; `b.parent_uid == heading.uid`; heading label `"PR watches"`.
  - `it("offers n for a new group from g")`: `H.answer_input("n", "PR watches")` then `groups.pick_parent(b)`; same result as above.
  - `it("keeps a group you made once it's empty, but not an automatic one")`: close b's job, `H.wait` for it to go, run `groups.tidy()`; your heading is still there with 0 children; a heading made with plain `ft.new_group` and emptied goes.
  - `it("deletes a group and moves its tabs up a level")`: heading under tab a with b under it; `delete_group(heading)`; b's parent is a; heading gone.
  - `it("keeps made_by over a restart")`: in `tests/restore_spec.lua`, save and restore a hand-made empty group; it comes back with `made_by == "you"`.
- [ ] **Step 2: Run** `make test FILE=tests/groups_spec.lua`; expect the new tests to fail.
- [ ] **Step 3: Implement.** `pick_parent`'s prompt becomes "Put <name> under tab number (0 for none, n for a new group): "; `n` asks "New group name: ". In the bar, `x` on a heading with `made_by == "you"` calls `delete_group` (no confirm; the tabs stay); `r` already renames by `label`. Restore saves and passes `made_by` like `label`. README: one line on `g` then `n`, `r` and `x` on a heading, and empty groups staying.
- [ ] **Step 4: Run** `make test FILE=tests/groups_spec.lua` and `make test FILE=tests/restore_spec.lua`; expect PASS.
- [ ] **Step 5: Commit** "Make groups yourself from g, and keep them when empty" and push.

### Task 3: Ask tabs and the Asks group

**Files:**
- Create: `lua/floatterm/asks.lua`, `bin/floatterm-goto`
- Modify: `lua/floatterm/groups.lua` (`tree_order`: the Asks heading first among roots), `lua/floatterm/remote.lua` (`go_to(uid)`), `lua/floatterm/restore.lua` (save `ask`, `ask_answered_at`, `ask_kept`), `lua/floatterm/tabbar.lua` (call `asks.sync_fold` when the bar selection moves)
- Test: `tests/asks_spec.lua`

**Interfaces:**
- Consumes: `agent.open(dir, { argv, label, show })`, `groups.set_parent`, `numbers.all()`, `finder.entries()` for each tab's name and summary.
- Produces:
  - `asks.start(question, from_record|nil) -> buf`: opens the Ask and focuses it.
  - `asks.group() -> record|nil`, `asks.is_ask(record) -> boolean`.
  - `asks.sync_fold(selected_record|nil)`: unfolds the Asks group when `selected_record` (or the tab showing) is the heading or an Ask; folds it otherwise.
  - `asks.history() -> { { session_id, title, cwd, asked_at } }`, kept in `stdpath("data") .. "/floatterm-asks.json"` (field `asks.history_path` so tests can move it).
  - `asks.prompt_for(question, from_record) -> string`: the appended system prompt.
  - `remote.go_to(uid) -> "ok"|""`; `bin/floatterm-goto <uid>` calls it the way `bin/floatterm-look` calls `look.flag`.

- [ ] **Step 1: Write the failing tests** in `tests/asks_spec.lua` (fake `claude` on PATH with `H.fake_bin` + `H.script` that writes its argv to a file and sleeps):
  - `it("opens a Claude tab under Asks at the top, in the asking tab's folder")`: tabs a, b (cwd `dir`); `asks.start("where's the spec?", b)`; `ft.tabs()[1].uid == "asks"`, the new tab is its child, `record.ask == true`, `record.cwd == dir`, and you're in it (`ft.current_buf()`).
  - `it("passes the question and the system prompt as arguments untouched")`: question `'it said "$HOME"\nand more'`; the recorded argv contains it exactly once as the last argument, and contains `--append-system-prompt` and `--add-dir` followed by `~/.claude/projects` expanded.
  - `it("lists every tab with its number and uid in the system prompt")`: `asks.prompt_for("q", b)` contains `"23"`-style lines for each tab with `uid:` and `floatterm-goto`.
  - `it("folds Asks unless you're on it or in an Ask")`: two Asks; `asks.sync_fold(tab_a)` → heading `children_folded == true`; `asks.sync_fold(heading)` → false; focusing an Ask → false.
  - `it("removes the Asks heading when the last Ask closes")`.
  - `it("remembers an Ask once its Claude has a session")`: `ft.update(ask, { session_id = "s1" })` then the Stop hook via `claude.apply(record, { hook_event_name = "Stop" })`; `asks.history()[1].session_id == "s1"` and its title is the question.
  - `it("takes you to a tab by uid from floatterm-goto")`: run `bin/floatterm-goto <uid>` as `look_spec.lua` runs `floatterm-look`; you're on that tab.
- [ ] **Step 2: Run** `make test FILE=tests/asks_spec.lua`; expect failures.
- [ ] **Step 3: Implement.** The heading is `ft.new_group { label = "Asks", uid = "asks" }` with `made_by = "asks"` (goes when empty). The Ask's argv: `{ "claude", "--append-system-prompt", asks.prompt_for(q, from), "--add-dir", <projects dir>, q }`; label is the question cut to 30 characters. The system prompt says, in plain words: it's in a tab of A's nvim terminal to help A find their way around their sessions and work; the tab list (number or A number, uid, name, folder, summary title, transcript path); closed sessions are the `.jsonl` files under `~/.claude/projects`; read transcripts and use gh and git to check PRs and branches but change nothing; run `<repo>/bin/floatterm-goto <uid>` to take A to a tab when asked. On the Stop hook (lua/floatterm/claude.lua) for an Ask: set `ask_answered_at = os.time()` and call `asks.remember(record)`. In the bar, `FloatTermLook`-style hooks are not needed: call `asks.sync_fold(selected_record())` from the bar's CursorMoved handler and on `FloatTermTabChanged`.
- [ ] **Step 4: Run** `make test FILE=tests/asks_spec.lua`, `make test FILE=tests/groups_spec.lua`, `make test FILE=tests/restore_spec.lua`; expect PASS.
- [ ] **Step 5: Commit** "Ask Claude in a tab of its own, under Asks at the top" and push.

### Task 4: Asks close themselves, and keeping one

**Files:**
- Modify: `lua/floatterm/asks.lua`, `lua/floatterm/settings.lua` (setting `ask_hours`, default 4), `lua/floatterm/config_page.lua` (show it), `lua/floatterm/tabbar.lua` (second line, `p` key, key popup), `README.md`
- Test: `tests/asks_spec.lua`, `tests/tabbar_spec.lua`

**Interfaces:**
- Consumes: Task 3's records (`ask`, `ask_answered_at`, `ask_kept`).
- Produces:
  - `asks.time_left(record, now) -> seconds|nil` (nil when kept, not done, or no answer yet).
  - `asks.tick(now)`: closes every Ask whose time is up and that isn't held (below). Run by a 30-second `vim.uv` timer started in `asks.setup()`.
  - `asks.toggle_keep(buf)`.

- [ ] **Step 1: Write the failing tests:**
  - `asks_spec`: `it("closes an Ask 4 hours after Claude's last answer")`: `ask_answered_at = now - 4*3600`, status `"done"`, not showing → `asks.tick(now)` closes it (`H.wait` for the tab to go).
  - `it("holds an Ask while Claude works, while it waits on you, or while it's on screen")`: three Asks out of time with status `"working"`, `"needs_you"`, and one `"done"` that `ft.window()` shows → none close; hide the float, `tick` again → the on-screen one closes.
  - `it("never closes a kept Ask, and starts the clock again when you let it go")`: `toggle_keep` → survives `tick`; `toggle_keep` again sets `ask_answered_at = now` and `ask_kept = nil`.
  - `it("uses the ask_hours setting")`: `settings.set("ask_hours", 1)` → closes after 3600 s.
  - `tabbar_spec`: `it("shows when an Ask closes, yellow in its last 15 minutes, and 📌 when kept")`: bar text has `"closes in 1h 10m"` at 70 minutes left, its highlight is `FloatTermNeedsYou` at 10 minutes left, and a kept Ask shows `"📌"` and `"kept"`.
- [ ] **Step 2: Run** both spec files; expect the new tests to fail.
- [ ] **Step 3: Implement.** Time format: `"1h 10m"`, `"45m"`, `"under a minute"`. The bar's state text for a done Ask is `"✓ done · closes in <time>"`, or `"✓ done · kept"`; the A number and `📌` go before a kept Ask's name. The bar key is `p` ("keep" / "let it close"), since `k` already moves up in the bar; the key popup lists it on Asks only. Closing uses the same path as `x` without the question (`ft.close_tab`). README line on Asks: where they appear, A numbers, closing after 4 hours (the `ask_hours` setting), what holds the clock, `p`.
- [ ] **Step 4: Run** `make test FILE=tests/asks_spec.lua` and `make test FILE=tests/tabbar_spec.lua`; expect PASS.
- [ ] **Step 5: Commit** "Close Asks 4 hours after Claude's last answer, p keeps one" and push.

### Task 5: Closed sessions

**Files:**
- Create: `lua/floatterm/sessions.lua`
- Test: `tests/sessions_spec.lua`

**Interfaces:**
- Consumes: `ft.tabs()` (open tabs' `session_id`), `asks.history()`, `agent.open`, `asks` for reopening an Ask.
- Produces:
  - `sessions.root` (field, default `vim.fn.expand "~/.claude/projects"`).
  - `sessions.list() -> { { id, path, cwd, title, mtime, ask } }`, newest first; `ask` true when the id is in `asks.history()`.
  - `sessions.reopen(entry) -> buf|nil, err`: `claude --resume <id>` in `entry.cwd` via `agent.open` (an Ask goes back under Asks with `ask_answered_at = os.time()`); `nil, "folder <cwd> is gone"` when the folder doesn't exist.

- [ ] **Step 1: Write the failing tests** with a temporary `sessions.root` holding fixture transcripts (each line JSON, like real ones: `{"type":"user","cwd":"…","sessionId":"…","message":{"content":"…"}}` and an optional `{"type":"summary","summary":"…"}` line):
  - `it("lists closed sessions newest first, with their folder and title")`: two files with set mtimes (`vim.uv.fs_utime`); title is the summary line when there is one, else the first user prompt cut to 60 characters.
  - `it("leaves out open tabs, subagent transcripts and test replay folders")`: a file whose id is an open tab's `session_id`; a file under `<project>/<id>/subagents/`; a project folder named `-private-var-folders-x-T-replay-abc`.
  - `it("marks a session that was an Ask")`.
  - `it("reopens a session in its folder with claude --resume")`: fake `claude` records argv; argv is `claude --resume <id>`, the tab's cwd is the session's.
  - `it("refuses a session whose folder is gone")`: returns nil and `"folder /nope is gone"`.
- [ ] **Step 2: Run** `make test FILE=tests/sessions_spec.lua`; expect failures.
- [ ] **Step 3: Implement.** Read only the first 64 KB of each file for `cwd`, title and id; cache by path and mtime so a second `list()` reads nothing unchanged.
- [ ] **Step 4: Run** `make test FILE=tests/sessions_spec.lua`; expect PASS.
- [ ] **Step 5: Commit** "List and reopen closed Claude sessions" and push.

### Task 6: Actions

**Files:**
- Create: `lua/floatterm/actions.lua`
- Test: `tests/actions_spec.lua`

**Interfaces:**
- Consumes: the existing functions each action calls (`ft.close_tab`, `ft.new_tab`, `agent.open`, `groups.pick_parent`, `groups.new_group_for`, `groups.delete_group`, `groups.toggle_fold`, `ft.move_tab`, `marks.set`, `marks.toggle_done`, `asks.toggle_keep`, `asks.group`, `notes.read_claude`, `notes` on/off, `ft.toggle_split`, `ft.toggle_fullscreen`, `ft.switch_mode`, `config_page.open`), and the bar's close confirmation (move `close_selected`'s question into a `tabbar.close_with_check(buf)` both use).
- Produces:
  - `actions.list(target|nil) -> { { name, words, key, run } }`: only the actions that apply to `target` (a record, or nil when there's no tab).
  - `run()` takes no arguments; each closure captures `target`.

- [ ] **Step 1: Write the failing tests:**
  - `it("lists the design's actions for a Claude tab")`: names include `"Go to Asks"`, `"Close tab"`, `"Rename tab"`, `"Put under another tab or a group"`, `"New group"`, `"Mark done"`, `"Show Claude's full summary"`, `"Settings"`; each has a `key` string where the design table gives one.
  - `it("offers Keep only on an Ask, Delete group only on a group you made, and no tab actions without a tab")`.
  - `it("knows close by its other words")`: `"Close tab"`'s `words` contain `"kill"` and `"x"`.
  - `it("closes the target, asking first for a Claude tab")`: `H.answer_select("Close it")`; run; tab gone.
  - `it("goes to Asks, unfolding it, at the newest Ask")`.
- [ ] **Step 2: Run** `make test FILE=tests/actions_spec.lua`; expect failures.
- [ ] **Step 3: Implement** the list from the design's Actions table, one entry each.
- [ ] **Step 4: Run** `make test FILE=tests/actions_spec.lua` and `make test FILE=tests/tabbar_spec.lua`; expect PASS.
- [ ] **Step 5: Commit** "Every tab action in one list for the palette" and push.

### Task 7: The palette

**Files:**
- Modify: `lua/floatterm/finder.lua`, `lua/floatterm/init.lua`, `lua/mappings.lua`, `tests/finder_spec.lua`, `README.md`

**Interfaces:**
- Consumes: `numbers.all/label/find`, `asks.start`, `asks.history`, `sessions.list/reopen`, `actions.list`.
- Produces: `finder.open()` (unchanged entry point, now on Ctrl+Opt+p: `<C-M-p>` in `lua/floatterm/init.lua`'s tab keys and in normal mode in `lua/mappings.lua`, replacing `<C-S-t>`); `finder.entries(target) -> rows`, each row `{ kind = "tab"|"session"|"action"|"button", label, text, run }`; `finder.score(row, prompt, hits) -> number|nil`; `finder.search_transcripts(paths_by_key, query, done)`.

- [ ] **Step 1: Update and add tests** in `tests/finder_spec.lua`:
  - Keep the number, words and transcript tests, with `"a2"` finding A2.
  - Remove the Haiku tests (`ask_claude` goes).
  - `it("lists open tabs, then actions, then closed sessions, with nothing typed")`.
  - `it("finds a closed session by the words in its transcript")`: fixture `sessions.root`.
  - `it("names the tab actions apply to in its title, or none")`: picker opened from a tab → title contains `"actions apply to <name>"`; opened with the float hidden and no tab → `"actions apply to no tab"` and no tab-only Action rows.
  - `it("opens on Ctrl+Opt+p from a terminal tab and from normal mode, and Ctrl+Shift+t no longer does")`: `vim.fn.maparg("<C-M-p>", "n")` is set, and in a tab buffer `maparg("<C-M-p>", "t")` is set; `maparg("<C-S-t>", "t")` is empty.
  - `it("starts an Ask from the button with what you typed")`: stub `asks.start`; type `the cookie thing`, press Enter on the button; stub called with `"the cookie thing"` and the target.
  - `it("says so when a closed session's folder is gone")`: `H.capture_notify`; Enter on that row → notified `"folder … is gone"`.
- [ ] **Step 2: Run** `make test FILE=tests/finder_spec.lua`; expect the new tests to fail.
- [ ] **Step 3: Implement.** Row text: tab `"23  🐳 name  · ~/folder"`, Ask `"A2  🔎 question"`, closed session `"◇ title · closed 24 Nov  · ~/folder"` (closed Ask `"✳ title · asked 3 days ago"`), action `"Action: Close tab    x"`, button `"✳ Ask Claude: “<typed>” (Ctrl+s)"` always last. Scoring order from the design (numbers, then all words, then transcript hits); empty prompt orders tabs, actions, sessions. Ripgrep runs over open Claude tabs' transcripts and closed sessions' paths together. The target is the tab showing when the palette opens (`ft.current_buf()` when the float is open, else nil). README: replace the finder line with the palette.
- [ ] **Step 4: Run** `make test` (the whole suite); expect PASS apart from known flaky `remote_spec` runs (see Global Constraints).
- [ ] **Step 5: Commit** "Make Ctrl+Shift+t a palette of tabs, closed sessions, actions and Asks" and push.

### Task 8: Filters and decisions in the palette

Design: "Filters (d423 to d425)" in the spec.

**Files:**
- Modify: `lua/floatterm/decisions.lua` (list every decision, not just counts), `lua/floatterm/finder.lua` (filters, decision rows, preview), `lua/floatterm/asks.lua` (the Ask searches decisions too), `README.md`, `tests/README.md`
- Test: `tests/decisions_spec.lua`, `tests/finder_spec.lua`, `tests/asks_spec.lua`

**Interfaces:**
- Consumes: `decisions.root` (field, already there), `sessions.list()`, `sessions.reopen(entry)`, `numbers.label(record)`, `ft.tabs()` (a tab's `session_id`).
- Produces:
  - `decisions.list() -> { { id, number, title, group, state, section, scenario, options, answer, session, repo, updated_at, waiting } }`: every decision file outside folders whose name contains "replay", waiting ones first (`waiting` as the existing count uses it), then the rest, each group newest `updatedAt` first. Reads each file once and again only when its size or time changes, like the counts.
  - `finder.filters` default `{ tabs = true, sessions = true, decisions = false }`, reset on every open.

- [ ] **Step 1: Write the failing tests:**
  - `decisions_spec`: `it("lists every decision, waiting ones first, newest first, leaving out replay folders")` with fixture files in a temp `decisions.root` (two repos, one folder named `replay-abc`, states open/sent/live/parked, set `updatedAt`s).
  - `finder_spec`: `it("opens with tabs and sessions on and decisions off, and shows each filter's key")`: the picker's title or chips line contains `Tabs · Alt+t`, `Sessions · Alt+s`, `Decisions · Alt+d`, with on/off visible; no decision rows.
  - `it("turns a filter on and off with its Alt key without losing what you typed")`: type `size`, press `<M-d>`; a decision row for d306 appears and the prompt still reads `size`; `<M-t>` hides tab and action rows; `<M-s>` hides closed sessions; the Ask button stays.
  - `it("shows a decision in the preview, with its answer ticked")`: select d306's row; the preview buffer contains its scenario, its options and `✓` on the chosen one, and its session.
  - `it("goes to the tab a decision's session is in, or reopens it")`: decision with `session = "s1"` and a tab whose `session_id == "s1"` → Enter focuses that tab; with no such tab and a closed session `s1` in a fixture `sessions.root` → `sessions.reopen` is called with it (stub); with neither → notified "session for d<n> isn't open or saved".
  - `it("says which tab a decision's session is in on its row")`: row text has `· tab 16` style (from `numbers.label`) or `· closed`.
  - `asks_spec`: `it("tells an Ask where decisions are and lets it read them")`: `asks.prompt_for("q", nil)` mentions `~/.claude/decisions` (expanded), that each `d<n>.json` holds the title, scenario, options, answer and the session it came from, and that vague questions like "I made a decision about X" should be answered by searching them; the recorded argv has `--add-dir` followed by the decisions folder as well as the projects folder.
- [ ] **Step 2: Run** `make test FILE=tests/decisions_spec.lua`, `make test FILE=tests/finder_spec.lua` and `make test FILE=tests/asks_spec.lua`; expect the new tests to fail.
- [ ] **Step 3: Implement.** Filter chips on the line under the title (Telescope `results_title` or prompt title, whichever shows reliably), keys `<M-t>`, `<M-s>`, `<M-d>` in insert and normal mode of the prompt, refreshing the finder with the prompt kept. Decision rows score by the same words rule as other rows over id, title, group and scenario, and by transcript ripgrep not at all. Preview via a Telescope previewer that shows nothing for non-decision rows. README: the filters, their keys, the decision rows and Enter.
- [ ] **Step 4: Run** both specs, then `make test`; expect PASS apart from known flaky `remote_spec`.
- [ ] **Step 5: Commit** "Filter the palette by tabs, sessions and decisions, with Alt+t, Alt+s and Alt+d" and push.

### Task 9: Asks offer the tab, unread Asks stay in view, groups open the bar (d426)

**Files:**
- Modify: `lua/floatterm/remote.lua` (a tab offer beside the file offer), `lua/floatterm/asks.lua` (system prompt; unread tracking), `lua/floatterm/groups.lua` and/or `lua/floatterm/tabbar.lua` (unread Asks shown while Asks is folded; entering the bar on a given heading), `lua/floatterm/numbers.lua` (the Asks heading is "A"), `lua/floatterm/finder.lua` (Enter on a group), `claude/skills/floatterm/SKILL.md`, `README.md`
- Create: `bin/floatterm-offer-tab`
- Test: `tests/remote_spec.lua`, `tests/asks_spec.lua`, `tests/tabbar_spec.lua`, `tests/numbers_spec.lua`, `tests/finder_spec.lua`

**Interfaces:**
- Produces:
  - `remote.offer_tab(tab_id, target) -> offer id|""`: `target` is an open tab's uid or a closed session's id. Queued and shown like `remote.offer` (pop-up on the offering tab when you're in it, a marker in the bar until then), with choices by what the target is: open tab `g  Go to tab <number> (<name>)`; closed session `o  Open as a tab` (via `sessions.reopen`); always `Esc  Stay here`. Result strings "went", "opened", "stayed", read with `remote.result(id)`. A target that's neither gives "" and the script says so.
  - `bin/floatterm-offer-tab <uid|session-id>`: same shape as `bin/floatterm-offer` (watchdog, waits up to 10 s, prints the result or "still waiting").
  - `numbers.label(asks heading) -> "A"`; `numbers.find("a")` finds it.
  - `record.ask_seen_at`: set whenever an Ask is on screen; an Ask is unread while `ask_answered_at > (ask_seen_at or 0)`.
  - `tabbar.enter_at(record)`: moves into the bar with that row selected (unfolding Asks when it's the Asks heading, as selecting it does now).

- [ ] **Step 1: Write the failing tests:**
  - `remote_spec`: `it("offers a tab from an Ask, and goes there with g")` (pop-up lines include `Go to tab` with the number and name, `Esc` and `Stay here`; g focuses the tab; result "went"); `it("offers a closed session as a tab, and opens it with o")` (stub `sessions.reopen`; result "opened"); `it("stays with Esc")` (result "stayed"); `it("refuses a target that's no tab or session")`; the script test runs `bin/floatterm-offer-tab` like the floatterm-offer one.
  - `asks_spec`: `it("tells an Ask to offer the tab its answer points at")`: `prompt_for` mentions `floatterm-offer-tab` with the repo path, uid for open tabs and session id for closed ones, and to run it without asking first.
  - `tabbar_spec`: `it("keeps an unread Ask in view while Asks is folded, and folds it once you've looked")`: two Asks, Asks folded, one with `ask_answered_at` later than `ask_seen_at`; the bar shows the heading and that Ask only; showing that Ask then focusing another tab folds it away.
  - `numbers_spec`: `it("numbers the Asks heading A")`.
  - `finder_spec`: `it("goes into the tab bar on a group you pick")`: Enter on a group row (and typing its number then Enter) leaves the bar window current with that heading selected; typing `a` puts the Asks heading first.
- [ ] **Step 2: Run** those spec files; expect the new tests to fail.
- [ ] **Step 3: Implement.** Pop-up keys shown on its lines (CLAUDE.md: keys shown where they're used). The Ask's prompt: when the answer names a tab or a session, run `<repo>/bin/floatterm-offer-tab <uid or session id>` straight away, once per target, at most 3. Keep `floatterm-goto` for when A says "take me there". The floatterm skill gets a line on `floatterm-offer-tab`. README lines for the tab offer, unread Asks, group numbers and the A heading.
- [ ] **Step 4: Run** the specs, then `make test`; expect PASS apart from known flaky `remote_spec`/`restore_spec` one-offs.
- [ ] **Step 5: Commit** "Asks offer the tab they found, unread Asks stay in view, and groups open the bar" and push.

### Task 10: Found lines and the Ask's answer card (d427, d429)

Builds on Task 9's tab offer.

**Files:**
- Modify: `lua/floatterm/remote.lua` (keep every offer on its tab), `lua/floatterm/claude_notes.lua` (Found section in the box; an Ask's own schema and answer card), `lua/floatterm/tabbar.lua` (`f` and `n` keys on a selected tab, ↗ marker, clicks on Found and follow-up lines), `README.md`
- Test: `tests/remote_spec.lua`, `tests/claude_notes_spec.lua`, `tests/tabbar_spec.lua`, `tests/groups_spec.lua`
- Also modify: `lua/floatterm/init.lua` and/or `lua/floatterm/groups.lua` (next/previous don't skip Asks inside the folded Asks group; A asked for this)

**Interfaces:**
- Produces:
  - `record.found`: every offer the tab has made, file or tab or session, kept after you act on or dismiss it: `{ { kind = "file"|"tab"|"session", target, label, acted = "went"|"opened"|... or nil } }`, newest last, at most 10, saved with the tab by restore.
  - `remote.show_found(buf)`: brings back the pop-up listing the tab's found offers with their keys (`g`/`o`/`p` inside the pop-up as now, plus a number key per entry when there are several).
  - Bar keys on the selected tab: `f` (Found pop-up), `n` (pick an Ask follow-up), shown in the bar's key popup only when they apply.
  - ↗ before the name in the bar while a tab has a found offer you haven't acted on.
  - The Ask's summary run uses its own schema: `question` (the latest), `answer` (one line, starting "Yes:", "No:" or "Here:" when it fits), `follow_ups` (up to 2 short questions), plus the usual `title`, `now`, `for_you`, `mark`.

- [ ] **Step 1: Write the failing tests:**
  - `remote_spec`: `it("keeps an offer on its tab after Esc, and f brings it back")`; `it("keeps at most 10, newest last, and restore keeps them")`.
  - `claude_notes_spec`: `it("draws Found at the top of a tab's box, with a click target per line and the f hint")`; `it("draws an Ask's box as an answer card")`: lines in order: `❝ <question>`, the answer, a rule, `Found` lines, a rule, `Ask next · click, or n to pick` with the follow-ups, then `✓ done · closes in … · p keep`; `it("asks an Ask's summary run for question, answer and follow-ups")` (schema and instructions for Ask records differ from other tabs).
  - `tabbar_spec`: `it("shows ↗ until you act on a found offer")`; `it("f and n on a selected Ask")` (f shows the Found pop-up; n with `H.answer_select` sends the follow-up into the Ask's terminal followed by Enter); `it("clicking a Found line acts on it, and a follow-up line sends it")`.
  - `floatterm_spec` or `groups_spec`: `it("next and previous step through Asks even while Asks is folded")`: tabs a, b and two Asks with Asks folded; from the first tab after the Asks, Ctrl+Shift+p (`M.previous_tab`) goes to the last Ask, then the first Ask; Ctrl+Shift+n from the last Ask goes to the first plain tab. Other folded groups still skip their children as now.
- [ ] **Step 2: Run** the spec files; expect the new tests to fail.
- [ ] **Step 3: Implement.** Keys shown where they're used (CLAUDE.md). A follow-up is sent with `vim.fn.chansend(record.job, text .. "\r")` only when the Ask's status is done, never while Claude is working or asking. README lines.
- [ ] **Step 4: Run** the specs, then `make test`.
- [ ] **Step 5: Commit** "Keep what a tab offered under Found, and give Asks an answer card" and push.
