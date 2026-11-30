-- lua/floatterm/sessions: Claude sessions that aren't open any more, read from their
-- transcripts, and reopened in their folder with `claude --resume`.

local H = require "test_helpers"

local ft, sessions, asks

local function line(t)
  return vim.json.encode(t) .. "\n"
end

-- A transcript under `root/<project>/<id>.jsonl`, in the shape Claude Code writes.
local function transcript(root, project, id, opts)
  opts = opts or {}
  local text = line { type = "mode", mode = "normal", sessionId = id }
  if opts.summary then
    text = text .. line { type = "summary", summary = opts.summary }
  end
  text = text
    .. line {
      type = "user",
      cwd = opts.cwd,
      sessionId = id,
      message = { role = "user", content = opts.prompt or "hello" },
    }
  local path = H.write(root .. "/" .. project .. "/" .. id .. ".jsonl", text)
  if opts.mtime then
    vim.uv.fs_utime(path, opts.mtime, opts.mtime)
  end
  return path
end

local function fake_claude()
  local log = H.tmpdir "claude" .. "/argv"
  H.script(
    H.fake_bin(),
    "claude",
    ([[for a in "$@"; do printf '%%s\0' "$a"; done >%q
exec sleep 300]]):format(log)
  )
  return log
end

local function argv_from(log)
  H.wait(3000, function()
    return (H.read(log) or "") ~= ""
  end, "claude didn't start")
  local args = {}
  for arg in H.read(log):gmatch "([^%z]*)%z" do
    table.insert(args, arg)
  end
  return args
end

describe("sessions", function()
  local root, folder

  before_each(function()
    H.isolate()
    ft = require "floatterm"
    sessions = require "floatterm.sessions"
    asks = require "floatterm.asks"
    root = H.tmpdir "projects"
    folder = H.tmpdir "work"
    sessions.root = root
  end)

  after_each(function()
    H.close_all_tabs()
    H.restore()
    H.close_floats()
  end)

  it("lists closed sessions newest first, with their folder and title", function()
    transcript(root, "-p1", "old1", { cwd = folder, prompt = "older question", mtime = 1000 })
    transcript(root, "-p1", "new1", {
      cwd = folder,
      summary = "Fixing the login loop",
      prompt = "first prompt",
      mtime = 2000,
    })
    local list = sessions.list()
    assert.equals(2, #list)
    assert.equals("new1", list[1].id)
    assert.equals("Fixing the login loop", list[1].title)
    assert.equals(folder, list[1].cwd)
    assert.equals(2000, list[1].mtime)
    assert.equals(root .. "/-p1/new1.jsonl", list[1].path)
    assert.equals("old1", list[2].id)
    assert.equals("older question", list[2].title)
  end)

  it("uses Claude Code's own title line and cuts a first prompt to 60 characters", function()
    local path = transcript(root, "-p1", "t1", { cwd = folder, prompt = string.rep("a", 80) })
    assert.equals(string.rep("a", 60), sessions.list()[1].title)
    H.write(path, line { type = "ai-title", aiTitle = "Plugin note", sessionId = "t1" } .. H.read(path))
    vim.uv.fs_utime(path, 5000, 5000)
    assert.equals("Plugin note", sessions.list()[1].title)
  end)

  it("leaves out open tabs, subagent transcripts and test replay folders", function()
    transcript(root, "-p1", "open1", { cwd = folder })
    transcript(root, "-p1", "closed1", { cwd = folder })
    H.write(root .. "/-p1/closed1/subagents/agent-x.jsonl", line { type = "user", cwd = folder })
    transcript(root, "-private-var-folders-x-T-replay-abc", "replay1", { cwd = folder })
    local buf = H.sleep_tab { label = "open" }
    ft.update(buf, { session_id = "open1" })
    local ids = {}
    for _, entry in ipairs(sessions.list()) do
      table.insert(ids, entry.id)
    end
    assert.same({ "closed1" }, ids)
  end)

  it("reads a file again only when it changed", function()
    local path = transcript(root, "-p1", "c1", { cwd = folder, prompt = "one", mtime = 1000 })
    assert.equals("one", sessions.list()[1].title)
    -- Same mtime: the cached entry is used, even though the text changed.
    H.write(path, line { type = "user", cwd = folder, message = { content = "two" } })
    vim.uv.fs_utime(path, 1000, 1000)
    assert.equals("one", sessions.list()[1].title)
    vim.uv.fs_utime(path, 1500, 1500)
    assert.equals("two", sessions.list()[1].title)
  end)

  it("marks a session that was an Ask", function()
    transcript(root, "-p1", "ask1", { cwd = folder })
    transcript(root, "-p1", "plain1", { cwd = folder, mtime = 1 })
    H.write(
      asks.history_path,
      vim.json.encode { { session_id = "ask1", title = "where is it?", cwd = folder, asked_at = 1 } }
    )
    local by_id = {}
    for _, entry in ipairs(sessions.list()) do
      by_id[entry.id] = entry.ask
    end
    assert.is_true(by_id.ask1)
    assert.is_false(by_id.plain1)
  end)

  it("reopens a session in its folder with claude --resume", function()
    local log = fake_claude()
    transcript(root, "-p1", "s1", { cwd = folder })
    local buf, err = sessions.reopen(sessions.list()[1])
    assert.is_nil(err)
    assert.same({ "--resume", "s1" }, argv_from(log))
    assert.equals(folder, ft.record(buf).cwd)
    assert.is_nil(ft.record(buf).ask)
  end)

  it("reopens an Ask under Asks, with its system prompt again", function()
    local log = fake_claude()
    transcript(root, "-p1", "a1", { cwd = folder })
    H.write(
      asks.history_path,
      vim.json.encode { { session_id = "a1", title = "where is the spec?", cwd = folder, asked_at = 1 } }
    )
    local before = os.time()
    local buf = sessions.reopen(sessions.list()[1])
    local args = argv_from(log)
    assert.same({ "--resume", "a1", "--append-system-prompt" }, vim.list_slice(args, 1, 3))
    -- The tab list inside it is as of reopening, so compare the fixed parts.
    assert.equals(asks.prompt_for("x", nil):match "^[^\n]+", args[4]:match "^[^\n]+")
    assert.truthy(args[4]:find("floatterm-goto <uid>", 1, true))
    local record = ft.record(buf)
    assert.is_true(record.ask)
    assert.equals("where is the spec?", record.ask_question)
    assert.is_true(record.ask_answered_at >= before)
    assert.equals(asks.UID, require("floatterm.groups").parent(record).uid)
  end)

  it("closes a reopened Ask once its time is up", function()
    fake_claude()
    transcript(root, "-p1", "a1", { cwd = folder })
    H.write(
      asks.history_path,
      vim.json.encode { { session_id = "a1", title = "where is the spec?", cwd = folder, asked_at = 1 } }
    )
    local other = H.sleep_tab { label = "other" }
    local buf = sessions.reopen(sessions.list()[1])
    -- `claude --resume` waits for you, so it reads as done and its clock runs.
    assert.equals("done", ft.record(buf).status)
    ft.focus_buf(other)
    ft.hide()
    asks.tick(os.time() + 4 * 3600 + 1)
    H.wait(3000, function()
      return ft.record(buf) == nil
    end, "the reopened Ask never closed")
  end)

  it("refuses a session whose folder is gone", function()
    transcript(root, "-p1", "gone1", { cwd = "/nope" })
    local buf, err = sessions.reopen(sessions.list()[1])
    assert.is_nil(buf)
    assert.equals("folder /nope is gone", err)
  end)

  it("says so when a session has no folder recorded, rather than that it is gone", function()
    H.write(root .. "/-p1/nocwd1.jsonl", line { type = "mode", mode = "normal", sessionId = "nocwd1" })
    local entry = sessions.list()[1]
    assert.is_nil(entry.cwd)
    local buf, err = sessions.reopen(entry)
    assert.is_nil(buf)
    assert.equals("no folder recorded for this session", err)
  end)

  it("names a session with no summary or prompt by the start of its id", function()
    H.write(root .. "/-p1/0123456789abcdef.jsonl", line { type = "mode", mode = "normal" })
    assert.equals("01234567", sessions.list()[1].title)
  end)
end)
