-- lua/floatterm/numbers: tabs numbered 1, 2, 3 in bar order, with Asks numbered A1, A2
-- on their own and the Asks heading A.

local H = require "test_helpers"

local ft, numbers

describe("tab numbers", function()
  before_each(function()
    H.isolate()
    ft = require "floatterm"
    numbers = require "floatterm.numbers"
  end)

  after_each(function()
    H.close_all_tabs()
    H.restore()
    H.close_floats()
  end)

  it("numbers tabs from 1 in bar order, skipping Asks", function()
    local first = H.sleep_tab()
    local ask = H.sleep_tab()
    local third = H.sleep_tab()
    ft.update(ask, { ask = true })
    assert.equals("1", numbers.label(ft.record(first)))
    assert.equals("A1", numbers.label(ft.record(ask)))
    assert.equals("2", numbers.label(ft.record(third)))
  end)

  it("numbers Asks A1, A2 in bar order, oldest first", function()
    local one = H.sleep_tab()
    local two = H.sleep_tab()
    ft.update(one, { ask = true })
    ft.update(two, { ask = true })
    assert.equals("A1", numbers.label(ft.record(one)))
    assert.equals("A2", numbers.label(ft.record(two)))
  end)

  it("finds a tab by number or A number, any case", function()
    H.sleep_tab()
    local ask = H.sleep_tab()
    local third = H.sleep_tab()
    ft.update(ask, { ask = true })
    assert.equals(ft.record(third), numbers.find "2")
    assert.equals(ft.record(ask), numbers.find "a1")
    assert.equals(ft.record(ask), numbers.find "A1")
    assert.is_nil(numbers.find "9")
  end)

  it("numbers the Asks heading A", function()
    local heading = ft.new_group { label = "Asks", uid = "asks" }
    local after = H.sleep_tab()
    assert.equals("A", numbers.label(ft.record(heading)))
    assert.equals(ft.record(heading), numbers.find "a")
    assert.equals("1", numbers.label(ft.record(after)))
    assert.equals("1", numbers.all()[ft.record(after)])
  end)
end)
