-- ProfessionHub: the recipes a character has not learned, as plain rows. No UI here (see UI/MissingWindow.lua),
-- so the same rows can feed the window, tooltips, the guild view and the Discord export.
local _, PH = ...

local Missing = {}
PH.Missing = Missing

-- Gathering skills whose "recipes" in the data are only rank spells: no missing-recipe list for them.
local NO_RECIPES = { [182] = true, [356] = true, [393] = true }   -- Herbalism, Fishing, Skinning

function Missing.HasRecipes(line)
    return PH.RecipeLines[line] ~= nil and not NO_RECIPES[line]
end

local nameCache = {}
function Missing.RecipeName(id)
    local n = nameCache[id]
    if n then return n end
    n = C_Spell.GetSpellName and C_Spell.GetSpellName(id)
    if not n then
        local info = C_Spell.GetSpellInfo(id)
        n = info and info.name
    end
    if n then nameCache[id] = n return n end
    if C_Spell.RequestLoadSpellData then C_Spell.RequestLoadSpellData(id) end
    return "Recipe " .. id                                -- not cached yet; the next refresh has the name
end

local function knownSet(c, line)
    local set = {}
    for _, id in ipairs(PH.Codec.DecodeList(c.known and c.known[line])) do set[id] = true end
    return set
end

-- How useful a recipe is at `rank`, also its color in the UI:
--   orange/yellow/green - learnable now and gives skill-ups (orange surest)
--   red     - not learnable yet (skill too low)
--   unknown - nobody knows the learn skill
--   gray    - learnable but trivial: no more skill-ups
-- Green starts halfway between yellow and gray (ceil((yellow+gray)/2)), as ProfessionsForever computes it.
function Missing.Difficulty(skill, yellow, gray, rank)
    if skill == nil then return "unknown" end
    if skill > rank then return "red" end
    if not (yellow and gray) then return "yellow" end
    if rank < yellow then return "orange" end
    if rank < math.ceil((yellow + gray) / 2) then return "yellow" end
    if rank < gray then return "green" end
    return "gray"
end

-- Sort groups (decided 2026-12-13, option B: nothing hidden, most useful first).
local GROUP = { orange = 1, yellow = 1, green = 1, red = 2, unknown = 3, gray = 4 }
local RANK_IN_GROUP = { orange = 1, yellow = 2, green = 3 }

-- Source filters (one at a time, decided 2026-12-13): which source kinds each filter keeps.
Missing.FILTERS = {
    { key = "all",     label = "All" },
    { key = "trainer", label = "Trainer", kinds = { T = true } },
    { key = "vendor",  label = "Vendor",  kinds = { V = true, L = true } },
    { key = "drop",    label = "Drop",    kinds = { D = true, O = true } },
    { key = "quest",   label = "Quest",   kinds = { Q = true } },
    { key = "other",   label = "Other",   kinds = { R = true, X = true } },
}
local FILTER_KINDS = {}
for _, flt in ipairs(Missing.FILTERS) do FILTER_KINDS[flt.key] = flt.kinds end

-- The first source of the filter's kinds (sources are already sorted best first), or nil.
local function bestOf(sources, kinds)
    if not kinds then return sources[1] end
    for _, s in ipairs(sources) do
        if kinds[s.kind] then return s end
    end
end

-- Recipe items (patterns, plans...) that teach a spell: the reverse of PH.RecipeItems, built once.
local patternOf
function Missing.PatternItem(spellID)
    if not patternOf then
        patternOf = {}
        for item, spell in pairs(PH.RecipeItems) do
            if not patternOf[spell] or item < patternOf[spell] then patternOf[spell] = item end
        end
    end
    return patternOf[spellID]
end

-- The item a recipe makes, or nil for enchants and the like.
function Missing.CraftedItem(spellID)
    return PH.RecipeOutputs[spellID]
end

-- Rows for character record `c` (PH.db.chars[guid]) and skill line `line`:
--   { id, name, skill, yellow, gray, kind, best, sources, needSpec, learnable, difficulty }
-- `best` is the first source matching the filter, so the shown source, zone and waypoint follow the filter.
-- opts: search (lowercase text), learnableOnly (skill <= the character's rank), showOtherSpecs,
--       filter (a Missing.FILTERS key; "all" or nil keeps everything)
function Missing:List(c, line, opts)
    opts = opts or {}
    local known = knownSet(c, line)
    local prof = c.profs and c.profs[line]
    local rank = prof and prof.rank or 0
    local mySide = (c.faction == "Alliance" and "A") or (c.faction == "Horde" and "H")
    local kinds = FILTER_KINDS[opts.filter or "all"]
    local rows = {}

    for v in (PH.RecipeLines[line] or ""):gmatch("%d+") do
        local id = tonumber(v)
        local side = PH.RecipeFaction[id]
        if not known[id] and not PH.RecipeStarter[id] and (not side or side == mySide) then
            local needSpec = PH.RecipeSpecialization[id]
            if not needSpec or opts.showOtherSpecs or (prof and prof.spec == needSpec) then
                local name = Missing.RecipeName(id)
                local skill = PH.Sources.LearnSkill(id)   -- nil: unknown
                local learnable = skill ~= nil and skill <= rank
                if (not opts.search or name:lower():find(opts.search, 1, true))
                    and (not opts.learnableOnly or learnable) then
                    local sources = PH.Sources:For(id, c.faction)
                    if #sources == 0 then             -- nothing known but the recipe's reputation: show that
                        local need = PH.Rep and PH.Rep.ForRecipe(id, sources)
                        if need then sources = { { kind = "R", name = need.name, factionID = need.factionID,
                            standing = need.need } } end
                    end
                    local best = bestOf(sources, kinds)
                    local yellow, gray = PH.RecipeYellow[id], PH.RecipeGray[id]
                    local difficulty = Missing.Difficulty(skill, yellow, gray, rank)
                    if best or not kinds then rows[#rows + 1] = {
                        id = id, name = name, skill = skill, difficulty = difficulty,
                        sortSkill = skill or yellow or 999,
                        yellow = yellow, gray = gray,
                        sources = sources, best = best, kind = best and best.kind or "X",
                        needSpec = needSpec and prof and prof.spec ~= needSpec and needSpec or nil,
                        learnable = learnable,
                    } end
                end
            end
        end
    end

    -- Useful now (orange, yellow, green) -> not yet learnable (soonest first) -> unknown -> trivial (highest first,
    -- the closest to still being useful).
    table.sort(rows, function(a, b)
        local ga, gb = GROUP[a.difficulty], GROUP[b.difficulty]
        if ga ~= gb then return ga < gb end
        if ga == 1 then
            local ra, rb = RANK_IN_GROUP[a.difficulty], RANK_IN_GROUP[b.difficulty]
            if ra ~= rb then return ra < rb end
        end
        if a.sortSkill ~= b.sortSkill then
            if ga == 4 then return a.sortSkill > b.sortSkill end
            return a.sortSkill < b.sortSkill
        end
        return a.name < b.name
    end)
    return rows
end

-- Zone view (decided 2026-12-13: headings, each recipe once, under its best source's zone).
-- Returns a display list: { header = true, zone, count } entries, each followed by its rows in their
-- existing (usefulness) order. The zone you are in comes first, then A-Z, then recipes with no known place.
local NO_PLACE = "No known location"

function Missing.GroupByZone(rows)
    local here = GetZoneText and GetZoneText() or nil
    local byZone, zones = {}, {}
    for _, r in ipairs(rows) do
        local z = (r.best and r.best.zone) or NO_PLACE
        if not byZone[z] then byZone[z] = {} zones[#zones + 1] = z end
        table.insert(byZone[z], r)
    end
    table.sort(zones, function(a, b)
        if a == b then return false end
        if a == here or b == here then return a == here end
        if a == NO_PLACE or b == NO_PLACE then return b == NO_PLACE end
        return a < b
    end)
    local out = {}
    for _, z in ipairs(zones) do
        out[#out + 1] = { header = true, zone = z, count = #byZone[z], here = (z == here) }
        for _, r in ipairs(byZone[z]) do out[#out + 1] = r end
    end
    return out
end

-- One short line for a source: "Adele Fielder, Elwynn Forest", "Murloc Forager 1.5%, Westfall".
function Missing.SourceText(s)
    if not s then return "unknown source" end
    local t = s.name or "?"
    if s.chance then t = ("%s %.1f%%"):format(t, s.chance) end
    if s.zone then t = t .. ", " .. s.zone end
    if s.note then t = t .. " (" .. s.note .. ")" end
    return t
end
