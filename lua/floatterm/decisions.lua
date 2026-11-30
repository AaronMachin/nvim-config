-- How many decisions are waiting for you on each Claude tab, and every decision for the
-- palette's Decisions filter, from the decisions mod (if it's installed). The mod keeps each decision as a file,
-- ~/.claude/decisions/<repo>/d<n>.json, with the Claude session it belongs to
-- (`session`) and its state. One is waiting for you while its state is "open" or
-- "live" and it's in the "needs you" section, as the mod itself counts them. A tab's
-- session id comes from Claude's hooks (lua/floatterm/claude).
--
-- The files are looked at again at most every CHECK_MS, and only the ones whose size
-- or time changed are read, so the tab bar's once-a-second redraw stays cheap.
-- Without ~/.claude/decisions every count is 0.

local M = {}

-- A field so tests can point it somewhere else.
M.root = vim.g.floatterm_decisions_dir or vim.fn.expand "~/.claude/decisions"
M.CHECK_MS = 2000

-- Test runs that replay a session keep their decisions in folders like replay-abc.
local REPLAY = "replay"

-- By file path: { key (its size and time), session, waiting, decision (for list) }.
local files = {}
-- By session id: how many are waiting.
local counts = {}
local checked_at = nil

local function read(path)
  local file = io.open(path, "r")
  if not file then
    return nil
  end
  local text = file:read "*a"
  file:close()
  local ok, decision = pcall(vim.json.decode, text, { luanil = { object = true, array = true } })
  return ok and type(decision) == "table" and decision or nil
end

local function waiting(decision)
  local state = decision.state
  return (state == "open" or state == "live") and (decision.section == nil or decision.section == "needs-you")
end

-- Looks at the files again, reading the ones that changed.
function M.refresh()
  checked_at = vim.uv.now()
  local seen = {}
  local stores = vim.uv.fs_scandir(M.root)
  while stores do
    local store, kind = vim.uv.fs_scandir_next(stores)
    if not store then
      break
    end
    if kind == "directory" then
      local dir = M.root .. "/" .. store
      local entries = vim.uv.fs_scandir(dir)
      while entries do
        local name = vim.uv.fs_scandir_next(entries)
        if not name then
          break
        end
        if name:match "^d%d+%.json$" then
          local path = dir .. "/" .. name
          local stat = vim.uv.fs_stat(path)
          if stat then
            seen[path] = true
            local key = stat.size .. ":" .. stat.mtime.sec .. "." .. stat.mtime.nsec
            if not (files[path] and files[path].key == key) then
              local decision = read(path)
              files[path] = {
                key = key,
                repo = store,
                session = decision and decision.session,
                waiting = decision ~= nil and waiting(decision),
                decision = decision,
              }
            end
          end
        end
      end
    end
  end
  for path in pairs(files) do
    if not seen[path] then
      files[path] = nil
    end
  end
  counts = {}
  for _, file in pairs(files) do
    if file.waiting and type(file.session) == "string" then
      counts[file.session] = (counts[file.session] or 0) + 1
    end
  end
end

-- How many decisions are waiting for you on the Claude tab `record`.
function M.count(record)
  if not (record and record.kind == "claude" and type(record.session_id) == "string") then
    return 0
  end
  if not checked_at or vim.uv.now() - checked_at >= M.CHECK_MS then
    M.refresh()
  end
  return counts[record.session_id] or 0
end

local function text(value)
  return type(value) == "string" and value or nil
end

-- Every decision outside replay folders, for the palette: waiting ones first, then the
-- rest, newest `updatedAt` first in each. Each is { id, number, title, group, state,
-- section, scenario, options, answer, session, repo, updated_at, waiting }. Like the
-- counts, a file is read again only when its size or time changes.
function M.list()
  M.refresh()
  local out = {}
  for path, file in pairs(files) do
    local d = file.decision
    if d and not file.repo:find(REPLAY, 1, true) then
      table.insert(out, {
        id = text(d.id) or vim.fn.fnamemodify(path, ":t:r"),
        number = d.number,
        title = text(d.title) or "",
        group = text(d.group) or "",
        state = text(d.state),
        section = text(d.section),
        scenario = text(d.scenario) or "",
        options = type(d.options) == "table" and d.options or {},
        answer = type(d.answer) == "table" and d.answer or nil,
        session = text(d.session),
        repo = file.repo,
        updated_at = text(d.updatedAt) or "",
        waiting = file.waiting,
      })
    end
  end
  table.sort(out, function(a, b)
    if a.waiting ~= b.waiting then
      return a.waiting
    end
    if a.updated_at ~= b.updated_at then
      -- ISO times, so the later one sorts after as text.
      return a.updated_at > b.updated_at
    end
    return a.repo .. a.id < b.repo .. b.id
  end)
  return out
end

-- Forgets what was read. For tests.
function M.reset()
  files, counts, checked_at = {}, {}, nil
end

return M
