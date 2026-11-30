-- lua/floatterm/asks and bin/floatterm-goto: asking Claude in a tab of its own, under an
-- Asks heading at the top of the bar that folds away when you're elsewhere, remembered
-- once its Claude has a session, and able to take you to any tab by its uid.

local H = require "test_helpers"

local api = vim.api
local ft, asks, groups

-- A fake `claude` that writes each argument it was given, NUL-separated, to a file.
-- Written aside and moved in, so a test never reads it half written.
local function fake_claude()
  local log = H.tmpdir "claude" .. "/argv"
  H.script(
    H.fake_bin(),
    "claude",
    ([[for a in "$@"; do printf '%%s\0' "$a"; done >%q.part && mv %q.part %q
exec sleep 300]]):format(log, log, log)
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

-- Runs bin/floatterm-goto as Claude in a tab would, over this nvim's server.
local function goto_tab(uid)
  local started = vim.v.servername == "" and vim.fn.serverstart "127.0.0.1:0" or nil
  local done
  vim.system(
    { H.config .. "/bin/floatterm-goto", uid },
    { text = true, env = { NVIM = started or vim.v.servername } },
    function(result)
      done = result
    end
  )
  H.wait(10000, function()
    return done ~= nil
  end, "floatterm-goto didn't finish")
  if started then
    vim.fn.serverstop(started)
  end
  return done
end

describe("asks", function()
  local dir, log

  before_each(function()
    H.isolate()
    ft = require "floatterm"
    asks = require "floatterm.asks"
    groups = require "floatterm.groups"
    H.isolate()
    dir = H.tmpdir "project"
    log = fake_claude()
  end)

  after_each(function()
    H.close_all_tabs()
    H.restore()
    H.close_floats()
    pcall(vim.cmd, "stopinsert")
  end)

  it("opens a Claude tab under Asks at the top, in the asking tab's folder", function()
    H.sleep_tab { label = "a" }
    local b = H.sleep_tab { label = "b", cwd = dir }
    local buf = asks.start("where's the spec?", ft.record(b))
    groups.tidy()
    local record = ft.record(buf)
    assert.equals("asks", ft.tabs()[1].uid)
    assert.equals("Asks", ft.tabs()[1].label)
    assert.equals(ft.tabs()[1], groups.parent(record))
    assert.is_true(record.ask)
    assert.equals(dir, record.cwd)
    assert.equals("claude", record.kind)
    assert.equals(buf, ft.current_buf())
    assert.equals(ft.tabs()[1], asks.group())
    assert.is_true(asks.is_ask(record))
    assert.is_false(asks.is_ask(ft.record(b)))
  end)

  it("names the tab from the question, cut to 30 characters", function()
    local buf = asks.start("which session was fixing the login redirect loop last week?", nil)
    assert.equals(30, vim.fn.strchars(ft.record(buf).label))
  end)

  it("passes the question and the system prompt as arguments untouched", function()
    local b = H.sleep_tab { label = "b", cwd = dir }
    local question = 'it said "$HOME"\nand more'
    asks.start(question, ft.record(b))
    local args = argv_from(log)
    assert.equals(question, args[#args])
    local seen = 0
    for _, arg in ipairs(args) do
      if arg == question then
        seen = seen + 1
      end
    end
    assert.equals(1, seen)
    local system_at = vim.fn.index(args, "--append-system-prompt")
    assert.is_true(system_at >= 0, vim.inspect(args))
    assert.truthy(args[system_at + 2]:find("floatterm-goto", 1, true))
    local add_at = vim.fn.index(args, "--add-dir")
    assert.is_true(add_at >= 0, vim.inspect(args))
    assert.equals(vim.fn.expand "~" .. "/.claude/projects", args[add_at + 2])
  end)

  -- The --add-dir folders the fake claude was started with.
  local function added_dirs()
    local args = argv_from(log)
    local dirs = {}
    for i, arg in ipairs(args) do
      if arg == "--add-dir" then
        table.insert(dirs, args[i + 1])
      end
    end
    return dirs
  end

  it("tells an Ask where decisions are and lets it read them", function()
    local decisions = require "floatterm.decisions"
    local folder = H.tmpdir "decisions"
    H.stub(decisions, "root", folder)
    local prompt = asks.prompt_for("q", nil)
    assert.truthy(prompt:find(folder .. "/<repo>/d<n>.json", 1, true), prompt)
    for _, word in ipairs { "title", "scenario", "options", "answer", "session" } do
      assert.truthy(prompt:find(word, 1, true), word)
    end
    assert.truthy(prompt:find("I made a decision about", 1, true), prompt)
    assert.truthy(prompt:find("search", 1, true), prompt)
    assert.truthy(prompt:find('Ignore folders whose name contains "replay"', 1, true), prompt)

    asks.start("q", nil)
    assert.same({ vim.fn.expand "~" .. "/.claude/projects", folder }, added_dirs())
  end)

  it("leaves decisions out when there's no decisions folder", function()
    local missing = H.tmpdir "nothing" .. "/decisions"
    H.stub(require "floatterm.decisions", "root", missing)
    local prompt = asks.prompt_for("q", nil)
    assert.falsy(prompt:find(missing, 1, true), prompt)
    assert.falsy(prompt:find("d<n>.json", 1, true), prompt)
    asks.start("q", nil)
    assert.same({ vim.fn.expand "~" .. "/.claude/projects" }, added_dirs())
  end)

  it("lists every tab with its number and uid in the system prompt", function()
    local a = H.sleep_tab { label = "alpha", cwd = dir }
    local b = H.sleep_tab { label = "beta" }
    local prompt = asks.prompt_for("q", ft.record(b))
    for label, buf in pairs { ["1"] = a, ["2"] = b } do
      local record = ft.record(buf)
      local line = prompt:match("\n" .. label .. " | [^\n]+")
      assert.truthy(line, prompt)
      assert.truthy(line:find("uid: " .. record.uid, 1, true), line)
      assert.truthy(line:find(ft.name(record), 1, true), line)
    end
    assert.truthy(prompt:find(vim.fn.fnamemodify(dir, ":~"), 1, true), prompt)
    assert.truthy(prompt:find("floatterm-goto", 1, true))
    assert.truthy(prompt:find("tab 2 (beta)", 1, true), prompt)
  end)

  it("puts Claude's title for a tab in the system prompt when it has one", function()
    local b = H.sleep_tab { label = "beta" }
    local notes = require "floatterm.claude_notes"
    ft.update(b, { kind = "claude" })
    H.stub(notes, "read_data", function(record)
      return record.buf == b and notes.normalise { title = "Fixing the login loop" } or nil
    end)
    assert.truthy(asks.prompt_for("q", nil):find("Fixing the login loop", 1, true))
  end)

  it("tells an Ask to offer the tab its answer points at", function()
    H.sleep_tab { label = "alpha" }
    local prompt = asks.prompt_for("q", nil)
    local offer = H.config .. "/bin/floatterm-offer-tab"
    local said
    for paragraph in (prompt .. "\n\n"):gmatch "(.-)\n\n" do
      if paragraph:find(offer, 1, true) then
        said = paragraph
      end
    end
    assert.truthy(said, prompt)
    assert.truthy(said:find("uid", 1, true), said)
    assert.truthy(said:find("session id", 1, true), said)
    assert.truthy(said:find("without asking", 1, true), said)
    assert.truthy(said:find("at most 3", 1, true), said)
    -- floatterm-goto stays for when A asks to be taken there.
    assert.truthy(prompt:find("floatterm-goto", 1, true))
  end)

  it("folds Asks unless you're on it or in an Ask", function()
    local a = H.sleep_tab { label = "a" }
    local first = asks.start("one", ft.record(a))
    local second = asks.start("two", ft.record(a))
    local heading = asks.group()
    assert.equals(heading, groups.parent(ft.record(first)))
    assert.equals(heading, groups.parent(ft.record(second)))

    asks.sync_fold(ft.record(a))
    assert.is_true(heading.children_folded)
    asks.sync_fold(heading)
    assert.is_nil(heading.children_folded)
    asks.sync_fold(ft.record(a))
    ft.focus_buf(second)
    asks.sync_fold(nil)
    assert.is_nil(heading.children_folded)
    ft.focus_buf(a)
    asks.sync_fold(nil)
    assert.is_true(heading.children_folded)
  end)

  it("folds and unfolds Asks as you go between tabs, with the tab bar on", function()
    require("floatterm.tabbar").setup()
    local a = H.sleep_tab { label = "a" }
    local ask = asks.start("one", ft.record(a))
    local heading = asks.group()
    assert.is_nil(heading.children_folded)
    ft.focus_buf(a)
    H.wait(1000, function()
      return heading.children_folded == true
    end, "Asks didn't fold on leaving it")
    ft.focus_buf(ask)
    H.wait(1000, function()
      return heading.children_folded == nil
    end, "Asks didn't unfold on going to an Ask")
    ft.focus_buf(a)
    H.wait(1000, function()
      return heading.children_folded == true
    end, "Asks didn't fold again")

    -- In the bar, the row you're on counts, and leaving the bar goes back to the tab.
    local tabbar = require "floatterm.tabbar"
    tabbar.enter()
    vim.api.nvim_win_set_cursor(0, { 1, 0 })
    vim.api.nvim_exec_autocmds("CursorMoved", { buffer = vim.api.nvim_get_current_buf() })
    H.wait(1000, function()
      return heading.children_folded == nil
    end, "Asks didn't unfold on its heading in the bar")
    vim.api.nvim_set_current_win(ft.window())
    H.wait(1000, function()
      return heading.children_folded == true
    end, "Asks didn't fold on leaving the bar")
  end)

  it("removes the Asks heading when the last Ask closes", function()
    H.sleep_tab { label = "a" }
    local first = asks.start("one", nil)
    local second = asks.start("two", nil)
    ft.close_tab(first)
    H.wait(3000, function()
      return ft.record(first) == nil
    end, "first Ask didn't close")
    H.flush()
    assert.truthy(asks.group())
    ft.close_tab(second)
    H.wait(3000, function()
      H.flush()
      return asks.group() == nil
    end, "the Asks heading stayed")
  end)

  it("remembers an Ask once its Claude has a session", function()
    local buf = asks.start("where's the spec?", nil)
    local record = ft.record(buf)
    ft.update(buf, { session_id = "s1" })
    local before = record.ask_answered_at
    require("floatterm.claude").apply(record, { hook_event_name = "Stop" })
    local history = asks.history()
    assert.equals(1, #history)
    assert.equals("s1", history[1].session_id)
    assert.equals("where's the spec?", history[1].title)
    assert.equals(record.cwd, history[1].cwd)
    assert.is_number(history[1].asked_at)
    assert.is_true(record.ask_answered_at >= before)
    -- Answering again doesn't add it twice.
    require("floatterm.claude").apply(record, { hook_event_name = "Stop" })
    assert.equals(1, #asks.history())
  end)

  it("takes you to a tab by uid from floatterm-goto", function()
    local a = H.sleep_tab { label = "a" }
    asks.start("where's a?", nil)
    assert.are_not.equal(a, ft.current_buf())
    local result = goto_tab(ft.record(a).uid)
    assert.equals(0, result.code, result.stderr)
    assert.equals("ok", vim.trim(result.stdout))
    assert.equals(a, ft.current_buf())
  end)

  it("says so when floatterm-goto gets a uid that isn't a tab", function()
    H.sleep_tab { label = "a" }
    local result = goto_tab "no-such-uid"
    assert.equals(1, result.code)
    assert.truthy(result.stderr:find("no tab", 1, true), result.stderr)
  end)

  it("adopts a tab as an Ask under the heading", function()
    H.sleep_tab { label = "a" }
    local b = H.sleep_tab { label = "b" }
    asks.adopt(b)
    groups.tidy()
    assert.is_true(ft.record(b).ask)
    assert.is_number(ft.record(b).ask_answered_at)
    assert.equals(asks.group(), groups.parent(ft.record(b)))
    assert.equals("asks", ft.tabs()[1].uid)
    assert.equals(asks.group().buf, asks.ensure_group())
  end)

  describe("closing", function()
    local NOW = 2000000000

    -- An Ask Claude answered `ago` seconds before NOW, in `status`.
    local function answered_ask(ago, status)
      local buf = asks.start("q", nil)
      ft.update(buf, { status = status or "done", ask_answered_at = NOW - ago })
      return buf
    end

    it("closes an Ask 4 hours after Claude's last answer", function()
      local a = H.sleep_tab { label = "a" }
      local buf = answered_ask(4 * 3600)
      ft.focus_buf(a)
      ft.hide()
      asks.tick(NOW)
      H.wait(3000, function()
        return ft.record(buf) == nil
      end, "the Ask didn't close")
    end)

    it("holds an Ask while Claude works, while it waits on you, or while it's on screen", function()
      local working = answered_ask(5 * 3600, "working")
      local waiting = answered_ask(5 * 3600, "needs_you")
      local shown = answered_ask(5 * 3600, "done")
      ft.focus_buf(shown)
      assert.is_not_nil(ft.window())
      asks.tick(NOW)
      vim.wait(300)
      assert.is_not_nil(ft.record(working))
      assert.is_not_nil(ft.record(waiting))
      assert.is_not_nil(ft.record(shown))
      ft.focus_buf(working)
      ft.hide()
      asks.tick(NOW)
      H.wait(3000, function()
        return ft.record(shown) == nil
      end, "the Ask didn't close once you were in another tab")
      assert.is_not_nil(ft.record(working))
    end)

    it("holds the Ask you were last in while the float is hidden, and lets it go once you're in another tab", function()
      local a = H.sleep_tab { label = "a" }
      local buf = answered_ask(5 * 3600)
      assert.equals(buf, ft.current_buf())
      ft.hide()
      assert.is_nil(ft.window())
      asks.tick(NOW)
      vim.wait(300)
      assert.is_not_nil(ft.record(buf), "a follow-up half-typed in the Ask would be lost")
      ft.focus_buf(a)
      ft.hide()
      asks.tick(NOW)
      H.wait(3000, function()
        return ft.record(buf) == nil
      end, "the Ask didn't close once you'd gone to another tab")
    end)

    it("never closes a kept Ask, and starts the clock again when you let it go", function()
      local buf = answered_ask(5 * 3600)
      ft.hide()
      asks.toggle_keep(buf)
      assert.is_true(ft.record(buf).ask_kept)
      assert.is_nil(asks.time_left(ft.record(buf), NOW))
      asks.tick(NOW)
      vim.wait(300)
      assert.is_not_nil(ft.record(buf))
      local before = os.time()
      asks.toggle_keep(buf)
      local record = ft.record(buf)
      assert.is_nil(record.ask_kept)
      assert.is_true(record.ask_answered_at >= before)
    end)

    it("uses the ask_hours setting", function()
      require("floatterm.settings").set("ask_hours", 1)
      local buf = answered_ask(3600 - 1)
      local record = ft.record(buf)
      assert.equals(1, asks.time_left(record, NOW))
      ft.update(buf, { ask_answered_at = NOW - 3600 })
      assert.equals(0, asks.time_left(record, NOW))
      ft.focus_buf(H.sleep_tab { label = "a" })
      ft.hide()
      asks.tick(NOW)
      H.wait(3000, function()
        return ft.record(buf) == nil
      end, "the Ask didn't close after 1 hour")
    end)

    it("says how long is left", function()
      assert.equals("1h 10m", asks.format_left(70 * 60))
      assert.equals("45m", asks.format_left(45 * 60))
      assert.equals("under a minute", asks.format_left(30))
    end)

    it("has no time left before an answer or when not done", function()
      local buf = asks.start("q", nil)
      ft.update(buf, { status = "done", ask_answered_at = vim.NIL })
      assert.is_nil(asks.time_left(ft.record(buf), NOW))
      ft.update(buf, { status = "working", ask_answered_at = NOW })
      assert.is_nil(asks.time_left(ft.record(buf), NOW))
    end)
  end)

  it("remembers when the question was asked, not when Claude answered", function()
    local buf = asks.start("when?", nil)
    local record = ft.record(buf)
    assert.is_number(record.ask_started_at)
    ft.update(buf, { session_id = "s9", ask_started_at = 1000 })
    asks.remember(record)
    assert.equals(1000, asks.history()[1].asked_at)
  end)

  it("puts -- before the question so a leading dash isn't read as an option", function()
    local b = H.sleep_tab { label = "b", cwd = dir }
    asks.start("--help me find it", ft.record(b))
    local args = argv_from(log)
    assert.equals("--help me find it", args[#args])
    assert.equals("--", args[#args - 1])
  end)
end)
