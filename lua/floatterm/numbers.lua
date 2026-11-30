-- The numbers the tab bar, the finder and the 1-9 keys share: tabs are 1, 2, 3 in bar
-- order, and Asks (tabs Claude opened to ask you something) are A1, A2 on their own, so
-- an Ask coming and going never shifts the numbers of the tabs you work in. The Asks
-- heading is A, so typing `a` in the palette finds it.

local M = {}

-- Every tab's label, as { [record] = "3", "A1" or "A" for the Asks heading }, in one
-- pass over the tabs.
function M.all()
  local labels = {}
  local plain, asks = 0, 0
  for _, record in ipairs(require("floatterm").tabs()) do
    if record.ask == true then
      asks = asks + 1
      labels[record] = "A" .. asks
    elseif record.uid == "asks" then
      labels[record] = "A"
    else
      plain = plain + 1
      labels[record] = tostring(plain)
    end
  end
  return labels
end

-- The label for `record` ("23", "A2", or "A" for the Asks heading).
function M.label(record)
  return M.all()[record]
end

-- The tab with the label `text` ("23", "a2", "A2", or "a" for the Asks heading), or nil.
function M.find(text)
  local wanted = tostring(text):upper()
  for record, label in pairs(M.all()) do
    if label == wanted then
      return record
    end
  end
end

return M
