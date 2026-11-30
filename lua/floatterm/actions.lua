-- Every tab action in one list, for the command palette's "Action: ..." rows. Each one
-- works on the tab you were in when you opened the palette (the target) and is listed
-- only when it applies to it: Keep on an Ask, Delete group on a group you made, nothing
-- that needs a tab when there isn't one. Each shows its direct key, so the palette
-- teaches the keys. The list calls the same functions the tab bar's keys and the
-- <leader>o menu do.

local M = {}

local function ft()
  return require "floatterm"
end

-- One action: `words` are other ways to find it ("kill" for close), `key` the direct key
-- (nil when it has none) and `run` does it to `target`.
local function action(name, words, key, run)
  return { name = name, words = words, key = key, run = run }
end

-- Whether `record` has tabs under it or sits under one, so folding means something.
local function foldable(record)
  local groups = require "floatterm.groups"
  return #groups.children(record) > 0 or groups.parent(record) ~= nil
end

-- The tab (or hand-made group) actions: those that act on `target` itself.
local function for_target(target, list)
  local buf = target.buf
  local groups = require "floatterm.groups"
  local asks = require "floatterm.asks"
  local is_group = target.kind == "group"
  local mine = is_group and target.made_by == "you"
  local is_tab = not is_group
  -- An Ask stays under Asks, so it isn't put under anything else.
  local movable = (is_tab or mine) and not asks.is_ask(target)

  if is_tab then
    table.insert(
      list,
      action("Close tab", { "close", "kill", "x", "end", "quit" }, "x", function()
        require("floatterm.tabbar").close_with_check(buf)
      end)
    )
  end
  if is_tab or mine then
    table.insert(
      list,
      action("Rename tab", { "rename", "name", "label", "r" }, "r", function()
        require("floatterm.tabbar").rename_tab(buf)
      end)
    )
  end
  if movable then
    table.insert(
      list,
      action(
        "Put under another tab or a group",
        { "group", "move", "parent", "under", "nest", "g" },
        "Ctrl+Shift+g",
        function()
          groups.pick_parent(buf)
        end
      )
    )
  end
  if is_tab and movable then
    table.insert(
      list,
      action("New group", { "group", "folder", "heading", "make" }, "g", function()
        vim.ui.input({ prompt = "New group name: " }, function(name)
          groups.new_group_for(buf, name)
        end)
      end)
    )
  end
  if mine then
    table.insert(
      list,
      action("Delete group", { "delete", "remove", "group", "x" }, "x", function()
        groups.delete_group(buf)
      end)
    )
  end
  if foldable(target) then
    table.insert(
      list,
      action("Fold or unfold", { "fold", "unfold", "collapse", "expand", "children", "za" }, "za", function()
        groups.toggle_fold(buf)
      end)
    )
  end
  if is_tab or mine then
    table.insert(
      list,
      action("Move earlier", { "move", "up", "before", "K" }, "K", function()
        ft().move_tab(buf, -1)
      end)
    )
    table.insert(
      list,
      action("Move later", { "move", "down", "after", "J" }, "J", function()
        ft().move_tab(buf, 1)
      end)
    )
  end
  if is_tab then
    local marks = require "floatterm.marks"
    for _, label in ipairs(marks.labels()) do
      local word = label.word
      local key = label.key == "d" and "d" or ("t " .. label.key)
      table.insert(
        list,
        action("Mark " .. word, { "mark", "label", "tag", word }, key, function()
          marks.set(buf, word)
        end)
      )
    end
    if type(target.mark) == "string" and target.mark ~= "" then
      table.insert(
        list,
        action("Remove mark", { "unmark", "clear", "label", "mark", "t t" }, "t t", function()
          marks.set(buf, nil)
        end)
      )
    end
  end
  if asks.is_ask(target) then
    if target.ask_kept then
      table.insert(
        list,
        action("Let this Ask close again", { "unpin", "unkeep", "expire", "close", "ask", "p" }, "p", function()
          asks.toggle_keep(buf)
        end)
      )
    else
      table.insert(
        list,
        action("Keep this Ask", { "pin", "keep", "expiry", "stop closing", "ask", "p" }, "p", function()
          asks.toggle_keep(buf)
        end)
      )
    end
  end
  if target.kind == "claude" then
    table.insert(
      list,
      action("Show Claude's full summary", { "summary", "notes", "read", "claude", "s" }, "Ctrl+Shift+o", function()
        require("floatterm.notes").read_claude { record = target }
      end)
    )
  end
  if is_tab then
    table.insert(
      list,
      action("Notes on / off", { "notes", "pane", "toggle", "show", "hide" }, "<leader>o e", function()
        require("floatterm.notes").set(buf, not ft().record(buf).notes_on)
      end)
    )
  end
end

-- The actions that apply to `target` (a tab's record, or nil when there's no tab), each
-- { name, words, key, run }. `run()` takes no arguments, except "Ask Claude", whose
-- `run(typed)` takes what was typed in the palette (it asks when that's empty).
function M.list(target)
  local list = {}
  table.insert(
    list,
    action("Go to Asks", { "asks", "ask", "question", "newest" }, nil, function()
      local asks = require "floatterm.asks"
      local group = asks.group()
      local newest
      for _, record in ipairs(ft().tabs()) do
        if asks.is_ask(record) then
          newest = record
        end
      end
      if not (group and newest) then
        vim.notify("floatterm: no Asks open", vim.log.levels.INFO)
        return
      end
      ft().update(group.buf, { children_folded = vim.NIL })
      ft().focus_buf(newest.buf)
    end)
  )
  table.insert(
    list,
    action("Ask Claude", { "ask", "question", "claude", "help" }, "Ctrl+s", function(typed)
      local asks = require "floatterm.asks"
      typed = vim.trim(typed or "")
      if typed ~= "" then
        asks.start(typed, target)
        return
      end
      vim.ui.input({ prompt = "Ask Claude: " }, function(question)
        question = vim.trim(question or "")
        if question ~= "" then
          asks.start(question, target)
        end
      end)
    end)
  )
  table.insert(
    list,
    action("New tab", { "new", "shell", "terminal", "open" }, "<leader>o t", function()
      ft().new_tab()
    end)
  )
  table.insert(
    list,
    action("New Claude tab", { "new", "claude", "session", "open" }, nil, function()
      require("agent").open(target and target.cwd or vim.uv.cwd(), { show = true })
    end)
  )
  if target then
    for_target(target, list)
  end
  table.insert(
    list,
    action("Split / float", { "split", "float", "beside", "toggle" }, "Ctrl+Shift+d", function()
      ft().toggle_split()
    end)
  )
  table.insert(
    list,
    action("Full-screen", { "full", "fullscreen", "maximise", "maximize", "toggle" }, "Ctrl+Shift+f", function()
      ft().toggle_fullscreen()
    end)
  )
  table.insert(
    list,
    action("Dock / box", { "dock", "box", "float", "switch", "mode" }, "Ctrl+Shift+x", function()
      ft().switch_mode()
    end)
  )
  table.insert(
    list,
    action("Settings", { "settings", "config", "options", "preferences" }, "Ctrl+Shift+,", function()
      require("floatterm.config_page").open()
    end)
  )
  return list
end

return M
