-- The palette: Ctrl+Opt+p, from a terminal tab or normal mode, lists everything you can
-- go to or do from the floating terminal, one row each:
--   - every open tab with its number ("23  🐳 Steward 13  · ~/folder"), Asks as A1, A2
--     and the Asks heading as A. Enter on a group heading takes you into the tab bar
--     on it, where its keys are listed
--   - every closed Claude session ("◇ title · closed 24 Nov  · ~/folder"), and every
--     closed Ask ("✳ question · asked 3 days ago"), which Enter reopens
--   - every action on the tab you were in when you opened it, or the one selected in the
--     tab bar when you opened it from there ("Action: Close tab    x"), with its direct
--     key, so the palette also teaches the keys. The title names that tab ("actions
--     apply to Steward 13", or "no tab" with the float hidden)
--   - with the Decisions filter on, every decision from the decisions mod
--     ("● d178 Sandbox client: its tokens act as root · tab 16", ● waiting, ✓ answered),
--     with the whole decision in a preview beside the list, shown only while the
--     Decisions filter is on so the list has the full width otherwise. Enter goes to the tab its
--     session is in, or reopens that session
--   - always last, a button: "✳ Ask Claude: “what you typed” (Ctrl+s)" starts an Ask
--
-- Three filters, shown with their keys in the list's title, turn rows on and off while
-- you type: Tabs (Alt+t: open tabs, Asks and actions), Sessions (Alt+s: closed sessions
-- and closed Asks) and Decisions (Alt+d). Tabs and Sessions are on each time it opens,
-- Decisions off, since there are over a thousand of them.
--
-- What you type is matched, best first, against:
--   1. the tab's number or A number, when you type only that (23 or a2 puts it first,
--      a the Asks heading)
--   2. every word you typed: tabs' names, labels, folders and Claude's summary title,
--      summary and tags; closed sessions' titles and folders; actions' names and the
--      other words they're known by ("kill" finds Close tab); decisions' ids, titles,
--      groups and scenarios
--   3. what was said: a moment after you stop typing, ripgrep searches the transcripts
--      of open Claude tabs and closed sessions for your exact words, and the line it
--      matched shows on the row (decisions aren't searched this way)
-- With nothing typed: open tabs in bar order, then actions, then decisions (when that
-- filter is on), then closed sessions, newest first. While the palette is open, the tab bar shows each tab's number.

local M = {}

local api = vim.api

-- How long after the last key the transcripts are searched.
M.DEBOUNCE_MS = 250
-- Shorter than this, or only a number, and the transcripts aren't searched.
local MIN_SEARCH = 3
local SNIPPET = 50

-- Where each kind of row sorts with nothing typed, and within each tier of matching.
-- Decisions go straight after the actions, so turning them on shows them without
-- scrolling past every closed session. Each base leaves room for the rows of its kind,
-- and all of them stay under a tier's 100000.
local KIND_BASE = { tab = 0, action = 10000, decision = 20000, session = 70000 }
local TIER = { empty = 100000, number = 200000, prefix = 300000, words = 400000, hit = 500000 }
local BUTTON_SCORE = 1e9

local function ft()
  return require "floatterm"
end

-- Which rows show when the palette opens, by filter. Reset on every open.
M.FILTER_DEFAULTS = { tabs = true, sessions = true, decisions = false }
M.filters = vim.deepcopy(M.FILTER_DEFAULTS)

-- Each filter's name and key, in the order the title shows them, and the row kinds it
-- covers. The button is always shown.
local FILTERS = {
  { name = "tabs", title = "Tabs", key = "Alt+t", lhs = "<M-t>", kinds = { tab = true, action = true } },
  { name = "sessions", title = "Sessions", key = "Alt+s", lhs = "<M-s>", kinds = { session = true } },
  { name = "decisions", title = "Decisions", key = "Alt+d", lhs = "<M-d>", kinds = { decision = true } },
}

local function one_line(s)
  return vim.trim((type(s) == "string" and s or ""):gsub("%s+", " "))
end

local function folder_of(cwd)
  return type(cwd) == "string" and vim.fn.fnamemodify(cwd, ":~") or ""
end

-- "24 Nov" for a time, without a leading zero (not every strftime knows %-d).
local function short_date(time)
  return tonumber(os.date("%d", time)) .. os.date(" %b", time)
end

-- "3 days ago" for how long ago `time` was.
local function ago(time, now)
  local seconds = math.max(0, (now or os.time()) - time)
  local function plural(n, unit)
    return n .. " " .. unit .. (n == 1 and "" or "s") .. " ago"
  end
  if seconds < 60 then
    return "just now"
  elseif seconds < 3600 then
    return plural(math.floor(seconds / 60), "minute")
  elseif seconds < 86400 then
    return plural(math.floor(seconds / 3600), "hour")
  end
  return plural(math.floor(seconds / 86400), "day")
end

-- An open tab's row.
local function tab_row(record, label, index)
  local asks = require "floatterm.asks"
  local data = record.kind == "claude" and require("floatterm.claude_notes").read_data(record) or nil
  local name = one_line(ft().name(record))
  local icon = asks.is_ask(record) and "🔎" or vim.trim(require("floatterm.emoji").glyph(record) or "")
  local text = label .. "  " .. (icon ~= "" and (icon .. " ") or "") .. name
  local folder = folder_of(record.cwd)
  if folder ~= "" then
    text = text .. "  · " .. folder
  end
  local words = table.concat({
    name,
    type(record.label) == "string" and record.label or "",
    record.cwd or "",
    data and data.title or "",
    data and data.summary or "",
    data and table.concat(data.hashtags or {}, " ") or "",
  }, " ")
  return {
    kind = "tab",
    label = label,
    text = text,
    index = index,
    key = "tab:" .. label,
    record = record,
    transcript = record.kind == "claude" and type(record.transcript_path) == "string" and record.transcript_path or nil,
    words = words:lower(),
    run = function()
      -- A heading takes you into the bar on it, where its keys (fold, rename, delete)
      -- are listed; the Asks heading unfolds there.
      if record.kind == "group" then
        require("floatterm.tabbar").enter_at(record)
      else
        ft().focus_buf(record.buf)
      end
    end,
  }
end

-- A closed session's row. `asked` is its entry in the Asks history, for a closed Ask.
local function session_row(entry, index, asked)
  local text
  if entry.ask then
    local title = one_line(asked and asked.title or entry.title)
    text = "✳ " .. title .. " · asked " .. ago(asked and asked.asked_at or entry.mtime)
  else
    text = "◇ " .. one_line(entry.title) .. " · closed " .. short_date(entry.mtime)
    local folder = folder_of(entry.cwd)
    if folder ~= "" then
      text = text .. "  · " .. folder
    end
  end
  return {
    kind = "session",
    text = text,
    index = index,
    key = "session:" .. entry.id,
    session = entry,
    transcript = entry.path,
    words = table.concat({ entry.title, asked and asked.title or "", entry.cwd or "" }, " "):lower(),
    run = function()
      local _, err = require("floatterm.sessions").reopen(entry)
      if err then
        vim.notify("floatterm: " .. err, vim.log.levels.WARN)
      end
    end,
  }
end

-- An action's row.
local function action_row(action, index)
  return {
    kind = "action",
    text = "Action: " .. action.name .. (action.key and ("    " .. action.key) or ""),
    index = index,
    key = "action:" .. action.name,
    action = action,
    words = ("action: " .. action.name .. " " .. table.concat(action.words or {}, " ")):lower(),
    run = function()
      action.run()
    end,
  }
end

-- Where a decision's session is: { record, label } for an open tab, or nil.
local function tab_for_session(session_id, labels)
  if type(session_id) ~= "string" then
    return nil
  end
  for _, record in ipairs(ft().tabs()) do
    if record.session_id == session_id and labels[record] then
      return { record = record, label = labels[record] }
    end
  end
  return nil
end

-- Goes to the tab decision `d`'s session is in, or reopens that session from the closed
-- ones, or says it can't.
local function go_to_decision(d)
  local open = tab_for_session(d.session, require("floatterm.numbers").all())
  if open then
    ft().focus_buf(open.record.buf)
    return
  end
  local sessions = require "floatterm.sessions"
  if d.session then
    for _, entry in ipairs(sessions.list()) do
      if entry.id == d.session then
        local _, err = sessions.reopen(entry)
        if err then
          vim.notify("floatterm: " .. err, vim.log.levels.WARN)
        end
        return
      end
    end
  end
  vim.notify("floatterm: the session for " .. d.id .. " isn't open or saved", vim.log.levels.WARN)
end

-- A decision's row: "● d178 title · tab 16", ● waiting, ✓ answered, ○ neither (parked,
-- or Claude's call), and "closed" when its session isn't in a tab.
local function decision_row(d, index, labels)
  local open = tab_for_session(d.session, labels)
  local mark = d.waiting and "●" or d.answer and "✓" or "○"
  return {
    kind = "decision",
    text = mark .. " " .. d.id .. " " .. one_line(d.title) .. " · " .. (open and ("tab " .. open.label) or "closed"),
    index = index,
    key = "decision:" .. d.repo .. "/" .. d.id,
    decision = d,
    words = table.concat({ d.id, d.title, d.group, d.scenario }, " "):lower(),
    run = function()
      go_to_decision(d)
    end,
  }
end

-- A row per decision (lua/floatterm/decisions), waiting ones first, newest first.
function M.decision_rows()
  local labels = require("floatterm.numbers").all()
  local rows = {}
  for i, d in ipairs(require("floatterm.decisions").list()) do
    table.insert(rows, decision_row(d, i, labels))
  end
  return rows
end

-- The preview of a decision row: title, group, state, the session it came from, its
-- scenario, and its options with the chosen one ticked. Nothing for other rows.
-- `closed` is { [session id] = closed session entry }, to name a closed session.
function M.preview_lines(row, closed)
  if not (row and row.kind == "decision") then
    return {}
  end
  local d = row.decision
  local lines = { d.id .. " · " .. one_line(d.title) }
  local about = {}
  for _, part in ipairs { d.group, d.state, d.section } do
    if type(part) == "string" and part ~= "" then
      table.insert(about, part)
    end
  end
  table.insert(lines, table.concat(about, " · "))
  local open = tab_for_session(d.session, require("floatterm.numbers").all())
  local entry = d.session and closed and closed[d.session]
  if open then
    table.insert(lines, "Session: tab " .. open.label .. " (" .. one_line(ft().name(open.record)) .. ")")
  elseif entry then
    table.insert(lines, "Session: closed, " .. one_line(entry.title))
  elseif d.session then
    table.insert(lines, "Session: " .. d.session .. ", not open or saved")
  else
    table.insert(lines, "Session: none recorded")
  end
  table.insert(lines, "")
  vim.list_extend(lines, vim.split(d.scenario or "", "\n", { plain = true }))
  table.insert(lines, "")
  table.insert(lines, "Options:")
  local chosen = d.answer and d.answer.option
  for i, option in ipairs(d.options or {}) do
    local number = type(option) == "table" and option.id or i
    local label = type(option) == "table" and one_line(option.label) or one_line(option)
    table.insert(lines, (number == chosen and "  ✓ " or "    ") .. number .. ". " .. label)
  end
  if d.answer and type(d.answer.text) == "string" and d.answer.text ~= "" then
    table.insert(lines, "")
    vim.list_extend(lines, vim.split("Answer: " .. d.answer.text, "\n", { plain = true }))
  end
  return lines
end

-- The list's title: each filter as a chip with its key, "[x]" on and "[ ]" off.
function M.filter_title(filters)
  local chips = {}
  for _, filter in ipairs(FILTERS) do
    table.insert(chips, (filters[filter.name] and "[x] " or "[ ] ") .. filter.title .. " · " .. filter.key)
  end
  return table.concat(chips, "   ")
end

-- Whether `row` shows with `filters`.
local function shows(row, filters)
  for _, filter in ipairs(FILTERS) do
    if filter.kinds[row.kind] then
      return filters[filter.name] == true
    end
  end
  return true
end

-- Every row for the palette opened on `target` (a tab's record, or nil): open tabs in
-- bar order, actions on the target, closed sessions newest first, then the button.
-- Each row is { kind = "tab"|"session"|"action"|"button", label, text, run, ... }:
-- `label` is a tab's number ("23" or "A2"), `text` what the row shows, `words` what it
-- matches, `transcript` the file ripgrep searches and `key` names it among the hits.
-- `run(typed)` does it; only the button uses what was typed.
function M.entries(target)
  local rows = {}
  local labels = require("floatterm.numbers").all()
  local tabs = 0
  for _, record in ipairs(ft().tabs()) do
    local label = labels[record]
    if label then
      tabs = tabs + 1
      table.insert(rows, tab_row(record, label, tabs))
    end
  end

  local ask_action
  local actions = 0
  for _, action in ipairs(require("floatterm.actions").list(target)) do
    -- The button does what "Ask Claude" does, so it isn't listed twice.
    if action.name == "Ask Claude" then
      ask_action = action
    else
      actions = actions + 1
      table.insert(rows, action_row(action, actions))
    end
  end

  local asked = {}
  for _, entry in ipairs(require("floatterm.asks").history()) do
    asked[entry.session_id] = entry
  end
  for i, entry in ipairs(require("floatterm.sessions").list()) do
    table.insert(rows, session_row(entry, i, asked[entry.id]))
  end

  table.insert(rows, {
    kind = "button",
    text = "✳ Ask Claude (Ctrl+s)",
    key = "button",
    words = "",
    run = function(typed)
      if ask_action then
        ask_action.run(typed)
      else
        require("floatterm.asks").start(typed, target)
      end
    end,
  })
  return rows
end

-- Every word of `prompt` (lowercase) is somewhere in `text`.
local function all_words(prompt, text)
  for word in prompt:gmatch "%S+" do
    if not text:find(word, 1, true) then
      return false
    end
  end
  return true
end

-- A lowercase prompt that's only a tab number ("23"), an A number ("a2") or "a" (the
-- Asks heading).
local function is_number(prompt)
  return prompt:match "^%d+$" ~= nil or prompt:match "^a%d*$" ~= nil
end

-- How well `row` matches `prompt`, lower is better, or nil for not at all. `hits` is
-- { [row.key] = the line its transcript matched } for this prompt. The button always
-- matches, last.
function M.score(row, prompt, hits)
  if row.kind == "button" then
    return BUTTON_SCORE
  end
  prompt = vim.trim(prompt:lower())
  local place = (KIND_BASE[row.kind] or 0) + (row.index or 0)
  if prompt == "" then
    return TIER.empty + place
  end
  if row.label and is_number(prompt) then
    local label = row.label:lower()
    if label == prompt then
      return TIER.number + place
    end
    if label:sub(1, #prompt) == prompt then
      return TIER.prefix + place
    end
  end
  if all_words(prompt, row.words) then
    return TIER.words + place
  end
  if hits and hits[row.key] then
    return TIER.hit + place
  end
  return nil
end

local function escape_regex(s)
  return (s:gsub("[%^%$%(%)%%%.%[%]%*%+%-%?%{%}%|\\/]", "\\%0"))
end

-- The line around a match in a transcript, without JSON's escapes.
local function clean_snippet(s)
  s = s:gsub("\\n", " "):gsub('\\"', '"'):gsub("\\t", " "):gsub("%s+", " ")
  return vim.trim(s)
end

-- Searches the transcripts in `paths_by_key` ({ [key] = path }) for `query` (as typed,
-- any case), then calls done({ [key] = the line it matched }). Returns the process, to
-- kill it early.
function M.search_transcripts(paths_by_key, query, done)
  local by_path, paths = {}, {}
  for key, path in pairs(paths_by_key) do
    if vim.uv.fs_stat(path) then
      if not by_path[path] then
        by_path[path] = {}
        table.insert(paths, path)
      end
      table.insert(by_path[path], key)
    end
  end
  if #paths == 0 or vim.fn.executable "rg" == 0 then
    done {}
    return nil
  end
  local pattern = (".{0,%d}%s.{0,%d}"):format(SNIPPET, escape_regex(query), SNIPPET)
  local command = vim.list_extend({
    "rg",
    "--ignore-case",
    "--only-matching",
    "--max-count",
    "1",
    "--with-filename",
    "--no-line-number",
    "--",
    pattern,
  }, paths)
  local ok, process = pcall(vim.system, command, { text = true }, function(result)
    local hits = {}
    for line in (result.stdout or ""):gmatch "[^\n]+" do
      for path, keys in pairs(by_path) do
        if line:sub(1, #path + 1) == path .. ":" then
          for _, key in ipairs(keys) do
            hits[key] = hits[key] or clean_snippet(line:sub(#path + 2))
          end
        end
      end
    end
    vim.schedule(function()
      done(hits)
    end)
  end)
  return ok and process or nil
end

-- The palette's state while it's open: its rows, target and transcript hits.
local session = nil

-- The tab actions apply to: the one selected in the tab bar when the palette opens from
-- there, else the tab showing; nil with the float hidden, so an action never lands on a
-- tab you can't see.
local function current_target()
  local in_bar = require("floatterm.tabbar").selected()
  if in_bar then
    return in_bar
  end
  if not ft().is_open() then
    return nil
  end
  local buf = ft().current_buf()
  return buf and ft().record(buf) or nil
end

-- The biggest part of the screen (`columns` wide, `lines` tall) left of, right of,
-- above or below `taken` ({ row, col, width, height }, 0-based), as the same shape, or
-- nil when nothing is taken. The palette goes there so it doesn't cover the tab bar.
function M.free_area(taken, columns, lines)
  if not taken then
    return nil
  end
  local right = taken.col + taken.width
  local bottom = taken.row + taken.height
  local areas = {
    { row = 0, col = 0, width = taken.col, height = lines },
    { row = 0, col = right, width = columns - right, height = lines },
    { row = 0, col = 0, width = columns, height = taken.row },
    { row = bottom, col = 0, width = columns, height = lines - bottom },
  }
  local function size(a)
    return math.max(a.width, 0) * math.max(a.height, 0)
  end
  table.sort(areas, function(a, b)
    return size(a) > size(b)
  end)
  return size(areas[1]) > 0 and areas[1] or nil
end

-- The screen the tab bar and its summary box take, borders included, or nil when the
-- bar isn't showing.
local function bar_area()
  local tabbar = require "floatterm.tabbar"
  local area
  for _, win in ipairs { tabbar.window() or false, tabbar.summary_window() or false } do
    if win and api.nvim_win_is_valid(win) then
      local pos = api.nvim_win_get_position(win)
      -- One cell each side for the border.
      local top, left = pos[1] - 1, pos[2] - 1
      local bottom = pos[1] + api.nvim_win_get_height(win) + 1
      local right = pos[2] + api.nvim_win_get_width(win) + 1
      if area then
        top, left = math.min(top, area.row), math.min(left, area.col)
        bottom, right = math.max(bottom, area.row + area.height), math.max(right, area.col + area.width)
      end
      area = { row = top, col = left, width = right - left, height = bottom - top }
    end
  end
  return area
end

-- The picker's usual layout, fitted into the free area beside the tab bar.
local function palette_layout(picker, columns, lines)
  local strategy = require("telescope.pickers.layout_strategies")[picker.layout_strategy]
  local free = M.free_area(bar_area(), columns, lines)
  if not free then
    return strategy(picker, columns, lines)
  end
  local layout = strategy(picker, free.width, free.height)
  for _, part in pairs(layout) do
    if type(part) == "table" then
      part.col = part.col and part.col + free.col
      part.line = part.line and part.line + free.row
    end
  end
  return layout
end

function M.open()
  local ok = pcall(require, "telescope")
  if not ok then
    vim.notify("floatterm: the palette needs telescope", vim.log.levels.WARN)
    return
  end
  local pickers = require "telescope.pickers"
  local finders = require "telescope.finders"
  local sorters = require "telescope.sorters"
  local actions = require "telescope.actions"
  local action_state = require "telescope.actions.state"
  local previewers = require "telescope.previewers"

  local target = current_target()
  local rows = M.entries(target)
  local state = { rows = rows, target = target, hits = {}, hits_for = nil, decision_rows = nil }
  session = state
  M.filters = vim.deepcopy(M.FILTER_DEFAULTS)

  local paths = {}
  local closed = {}
  for _, row in ipairs(rows) do
    if row.transcript then
      paths[row.key] = row.transcript
    end
    if row.session then
      closed[row.session.id] = row.session
    end
  end

  -- The bar numbers every tab while the palette is open.
  pcall(function()
    require("floatterm.tabbar").show_numbers(require("floatterm.numbers").all())
  end)

  local function prompt_now(prompt_bufnr)
    return action_state.get_current_picker(prompt_bufnr):_get_prompt()
  end

  local function display(item)
    local row = item.value
    local typed = vim.trim(state.prompt or "")
    if row.kind == "button" then
      return typed == "" and row.text or ("✳ Ask Claude: “" .. typed .. "” (Ctrl+s)")
    end
    local hit = state.hits_for == typed and state.hits[row.key] or nil
    if hit and not all_words(typed:lower(), row.words) then
      return row.text .. "  “" .. hit .. "”"
    end
    return row.text
  end

  -- The rows the filters let through; the decisions are read the first time they're on.
  local function visible()
    if M.filters.decisions and not state.decision_rows then
      state.decision_rows = M.decision_rows()
    end
    local out = {}
    for _, row in ipairs(rows) do
      if row.kind == "button" and M.filters.decisions then
        vim.list_extend(out, state.decision_rows)
      end
      if shows(row, M.filters) then
        table.insert(out, row)
      end
    end
    return out
  end

  local function make_finder()
    return finders.new_table {
      results = visible(),
      entry_maker = function(row)
        return { value = row, ordinal = row.words, display = display }
      end,
    }
  end

  local sorter = sorters.Sorter:new {
    scoring_function = function(_, prompt, _, item)
      state.prompt = prompt
      local hits = state.hits_for == vim.trim(prompt) and state.hits or nil
      return M.score(item.value, prompt, hits) or -1
    end,
  }

  local picker
  local timer = vim.uv.new_timer()
  local process = nil

  local function refresh()
    if picker and api.nvim_buf_is_valid(picker.prompt_bufnr) then
      picker:refresh(make_finder(), { reset_prompt = false })
    end
  end

  local function search(prompt_bufnr)
    local query = vim.trim(prompt_now(prompt_bufnr))
    if #query < MIN_SEARCH or is_number(query:lower()) or query == state.hits_for then
      return
    end
    if process then
      pcall(function()
        process:kill(15)
      end)
    end
    process = M.search_transcripts(paths, query, function(hits)
      if session ~= state or not api.nvim_buf_is_valid(prompt_bufnr) then
        return
      end
      if vim.trim(prompt_now(prompt_bufnr)) ~= query then
        return
      end
      state.hits, state.hits_for = hits, query
      if not vim.tbl_isempty(hits) then
        refresh()
      end
    end)
  end

  -- Closes the palette, then does `row` with what was typed.
  local function choose(prompt_bufnr, row)
    local typed = vim.trim(prompt_now(prompt_bufnr))
    actions.close(prompt_bufnr)
    if row then
      row.run(typed)
    end
  end

  -- Turns the filter `filter` on or off, keeping what was typed, and redraws the chips.
  local function toggle(filter, prompt_bufnr)
    M.filters[filter.name] = not M.filters[filter.name]
    picker.results_title = M.filter_title(M.filters)
    pcall(function()
      picker.layout.results.border:change_title(picker.results_title)
    end)
    -- The preview only has something to show for decisions, so it's there only while
    -- they are.
    local showing = picker.previewer ~= nil
    if showing ~= M.filters.decisions then
      require("telescope.actions.layout").toggle_preview(prompt_bufnr)
      picker.results_title = M.filter_title(M.filters)
      pcall(function()
        picker.layout.results.border:change_title(picker.results_title)
      end)
    end
    refresh()
  end

  -- The whole decision beside the list while a decision row is selected; empty otherwise.
  local previewer = previewers.new_buffer_previewer {
    title = "Decision",
    define_preview = function(self, item)
      api.nvim_buf_set_lines(self.state.bufnr, 0, -1, false, M.preview_lines(item.value, closed))
      pcall(function()
        vim.wo[self.state.winid].wrap = true
        vim.wo[self.state.winid].linebreak = true
      end)
    end,
  }

  local target_name = target and one_line(ft().name(target)) or "no tab"
  -- Telescope reads hide_on_startup from the first table only: the preview is hidden
  -- until Decisions is turned on (Alt+d), so the list starts at full width.
  picker = pickers.new({ preview = { hide_on_startup = true } }, {
    prompt_title = "Go to tab · actions apply to " .. target_name,
    results_title = M.filter_title(M.filters),
    finder = make_finder(),
    sorter = sorter,
    previewer = previewer,
    sorting_strategy = "ascending",
    get_window_options = palette_layout,
    layout_config = { prompt_position = "top" },
    attach_mappings = function(prompt_bufnr, map)
      actions.select_default:replace(function()
        local selected = action_state.get_selected_entry()
        choose(prompt_bufnr, selected and selected.value)
      end)
      map({ "i", "n" }, "<C-s>", function()
        choose(prompt_bufnr, rows[#rows])
      end)
      -- Telescope's own Alt keys don't include these; mapping them here wins anyway.
      for _, filter in ipairs(FILTERS) do
        map({ "i", "n" }, filter.lhs, function()
          toggle(filter, prompt_bufnr)
        end)
      end
      api.nvim_create_autocmd("TextChangedI", {
        buffer = prompt_bufnr,
        callback = function()
          timer:stop()
          timer:start(
            M.DEBOUNCE_MS,
            0,
            vim.schedule_wrap(function()
              if api.nvim_buf_is_valid(prompt_bufnr) then
                search(prompt_bufnr)
              end
            end)
          )
        end,
      })
      api.nvim_create_autocmd("BufWipeout", {
        buffer = prompt_bufnr,
        once = true,
        callback = function()
          timer:stop()
          if not timer:is_closing() then
            timer:close()
          end
          if process then
            pcall(function()
              process:kill(15)
            end)
          end
          if session == state then
            session = nil
          end
          pcall(function()
            require("floatterm.tabbar").show_numbers(nil)
          end)
        end,
      })
      return true
    end,
  })
  picker:find()
end

-- The open palette's state, for tests.
function M.session()
  return session
end

return M
