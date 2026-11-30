-- lua/floatterm/tabbar (the lines it draws and how it fits them) and
-- lua/floatterm/bookmark.

local H = require "test_helpers"

local api = vim.api
local ft, tabbar, settings

local function claude_tab(fields)
  local buf = H.sleep_tab { kind = "claude", label = fields.label }
  fields.label = nil
  ft.update(buf, fields)
  return buf
end

local function draw()
  tabbar.redraw()
  return tabbar.lines()
end

describe("tab bar", function()
  before_each(function()
    H.isolate()
    ft = require "floatterm"
    tabbar = require "floatterm.tabbar"
    settings = require "floatterm.settings"
    H.isolate()
  end)

  after_each(function()
    H.close_all_tabs()
    H.restore()
    H.close_floats()
  end)

  describe("what a tab shows", function()
    it("gives a Claude tab with no status the 'new' state", function()
      assert.equals("new", tabbar.state({}).word)
      assert.equals("●", tabbar.state({ status = "needs_you" }).glyph)
    end)

    it("takes Claude's title without its spinner, else the last prompt", function()
      assert.equals("Fixing the login", tabbar.summary { title = "✳ Fixing the login" })
      assert.equals("Fixing the login", tabbar.summary { title = "⠂ Fixing the login" })
      -- Claude's own name before it has a task, a terminal's default title and the
      -- shell's title don't count.
      assert.is_nil(tabbar.summary { title = "✳ Claude Code" })
      assert.is_nil(tabbar.summary { title = "term://~//123:claude" })
      assert.equals(
        "first line",
        tabbar.summary {
          title = "me@host:~/app",
          shell_title = "me@host:~/app",
          last_prompt = "first line\nsecond",
        }
      )
    end)
  end)

  describe("a click on a tab", function()
    -- Headless nvim has no screen to click on, so the click's position is given as nvim
    -- would report it, at the first cell of the tab's line in the bar. Typing mode
    -- doesn't show in a headless run, so what's checked is whether the click asked
    -- for it.
    local function click_tab(label)
      tabbar.redraw()
      local win = tabbar.window()
      local row
      for i, line in ipairs(tabbar.lines()) do
        if line:find(label, 1, true) then
          row = i
        end
      end
      local pos = vim.api.nvim_win_get_position(win)
      H.stub(vim.fn, "getmousepos", function()
        return { screenrow = pos[1] + row + 1, screencol = pos[2] + 3, winid = win, line = row, column = 2 }
      end)
      local commands = {}
      local cmd = vim.cmd
      H.stub(vim, "cmd", function(command)
        table.insert(commands, command)
        return cmd(command)
      end)
      vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<LeftMouse>", true, false, true), "x", false)
      H.flush(50)
      vim.cmd = cmd
      return commands
    end

    before_each(function()
      tabbar.setup()
      settings.set("tabbar", "left")
    end)

    it("opens it out of typing after Ctrl+x, so a click never starts typing then", function()
      local first = H.sleep_tab { label = "first" }
      H.sleep_tab { label = "second" }
      vim.cmd "stopinsert"
      H.flush(50)
      local commands = click_tab "first"
      assert.equals(first, ft.current_buf())
      assert.equals(first, vim.api.nvim_get_current_buf())
      assert.is_false(vim.tbl_contains(commands, "startinsert"))
    end)

    it("opens it typing when clicked from the code, and drops the click's release", function()
      local first = H.sleep_tab { label = "first" }
      H.sleep_tab { label = "second" }
      vim.cmd "stopinsert"
      for _, win in ipairs(vim.api.nvim_list_wins()) do
        if vim.api.nvim_win_get_config(win).relative == "" then
          vim.api.nvim_set_current_win(win)
        end
      end
      H.flush(50)
      local commands = click_tab "first"
      assert.equals(first, ft.current_buf())
      assert.truthy(vim.tbl_contains(commands, "startinsert"))
      local release = vim.fn.maparg("<LeftRelease>", "n", false, true)
      assert.equals("", release.callback())
      -- Only the one release after a click on the bar.
      assert.equals(vim.keycode "<LeftRelease>", vim.keycode(release.callback()))
    end)
  end)

  describe("the key hints", function()
    local function press(text)
      api.nvim_feedkeys(api.nvim_replace_termcodes(text, true, false, true), "x", false)
    end

    it("show beside the selected tab while in the bar, follow it, and go on Esc", function()
      local lead = claude_tab { label = "lead", status = "needs_you", title = "Plan workstreams" }
      local child = H.sleep_tab { label = "child" }
      require("floatterm.groups").set_parent(child, lead)
      H.sleep_tab { label = "solo" }
      ft.focus_buf(lead)
      assert.same({}, tabbar.hint_lines())
      tabbar.enter()
      local lines = tabbar.hint_lines()
      assert.truthy(lines[1]:find "^● needs you · .*Plan workstreams$", lines[1])
      assert.equals("Claude tab · 1 tab under it", lines[2])
      assert.truthy(vim.tbl_contains(lines, "Enter  open it"))
      assert.truthy(vim.tbl_contains(lines, "za     fold its 1 tab away"))
      assert.truthy(vim.tbl_contains(lines, "x      close (asks first)"))
      -- Beside the first line of the tab it's on.
      local first_row = api.nvim_win_get_config(tabbar.hint_window()).row
      press "j"
      lines = tabbar.hint_lines()
      assert.equals("$ child", lines[1])
      assert.equals("Terminal · under lead", lines[2])
      assert.is_false(vim.tbl_contains(lines, "za     fold its 1 tab away"))
      assert.truthy(vim.tbl_contains(lines, "x      close"))
      assert.is_true(api.nvim_win_get_config(tabbar.hint_window()).row > first_row)
      press "<Esc>"
      vim.cmd "stopinsert"
      assert.same({}, tabbar.hint_lines())
    end)

    it("cut a long command to fit, and c shows it in full until the selection moves", function()
      local long = "podman run --rm -it --name hubdash-local " .. string.rep("-v /var/home/amachin/x:/x:z ", 8)
      local buf = H.sleep_tab { label = "todo" }
      H.sleep_tab { label = "other" }
      ft.update(buf, { command = long })
      ft.focus_buf(buf)
      tabbar.enter()
      local lines = tabbar.hint_lines()
      for _, line in ipairs(lines) do
        assert.is_true(vim.fn.strdisplaywidth(line) <= 58, line)
      end
      assert.truthy(lines[2]:find "^podman run .*…$", lines[2])
      assert.truthy(vim.tbl_contains(lines, "c      show the full command"))

      press "c"
      lines = tabbar.hint_lines()
      local shown = {}
      for n = 2, #lines do
        if lines[n] == "running" then
          break
        end
        table.insert(shown, lines[n])
      end
      -- Wrapped lines put back together are the whole command (the lines come back
      -- trimmed, so a space at a wrap is lost).
      local function squash(text)
        return (text:gsub("%s", ""))
      end
      assert.is_true(#shown > 1)
      assert.equals(squash(long), squash(table.concat(shown, "")))
      assert.truthy(vim.tbl_contains(lines, "c      hide the full command"))

      press "j"
      press "k"
      assert.truthy(tabbar.hint_lines()[2]:find "…$")
    end)

    it("say H / L and h/l along the top", function()
      settings.set("tabbar", "top")
      H.sleep_tab { label = "one" }
      tabbar.enter()
      local lines = tabbar.hint_lines()
      assert.truthy(vim.tbl_contains(lines, "H / L  move earlier / later"), table.concat(lines, "\n"))
      assert.equals("h/l move · 1-9 open · Esc back", lines[#lines])
    end)
  end)

  describe("down the left", function()
    it("shows what a tab is first, then its state and folder underneath", function()
      H.sleep_tab { label = "shell" }
      local buf = claude_tab { label = "api", status = "needs_you", title = "✳ Fixing login", note_id = "20261120-pen" }
      -- ✎: your notes have something in them.
      H.write(require("floatterm.notes").paths(ft.record(buf)).mine, "# api\n\ncheck the top bar\n")
      local lines = draw()
      assert.truthy(lines[1]:find "^  %S", lines[1]) -- the shell's command
      assert.truthy(lines[2]:match "^  idle · shell$" or lines[2]:match "^  running · shell$", lines[2])
      assert.equals("", lines[3]) -- a blank line between tabs
      assert.truthy(lines[4]:match "^▶ %S+ Fixing login$", lines[4])
      assert.truthy(lines[5]:match "^▎ ● needs you · %d+s ✎ · api$", lines[5])
      assert.equals(5, #lines)
    end)

    it("shows a Claude tab's folder until it has a summary", function()
      claude_tab { label = "api" }
      local lines = draw()
      assert.truthy(lines[1]:match "^▶ %S+ api$", lines[1])
      assert.equals("▎ ✳ new · api", lines[2])
    end)

    it("gives every line of the current tab a full-width background and an edge", function()
      H.sleep_tab { label = "shell" }
      claude_tab { label = "api", status = "working", title = "✳ Fixing login" }
      local lines = draw()
      local buf = api.nvim_win_get_buf(tabbar.window())
      local ns = api.nvim_get_namespaces().floatterm_tabbar
      local marked = {}
      for _, mark in ipairs(api.nvim_buf_get_extmarks(buf, ns, 0, -1, { details = true })) do
        local details = mark[4]
        if details.hl_group == "FloatTermCurrent" then
          assert.is_true(details.hl_eol)
          for line = mark[2], details.end_row - 1 do
            marked[line + 1] = true
          end
        end
      end
      -- The shell (lines 1-2) and the gap (3) aren't marked; the Claude tab's lines are.
      assert.is_nil(marked[1])
      assert.is_nil(marked[3])
      for n = 4, #lines do
        assert.is_true(marked[n], "line " .. n)
      end
      assert.truthy(lines[4]:find "^▶ ")
      for n = 5, #lines do
        assert.truthy(lines[n]:find "^▎ ", lines[n])
      end
      assert.is_not_nil(api.nvim_get_hl(0, { name = "FloatTermCurrent" }).bg)
    end)

    it("cuts a long summary to the bar's width with …", function()
      settings.set("tabbar_width", 20)
      claude_tab { label = "api", status = "working", title = "✳ " .. string.rep("long words ", 6) }
      local lines = draw()
      local width = 20 - 2 -- inside the border
      assert.equals(width, vim.fn.strdisplaywidth(lines[1]))
      assert.truthy(lines[1]:find "…$")
    end)

    it("drops blank lines when the tabs don't fit, then scrolls to the tab you're in", function()
      for i = 1, 14 do
        claude_tab { label = "tab" .. i, status = "done", title = "✳ task " .. i }
      end
      -- 14 tabs of 2 lines with gaps would be 41 lines; the bar has 40.
      local lines = draw()
      assert.equals(28, #lines)
      assert.is_false(vim.tbl_contains(lines, ""))
      assert.truthy(lines[1]:match "^  %S+ task 1$", lines[1])
      assert.truthy(lines[2]:match "^  ✓ done · %d+s · tab1$", lines[2])

      for i = 15, 21 do
        claude_tab { label = "tab" .. i, status = "done", title = "✳ task " .. i }
      end
      -- 21 tabs of 2 lines is 42: every tab keeps both lines and the bar scrolls,
      -- keeping the tab you're in (the last) on screen.
      lines = draw()
      assert.equals(42, #lines)
      assert.truthy(lines[42]:match "^▎ ✓ done · %d+s · tab21$", lines[42])
      local view = api.nvim_win_call(tabbar.window(), function()
        return { top = vim.fn.line "w0", bottom = vim.fn.line "w$" }
      end)
      assert.equals(42, view.bottom)
      assert.is_true(view.top > 1)
    end)

    it("closes when the float hides and is off with the setting", function()
      H.sleep_tab()
      assert.is_true(#draw() > 0)
      settings.set("tabbar", "off")
      assert.same({}, draw())
      settings.set("tabbar", "left")
      ft.hide()
      assert.same({}, draw())
    end)
  end)

  describe("decisions waiting", function()
    before_each(function()
      local decisions = require "floatterm.decisions"
      local root = H.tmpdir "decisions"
      H.stub(decisions, "root", root)
      H.stub(decisions, "CHECK_MS", 0)
      decisions.reset()
      for i = 1, 2 do
        H.write(root .. "/app/d" .. i .. ".json", vim.json.encode { session = "s1", state = "open", section = "needs-you" })
      end
    end)

    it("shows ◆ and how many after the state, in the needs-you colour", function()
      claude_tab { label = "api", status = "working", session_id = "s1" }
      claude_tab { label = "other", status = "working", session_id = "s2" }
      local lines = draw()
      assert.truthy(lines[2]:find("◌ working · %d+s ◆ 2 · api"), lines[2])
      assert.is_nil(lines[5]:find("◆", 1, true))
    end)

    it("shows it along the top too", function()
      settings.set("tabbar", "top")
      claude_tab { label = "api", status = "working", session_id = "s1" }
      assert.truthy(draw()[1]:find("◆ 2", 1, true))
    end)
  end)

  describe("marks", function()
    local marks

    before_each(function()
      marks = require "floatterm.marks"
    end)

    it("takes the small Claude's pick after each turn, and none takes it off", function()
      local buf = claude_tab { label = "api", status = "done" }
      marks.from_summary(ft.record(buf), "review")
      assert.equals("review", ft.record(buf).mark)
      assert.equals("claude", ft.record(buf).mark_by)
      marks.from_summary(ft.record(buf), "done")
      assert.equals("done", ft.record(buf).mark)
      marks.from_summary(ft.record(buf), "none")
      assert.is_nil(ft.record(buf).mark)
    end)

    it("never replaces a mark you set yourself, until you take it off", function()
      local buf = claude_tab { label = "api", status = "done" }
      marks.set(buf, "blocked")
      marks.from_summary(ft.record(buf), "done")
      marks.from_summary(ft.record(buf), "none")
      assert.equals("blocked", ft.record(buf).mark)
      assert.is_nil(ft.record(buf).mark_by)

      marks.set(buf, nil)
      marks.from_summary(ft.record(buf), "parked")
      assert.equals("parked", ft.record(buf).mark)
      -- Setting the same word yourself makes it yours.
      marks.set(buf, "parked")
      marks.from_summary(ft.record(buf), "done")
      assert.equals("parked", ft.record(buf).mark)
    end)

    -- The highlight on `text` in line `row` of the bar (0-based), or nil.
    local function highlight_on(row, text)
      local buf = api.nvim_win_get_buf(tabbar.window())
      local line = api.nvim_buf_get_lines(buf, row, row + 1, false)[1]
      local col = line:find(text, 1, true) - 1
      local found
      for _, mark in ipairs(api.nvim_buf_get_extmarks(buf, -1, { row, 0 }, { row, -1 }, { details = true })) do
        local d = mark[4]
        if mark[3] <= col and (d.end_col or 0) > col and d.priority == 200 then
          found = d.hl_group
        end
      end
      return found
    end

    it("leads the second line with the label in its colour", function()
      local buf = H.sleep_tab { label = "api" }
      marks.set(buf, "review")
      local lines = draw()
      assert.truthy(lines[2]:find "^▎  review  idle" or lines[2]:find "^▎  review  running", lines[2])
      assert.equals("FloatTermMarkBlue", highlight_on(1, "review"))
    end)

    it("greys a tab marked done all over, both lines kept", function()
      H.sleep_tab { label = "shell" }
      local buf = claude_tab { label = "api", status = "working", title = "✳ Fixing login" }
      marks.toggle_done(buf)
      local lines = draw()
      assert.equals(5, #lines)
      assert.truthy(lines[5]:find "^▎  done  ◌ working", lines[5])
      assert.equals("FloatTermMarkGreen", highlight_on(4, "done"))
      assert.equals("FloatTermMarkedDone", highlight_on(3, "Fixing login"))
      assert.equals("FloatTermMarkedDone", highlight_on(4, "working"))
      -- The other tab isn't greyed.
      assert.is_not.equals("FloatTermMarkedDone", highlight_on(1, "idle") or highlight_on(1, "running"))
      marks.toggle_done(buf)
      assert.is_nil(ft.record(buf).mark)
    end)

    it("gives your own label the same colour every time, cut to 16 characters", function()
      local buf = H.sleep_tab { label = "api" }
      marks.set(buf, "waiting on Sam and the infra team")
      assert.equals("waiting on Sam a", ft.record(buf).mark)
      assert.equals(marks.colour "waiting on Sam a", marks.colour "waiting on Sam a")
      assert.truthy(vim.tbl_contains({ "purple", "cyan", "orange", "yellow" }, marks.colour "waiting on Sam a"))
    end)

    local function press(text)
      api.nvim_feedkeys(api.nvim_replace_termcodes(text, true, false, true), "x", false)
    end

    it("d in the bar marks the selected tab done, and again takes it off", function()
      local buf = H.sleep_tab { label = "api" }
      tabbar.enter()
      press "d"
      assert.equals("done", ft.record(buf).mark)
      assert.truthy(vim.tbl_contains(tabbar.hint_lines(), "d      not done"))
      press "d"
      assert.is_nil(ft.record(buf).mark)
    end)

    it("t then a key puts that label on, t t takes it off, listing them while it waits", function()
      local buf = H.sleep_tab { label = "api" }
      tabbar.enter()
      local listed
      local real = vim.fn.getcharstr
      H.stub(vim.fn, "getcharstr", function()
        listed = tabbar.hint_lines()
        return real()
      end)
      press "tr"
      assert.equals("review", ft.record(buf).mark)
      for _, line in ipairs { "t d    done", "t r    review", "t b    blocked", "t p    parked", "t e    your own label" } do
        assert.truthy(vim.tbl_contains(listed, line), line)
      end
      -- Back to the usual keys after.
      assert.truthy(vim.tbl_contains(tabbar.hint_lines(), "t      put a label on it"))
      press "tt"
      assert.is_nil(ft.record(buf).mark)
    end)

    it("t e asks for your own label and offers it next time", function()
      H.stub(marks, "path", H.tmpdir "marks" .. "/marks.json")
      local buf = H.sleep_tab { label = "api" }
      tabbar.enter()
      H.answer_input "waiting on Sam"
      press "te"
      assert.equals("waiting on Sam", ft.record(buf).mark)
      assert.same({ "waiting on Sam" }, marks.recent())
      assert.same({ "waiting on Sam" }, marks.complete "wait")
      assert.same({}, marks.complete "zz")
    end)

    it("takes its labels and keys from the settings", function()
      settings.set("marks", { { key = "s", word = "shipped", colour = "green" } })
      local buf = H.sleep_tab { label = "api" }
      tabbar.enter()
      press "ts"
      assert.equals("shipped", ft.record(buf).mark)
      assert.equals("green", marks.colour "shipped")
    end)

    it("goes after the emoji along the top", function()
      settings.set("tabbar", "top")
      local buf = H.sleep_tab { label = "shell" }
      marks.set(buf, "parked")
      local line = draw()[1]
      assert.truthy(line:find(ft.record(buf).emoji .. "  parked  $ shell", 1, true), line)
    end)
  end)

  describe("Claude's summary under the bar", function()
    local notes

    before_each(function()
      notes = require "floatterm.notes"
    end)

    -- A Claude tab with a summary whose title is `title`.
    local function summarised(label, title)
      local buf = claude_tab { label = label, status = "working", note_id = "20261120-" .. label }
      local paths = notes.paths(ft.record(buf))
      H.write(paths.claude_json, vim.json.encode { title = title, now = "Task 1", tasks = { { name = "Schema", state = "in_progress" } } })
      return buf
    end

    local function summary_text()
      local win = tabbar.summary_window()
      if not win then
        return nil
      end
      return table.concat(api.nvim_buf_get_lines(api.nvim_win_get_buf(win), 0, -1, false), "\n")
    end

    it("shows the tab you're in below the tab list, in the same box", function()
      summarised("api", "SD-1 · Login fix")
      tabbar.redraw()
      assert.truthy(summary_text(), "no summary")
      assert.truthy(summary_text():find("Login fix", 1, true), summary_text())
      local bar = api.nvim_win_get_config(tabbar.window())
      local below = api.nvim_win_get_config(tabbar.summary_window())
      assert.equals(ft.layout().tabbar.height, bar.height + below.height + 4)
      assert.is_true(below.width <= 28)
    end)

    it("shows nothing for a shell tab or a Claude tab without one yet", function()
      H.sleep_tab { label = "shell" }
      tabbar.redraw()
      assert.is_nil(tabbar.summary_window())
      claude_tab { label = "fresh", status = "working", note_id = "20261120-fresh" }
      tabbar.redraw()
      assert.is_nil(tabbar.summary_window())
    end)

    it("follows the selection in the bar, then goes back to the tab you're in", function()
      local first = summarised("one", "First piece")
      summarised("two", "Second piece")
      tabbar.redraw()
      assert.truthy(summary_text():find("Second piece", 1, true))
      tabbar.enter()
      vim.api.nvim_feedkeys(vim.keycode "k", "x", false)
      assert.truthy(summary_text():find("First piece", 1, true), summary_text())
      vim.api.nvim_set_current_win(ft.window())
      H.wait(1000, function()
        return summary_text() and summary_text():find("Second piece", 1, true)
      end, "didn't go back to the current tab")
      -- Switching tab with the keys changes it too.
      ft.focus_buf(first)
      tabbar.redraw()
      assert.truthy(summary_text():find("First piece", 1, true))
    end)

    it("isn't drawn under the bar with the setting elsewhere, or with the bar along the top", function()
      summarised("api", "SD-1 · Login fix")
      settings.set("claude_summary", "asked")
      tabbar.redraw()
      assert.is_nil(tabbar.summary_window())
      settings.set("claude_summary", "bar")
      settings.set("tabbar", "top")
      tabbar.redraw()
      assert.is_nil(tabbar.summary_window())
    end)

    it("keeps the footer when there's no room for everything", function()
      local lines = { "title", "a", "b", "c", "rule", "hint", "buttons" }
      local highlights = { { line = 0, col = 0, end_col = 1 }, { line = 2, col = 0, end_col = 1 }, { line = 6, col = 0, end_col = 1 } }
      local targets = { { kind = "fold", name = "details", line = 6, col = 1, end_col = 4 } }
      local out, hls, found = tabbar.fit_summary(lines, highlights, targets, 3, 5)
      assert.same({ "title", "a", "rule", "hint", "buttons" }, out)
      assert.same({ 0, 4 }, vim.tbl_map(function(h)
        return h.line
      end, hls))
      assert.equals(4, found[1].line)
    end)

    it("opens the full summary with s in the bar", function()
      local buf = summarised("api", "SD-1 · Login fix")
      tabbar.redraw()
      tabbar.enter()
      local bar = api.nvim_get_current_win()
      vim.api.nvim_feedkeys("s", "x", false)
      local popup = api.nvim_get_current_win()
      assert.is_not.equals(bar, popup)
      assert.truthy(table.concat(api.nvim_buf_get_lines(0, 0, -1, false), "\n"):find("Login fix", 1, true))
      vim.api.nvim_feedkeys("q", "x", false)
      assert.equals(bar, api.nvim_get_current_win())
      assert.truthy(ft.record(buf))
    end)

    it("opens the full summary at a section when its button is clicked", function()
      local buf = claude_tab { label = "api", status = "working", note_id = "20261120-click" }
      H.write(
        notes.paths(ft.record(buf)).claude_json,
        vim.json.encode { title = "Login fix", decisions = { "Use groups" }, details = { "Branch x" } }
      )
      tabbar.redraw()
      local win = tabbar.summary_window()
      local lines = api.nvim_buf_get_lines(api.nvim_win_get_buf(win), 0, -1, false)
      local row = #lines - 1
      local col = lines[#lines]:find("Details", 1, true)
      local pos = api.nvim_win_get_position(win)
      -- Inside the border (one row down, one column across), 1-based as Neovim gives it.
      H.stub(vim.fn, "getmousepos", function()
        return {
          screenrow = pos[1] + 1 + row + 1,
          screencol = pos[2] + 1 + vim.fn.strdisplaywidth(lines[#lines]:sub(1, col)) + 1,
          winid = 0,
          line = 0,
          column = 0,
        }
      end)
      vim.api.nvim_feedkeys(vim.keycode "<LeftMouse>", "x", false)
      H.wait(1000, function()
        return table.concat(api.nvim_buf_get_lines(0, 0, -1, false), "\n"):find("Branch x", 1, true)
      end, "the full view didn't open at Details")
      assert.is_true(notes.folds("20261120-click").details)
    end)
  end)

  describe("along the top", function()
    before_each(function()
      settings.set("tabbar", "top")
    end)

    it("puts every tab on one line with separators", function()
      H.sleep_tab { label = "shell" }
      claude_tab { label = "api", status = "done", title = "✳ Tidy" }
      local lines = draw()
      -- The second row is Claude's summary, empty for one without a summary.
      assert.equals(2, #lines)
      assert.equals("", vim.trim(lines[2]))
      assert.truthy(lines[1]:find("$ shell", 1, true))
      assert.truthy(lines[1]:find(" │ ▶ " .. ft.record(ft.tabs()[2].buf).emoji .. " ✓ done", 1, true))
      -- Each tab starts with its emoji.
      assert.truthy(lines[1]:find(ft.record(ft.tabs()[1].buf).emoji .. " $ shell", 1, true))
      assert.truthy(lines[1]:find("Tidy", 1, true))
      assert.truthy(lines[1]:find("api", 1, true))
    end)

    it("puts Claude's summary of the tab showing on the second row", function()
      local notes = require "floatterm.notes"
      local buf = claude_tab { label = "api", status = "working", note_id = "20261120-top" }
      H.write(
        notes.paths(ft.record(buf)).claude_json,
        vim.json.encode {
          title = "SD-1 · Login fix",
          now = "Task 2",
          tasks = { { name = "Schema", state = "done" }, { name = "Model", state = "in_progress" } },
          links = { { title = "PR #9 console", url = "https://x/pull/9", note = "Opened" } },
        }
      )
      local lines = draw()
      for _, text in ipairs { "SD-1 · Login fix", "◌ Task 2", "75%", "▸ Model", "PR #9 console" } do
        assert.truthy(lines[2]:find(text, 1, true), text .. " in " .. lines[2])
      end
      assert.is_true(vim.fn.strdisplaywidth(lines[2]) <= 196)
    end)

    it("has one row with Claude's summary shown elsewhere", function()
      settings.set("claude_summary", "asked")
      H.sleep_tab { label = "shell" }
      assert.equals(1, #draw())
    end)

    it("shortens summaries, then scrolls to keep the current tab in view", function()
      for i = 1, 4 do
        claude_tab { label = "t" .. i, status = "working", title = "✳ " .. string.rep("summary" .. i .. " ", 8) }
      end
      local line = draw()[1]
      assert.is_true(vim.fn.strdisplaywidth(line) <= 196)
      -- Folders go before summaries are cut.
      assert.is_nil(line:find("t1", 1, true))
      assert.truthy(line:find("…", 1, true))

      for i = 5, 20 do
        claude_tab { label = "t" .. i, status = "working", title = "✳ task" }
      end
      line = draw()[1]
      -- The current (last) tab shows, with ‹ for the tabs before.
      assert.truthy(line:find "^‹ ")
      assert.truthy(line:find("▶", 1, true))
    end)
  end)

  describe("Asks", function()
    local asks_mod

    local function press(text)
      api.nvim_feedkeys(api.nvim_replace_termcodes(text, true, false, true), "x", false)
    end

    -- The highlight on `text` on whichever bar line holds it, or nil.
    local function highlight_of(text)
      local lines = draw()
      local buf = api.nvim_win_get_buf(tabbar.window())
      for row, line in ipairs(lines) do
        local col = line:find(text, 1, true)
        if col then
          local found
          for _, mark in ipairs(api.nvim_buf_get_extmarks(buf, -1, { row - 1, 0 }, { row - 1, -1 }, { details = true })) do
            local d = mark[4]
            if mark[3] <= col - 1 and (d.end_col or 0) > col - 1 and d.priority == 200 then
              found = d.hl_group
            end
          end
          return found
        end
      end
    end

    local function ask_tab(fields)
      local buf = asks_mod.start("q", nil)
      ft.update(buf, fields)
      return buf
    end

    before_each(function()
      asks_mod = require "floatterm.asks"
      -- An Ask starts `claude`; a fake one, so the guard never sees it.
      H.script(H.fake_bin(), "claude", "exec sleep 300")
    end)

    it("heads the Asks with a count", function()
      H.sleep_tab { label = "shell" }
      ask_tab { status = "done" }
      ask_tab { status = "done" }
      local text = table.concat(draw(), "\n")
      assert.truthy(text:find("🔎 Asks · 2", 1, true), text)
    end)

    it("shows when an Ask closes, yellow in its last 15 minutes, and 📌 when kept", function()
      settings.set("tabbar_width", 44)
      local total = settings.get "ask_hours" * 3600
      local buf = ask_tab { status = "done", ask_answered_at = os.time() - (total - 70 * 60) }
      assert.truthy(table.concat(draw(), "\n"):find("closes in 1h 10m", 1, true))
      assert.is_not.equals("FloatTermNeedsYou", highlight_of "closes in 1h 10m")
      ft.update(buf, { ask_answered_at = os.time() - (total - 10 * 60) })
      assert.truthy(table.concat(draw(), "\n"):find("closes in 10m", 1, true))
      assert.equals("FloatTermNeedsYou", highlight_of "closes in 10m")
      ft.update(buf, { ask_kept = true })
      local text = table.concat(draw(), "\n")
      assert.truthy(text:find("📌", 1, true), text)
      assert.truthy(text:find("kept", 1, true), text)
      assert.truthy(text:find("A1", 1, true), text)
    end)

    it("puts the A numbers on the folded Asks heading while the bar numbers tabs", function()
      local plain = H.sleep_tab { label = "shell" }
      ask_tab { status = "done" }
      ask_tab { status = "done" }
      ask_tab { status = "done" }
      ft.focus_buf(plain)
      ft.update(asks_mod.group().buf, { children_folded = true })
      tabbar.show_numbers(require("floatterm.numbers").all())
      local text = table.concat(draw(), "\n")
      assert.truthy(text:find("🔎 Asks · A1-A3", 1, true), text)
      settings.set("tabbar", "top")
      text = table.concat(draw(), "\n")
      assert.truthy(text:find("🔎 Asks · A1-A3", 1, true), text)
      tabbar.show_numbers(nil)
      text = table.concat(draw(), "\n")
      assert.truthy(text:find("🔎 Asks · 3", 1, true), text)
      assert.is_nil(text:find("A1-A3", 1, true), text)
    end)

    it("offers no g on an Ask, and no r, g or x on the Asks heading", function()
      H.sleep_tab { label = "shell" }
      ask_tab { status = "done" }
      draw()
      tabbar.enter()
      local function keys_listed()
        local listed = {}
        for _, line in ipairs(tabbar.hint_lines()) do
          local key = line:match "^(%S+)  "
          if key then
            listed[key] = true
          end
        end
        return listed
      end
      local on_ask = keys_listed()
      assert.is_nil(on_ask.g, vim.inspect(tabbar.hint_lines()))
      assert.truthy(on_ask.x)
      -- Up to the heading, the bar's first row.
      api.nvim_win_set_cursor(0, { 1, 0 })
      api.nvim_exec_autocmds("CursorMoved", { buffer = api.nvim_get_current_buf() })
      local on_heading = keys_listed()
      assert.truthy(tabbar.hint_lines()[1]:find("Asks", 1, true), vim.inspect(tabbar.hint_lines()))
      assert.is_nil(on_heading.g, vim.inspect(tabbar.hint_lines()))
      assert.is_nil(on_heading.r, vim.inspect(tabbar.hint_lines()))
      assert.is_nil(on_heading.x, vim.inspect(tabbar.hint_lines()))
      -- And the keys do nothing there: no rename prompt, no question.
      local asked = {}
      H.stub(vim.ui, "input", function(opts)
        table.insert(asked, opts.prompt)
      end)
      H.stub(vim.ui, "select", function(_, opts)
        table.insert(asked, opts.prompt)
      end)
      press "r"
      press "x"
      press "g"
      assert.same({}, asked)
      assert.truthy(asks_mod.group())
    end)

    it("keeps an unread Ask in view while Asks is folded, and folds it once you've looked", function()
      tabbar.setup()
      local plain = H.sleep_tab { label = "shell" }
      local unread = asks_mod.start("unread question", nil)
      local read = asks_mod.start("read question", nil)
      ft.focus_buf(plain)
      local now = os.time()
      ft.update(unread, { status = "done", ask_replied_at = now, ask_seen_at = now - 60 })
      ft.update(read, { status = "done", ask_replied_at = now - 60, ask_seen_at = now - 30 })
      H.wait(1000, function()
        return asks_mod.group().children_folded == true
      end, "Asks didn't fold")
      local text = table.concat(draw(), "\n")
      assert.truthy(text:find("🔎 Asks", 1, true), text)
      assert.truthy(text:find("unread question", 1, true), text)
      assert.is_nil((text:gsub("unread question", "")):find("read question", 1, true), text)

      -- Looking at it marks it seen; once you're elsewhere it folds away with the rest.
      ft.focus_buf(unread)
      H.wait(1000, function()
        return (ft.record(unread).ask_seen_at or 0) >= now
      end, "showing the Ask didn't mark it seen")
      ft.focus_buf(plain)
      H.wait(1000, function()
        return asks_mod.group().children_folded == true
      end, "Asks didn't fold again")
      text = table.concat(draw(), "\n")
      assert.truthy(text:find("🔎 Asks", 1, true), text)
      assert.is_nil(text:find("question", 1, true), text)
    end)

    it("leaves an Ask folded away after p twice, since keeping it isn't an answer", function()
      tabbar.setup()
      local plain = H.sleep_tab { label = "shell" }
      local buf = asks_mod.start("kept question", nil)
      ft.focus_buf(plain)
      local now = os.time()
      ft.update(buf, { status = "done", ask_replied_at = now - 60, ask_seen_at = now - 30 })
      draw()
      tabbar.enter()
      -- Up to the Ask (the heading unfolds while it's selected), then p twice.
      api.nvim_win_set_cursor(0, { 1, 0 })
      api.nvim_exec_autocmds("CursorMoved", { buffer = api.nvim_get_current_buf() })
      press "j"
      assert.equals(buf, tabbar.selected().buf)
      press "p"
      press "p"
      assert.is_nil(ft.record(buf).ask_kept)
      assert.is_false(asks_mod.is_unread(ft.record(buf)))
      api.nvim_set_current_win(ft.window())
      H.wait(1000, function()
        return asks_mod.group().children_folded == true
      end, "Asks didn't fold on leaving the bar")
      local text = table.concat(draw(), "\n")
      assert.is_nil(text:find("kept question", 1, true), text)
    end)

    it("lists p on an Ask only, and p keeps it", function()
      local plain = claude_tab { label = "plain", status = "done" }
      local buf = ask_tab { status = "done", ask_answered_at = os.time() }
      draw()
      tabbar.enter()
      local lines = tabbar.hint_lines()
      local found
      for _, line in ipairs(lines) do
        found = found or line:find "^p +keep"
      end
      assert.truthy(found, vim.inspect(lines))
      press "p"
      assert.is_true(ft.record(buf).ask_kept)
      assert.truthy(vim.tbl_contains(tabbar.hint_lines(), "p      let it close"))
      ft.focus_buf(plain)
      tabbar.enter()
      for _, line in ipairs(tabbar.hint_lines()) do
        assert.is_nil(line:find "^p ")
      end
    end)

    describe("what a tab found, and an Ask's answer card", function()
      local remote

      before_each(function()
        remote = require "floatterm.remote"
        H.stub(remote, "ARM_MS", 0)
      end)

      -- The Found pop-up's lines, or nil when it isn't showing.
      local function found_popup()
        for _, win in ipairs(api.nvim_list_wins()) do
          local config = api.nvim_win_get_config(win)
          if config.relative ~= "" and config.title and vim.inspect(config.title):find("Found", 1, true) then
            return api.nvim_buf_get_lines(api.nvim_win_get_buf(win), 0, -1, false)
          end
        end
        return nil
      end

      local function keys_listed()
        local listed = {}
        for _, line in ipairs(tabbar.hint_lines()) do
          local key = line:match "^(%S+)  "
          if key then
            listed[key] = true
          end
        end
        return listed
      end

      -- An Ask, done, whose answer card offers two follow-ups and found `target`.
      local function answered_ask(target)
        local buf = ask_tab { status = "done", ask_answered_at = os.time(), note_id = "20261201-ask" }
        H.write(
          require("floatterm.notes").paths(ft.record(buf)).claude_json,
          vim.json.encode {
            title = "Review points",
            question = "did it get done?",
            answer = "Yes: in c0495dc",
            follow_ups = { "who reviewed it?", "what's left?" },
          }
        )
        ft.update(buf, { found = { { kind = "tab", target = ft.record(target).uid, label = "steward" } } })
        return buf
      end

      -- What was typed into a tab's terminal, as { job, text }.
      local function capture_sends()
        local sent = {}
        H.stub(vim.fn, "chansend", function(job, text)
          table.insert(sent, { job, text })
          return #text
        end)
        return sent
      end

      it("shows ↗ until you act on a found offer", function()
        local target = H.sleep_tab { label = "steward" }
        local asking = H.sleep_tab { label = "asking" }
        local text = table.concat(draw(), "\n")
        assert.is_nil(text:find("↗", 1, true), text)
        ft.update(asking, { found = { { kind = "tab", target = ft.record(target).uid, label = "steward" } } })
        text = table.concat(draw(), "\n")
        assert.truthy(text:find("· ↗ asking", 1, true), text)
        -- f on the selected tab brings the Found pop-up back; g there goes.
        tabbar.enter()
        assert.equals(asking, tabbar.selected().buf)
        assert.truthy(keys_listed().f, vim.inspect(tabbar.hint_lines()))
        press "f"
        assert.truthy(found_popup(), "no Found pop-up")
        press "g"
        assert.equals(target, ft.current_buf())
        assert.equals("went", ft.record(asking).found[1].acted)
        text = table.concat(draw(), "\n")
        assert.is_nil(text:find("↗", 1, true), text)
        -- No f on a tab that found nothing.
        tabbar.enter()
        assert.is_nil(keys_listed().f, vim.inspect(tabbar.hint_lines()))
      end)

      it("f and n on a selected Ask", function()
        local target = H.sleep_tab { label = "steward" }
        local buf = answered_ask(target)
        draw()
        tabbar.enter()
        assert.equals(buf, tabbar.selected().buf)
        local listed = keys_listed()
        assert.truthy(listed.f and listed.n, vim.inspect(tabbar.hint_lines()))
        press "f"
        local lines = found_popup()
        assert.truthy(lines, "no Found pop-up")
        assert.truthy(vim.tbl_contains(lines, "  Esc  Stay here"), vim.inspect(lines))
        -- Esc goes back to the bar, the Ask still selected.
        press "<Esc>"
        assert.equals(tabbar.window(), api.nvim_get_current_win())
        assert.equals(buf, tabbar.selected().buf)
        local sent = capture_sends()
        local prompts = H.answer_select "what's left?"
        press "n"
        assert.equals(1, #prompts)
        assert.same({ { ft.record(buf).job, "what's left?\r" } }, sent)
        -- Not while Claude is working in it, and n isn't offered then.
        ft.update(buf, { status = "working" })
        tabbar.enter()
        assert.is_nil(keys_listed().n, vim.inspect(tabbar.hint_lines()))
        H.capture_notify()
        press "n"
        assert.equals(1, #sent)
      end)

      it("clicking a Found line acts on it, and a follow-up line sends it", function()
        local target = H.sleep_tab { label = "steward" }
        local buf = answered_ask(target)
        tabbar.redraw()
        -- A click on the box's line holding `text`.
        local function click(text)
          local win = tabbar.summary_window()
          assert.truthy(win, "no answer card")
          local lines = api.nvim_buf_get_lines(api.nvim_win_get_buf(win), 0, -1, false)
          local row, col
          for i, line in ipairs(lines) do
            col = line:find(text, 1, true)
            if col then
              row = i - 1
              break
            end
          end
          assert.truthy(row, text .. " isn't in " .. vim.inspect(lines))
          local pos = api.nvim_win_get_position(win)
          H.stub(vim.fn, "getmousepos", function()
            return {
              screenrow = pos[1] + 1 + row + 1,
              screencol = pos[2] + 1 + vim.fn.strdisplaywidth(lines[row + 1]:sub(1, col)) + 1,
              winid = 0,
              line = 0,
              column = 0,
            }
          end)
          api.nvim_feedkeys(vim.keycode "<LeftMouse>", "x", false)
        end
        local sent = capture_sends()
        click "who reviewed it?"
        H.wait(1000, function()
          return #sent > 0
        end, "the follow-up wasn't sent")
        assert.same({ ft.record(buf).job, "who reviewed it?\r" }, sent[1])
        click "steward"
        H.wait(1000, function()
          return ft.current_buf() == target
        end, "didn't go to the tab found")
        assert.equals("went", ft.record(buf).found[1].acted)
      end)
    end)
  end)
end)

describe("bookmark", function()
  local bookmark

  before_each(function()
    H.isolate()
    ft = require "floatterm"
    bookmark = require "floatterm.bookmark"
    settings = require "floatterm.settings"
    H.isolate()
  end)

  after_each(function()
    H.close_all_tabs()
    bookmark.redraw()
    H.restore()
    H.close_floats()
  end)

  it("shows a mark per Claude tab in tab order, and nothing for shells", function()
    H.sleep_tab()
    assert.is_nil((function()
      bookmark.redraw()
      return bookmark.text()
    end)())
    claude_tab { status = "needs_you" }
    claude_tab { status = "working" }
    claude_tab {}
    bookmark.redraw()
    assert.equals(" ● ◌ ✳ ", bookmark.text())
  end)

  it("adds ◆ to a Claude tab with decisions waiting for you", function()
    local decisions = require "floatterm.decisions"
    local root = H.tmpdir "decisions"
    H.stub(decisions, "root", root)
    H.stub(decisions, "CHECK_MS", 0)
    decisions.reset()
    H.write(root .. "/app/d1.json", vim.json.encode { session = "s1", state = "open", section = "needs-you" })
    claude_tab { status = "working", session_id = "s1" }
    claude_tab { status = "working", session_id = "s2" }
    bookmark.redraw()
    assert.equals(" ◌◆ ◌ ", bookmark.text())
  end)

  it("hides with the setting", function()
    claude_tab { status = "done" }
    bookmark.toggle()
    bookmark.redraw()
    assert.is_nil(bookmark.text())
    assert.is_false(settings.get "bookmark")
    bookmark.toggle()
    bookmark.redraw()
    assert.equals(" ✓ ", bookmark.text())
  end)
end)
