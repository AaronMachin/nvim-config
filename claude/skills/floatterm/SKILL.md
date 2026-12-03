---
name: floatterm
description: Use when $FLOATTERM_TAB_ID is set (this session runs in a tab of the user's nvim floating terminal) and you're stuck on the user (a question you need answered, something held for their OK, something only they can do), want them to look at a file (a plan, spec or draft to approve), want to start another Claude session or a new terminal tab (especially "a tab under this one" for part of this work), or the user mentions their notes, the notes panel or "my notes".
---

# Running in the user's floating terminal

This session runs in a tab of the user's nvim floating terminal (`$FLOATTERM_TAB_ID` is set, and `$NVIM` is the nvim). The tabs are listed in a tab bar beside the terminal. The user moves between tabs themselves, so nothing you do should move their focus or open things in front of them. The scripts below are in `~/.config/nvim/bin/`.

## Telling the user you've found something

The user has several tabs going and only sees this one's output when they switch to it. Only when you end a turn actually stuck on them, run `floatterm-look "<one short line on what it is>"` as your last step. For example: a question you need answered ("Which corner for the popup?"), something you're holding back until they say so ("PR note held for your OK"), or a failure you can't fix yourself ("CI needs a fresh run, I can't start one"). Never for a progress update, a status report, an answer to "is it done?", a finding you're already acting on, or work still running in the background: the user asked for purple to mean they're actually needed.

It lights this tab up purple in their tab bar, with your line in place of the tab's state, and clears when they go into the tab. It prints `flagged`, or `shown` if they're already looking at this tab. Don't use it when a turn simply finished its work: the bar already shows done. A question still goes in the decisions pane if that's on, and you flag the tab as well. Keep the line short (about 60 characters show in the bar) and still say everything in your reply.

## Showing the user a file

When you want the user to look at a file, run `floatterm-offer <file>`. Never run `nvim --remote-tab`, `nvim --remote` or anything else that opens it in their nvim yourself: that opens it behind the terminal and takes the focus from wherever they are.

The tab gets 📄 in the bar and a pop-up shows when they're in this tab, with Open in nvim, Preview here, Copy full path and Don't open. The script waits up to 10 seconds and prints what they picked: `opened`, `previewed`, `copied`, `not opened`, or `still waiting`. Still waiting is normal (they may be in another tab), so carry on and don't run it again. Always give the full path in your reply as well. If it fails, it prints the path: give that to them in chat.

## Pointing the user at a tab or session

When your answer names another tab or a session (most often in an Ask), run `floatterm-offer-tab <uid or session id>`: the tab's uid for an open tab, or the session id (the transcript's file name without `.jsonl`) for a closed one. The tab gets 👉 in the bar and a pop-up shows when they're in it, with `g` Go to tab for an open tab or `o` Open as a tab for a closed session, and `Esc` Stay here. It prints `went`, `opened`, `stayed` or `still waiting`, as `floatterm-offer` does. Run it once per tab or session, at most 3 per answer, and still name them in your reply.

## Opening a tab

`floatterm-tab new [--under] [--claude <prompt>] [--label <name>] [--cwd <dir>]` opens a tab in the background and prints its id. It shows in the tab bar; the user goes to it when they're ready.

- `--under` puts it under this tab in the bar, as part of this work. Use it whenever you start a session for a piece of the current work (a workstream, a task of a plan, a review): the user asked for "a tab under this one" in those cases.
- `--claude <prompt>` starts Claude in it with that first prompt. Without it, the tab is a shell.
- `--label <name>` names the tab (short, such as "task 3" or "review"). Leave it off for Claude tabs that will name themselves from their work.
- `--cwd <dir>` starts it in another folder, such as a worktree for that piece of work. It's this tab's folder otherwise.

The new Claude knows nothing of this session, so its first prompt has to stand alone: what to do, where the plan or spec is (full paths), what's already decided, what not to touch, and what to say when it's done. For example:

```
floatterm-tab new --under --label "task 3" --cwd ~/work/app-task-3 --claude "Implement task 3 of the plan in /path/plan.md (the export command). Tasks 1 and 2 are merged on main; don't change their files. Write tests first, run make test, commit on this branch and push. When done, say what you changed and anything you weren't sure about."
```

Tell the user in one line which tab you opened and why.

## The notes panel

Each tab has a notes panel beside the terminal: a markdown file the user writes in while you work, shown as plain text in a pane about 50 columns wide. It reloads as soon as the file changes, so what you write shows straight away. They open and close it with Ctrl+Shift+e.

Run `floatterm-notes-path` to get the file's path (it makes the file if the tab has none). If it fails, tell the user why and don't guess a path.

- When they point you at their notes ("see my notes"), read the file before answering.
- When you write in it, add to the end. Never rewrite, reorder or tidy what's there: it's theirs.
- Start what you add with a blank line and `### HH:MM · <what it is>`, as their own captures are.
- Write markdown that reads well as plain text: short lines, lists, no HTML, no wide tables, no mermaid (nothing renders it).
- Draw diagrams with box-drawing characters (`┌ ─ ┐ │ └ ┘ ├ ┤ ┬ ┴ ▶ ▼`), at most 48 columns wide, inside a ``` fence so they line up.
- Then say in one line what you added.
