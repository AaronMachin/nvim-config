-- lua/floatterm/actions: every tab action in one list for the command palette, limited to
-- the ones that apply to the tab you were in.

local H = require "test_helpers"

local ft, actions, asks, groups

local function find(list, name)
  for _, action in ipairs(list) do
    if action.name == name then
      return action
    end
  end
end

local function names(list)
  return vim.tbl_map(function(action)
    return action.name
  end, list)
end

describe("actions", function()
  before_each(function()
    H.isolate()
    ft = require "floatterm"
    actions = require "floatterm.actions"
    asks = require "floatterm.asks"
    groups = require "floatterm.groups"
  end)

  after_each(function()
    H.close_all_tabs()
    H.restore()
    H.close_floats()
    pcall(vim.cmd, "stopinsert")
  end)

  it("lists the design's actions for a Claude tab", function()
    local buf = H.sleep_tab { kind = "claude", label = "lead" }
    local list = actions.list(ft.record(buf))
    for _, name in ipairs {
      "Go to Asks",
      "Ask Claude",
      "New tab",
      "New Claude tab",
      "Close tab",
      "Rename tab",
      "Put under another tab or a group",
      "New group",
      "Mark done",
      "Mark review",
      "Move earlier",
      "Move later",
      "Show Claude's full summary",
      "Notes on / off",
      "Split / float",
      "Full-screen",
      "Dock / box",
      "Settings",
    } do
      assert.truthy(find(list, name), name .. " missing from " .. vim.inspect(names(list)))
    end
    for _, action in ipairs(list) do
      assert.equals("function", type(action.run), action.name)
      assert.equals("table", type(action.words), action.name)
    end
    for name, key in pairs {
      ["Ask Claude"] = "Ctrl+s",
      ["Close tab"] = "x",
      ["Rename tab"] = "r",
      ["Mark done"] = "d",
      ["Settings"] = "Ctrl+Shift+,",
      ["Show Claude's full summary"] = "Ctrl+Shift+o",
    } do
      assert.equals(key, find(list, name).key, name)
    end
  end)

  it("offers Keep only on an Ask, Delete group only on a group you made, and no tab actions without a tab", function()
    local plain = H.sleep_tab { label = "plain" }
    local list = actions.list(ft.record(plain))
    assert.is_nil(find(list, "Keep this Ask"))
    assert.is_nil(find(list, "Delete group"))
    assert.is_nil(find(list, "Show Claude's full summary"))

    local ask = asks.start("where is it?", ft.record(plain))
    list = actions.list(ft.record(ask))
    assert.truthy(find(list, "Keep this Ask"))
    assert.is_nil(find(list, "Let this Ask close again"))
    asks.toggle_keep(ask)
    list = actions.list(ft.record(ask))
    assert.truthy(find(list, "Let this Ask close again"))
    assert.is_nil(find(list, "Keep this Ask"))

    -- An Ask stays under Asks, so it can't be put under anything else.
    assert.is_nil(find(list, "Put under another tab or a group"))
    assert.is_nil(find(list, "New group"))
    assert.truthy(find(actions.list(ft.record(plain)), "Put under another tab or a group"))

    local group = groups.new_group_for(plain, "Mine")
    assert.truthy(find(actions.list(ft.record(group)), "Delete group"))
    assert.is_nil(find(actions.list(ft.record(group)), "Mark done"))
    local heading = actions.list(ft.record(asks.group().buf))
    for _, name in ipairs { "Delete group", "Put under another tab or a group", "Close tab", "Rename tab" } do
      assert.is_nil(find(heading, name), name)
    end

    local none = names(actions.list(nil))
    for _, name in ipairs { "Close tab", "Rename tab", "Mark done", "Notes on / off", "New group" } do
      assert.is_false(vim.tbl_contains(none, name), name)
    end
    for _, name in ipairs { "Go to Asks", "Ask Claude", "New tab", "New Claude tab", "Settings" } do
      assert.is_true(vim.tbl_contains(none, name), name)
    end
  end)

  it("knows close by its other words", function()
    local buf = H.sleep_tab { label = "a" }
    local words = find(actions.list(ft.record(buf)), "Close tab").words
    assert.is_true(vim.tbl_contains(words, "kill"))
    assert.is_true(vim.tbl_contains(words, "x"))
  end)

  it("closes the target, asking first for a Claude tab", function()
    local buf = H.sleep_tab { kind = "claude", label = "lead" }
    local prompts = H.answer_select "Close it"
    find(actions.list(ft.record(buf)), "Close tab").run()
    assert.equals(1, #prompts)
    H.wait(3000, function()
      return ft.record(buf) == nil
    end, "tab didn't close")
  end)

  it("keeps the tab when the answer is Keep it", function()
    local buf = H.sleep_tab { kind = "claude", label = "lead" }
    H.answer_select "Keep it"
    find(actions.list(ft.record(buf)), "Close tab").run()
    H.flush(100)
    assert.truthy(ft.record(buf))
  end)

  it("goes to Asks, unfolding it, at the newest Ask", function()
    local other = H.sleep_tab { label = "other" }
    H.stub(require "agent", "open", function(_, opts)
      return H.sleep_tab { kind = "claude", label = opts.label }
    end)
    local first = asks.start("one", ft.record(other))
    local second = asks.start("two", ft.record(other))
    ft.focus_buf(other)
    ft.update(asks.group().buf, { children_folded = true })
    find(actions.list(ft.record(other)), "Go to Asks").run()
    assert.equals(second, ft.current_buf())
    assert.is_falsy(asks.group().children_folded)
    assert.truthy(ft.record(first))
  end)

  it("keeps Asks unfolded once Go to Asks has taken you into one, with the tab bar on", function()
    require("floatterm.tabbar").setup()
    local other = H.sleep_tab { label = "other" }
    H.stub(require "agent", "open", function(_, opts)
      return H.sleep_tab { kind = "claude", label = opts.label }
    end)
    local ask = asks.start("one", ft.record(other))
    ft.focus_buf(other)
    H.wait(1000, function()
      return asks.group().children_folded == true
    end, "Asks didn't fold on leaving it")
    find(actions.list(ft.record(other)), "Go to Asks").run()
    assert.equals(ask, ft.current_buf())
    -- The bar's own folding runs on the tab change after this; it must agree.
    H.flush(200)
    assert.is_nil(asks.group().children_folded)
  end)

  it("marks, renames and moves the target", function()
    local a = H.sleep_tab { label = "a" }
    local b = H.sleep_tab { label = "b" }
    local list = actions.list(ft.record(a))
    find(list, "Mark review").run()
    assert.equals("review", ft.record(a).mark)
    find(actions.list(ft.record(a)), "Remove mark").run()
    assert.is_nil(ft.record(a).mark)
    H.answer_input "renamed"
    find(list, "Rename tab").run()
    assert.equals("renamed", ft.record(a).label)
    find(list, "Move later").run()
    assert.equals(b, ft.tabs()[1].buf)
  end)

  it("makes a new group under the target from a name", function()
    local a = H.sleep_tab { label = "a" }
    H.answer_input "Fresh"
    find(actions.list(ft.record(a)), "New group").run()
    assert.equals("Fresh", groups.parent(ft.record(a)).label)
  end)

  it("starts an Ask with the text the palette typed", function()
    local a = H.sleep_tab { label = "a" }
    local asked
    H.stub(asks, "start", function(question, from)
      asked = { question, from }
    end)
    find(actions.list(ft.record(a)), "Ask Claude").run "where is it?"
    assert.equals("where is it?", asked[1])
    assert.equals(ft.record(a), asked[2])
  end)

  it("opens a new Claude tab in the target's folder", function()
    local dir = H.tmpdir "proj"
    local a = H.sleep_tab { label = "a", cwd = dir }
    local opened
    H.stub(require "agent", "open", function(cwd)
      opened = cwd
      return H.sleep_tab { kind = "claude" }
    end)
    find(actions.list(ft.record(a)), "New Claude tab").run()
    assert.equals(dir, opened)
  end)
end)
