-- Claude's half of a Claude tab's notes: a dossier of the session kept up to date by a
-- small, cheap Claude (the claude_notes_model setting, haiku by default) after each
-- turn. The claude_summary setting at "off" switches it off everywhere.
--
-- When the tab's Claude finishes a turn (the Stop hook, through lua/floatterm/claude),
-- whether or not its notes pane is open (it gets a note_id then if it has none), the turn is read from Claude Code's transcript (from the
-- last prompt to the end: the prompt, Claude's replies, and the tools it ran with a
-- short result) and given to `claude -p` with the current dossier, which it rewrites as
-- data in a fixed schema: a title, what it's doing now, hashtags, the plan's tasks, the
-- tickets and PRs it touched, decisions and details. Anything that looks like a secret
-- (tokens, keys, passwords) is replaced with [redacted] before it's sent; links are
-- kept, but for the values of parameters such as ?token= in them. Claude's structured
-- reply is written beside the user's own notes (floatterm.notes.paths) as
-- <note_id>.claude.json, which M.render draws at the pane's width with plain text and
-- highlights, and as plain text with the URLs written out (M.text) in
-- <note_id>.claude.md, for Claude in the tab to read and as the next run's current
-- dossier. FloatTermClaudeNotesChanged is then fired with the note_id so the pane can
-- reload it. The percentage is worked out from the tasks, not asked for.
--
-- Two tabs can share a note. Only the first of them (in tab order) with notes on keeps
-- Claude's half up to date, so they don't overwrite each other.
--
-- One run at a time per tab. A turn that ends while one is running is remembered, and
-- once that run finishes there's one more with whatever is latest then (not one per
-- turn). If claude is missing or fails, there's one notification per tab and nothing
-- else; the notes just stay as they were. A run whose tab closed, switched notes off
-- or moved to another note while it ran writes nothing.
--
-- The run leaves no trace: --no-session-persistence keeps it out of `claude --resume`,
-- --safe-mode skips hooks (so floatterm's hook can't report it to a tab), CLAUDE.md,
-- plugins and MCP servers, and $FLOATTERM_TAB_ID is emptied anyway, as an nvim
-- inside a floatterm tab would pass its own on.

local M = {}

local settings = require "floatterm.settings"

local MODELS = { haiku = true, sonnet = true }
-- The turn given to Claude is cut to this many characters, keeping the prompt and
-- the end (where the outcome is).
local MAX_TURN = 20000
local MAX_PROMPT = 2000
-- Most turns sit in the last few MB of a transcript; the whole file is only read
-- when the prompt isn't in there.
local TAIL_BYTES = 4 * 1024 * 1024
-- The Stop hook can arrive just before Claude's last reply is in the transcript.
local SETTLE_MS = 1000
local TIMEOUT_MS = 120000

local INSTRUCTIONS = [[
You keep a short dossier for a developer about a Claude Code session running in one of their terminal tabs. You are given the current dossier and the latest turn of the session: the user's prompt, Claude's replies, and the tools Claude ran with short results. Reply with the updated dossier as data in the given schema:

- title: the session's ticket key and a short title, e.g. "SD-494 · Console partner sign-in". Without a ticket, just the short title. Keep it stable between turns unless the work changed.
- summary: one or two short lines on what this session is about and where it is. Simple, key words.
- now: a few words on what Claude is doing right now, e.g. "Task 1: schema, model and factory".
- hashtags: up to 10 one-word categories for the session (no # needed), e.g. auth, cognito, deploy.
- tasks: the session's plan as tasks, in order, each with a short name and a state (done, in_progress, pending, blocked), and for in_progress or blocked a few words on what it is doing or what blocks it. Keep the tasks and their names stable between turns unless the work changed.
- links: the tickets Claude created, updated or is working on (this session's ticket first) and the pull requests it made, pushed to or is reviewing. Each with its full URL, a short title ("SD-494 · this session's ticket", "PR #231 cloud/console") and a one or two word note on what happened to it ("In development", "Created", "Opened", "Reviewing", "Merged"). Never homepages, site roots or generic wiki roots. Other useful links go in details with their URL.
- decisions: decisions made in the session and why, one terse line each.
- details: anything else worth keeping, as terse lines: branch and commits, what's waiting on whom, other useful links with their URL.
- for_you: about the latest turn only. Only when Claude is actually stuck on the developer: it asked them a question it needs answered, holds something until they say so, needs them to do something only they can (sign in, test by hand), or hit a failure it can't fix itself. One short line saying what, e.g. "PR note held for your OK: Migration upgrade failure isn't this branch's". Otherwise "". A progress update, a status report, an answer to "is it done?", a finding Claude is already acting on, or work still running in the background is "", even when it mentions problems or offers to do more.
- mark: about the latest turn only, the tab's label in the tab bar. "done" when the turn finished what was asked, even if Claude offered to carry on. "review" when it ended waiting on the developer: a decision, a question, an approval, something held until they say so, something for them to test or read. "blocked" only when something outside the developer stops the work and there's nothing for them to do: a colleague's review, CI, another team. Anything waiting on the developer's word ("type go ahead", "say if you want it posted") is "review", even when Claude says it can't carry on without it. "parked" when nothing is in flight and the work was set aside. "none" when none of these fits.

Keep what is still true from the current dossier, update what this turn changed, and drop what is stale or routine. Never invent a link or a task that isn't in the input. Keep decisions and details to about 10 lines each. No emoji. UK English.]]

-- The shape Claude has to reply in (claude -p --json-schema), so the dossier's layout
-- is drawn here and can't drift: the bar, the plan and the links are always right.
local SCHEMA = {
  type = "object",
  properties = {
    title = { type = "string" },
    summary = { type = "string" },
    now = { type = "string" },
    hashtags = { type = "array", items = { type = "string" }, maxItems = 10 },
    tasks = {
      type = "array",
      items = {
        type = "object",
        properties = {
          name = { type = "string" },
          state = { type = "string", enum = { "done", "in_progress", "pending", "blocked" } },
          detail = { type = "string" },
        },
        required = { "name", "state" },
      },
    },
    links = {
      type = "array",
      items = {
        type = "object",
        properties = {
          title = { type = "string" },
          url = { type = "string", pattern = "^https?://" },
          note = { type = "string" },
        },
        required = { "title", "url", "note" },
      },
    },
    decisions = { type = "array", items = { type = "string" } },
    details = { type = "array", items = { type = "string" } },
    for_you = { type = "string" },
    mark = { type = "string", enum = { "done", "review", "blocked", "parked", "none" } },
  },
  required = { "title", "summary", "now", "hashtags", "tasks", "links", "decisions", "details", "for_you", "mark" },
}

-- An Ask (lua/floatterm/asks) is a short question and answer, not a piece of work, so
-- its run is asked for an answer card instead: the latest question, a one-line answer
-- and what A might ask next. The box under the tab bar draws it (M.render's opts.ask).
local ASK_INSTRUCTIONS = [[
You keep a short answer card for a developer about an Ask: a Claude Code session they opened in one of their terminal tabs to ask about their sessions and work (where something is, whether something got done, which session did what). You are given the current card and the latest turn of the session: the user's prompt, Claude's replies, and the tools Claude ran with short results. Reply with the updated card as data in the given schema:

- title: a short title for what the Ask is about, e.g. "Authorizer spec". Keep it stable between turns unless the question changed.
- question: the developer's latest question, in their words, on one line.
- answer: Claude's answer to it in one short line. Start with "Yes:" or "No:" for a yes-or-no question, or "Here:" when the answer says where something is, e.g. "Yes: all three are in commit c0495dc on SD-537. Two things still wait on you." Otherwise just the answer. "" while there's no answer yet.
- follow_ups: up to 2 short questions the developer is likely to ask next, in their own voice, e.g. "what's still waiting on me?". None when nothing obvious follows.
- now: a few words on what Claude is doing right now.
- for_you: about the latest turn only. Only when Claude is stuck on the developer: a question it needs answered, or something it couldn't find and needs them for. One short line saying what. Otherwise "", including for a plain answer or a status update.
- mark: about the latest turn only. "done" when the turn answered the question, "review" when it ended waiting on the developer, "none" when neither fits.

Never invent a commit, ticket or place that isn't in the input. No emoji. UK English.]]

local ASK_SCHEMA = {
  type = "object",
  properties = {
    title = { type = "string" },
    question = { type = "string" },
    answer = { type = "string" },
    follow_ups = { type = "array", items = { type = "string" }, maxItems = 2 },
    now = { type = "string" },
    for_you = { type = "string" },
    mark = { type = "string", enum = { "done", "review", "blocked", "parked", "none" } },
  },
  required = { "title", "question", "answer", "follow_ups", "now", "for_you", "mark" },
}

-- Symbols one cell wide in any font (emoji aren't, and don't line up). The \u{f...}
-- ones are Nerd Font glyphs, which NvChad needs anyway.
local SYMBOLS = {
  done = { "✓", "FloatTermNotesPlanDone", "done" },
  in_progress = { "▶", "FloatTermNotesPlanDoing", "in progress" },
  pending = { "·", "Comment", "pending" },
  blocked = { "\u{f05e}", "FloatTermNotesPlanBlocked", "blocked" },
}
-- The tab's state, as the tab bar shows it, and its badge.
local STATES = {
  needs_you = { "●", "needs you", "FloatTermNotesStateNeedsYou", "FloatTermNeedsYou" },
  working = { "◌", "working", "FloatTermNotesStateWorking", "FloatTermWorking" },
  done = { "✓", "done", "FloatTermNotesStateDone", "FloatTermDone" },
}
-- Each section's heading: its icon and colour.
local SECTIONS = {
  links = { "\u{f0c1}", "Links", "FloatTermNotesHeadingLinks" },
  workstreams = { "\u{f126}", "Workstreams", "FloatTermNotesHeadingWorkstreams" },
  plan = { "\u{f0ae}", "Plan", "FloatTermNotesHeadingPlan" },
  decisions = { "\u{f0e3}", "Decisions", "FloatTermNotesHeadingDecisions" },
  details = { "\u{f05a}", "Details", "FloatTermNotesHeadingDetails" },
}
-- A link's icon by what it points at.
local LINK_ICONS = {
  pr = { "\u{f407}", "FloatTermNotesIconPR" },
  ticket = { "\u{f145}", "FloatTermNotesIconTicket" },
  github = { "\u{f09b}", "FloatTermNotesIconGithub" },
  link = { "\u{f08e}", "Comment" },
}
-- A link's note coloured by what it says happened, first match wins.
local NOTE_COLOURS = {
  { { "merged", "ready", "done", "approved" }, "FloatTermNotesNoteGreen" },
  { { "failed" }, "FloatTermNotesNoteRed" },
  { { "hold", "blocked", "waiting" }, "FloatTermNotesNoteAmber" },
  { { "closed" }, "Comment" },
  { { "opened", "open", "in development", "review", "created", "pushed" }, "FloatTermNotesNoteBlue" },
}
local TAG_HLS = { "FloatTermNotesTag1", "FloatTermNotesTag2", "FloatTermNotesTag3", "FloatTermNotesTag4" }
-- The folded sections at the bottom, in order, with the key that opens each.
M.FOLDS = {
  { name = "decisions", label = "Decisions", key = "d" },
  { name = "details", label = "Details", key = "t" },
}
-- What each task counts for in the percentage: half for one under way.
local WORTH = { done = 1, in_progress = 0.5 }
-- Partial cells of the bar, by eighths.
local EIGHTHS = { "", "▏", "▎", "▍", "▌", "▋", "▊", "▉" }
local DEFAULT_WIDTH = 60
-- Narrower than this, the summary is drawn for a narrow column (the tab bar is 28).
M.NARROW = 36
-- The box under the tab bar says how to open the full view.
M.BOX_HINT = { "s full view · Ctrl+Shift+o in a tab", "s or Ctrl+Shift+o: full view", "s: full view" }
-- More tasks than this and the done ones fold into one line, so the current and next
-- ones stay in view. Still more, and the last ones become a count, so no more than
-- this many task rows show.
local FOLD_OVER = 6
-- Between the two columns of LINKS and PLAN.
local GAP = 2
local NEEDS_YOU_HL = "FloatTermNeedsYou"
local LINK_HL = "FloatTermNotesLink"
local TITLE_HL = "FloatTermNotesTitle"
local RULE_HL = "FloatTermNotesRule"
local REF_HL = "FloatTermNotesRef"
local TRACK_HL = "FloatTermNotesTrack"

-- The theme's colours: NvChad's base46 palette when it's there, else colours taken from
-- the standard groups, so the dossier follows the theme either way.
local function palette()
  local ok, c = pcall(function()
    return require("base46").get_theme_tb "base_30"
  end)
  if ok and type(c) == "table" and c.green then
    return {
      green = c.green,
      blue = c.blue,
      amber = c.yellow,
      red = c.red,
      purple = c.purple,
      cyan = c.cyan,
      orange = c.orange,
      pink = c.baby_pink,
      dim = c.light_grey,
      pill = c.one_bg2,
      track = c.one_bg3,
      ink = c.black,
      rule = c.line,
    }
  end
  local function get(name, key)
    return vim.api.nvim_get_hl(0, { name = name, link = false })[key]
  end
  return {
    green = get("DiagnosticOk", "fg"),
    blue = get("DiagnosticInfo", "fg"),
    amber = get("DiagnosticWarn", "fg"),
    red = get("DiagnosticError", "fg"),
    purple = get("Statement", "fg"),
    cyan = get("Special", "fg"),
    orange = get("Constant", "fg"),
    pink = get("Function", "fg"),
    dim = get("Comment", "fg"),
    pill = get("CursorLine", "bg") or get("Visual", "bg"),
    track = get("Visual", "bg") or get("CursorLine", "bg"),
    ink = get("Normal", "bg"),
    rule = get("FloatBorder", "fg") or get("Comment", "fg"),
  }
end

local function set_highlights()
  local p = palette()
  local function fg(name)
    return vim.api.nvim_get_hl(0, { name = name, link = false }).fg
  end
  local function set(name, spec)
    vim.api.nvim_set_hl(0, name, spec)
  end
  -- Links stay overridable; the rest follow the theme each time it changes.
  vim.api.nvim_set_hl(0, LINK_HL, { fg = fg "Function" or fg "Identifier", underline = true, default = true })
  vim.api.nvim_set_hl(0, "FloatTermNotesCurrent", { link = "Visual", default = true })
  set(TITLE_HL, { bold = true })
  set("FloatTermNotesKey", { fg = p.ink, bg = p.blue, bold = true })
  set("FloatTermNotesStateNeedsYou", { fg = p.ink, bg = p.amber, bold = true })
  set("FloatTermNotesStateWorking", { fg = p.ink, bg = p.blue, bold = true })
  set("FloatTermNotesStateDone", { fg = p.ink, bg = p.green, bold = true })
  set("FloatTermNotesAsking", { fg = p.amber })
  for name, colour in pairs { Ok = p.green, Info = p.blue, Warn = p.amber, Error = p.red } do
    set("FloatTermNotesBar" .. name, { fg = colour })
    -- The partial cell sits on the track, so it reads as one smooth bar.
    set("FloatTermNotesBarPart" .. name, { fg = colour, bg = p.track })
    set("FloatTermNotesPercent" .. name, { fg = colour, bold = true })
  end
  set(TRACK_HL, { bg = p.track })
  for i, colour in ipairs { p.blue, p.purple, p.cyan, p.orange } do
    set(TAG_HLS[i], { fg = colour, bg = p.pill })
  end
  set("FloatTermNotesHeadingLinks", { fg = p.blue, bold = true })
  set("FloatTermNotesHeadingWorkstreams", { fg = p.purple, bold = true })
  set("FloatTermNotesHeadingPlan", { fg = p.green, bold = true })
  set("FloatTermNotesHeadingDecisions", { fg = p.orange, bold = true })
  set("FloatTermNotesHeadingDetails", { fg = p.cyan, bold = true })
  set(RULE_HL, { fg = p.rule })
  set("FloatTermNotesIconPR", { fg = p.purple })
  set("FloatTermNotesIconTicket", { fg = p.blue })
  set("FloatTermNotesIconGithub", { fg = p.pink })
  set("FloatTermNotesNoteGreen", { fg = p.green })
  set("FloatTermNotesNoteBlue", { fg = p.blue })
  set("FloatTermNotesNoteAmber", { fg = p.amber })
  set("FloatTermNotesNoteRed", { fg = p.red })
  set("FloatTermNotesPlanDone", { fg = p.green })
  set("FloatTermNotesPlanDoing", { fg = p.blue, bold = true })
  set("FloatTermNotesPlanBlocked", { fg = p.amber, bold = true })
  set(REF_HL, { fg = p.blue })
  set("FloatTermNotesButton", { bg = p.pill })
  set("FloatTermNotesKeyCap", { fg = p.ink, bg = p.amber, bold = true })
  -- An Ask's answer card: the verdict its answer starts with, its marks and keys.
  set("FloatTermNotesYes", { fg = p.green, bold = true })
  set("FloatTermNotesNo", { fg = p.red, bold = true })
  set("FloatTermNotesHere", { fg = p.blue, bold = true })
  set("FloatTermNotesAskMark", { fg = p.purple, bold = true })
  set("FloatTermNotesKeyHint", { fg = p.amber, bold = true })
end
set_highlights()
vim.api.nvim_create_autocmd("ColorScheme", {
  group = vim.api.nvim_create_augroup("floatterm_claude_notes_hl", { clear = true }),
  callback = set_highlights,
})

local function text(value)
  return type(value) == "string" and vim.trim(value) or ""
end

-- On one line: only the summary may span lines.
local function one_line(value)
  return (text(value):gsub("%s*\n%s*", " "))
end

local function width_of(s)
  return vim.fn.strdisplaywidth(s)
end

-- `s` cut to `width` cells, ending in … when it was cut.
local function fit(s, width)
  if width_of(s) <= width then
    return s
  end
  local out = ""
  for _, char in ipairs(vim.fn.split(s, "\\zs")) do
    if width_of(out .. char) + 1 > width then
      break
    end
    out = out .. char
  end
  return out .. "…"
end

-- Rounded down, so 100% only once everything is done.
local function percent_of(tasks)
  local sum = 0
  for _, task in ipairs(tasks) do
    sum = sum + (WORTH[task.state] or 0)
  end
  return math.floor(sum * 100 / #tasks)
end

-- A plan's progress: the percentage, how many tasks are done and how many there are.
function M.progress(tasks)
  local done = 0
  for _, task in ipairs(tasks) do
    done = done + (task.state == "done" and 1 or 0)
  end
  return percent_of(tasks), done, #tasks
end

-- The line shown while the tab's Claude waits on you, where there's no dossier to put
-- it in (an old-format sheet).
function M.needs_you_line(message)
  message = text(message):gsub("%s+", " ")
  return "● needs you" .. (message ~= "" and (" · " .. message) or ""), NEEDS_YOU_HL
end

local function lines_of(list)
  local out = {}
  for _, line in ipairs(type(list) == "table" and list or {}) do
    line = one_line(line):gsub("^[-*]%s*", "")
    if line ~= "" then
      table.insert(out, line)
    end
  end
  return out
end

-- Claude's reply in the current shape, whichever shape it was written in: older ones
-- had `prs` and `links` without a note, and no title, now or decisions. A title falls
-- back to the summary's first line, and now to the task under way.
function M.normalise(data)
  data = type(data) == "table" and data or {}
  local out = {
    title = one_line(data.title),
    summary = text(data.summary),
    now = one_line(data.now),
    hashtags = {},
    tasks = {},
    links = {},
    decisions = lines_of(data.decisions),
    details = lines_of(data.details),
    -- An Ask's answer card (ASK_SCHEMA).
    question = one_line(data.question),
    answer = one_line(data.answer),
    follow_ups = vim.list_slice(lines_of(data.follow_ups), 1, 2),
  }
  for _, tag in ipairs(type(data.hashtags) == "table" and data.hashtags or {}) do
    tag = text(tag):gsub("^#+", ""):gsub("%s+", "-")
    if tag ~= "" and #out.hashtags < 10 then
      table.insert(out.hashtags, "#" .. tag)
    end
  end
  for _, task in ipairs(type(data.tasks) == "table" and data.tasks or {}) do
    if type(task) == "table" and text(task.name) ~= "" then
      local state = SYMBOLS[task.state] and task.state or "pending"
      table.insert(out.tasks, { name = one_line(task.name), state = state, detail = one_line(task.detail) })
    end
  end
  -- Only entries with a real URL, each once: a link without one isn't worth showing.
  local seen = {}
  for _, list in ipairs { data.prs or {}, data.links or {} } do
    for _, entry in ipairs(type(list) == "table" and list or {}) do
      local url = type(entry) == "table" and text(entry.url) or ""
      if url:match "^https?://" and not seen[url] then
        seen[url] = true
        local title = one_line(entry.title)
        table.insert(out.links, { title = title ~= "" and title or url, url = url, note = one_line(entry.note) })
      end
    end
  end
  if out.title == "" then
    out.title = vim.trim(vim.split(out.summary, "\n", { plain = true })[1] or "")
  end
  if out.now == "" then
    for _, task in ipairs(out.tasks) do
      if task.state == "in_progress" then
        out.now = task.name
        break
      end
    end
  end
  return out
end

-- The bar's colour: red with a task blocked, amber while the tab waits on you, blue
-- while one is under way, else green.
local function bar_colour(tasks, status)
  local colour = "Ok"
  for _, task in ipairs(tasks) do
    if task.state == "blocked" then
      return "Error"
    elseif task.state == "in_progress" then
      colour = "Info"
    end
  end
  if status == "needs_you" then
    return "Warn"
  end
  return colour
end

-- A bar `cells` wide as pieces { text, group }: whole cells, the partial one in
-- eighths sitting on the track, then the track (spaces with a background, so it copies
-- as blank).
local function bar_pieces(percent, cells, colour)
  local eighths = math.floor(cells * 8 * percent / 100)
  local full, part = math.floor(eighths / 8), EIGHTHS[eighths % 8 + 1]
  local pieces = {}
  if full > 0 then
    table.insert(pieces, { string.rep("█", full), "FloatTermNotesBar" .. colour })
  end
  if part ~= "" then
    table.insert(pieces, { part, "FloatTermNotesBarPart" .. colour })
  end
  local rest = cells - full - (part ~= "" and 1 or 0)
  if rest > 0 then
    table.insert(pieces, { string.rep(" ", rest), TRACK_HL })
  end
  return pieces
end

-- The tasks the plan shows: past FOLD_OVER the done ones fold into one row and the
-- last ones into a count. Rows are tasks, or { folded = n } / { more = n }.
local function plan_rows(tasks)
  if #tasks <= FOLD_OVER then
    return tasks
  end
  local shown = vim.tbl_filter(function(task)
    return task.state ~= "done"
  end, tasks)
  local folded = #tasks - #shown
  local rows = folded > 0 and { { folded = folded } } or {}
  -- Room for the folded row and the count, the rest for the first tasks left.
  local room = FOLD_OVER - #rows
  if #shown > room then
    vim.list_extend(rows, vim.list_slice(shown, 1, room - 1))
    table.insert(rows, { more = #shown - (room - 1) })
  else
    vim.list_extend(rows, shown)
  end
  return rows
end

-- `s` broken at spaces into lines of `width` cells, the first after `first`, the rest
-- after `indent` (a hanging indent). A word longer than a line is broken where it has
-- to be.
local function wrap(s, width, first, indent)
  local out, line = {}, first
  for word in s:gmatch "%S+" do
    local sep = line == first and "" or " "
    if width_of(line .. sep .. word) <= width then
      line = line .. sep .. word
    else
      if line ~= first and line ~= indent then
        table.insert(out, line)
        line = indent
      end
      while width_of(line .. word) > width do
        local room = width - width_of(line)
        local piece = vim.fn.strcharpart(word, 0, math.max(1, room))
        table.insert(out, line .. piece)
        word = vim.fn.strcharpart(word, vim.fn.strchars(piece))
        line = indent
      end
      line = line .. word
    end
  end
  if line ~= first and line ~= indent then
    table.insert(out, line)
  end
  return out
end

-- As wrap, but no more than `most` lines, the last cut with … when there's more.
local function wrap_most(s, width, first, indent, most)
  local out = wrap(s, width, first, indent)
  if #out > most then
    local rest = {}
    for i = most + 1, #out do
      table.insert(rest, vim.trim(out[i]))
    end
    out[most] = fit(out[most] .. " " .. table.concat(rest, " "), width)
    for i = #out, most + 1, -1 do
      out[i] = nil
    end
  end
  return out
end

-- The ticket key a title starts with ("SD-494 · Console sign-in"), and the rest.
local function split_key(title)
  local key = title:match "^(%u[%u%d]*%-%d+)"
  if not key then
    return nil, title
  end
  local rest = vim.trim(title:sub(#key + 1)):gsub("^·%s*", ""):gsub("^[:|%-]%s*", "")
  return key, rest
end

-- What a link points at: a pull request, a ticket, elsewhere on GitHub, or anything.
local function link_kind(link)
  if link.url:match "^https?://github%.com/[^/]+/[^/]+/pull/%d+" or link.title:match "%f[%w]PR%f[%W]" then
    return "pr"
  elseif
    link.title:match "%f[%w]%u[%u%d]*%-%d+%f[%W]"
    or link.url:match "atlassian%.net"
    or link.url:match "/browse/%u[%u%d]*%-%d+"
  then
    return "ticket"
  elseif link.url:match "^https?://github%.com/" then
    return "github"
  end
  return "link"
end

local function note_colour(note)
  local lower = note:lower()
  for _, rule in ipairs(NOTE_COLOURS) do
    for _, word in ipairs(rule[1]) do
      -- From the start of a word, so "reviewing" and "reopened" count too.
      if lower:find("%f[%w]" .. word:gsub(" ", "%%s+")) then
        return rule[2]
      end
    end
  end
  return "Comment"
end

-- Where PR and ticket references are in `s`: { from, to } byte ranges, 1-based.
local function references(s)
  local found = {}
  for _, pattern in ipairs { "()PR%s*#%d+()", "()%f[%w]%u[%u%d]*%-%d+%f[%W]()", "()%f[%w#]#%d+()" } do
    for from, to in s:gmatch(pattern) do
      local inside = false
      for _, other in ipairs(found) do
        inside = inside or (from >= other[1] and from < other[2])
      end
      if not inside then
        table.insert(found, { from, to })
      end
    end
  end
  table.sort(found, function(a, b)
    return a[1] < b[1]
  end)
  return found
end

local function is_blocked(task)
  return task.state == "blocked" or (task.name .. " " .. task.detail):lower():find("blocked", 1, true) ~= nil
end

-- The dossier, drawn with plain text and highlights to fit `width` cells. Returns the
-- lines, their highlights ({ line, col, end_col, group }, 0-based bytes) and what can
-- be acted on: { kind = "link", line, col, end_col, url, title } for each link,
-- { kind = "fold", name, line, col, end_col } for each fold toggle and { kind = "tab",
-- uid, title, line, col, end_col } for each related tab. opts:
--   width        the text width (DEFAULT_WIDTH)
--   status       the tab's status (needs_you, working, done), or nil outside a tab
--   needs_you    what the tab's Claude is asking while it waits ("" without a message)
--   open         { decisions = true, details = true } for the folds shown open
--   part_of      { name, uid }: the tab this one sits under (lua/floatterm/groups)
--   workstreams  the tabs under this one, each { uid, name, status, needs_you, now,
--                percent, done, total, tasks } (lua/floatterm/groups M.dossier_opts)
--   found        in the box, what the tab offered you, each { text, note, acted,
--                index } (lua/floatterm/remote M.found_rows): a { kind = "found",
--                index, line, col, end_col } target each
--   only_found   in the box, only what the tab found, for a tab without a summary
--   ask          in the box, an Ask's answer card instead of the dossier: { question,
--                closes_in, kept } (lua/floatterm/asks M.card), with a { kind =
--                "follow_up", text, line, col, end_col } target per follow-up
function M.render(data, opts)
  opts = opts or {}
  data = M.normalise(data)
  local width = math.max(10, opts.width or DEFAULT_WIDTH)
  -- Narrower than M.NARROW (the tab bar's column): the notes beside links and tasks go
  -- but for the task in progress or blocked, whose note gets a line of its own; the
  -- progress bar gets a line of its own across the width; hashtags go to the end; and
  -- decisions and details aren't shown (the large float has them).
  --
  -- With opts.box (the box under the tab bar, lua/floatterm/tabbar) it's always drawn
  -- narrow, and the title, the summary and what Claude is doing wrap instead of being
  -- cut, there are no hashtags, and it ends in a footer: how to open the full view and
  -- a button each for Decisions and Details. The footer's row count comes back fourth,
  -- so it can be kept when the box is too short for everything.
  local box = opts.box
  -- The full view (opts.full, Ctrl+Shift+o) wraps the title, the summary and what
  -- Claude is doing in full too; the box keeps them to a few lines.
  local whole = box or opts.full
  local most = box and 2 or math.huge
  local narrow = box or width < M.NARROW
  local open = opts.open or {}
  local lines, highlights, targets = {}, {}, {}
  local function add(line)
    table.insert(lines, line)
    return #lines - 1
  end
  local function highlight(row, col, end_col, group)
    if group and end_col > col then
      table.insert(highlights, { line = row, col = col, end_col = end_col, group = group })
    end
  end
  -- A line from pieces { text, group }, appended to `line` (" " by default). Returns
  -- the line; the highlights go on row #lines (the line about to be added).
  local function compose(pieces, line)
    line = line or " "
    local row = #lines
    for _, piece in ipairs(pieces) do
      highlight(row, #line, #line + #piece[1], piece[2])
      line = line .. piece[1]
    end
    return line
  end
  -- An icon and a coloured title, with a thin rule to the edge.
  local function heading(section)
    local spec = SECTIONS[section]
    if #lines > 0 then
      add ""
    end
    local label = spec[1] .. " " .. spec[2]
    local rule = string.rep("─", math.max(0, width - 2 - width_of(label)))
    add(compose { { label, spec[3] }, { rule ~= "" and (" " .. rule) or "", RULE_HL } })
  end

  local function rule()
    add(compose { { string.rep("─", math.max(1, width - 2)), RULE_HL } })
  end
  -- A line of words with one key in it picked out, e.g. "click one, or f for...". Cut
  -- plain when it doesn't fit.
  local function with_key(before, key, after)
    local whole = before .. key .. after
    if width_of(whole) > width - 1 then
      add(compose { { fit(whole, width - 1), "Comment" } })
    else
      add(compose { { before, "Comment" }, { key, "FloatTermNotesKeyHint" }, { after, "Comment" } })
    end
  end
  -- What the tab offered you (opts.found, from lua/floatterm/remote M.found_rows):
  -- "Found", a ↗ line for each that a click acts on, and how to bring the pop-up back.
  -- Returns whether there was anything.
  local function found_section()
    local found = opts.found or {}
    if #found == 0 then
      return false
    end
    add(compose { { "Found", "Comment" } })
    for i, entry in ipairs(found) do
      local note = entry.note ~= "" and (" · " .. entry.note) or ""
      local label = fit(entry.text, math.max(1, width - 3 - width_of(note)))
      local row = #lines
      local line = compose {
        { "↗ ", "FloatTermNotesAskMark" },
        { label, entry.acted and "Comment" or LINK_HL },
        { note, "Comment" },
      }
      add(line)
      table.insert(targets, { kind = "found", index = entry.index or i, line = row, col = 1, end_col = #line })
    end
    with_key("click one, or ", "f", " for the Found pop-up")
    return true
  end

  -- An Ask's box (opts.ask: { question, closes_in, kept }): the latest question, the
  -- answer on a line or so with its Yes, No or Here coloured, what it found, the
  -- follow-ups to send with a click or n, and when it closes. The last line is the
  -- footer.
  if box and opts.ask then
    local question = data.question ~= "" and data.question or one_line(opts.ask.question)
    if question ~= "" then
      for i, line in ipairs(wrap_most(question, width, " ❝ ", "   ", 2)) do
        local row = #lines
        if i == 1 then
          highlight(row, 1, 1 + #"❝", "FloatTermNotesAskMark")
        end
        highlight(row, i == 1 and #" ❝ " or 3, #line, TITLE_HL)
        add(line)
      end
    end
    local answer = data.answer ~= "" and data.answer or data.now
    if answer ~= "" then
      local verdict = answer:match "^(%a+):"
      local group = verdict
        and ({ Yes = "FloatTermNotesYes", No = "FloatTermNotesNo", Here = "FloatTermNotesHere" })[verdict]
      if group then
        highlight(#lines, 1, 2 + #verdict, group)
      end
      for _, line in ipairs(wrap_most(answer, width, " ", " ", 3)) do
        add(line)
      end
    end
    if #(opts.found or {}) > 0 then
      rule()
      found_section()
    end
    if #data.follow_ups > 0 then
      rule()
      with_key("Ask next · click, or ", "n", " to pick")
      for _, follow_up in ipairs(data.follow_ups) do
        local row = #lines
        local line = compose { { "› ", "FloatTermNotesAskMark" }, { fit(follow_up, width - 3), LINK_HL } }
        add(line)
        table.insert(targets, { kind = "follow_up", text = follow_up, line = row, col = 1, end_col = #line })
      end
    end
    local footer_from = #lines
    if opts.status == "needs_you" or opts.needs_you ~= nil then
      local message = text(opts.needs_you):gsub("%s+", " ")
      add(compose {
        { fit("● needs you" .. (message ~= "" and (" · " .. message) or ""), width - 1), "FloatTermNotesAsking" },
      })
    elseif opts.status == "working" then
      add(compose { { "◌ working", "Comment" } })
    elseif opts.status == "done" then
      local left = opts.ask.kept and "✓ done · kept · "
        or opts.ask.closes_in and ("✓ done · closes in " .. opts.ask.closes_in .. " · ")
        or "✓ done · "
      with_key(left, "p", opts.ask.kept and " let it close" or " keep")
    end
    return lines, highlights, targets, #lines - footer_from
  end

  -- A tab's box starts with what it found, then the summary. A tab with no summary
  -- (a shell, say) gets a box of only what it found (opts.only_found).
  if box and opts.only_found then
    found_section()
    return lines, highlights, targets, 0
  elseif box and found_section() then
    rule()
  end

  -- Header: the ticket key as a badge and the title, the tab this sits under, the state
  -- with what Claude is doing and the bar, the hashtags.
  if data.title ~= "" and whole then
    -- Up to two lines, the ticket key's badge on the first.
    local key, rest = split_key(data.title)
    local badge = key and (" " .. key .. " ") or "✳ "
    local first = " " .. badge .. (key and " " or "")
    local body = key and rest or data.title
    local wrapped = body ~= "" and wrap_most(body, width, first, "   ", most) or { " " .. badge }
    for i, line in ipairs(wrapped) do
      local row = #lines
      if i == 1 then
        highlight(row, 1, 1 + #badge, key and "FloatTermNotesKey" or "Comment")
        highlight(row, #first, #line, TITLE_HL)
      else
        highlight(row, 3, #line, TITLE_HL)
      end
      add(line)
    end
  elseif data.title ~= "" then
    local key, rest = split_key(data.title)
    local pieces = {}
    if key then
      table.insert(pieces, { " " .. key .. " ", "FloatTermNotesKey" })
      if rest ~= "" then
        table.insert(pieces, { " " .. fit(rest, math.max(1, width - 4 - width_of(key))), TITLE_HL })
      end
    else
      table.insert(pieces, { "✳ ", "Comment" })
      table.insert(pieces, { fit(data.title, width - 3), TITLE_HL })
    end
    add(compose(pieces))
  end
  if opts.part_of then
    local name = fit(opts.part_of.name, math.max(1, width - 12))
    local line = compose { { "↳ part of ", "Comment" } }
    local col = #line
    line = compose({ { name, LINK_HL } }, line)
    local row = add(line)
    table.insert(targets, {
      kind = "tab",
      uid = opts.part_of.uid,
      title = opts.part_of.name,
      line = row,
      col = col,
      end_col = col + #name,
    })
  end
  -- What the session is about, under the title.
  if box and data.summary ~= "" then
    for _, line in ipairs(wrap_most(one_line(data.summary), width, " ", " ", 3)) do
      add(line)
    end
  elseif whole and data.summary ~= "" then
    -- In full, between two rules and from the left edge, so it yanks cleanly.
    local rule = string.rep("─", math.max(1, width - 1))
    add(compose { { rule, RULE_HL } })
    for _, line in ipairs(wrap(one_line(data.summary), width - 1, "", "")) do
      add(line)
    end
    add(compose { { rule, RULE_HL } })
  end

  local bar = nil
  if #data.tasks > 0 then
    local percent, done, total = M.progress(data.tasks)
    local colour = bar_colour(data.tasks, opts.status)
    if narrow then
      bar = bar_pieces(percent, math.max(6, width - 7), colour)
      table.insert(bar, { (" %d%%"):format(percent), "FloatTermNotesPercent" .. colour })
    else
      bar = bar_pieces(percent, math.max(6, math.min(16, math.floor(width / 6))), colour)
      table.insert(bar, { (" %d%%"):format(percent), "FloatTermNotesPercent" .. colour })
      table.insert(bar, { (" %d/%d"):format(done, total), "Comment" })
    end
  end
  local bar_width = 0
  for _, piece in ipairs(bar or {}) do
    bar_width = bar_width + width_of(piece[1])
  end
  -- The left part as pieces { text, group }, cut together to the room left of the bar.
  local pieces = {}
  local asking = opts.status == "needs_you" or opts.needs_you ~= nil
  if asking then
    local message = text(opts.needs_you):gsub("%s+", " ")
    table.insert(pieces, { " ● needs you ", "FloatTermNotesStateNeedsYou" })
    if message ~= "" then
      table.insert(pieces, { " " .. message, "FloatTermNotesAsking" })
    end
  elseif STATES[opts.status] then
    local state = STATES[opts.status]
    table.insert(pieces, { " " .. state[1] .. " " .. state[2] .. " ", state[3] })
    if data.now ~= "" then
      table.insert(pieces, { " " .. data.now })
    end
  elseif data.now ~= "" then
    table.insert(pieces, { data.now })
  end
  local room = width - 1 - (bar and (bar_width + GAP) or 0)
  -- Too narrow for both: the bar goes on a line of its own.
  local own_line = bar and #pieces > 0 and (room < 12 or narrow)
  if own_line then
    room = width - 1
  end
  if whole and #pieces > 0 then
    -- The state's badge, then what Claude is doing (or asking) on up to two lines.
    local badge, said
    if asking or STATES[opts.status] then
      badge, said = pieces[1], pieces[2]
    else
      said = pieces[1]
    end
    local first = " " .. (badge and (badge[1] .. " ") or "")
    local wrapped = said and wrap_most(vim.trim(said[1]), width, first, "   ", most) or { " " .. badge[1] }
    for i, line in ipairs(wrapped) do
      local row = #lines
      if i == 1 and badge then
        highlight(row, 1, 1 + #badge[1], badge[2])
      end
      if said then
        highlight(row, i == 1 and #first or 3, #line, said[2])
      end
      add(line)
    end
  elseif #pieces > 0 then
    local fitted = {}
    local used = 0
    for _, piece in ipairs(pieces) do
      local left = room - used
      if left <= 0 then
        break
      end
      local part = fit(piece[1], left)
      table.insert(fitted, { part, piece[2] })
      used = used + width_of(part)
    end
    if bar and not own_line then
      table.insert(fitted, { string.rep(" ", width - 1 - used - bar_width) })
      vim.list_extend(fitted, bar)
      bar = nil
    end
    add(compose(fitted))
  end
  if bar then
    add(compose(bar, narrow and " " or string.rep(" ", math.max(1, width - bar_width))))
  end
  local function hashtags()
    if #data.hashtags == 0 then
      return
    end
    -- Pills, each in the next of a few colours, until the line is full.
    local fitted, used = {}, 1
    for i, tag in ipairs(data.hashtags) do
      local pill = " " .. tag .. " "
      local extra = width_of(pill) + (i > 1 and 1 or 0)
      if used + extra > width then
        break
      end
      if i > 1 then
        table.insert(fitted, { " " })
      end
      table.insert(fitted, { pill, TAG_HLS[(i - 1) % #TAG_HLS + 1] })
      used = used + extra
    end
    if #fitted > 0 then
      add(compose(fitted))
    end
  end
  if not narrow then
    hashtags()
  end

  -- Two columns, the right one starting in one column for every row. Each row is
  -- { prefix, prefix_group, left, left_group, right, right_group, refs }; the left side
  -- is cut first, as the notes are short, then the right with … to what's left. With
  -- refs, PR and ticket references in the right side stand out.
  local function columns(rows)
    local avail = width - 2
    if narrow then
      local out = {}
      for _, r in ipairs(rows) do
        local line, row = "  ", #lines
        if r.prefix ~= "" then
          highlight(row, #line, #line + #r.prefix, r.prefix_group)
          line = line .. r.prefix
        end
        -- A short note (a link's "Merged") still fits on the right in the box.
        local note = box and r.inline and r.right ~= "" and width_of(r.right) <= 10 and r.right or nil
        local room = avail - width_of(r.prefix) - (note and (width_of(note) + GAP) or 0)
        local left = fit(r.left, math.max(1, room))
        highlight(row, #line, #line + #left, r.left_group)
        line = line .. left
        if note then
          line = line .. string.rep(" ", math.max(GAP, width - 1 - width_of(line) - width_of(note)))
          highlight(row, #line, #line + #note, r.right_group)
          line = line .. note
        end
        add(line)
        table.insert(out, { row = row, col = 2 + #r.prefix, end_col = 2 + #r.prefix + #left })
        if r.keep_note and r.right ~= "" then
          local note = fit(r.right, math.max(1, avail - 2))
          local note_row = #lines
          highlight(note_row, 4, 4 + #note, r.right_group)
          add("    " .. note)
        end
      end
      return out
    end
    local widest_left, widest_right = 0, 0
    for _, r in ipairs(rows) do
      widest_left = math.max(widest_left, width_of(r.prefix .. r.left))
      widest_right = math.max(widest_right, width_of(r.right))
    end
    local column = widest_left
    if widest_left + GAP + widest_right > avail then
      local right_room = math.min(widest_right, math.max(6, math.floor(avail * 0.4)))
      column = math.max(1, math.min(widest_left, avail - GAP - right_room))
    end
    local out = {}
    for _, r in ipairs(rows) do
      local line, row = "  ", #lines
      if r.prefix ~= "" then
        highlight(row, #line, #line + #r.prefix, r.prefix_group)
        line = line .. r.prefix
      end
      local left = fit(r.left, math.max(1, column - width_of(r.prefix)))
      highlight(row, #line, #line + #left, r.left_group)
      line = line .. left
      local right_room = avail - column - GAP
      if r.right ~= "" and right_room >= 2 then
        line = line .. string.rep(" ", 2 + column - width_of(line) + GAP)
        local right = fit(r.right, right_room)
        local at = #line
        -- The right side's own colour around its references, so none overlap.
        local from = 1
        for _, ref in ipairs(r.refs and references(right) or {}) do
          highlight(row, at + from - 1, at + ref[1] - 1, r.right_group)
          highlight(row, at + ref[1] - 1, at + ref[2] - 1, REF_HL)
          from = ref[2]
        end
        highlight(row, at + from - 1, at + #right, r.right_group)
        line = line .. right
      end
      add(line)
      table.insert(out, { row = row, col = 2 + #r.prefix, end_col = 2 + #r.prefix + #left })
    end
    return out
  end

  if #data.links > 0 then
    heading "links"
    local rows = vim.tbl_map(function(link)
      local icon = LINK_ICONS[link_kind(link)]
      return {
        prefix = icon[1] .. " ",
        prefix_group = icon[2],
        left = link.title,
        left_group = LINK_HL,
        right = link.note,
        right_group = note_colour(link.note),
        inline = true,
      }
    end, data.links)
    for i, placed in ipairs(columns(rows)) do
      local link = data.links[i]
      table.insert(targets, {
        kind = "link",
        line = placed.row,
        col = placed.col,
        end_col = placed.end_col,
        url = link.url,
        title = link.title,
      })
    end
  end

  -- The tabs under this one: the bar over all of them, then each with its state, what
  -- it's doing (or asking) and a small bar of its own.
  local workstreams = opts.workstreams or {}
  if #workstreams > 0 then
    heading "workstreams"
    local sum, counted, blocked, asking_any, working = 0, 0, false, false, false
    for _, w in ipairs(workstreams) do
      if w.percent then
        sum, counted = sum + w.percent, counted + 1
        for _, task in ipairs(w.tasks or {}) do
          blocked = blocked or task.state == "blocked"
        end
      end
      asking_any = asking_any or w.status == "needs_you"
      working = working or w.status == "working"
    end
    local function colour_of(w)
      return bar_colour(w.tasks or {}, w.status)
    end
    local small = 6
    local right_width = small + 4 -- the bar and " 50%" (up to "100%")
    if counted > 0 then
      local overall = math.floor(sum / counted)
      local colour = blocked and "Error" or asking_any and "Warn" or working and "Info" or "Ok"
      local pieces = { { "overall ", "Comment" } }
      vim.list_extend(pieces, bar_pieces(overall, math.max(6, math.min(16, math.floor(width / 4))), colour))
      table.insert(pieces, { (" %d%%"):format(overall), "FloatTermNotesPercent" .. colour })
      local count = { ("  %d of %d with a plan"):format(counted, #workstreams), "Comment" }
      local used = 2
      for _, piece in ipairs(pieces) do
        used = used + width_of(piece[1])
      end
      -- Narrow: without the count.
      if used + width_of(count[1]) <= width then
        table.insert(pieces, count)
      end
      add(compose(pieces, "  "))
    end
    local widest = 0
    for _, w in ipairs(workstreams) do
      widest = math.max(widest, width_of(w.name))
    end
    local avail = width - 4 -- the indent, the glyph and its space
    local with_bar = avail - right_width - GAP >= 12
    local name_col = math.min(widest, math.max(6, math.floor(avail * 0.35)))
    for _, w in ipairs(workstreams) do
      local state = STATES[w.status] or { "✳", "new", nil, "FloatTermDone" }
      local line = "  "
      local row = #lines
      highlight(row, #line, #line + #state[1], state[4])
      line = line .. state[1] .. " "
      local name = fit(w.name, name_col)
      local name_at = #line
      highlight(row, #line, #line + #name, TITLE_HL)
      line = line .. name
      local room = avail - name_col - GAP - (with_bar and (right_width + GAP) or 0)
      local doing, group = w.now or "", "Comment"
      if w.needs_you then
        doing, group = w.needs_you ~= "" and w.needs_you or "needs you", "FloatTermNotesAsking"
      end
      if doing ~= "" and room >= 4 then
        line = line .. string.rep(" ", name_col - width_of(name) + GAP)
        doing = fit(doing, room)
        highlight(row, #line, #line + #doing, group)
        line = line .. doing
      end
      if with_bar and w.percent then
        local used = width_of(line)
        local pieces = bar_pieces(w.percent, small, colour_of(w))
        table.insert(pieces, { ("%4s"):format(w.percent .. "%"), "Comment" })
        line = compose(pieces, line .. string.rep(" ", width - right_width - used))
      end
      add(line)
      table.insert(targets, {
        kind = "tab",
        uid = w.uid,
        title = w.name,
        line = row,
        col = name_at,
        end_col = name_at + #name,
      })
    end
  end

  if #data.tasks > 0 then
    heading "plan"
    local rows = {}
    for _, task in ipairs(plan_rows(data.tasks)) do
      if task.folded then
        table.insert(rows, {
          prefix = "✓ ",
          prefix_group = "FloatTermNotesPlanDone",
          left = ("%d done"):format(task.folded),
          left_group = "Comment",
          right = "",
        })
      elseif task.more then
        table.insert(rows, {
          prefix = "· ",
          prefix_group = "Comment",
          left = ("%d more"):format(task.more),
          left_group = "Comment",
          right = "",
        })
      else
        local blocked = is_blocked(task)
        local symbol = SYMBOLS[blocked and "blocked" or task.state]
        local right = task.detail
        if task.state == "blocked" then
          right = "blocked" .. (right ~= "" and (": " .. right) or "")
        end
        table.insert(rows, {
          prefix = symbol[1] .. " ",
          prefix_group = symbol[2],
          left = task.name,
          left_group = blocked and "FloatTermNotesPlanBlocked" or (task.state == "pending" and "Comment" or nil),
          right = right,
          right_group = blocked and "FloatTermNotesNoteAmber" or "Comment",
          refs = true,
          keep_note = blocked or task.state == "in_progress",
        })
      end
    end
    columns(rows)
  end

  if box then
    -- The footer: a rule, how to open the full view, and its buttons, which a click
    -- opens the full view at.
    local footer_from = #lines
    add(compose { { string.rep("─", math.max(1, width - 2)), RULE_HL } })
    local hint = M.BOX_HINT[#M.BOX_HINT]
    for _, words in ipairs(M.BOX_HINT) do
      if width_of(words) <= width - 1 then
        hint = words
        break
      end
    end
    hint = fit(hint, width - 1)
    add(compose { { hint, "Comment" } })
    local line = " "
    for _, fold in ipairs(M.FOLDS) do
      local count = #data[fold.name]
      if count > 0 then
        local label = (" ▸ %s %d "):format(fold.label, count)
        if line ~= " " and width_of(line .. "  " .. label) > width then
          add(line)
          line = " "
        elseif line ~= " " then
          line = line .. "  "
        end
        local row, col = #lines, #line
        highlight(row, col, col + #label, "FloatTermNotesButton")
        table.insert(targets, { kind = "fold", name = fold.name, line = row, col = col, end_col = col + #label })
        line = line .. label
      end
    end
    if line ~= " " then
      add(line)
    end
    return lines, highlights, targets, #lines - footer_from
  end

  if narrow then
    if #data.hashtags > 0 then
      add ""
    end
    hashtags()
    return lines, highlights, targets
  end

  -- Decisions and details: a row of buttons, the key on each in a badge, folded by
  -- default, then whichever are open below it.
  local toggles = {}
  for _, fold in ipairs(M.FOLDS) do
    if #data[fold.name] > 0 then
      local label = (" %s %s %d "):format(open[fold.name] and "▾" or "▸", fold.label, #data[fold.name])
      local key = " " .. fold.key .. " "
      table.insert(toggles, { fold = fold, label = label, key = key, text = label .. key })
    end
  end
  if #toggles > 0 then
    add ""
    local together = " "
    for i, toggle in ipairs(toggles) do
      together = together .. (i > 1 and "  " or "") .. toggle.text
    end
    -- Too narrow for one line, a line each.
    local per_line = width_of(together) > width
    local line = " "
    for i, toggle in ipairs(toggles) do
      if per_line and i > 1 then
        add(line)
        line = " "
      elseif i > 1 then
        line = line .. "  "
      end
      local row, col = #lines, #line
      highlight(row, col, col + #toggle.label, "FloatTermNotesButton")
      highlight(row, col + #toggle.label, col + #toggle.text, "FloatTermNotesKeyCap")
      table.insert(targets, {
        kind = "fold",
        name = toggle.fold.name,
        line = row,
        col = col,
        end_col = col + #toggle.text,
      })
      line = line .. toggle.text
    end
    add(line)
    for _, toggle in ipairs(toggles) do
      local name = toggle.fold.name
      if open[name] then
        heading(name)
        for _, item in ipairs(data[name]) do
          for _, line in ipairs(wrap(item, width, "  - ", "    ")) do
            add(line)
          end
        end
      end
    end
  end
  return lines, highlights, targets
end

-- The dossier as plain text with the URLs written out, for Claude in the tab to read
-- and as the next run's current dossier.
function M.text(data)
  data = M.normalise(data)
  local lines = {}
  if data.title ~= "" then
    table.insert(lines, data.title)
  end
  if data.summary ~= "" then
    vim.list_extend(lines, vim.split(data.summary, "\n", { plain = true }))
  end
  if data.question ~= "" then
    table.insert(lines, "Question: " .. data.question)
  end
  if data.answer ~= "" then
    table.insert(lines, "Answer: " .. data.answer)
  end
  if data.now ~= "" then
    table.insert(lines, "Now: " .. data.now)
  end
  if #data.hashtags > 0 then
    table.insert(lines, table.concat(data.hashtags, " "))
  end
  local function section(heading, items)
    if #items > 0 then
      if #lines > 0 then
        table.insert(lines, "")
      end
      table.insert(lines, heading)
      vim.list_extend(lines, items)
    end
  end
  section(
    "Links",
    vim.tbl_map(function(link)
      return ("- %s%s: %s"):format(link.title, link.note ~= "" and (" (" .. link.note .. ")") or "", link.url)
    end, data.links)
  )
  if #data.tasks > 0 then
    section(
      ("Plan (%d%% done)"):format(percent_of(data.tasks)),
      vim.tbl_map(function(task)
        local detail = task.detail ~= "" and (": " .. task.detail) or ""
        return ("- [%s] %s%s"):format(SYMBOLS[task.state][3], task.name, detail)
      end, data.tasks)
    )
  end
  local function bullets(items)
    return vim.tbl_map(function(item)
      return "- " .. item
    end, items)
  end
  section("Ask next", bullets(data.follow_ups))
  section("Decisions", bullets(data.decisions))
  section("Details", bullets(data.details))
  return table.concat(lines, "\n")
end

-- Per tab id: { running, again, warned }.
local state = {}

local function find(id)
  for _, record in ipairs(require("floatterm").tabs()) do
    if record.id == id then
      return record
    end
  end
  return nil
end

local function wanted(record)
  return record
    and record.kind == "claude"
    and record.note_id
    and record.transcript_path
    and settings.get "claude_summary" ~= "off"
end

-- Whether `record` is the tab that keeps its note's Claude half: the first in tab order
-- that wants it.
local function keeps(record)
  if not wanted(record) then
    return false
  end
  for _, other in ipairs(require("floatterm").tabs()) do
    if wanted(other) and other.note_id == record.note_id then
      return other == record
    end
  end
  return false
end

local function warn_once(record, message)
  local tab = state[record.id]
  if tab and tab.warned then
    return
  end
  if tab then
    tab.warned = true
  end
  vim.notify("Claude's notes: " .. message, vim.log.levels.WARN)
end

-- Same rule as floatterm.notes, for until that module is there.
local start_folder = vim.uv.fs_realpath(vim.uv.cwd())

-- Where the tab's Claude notes are kept, or nil without a note_id. Only a missing notes
-- module falls back: an error from it (no folder for the notes) is the run's to handle.
function M.path(record)
  local ok, notes = pcall(require, "floatterm.notes")
  if ok then
    local paths = notes.paths(record)
    return paths and paths.claude
  end
  if not (record.note_id and start_folder) then
    return nil
  end
  return start_folder .. "/.nvim/fterm/notes/" .. record.note_id .. ".claude.md"
end

-- Where Claude's structured reply is kept beside the sheet at `path` (the .claude.md),
-- for the pane to draw at its own width.
function M.data_path(path)
  return (path:gsub("%.md$", ".json"))
end

-- Claude's summary for the tab `record` (its title, summary, tasks...), normalised, or
-- nil when it hasn't written one. For the finder and the Asks' tab list.
function M.read_data(record)
  local ok, data = pcall(function()
    local path = M.path(record)
    if not path then
      return nil
    end
    local file = io.open(M.data_path(path), "r")
    if not file then
      return nil
    end
    local text = file:read "*a"
    file:close()
    return M.normalise(vim.json.decode(text))
  end)
  return ok and data or nil
end

local REDACTED = "[redacted]"

-- Key names whose values are secrets: password, passwd or secret anywhere in the name,
-- or ending in token or api key (so max_tokens is kept).
local function secret_name(name)
  name = name:lower()
  return name:find "password"
    or name:find "passwd"
    or name:find "secret"
    or name:find "token$"
    or name:find "api[_%-]?key$"
end

local function entropy(text)
  local counts = {}
  for c in text:gmatch "." do
    counts[c] = (counts[c] or 0) + 1
  end
  local bits = 0
  for _, n in pairs(counts) do
    local p = n / #text
    bits = bits - p * math.log(p) / math.log(2)
  end
  return bits
end

local function mixed(text)
  return text:find "%u" and text:find "%l" and text:find "%d"
end

-- A long run of key characters is taken for a key when it mixes upper case, lower case
-- and digits in one long piece. Hex hashes (no upper case) and paths or branch names
-- made of short words between / - _ are kept.
local function looks_random(run)
  if #run < 40 or not mixed(run) then
    return false
  end
  -- An AWS secret access key: 40 characters of base64, no padding.
  if #run == 40 and not run:find "[_%-=]" and run:sub(1, 1) ~= "/" then
    return true
  end
  for piece in run:gmatch "[^/_%-]+" do
    if #piece >= 20 and mixed(piece) and entropy(piece) >= 3.5 then
      return true
    end
  end
  return false
end

-- `name=value`, `name: value`, `"name":"value"` (escaped quotes too, as in a tool's
-- JSON input) and `--name value`, for a secret name. Only the name and separator are
-- stepped over, so a name inside an unrelated value (a URL's ?token=) is still seen.
local function redact_values(text)
  local out, from = {}, 1
  while true do
    local s, e, name, quote = text:find("([%w_%-]+)[\\\"']*%s*[:=]%s*([\\\"']*)", from)
    if not s then
      break
    end
    table.insert(out, text:sub(from, e))
    from = e + 1
    -- A quoted value can hold spaces, so it runs to the closing quote.
    local _, value_end = text:find(quote ~= "" and "^[^\\\"'\n]+" or "^[^%s\\\"'&;,]+", from)
    if value_end and secret_name(name) then
      table.insert(out, REDACTED)
      from = value_end + 1
    end
  end
  table.insert(out, text:sub(from))
  text = table.concat(out)
  return (
    text:gsub("(%-%-([%w_%-]+)%s+)([^%s%-][^%s]*)", function(flag, name)
      if secret_name(name) then
        return flag .. REDACTED
      end
    end)
  )
end

-- Query (or fragment) parameters whose values are secrets, by a word in their name.
local SECRET_PARAMS = { "token", "key", "secret", "password", "passwd", "signature" }

-- A link kept whole but for the values of its secret parameters (?token=, a signed
-- URL's signature), as a document's or design's id looks like a random key.
local function redact_url(url)
  return (
    url:gsub("([?&;#])([^=&;#]+)=([^&;#]*)", function(sep, name, value)
      local lower = name:lower()
      for _, word in ipairs(SECRET_PARAMS) do
        if value ~= "" and lower:find(word, 1, true) then
          return sep .. name .. "=" .. REDACTED
        end
      end
    end)
  )
end

-- Replaces anything that looks like a secret with [redacted]: private keys, auth
-- headers and bearer tokens, password/secret/token/api key values, AWS, GitHub and
-- Slack keys, JWTs and long random strings. Links are set aside first and put back
-- after, whole but for secret parameters. Only ever sees text on its way to Claude.
local function redact(text)
  local urls = {}
  text = text:gsub("https?://[^%s\"'<>\\`]+", function(url)
    table.insert(urls, redact_url(url))
    return "\1" .. #urls .. "\2"
  end)
  local pem = "%-%-%-%-%-BEGIN[%u ]*PRIVATE KEY%-%-%-%-%-"
  text = text:gsub(pem .. ".-%-%-%-%-%-END[%u ]*PRIVATE KEY%-%-%-%-%-", REDACTED)
  -- One cut off before its end.
  text = text:gsub(pem .. "[%w%+/=%s\\]*", REDACTED)
  text = text:gsub("([Aa]uthorization[\\\"']*%s*[:=]%s*[\\\"']*)[^\n\"'\\]+", "%1" .. REDACTED)
  text = text:gsub("([Bb]earer%s+)([%w%-%._~%+/]+=*)", function(before, token)
    if #token >= 8 then
      return before .. REDACTED
    end
  end)
  text = redact_values(text)
  text = text:gsub("%f[%w]A[KS]IA" .. string.rep("[%u%d]", 16) .. "%f[^%w]", REDACTED)
  text = text:gsub("%f[%w]gh[pousr]_%w+", REDACTED)
  text = text:gsub("%f[%w]github_pat_[%w_]+", REDACTED)
  text = text:gsub("%f[%w]xox[abposr]%-[%w%-]+", REDACTED)
  text = text:gsub("%f[%w_%-]eyJ[%w_%-]+%.[%w_%-]+%.[%w_%-]*", REDACTED)
  text = text:gsub("[%w%+/=_%-]+", function(run)
    if looks_random(run) then
      return REDACTED
    end
  end)
  text = text:gsub("\1(%d+)\2", function(n)
    return urls[tonumber(n)]
  end)
  return text
end

-- Redacted before cutting, so a secret cut part-way can't slip through as a piece.
local function cut(text, limit)
  text = redact(text)
  if #text <= limit then
    return text
  end
  return text:sub(1, limit) .. " …"
end

-- The last `limit` characters, where a command's outcome usually is.
local function tail(text, limit)
  text = vim.trim(redact(text))
  if #text <= limit then
    return text
  end
  return "… " .. text:sub(-limit)
end

local function result_text(content)
  if type(content) == "string" then
    return content
  end
  local parts = {}
  for _, block in ipairs(type(content) == "table" and content or {}) do
    if type(block) == "table" and block.type == "text" and type(block.text) == "string" then
      table.insert(parts, block.text)
    end
  end
  return table.concat(parts, "\n")
end

-- The text of a user entry the person typed, or nil for anything else: tool results,
-- skill text and other entries Claude Code adds (isMeta), background tasks and other
-- sessions reporting back, and interruptions.
local function prompt_text(entry)
  if entry.type ~= "user" or entry.isMeta or entry.isSidechain or type(entry.message) ~= "table" then
    return nil
  end
  local origin = type(entry.origin) == "table" and entry.origin.kind or nil
  if origin == "peer" or origin == "task-notification" then
    return nil
  end
  local content = entry.message.content
  local text
  if type(content) == "string" then
    text = content
  elseif type(content) == "table" then
    local parts = {}
    for _, block in ipairs(content) do
      if type(block) ~= "table" or block.type == "tool_result" then
        return nil
      end
      if block.type == "text" and type(block.text) == "string" then
        table.insert(parts, block.text)
      end
    end
    text = table.concat(parts, "\n")
  else
    return nil
  end
  if text:match "^%s*%[Request interrupted" or text:match "^%s*<task%-notification>" then
    return nil
  end
  return text
end

local EDITS = { Edit = "Edited", MultiEdit = "Edited", Write = "Wrote", NotebookEdit = "Edited" }
-- Looking around is routine; only a failure is worth passing on.
local QUIET = { Read = true, Grep = true, Glob = true, LS = true, TodoWrite = true, ToolSearch = true }

-- The turn's lines from the entries after its prompt.
local function describe(entries)
  local lines, tools = {}, {}
  for _, entry in ipairs(entries) do
    local content = type(entry.message) == "table" and entry.message.content or nil
    if entry.isSidechain or type(content) ~= "table" then
      goto continue
    end
    for _, block in ipairs(content) do
      if type(block) ~= "table" then
        goto next_block
      end
      -- Anything in a block can be some other type in a transcript we don't expect.
      local text = type(block.text) == "string" and block.text or ""
      if entry.type == "assistant" and block.type == "text" and vim.trim(text) ~= "" then
        table.insert(lines, "Claude: " .. vim.trim(redact(text)))
      elseif entry.type == "assistant" and block.type == "tool_use" then
        local input = type(block.input) == "table" and block.input or {}
        tools[block.id or ""] = block.name
        if block.name == "Bash" then
          table.insert(lines, "$ " .. cut(tostring(input.command or ""), 400))
        elseif EDITS[block.name] then
          table.insert(lines, EDITS[block.name] .. " " .. tostring(input.file_path or input.notebook_path or "?"))
        elseif not QUIET[block.name] then
          local ok, json = pcall(vim.json.encode, input)
          table.insert(lines, "Tool " .. tostring(block.name) .. ": " .. cut(ok and json or "", 200))
        end
      elseif entry.type == "user" and block.type == "tool_result" then
        local name = tools[block.tool_use_id or ""]
        local failed = block.is_error == true
        local text = result_text(block.content)
        if name == "Bash" then
          table.insert(lines, "  -> " .. (failed and "failed: " or "ok: ") .. tail(text, failed and 400 or 200))
        elseif failed then
          table.insert(lines, "  -> " .. tostring(name or "tool") .. " failed: " .. tail(text, 200))
        elseif name and not EDITS[name] and not QUIET[name] then
          table.insert(lines, "  -> " .. cut(vim.trim(text), 200))
        end
      end
      ::next_block::
    end
    ::continue::
  end
  return lines
end

-- The latest turn from transcript `text` (JSONL), as text for Claude, or nil when no
-- prompt is in it. Walks back from the end, only decoding the lines that could be
-- part of a turn.
local function turn_from(text)
  local raw = vim.split(text, "\n", { plain = true, trimempty = true })
  local entries, prompt, branch = {}, nil, nil
  for i = #raw, 1, -1 do
    local line = raw[i]
    if line:find('"type":"user"', 1, true) or line:find('"type":"assistant"', 1, true) then
      local ok, entry = pcall(vim.json.decode, line, { luanil = { object = true, array = true } })
      if ok and type(entry) == "table" then
        -- The branch as the turn ended, as Claude may have switched during it.
        branch = branch or (type(entry.gitBranch) == "string" and entry.gitBranch ~= "" and entry.gitBranch or nil)
        prompt = prompt_text(entry)
        if prompt then
          break
        end
        table.insert(entries, 1, entry)
      end
    end
  end
  if not prompt then
    return nil
  end

  local head = (branch and ("Branch: " .. branch .. "\n") or "") .. "User: " .. cut(vim.trim(prompt), MAX_PROMPT)
  local body = table.concat(describe(entries), "\n")
  if #head + #body > MAX_TURN then
    body = "(earlier part of the turn left out)\n…" .. body:sub(-(MAX_TURN - #head))
  end
  return head .. "\n" .. body
end

local function read_file(path, offset, done)
  vim.uv.fs_open(path, "r", 438, function(open_err, fd)
    if open_err then
      return done(nil)
    end
    vim.uv.fs_fstat(fd, function(_, stat)
      local size = stat and stat.size or 0
      local from = math.max(0, size - (offset or size))
      vim.uv.fs_read(fd, size - from, from, function(_, data)
        vim.uv.fs_close(fd)
        if data and from > 0 then
          -- The first line was cut part-way.
          data = data:sub((data:find("\n", 1, true) or #data) + 1)
        end
        done(data, from > 0)
      end)
    end)
  end)
end

-- A transcript line we don't expect gives no turn rather than an error.
local function safe_turn_from(text)
  local ok, turn = pcall(turn_from, text)
  return ok and turn or nil
end

-- Calls done(turn or nil) with the latest turn in the transcript at `path`. The read
-- doesn't block, but the parsing runs in libuv's callback, which is on the main loop:
-- reading only the tail keeps that short.
function M.latest_turn(path, done)
  read_file(path, TAIL_BYTES, function(data, partial)
    local turn = data and safe_turn_from(data)
    if turn or not partial then
      return done(turn)
    end
    read_file(path, nil, function(whole)
      done(whole and safe_turn_from(whole))
    end)
  end)
end

-- Writes `text` to `path` through a temporary file beside it, so the pane never
-- reads half a sheet. A failed write leaves the old sheet and no temporary file.
local function write_atomically(path, text)
  local dir = vim.fn.fnamemodify(path, ":h")
  local made, mkdir_err = pcall(vim.fn.mkdir, dir, "p")
  if not made then
    return false, mkdir_err
  end
  local temp = dir .. "/." .. vim.fn.fnamemodify(path, ":t") .. "." .. vim.uv.os_getpid() .. ".tmp"
  local file, err = io.open(temp, "w")
  if not file then
    return false, err
  end
  local wrote, write_err = file:write(text)
  local closed, close_err = file:close()
  if not (wrote and closed) then
    os.remove(temp)
    return false, write_err or close_err
  end
  local ok, rename_err = vim.uv.fs_rename(temp, path)
  if not ok then
    os.remove(temp)
    return false, rename_err
  end
  return true
end

local function read_notes(path)
  local file = io.open(path, "r")
  if not file then
    return ""
  end
  -- Nil for something that isn't a readable file (a folder, say).
  local text = file:read "*a"
  file:close()
  return text or ""
end

-- The sheet from Claude's answer, without a code fence round it if it added one.
local function sheet_from(answer)
  answer = vim.trim(answer or "")
  answer = answer:gsub("^```%w*\n", ""):gsub("\n```$", "")
  return vim.trim(answer)
end

-- For tests: the last run's { cost_usd, duration_ms }, from claude's JSON output.
M.last = nil

local run

-- After a run: once more if a turn ended meanwhile, otherwise done.
local function finished(id)
  local tab = state[id]
  if not tab then
    return
  end
  if tab.again then
    tab.again = false
    local record = find(id)
    if keeps(record) then
      return run(record)
    end
  end
  tab.running = false
end

-- `fn` with any error ending the run, or the tab would stay running and its notes
-- would never update again. The guarded part must end with finished, or with handing
-- over to the next guarded part.
local function guarded(id, fn)
  return function(...)
    local ok, err = pcall(fn, ...)
    if not ok then
      warn_once({ id = id }, "update failed: " .. tostring(err):sub(1, 200))
      finished(id)
    end
  end
end

-- Whether a run started for note `note_id` may still write it: its tab is still open,
-- still wants notes, still has that note and is still the one keeping it.
local function may_write(id, note_id)
  local record = find(id)
  return keeps(record) and record.note_id == note_id
end

function run(record)
  local id, note_id = record.id, record.note_id
  -- An Ask gets its answer card rather than the dossier.
  local for_ask = require("floatterm.asks").is_ask(record)
  state[id].running = true

  -- The answer: written only if the run may still write this note.
  local function write(result)
    local decoded, out = pcall(vim.json.decode, result.stdout or "")
    out = decoded and type(out) == "table" and out or {}
    if result.code ~= 0 or out.is_error or type(out.result) ~= "string" then
      local reason = vim.trim((result.stderr or "") ~= "" and result.stderr or (result.stdout or ""))
      warn_once(record, "claude failed" .. (reason ~= "" and (": " .. cut(reason, 200)) or ""))
      return finished(id)
    end
    M.last = { cost_usd = out.total_cost_usd, duration_ms = out.duration_ms }
    -- The structured reply, written out as plain text; Claude's own text only if a
    -- reply somehow came back without it.
    local data = type(out.structured_output) == "table" and out.structured_output or nil
    local sheet = data and M.text(data) or sheet_from(out.result)
    -- The path again, from the note the run started with, not whatever the tab has now.
    local path = M.path { note_id = note_id }
    if sheet ~= "" and path and may_write(id, note_id) then
      local written, write_err = true, nil
      if data then
        written, write_err = write_atomically(M.data_path(path), vim.json.encode(data) .. "\n")
      else
        -- The pane draws from the .json when there is one, which would now be older.
        os.remove(M.data_path(path))
      end
      if written then
        written, write_err = write_atomically(path, sheet .. "\n")
      end
      if written then
        vim.api.nvim_exec_autocmds("User", { pattern = "FloatTermClaudeNotesChanged", data = { note_id = note_id } })
        -- The safety net: the turn ended with something for you that Claude didn't flag.
        if data and type(data.for_you) == "string" then
          local live = require("floatterm").record(record.buf)
          if live then
            require("floatterm.marks").from_summary(live, data.mark)
            require("floatterm.look").from_summary(live, data.for_you)
          end
        end
      else
        warn_once(record, "couldn't write " .. path .. ": " .. tostring(write_err))
      end
    end
    finished(id)
  end

  -- With the turn read: asks Claude for the new sheet.
  local function ask(path, turn)
    if not turn then
      return finished(id)
    end
    local current = vim.trim(read_notes(path))
    local input = redact(
      (for_ask and "Current card:\n" or "Current dossier:\n")
        .. (current ~= "" and current or "(empty)")
        .. "\n\nLatest turn:\n"
        .. turn
    )
    local model = settings.get "claude_notes_model"
    local command = {
      "claude",
      "-p",
      for_ask and "Update the answer card from the turn below." or "Update the dossier from the turn below.",
      "--model",
      MODELS[model] and model or "haiku",
      "--system-prompt",
      for_ask and ASK_INSTRUCTIONS or INSTRUCTIONS,
      "--tools",
      "",
      "--safe-mode",
      "--no-session-persistence",
      "--output-format",
      "json",
      "--json-schema",
      vim.json.encode(for_ask and ASK_SCHEMA or SCHEMA),
    }
    local opts = {
      cwd = record.cwd or vim.uv.cwd(),
      stdin = input,
      text = true,
      timeout = TIMEOUT_MS,
      env = { FLOATTERM_TAB_ID = "" },
    }
    local ok, err = pcall(vim.system, command, opts, function(result)
      vim.schedule(guarded(id, function()
        write(result)
      end))
    end)
    if not ok then
      warn_once(record, "couldn't start claude: " .. tostring(err))
      finished(id)
    end
  end

  guarded(id, function()
    local path = M.path(record)
    if not path then
      return finished(id)
    end
    if vim.fn.executable "claude" == 0 then
      warn_once(record, "claude isn't on PATH")
      return finished(id)
    end
    M.latest_turn(record.transcript_path, function(turn)
      vim.schedule(guarded(id, function()
        ask(path, turn)
      end))
    end)
  end)()
end

local function start(record, delay)
  state[record.id] = state[record.id] or {}
  local tab = state[record.id]
  if tab.running then
    tab.again = true
    return
  end
  tab.running = true
  vim.defer_fn(function()
    local live = find(record.id) or record
    if keeps(live) then
      run(live)
    else
      tab.running = false
    end
  end, delay)
end

-- Called by lua/floatterm/claude when a tab's Claude finishes a turn.
-- A Claude tab gets a note_id the first time it needs one, whether or not its notes
-- pane is open: every Claude tab gets a summary.
local function with_note(record)
  if record and record.kind == "claude" and not record.note_id and record.buf then
    local ok, notes = pcall(require, "floatterm.notes")
    if ok then
      return notes.ensure_id(record)
    end
  end
  return record
end

function M.on_stop(record)
  record = with_note(record)
  if keeps(record) then
    start(record, SETTLE_MS)
  end
end

-- Rewrites the notes from the latest turn now. `record` defaults to the tab showing.
function M.refresh(record)
  local floatterm = require "floatterm"
  record = with_note(record or floatterm.record(floatterm.current_buf() or -1))
  if settings.get "claude_summary" == "off" then
    vim.notify("Claude's notes: switched off in the settings", vim.log.levels.WARN)
  elseif not (record and record.kind == "claude") then
    vim.notify("Claude's notes: not a Claude tab", vim.log.levels.WARN)
  elseif not record.transcript_path then
    vim.notify("Claude's notes: no conversation yet", vim.log.levels.WARN)
  elseif not keeps(record) then
    vim.notify("Claude's notes: an earlier tab with these notes keeps them up to date", vim.log.levels.WARN)
  else
    start(record, 0)
  end
end

-- Rewrites an old-format sheet (from before Claude's notes came as data) in the
-- current shape now, rather than at the tab's next turn. Quiet: nothing is said when
-- it can't run (no conversation yet, another tab keeps these notes).
function M.upgrade(record)
  if settings.get "claude_summary" ~= "off" and record and record.transcript_path and keeps(record) then
    start(record, 0)
  end
end

-- A closed tab's run state goes with it.
vim.api.nvim_create_autocmd("User", {
  group = vim.api.nvim_create_augroup("floatterm_claude_notes", { clear = true }),
  pattern = "FloatTermTabsChanged",
  callback = function()
    for id in pairs(state) do
      if not find(id) then
        state[id] = nil
      end
    end
  end,
})

-- For tests.
M.turn_from = turn_from
M.redact = redact
M.state = state

return M
