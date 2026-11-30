-- The palette: Ctrl+Opt+p, from a terminal tab or normal mode, lists everything you can
-- go to or do from the floating terminal, one row each:
--   - every open tab with its number ("23  🐳 Steward 13  · ~/folder"), Asks as A1, A2
--   - every closed Claude session ("◇ title · closed 24 Nov  · ~/folder"), and every
--     closed Ask ("✳ question · asked 3 days ago"), which Enter reopens
--   - every action on the tab you were in when you opened it, or the one selected in the
--     tab bar when you opened it from there ("Action: Close tab    x"), with its direct
--     key, so the palette also teaches the keys. The title names that tab ("actions
--     apply to Steward 13", or "no tab" with the float hidden)
--   - always last, a button: "✳ Ask Claude: “what you typed” (Ctrl+s)" starts an Ask
--
-- What you type is matched, best first, against:
--   1. the tab's number or A number, when you type only that (23 or a2 puts it first)
--   2. every word you typed: tabs' names, labels, folders and Claude's summary title,
--      summary and tags; closed sessions' titles and folders; actions' names and the
--      other words they're known by ("kill" finds Close tab)
--   3. what was said: a moment after you stop typing, ripgrep searches the transcripts
--      of open Claude tabs and closed sessions for your exact words, and the line it
--      matched shows on the row
-- With nothing typed: open tabs in bar order, then actions, then closed sessions, newest
-- first. While the palette is open, the tab bar shows each tab's number.

local M = {}

local api = vim.api

-- How long after the last key the transcripts are searched.
M.DEBOUNCE_MS = 250
-- Shorter than this, or only a number, and the transcripts aren't searched.
local MIN_SEARCH = 3
local SNIPPET = 50

-- Where each kind of row sorts with nothing typed, and within each tier of matching.
local KIND_BASE = { tab = 0, action = 10000, session = 20000 }
local TIER = { empty = 100000, number = 200000, prefix = 300000, words = 400000, hit = 500000 }
local BUTTON_SCORE = 1e9

local function ft()
  return require "floatterm"
end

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
      -- A heading shows its first tab, so one with none has nowhere to go.
      if not ft().focus_buf(record.buf) and record.kind == "group" then
        vim.notify("floatterm: " .. name .. " is empty", vim.log.levels.INFO)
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

-- A lowercase prompt that's only a tab number ("23") or an A number ("a2").
local function is_number(prompt)
  return prompt:match "^%d+$" ~= nil or prompt:match "^a%d+$" ~= nil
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
  local command = vim.list_extend(
    { "rg", "--ignore-case", "--only-matching", "--max-count", "1", "--with-filename", "--no-line-number", "--", pattern },
    paths
  )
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

  local target = current_target()
  local rows = M.entries(target)
  local state = { rows = rows, target = target, hits = {}, hits_for = nil }
  session = state

  local paths = {}
  for _, row in ipairs(rows) do
    if row.transcript then
      paths[row.key] = row.transcript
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

  local function make_finder()
    return finders.new_table {
      results = rows,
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

  local target_name = target and one_line(ft().name(target)) or "no tab"
  picker = pickers.new({}, {
    prompt_title = "Go to tab · actions apply to " .. target_name,
    results_title = "Tabs, actions and closed sessions",
    finder = make_finder(),
    sorter = sorter,
    sorting_strategy = "ascending",
    layout_config = { prompt_position = "top" },
    attach_mappings = function(prompt_bufnr, map)
      actions.select_default:replace(function()
        local selected = action_state.get_selected_entry()
        choose(prompt_bufnr, selected and selected.value)
      end)
      map({ "i", "n" }, "<C-s>", function()
        choose(prompt_bufnr, rows[#rows])
      end)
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
