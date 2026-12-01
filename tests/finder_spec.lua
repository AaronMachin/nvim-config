-- lua/floatterm/finder: the palette on Ctrl+Opt+p. Open tabs (by number, A number, names,
-- folders and summary, or what was said in them), closed sessions, actions on the tab
-- you were in, decisions, the filters that show and hide each, and a button that asks
-- Claude in an Ask of its own.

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

-- A decision file under decisions.root, as the decisions mod writes one.
local function decision_file(repo, fields)
  H.write(require("floatterm.decisions").root .. "/" .. repo .. "/" .. fields.id .. ".json", vim.json.encode(fields))
end

-- d306, answered with its second option, from session `session`.
local function size_decision(session)
  decision_file("app-1", {
    id = "d306",
    number = 306,
    title = "Size budget for the bundle",
    group = "Bundle size",
    kind = "choice",
    scenario = "The console's bundle is 240 KB and the budget says 200 KB.",
    options = { { id = 1, label = "Keep 200 KB" }, { id = 2, label = "Raise it to 300 KB" } },
    answer = { option = 2 },
    session = session,
    state = "sent",
    section = "needs-you",
    updatedAt = "2026-11-20T10:00:00.000Z",
  })
end

local function picker_now()
  return require("telescope.actions.state").get_current_picker(api.nvim_get_current_buf())
end

-- The rows the open palette is showing.
local function shown()
  local out = {}
  for entry in picker_now().manager:iter() do
    table.insert(out, entry.value)
  end
  return out
end

local function has_kind(rows, kind)
  for _, row in ipairs(rows) do
    if row.kind == kind then
      return true
    end
  end
  return false
end

describe("palette", function()
  before_each(function()
    H.isolate()
    ft = require "floatterm"
    finder = require "floatterm.finder"
    sessions = require "floatterm.sessions"
    H.isolate()
    sessions.root = H.tmpdir "projects"
    local decisions = require "floatterm.decisions"
    H.stub(decisions, "root", H.tmpdir "decisions")
    H.stub(decisions, "CHECK_MS", 0)
    decisions.reset()
    H.stub(require "floatterm.asks", "history_path", H.tmpdir "asks" .. "/asks.json")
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

    -- With Decisions on, its rows come straight after the actions, before closed sessions.
    decision_file("app-1", { id = "d1", title = "A decision", state = "open", updatedAt = "2026-11-01" })
    local all = vim.list_extend(finder.entries(target), finder.decision_rows())
    local scored = {}
    for _, row in ipairs(all) do
      if row.kind ~= "button" then
        table.insert(scored, { row = row, score = finder.score(row, "", nil) })
      end
    end
    table.sort(scored, function(x, y)
      return x.score < y.score
    end)
    kinds = {}
    for _, item in ipairs(scored) do
      if kinds[#kinds] ~= item.row.kind then
        table.insert(kinds, item.row.kind)
      end
    end
    assert.same({ "tab", "action", "decision", "session" }, kinds)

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

  it("picks the biggest space beside what the bar takes, or none without a bar", function()
    assert.is_nil(finder.free_area(nil, 200, 50))
    -- A bar down the left: the palette goes to its right.
    assert.same(
      { row = 0, col = 40, width = 160, height = 50 },
      finder.free_area({ row = 0, col = 0, width = 40, height = 50 }, 200, 50)
    )
    -- A bar along the top: the palette goes below it.
    assert.same(
      { row = 4, col = 0, width = 200, height = 46 },
      finder.free_area({ row = 0, col = 0, width = 200, height = 4 }, 200, 50)
    )
  end)

  it("doesn't cover the tab bar", function()
    local tabbar = require "floatterm.tabbar"
    tabbar.setup()
    H.sleep_tab { label = "one" }
    H.sleep_tab { label = "two" }
    H.wait(2000, function()
      return tabbar.window() ~= nil
    end, "the bar didn't show")
    open_palette()
    local bar = tabbar.window()
    local bar_pos = api.nvim_win_get_position(bar)
    local bar_right = bar_pos[2] + api.nvim_win_get_width(bar)
    local bar_bottom = bar_pos[1] + api.nvim_win_get_height(bar)
    for _, part in ipairs { "prompt", "results" } do
      local win = picker_now().layout[part].winid
      local pos = api.nvim_win_get_position(win)
      local beside = pos[2] >= bar_right or pos[2] + api.nvim_win_get_width(win) <= bar_pos[2]
      local apart = pos[1] >= bar_bottom or pos[1] + api.nvim_win_get_height(win) <= bar_pos[1]
      assert.truthy(beside or apart, part .. " covers the bar")
    end
    press "<Esc><Esc>"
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

  it("goes into the tab bar on a group you pick", function()
    local tabbar = require "floatterm.tabbar"
    tabbar.setup()
    local a = H.sleep_tab { label = "a" }
    local b = H.sleep_tab { label = "b" }
    local group = require("floatterm.groups").new_group_for(b, "Reviews")
    local ask = H.sleep_tab { label = "a question" }
    require("floatterm.asks").adopt(ask)
    local heading = require("floatterm.asks").group()
    ft.focus_buf(a)
    api.nvim_set_current_win(ft.window())

    -- Its number, then Enter.
    local number = require("floatterm.numbers").label(ft.record(group))
    open_palette()
    api.nvim_feedkeys(number, "tx", false)
    H.flush(100)
    press "<CR>"
    H.wait(2000, function()
      return tabbar.window() and api.nvim_get_current_win() == tabbar.window()
    end, "not in the tab bar")
    assert.equals(group, tabbar.selected().buf)
    H.wait(1000, function()
      return finder.session() == nil
    end, "the palette didn't close")

    -- `a` puts the Asks heading first, and Enter on it unfolds it in the bar.
    api.nvim_set_current_win(ft.window())
    assert.equals(heading, ranked("a")[1].record)
    for _, row in ipairs(finder.entries(nil)) do
      if row.record == heading then
        row.run ""
      end
    end
    H.wait(1000, function()
      return api.nvim_get_current_win() == tabbar.window()
    end, "not in the tab bar")
    assert.equals(heading.buf, tabbar.selected().buf)
    H.wait(1000, function()
      return heading.children_folded == nil
    end, "Asks didn't unfold")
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

  it("opens with tabs and sessions on and decisions off, and shows each filter's key", function()
    size_decision "s1"
    H.sleep_tab { label = "one" }
    finder.filters.decisions = true
    open_palette()
    assert.same({ tabs = true, sessions = true, decisions = false }, finder.filters)
    local title = picker_now().results_title
    for _, chip in ipairs { "[x] Tabs · Alt+t", "[x] Sessions · Alt+s", "[ ] Decisions · Alt+d" } do
      assert.truthy(title:find(chip, 1, true), title)
    end
    H.flush(100)
    assert.truthy(has_kind(shown(), "tab"))
    assert.falsy(has_kind(shown(), "decision"))
    press "<Esc><Esc>"
  end)

  it("turns a filter on and off with its Alt key without losing what you typed", function()
    size_decision "s1"
    H.sleep_tab { label = "size budget" }
    closed_session("gone", { title = "Size of the bundle", cwd = H.tmpdir "work" })
    open_palette()
    -- Alt+d mid-word, in insert mode, then carrying on typing. (feedkeys with "x" ends
    -- insert mode once the keys are done, so the presses after this are in normal mode.)
    for _, lhs in ipairs { "<M-t>", "<M-s>", "<M-d>" } do
      for _, mode in ipairs { "i", "n" } do
        assert.truthy(vim.fn.maparg(lhs, mode, false, true).buffer == 1, lhs .. " in mode " .. mode)
      end
    end
    press "siz<M-d>e"
    H.flush(100)
    H.wait(2000, function()
      return has_kind(shown(), "decision")
    end, "no decision row after Alt+d")
    local row = vim.tbl_filter(function(r)
      return r.kind == "decision"
    end, shown())[1]
    assert.equals("d306", row.decision.id)
    assert.equals("size", picker_now():_get_prompt())
    assert.truthy(picker_now().results_title:find("[x] Decisions · Alt+d", 1, true))
    -- and the title drawn on screen, in the list's border, follows.
    local border = api.nvim_buf_get_lines(picker_now().layout.results.border.bufnr, 0, 1, false)[1]
    assert.truthy(border:find("[x] Decisions · Alt+d", 1, true), border)

    assert.truthy(has_kind(shown(), "tab"))
    press "<M-t>"
    H.wait(2000, function()
      return not has_kind(shown(), "tab")
    end, "tabs still shown after Alt+t")
    assert.falsy(has_kind(shown(), "action"))
    assert.truthy(has_kind(shown(), "session"))
    assert.truthy(picker_now().results_title:find("[ ] Tabs · Alt+t", 1, true))

    press "<M-s>"
    H.wait(2000, function()
      return not has_kind(shown(), "session")
    end, "closed sessions still shown after Alt+s")
    assert.truthy(has_kind(shown(), "button"))
    assert.truthy(has_kind(shown(), "decision"))
    assert.equals("size", picker_now():_get_prompt())
    press "<Esc><Esc>"
  end)

  it("shows the preview only while Decisions is on", function()
    size_decision "s1"
    H.sleep_tab { label = "one" }
    open_palette()
    local function preview_open()
      local preview = picker_now().layout.preview
      return preview ~= nil and preview.winid ~= nil and api.nvim_win_is_valid(preview.winid)
    end
    assert.falsy(preview_open(), "the preview is there on open")
    press "<M-d>"
    H.wait(2000, preview_open, "no preview after Alt+d")
    press "<M-d>"
    H.wait(2000, function()
      return not preview_open()
    end, "the preview stayed after Alt+d again")
    press "<Esc><Esc>"
  end)

  it("shows a decision in the preview, with its answer ticked", function()
    size_decision "s1"
    local buf = H.sleep_tab { label = "work" }
    ft.update(buf, { kind = "claude", session_id = "s1" })
    open_palette()
    press "d306<M-d>"
    local text
    H.wait(2000, function()
      local selected = require("telescope.actions.state").get_selected_entry()
      local previewer = picker_now().previewer
      if not (selected and selected.value.kind == "decision" and previewer and previewer.state) then
        return false
      end
      local bufnr = previewer.state.bufnr
      text = bufnr and api.nvim_buf_is_valid(bufnr) and table.concat(api.nvim_buf_get_lines(bufnr, 0, -1, false), "\n")
        or ""
      return text:find("240 KB", 1, true) ~= nil
    end, "the preview didn't show d306")
    assert.truthy(text:find("Size budget for the bundle", 1, true), text)
    assert.truthy(text:find("Keep 200 KB", 1, true), text)
    assert.truthy(text:find("✓ 2. Raise it to 300 KB", 1, true), text)
    assert.falsy(text:find("✓ 1.", 1, true), text)
    assert.truthy(text:find("tab 1", 1, true), text)
    press "<Esc><Esc>"
  end)

  it("goes to the tab a decision's session is in, or reopens it", function()
    local messages = H.capture_notify()
    size_decision "s1"
    local function d306()
      return vim.tbl_filter(function(r)
        return r.decision.id == "d306"
      end, finder.decision_rows())[1]
    end

    H.sleep_tab { label = "first" }
    local buf = H.sleep_tab { label = "work" }
    ft.update(buf, { kind = "claude", session_id = "s1" })
    ft.focus_buf(ft.tabs()[1].buf)
    d306().run ""
    assert.equals(buf, ft.current_buf())

    H.close_all_tabs()
    closed_session("s1", { title = "Bundle work", cwd = H.tmpdir "work" })
    local reopened
    H.stub(sessions, "reopen", function(entry)
      reopened = entry
      return 1
    end)
    d306().run ""
    assert.equals("s1", reopened and reopened.id)

    os.remove(sessions.root .. "/-project/s1.jsonl")
    reopened = nil
    d306().run ""
    assert.is_nil(reopened)
    assert.is_not_nil(H.notified(messages, "session for d306 isn't open or saved"))
  end)

  it("says which tab a decision's session is in on its row", function()
    size_decision "s1"
    decision_file(
      "app-1",
      { id = "d7", title = "Waiting one", state = "open", session = "s2", updatedAt = "2026-11-01" }
    )
    H.sleep_tab { label = "first" }
    local buf = H.sleep_tab { label = "work" }
    ft.update(buf, { kind = "claude", session_id = "s1" })
    local texts = {}
    for _, row in ipairs(finder.decision_rows()) do
      texts[row.decision.id] = row.text
    end
    assert.equals("✓ d306 Size budget for the bundle · tab 2", texts.d306)
    assert.equals("● d7 Waiting one · closed", texts.d7)
    local rows = finder.decision_rows()
    assert.equals("d7", rows[1].decision.id, "waiting ones first")
    assert.truthy(finder.score(rows[2], "d306", nil))
    assert.truthy(finder.score(rows[2], "bundle size 240", nil), "title, group and scenario")
    assert.is_nil(finder.score(rows[2], "keep", nil), "not its options")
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
