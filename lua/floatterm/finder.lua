-- The tab finder: Ctrl+Shift+t lists every tab with its number, for going to one by
-- number or by searching.
--
-- What you type is matched, best first, against:
--   1. the tab's number, when you type only digits (23 puts tab 23 first)
--   2. its name, label, folder, and Claude's summary title, summary and tags
--   3. what was said in it: every Claude tab's transcript is searched for your exact
--      words with ripgrep, a moment after you stop typing, and the line it matched shows
-- The last row is a button, "✳ Let Claude search for you" (or Ctrl+s): a small Claude
-- gets what you typed, each tab's number, name, folder and summary, and a read-only
-- search over the transcripts, so it can find a tab by what happened in it when you
-- don't remember the words. Its picks go to the top, each with why.
--
-- While the finder is open, the tab bar shows each tab's number. Enter goes to the tab.

local M = {}

local api = vim.api

-- How long after the last key the transcripts are searched.
M.DEBOUNCE_MS = 250
-- Shorter than this, or only digits, and the transcripts aren't searched.
local MIN_SEARCH = 3
local CLAUDE_TIMEOUT_MS = 120000
local SNIPPET = 50

local INSTRUCTIONS = [[
You help a developer find one of the tabs in their terminal. You're given what they typed and the list of tabs: each tab's number, name, folder, the title and summary of what its Claude session is about, and the path of its transcript (a JSONL file of the whole conversation). Find the tabs that fit what they typed. Names and summaries often aren't enough: search the transcripts with Grep, for their words and for other words the conversation would have used (they may say "the cookie thing" for a session that only said "SameSite"), and read around a match when you need to. Reply in the given schema with up to 5 tabs, best first, each with its number and why in at most 12 words ("asked about the dependabot vulnerability"). No tabs if nothing fits. UK English.]]

local SCHEMA = {
  type = "object",
  properties = {
    matches = {
      type = "array",
      maxItems = 5,
      items = {
        type = "object",
        properties = {
          number = { type = "integer" },
          why = { type = "string" },
        },
        required = { "number", "why" },
      },
    },
  },
  required = { "matches" },
}

local function ft()
  return require "floatterm"
end

local function one_line(s)
  return vim.trim((type(s) == "string" and s or ""):gsub("%s+", " "))
end

-- Claude's summary for `record`, normalised, or nil.
local function dossier(record)
  local ok, data = pcall(function()
    local notes = require "floatterm.claude_notes"
    local path = notes.path(record)
    if not path then
      return nil
    end
    local file = io.open(notes.data_path(path), "r")
    if not file then
      return nil
    end
    local text = file:read "*a"
    file:close()
    return notes.normalise(vim.json.decode(text))
  end)
  return ok and data or nil
end

-- One entry per tab, numbered as the bar's 1-9 and <leader>o 1-9 number them.
function M.entries()
  local out = {}
  for n, record in ipairs(ft().tabs()) do
    local data = record.kind == "claude" and dossier(record) or nil
    local name = ft().name(record)
    local folder = record.cwd and vim.fn.fnamemodify(record.cwd, ":~") or ""
    local entry = {
      number = n,
      record = record,
      name = name,
      folder = folder,
      title = data and data.title or "",
      transcript = record.kind == "claude" and type(record.transcript_path) == "string" and record.transcript_path
        or nil,
    }
    entry.text = table.concat({
      name,
      type(record.label) == "string" and record.label or "",
      record.cwd or "",
      entry.title,
      data and data.summary or "",
      data and table.concat(data.hashtags, " ") or "",
    }, " "):lower()
    table.insert(out, entry)
  end
  return out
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

-- The finder's state while it's open: hits from the transcripts and from Claude.
local session = nil

-- How well `entry` matches `prompt`, lower is better, or nil for not at all.
function M.score(entry, prompt, hits, picks)
  prompt = vim.trim(prompt:lower())
  if picks and picks[entry.number] then
    return picks[entry.number].rank
  end
  if prompt == "" then
    return 100 + entry.number
  end
  if prompt:match "^%d+$" then
    if entry.number == tonumber(prompt) then
      return 10
    end
    if tostring(entry.number):sub(1, #prompt) == prompt then
      return 20 + entry.number
    end
  end
  if all_words(prompt, entry.text) then
    return 200 + entry.number
  end
  if hits and hits[entry.number] then
    return 400 + entry.number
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

-- Searches the transcripts of `entries` for `query` (as typed, any case), then calls
-- done({ [number] = the line it matched }). Returns the process, to kill it early.
function M.search_transcripts(entries, query, done)
  local by_path, paths = {}, {}
  for _, entry in ipairs(entries) do
    if entry.transcript and vim.uv.fs_stat(entry.transcript) then
      by_path[entry.transcript] = by_path[entry.transcript] or {}
      table.insert(by_path[entry.transcript], entry.number)
      table.insert(paths, entry.transcript)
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
      for path, numbers in pairs(by_path) do
        if line:sub(1, #path + 1) == path .. ":" then
          for _, n in ipairs(numbers) do
            hits[n] = hits[n] or clean_snippet(line:sub(#path + 2))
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

-- The tab list as the small Claude reads it.
local function tab_list(entries)
  local lines = {}
  for _, entry in ipairs(entries) do
    local data = entry.record.kind == "claude" and dossier(entry.record) or nil
    local parts = { "Tab " .. entry.number, "name: " .. one_line(entry.name), "folder: " .. entry.folder }
    if data and data.title ~= "" then
      table.insert(parts, "title: " .. data.title)
    end
    if data and data.summary ~= "" then
      table.insert(parts, "summary: " .. one_line(data.summary))
    end
    if entry.transcript then
      table.insert(parts, "transcript: " .. entry.transcript)
    end
    table.insert(lines, table.concat(parts, " | "))
  end
  return table.concat(lines, "\n")
end

-- Asks the small Claude for the tabs that fit `query`, then calls done(picks, err),
-- picks being { [number] = { rank, why } }. Returns the process.
function M.ask_claude(entries, query, done)
  if vim.fn.executable "claude" == 0 then
    done(nil, "claude isn't on PATH")
    return nil
  end
  local projects = vim.fn.expand "~/.claude/projects"
  local command = {
    "claude",
    "-p",
    "Find the tabs that fit what I typed: " .. query,
    "--model",
    "haiku",
    "--system-prompt",
    INSTRUCTIONS,
    "--tools",
    "Grep,Read",
    "--allowedTools",
    "Grep,Read",
    "--add-dir",
    projects,
    "--safe-mode",
    "--no-session-persistence",
    "--output-format",
    "json",
    "--json-schema",
    vim.json.encode(SCHEMA),
  }
  local ok, process = pcall(vim.system, command, {
    cwd = vim.uv.fs_stat(projects) and projects or vim.uv.cwd(),
    stdin = "Tabs:\n" .. tab_list(entries),
    text = true,
    timeout = CLAUDE_TIMEOUT_MS,
    env = { FLOATTERM_TAB_ID = "" },
  }, function(result)
    local decoded, out = pcall(vim.json.decode, result.stdout or "")
    vim.schedule(function()
      if result.code ~= 0 or not decoded or type(out) ~= "table" or type(out.structured_output) ~= "table" then
        return done(nil, "Claude couldn't search")
      end
      local picks, valid = {}, {}
      for _, entry in ipairs(entries) do
        valid[entry.number] = true
      end
      for i, match in ipairs(out.structured_output.matches or {}) do
        local n = tonumber(match.number)
        if n and valid[n] and not picks[n] then
          picks[n] = { rank = i, why = one_line(match.why) }
        end
      end
      done(picks)
    end)
  end)
  if not ok then
    done(nil, "couldn't start claude")
    return nil
  end
  return process
end

local BUTTON = { button = true, number = math.huge }

-- The button row's text for the current state.
local function button_text(state, prompt)
  if state.asking then
    return "✳ Claude is searching for “" .. state.asking .. "”…"
  end
  if state.failed then
    return "✳ " .. state.failed .. " · Enter or Ctrl+s to try again"
  end
  if state.picks_for and state.picks_for == vim.trim(prompt) and vim.tbl_isempty(state.picks) then
    return "✳ Claude found nothing for “" .. state.picks_for .. "”"
  end
  return "✳ Let Claude search for you (Ctrl+s)"
end

function M.open()
  local ok = pcall(require, "telescope")
  if not ok then
    vim.notify("floatterm: the tab finder needs telescope", vim.log.levels.WARN)
    return
  end
  local pickers = require "telescope.pickers"
  local finders = require "telescope.finders"
  local sorters = require "telescope.sorters"
  local actions = require "telescope.actions"
  local action_state = require "telescope.actions.state"

  local entries = M.entries()
  local state = { hits = {}, hits_for = nil, picks = {}, picks_for = nil }
  session = state

  -- The bar numbers every tab while the finder is open.
  local numbers = {}
  for _, entry in ipairs(entries) do
    numbers[entry.record] = entry.number
  end
  pcall(function()
    require("floatterm.tabbar").show_numbers(numbers)
  end)

  local function prompt_now(prompt_bufnr)
    return action_state.get_current_picker(prompt_bufnr):_get_prompt()
  end

  local function display(item)
    local entry = item.value
    if entry.button then
      return button_text(state, state.prompt or "")
    end
    local text = ("%3d  %s"):format(entry.number, one_line(entry.name))
    if entry.folder ~= "" then
      text = text .. "  · " .. entry.folder
    end
    local pick = state.picks[entry.number]
    if pick then
      return text .. "  ✳ " .. pick.why
    end
    local hit = state.hits[entry.number]
    local prompt = vim.trim((state.prompt or ""):lower())
    if hit and not (prompt ~= "" and all_words(prompt, entry.text)) then
      return text .. "  “" .. hit .. "”"
    end
    return text
  end

  local function make_finder()
    local results = vim.list_extend({ unpack(entries) }, { BUTTON })
    return finders.new_table {
      results = results,
      entry_maker = function(entry)
        return { value = entry, ordinal = entry.button and "" or entry.text, display = display }
      end,
    }
  end

  local sorter = sorters.Sorter:new {
    scoring_function = function(_, prompt, _, item)
      state.prompt = prompt
      local entry = item.value
      if entry.button then
        return 10000
      end
      local hits = state.hits_for == vim.trim(prompt) and state.hits or nil
      local picks = state.picks_for == vim.trim(prompt) and state.picks or nil
      return M.score(entry, prompt, hits, picks) or -1
    end,
  }

  local picker
  local timer = vim.uv.new_timer()
  local process = { rg = nil, claude = nil }

  local function refresh()
    if picker and api.nvim_buf_is_valid(picker.prompt_bufnr) then
      picker:refresh(make_finder(), { reset_prompt = false })
    end
  end

  local function ask(prompt_bufnr)
    local query = vim.trim(prompt_now(prompt_bufnr))
    if query == "" or state.asking then
      return
    end
    state.asking, state.failed = query, nil
    refresh()
    process.claude = M.ask_claude(entries, query, function(picks, err)
      if session ~= state then
        return
      end
      state.asking = nil
      if not picks then
        state.failed = err
      else
        state.picks, state.picks_for = picks, query
      end
      refresh()
    end)
  end

  local function search(prompt_bufnr)
    local query = vim.trim(prompt_now(prompt_bufnr))
    if #query < MIN_SEARCH or query:match "^%d+$" or query == state.hits_for then
      return
    end
    if process.rg then
      pcall(function()
        process.rg:kill(15)
      end)
    end
    process.rg = M.search_transcripts(entries, query, function(hits)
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

  picker = pickers.new({}, {
    prompt_title = "Go to tab · a number, or search",
    results_title = "Tabs",
    finder = make_finder(),
    sorter = sorter,
    sorting_strategy = "ascending",
    layout_config = { prompt_position = "top" },
    attach_mappings = function(prompt_bufnr, map)
      actions.select_default:replace(function()
        local selected = action_state.get_selected_entry()
        if selected and selected.value.button then
          return ask(prompt_bufnr)
        end
        actions.close(prompt_bufnr)
        if selected then
          ft().focus_buf(selected.value.record.buf)
        end
      end)
      map({ "i", "n" }, "<C-s>", function()
        ask(prompt_bufnr)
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
          for _, p in pairs(process) do
            pcall(function()
              p:kill(15)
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

-- The open finder's state, for tests.
function M.session()
  return session
end

return M
