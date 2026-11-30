-- lua/floatterm/finder: Ctrl+Shift+t lists every tab with its number; a number, the
-- tab's names, folders and summary, or what was said in it finds one, and the small
-- Claude searches when asked.

local H = require "test_helpers"
local api = vim.api

local ft, finder

-- A Claude tab whose transcript holds `said`.
local function claude_tab(label, said, cwd)
  local buf = H.sleep_tab { label = label }
  local path = H.write(H.tmpdir "transcripts" .. "/" .. label .. ".jsonl", said and vim.json.encode {
    type = "user",
    message = { content = said },
  } .. "\n" or "")
  ft.update(buf, { kind = "claude", transcript_path = path, cwd = cwd })
  return buf
end

-- The tab numbers that match `prompt`, best first.
local function matching(prompt, hits, picks)
  local scored = {}
  for _, entry in ipairs(finder.entries()) do
    local score = finder.score(entry, prompt, hits, picks)
    if score then
      table.insert(scored, { entry.number, score })
    end
  end
  table.sort(scored, function(a, b)
    return a[2] < b[2]
  end)
  return vim.tbl_map(function(s)
    return s[1]
  end, scored)
end

describe("tab finder", function()
  before_each(function()
    H.isolate()
    ft = require "floatterm"
    finder = require "floatterm.finder"
    H.isolate()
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
    local entries = finder.entries()
    assert.equals(12, #entries)
    assert.equals("tab3", entries[3].record.label)
    assert.equals(3, matching("3")[1])
    -- 1, then 10, 11 and 12, which start with it.
    assert.same({ 1, 10, 11, 12 }, vim.list_slice(matching "1", 1, 4))
    assert.same({ 12 }, vim.list_slice(matching "12", 1, 1))
  end)

  it("matches every word against names, labels and folders", function()
    local dir = H.tmpdir "control-plane"
    H.sleep_tab { label = "lazygit" }
    claude_tab("steward #13", nil, dir)
    claude_tab("steward #8", nil, dir)
    assert.same({ 2 }, matching "steward 13")
    assert.same({ 2, 3 }, matching "control-plane steward")
    assert.same({}, matching "nothing like this")
  end)

  it("finds the line a tab's transcript said, for words in no name", function()
    H.sleep_tab { label = "shell" }
    claude_tab("steward #8", "what's the dependabot vulnerability?")
    claude_tab("steward #9", "rebase it please")
    local hits
    finder.search_transcripts(finder.entries(), "Dependabot", function(found)
      hits = found
    end)
    H.wait(5000, function()
      return hits ~= nil
    end, "ripgrep didn't finish")
    assert.same({ 2 }, vim.tbl_keys(hits))
    assert.truthy(hits[2]:find("dependabot vulnerability", 1, true), hits[2])
    assert.same({ 2 }, matching("dependabot", hits))
  end)

  it("asks the small Claude with every tab and puts its picks first, with why", function()
    claude_tab("steward #8", "x")
    claude_tab("expired sign-in", "x")
    local bin = H.fake_bin()
    local stdin = H.tmpdir "claude" .. "/stdin"
    H.script(
      bin,
      "claude",
      ("cat > %s\necho '%s'"):format(
        stdin,
        vim.json.encode {
          structured_output = { matches = { { number = 2, why = "fixed the expired sign-in tests" }, { number = 9, why = "no such tab" } } },
        }
      )
    )
    local picks
    local failed
    finder.ask_claude(finder.entries(), "the sign-in tests", function(found, err)
      picks, failed = found, err
    end)
    H.wait(5000, function()
      return picks ~= nil or failed ~= nil
    end, "claude didn't answer")
    assert.is_nil(failed, tostring(failed))
    assert.same({ 2 }, vim.tbl_keys(picks))
    assert.equals("fixed the expired sign-in tests", picks[2].why)
    local sent = H.read(stdin)
    assert.truthy(sent:find("Tab 1 | name: steward #8", 1, true), sent)
    assert.truthy(sent:find("transcript: ", 1, true), sent)
    assert.same({ 2 }, vim.list_slice(matching("the sign-in tests", nil, picks), 1, 1))
  end)

  it("goes to the tab whose number you type", function()
    local tabbar = require "floatterm.tabbar"
    tabbar.setup()
    H.sleep_tab { label = "one" }
    local two = H.sleep_tab { label = "two" }
    H.sleep_tab { label = "three" }
    ft.focus_buf(two)
    ft.focus_buf(ft.tabs()[1].buf)
    finder.open()
    H.wait(2000, function()
      return vim.bo.filetype == "TelescopePrompt"
    end, "the finder didn't open")
    assert.truthy(finder.session())
    api.nvim_feedkeys("2", "tx", false)
    H.flush(100)
    api.nvim_feedkeys(api.nvim_replace_termcodes("<CR>", true, false, true), "tx", false)
    H.wait(2000, function()
      return ft.current_buf() == two
    end, "didn't go to tab 2")
    H.wait(1000, function()
      return finder.session() == nil
    end, "the finder didn't close")
  end)

  it("lets Claude search from the button, and puts its pick first", function()
    H.sleep_tab { label = "one" }
    local two = H.sleep_tab { label = "two" }
    local bin = H.fake_bin()
    H.script(bin, "claude", "cat > /dev/null\necho '" .. vim.json.encode {
      structured_output = { matches = { { number = 2, why = "talked about cookies" } } },
    } .. "'")
    ft.focus_buf(two)
    finder.open()
    H.wait(2000, function()
      return vim.bo.filetype == "TelescopePrompt"
    end, "the finder didn't open")
    api.nvim_feedkeys("the cookie thing", "tx", false)
    H.flush(100)
    -- Nothing matches, so the button is the only row: Enter presses it.
    api.nvim_feedkeys(api.nvim_replace_termcodes("<CR>", true, false, true), "tx", false)
    H.wait(5000, function()
      local state = finder.session()
      return state and state.picks_for == "the cookie thing"
    end, "Claude's picks didn't arrive")
    assert.equals("talked about cookies", finder.session().picks[2].why)
    api.nvim_feedkeys(api.nvim_replace_termcodes("<Esc><Esc>", true, false, true), "tx", false)
  end)
end)
