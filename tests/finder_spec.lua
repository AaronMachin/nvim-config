-- lua/floatterm/finder: the palette on Ctrl+Opt+p. Open tabs (by number, A number, names,
-- folders and summary, or what was said in them), closed sessions, actions on the tab
-- you were in, and a button that asks Claude in an Ask of its own.

local H = require "test_helpers"
local api = vim.api

local ft, finder, sessions

local function line(t)
  return vim.json.encode(t) .. "\n"
end

-- A Claude tab whose transcript holds `said`.
local function claude_tab(label, said, cwd)
  local buf = H.sleep_tab { label = label }
  local path = H.write(H.tmpdir "transcripts" .. "/" .. label .. ".jsonl", said and line {
    type = "user",
    message = { content = said },
  } or "")
  ft.update(buf, { kind = "claude", transcript_path = path, cwd = cwd })
  return buf
end

-- A closed session's transcript under sessions.root, as Claude Code writes one.
local function closed_session(id, opts)
  local text = line { type = "summary", summary = opts.title }
    .. line { type = "user", cwd = opts.cwd, sessionId = id, message = { role = "user", content = "hello" } }
    .. (opts.said and line { type = "assistant", message = { content = opts.said } } or "")
  local path = H.write(sessions.root .. "/-project/" .. id .. ".jsonl", text)
  if opts.mtime then
    vim.uv.fs_utime(path, opts.mtime, opts.mtime)
  end
  return path
end

-- The rows that match `prompt`, best first, without the button.
local function ranked(prompt, hits, target)
  local scored = {}
  for _, row in ipairs(finder.entries(target)) do
    local score = finder.score(row, prompt, hits)
    if score and row.kind ~= "button" then
      table.insert(scored, { row, score })
    end
  end
  table.sort(scored, function(a, b)
    return a[2] < b[2]
  end)
  return vim.tbl_map(function(s)
    return s[1]
  end, scored)
end

-- The tab labels that match `prompt`, best first.
local function matching(prompt, hits)
  local out = {}
  for _, row in ipairs(ranked(prompt, hits)) do
    if row.kind == "tab" then
      table.insert(out, row.label)
    end
  end
  return out
end

-- Every row's transcript, by its key, for search_transcripts.
local function transcripts(rows)
  local paths = {}
  for _, row in ipairs(rows) do
    if row.transcript then
      paths[row.key] = row.transcript
    end
  end
  return paths
end

local function open_palette()
  finder.open()
  H.wait(2000, function()
    return vim.bo.filetype == "TelescopePrompt"
  end, "the palette didn't open")
end

local function press(keys)
  api.nvim_feedkeys(api.nvim_replace_termcodes(keys, true, false, true), "tx", false)
end

describe("palette", function()
  before_each(function()
    H.isolate()
    ft = require "floatterm"
    finder = require "floatterm.finder"
    sessions = require "floatterm.sessions"
    H.isolate()
    sessions.root = H.tmpdir "projects"
  end)

  after_each(function()
    H.close_all_tabs()
    H.restore()
    H.close_floats()
    pcall(vim.cmd, "stopinsert")
  end)

  it("numbers the tabs as the bar does, and a number puts that tab first", function()
    for i = 1, 12 do
      H.sleep_tab { label = "tab" .. i }
    end
    local tabs = vim.tbl_filter(function(row)
      return row.kind == "tab"
    end, finder.entries())
    assert.equals(12, #tabs)
    assert.equals("tab3", tabs[3].record.label)
    assert.equals("3", matching("3")[1])
    -- 1, then 10, 11 and 12, which start with it.
    assert.same({ "1", "10", "11", "12" }, vim.list_slice(matching "1", 1, 4))
    assert.same({ "12" }, vim.list_slice(matching "12", 1, 1))
  end)

  it("puts an Ask first for its A number, in any case", function()
    H.sleep_tab { label = "one" }
    local first = H.sleep_tab { label = "first question" }
    local second = H.sleep_tab { label = "second question" }
    ft.update(first, { ask = true })
    ft.update(second, { ask = true })
    assert.equals("A2", matching("a2")[1])
    assert.equals("A1", matching("A1")[1])
    local row = ranked("a2")[1]
    assert.equals("A2  🔎 second question  · " .. vim.fn.fnamemodify(vim.uv.cwd(), ":~"), row.text)
  end)

  it("matches every word against names, labels and folders", function()
    local dir = H.tmpdir "control-plane"
    H.sleep_tab { label = "lazygit" }
    claude_tab("steward #13", nil, dir)
    claude_tab("steward #8", nil, dir)
    assert.same({ "2" }, matching "steward 13")
    assert.same({ "2", "3" }, matching "control-plane steward")
    assert.same({}, matching "nothing like this")
  end)

  it("finds the line a tab's transcript said, for words in no name", function()
    H.sleep_tab { label = "shell" }
    claude_tab("steward #8", "what's the dependabot vulnerability?")
    claude_tab("steward #9", "rebase it please")
    local rows = finder.entries()
    local hits
    finder.search_transcripts(transcripts(rows), "Dependabot", function(found)
      hits = found
    end)
    H.wait(5000, function()
      return hits ~= nil
    end, "ripgrep didn't finish")
    local keys = vim.tbl_keys(hits)
    assert.equals(1, #keys)
    assert.truthy(hits[keys[1]]:find("dependabot vulnerability", 1, true), hits[keys[1]])
    assert.same({ "2" }, matching("dependabot", hits))
  end)

  it("lists open tabs, then actions, then closed sessions, with nothing typed", function()
    local folder = H.tmpdir "work"
    local one = H.sleep_tab { label = "one" }
    H.sleep_tab { label = "two" }
    closed_session("older", { title = "Older work", cwd = folder, mtime = 1000 })
    closed_session("newer", { title = "Fixing the login loop", cwd = folder, mtime = os.time() - 60 })
    closed_session("asked", { title = "Where is the authorizer spec", cwd = folder, mtime = 1500 })
    require("floatterm.asks").history_path = H.tmpdir "asks" .. "/asks.json"
    H.write(
      require("floatterm.asks").history_path,
      vim.json.encode {
        { session_id = "asked", title = "authorizer spec", cwd = folder, asked_at = os.time() - 3 * 86400 - 60 },
      }
    )
    local target = ft.record(one)
    local rows = finder.entries(target)
    assert.equals("button", rows[#rows].kind)

    local kinds = {}
    for _, row in ipairs(ranked("", nil, target)) do
      if kinds[#kinds] ~= row.kind then
        table.insert(kinds, row.kind)
      end
    end
    assert.same({ "tab", "action", "session" }, kinds)

    local texts = vim.tbl_map(function(row)
      return row.text
    end, ranked("", nil, target))
    assert.truthy(texts[1]:match "^1  .*one  · ", texts[1])
    assert.truthy(vim.tbl_contains(texts, "Action: Close tab    x"), vim.inspect(texts))
    assert.falsy(vim.tbl_contains(texts, "Action: Ask Claude    Ctrl+s"), "Ask Claude is the button's job")
    local sessions_shown = vim.list_slice(texts, #texts - 2, #texts)
    local short = vim.fn.fnamemodify(folder, ":~")
    local today = tonumber(os.date "%d") .. os.date " %b"
    assert.equals("◇ Fixing the login loop · closed " .. today .. "  · " .. short, sessions_shown[1])
    assert.equals("✳ authorizer spec · asked 3 days ago", sessions_shown[2])
    assert.truthy(sessions_shown[3]:find("◇ Older work · closed ", 1, true), sessions_shown[3])
  end)

  it("finds a closed session by the words in its transcript", function()
    local folder = H.tmpdir "work"
    H.sleep_tab { label = "shell" }
    closed_session("gone1", { title = "Something else", cwd = folder, said = "the SameSite cookie was Lax" })
    closed_session("gone2", { title = "Another", cwd = folder, said = "nothing of note" })
    local rows = finder.entries()
    local hits
    finder.search_transcripts(transcripts(rows), "samesite", function(found)
      hits = found
    end)
    H.wait(5000, function()
      return hits ~= nil
    end, "ripgrep didn't finish")
    local found = ranked("samesite", hits)
    assert.equals(1, #found)
    assert.equals("session", found[1].kind)
    assert.truthy(found[1].text:find("Something else", 1, true), found[1].text)
  end)

  it("goes to the tab whose number you type", function()
    local tabbar = require "floatterm.tabbar"
    tabbar.setup()
    H.sleep_tab { label = "one" }
    local two = H.sleep_tab { label = "two" }
    H.sleep_tab { label = "three" }
    ft.focus_buf(two)
    ft.focus_buf(ft.tabs()[1].buf)
    open_palette()
    assert.truthy(finder.session())
    api.nvim_feedkeys("2", "tx", false)
    H.flush(100)
    press "<CR>"
    H.wait(2000, function()
      return ft.current_buf() == two
    end, "didn't go to tab 2")
    H.wait(1000, function()
      return finder.session() == nil
    end, "the palette didn't close")
  end)

  it("names the tab actions apply to in its title, or none", function()
    local picker_title = function()
      return require("telescope.actions.state").get_current_picker(api.nvim_get_current_buf()).prompt_title
    end
    local names = function()
      return vim.tbl_map(function(row)
        return row.action and row.action.name
      end, finder.session().rows)
    end

    local buf = H.sleep_tab { label = "steward 13" }
    ft.focus_buf(buf)
    open_palette()
    assert.truthy(picker_title():find("actions apply to steward 13", 1, true), picker_title())
    assert.truthy(vim.tbl_contains(names(), "Close tab"))
    press "<Esc><Esc>"
    H.wait(1000, function()
      return finder.session() == nil
    end, "the palette didn't close")

    ft.hide()
    open_palette()
    assert.truthy(picker_title():find("actions apply to no tab", 1, true), picker_title())
    assert.falsy(vim.tbl_contains(names(), "Close tab"))
    assert.falsy(vim.tbl_contains(names(), "Rename tab"))
    assert.truthy(vim.tbl_contains(names(), "New tab"))
    press "<Esc><Esc>"
  end)

  it("acts on the tab selected in the bar when opened from the bar, and names it", function()
    local picker_title = function()
      return require("telescope.actions.state").get_current_picker(api.nvim_get_current_buf()).prompt_title
    end
    local tabbar = require "floatterm.tabbar"
    tabbar.setup()
    local one = H.sleep_tab { label = "first one" }
    local two = H.sleep_tab { label = "second one" }
    ft.focus_buf(two)
    tabbar.enter()
    -- Up to the first tab: selected, but the second is still the one showing.
    api.nvim_feedkeys("k", "x", false)
    assert.equals(one, tabbar.selected().buf)
    assert.equals(two, ft.current_buf())
    open_palette()
    assert.equals(ft.record(one), finder.session().target)
    assert.truthy(picker_title():find("actions apply to first one", 1, true), picker_title())
    press "<Esc><Esc>"
    H.wait(1000, function()
      return finder.session() == nil
    end, "the palette didn't close")
    -- Out of the bar, it's the tab showing again.
    vim.api.nvim_set_current_win(ft.window())
    assert.is_nil(tabbar.selected())
    open_palette()
    assert.equals(ft.record(two), finder.session().target)
    press "<Esc><Esc>"
  end)

  it("says a group you made is empty rather than closing silently", function()
    local messages = H.capture_notify()
    local a = H.sleep_tab { label = "a" }
    local group = require("floatterm.groups").new_group_for(a, "Reviews")
    require("floatterm.groups").set_parent(a, nil)
    assert.truthy(ft.record(group))
    local row
    for _, r in ipairs(finder.entries(nil)) do
      if r.record and r.record.buf == group then
        row = r
      end
    end
    assert.truthy(row)
    row.run ""
    assert.is_not_nil(H.notified(messages, "Reviews is empty"))
  end)

  it("starts an Ask from the button with what you typed", function()
    H.sleep_tab { label = "one" }
    local two = H.sleep_tab { label = "two" }
    local asked
    H.stub(require "floatterm.asks", "start", function(question, from)
      asked = { question = question, from = from }
    end)
    ft.focus_buf(two)
    open_palette()
    api.nvim_feedkeys("the cookie thing", "tx", false)
    H.flush(100)
    -- Nothing matches, so the button is the only row: Enter presses it.
    press "<CR>"
    H.wait(2000, function()
      return asked ~= nil
    end, "no Ask started")
    assert.equals("the cookie thing", asked.question)
    assert.equals(ft.record(two), asked.from)
  end)

  it("says so when a closed session's folder is gone", function()
    local messages = H.capture_notify()
    local folder = H.tmpdir "work" .. "/deleted"
    closed_session("lost", { title = "Zebra crossing review", cwd = folder })
    open_palette()
    api.nvim_feedkeys("zebra crossing", "tx", false)
    H.flush(100)
    press "<CR>"
    H.wait(2000, function()
      return H.notified(messages, "folder .- is gone") ~= nil
    end, "nothing said the folder is gone")
  end)

  it("opens on Ctrl+Opt+p from a terminal tab and from normal mode, and Ctrl+Shift+t no longer does", function()
    local function mapped(lhs, mode)
      return not vim.tbl_isempty(vim.fn.maparg(lhs, mode, false, true))
    end
    local buf = H.sleep_tab { label = "one" }
    api.nvim_buf_call(buf, function()
      assert.truthy(mapped("<C-M-p>", "t"), "no Ctrl+Opt+p in the tab")
      assert.falsy(mapped("<C-S-t>", "t"), "Ctrl+Shift+t is still mapped in the tab")
    end)
    dofile(H.config .. "/lua/mappings.lua")
    assert.truthy(mapped("<C-M-p>", "n"), "no Ctrl+Opt+p in normal mode")
    assert.falsy(mapped("<C-S-t>", "n"), "Ctrl+Shift+t is still mapped in normal mode")
  end)
end)
