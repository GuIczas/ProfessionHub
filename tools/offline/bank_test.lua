-- Guild bank count checks, run by tools/offline/run.py through OFFLINE_EXTRA (PH is a global here):
--   OFFLINE_EXTRA=tools/offline/bank_test.lua python tools/offline/run.py <SavedVariables file> <skillLine>
-- A fake three-tab guild bank: the count may only be shared once every tab has arrived and all of them are viewable.
local passed, failed = 0, 0
local function check(name, ok)
    if ok then passed = passed + 1 print("PASS " .. name) else failed = failed + 1 print("FAIL " .. name) end
end

local timers = {}
C_Timer.After = function(delay, fn) timers[#timers + 1] = { delay = delay, fn = fn } end
local function runTimers()
    local due = timers
    timers = {}
    for _, t in ipairs(due) do t.fn() end
end
local function fire(event, ...)
    local frame = OFFLINE_EVENT_FRAMES and OFFLINE_EVENT_FRAMES[event]
    if frame then frame:GetScript("OnEvent")(frame, event, ...) end
end

-- Bank: tab 1 holds 7 of item 2318 at slot 1, tab 2 holds 5 more, tab 3 holds 9. Tabs "arrive" when loaded[tab].
local ITEM = 2318
local viewable = { true, true, true }
local loaded = { false, false, false }
local content = { 7, 5, 9 }
GetNumGuildBankTabs = function() return 3 end
GetGuildBankTabInfo = function(tab) return "Tab" .. tab, "icon", viewable[tab] end
QueryGuildBankTab = function() end
GetGuildBankItemLink = function(tab, slot)
    if slot == 1 and loaded[tab] then return "|cffffffff|Hitem:" .. ITEM .. "::|h[Item]|h|r" end
end
GetGuildBankItemInfo = function(tab) return "icon", content[tab] end

local shared = {}
local realSetStock = PH.Guild.SetStock
PH.Guild.SetStock = function(counts) shared[#shared + 1] = counts[ITEM] or 0 end
PH.me = PH.me or {}
PH.me.guild = PH.me.guild or "Test Guild"

-- 1. Every tab viewable, arriving one by one: nothing is shared before the last tab is in.
fire("GUILDBANKFRAME_OPENED")
runTimers()                                   -- the 6 s fallback: no tab has arrived, so nothing may be shared
check("no count shared before any tab has arrived", #shared == 0)
shared = {}
fire("GUILDBANKFRAME_CLOSED")

fire("GUILDBANKFRAME_OPENED")
loaded[1] = true fire("GUILDBANKBAGSLOTS_CHANGED")
loaded[2] = true fire("GUILDBANKBAGSLOTS_CHANGED")
check("no count scheduled while tabs are still missing", #timers == 1)   -- only the fallback
loaded[3] = true fire("GUILDBANKBAGSLOTS_CHANGED")
runTimers()
check("full count shared once every tab is in", shared[#shared] == 21)
fire("GUILDBANKFRAME_CLOSED")

-- 2. A rank that can't view tab 3: the count stays local, nothing is shared.
shared = {}
viewable[3] = false
fire("GUILDBANKFRAME_OPENED")
fire("GUILDBANKBAGSLOTS_CHANGED")
fire("GUILDBANKBAGSLOTS_CHANGED")
runTimers()
check("partial view is not shared", #shared == 0)
check("partial view still counted locally", PH.GuildBank.lastCounts and PH.GuildBank.lastCounts[ITEM] == 12)
fire("GUILDBANKFRAME_CLOSED")

-- 3. A tab that never sends an update: the 6 s fallback still counts.
shared = {}
viewable[3] = true
fire("GUILDBANKFRAME_OPENED")
fire("GUILDBANKBAGSLOTS_CHANGED")
runTimers()
check("fallback counts when an update never comes", shared[#shared] == 21)
fire("GUILDBANKFRAME_CLOSED")

PH.Guild.SetStock = realSetStock
print(("bank checks: %d passed, %d failed"):format(passed, failed))
if failed > 0 then error("bank checks failed") end
