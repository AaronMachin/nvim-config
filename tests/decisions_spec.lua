-- lua/floatterm/decisions: decisions waiting for you per Claude tab, and every decision
-- for the palette, from the decisions mod's files.

local H = require "test_helpers"

local decisions, root

local function decision(store, id, fields)
  H.write(root .. "/" .. store .. "/" .. id .. ".json", vim.json.encode(fields))
end

describe("decisions waiting", function()
  before_each(function()
    decisions = require "floatterm.decisions"
    root = H.tmpdir "decisions"
    H.stub(decisions, "root", root)
    H.stub(decisions, "CHECK_MS", 0)
    H.stub(decisions, "WATCH", false)
    decisions.reset()
  end)

  after_each(function()
    decisions.reset()
    H.restore()
  end)

  local tab = { kind = "claude", session_id = "s1" }

  it("counts only this session's open and live ones that need you", function()
    decision("app-1", "d1", { session = "s1", state = "open", section = "needs-you" })
    decision("app-1", "d2", { session = "s1", state = "live", section = "needs-you" })
    decision("app-1", "d3", { session = "s1", state = "ready", section = "needs-you" })
    decision("app-1", "d4", { session = "s1", state = "sent", section = "needs-you" })
    decision("app-1", "d5", { session = "s1", state = "open", section = "claudes-call" })
    decision("app-1", "d6", { session = "s2", state = "open", section = "needs-you" })
    decision("other-2", "d1", { session = "s1", state = "open" })
    H.write(root .. "/app-1/session-s1.json", "{}")
    H.write(root .. "/app-1/d9.json", "not json")
    assert.equals(3, decisions.count(tab))
    assert.equals(1, decisions.count { kind = "claude", session_id = "s2" })
  end)

  it("picks up a new one, and one answered since", function()
    decision("app-1", "d1", { session = "s1", state = "open", section = "needs-you" })
    assert.equals(1, decisions.count(tab))
    decision("app-1", "d2", { session = "s1", state = "open", section = "needs-you" })
    assert.equals(2, decisions.count(tab))
    decision("app-1", "d1", { session = "s1", state = "ready", section = "needs-you", answer = { option = 1 } })
    assert.equals(1, decisions.count(tab))
    os.remove(root .. "/app-1/d2.json")
    assert.equals(0, decisions.count(tab))
  end)

  it("is 0 for a shell, a tab without a session, or without the mod", function()
    decision("app-1", "d1", { session = "s1", state = "open", section = "needs-you" })
    assert.equals(0, decisions.count { kind = "shell", session_id = "s1" })
    assert.equals(0, decisions.count { kind = "claude" })
    H.stub(decisions, "root", root .. "/missing")
    decisions.reset()
    assert.equals(0, decisions.count(tab))
  end)
  it("lists every decision, waiting ones first, newest first, leaving out replay folders", function()
    decision("app-1", "d1", {
      id = "d1",
      number = 1,
      title = "Old open",
      state = "open",
      section = "needs-you",
      session = "s1",
      updatedAt = "2026-11-01T10:00:00.000Z",
    })
    decision("app-1", "d2", {
      id = "d2",
      number = 2,
      title = "Answered",
      state = "sent",
      section = "needs-you",
      answer = { option = 1 },
      updatedAt = "2026-11-20T10:00:00.000Z",
    })
    decision("app-1", "d3", {
      id = "d3",
      number = 3,
      title = "Parked",
      state = "parked",
      section = "needs-you",
      updatedAt = "2026-11-10T10:00:00.000Z",
    })
    decision("other-2", "d1", {
      id = "d1",
      number = 1,
      title = "New live",
      state = "live",
      section = "needs-you",
      updatedAt = "2026-11-15T10:00:00.000Z",
    })
    decision("other-2", "d4", {
      id = "d4",
      number = 4,
      title = "Claude's call",
      state = "open",
      section = "claudes-call",
      updatedAt = "2026-11-25T10:00:00.000Z",
    })
    decision("replay-abc", "d1", {
      id = "d1",
      title = "From a replay",
      state = "open",
      section = "needs-you",
      updatedAt = "2026-11-30T10:00:00.000Z",
    })
    H.write(root .. "/app-1/d9.json", "not json")
    local list = decisions.list()
    assert.same(
      { "New live", "Old open", "Claude's call", "Answered", "Parked" },
      vim.tbl_map(function(d)
        return d.title
      end, list)
    )
    assert.is_true(list[1].waiting)
    assert.equals("other-2", list[1].repo)
    assert.equals("2026-11-15T10:00:00.000Z", list[1].updated_at)
    assert.equals("s1", list[2].session)
    assert.same({ option = 1 }, list[4].answer)
    assert.is_false(list[4].waiting)
  end)

  it("reads a decision again only when its file changes", function()
    decision("app-1", "d1", { id = "d1", title = "First", state = "open", updatedAt = "2026-11-01T10:00:00.000Z" })
    assert.equals("First", decisions.list()[1].title)
    local reads = 0
    local real_open = io.open
    io.open = function(...)
      reads = reads + 1
      return real_open(...)
    end
    local ok, err = pcall(decisions.list)
    io.open = real_open
    assert(ok, err)
    assert.equals(0, reads)
    decision(
      "app-1",
      "d1",
      { id = "d1", title = "Renamed since", state = "open", updatedAt = "2026-11-02T10:00:00.000Z" }
    )
    assert.equals("Renamed since", decisions.list()[1].title)
  end)

  it("skips folders left by test runs", function()
    decision("tmp-Ab12-9f", "d1", { id = "d1", session = "s1", state = "open", section = "needs-you" })
    decision("replay-Cd34-8e", "d1", { id = "d1", session = "s1", state = "open", section = "needs-you" })
    assert.equals(0, decisions.count(tab))
    assert.equals(0, #decisions.list())
  end)

  describe("watching", function()
    before_each(function()
      H.stub(decisions, "WATCH", true)
    end)

    -- Counts calls to vim.uv.fs_stat while `fn` runs, which is one per decision file
    -- looked at.
    local function stats_during(fn)
      local n = 0
      local real = vim.uv.fs_stat
      vim.uv.fs_stat = function(...)
        n = n + 1
        return real(...)
      end
      local ok, err = pcall(fn)
      vim.uv.fs_stat = real
      assert(ok, err)
      return n
    end

    it("hears a decision answered in place, and leaves an unchanged folder alone", function()
      decision("app-1", "d1", { session = "s1", state = "open", section = "needs-you" })
      assert.equals(1, decisions.count(tab))
      -- Rewritten in place, as the mod does when you answer, so the folder's own time
      -- stays the same.
      local file = io.open(root .. "/app-1/d1.json", "r+")
      file:write(vim.json.encode { session = "s1", state = "sent", section = "needs-you" })
      file:close()
      assert.is_true(vim.wait(2000, function()
        return decisions.count(tab) == 0
      end, 20))
      vim.wait(200, function()
        return false
      end, 20)
      decisions.refresh()
      assert.equals(0, stats_during(decisions.refresh))
    end)

    it("still looks through every folder once every FULL_MS", function()
      decision("app-1", "d1", { session = "s1", state = "open", section = "needs-you" })
      decisions.refresh()
      assert.equals(0, stats_during(decisions.refresh))
      H.stub(decisions, "FULL_MS", 0)
      assert.equals(1, stats_during(decisions.refresh))
    end)
  end)
end)
