-- Closed sessions: every Claude session that isn't open in a tab any more, read from
-- the transcripts Claude Code keeps, so the palette can find one by its title or folder
-- and reopen it (`claude --resume`) where it ran. A session that was an Ask goes back
-- under the Asks heading, with the system prompt it started with.

local M = {}

-- Where Claude Code keeps a folder per project, each with one .jsonl per session. A
-- field so tests can move it.
M.root = vim.fn.expand "~/.claude/projects"

-- How much of each transcript is read for its folder and title.
local HEAD_BYTES = 64 * 1024

-- How long a title taken from the first prompt can be.
local TITLE_MAX = 60

-- Test runs that replay a session leave folders like -private-var-folders-x-T-replay-abc.
local REPLAY_FOLDER = "%-T%-replay%-"

-- What was read from each file, by path: { mtime, entry }, so a second list() reads
-- only files that changed.
local cache = {}

-- A prompt's text, from a message whose content is a string or a list of blocks.
local function prompt_text(message)
  local content = type(message) == "table" and message.content
  if type(content) == "string" then
    return content
  end
  if type(content) == "table" then
    for _, block in ipairs(content) do
      if type(block) == "table" and block.type == "text" and type(block.text) == "string" then
        return block.text
      end
    end
  end
  return nil
end

-- The first `HEAD_BYTES` of `path`, or nil.
local function read_head(path)
  local file = io.open(path, "r")
  if not file then
    return nil
  end
  local text = file:read(HEAD_BYTES)
  file:close()
  return text
end

-- { cwd, title } from a transcript's first lines, or nil for a `claude -p` run. The
-- title is the first summary line Claude Code stored (a "summary" or "ai-title" line),
-- else the first prompt a person typed.
local function read_transcript(path)
  local text = read_head(path)
  if not text then
    return nil
  end
  local cwd, summary, prompt
  for raw in text:gmatch "[^\n]+" do
    local ok, obj = pcall(vim.json.decode, raw)
    if ok and type(obj) == "table" then
      if obj.entrypoint == "sdk-cli" then
        return nil
      end
      cwd = cwd or (type(obj.cwd) == "string" and obj.cwd or nil)
      if not summary then
        local title = obj.type == "summary" and obj.summary or obj.type == "ai-title" and obj.aiTitle or nil
        if type(title) == "string" and title ~= "" then
          summary = title
        end
      end
      if not prompt and obj.type == "user" and not obj.isMeta then
        local words = prompt_text(obj.message)
        if words and vim.trim(words) ~= "" then
          prompt = words
        end
      end
    end
  end
  local title = summary or (prompt and vim.fn.strcharpart((prompt:gsub("%s+", " ")), 0, TITLE_MAX)) or ""
  return { cwd = cwd, title = vim.trim(title) }
end

-- Every session not open in a tab, newest first: { id, path, cwd, title, mtime, ask }.
-- Leaves out subagent transcripts (they're a level deeper), `claude -p` runs and test
-- replay folders.
function M.list()
  local open = {}
  for _, record in ipairs(require("floatterm").tabs()) do
    if record.session_id then
      open[record.session_id] = true
    end
  end
  local asked = {}
  for _, entry in ipairs(require("floatterm.asks").history()) do
    asked[entry.session_id] = true
  end

  local out = {}
  local seen = {}
  local projects = vim.uv.fs_scandir(M.root)
  while projects do
    local project, kind = vim.uv.fs_scandir_next(projects)
    if not project then
      break
    end
    local dir = M.root .. "/" .. project
    if (kind == "directory" or kind == nil) and not project:find(REPLAY_FOLDER) then
      local files = vim.uv.fs_scandir(dir)
      while files do
        local name = vim.uv.fs_scandir_next(files)
        if not name then
          break
        end
        local id = name:match "^(.+)%.jsonl$"
        if id and not open[id] then
          local path = dir .. "/" .. name
          seen[path] = true
          local stat = vim.uv.fs_stat(path)
          if stat and stat.type == "file" then
            local cached = cache[path]
            if not (cached and cached.mtime == stat.mtime.sec) then
              cached = { mtime = stat.mtime.sec, entry = read_transcript(path) or false }
              cache[path] = cached
            end
            if cached.entry then
              table.insert(out, {
                id = id,
                path = path,
                cwd = cached.entry.cwd,
                -- A transcript with no summary or prompt in its head still gets a name.
                title = cached.entry.title ~= "" and cached.entry.title or id:sub(1, 8),
                mtime = cached.mtime,
                ask = asked[id] == true,
              })
            end
          end
        end
      end
    end
  end
  for path in pairs(cache) do
    if not seen[path] then
      cache[path] = nil
    end
  end
  table.sort(out, function(a, b)
    if a.mtime ~= b.mtime then
      return a.mtime > b.mtime
    end
    return a.id < b.id
  end)
  return out
end

-- Reopens the session `entry` (from list) in its folder as a Claude tab and takes you
-- into it. An Ask goes back under Asks with its clock restarted, and gets its system
-- prompt again, since `claude --resume` doesn't keep the one it started with. Returns
-- the tab's buffer, or nil and why not.
function M.reopen(entry)
  if not entry.cwd then
    return nil, "no folder recorded for this session"
  end
  if vim.fn.isdirectory(entry.cwd) ~= 1 then
    return nil, ("folder %s is gone"):format(entry.cwd)
  end
  local asks = require "floatterm.asks"
  local question
  if entry.ask then
    for _, remembered in ipairs(asks.history()) do
      if remembered.session_id == entry.id then
        question = remembered.title
        break
      end
    end
    question = question or entry.title
  end
  local argv = { "claude", "--resume", entry.id }
  if question then
    vim.list_extend(argv, { "--append-system-prompt", asks.prompt_for(question, nil) })
  end
  local buf = require("agent").open(entry.cwd, {
    argv = argv,
    label = vim.fn.strcharpart(entry.title, 0, 30),
    session_id = entry.id,
    show = true,
  })
  if question then
    require("floatterm").update(buf, { ask_question = question })
    asks.adopt(buf)
  end
  require("floatterm").focus_buf(buf)
  return buf
end

return M
