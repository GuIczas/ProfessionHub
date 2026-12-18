-- Nearest-source waypoint checks, run by tools/offline/run.py through OFFLINE_EXTRA (PH is a global here).
local passed, failed = 0, 0
local function check(name, ok)
    if ok then passed = passed + 1 print("PASS " .. name) else failed = failed + 1 print("FAIL " .. name) end
end
-- A flat fake world: map 1 and 2 on continent 1 (map 2 shifted by 100), map 3 on continent 2.
local OFFSET = { [1] = { 1, 0 }, [2] = { 1, 100 }, [3] = { 2, 0 } }
CreateVector2D = function(x, y) return { x = x, y = y } end
local player = { map = 1, x = 0.5, y = 0.5 }
C_Map.GetBestMapForUnit = function() return player.map end
C_Map.GetPlayerMapPosition = function() return { x = player.x, y = player.y } end
C_Map.GetWorldPosFromMapPos = function(map, v)
    local o = OFFSET[map]
    if not o then return nil end
    return o[1], { x = v.x * 10 + o[2], y = v.y * 10 }
end
local pick = PH.MissingUI._placedSource
local far = { kind = "V", name = "Far vendor", uiMap = 2, x = 0.5, y = 0.5 }
local near = { kind = "V", name = "Near vendor", uiMap = 1, x = 0.6, y = 0.5 }
local other = { kind = "V", name = "Other continent", uiMap = 3, x = 0.5, y = 0.5 }
local drop = { kind = "D", name = "Closest drop", uiMap = 1, x = 0.5, y = 0.5 }
local row = { sources = { far, other, drop, near }, best = far }
check("nearest of the best kind is chosen", pick(row) == near)
row.best = drop
check("the filter's kind wins over a closer other kind", pick(row) == drop)
player.map = 3
row.best = far
check("on another continent: the vendor there", pick(row) == other)
row.sources = { far, near }
check("none on this continent: the best source", pick(row) == far)
C_Map.GetWorldPosFromMapPos = nil
player.map = 1
check("client without world positions: the best source", pick(row) == far)
print(("nearest checks: %d passed, %d failed"):format(passed, failed))
if failed > 0 then error("nearest checks failed") end
