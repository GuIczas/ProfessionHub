-- ProfessionHub: where a recipe is learned. Pure data, no UI.
-- Order (HANDOFF section 7): embedded ProfessionsForever data -> Profession Recipe Tracker Forever at runtime
-- (reputation only, nothing copied) -> the client's own source text.
-- NPC merge ported from ProfessionsForever Waypoints/WaypointRecord.lua (GPL-3.0).
local _, PH = ...

local Sources = {}
PH.Sources = Sources

local KIND_ORDER = { T = 1, V = 2, L = 3, Q = 4, D = 5, O = 6, R = 7, X = 8 }
Sources.KIND_ORDER = KIND_ORDER
Sources.KIND_LABEL = { T = "Trainer", V = "Vendor", L = "Vendor (limited)", Q = "Quest", D = "Drop", O = "Object",
    R = "Reputation", X = "Unknown" }

---------------------------------------------------------------------------
-- NPCs: player recordings (NpcData) win, classic-db (ClassicNpcs) fills the gaps. Done once at load.
---------------------------------------------------------------------------
do
    local classic, data = PH.ClassicNpcs, PH.NpcData
    for _, kind in ipairs({ "trainers", "vendors" }) do
        for id, entry in pairs(classic[kind] or {}) do
            local recorded = data[kind][id]
            if recorded then
                recorded.alliance = recorded.alliance or entry.alliance
                recorded.horde = recorded.horde or entry.horde
            else
                data[kind][id] = entry
            end
        end
    end
    PH.ClassicNpcs = nil                                  -- merged; free the memory
end

local function forSide(entry, faction)                    -- NPC/quest entry with alliance/horde flags
    if not (entry.alliance or entry.horde) then return true end
    return (faction == "Alliance" and entry.alliance) or (faction == "Horde" and entry.horde) or false
end

local function friendlyTo(sides, faction)                 -- "A", "H", "AH" or "" from DropCreatures
    if faction == "Alliance" then return sides:find("A", 1, true) ~= nil end
    if faction == "Horde" then return sides:find("H", 1, true) ~= nil end
    return false
end

local function zoneName(uiMap)
    local info = uiMap and C_Map.GetMapInfo(uiMap)
    return info and info.name
end

local function chanceOf(spellID, kind, id)
    local list = (PH.DropChances[spellID] or ""):match(kind .. "([%d:,]+)")
    if not list then return nil end
    for src, ch in list:gmatch("(%d+):(%d+)") do
        if tonumber(src) == id then return tonumber(ch) / 100 end   -- percent
    end
end

-- "name^sides^uiMap:x:y;...;d<instance>" -> name, sides, first spot or dungeon
local function parsePlace(str)
    local name, sides, spots = str:match("^([^^]*)%^([^^]*)%^?(.*)$")
    local place = {}
    for spot in (spots or ""):gmatch("[^;]+") do
        local m, x, y = spot:match("^(%d+):(%d+):(%d+)$")
        if m and not place.uiMap then place.uiMap, place.x, place.y = tonumber(m), tonumber(x) / 1000, tonumber(y) / 1000 end
        local d = spot:match("^d(%d+)$")
        if d and not place.dungeon then
            local dg = PH.Dungeons[tonumber(d)]
            place.dungeon, place.dungeonID = dg and dg.name, tonumber(d)
            if dg and dg.uiMap and not place.uiMap then
                place.uiMap, place.x, place.y, place.entrance = dg.uiMap, dg.x, dg.y, true   -- the dungeon's entrance
            end
        end
    end
    return name, sides or "", place
end

---------------------------------------------------------------------------
-- Profession Recipe Tracker Forever at runtime (setting useRepData): its ClientRecipes rows are
-- [recipeItemID] = { spellID, reqSkill, yellow, gray, factionID, standing }. Indexed by spell, nothing copied.
---------------------------------------------------------------------------
local prtfIndex
local function prtf(spellID)
    if not (PH.db and PH.db.settings.useRepData) then return end
    if prtfIndex == nil then
        prtfIndex = false
        local ok, client = pcall(function() return _G.CYFProfessions.Data.ClientRecipes end)
        if ok and type(client) == "table" then
            prtfIndex = {}
            for _, items in pairs(client) do
                if type(items) == "table" then
                    for _, e in pairs(items) do
                        if type(e) == "table" and type(e[1]) == "number" then prtfIndex[e[1]] = e end
                    end
                end
            end
        end
    end
    return prtfIndex and prtfIndex[spellID]
end

local function reputation(spellID)
    local e = prtf(spellID)
    if e and e[5] and e[5] > 0 then return { e[5], e[6] } end
end

local function factionName(id)
    if C_Reputation and C_Reputation.GetFactionDataByID then
        local d = C_Reputation.GetFactionDataByID(id)
        if d and d.name then return d.name end
    end
    local name = GetFactionInfoByID and (GetFactionInfoByID(id))
    return name or (PH.Rep and PH.Rep.KnownName(id)) or ("faction " .. id)
end

---------------------------------------------------------------------------
-- Public: Sources:For(spellID, faction) -> sorted list of
--   { kind, id, name, zone, uiMap, x, y, chance (percent), cost (copper), note,
--     factionID + standing (1-8, R rows), level (Q), instance + entrance (D/O inside a dungeon) }
---------------------------------------------------------------------------
local cache = {}

function Sources:For(spellID, faction)
    local key = spellID .. (faction or "")
    if cache[key] then return cache[key] end
    local out = {}
    local notSold = PH.RecipeNotSold[spellID] or ""
    local vendorQuest = PH.RecipeVendorQuest[spellID]

    for kind, ids in (PH.RecipeSources[spellID] or ""):gmatch("(%u)%l:([%d,]+)") do
        for v in ids:gmatch("%d+") do
            local id = tonumber(v)
            if kind == "T" or kind == "V" or kind == "L" then
                local npc = PH.NpcData[kind == "T" and "trainers" or "vendors"][id]
                if npc and forSide(npc, faction) and not notSold:find("," .. id .. ",", 1, true) then
                    local learn = kind == "T" and PH.RecipeTrainerLearn[spellID]
                    out[#out + 1] = { kind = kind, id = id, name = npc.npc, zone = npc.zone, uiMap = npc.uiMap,
                        x = npc.x, y = npc.y, cost = learn and learn[2],
                        note = vendorQuest and vendorQuest[id] and ("after quest: " .. vendorQuest[id]) }
                end
            elseif kind == "D" or kind == "O" then
                local raw = (kind == "D" and PH.DropCreatures or PH.DropObjects)[id]
                if raw then
                    local name, sides, place = parsePlace(raw)
                    if kind == "O" or not friendlyTo(sides, faction) then   -- can't farm your own side's NPCs
                        out[#out + 1] = { kind = kind, id = id, name = name,
                            zone = place.dungeon or zoneName(place.uiMap), uiMap = place.uiMap, x = place.x, y = place.y,
                            chance = chanceOf(spellID, kind, id), instance = place.dungeonID,
                            entrance = place.entrance }
                    end
                end
            elseif kind == "Q" then
                local q = PH.RecipeQuests[id]
                if q and forSide(q, faction) then
                    out[#out + 1] = { kind = "Q", id = id, name = q.quest, zone = q.zone, uiMap = q.uiMap, x = q.x, y = q.y,
                        level = q.level,
                        note = q.npc and ("from " .. q.npc .. (q.level and (", level " .. q.level) or "")) }
                end
            end
        end
    end

    local rep = reputation(spellID)
    if rep then
        local standing = _G["FACTION_STANDING_LABEL" .. rep[2]] or ("standing " .. rep[2])
        out[#out + 1] = { kind = "R", name = factionName(rep[1]), note = "requires " .. standing, factionID = rep[1],
            standing = rep[2] }
    end

    if #out == 0 then
        local ok, text = pcall(C_TradeSkillUI.GetRecipeSourceText, spellID)
        if ok and text and text ~= "" then out[1] = { kind = "X", name = text:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "") } end
    end

    table.sort(out, function(a, b)
        if KIND_ORDER[a.kind] ~= KIND_ORDER[b.kind] then return KIND_ORDER[a.kind] < KIND_ORDER[b.kind] end
        return (a.chance or 0) > (b.chance or 0)
    end)
    cache[key] = out
    return out
end

-- The skill a character needs before the recipe can be learned: trainer data, then the recipe item's
-- requirement, then PRTF; nil when nobody knows. Starter-level recipes have no entry and count as 1
-- only when their yellow level says they are low-level (below 50); otherwise "unknown" is safer than 1.
function Sources.LearnSkill(spellID)
    local t = PH.RecipeTrainerLearn[spellID]
    local s = (t and t[1]) or PH.RecipeMinSkill[spellID]
    if s then return s end
    local e = prtf(spellID)
    if e and type(e[2]) == "number" and e[2] > 0 then return e[2] end
    local yellow = PH.RecipeYellow[spellID]
    if not yellow or yellow < 50 then return 1 end
    return nil
end
