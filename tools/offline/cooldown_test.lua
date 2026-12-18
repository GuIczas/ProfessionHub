-- Cooldowns tab checks, run by tools/offline/run.py through OFFLINE_EXTRA (PH is a global here):
--   OFFLINE_EXTRA=tools/offline/cooldown_test.lua python tools/offline/run.py <SavedVariables file> <skillLine>
local passed, failed = 0, 0
local function check(name, ok)
    if ok then passed = passed + 1 print("PASS " .. name) else failed = failed + 1 print("FAIL " .. name) end
end
local now = 1800000000
GetServerTime = function() return now end
local UI = PH.GuildUI
local gkey = "Test Guild-Realm"
PH.me = PH.me or {}
PH.me.guild = gkey
PH.db.guilds[gkey] = { members = {
    ["Player-1-A"] = { name = "Alchy", cooldowns = { [17187] = now + 5 * 3600, [17559] = now + 5 * 3600 } },
    ["Player-1-B"] = { name = "Brewer", cooldowns = { [17187] = 0 } },
    ["Player-1-C"] = { name = "Weaver", cooldowns = { [18560] = now + 2 * 86400 + 3 * 3600 } },
    ["Player-1-D"] = { name = "Nobody", cooldowns = {} },
} }
check("Cooldowns tab opens without error", pcall(UI.Show, UI, 3))
local rows = UI.__cooldownRows()
local headers, byName = {}, {}
for _, r in ipairs(rows) do
    if r.header then headers[#headers + 1] = r elseif r.cd then byName[r.name] = r end
end
check("transmutes share one group, Mooncloth its own", #headers == 2 and headers[2].text == "Transmutes")
check("a character with two transmutes is listed once", (function()
    local n = 0
    for _, r in ipairs(rows) do if r.name == "Alchy" then n = n + 1 end end
    return n == 1
end)())
check("Alchy's row lists both transmutes", byName.Alchy and #byName.Alchy.spells == 2)
local order = {}
for _, r in ipairs(rows) do if r.cd and r.name ~= "Weaver" then order[#order + 1] = r.name end end
check("ready first, then soonest", order[1] == "Brewer" and order[2] == "Alchy")
check("header counts ready ones", headers[2].readyCount == 1 and headers[2].count == 2)
check("no row for a character without cooldowns", byName.Nobody == nil)
local T = UI.__cooldownText
check("times read well", T(0, now):find("ready") and T(now + 5 * 3600, now):find("in 5h 0m")
    and T(now + 2 * 86400 + 3 * 3600, now):find("in 2d 3h") and T(now + 30, now):find("in 1m"))
print(("cooldown checks: %d passed, %d failed"):format(passed, failed))
if failed > 0 then error("cooldown checks failed") end
