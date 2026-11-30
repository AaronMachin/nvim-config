-- Asks: a question for Claude in a tab of its own, to help you find your way around
-- your sessions and work ("where's the spec for this?", "did that PR get merged?").
--
-- An Ask is a Claude tab (record.ask) under the Asks heading, the bar's first row
-- (lua/floatterm/groups keeps it first). It runs in the folder of the tab you asked
-- from, so gh and git default to that repo, with a system prompt listing every tab and
-- where closed sessions are kept. When its answer names a tab or a session it offers
-- it straight away (`bin/floatterm-offer-tab`, a pop-up with Go to tab, Open as a tab
-- or Stay here), and `bin/floatterm-goto <uid>` takes you there when you ask.
-- The heading is folded unless you're on it or in an Ask, and goes once its last Ask
-- closes. Its box under the tab bar is an answer card (lua/floatterm/claude_notes): the
-- latest question, a one-line answer, what it found and follow-ups that a click or n
-- sends (M.send_follow_up). An Ask that has answered since you last had it on screen is unread
-- (ask_replied_at, set by the Stop hook, later than ask_seen_at, set by M.mark_seen)
-- and stays in view under the folded heading until you've looked. ask_answered_at is
-- only the closing clock: keeping an Ask and letting it go restarts it without making
-- the Ask unread. Each Ask is remembered (asks.history) once its Claude has a session, so it
-- can be found again after it closes.
--
-- An Ask closes itself `ask_hours` (a setting) after Claude's last answer, unless Claude
-- is working in it, it's waiting on you, it's the tab you were last in (on screen or
-- hidden), or you kept it with `p` in the bar. A 30-second timer (asks.setup) checks.

local M = {}

-- Where the Asks are remembered. A field so tests can move it.
M.history_path = vim.fn.stdpath "data" .. "/floatterm-asks.json"

-- The uid of the Asks heading; it never changes, so the bar and restore can find it.
M.UID = "asks"

-- How many remembered Asks are kept, newest first.
local HISTORY_MAX = 500

-- This repo's root, for the paths to bin/floatterm-goto and bin/floatterm-offer-tab in
-- the system prompt.
local REPO = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h:h")

local function ft()
  return require "floatterm"
end

local function one_line(s)
  return vim.trim((type(s) == "string" and s or ""):gsub("%s+", " "))
end

-- Where Claude Code keeps every session's transcript, closed ones included.
local function projects_dir()
  return vim.fn.expand "~" .. "/.claude/projects"
end

-- Where the decisions mod keeps every decision, a folder per repo, or nil without the
-- mod (no folder), so an Ask isn't pointed at something that isn't there.
local function decisions_dir()
  local root = require("floatterm.decisions").root
  return vim.fn.isdirectory(root) == 1 and root or nil
end

-- The Asks heading, or nil when there are no Asks.
function M.group()
  for _, record in ipairs(ft().tabs()) do
    if record.uid == M.UID then
      return record
    end
  end
  return nil
end

-- Whether `record` is an Ask.
function M.is_ask(record)
  return type(record) == "table" and record.ask == true
end

-- The Asks heading's buffer, made first in the bar when there isn't one. It goes again
-- once nothing is under it (made_by isn't "you").
function M.ensure_group()
  local group = M.group()
  if group then
    return group.buf
  end
  local first = ft().tabs()[1]
  return ft().new_group { label = "Asks", uid = M.UID, made_by = "asks", before = first and first.buf or nil }
end

-- Makes the tab `buf` an Ask under the Asks heading. For a new Ask, and for reopening
-- a closed one. Its closing clock starts now. A tab with no status yet (a reopened one,
-- waiting for you) is done, since only a done Ask closes on its own.
function M.adopt(buf)
  local group = M.ensure_group()
  local record = ft().record(buf)
  local status = record and record.status == nil and "done" or nil
  ft().update(buf, { ask = true, ask_answered_at = os.time(), status = status })
  require("floatterm.groups").set_parent(buf, group)
end

-- The tab list for the system prompt: one line per tab (not the Asks heading), with
-- its number, uid, name, folder, Claude's title and summary, and its transcript.
local function tab_lines()
  local floatterm = ft()
  local labels = require("floatterm.numbers").all()
  local notes = require "floatterm.claude_notes"
  local lines = {}
  for _, record in ipairs(floatterm.tabs()) do
    local label = labels[record]
    if label and record.uid ~= M.UID then
      local parts = {
        label,
        "uid: " .. tostring(record.uid),
        "name: " .. one_line(floatterm.name(record)),
        "folder: " .. (record.cwd and vim.fn.fnamemodify(record.cwd, ":~") or ""),
      }
      if record.kind == "group" then
        table.insert(parts, "a group heading")
      end
      local data = record.kind == "claude" and notes.read_data(record) or nil
      if data and data.title ~= "" then
        table.insert(parts, "title: " .. data.title)
      end
      if data and data.summary ~= "" then
        table.insert(parts, "summary: " .. one_line(data.summary))
      end
      if record.kind == "claude" and type(record.transcript_path) == "string" then
        table.insert(parts, "transcript: " .. record.transcript_path)
      end
      table.insert(lines, table.concat(parts, " | "))
    end
  end
  return lines
end

-- The system prompt an Ask's Claude starts with (added to Claude Code's own), for
-- `question` asked from the tab `from_record` (or nil).
function M.prompt_for(question, from_record)
  local floatterm = ft()
  local out = {
    "You're running in a tab of A's floating terminal in nvim. A opened you to help them find their way around their Claude sessions and their work: which session did what, where something is, whether something got done. Their question is your first prompt.",
  }
  if from_record then
    local label = require("floatterm.numbers").label(from_record)
    table.insert(
      out,
      ("A asked from tab %s (%s), in %s, which is the folder you're running in."):format(
        label or "?",
        floatterm.name(from_record),
        vim.fn.fnamemodify(from_record.cwd or vim.uv.cwd(), ":~")
      )
    )
  end
  table.insert(
    out,
    "The tabs open now, one per line: its number (Asks like you are A1, A2...), uid, name, folder, and for a Claude tab the title and summary its notes give and its transcript."
  )
  out[#out] = out[#out] .. "\n" .. table.concat(tab_lines(), "\n")
  vim.list_extend(out, {
    "Sessions that aren't open any more are the .jsonl transcripts under "
      .. projects_dir()
      .. "/, one folder per project folder.",
  })
  local decisions = decisions_dir()
  if decisions then
    table.insert(
      out,
      "Decisions A has made or been asked for are under "
        .. decisions
        .. '/<repo>/d<n>.json, one JSON file each, with its title, group, scenario, options, answer (the option chosen, and any text A gave) and the session it came from (`session`, the id of a transcript above). When A asks something vague like "I made a decision about the size budget, what was it?", search them (rg over that folder) before anything else, and say which session it came from. Ignore folders whose name contains "replay": they\'re from test runs, not A\'s work.'
    )
  end
  vim.list_extend(out, {
    "Read transcripts, and use gh and git to check pull requests and branches, but change nothing: no edits, commits, pushes, comments or merges.",
    ("When your answer names a tab or a session, run `%s/bin/floatterm-offer-tab <uid or session id>` straight away, without asking first: the tab's uid from the list above for an open tab, or the session id (the transcript's file name without .jsonl) for a closed one. It shows A a pop-up to go to that tab, open the session as a tab, or stay where they are, and prints what they picked (went, opened, stayed, or still waiting). Run it once per tab or session, and at most 3 times per answer."):format(
      REPO
    ),
    ("When A asks to go to a tab, run `%s/bin/floatterm-goto <uid>` with the tab's uid from the list above. Use the uid, not the number: numbers change as tabs come and go."):format(
      REPO
    ),
  })
  return table.concat(out, "\n\n")
end

-- Opens an Ask for `question` in the folder of `from_record` (the tab you asked from,
-- or nvim's folder) under the Asks heading, and takes you into it. Returns its buffer.
function M.start(question, from_record)
  local floatterm = ft()
  local cwd = from_record and from_record.cwd or vim.uv.cwd()
  -- "--" ends the options, so a question starting with "-" isn't read as one.
  local argv = {
    "claude",
    "--append-system-prompt",
    M.prompt_for(question, from_record),
    "--add-dir",
    projects_dir(),
  }
  local decisions = decisions_dir()
  if decisions then
    vim.list_extend(argv, { "--add-dir", decisions })
  end
  table.insert(argv, "--")
  table.insert(argv, question)
  local buf = require("agent").open(cwd, {
    argv = argv,
    label = vim.fn.strcharpart(one_line(question), 0, 30),
    show = true,
  })
  -- Claude starts on the question straight away.
  floatterm.update(buf, { ask_question = question, ask_started_at = os.time(), status = "working" })
  M.adopt(buf)
  floatterm.focus_buf(buf)
  return buf
end

-- Unfolds the Asks heading when `selected_record` (or, without one, the tab showing) is
-- the heading or an Ask, and folds it otherwise. Returns true when that changed it.
function M.sync_fold(selected_record)
  local group = M.group()
  if not group then
    return false
  end
  local floatterm = ft()
  local showing = floatterm.current_buf()
  local at = selected_record or (showing and floatterm.record(showing))
  local open = at == group or M.is_ask(at)
  local folded = (not open) or nil
  if group.children_folded == folded then
    return false
  end
  floatterm.update(group.buf, { children_folded = folded or vim.NIL })
  return true
end

-- Whether Claude has answered in the Ask `record` since you last had it on screen.
function M.is_unread(record)
  return M.is_ask(record)
    and type(record.ask_replied_at) == "number"
    and record.ask_replied_at > (tonumber(record.ask_seen_at) or 0)
end

-- Marks the Ask showing in the float as seen, so it folds away with the rest once you
-- leave it. Only while it's unread, so a redraw that calls this doesn't change the
-- record (and fire another redraw) every time.
function M.mark_seen()
  local floatterm = ft()
  local buf = floatterm.current_buf()
  local record = buf and floatterm.record(buf)
  if not (record and floatterm.layout().open and M.is_unread(record)) then
    return
  end
  floatterm.update(buf, { ask_seen_at = math.max(os.time(), record.ask_replied_at) })
end

-- How long, in seconds, before the Ask `record` closes, as of `now`: nil when it's kept,
-- not done, or Claude hasn't answered yet. Zero or less means its time is up.
function M.time_left(record, now)
  if not (M.is_ask(record) and record.status == "done" and not record.ask_kept) then
    return nil
  end
  if type(record.ask_answered_at) ~= "number" then
    return nil
  end
  return record.ask_answered_at + require("floatterm.settings").get "ask_hours" * 3600 - (now or os.time())
end

-- `seconds` as "1h 10m", "45m" or "under a minute". Rounds up, so the bar never says
-- less than what's left.
function M.format_left(seconds)
  if seconds < 60 then
    return "under a minute"
  end
  local minutes = math.ceil(seconds / 60)
  if minutes < 60 then
    return minutes .. "m"
  end
  return ("%dh %dm"):format(math.floor(minutes / 60), minutes % 60)
end

-- Closes every Ask whose time is up (as of `now`), the way x does without the question.
-- The Ask you were last in waits until you go to another tab, even with the float
-- hidden, since Ctrl+\ brings it back with whatever you'd half typed; one Claude is
-- working in or waiting on you in isn't `done`, so time_left leaves it alone.
function M.tick(now)
  local floatterm = ft()
  now = now or os.time()
  local current = floatterm.current_buf()
  for _, record in ipairs(vim.list_slice(floatterm.tabs())) do
    local left = M.time_left(record, now)
    if left and left <= 0 and record.buf ~= current then
      floatterm.close_tab(record.buf)
    end
  end
end

-- Keeps the Ask in `buf` from closing, or lets it close again from now.
function M.toggle_keep(buf)
  local record = ft().record(buf)
  if not M.is_ask(record) then
    return
  end
  if record.ask_kept then
    ft().update(buf, { ask_kept = vim.NIL, ask_answered_at = os.time() })
  else
    ft().update(buf, { ask_kept = true })
  end
end

-- What the Ask `record`'s answer card in the box under the tab bar needs beyond its
-- summary: the question it started with (until the summary has the latest), when it
-- closes and whether it's kept. nil for a tab that isn't an Ask.
function M.card(record)
  if not M.is_ask(record) then
    return nil
  end
  local left = M.time_left(record, os.time())
  return {
    question = record.ask_question,
    closes_in = left and M.format_left(math.max(0, left)) or nil,
    kept = record.ask_kept == true,
  }
end

-- The follow-up questions the Ask `record`'s summary suggests, up to two.
function M.follow_ups(record)
  if not M.is_ask(record) then
    return {}
  end
  local data = require("floatterm.claude_notes").read_data(record)
  return data and data.follow_ups or {}
end

-- Sends `text` to the Ask in `buf` as your next question, followed by Enter. Only once
-- Claude has answered (done): never while it's working or waiting on you, where it
-- would land in the middle of something. Returns whether it was sent.
function M.send_follow_up(buf, text)
  local record = ft().record(buf)
  if not (M.is_ask(record) and record.job and type(text) == "string" and text ~= "") then
    return false
  end
  if record.status ~= "done" then
    vim.notify("floatterm: Claude hasn't finished answering this Ask yet", vim.log.levels.INFO)
    return false
  end
  vim.fn.chansend(record.job, text .. "\r")
  return true
end

local timer = nil

-- Starts the 30-second check that closes Asks. Call once at startup.
function M.setup()
  if timer then
    return
  end
  timer = vim.uv.new_timer()
  timer:start(
    30000,
    30000,
    vim.schedule_wrap(function()
      pcall(M.tick)
    end)
  )
end

-- Every remembered Ask, newest first: { session_id, title, cwd, asked_at }.
function M.history()
  local file = io.open(M.history_path, "r")
  if not file then
    return {}
  end
  local text = file:read "*a"
  file:close()
  local ok, list = pcall(vim.json.decode, text)
  return ok and type(list) == "table" and list or {}
end

-- Remembers the Ask `record` once its Claude has a session (the Stop hook calls this
-- after each answer), so it can be found after it closes. Once per session.
function M.remember(record)
  if not (M.is_ask(record) and type(record.session_id) == "string") then
    return
  end
  local list = M.history()
  for _, entry in ipairs(list) do
    if entry.session_id == record.session_id then
      return
    end
  end
  table.insert(list, 1, {
    session_id = record.session_id,
    title = record.ask_question or ft().name(record),
    cwd = record.cwd,
    asked_at = record.ask_started_at or os.time(),
  })
  while #list > HISTORY_MAX do
    table.remove(list)
  end
  vim.fn.mkdir(vim.fn.fnamemodify(M.history_path, ":h"), "p")
  local tmp = M.history_path .. ".tmp"
  local file = io.open(tmp, "w")
  if not file then
    return
  end
  file:write(vim.json.encode(list))
  file:close()
  os.rename(tmp, M.history_path)
end

return M
