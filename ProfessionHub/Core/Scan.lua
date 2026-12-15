-- ProfessionHub: reads the logged-in character's professions, known recipes and cooldowns into PH.me.
-- Two sources (decided 2026-12-13: use both):
--   login  - IsPlayerSpell over every recipe in Data/Recipes.lua plus every ID stored earlier. Needs no window,
--            so alts are complete from their first login. Ported from ProfessionsForever Core/KnownRecipes.lua.
--   window - C_TradeSkillUI when your own profession window opens: exact, and also finds Forever-only recipes
--            our data lacks. Ported from Guild Forge scanModernTradeSkill.
-- IDs found by the window are kept and re-checked by the login scan, so they are not lost on the next login.
local _, PH = ...

local Scan = {}
PH.Scan = Scan

local Codec = PH.Codec
local T = C_TradeSkillUI
local issecret = issecretvalue or function() return false end

local PRIMARY = { 164, 165, 171, 182, 186, 197, 202, 333, 393, 755, 773 }
local SECONDARY = { 129, 185, 356 }                       -- First Aid, Cooking, Fishing

---------------------------------------------------------------------------
-- Change tracking: rev goes up only when something really changed
---------------------------------------------------------------------------
local dirty = false

local function setKnown(c, line, ids)
    local str = #ids > 0 and Codec.EncodeList(ids) or nil
    if c.known[line] ~= str then
        c.known[line] = str
        c.hash[line] = str and Codec.Hash(str) or nil
        dirty = true
    end
end

local function commit(reason)
    if not dirty then return end
    dirty = false
    local c = PH.me
    -- rev is the server time of the change (decided 2026-12-14), so a faked rev can't lie far in the future.
    c.rev = math.max((c.rev or 0) + 1, GetServerTime())
    c.updated = GetServerTime()
    PH:Fire("CHAR_UPDATED", c, reason)
end

---------------------------------------------------------------------------
-- Professions (rank, cap, specialization)
---------------------------------------------------------------------------
local function specialization(line)
    local known
    for _, id in ipairs(PH.Specializations[line] or {}) do
        if IsPlayerSpell(id) then known = id end           -- last one wins: Master Swordsmith after Weaponsmith
    end
    return known
end

local function readProfessions()
    local profs = {}
    local indices = { GetProfessions() }
    for i = 1, 7 do                                      -- up to 7 slots, with gaps (nil)
        local idx = indices[i]
        if idx then
            local _, _, rank, maxRank, _, _, line = GetProfessionInfo(idx)
            if line then profs[line] = { rank = rank, max = maxRank, slot = i } end
        end
    end
    -- Forever's GetProfessions() can leave a learned profession out; ask per skill line as a fallback.
    for _, list in ipairs({ PRIMARY, SECONDARY }) do
        for _, line in ipairs(list) do
            if not profs[line] then
                local ok, info = pcall(T.GetProfessionInfoBySkillLineID, line)
                if ok and info and (info.skillLevel or 0) > 0 then
                    profs[line] = { rank = info.skillLevel, max = info.maxSkillLevel }
                end
            end
        end
    end
    for line, p in pairs(profs) do p.spec = specialization(line) end
    return profs
end

local function sameProf(a, b)
    return a and b and a.rank == b.rank and a.max == b.max and a.spec == b.spec
end

function Scan:Professions()
    local c = PH.me
    if not c then return end
    local profs = readProfessions()
    for line, p in pairs(profs) do
        if not sameProf(c.profs[line], p) then c.profs[line] = p; dirty = true end
        c.profs[line].slot = p.slot                        -- display order only: not synced, no new rev
    end
    for line in pairs(c.profs) do
        if not profs[line] then c.profs[line] = nil; dirty = true end   -- profession unlearned
    end
end

---------------------------------------------------------------------------
-- Known recipes
---------------------------------------------------------------------------
function Scan:KnownFromSpells()
    local c = PH.me
    if not c then return end
    local lines = {}
    for line in pairs(PH.RecipeLines) do lines[line] = true end
    for line in pairs(c.known) do lines[line] = true end
    for line in pairs(lines) do
        local seen, ids = {}, {}
        local function check(id)
            if not seen[id] then
                seen[id] = true
                if IsPlayerSpell(id) then ids[#ids + 1] = id end
            end
        end
        for id in (PH.RecipeLines[line] or ""):gmatch("%d+") do check(tonumber(id)) end
        for _, id in ipairs(Codec.DecodeList(c.known[line])) do check(id) end   -- window-found extras
        setKnown(c, line, ids)
    end
end

-- Your own profession window is open with its recipes loaded: returns its skill line, or nil.
local function openOwnProfession()
    if not (T.IsTradeSkillReady and T.IsTradeSkillReady()) then return end
    if T.IsTradeSkillLinked and T.IsTradeSkillLinked() then return end
    if T.IsTradeSkillGuild and T.IsTradeSkillGuild() then return end
    local base = T.GetBaseProfessionInfo()
    return base and base.professionID, base
end

---------------------------------------------------------------------------
-- Cooldowns: c.cooldowns[spellID] = readyAt (server time), 0 when ready
---------------------------------------------------------------------------
-- GetTime() wraps after 2^32 ms of computer uptime; a cooldown started before a restart then reads 49.7 days too
-- long (seen by ProfessionsForever). No real cooldown is near half that, so such a reading is unwrapped.
local WRAP = 2 ^ 32 / 1000

local function plausible(id, left)
    if left > WRAP / 2 then left = left - WRAP end
    local d = PH.CooldownData[id]
    if d and left > d[1] then return nil end
    return left
end

-- Seconds left, 0 when ready, nil when the game won't tell right now (secret values, implausible reading).
-- openLine: the skill line of your profession window that is open, if any. The recipe API only knows that one.
local function remaining(id, openLine)
    if openLine and PH.CooldownData[id][2] == openLine then
        local ok, cd, _, charges = pcall(T.GetRecipeCooldown, id)
        if ok and (issecret(cd) or issecret(charges)) then return nil end
        if ok then
            if not cd or (charges or 0) > 0 then return 0 end
            return plausible(id, cd)
        end
    end
    local info = C_Spell.GetSpellCooldown(id)
    if not info or issecret(info.duration) or issecret(info.startTime) then return nil end
    if (info.duration or 0) <= 60 then return 0 end       -- ignores the global cooldown
    return plausible(id, info.startTime + info.duration - GetTime())
end

function Scan:Cooldowns(openLine)
    local c = PH.me
    if not c then return end
    local now = GetServerTime()
    for id in pairs(PH.CooldownData) do
        if IsPlayerSpell(id) then
            local left = remaining(id, openLine)
            if left then
                local readyAt = left > 0 and (now + math.ceil(left)) or 0
                local old = c.cooldowns[id]
                -- Readings jitter by a second or two; only a real change counts as an update.
                if old == nil or math.abs(old - readyAt) > 5 then c.cooldowns[id] = readyAt; dirty = true end
            end
        elseif c.cooldowns[id] then
            c.cooldowns[id] = nil; dirty = true
        end
    end
end

---------------------------------------------------------------------------
-- Window scan
---------------------------------------------------------------------------
function Scan:Window()
    local c = PH.me
    local line, base = openOwnProfession()
    if not (c and line) then return end
    local ids = {}
    for _, id in ipairs(T.GetAllRecipeIDs() or {}) do
        local info = T.GetRecipeInfo(id)
        if info and info.learned then ids[#ids + 1] = id end
    end
    if #ids == 0 then return end                         -- list not loaded yet; a later retry will get it
    setKnown(c, line, ids)
    local p = c.profs[line]
    if p and base.skillLevel and (p.rank ~= base.skillLevel or p.max ~= base.maxSkillLevel) then
        p.rank, p.max = base.skillLevel, base.maxSkillLevel
        dirty = true
    end
    self:Cooldowns(line)
    commit("window")
end

function Scan:Full(reason)
    self:Professions()
    self:KnownFromSpells()
    self:Cooldowns(nil)
    commit(reason or "login")
end

---------------------------------------------------------------------------
-- Events
---------------------------------------------------------------------------
PH:On("PLAYER_LOGIN", function()
    PH:After(2, function() Scan:Full("login") end)   -- after DB:InitCharacter, with spells settled
end)

PH:On("SKILL_LINES_CHANGED", function()                  -- also fires on every skill-up
    PH:Debounce("scan-profs", 1, function() Scan:Professions(); commit("skill") end)
end)

PH:On("NEW_RECIPE_LEARNED", function()
    PH:Debounce("scan-known", 1, function() Scan:KnownFromSpells(); commit("learned") end)
end)

-- Forever's window opens before its recipe list loads: scan soon, then retry (as Guild Forge does).
local function windowSoon() PH:Debounce("scan-window", 0.3, function() Scan:Window() end) end
PH:On("TRADE_SKILL_SHOW", function()
    windowSoon()
    PH:After(2, function() Scan:Window() end)
    PH:After(5, function() Scan:Window() end)
end)
PH:On("TRADE_SKILL_LIST_UPDATE", windowSoon)
PH:On("TRADE_SKILL_DATA_SOURCE_CHANGED", windowSoon)

-- Crafting a cooldown recipe: the cooldown is set a moment after the cast succeeds.
PH:On("UNIT_SPELLCAST_SUCCEEDED", function(_, unit, _, spellID)
    if unit ~= "player" or issecret(spellID) or not PH.CooldownData[spellID] then return end
    PH:After(1, function()
        Scan:Cooldowns((openOwnProfession()))
        commit("cooldown")
    end)
end)
