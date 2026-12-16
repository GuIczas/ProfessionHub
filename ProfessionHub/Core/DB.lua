-- ProfessionHub: SavedVariables, defaults and schema migrations.
-- Rule: never wipe saved data on upgrade. Each schema bump gets one migration step.
local _, PH = ...

local DB = {}
PH.DB = DB

DB.SCHEMA = 6

local DEFAULT_SETTINGS = {
    syncOnLogin  = true,
    syncInterval = 1800,                                  -- seconds between guild digests (0 = off; /ph interval)
    tooltips     = true,
    priceOrder   = { "goldwright", "auctionator", "vendor" },
    useRepData   = true,                                  -- read PRTF at runtime when installed
    ownedFree    = true,                                  -- route: materials in bags/bank cost nothing
    guildAutoOpen = true,                                 -- open the Guild window with the guild bank
    craftExchange = true,                                 -- link with Craft Exchange when it is installed (/ph cx)
}

-- Fill keys that are missing in dst from src (recursively); never overwrite user values.
local function applyDefaults(dst, src)
    for k, v in pairs(src) do
        if dst[k] == nil then
            if type(v) == "table" then
                dst[k] = {}
                applyDefaults(dst[k], v)
            else
                dst[k] = v
            end
        elseif type(v) == "table" and type(dst[k]) == "table" and #v == 0 then
            applyDefaults(dst[k], v)                      -- merge maps, leave lists alone
        end
    end
end

-- migrations[n] upgrades a database from schema n-1 to schema n.
-- A fresh database (schema nil) is treated as schema 0, so it runs every step.
DB.migrations = {
    [1] = function(db)
        db.chars    = db.chars or {}      -- my characters, key = player GUID
        db.guilds   = db.guilds or {}     -- guildKey -> { members, requests, news }
        db.names    = db.names or {}      -- spellID -> recipe name, for the Discord bot
        db.settings = db.settings or {}
    end,

    -- v0.1.0 built guild keys as "Name-" when the realm name was empty (seen on Forever 2026-12-13).
    -- Merge each "Name-" into "Name": entries already under the right key win. Safe to run twice.
    [2] = function(db)
        local broken = {}                                 -- collect first: adding keys during pairs() is undefined
        for key in pairs(db.guilds) do
            if key:match("^(.-)%-$") then broken[#broken + 1] = key end
        end
        for _, key in ipairs(broken) do
            local g, fixed = db.guilds[key], key:match("^(.-)%-$")
            if fixed ~= "" then
                local target = db.guilds[fixed] or {}
                db.guilds[fixed] = target
                for _, part in ipairs({ "members", "requests", "news" }) do
                    target[part] = target[part] or {}
                    for k, v in pairs(g[part] or {}) do
                        if target[part][k] == nil then target[part][k] = v end
                    end
                end
                db.guilds[key] = nil
            end
        end
        for _, c in pairs(db.chars) do
            if type(c.guild) == "string" then c.guild = c.guild:match("^(.-)%-$") or c.guild end
        end
    end,

    -- Leveling route (2026-12-14): per character GUID, kept plans, skipped recipes and the recipe in hand.
    [3] = function(db)
        db.route = db.route or {}
        db.route.plans   = db.route.plans or {}       -- guid -> skillLine -> { goal, from, time, steps }
        db.route.skipped = db.route.skipped or {}     -- guid -> { [recipeID] = true }
        db.route.current = db.route.current or {}     -- guid -> skillLine -> recipeID
    end,

    -- Sync hardening (2026-12-14): rev turns from a counter into the time of the change. My characters jump to
    -- their last change time; a guildmate's rev that lies in the future can only be a fake, so it is reset and
    -- the next real record replaces it. Safe to run twice.
    [4] = function(db)
        local now = (GetServerTime and GetServerTime()) or time()
        for _, c in pairs(db.chars) do c.rev = math.max(c.rev or 0, c.updated or 0) end
        for _, g in pairs(db.guilds) do
            for _, m in pairs(g.members or {}) do
                if (m.rev or 0) > now + 300 then m.rev = 0 end
            end
        end
    end,

    -- Periodic sync every 30 min instead of 10 (2026-12-14). 600 was the old default and could not be changed
    -- yet, so it is moved to the new default; any other value is the user's choice and stays.
    [5] = function(db)
        if db.settings and db.settings.syncInterval == 600 then db.settings.syncInterval = 1800 end
    end,

    -- Reputation (2026-12-15): what each vendor was seen asking, npcID -> recipeItemID -> { faction, standing } or false.
    [6] = function(db)
        db.vendorRep = db.vendorRep or {}
    end,
}

-- Bring db up to DB.SCHEMA by running the missing steps in order.
-- Returns true when the database may be used; false plus a reason when it must not be saved.
-- Migrations must be idempotent: a step that failed halfway runs again at the next login.
function DB:RunMigrations(db)
    local from = db.schema or 0
    if from > self.SCHEMA then
        return false, ("saved data is from a newer version (schema %d, this addon knows %d). Please update ProfessionHub."):format(from, self.SCHEMA)
    end
    for n = from + 1, self.SCHEMA do
        local ok, err = pcall(self.migrations[n], db)
        if not ok then
            geterrorhandler()(err)
            return false, ("upgrading saved data to schema %d failed; it will retry at next login."):format(n)
        end
        db.schema = n                                     -- bump per step, so a crash repeats only unfinished steps
    end
    return true
end

function DB:Init()
    ProfessionHubDB = ProfessionHubDB or {}
    ProfessionHubCharDB = ProfessionHubCharDB or {}
    local db = ProfessionHubDB

    local ok, why = self:RunMigrations(db)
    if not ok then
        -- Read-only: work on a copy, so the saved global goes back to disk unchanged at logout.
        PH.disabled = true
        db = CopyTable(db)
        db.chars, db.guilds, db.names = db.chars or {}, db.guilds or {}, db.names or {}
        PH:Print("read-only mode: " .. why)
    end
    db.settings = db.settings or {}
    applyDefaults(db.settings, DEFAULT_SETTINGS)

    PH.db, PH.cdb = db, ProfessionHubCharDB
end

-- GetNormalizedRealmName() can be empty early on Forever (seen 2026-12-13); GetRealmName() is the fallback.
function DB.RealmName()
    local r = GetNormalizedRealmName()
    if r == nil or r == "" then r = GetRealmName() end
    if r == nil or r == "" then return nil end
    return r
end

local function guildKey()
    if not IsInGuild() then return nil end
    local name, _, _, realm = GetGuildInfo("player")
    if not name then return nil end                       -- not loaded yet; PLAYER_GUILD_UPDATE retries
    realm = realm or DB.RealmName()
    return realm and (name .. "-" .. realm) or name
end

-- Create or refresh the record for the character that is logged in.
function DB:InitCharacter()
    local guid = UnitGUID("player")
    if not guid or not PH.db then return end
    local c = PH.db.chars[guid] or {}
    PH.db.chars[guid] = c

    c.name    = UnitName("player")
    c.realm   = DB.RealmName() or c.realm
    c.class   = select(2, UnitClass("player"))
    c.faction = UnitFactionGroup("player")
    c.profs     = c.profs or {}
    c.known     = c.known or {}
    c.hash      = c.hash or {}
    c.cooldowns = c.cooldowns or {}
    c.rev     = c.rev or 0
    c.updated = c.updated or 0

    PH.me = c
    self:UpdateGuild()
end

function DB:UpdateGuild()
    if not PH.me then return end
    local key = guildKey()
    if key == nil and IsInGuild() then return end        -- in a guild, but info not loaded yet: keep the old key
    PH.me.guild = key                                     -- nil when the character left the guild
    if key then
        local g = PH.db.guilds[key] or {}
        PH.db.guilds[key] = g
        g.members  = g.members or {}
        g.requests = g.requests or {}
        g.news     = g.news or {}
    end
end
