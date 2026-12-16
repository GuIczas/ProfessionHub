-- ProfessionHub: the public API other addons may call (Craft Exchange does, decided 2026-12-15).
-- Rules: every function returns copies (callers may change what they get), never errors on bad input, and
-- `version` only goes up when something changes that breaks callers. Call it from PLAYER_LOGIN or later.
local _, PH = ...

local API = { version = 1 }
_G.ProfessionHubAPI = API

local function copy(t)
    local out = {}
    for k, v in pairs(t) do out[k] = type(v) == "table" and copy(v) or v end
    return out
end

local function mine()
    local guid = UnitGUID("player")
    return guid, PH.db and PH.db.chars[guid]
end

-- Where a recipe is learned, for `faction` ("Alliance"/"Horde", default the player's): Sources:For's rows.
--   { kind = "T"|"V"|"L"|"D"|"O"|"Q"|"R"|"X", id, name, zone, uiMap, x, y, chance, cost, note,
--     factionID, standing (R), level (Q), instance, entrance (D/O inside a dungeon) }
function API.GetRecipeSources(spellID, faction)
    if type(spellID) ~= "number" then return {} end
    faction = faction or UnitFactionGroup("player")
    local ok, rows = pcall(PH.Sources.For, PH.Sources, spellID, faction)
    if not ok or type(rows) ~= "table" then return {} end
    local out = {}
    for i, row in ipairs(rows) do out[i] = copy(row) end
    return out
end

-- Vendors that are listed for a recipe but were checked not to sell it: { [npcID] = true }.
function API.GetNotSold(spellID)
    local out = {}
    for id in (PH.RecipeNotSold[spellID] or ""):gmatch("%d+") do out[tonumber(id)] = true end
    return out
end

-- Opens the professions window docked to the right of opts.anchor (default the game's profession window).
-- opts: skillLine, tab ("missing" | "route" | "known"), anchor (frame), toggle (close when already docked there),
--       recipeID (highlight that recipe when the tab lists it)
function API.OpenWindow(opts)
    if type(opts) ~= "table" then opts = {} end
    return PH:Safe(function() PH.MissingUI:OpenDocked(opts) end)
end

function API.CloseWindow()
    local f = PH.MissingUI.Frame()
    if f and f:IsShown() then f:Hide() end
end

function API.IsWindowShown()
    return PH.MissingUI:IsShown()
end

-- The logged-in character's leveling route: { { recipe, crafts, from, to, part = true|nil }, ... }, nil when none.
function API.GetRoute(skillLine, goal)
    local guid, c = mine()
    local ok, steps = pcall(function()
        local who = PH.Route.Subject(guid, c, skillLine)
        if not who then return nil end
        local route = PH.Route:For(who, goal or PH.MissingUI.cfg().goal or "cheapest")
        local out = {}
        for _, s in ipairs(route.steps) do
            if (s.kind == "craft" or s.kind == "part") and s.recipeID then
                out[#out + 1] = { recipe = s.recipeID, crafts = s.crafts, from = s.from, to = s.to,
                    part = s.kind == "part" or nil }
            end
        end
        return out
    end)
    return ok and steps or nil
end

-- The logged-in character's missing recipes: { { recipe, name, skill, kind, learnable }, ... }.
function API.GetMissing(skillLine)
    local _, c = mine()
    if not (c and c.profs and c.profs[skillLine]) then return nil end
    local ok, rows = pcall(PH.Missing.List, PH.Missing, c, skillLine, {})
    if not ok then return nil end
    local out = {}
    for _, r in ipairs(rows) do
        out[#out + 1] = { recipe = r.id, name = r.name, skill = r.skill, kind = r.kind, learnable = r.learnable }
    end
    return out
end
