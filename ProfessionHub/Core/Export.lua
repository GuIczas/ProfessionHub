-- ProfessionHub: names for the Discord companion (companion/professionhub_discord.py, decided 2026-12-14).
-- The companion reads ProfessionHubDB from SavedVariables but can't ask the game for names, so before the game
-- writes the file (/reload, logout, exit) every recipe the guild knows or requests and every bank-need item gets its
-- name stored: db.names[spellID], db.itemNames[itemID]. Names already stored are kept when the game has none yet.
local _, PH = ...

local function spellName(id)
    local n = C_Spell and C_Spell.GetSpellName and C_Spell.GetSpellName(id)
    if not n and C_Spell and C_Spell.GetSpellInfo then
        local info = C_Spell.GetSpellInfo(id)
        n = info and info.name
    end
    return n
end

local function itemName(id)
    local get = (C_Item and C_Item.GetItemInfo) or GetItemInfo
    return get and (get(id)) or nil
end

local function storeNames()
    local db = PH.db
    if not db then return end
    db.names = db.names or {}
    db.itemNames = db.itemNames or {}
    local recipes = {}
    local function addList(c)
        for _, str in pairs(c.known or {}) do
            for _, id in ipairs(PH.Codec.DecodeList(str)) do recipes[id] = true end
        end
    end
    for _, c in pairs(db.chars) do addList(c) end
    for _, g in pairs(db.guilds) do
        for _, m in pairs(g.members or {}) do addList(m) end
        for _, doc in pairs(g.requests or {}) do
            for _, e in pairs(doc.list or {}) do recipes[e.recipe] = true end
        end
        for id in pairs(g.bank and g.bank.needs or {}) do
            db.itemNames[id] = itemName(id) or db.itemNames[id]
        end
    end
    for id in pairs(recipes) do db.names[id] = spellName(id) or db.names[id] end
end

PH:On("PLAYER_LOGOUT", function() pcall(storeNames) end)   -- also runs on /reload, before the file is written
PH.ExportNames = storeNames
