# Tab palette, Asks and groups

This is the design for turning the tab finder (Ctrl+Shift+t in commit da0972e, moving to Ctrl+Opt+p: Warp keeps Cmd+Shift+P for its own palette) into a command palette for the floating terminal: one search for tabs, closed sessions, actions, and questions to Claude. Decisions come from the decisions pane (d410 to d418) and the two mock pages:

- Ask Claude about your tabs: https://claude.ai/artifact/9J4yJWC1b82DrVNWBg4eEq
- Asks and groups: https://claude.ai/artifact/Swk9iMCeR44mTXNZZoG6cS

## Why

A runs 30 or more Claude tabs at once. Finding the right one, or the session where something was discussed, means scrolling the bar or opening a new Claude and asking it, as A did in a session asking "where is the non-AWS authorizer design spec?" then "did it get done?". That second pattern works well but leaves a full tab behind that A has to tidy, and the answer is hard to find again. The palette makes both one key away, and keeps the bar tidy by closing question tabs on their own.

## Goals

- One key (Ctrl+Opt+p) to reach any open tab, any closed session from the last year, any tab action, or a question to Claude.
- Questions to Claude are real Claude sessions (follow-ups, gh and git) that close themselves and can be found again.
- Groups (a heading in the bar that isn't a terminal) are something A can make, not just something nvim makes.

## Non-goals

- A chat UI inside the palette (option 2 on the first page, turned down).
- Changing how marks, the summary run or the purple "look" signal work.
- Searching other machines' sessions.

## Anti-goals

- Tabs moving, folding or renaming on their own, beyond what A asked for here (the Asks group folding when you're not in it, and Ask tabs closing). Saved feedback: "decorate, never rearrange".
- An Ask closing while Claude is still working in it, or closing something A pinned.
- Anything that makes the palette slow to open. It opens instantly; searches that take time (transcripts, Claude) fill in after.

## Approaches

Three ways to make questions to Claude into conversations (d413, page 1):

1. **A Claude tab per question, listed in the palette.** Picked. Follow-ups and history come free with Claude sessions, it can check PRs, and old questions come back from the same search.
2. A chat inside the finder. Turned down: a whole chat UI to build, and it can't ask for permission partway.
3. One standing Ask tab. Turned down: questions run together and old ones are only reachable through `claude --resume`.

## Design

### The palette (Ctrl+Opt+p)

Opens over whatever you're in, from a terminal tab or normal mode. While it's open the bar shows every tab's number. Rows, best match first:

| Row | What it is | Enter does |
| --- | --- | --- |
| `23  🐳 Steward 13 …  · ~/controlplane/…` | an open tab | go to it |
| `◇ SD-512 dev IdPs … · closed 24 Nov` | a closed session | reopen it in a new tab with `claude --resume <id>` in its folder |
| `✳ authorizer spec · asked 3 days ago` | a closed Ask | reopen it as an Ask (under Asks, with a fresh 4 hours) |
| `Action: Go to Asks` | an action | run it |
| `✳ Ask Claude: "<what you typed>" (Ctrl+s)` | the button, always last | start an Ask |

Matching, in order:

1. Only digits, or A and digits: that tab (or Ask) first, then numbers starting with it, then text matches.
2. Every word you typed appears in the row's text: for tabs the name, label, folder, and Claude's summary title, summary and tags; for closed sessions their title or first prompt and folder; for actions the words "Action:", the action's name and the words it's known by (so "close", "kill" and "x" all find "Action: Close tab").
3. A moment after you stop typing (250 ms), ripgrep searches transcripts for your exact words: open Claude tabs and closed sessions. A match shows the line it matched.

With nothing typed: open tabs in bar order, then actions, then closed sessions most recent first.

### Filters (d423 to d425)

Three filters at the top of the palette, shown as chips with their keys: `Tabs · Alt+t`, `Sessions · Alt+s`, `Decisions · Alt+d`. Each key turns its filter on or off while you type, without losing what you've typed (Opt on a Mac, Alt on Linux). Tabs and Sessions are on each time the palette opens; Decisions is off.

- **Tabs** covers open tabs, Asks and the Action rows. **Sessions** covers closed sessions and closed Asks. The Ask Claude button is always there.
- **Decisions** lists every decision file under `~/.claude/decisions/<repo>/d<n>.json` except test-replay folders (about 1,190 today): ones still waiting on you (state open or live, in the needs-you section) first, then the rest, newest first in each. A row reads `● d178 Sandbox client: its tokens act as root … · tab 16` (`●` waiting, `✓` answered), naming the tab its session is in, or `closed` when that session isn't open. Typing matches its id, title, group and scenario.
- **Preview.** While a decision row is selected, the palette shows the whole decision beside the list: title, group, state, scenario, options with the chosen one ticked, and the session it came from.
- **Asks search them too.** An Ask's instructions say decisions are under `~/.claude/decisions/<repo>/d<n>.json`, each with its title, scenario, options, answer and the session it came from, and that a vague question ("I made a decision about the size budget, what was it?") is answered by searching them. The Ask gets `--add-dir` on that folder so reading them doesn't ask each time.
- **Enter** goes to the tab its session (`session` in the file) is in, or reopens that session from closed sessions if it isn't open, as Enter on a closed session does. A decision whose session can't be found says so.

### Actions

Every action works on **the tab you were in when you opened the palette** (the "target"), named in the palette's title: "Go to tab · actions apply to Steward 13". Actions that don't apply to the target (Keep on a tab that isn't an Ask) aren't listed. Each row shows its direct key, so the palette also teaches the keys.

| Action | Does | Same as |
| --- | --- | --- |
| Go to Asks | opens the Asks group and goes to its newest Ask | |
| Ask Claude | starts an Ask with what you typed | the button, Ctrl+s |
| New tab | new shell tab | `<leader>o t` |
| New Claude tab | new tab running claude | |
| Close tab | closes the target (asks first for Claude or a running command) | `x` in the bar |
| Rename tab | | `r` |
| Put under another tab or a group | the `g` prompt, which also takes `n` for a new group | `g`, Ctrl+Shift+g |
| New group | asks a name, puts the target under it | `g` then `n` |
| Delete group | only on a group you made; the tabs under it move up a level | `x` on its heading |
| Fold or unfold | the target's children | `za` |
| Move earlier / later | | `K` / `J` |
| Mark done, review, blocked, parked; Remove mark | the marks | `d`, `t` then a key |
| Keep this Ask (remove its expiry) | stops it closing, shows 📌 | `p` |
| Let this Ask close again | puts the 4-hour clock back | `p` |
| Show Claude's full summary | | `s`, Ctrl+Shift+o |
| Notes on / off | | Ctrl+Shift+e |
| Split / float, full-screen, dock / box | | Ctrl+Shift+d, f, x |
| Settings | | Ctrl+Shift+, |

The table is the starting list; anything in the `<leader>o` menu or the bar's key popup that isn't here can be added the same way. Actions are one list in one module, so the bar popup, the menu and the palette can't drift apart over time (the builder decides whether to move the existing ones onto it now or later).

### Asks

- **Starting one.** The button, Ctrl+s, or "Action: Ask Claude". A new Claude tab opens under the Asks group, named from the question, and you're taken into it. Its first prompt is what you typed.
- **Where it runs (my call).** In the folder of the tab you were in when you asked, so gh and git default to that repo, as in the session that prompted this. It gets `--add-dir ~/.claude/projects` so reading other sessions' transcripts doesn't ask each time. It has the same permissions as your normal tabs; its system prompt asks it not to change anything, and auto mode still checks what it runs. Not a read-only tool list, because "did it get done?" needs gh and git.
- **Its tab-taking command (my call).** `floatterm-goto` takes a tab's uid, which never changes, not its number. The tab list in its system prompt gives both.
- **What it knows.** It runs Claude (the same model as A's normal tabs) with an extra system prompt telling it it's there to help A find their way around their sessions and work: the current tab list (number, name, folder, summary, transcript path), where closed sessions live, that it can read transcripts and use gh and git to check PRs and branches without changing anything, and that `floatterm-goto <number>` takes A to a tab when they ask. It's an ordinary interactive session, so permission prompts work as usual.
- **The Asks group.** A group heading, always the first row of the bar, "🔎 Asks · 3". It's folded unless you're on it or in one of its Asks: moving onto the heading in the bar (or going to an Ask) unfolds it, and leaving it folds it again. It goes when its last Ask closes and comes back with the next.
- **Numbers (d419).** Asks don't take plain tab numbers: they're A1, A2 and so on, newest last, and numbering for every other tab starts at the first tab below the Asks group. So Steward 13 stays 23 however many Asks come and go. Typing `a2` in the palette puts A2 first, as `23` does for tab 23. The bar shows the A numbers while the palette is open, like the plain ones.
- **Closing.** An Ask closes 4 hours (a setting) after Claude's last answer: a new prompt starts the clock again, and an Ask Claude is still working in never closes. Its second line says so: "✓ done · closes in 1h 10m", yellow in the last 15 minutes. Closing ends its Claude the way closing a tab does today. A closed Ask stays findable as a row in the palette.
- **What holds the clock (my call).** An Ask never closes while Claude is working in it, while it's waiting on you (a question or permission prompt), or while it's on screen. If its time runs out in one of those, it closes once that's over. Something typed but not sent counts as on screen, since you'd be in the tab to type it.
- **Keeping one.** `p` (pin) in the bar, or "Action: Keep this Ask", removes the expiry: 📌 on the tab, "✓ done · kept" on its second line. Pressing `p` again lets it close as normal.

### Groups you make

- **Making one.** `g` (put under) already numbers the tabs this one can go under; its prompt now also takes `n` for a new group: you type a name, the heading appears where the tab was, and the tab goes under it. Also "Action: New group". `r` on a heading renames it.
- **Empty groups.** A group you made stays as "📁 PR watches · empty" until you delete it (`x` on the heading, or "Action: Delete group"). Asks and the automatic `.superpowers` groups still go when empty, as now.
- Groups and whether they're yours are saved with the tabs (lua/floatterm/restore), like `mark_by`.

### Closed sessions

- Every transcript under `~/.claude/projects/*/` that isn't an open tab, a `claude -p` run, or a test replay folder. Today that's 279 sessions, about 1.3 GB.
- Each row's name is the session's title (the first summary line Claude Code stores, else its first prompt) and its folder; the date is the transcript's last change.
- **Keeping them longer (d414).** `cleanupPeriodDays` goes to 365 in `~/.claude/settings.json`. That setting is A's Claude Code config, not this repo, so it's a one-line change made with A's OK, not part of the nvim install. It affects every Claude session. Expect 10 to 15 GB of transcripts after a year.

### Asking Claude without a tab

The one-shot Haiku search in da0972e goes. The button starts an Ask instead. Plain ripgrep over transcripts stays, since it's instant and free.

## Constraints

- nvim config repo rules: `make test` (never touching live state), commit and push every change, README entry per feature, restart nvim to load changes (never reload modules in A's live nvim).
- Uses Telescope, as the notes picker does.
- Ask tabs are Claude tabs: hooks, marks, summary run and the purple look all apply to them as to any Claude tab.

## Left to the builder

- Where the actions list lives and whether the bar popup and `<leader>o` menu are moved onto it in this piece of work.
- How a closed session's title is read from its transcript.
- The exact wording of the Ask's system prompt, within what's above.
- How the 4-hour clock survives a restart (likely the time of Claude's last answer saved on the record).
