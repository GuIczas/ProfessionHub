-- ProfessionHub: reputation requirements of recipes and vendors, shown next to the player's own standing.
-- Written for ProfessionHub after the approach Craft Exchange's author described in its integration notes
-- (decided 2026-12-15): standings are numbers 1-8 (5 Friendly ... 8 Exalted), labels come from the game
-- (FACTION_STANDING_LABELn, so any client language), and tooltips are read through the game's own format string.
-- Where a vendor's requirement comes from, best first:
--   1. seen at that vendor (MERCHANT_SHOW, saved in PH.db.vendorRep),
--   2. Craft Exchange's per-vendor data at runtime (PH.CX.Ways), when Craft Exchange is installed,
--   3. the recipe's own requirement: Profession Recipe Tracker Forever (an R row of Sources:For) or the recipe
--      item's tooltip.
local _, PH = ...

local Rep = {}
PH.Rep = Rep

function Rep.Label(standing)
    return standing and _G["FACTION_STANDING_LABEL" .. standing] or nil
end

-- "Honored" -> 6, in the client's language.
function Rep.FromLabel(label)
    if type(label) ~= "string" then return nil end
    label = label:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", ""):match("^%s*(.-)%s*$"):lower()
    for n = 1, 8 do
        local l = Rep.Label(n)
        if l and l:lower() == label then return n end
    end
end

-- Recipe factions the game won't name before the player has met them.
local KNOWN_FACTIONS = {
    [59] = "Thorium Brotherhood", [92] = "Gelkis Clan Centaur", [93] = "Magram Clan Centaur",
    [270] = "Zandalar Tribe", [529] = "Argent Dawn", [576] = "Timbermaw Hold", [609] = "Cenarion Circle",
    [2586] = "Azeroth Commerce Authority", [2587] = "Durotar Supply and Logistics",
}

-- A recipe faction's name even before the player has met it (English), or nil.
function Rep.KnownName(factionID) return factionID and KNOWN_FACTIONS[factionID] end

local FACTION_BY_NAME = {}
for id, n in pairs(KNOWN_FACTIONS) do FACTION_BY_NAME[n] = id end

-- The player's standing (1-8, nil if never met) and the faction's name; by id, else by name.
function Rep.Mine(factionID, name)
    factionID = factionID or (name and FACTION_BY_NAME[name])
    if factionID then
        if C_Reputation and C_Reputation.GetFactionDataByID then
            local ok, data = pcall(C_Reputation.GetFactionDataByID, factionID)
            if ok and type(data) == "table" and data.name then return data.reaction, data.name end
        end
        if GetFactionInfoByID then
            local ok, fname, _, standing = pcall(GetFactionInfoByID, factionID)
            if ok and fname then return standing, fname end
        end
    end
    if name and C_Reputation and C_Reputation.GetNumFactions and C_Reputation.GetFactionDataByIndex then
        local ok, count = pcall(C_Reputation.GetNumFactions)
        for i = 1, (ok and count or 0) do
            local got, data = pcall(C_Reputation.GetFactionDataByIndex, i)
            if got and type(data) == "table" and data.name == name then return data.reaction, data.name end
        end
    end
    if name and GetNumFactions and GetFactionInfo then
        local ok, count = pcall(GetNumFactions)
        for i = 1, (ok and count or 0) do
            local got, fname, _, standing = pcall(GetFactionInfo, i)
            if got and fname == name then return standing, fname end
        end
    end
    return nil, (factionID and KNOWN_FACTIONS[factionID]) or name
end

-- A requirement ready to show: { factionID, name, need, needLabel, mine, mineLabel, met }; nil without a faction.
function Rep.Requirement(factionID, need, name)
    local mine, fname = Rep.Mine(factionID, name)
    fname = fname or (factionID and KNOWN_FACTIONS[factionID]) or name
    if not fname then return nil end
    return { factionID = factionID, name = fname, need = need, needLabel = Rep.Label(need),
        mine = mine, mineLabel = Rep.Label(mine), met = mine ~= nil and need ~= nil and mine >= need }
end

-- "reputation with Timbermaw Hold: Friendly (you: Neutral)"; bare (after a "Reputation" label): no "reputation with".
function Rep.Text(rep, colored, bare)
    if not rep then return nil end
    local text = (bare and "" or "reputation with ") .. rep.name .. (rep.needLabel and (": " .. rep.needLabel) or "")
    text = text .. " (you: " .. (rep.mineLabel or "not met") .. ")"
    if colored then text = (rep.met and "|cff40d040" or "|cffff9933") .. text .. "|r" end
    return text
end

---------------------------------------------------------------------------
-- Reading "Requires <faction> - <standing>" from tooltip data (C_TooltipInfo), in any language
---------------------------------------------------------------------------
local reqPattern
local function requirementPattern()
    if reqPattern == nil then
        local fmt = _G.ITEM_REQ_REPUTATION
        if type(fmt) ~= "string" then return false end      -- not cached: the string may come later
        fmt = fmt:gsub("([%(%)%.%+%-%*%?%[%]%^%$])", "%%%1")
        reqPattern = "^" .. fmt:gsub("%%s", "(.+)"):gsub("%%d", "(%%d+)") .. "$"
    end
    return reqPattern
end

local function fromTooltip(getter, ...)
    local p = requirementPattern()
    if not (p and getter) then return nil end
    local ok, data = pcall(getter, ...)
    if not (ok and type(data) == "table") then return nil end
    for _, line in ipairs(data.lines or {}) do
        local text = line.leftText
        if type(text) == "string" then
            local fname, label = text:match(p)
            if fname then return fname, Rep.FromLabel(label) end
        end
    end
end

-- A recipe item's own requirement: faction name, standing.
function Rep.FromItem(itemID)
    return fromTooltip(C_TooltipInfo and C_TooltipInfo.GetItemByID, itemID)
end

function Rep.FromMerchant(index)
    return fromTooltip(C_TooltipInfo and C_TooltipInfo.GetMerchantItem, index)
end

---------------------------------------------------------------------------
-- Recording what vendors really ask: PH.db.vendorRep[npcID][recipeItemID] = { name, standing } or false (none)
---------------------------------------------------------------------------
local function npcID(unit)
    local guid = UnitGUID and UnitGUID(unit)
    local id = guid and select(6, strsplit("-", guid))
    return tonumber(id)
end

function Rep.RecordMerchant()
    local npc = npcID("npc")
    if not (npc and GetMerchantNumItems and GetMerchantItemID) then return 0 end
    local saved, count = PH.db.vendorRep, 0
    for i = 1, GetMerchantNumItems() do
        local item = GetMerchantItemID(i)
        if item and PH.RecipeItems[item] then
            local name, standing = Rep.FromMerchant(i)
            saved[npc] = saved[npc] or {}
            saved[npc][item] = name and { name, standing } or false
            count = count + 1
        end
    end
    return count
end

PH:On("MERCHANT_SHOW", function()
    PH:Debounce("rep-merchant", 0.5, function() PH:Safe(Rep.RecordMerchant) end)
end)

---------------------------------------------------------------------------
-- Requirements for the Missing window and the API
---------------------------------------------------------------------------
-- The recipe's own requirement (any vendor): PRTF's faction and standing, else the recipe item's tooltip.
function Rep.ForRecipe(spellID, sources)
    for _, s in ipairs(sources or {}) do
        if s.kind == "R" and s.factionID then return Rep.Requirement(s.factionID, s.standing, s.name) end
    end
    for _, way in ipairs(PH.CX.Ways(spellID) or {}) do
        local r = way.reputation
        if type(r) == "table" and (r.factionID or r.name) then return Rep.Requirement(r.factionID, r.standing, r.name) end
    end
    local item = PH.Missing.PatternItem(spellID)
    local name, standing = item and Rep.FromItem(item)
    if name then return Rep.Requirement(nil, standing, name) end
end

-- What vendor `npc` asks for `spellID`: false when that vendor was seen asking nothing; nil when unknown.
function Rep.ForVendor(spellID, npc, sources)
    local seen = npc and PH.db.vendorRep[npc]
    if seen then
        for item, spell in pairs(PH.RecipeItems) do
            if spell == spellID and seen[item] ~= nil then
                local e = seen[item]
                return e and Rep.Requirement(nil, e[2], e[1]) or false
            end
        end
    end
    for _, way in ipairs(PH.CX.Ways(spellID) or {}) do
        local r = way.npcID == npc and way.reputation
        if type(r) == "table" and (r.factionID or r.name) then return Rep.Requirement(r.factionID, r.standing, r.name) end
    end
    return Rep.ForRecipe(spellID, sources)
end
