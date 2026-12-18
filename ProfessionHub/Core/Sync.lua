-- ProfessionHub: guild sync. Decided 2026-12-14: own protocol only (no Guild Forge interop); all my characters
-- in this guild are shared, also while offline; first version carries professions, known recipes and cooldowns,
-- relays offline members' data and runs a periodic digest. Request board and Discord come later.
--
-- Everything goes over the GUILD channel. (The HANDOFF draft pulled by whisper, but on this client the sender of
-- an addon message can be hidden, so there may be no name to whisper to.) To keep guild traffic low:
--   D  digest     "D|<hash>|<count>"            one hash over (guid, rev) of every record we hold for the guild
--   I  inventory  "I|<hash>|<i>/<n>|g:rev,..."  what we hold; sent by one peer when digests differ
--   Q  query      "Q|g,g,..."                   records we lack or hold older
--   F  full       "F|<g>|<rev>|<i>/<n>|<data>"  one character's record, in chunks
-- Whoever holds a newer record than an inventory shows, or is asked for one, waits a random moment (the owner's
-- client waits least) and stays quiet when someone else starts sending the same record first.
-- Newest rev wins. Data sent by the character it describes is owner data; anything else is relayed ("via").
-- Hardening (decided 2026-12-14, option A): rev is the time of the change, and a relayed rev more than
-- FUTURE_SLACK ahead is refused; a record straight from its owner (sender = that GUID's name on the guild roster)
-- replaces any relayed copy; when my client sees a copy of my character newer than mine, it re-sends mine newer
-- still ("reclaim"); records must belong to the guild roster and look possible (skill bounds).
-- Members who left the guild are dropped once the whole roster is readable.
-- Numbers are base36; g = the GUID without "Player-". The prefix carries the protocol version.
-- Request board (2026-12-14): a poster's request list is a record too, key "r"..GUID (g = "r"..short GUID), with
-- the same rules. Also on GUILD:
--   T  take       "T|<poster g>|<id>|<1 take, 0 give back>"   handled by the poster's client
--   O  officer    "O|<kind>|<rev>|<i>/<n>|<data>"   kind n = bank needs, s = bank stock, k = guild settings; accepted
--                 only straight from an allowed sender (Core/Guild.lua). Their revs ride on the digest:
--                 "D|<hash>|<count>|n<rev>.s<rev>.k<rev>"; whoever may send a newer one does.
local _, PH = ...

local Codec = PH.Codec
local B36, FROM36 = Codec.ToB36, Codec.FromB36

local Sync = {}
PH.Sync = Sync

local PREFIX = "PHUB1"
Sync.PREFIX = PREFIX
local CHUNK = 200                        -- data characters per message; a message may be 255 in all
local MAX_CHUNKS = 60                    -- refuse records larger than this many chunks
local PARTIAL_TTL = 60                   -- seconds to wait for the rest of a chunked message
local OWNER_DELAY = { 0.2, 1.0 }         -- before sending one of my own characters
local RELAY_DELAY = { 1.5, 6.0 }         -- before relaying someone else's record
local INVENTORY_DELAY = { 2.0, 8.0 }     -- before answering a different digest with our inventory
local QUERY_DELAY = { 0.5, 3.0 }         -- before asking for records
local LOGIN_DELAY = 8                    -- guild info is often late at login
local BURST, RATE = 8, 0.9               -- Blizzard allows 10 at once, then 1 per second, per channel
local FUTURE_SLACK = 300                 -- seconds a relayed rev may lie ahead of the server time
local MAX_RANK = 450                     -- no profession skill goes higher

local isSecret = issecretvalue or function() return false end
local function plainName(name)
    if name == nil or isSecret(name) then return nil end
    return Ambiguate and Ambiguate(name, "none") or name:match("^[^-]+")
end
local function wait(range) return range[1] + math.random() * (range[2] - range[1]) end
local function shortGuid(guid) return (guid:gsub("^Player%-", "")) end
local function fullGuid(g) return g and g:match("^%d+%-%x+$") and ("Player-" .. g) or nil end
-- Record keys: a character's GUID, or "r"..GUID for that character's request list.
local function short(key)
    if key:sub(1, 1) == "r" then return "r" .. shortGuid(key:sub(2)) end
    return shortGuid(key)
end
local function full(g)
    if not g then return nil end
    if g:sub(1, 1) == "r" then
        local guid = fullGuid(g:sub(2))
        return guid and ("r" .. guid) or nil
    end
    return fullGuid(g)
end
local function ownerOf(key) return key:sub(1, 1) == "r" and key:sub(2) or key end
local function isRequests(key) return key:sub(1, 1) == "r" end

Sync.stats = { sent = 0, heard = 0, records = 0, rejected = 0, reclaimed = 0, pruned = 0, lastHeard = nil }

-- Diagnostics: the last LOG_MAX sync events, saved in ProfessionHubDB.syncLog so they can be read after /reload.
local LOG_MAX = 120
function Sync.Log(fmt, ...)
    if not PH.db then return end
    local ok, line = pcall(string.format, fmt, ...)
    PH.db.syncLog = PH.db.syncLog or {}
    local log = PH.db.syncLog
    log[#log + 1] = date("%H:%M:%S ") .. (ok and line or fmt)
    while #log > LOG_MAX do table.remove(log, 1) end
end

---------------------------------------------------------------------------
-- Guild roster: GUID -> name, the only link between who sent a message and the character a record describes
---------------------------------------------------------------------------
local roster = { byGuid = {}, byName = {}, complete = false }
Sync.roster = roster

-- complete = every member was readable (all GUIDs known). Only then can "not on the roster" mean anything.
function Sync.ReadRoster()
    local total = GetNumGuildMembers and GetNumGuildMembers() or 0
    local byGuid, byName, found = {}, {}, 0
    for i = 1, total do
        local name, _, rank, _, _, _, _, _, online, _, _, _, _, _, _, _, guid = GetGuildRosterInfo(i)
        local plain = plainName(name)
        if type(guid) == "string" and not isSecret(guid) and plain then
            byGuid[guid] = plain
            byName[plain] = { guid = guid, rank = type(rank) == "number" and rank or nil, online = online and true or false }
            found = found + 1
        end
    end
    roster.byGuid, roster.byName, roster.complete, roster.at = byGuid, byName, total > 0 and found == total, GetTime()
    return roster
end

-- The roster, read again when older than a few seconds (records can come in bursts).
local function freshRoster()
    if not roster.at or GetTime() - roster.at > 5 then Sync.ReadRoster() end
    return roster
end

-- { guid, rank, online } of a guildmate by name (as the game names senders), or nil.
function Sync.RosterMember(name) return name and freshRoster().byName[name] or nil end
function Sync.RosterName(guid) return guid and freshRoster().byGuid[guid] or nil end
function Sync.RosterOnline(guid)
    local name = Sync.RosterName(guid)
    local m = name and roster.byName[name]
    return m ~= nil and m.online
end

---------------------------------------------------------------------------
-- Records
---------------------------------------------------------------------------
local function clean(s) return (tostring(s or ""):gsub("[;|=]", "")) end

-- One character's record as text: "n=Name;r=Realm;c=CLASS;f=Faction;u=<time>;p=line.rank.max.spec,...;
-- k<line>=<recipe list>;...;d=<spell>.<readyAt>,..."
function Sync.Encode(c)
    local parts = { "n=" .. clean(c.name), "r=" .. clean(c.realm), "c=" .. clean(c.class), "f=" .. clean(c.faction),
        "u=" .. B36(math.max(0, math.floor(c.updated or 0))) }
    local profs = {}
    for line, p in pairs(c.profs or {}) do
        profs[#profs + 1] = ("%d.%d.%d.%s"):format(line, p.rank or 0, p.max or 0, p.spec or "")
    end
    table.sort(profs)
    parts[#parts + 1] = "p=" .. table.concat(profs, ",")
    local lines = {}
    for line, str in pairs(c.known or {}) do
        if str ~= "" then lines[#lines + 1] = line end
    end
    table.sort(lines)
    for _, line in ipairs(lines) do parts[#parts + 1] = ("k%d=%s"):format(line, c.known[line]) end
    local cds = {}
    for id, t in pairs(c.cooldowns or {}) do cds[#cds + 1] = B36(id) .. "." .. B36(math.max(0, math.floor(t))) end
    table.sort(cds)
    if #cds > 0 then parts[#parts + 1] = "d=" .. table.concat(cds, ",") end
    return table.concat(parts, ";")
end

function Sync.Decode(s)
    local c = { profs = {}, known = {}, hash = {}, cooldowns = {} }
    for key, val in s:gmatch("([^;=]+)=([^;]*)") do
        if key == "n" then c.name = val ~= "" and val or nil
        elseif key == "r" then c.realm = val ~= "" and val or nil
        elseif key == "c" then c.class = val ~= "" and val or nil
        elseif key == "f" then c.faction = val ~= "" and val or nil
        elseif key == "u" then c.updated = FROM36(val) or 0
        elseif key == "p" then
            for line, rank, max, spec in val:gmatch("(%d+)%.(%d+)%.(%d+)%.(%d*)") do
                c.profs[tonumber(line)] = { rank = tonumber(rank), max = tonumber(max), spec = tonumber(spec) }
            end
        elseif key == "d" then
            for id, t in val:gmatch("([0-9a-z]+)%.([0-9a-z]+)") do c.cooldowns[FROM36(id)] = FROM36(t) end
        else
            local line = tonumber(key:match("^k(%d+)$") or "")
            if line and val:match("^[0-9a-z,]*$") then
                c.known[line] = val
                c.hash[line] = Codec.Hash(val)
            end
        end
    end
    if not c.name then return nil end
    return c
end

-- Every record we hold for a guild, mine included: guid -> record. My own characters' copies always win.
function Sync.Holdings(gkey)
    local out = {}
    local g = gkey and PH.db.guilds[gkey]
    if g then for guid, m in pairs(g.members or {}) do out[guid] = m end end
    for guid, c in pairs(PH.db.chars) do
        if c.guild == gkey then out[guid] = c end
    end
    return out
end

-- Everything that syncs by digest: characters (Holdings) plus request lists ("r"..guid).
function Sync.Docs(gkey)
    local out = Sync.Holdings(gkey)
    if PH.Guild then
        for key, doc in pairs(PH.Guild.RequestDocs(gkey)) do out[key] = doc end
    end
    return out
end

local function encodeDoc(key, doc, gkey)
    if isRequests(key) then return PH.Guild.EncodeRequests(doc, gkey) end
    return Sync.Encode(doc)
end

-- One hash over (guid, rev) of what we hold, plus the "g:rev" entries it was made from.
function Sync.Digest(hold)
    local list = {}
    for guid, r in pairs(hold) do list[#list + 1] = short(guid) .. ":" .. B36(r.rev or 0) end
    table.sort(list)
    return Codec.Hash(table.concat(list, ",")), list
end

local function myGuild() return PH.me and PH.me.guild end

-- Why record `c` (claimed rev `rev`) can't be right, or nil. Owner records skip the future check: the game names
-- the sender, so only a character's own client can send them.
-- Forever adds the realm to names: the roster and message senders say "Mirel Duskmoor", while UnitName (and so
-- the character's own record) says "Mirel" (seen 2026-12-14). A roster name matches a character name when it is the
-- same, or that name followed by a space and a surname.
function Sync.SameName(rosterName, name)
    if not rosterName or not name then return false end
    return rosterName == name or rosterName:sub(1, #name + 1) == name .. " "
end
local sameName = Sync.SameName

function Sync.Implausible(c, guid, rev, fromOwner)
    if not fromOwner and rev > GetServerTime() + FUTURE_SLACK then return "rev in the future" end
    if roster.complete then
        local name = roster.byGuid[guid]
        if not name then return "not in the guild" end
        if not sameName(name, c.name) then return "name does not match the guild roster" end
    end
    -- No "recipe above the character's skill" check: Forever teaches recipes below the learn skill our data lists
    -- (seen 2026-12-14: a character knows 250-skill recipes at 225), so it would refuse honest records.
    for _, p in pairs(c.profs or {}) do
        if (p.rank or 0) > (p.max or 0) or (p.max or 0) > MAX_RANK then return "impossible skill" end
    end
end

---------------------------------------------------------------------------
-- Sending: one queue, paced, sharing the budget other guild addons use when one has set it up
---------------------------------------------------------------------------
local queue, pumping = {}, false
local bucket, bucketAt = BURST, nil
local sentRecently = {}                  -- message -> time: the game echoes our guild messages back to us

-- Replaced by the offline tester.
function Sync.transmit(msg)
    local send = (C_ChatInfo and C_ChatInfo.SendAddonMessage) or SendAddonMessage
    local result = send(PREFIX, msg, "GUILD")
    Sync.Log("send %s len=%d result=%s", msg:sub(1, 40), #msg, tostring(result))
    return result
end

local function pump()
    pumping = false
    local now = GetTime()
    if bucketAt then bucket = math.min(BURST, bucket + (now - bucketAt) * RATE) end
    bucketAt = now
    while queue[1] do
        local item = queue[1]
        if item.cancelled then
            table.remove(queue, 1)
        else
            if bucket < 1 then break end
            local pace = _G.GuildAddonsSendPace
            if type(pace) == "table" and type(pace.take) == "function" and not pace.take("ProfessionHub", item.urgent) then
                break
            end
            local ok, result = pcall(Sync.transmit, item.msg)
            local throttled = result == false or result == 3 or result == 8
            if ok and throttled then
                bucket = 0
                if type(pace) == "table" and type(pace.hold) == "function" then pace.hold() end
                break
            end
            table.remove(queue, 1)
            bucket = bucket - 1
            if ok then
                sentRecently[item.msg] = now
                Sync.stats.sent = Sync.stats.sent + 1
            end
        end
    end
    if queue[1] and not pumping then
        pumping = true
        PH:After(0.3, pump)
    end
end

local function enqueue(msg, tag, urgent)
    local item = { msg = msg, tag = tag, urgent = urgent }
    queue[#queue + 1] = item
    if not pumping then pump() end
    return item
end

-- Messages still waiting with this tag are dropped (someone else is already sending that record).
local function dropQueued(tag)
    for _, item in ipairs(queue) do
        if item.tag == tag then item.cancelled = true end
    end
end

local function sendChunked(head, data, tag)
    local n = math.max(1, math.ceil(#data / CHUNK))
    for i = 1, n do
        enqueue(("%s|%d/%d|%s"):format(head, i, n, data:sub((i - 1) * CHUNK + 1, i * CHUNK)), tag)
    end
end

---------------------------------------------------------------------------
-- Plans: sends that wait a moment and are called off when someone else does the same first
---------------------------------------------------------------------------
local plannedRecords = {}                -- guid -> { rev, ticket }
local plannedInventory                   -- { hash, ticket }
local plannedQuery = {}                  -- guid -> true, waiting to be asked
local queryTicket
local askedBy = {}                       -- guid -> time someone else asked for it
local ticket = 0

local function sendRecord(guid, r)
    local data = encodeDoc(guid, r, myGuild())
    if #data > CHUNK * MAX_CHUNKS then
        Sync.Log("not sent: %s's record is too large (%d characters, limit %d)", r.name or "?", #data, CHUNK * MAX_CHUNKS)
        return
    end
    sendChunked(("F|%s|%s"):format(short(guid), B36(r.rev or 0)), data, "F" .. guid)
end

local function planRecord(guid, r, now)
    local p = plannedRecords[guid]
    if p and p.rev >= (r.rev or 0) then return end
    ticket = ticket + 1
    local mine = ticket
    plannedRecords[guid] = { rev = r.rev or 0, ticket = mine }
    PH:After(now and 0 or wait(PH.db.chars[ownerOf(guid)] and OWNER_DELAY or RELAY_DELAY), function()
        local plan = plannedRecords[guid]
        if not plan or plan.ticket ~= mine then return end
        plannedRecords[guid] = nil
        local current = Sync.Docs(myGuild())[guid]
        if current then sendRecord(guid, current) end
    end)
end

local function planInventory(hash)
    ticket = ticket + 1
    local mine = ticket
    plannedInventory = { hash = hash, ticket = mine }
    PH:After(wait(INVENTORY_DELAY), function()
        if not plannedInventory or plannedInventory.ticket ~= mine then return end
        plannedInventory = nil
        local h, list = Sync.Digest(Sync.Docs(myGuild()))
        if #list > 0 then sendChunked("I|" .. B36(h), table.concat(list, ","), "I") end
    end)
end

local function flushQuery()
    queryTicket = nil
    local hold, list = Sync.Docs(myGuild()), {}
    local now = GetTime()
    for guid, rev in pairs(plannedQuery) do
        local have = hold[guid]
        local asked = askedBy[guid] and now - askedBy[guid] < 30
        if not asked and not (have and (have.rev or 0) >= rev) then list[#list + 1] = short(guid) end
    end
    plannedQuery = {}
    table.sort(list)
    local line = ""
    for _, g in ipairs(list) do
        if #line + #g + 1 > CHUNK then enqueue("Q|" .. line, "Q") line = "" end
        line = line == "" and g or (line .. "," .. g)
    end
    if line ~= "" then enqueue("Q|" .. line, "Q") end
end

local function planQuery(guid, rev)
    plannedQuery[guid] = math.max(plannedQuery[guid] or 0, rev)
    if queryTicket then return end
    queryTicket = true
    PH:After(wait(QUERY_DELAY), flushQuery)
end

---------------------------------------------------------------------------
-- Public actions
---------------------------------------------------------------------------
local OFFICER_KINDS = { "n", "s", "k" }

local function officerRevs(gkey)
    local parts = {}
    for _, kind in ipairs(OFFICER_KINDS) do
        local doc = PH.Guild and PH.Guild.OfficerDoc(kind, gkey)
        parts[#parts + 1] = kind .. B36(doc and doc.rev or 0)
    end
    return table.concat(parts, ".")
end

function Sync:SendDigest()
    local gkey = myGuild()
    if not gkey then return false end
    local h, list = Sync.Digest(Sync.Docs(gkey))
    enqueue(("D|%s|%s|%s"):format(B36(h), B36(#list), officerRevs(gkey)), "D", true)
    enqueue("V|" .. tostring(PH.version):gsub("|", ""), "V", false)   -- my addon version (older clients ignore it)
    return true
end

-- Addon versions seen in the guild: name -> version. A newer one than mine is announced once per session.
Sync.versions = {}
local toldNewer = nil

-- -1, 0, 1 comparing dotted versions ("0.1.10" > "0.1.9"); unreadable parts count as 0.
function Sync.CompareVersions(a, b)
    local pa, pb = {}, {}
    for n in tostring(a):gmatch("%d+") do pa[#pa + 1] = tonumber(n) end
    for n in tostring(b):gmatch("%d+") do pb[#pb + 1] = tonumber(n) end
    for i = 1, math.max(#pa, #pb) do
        local x, y = pa[i] or 0, pb[i] or 0
        if x ~= y then return x < y and -1 or 1 end
    end
    return 0
end

local function onVersion(name, version)
    if not version or version == "" then return end
    Sync.versions[name or "?"] = version
    if PH.version ~= "dev" and Sync.CompareVersions(version, PH.version) > 0
        and (not toldNewer or Sync.CompareVersions(version, toldNewer) > 0) then
        toldNewer = version
        PH:Print(("|cffffd100A newer ProfessionHub (%s) is in the guild - you have %s.|r Close the game and run "
            .. "\"Update ProfessionHub\" (or the installer) to update."):format(version, tostring(PH.version)))
    end
end

-- A record of mine changed (my request list): share it soon.
function Sync.ShareRecord(key, doc)
    if myGuild() then planRecord(key, doc) end
end

-- Officer documents: sent by whoever may, after a short random wait, unless someone sends the same rev first.
local plannedOfficer = {}                -- kind -> ticket
function Sync.ShareOfficer(kind, soon)
    local gkey = myGuild()
    local doc = gkey and PH.Guild.OfficerDoc(kind, gkey)
    if not doc or (doc.rev or 0) == 0 or not PH.Guild.MaySend(kind, doc) then return end
    ticket = ticket + 1
    local mine = ticket
    plannedOfficer[kind] = mine
    PH:After(soon == false and wait(RELAY_DELAY) or wait(OWNER_DELAY), function()
        if plannedOfficer[kind] ~= mine then return end
        plannedOfficer[kind] = nil
        local current = PH.Guild.OfficerDoc(kind, myGuild())
        if current then
            sendChunked(("O|%s|%s"):format(kind, B36(current.rev or 0)), PH.Guild.EncodeOfficer(kind, current), "O" .. kind)
        end
    end)
end

function Sync.SendTake(posterGuid, id, giveBack)
    enqueue(("T|%s|%s|%s"):format(shortGuid(posterGuid), B36(id), giveBack and "0" or "1"), "T", true)
end

-- Send all my own characters in this guild now (/ph push).
function Sync:PushMine()
    local gkey, n = myGuild(), 0
    if not gkey then return 0 end
    for guid, c in pairs(PH.db.chars) do
        if c.guild == gkey then planRecord(guid, c, true) n = n + 1 end
    end
    for key, doc in pairs(PH.Guild.RequestDocs(gkey)) do
        if PH.db.chars[ownerOf(key)] then planRecord(key, doc, true) end
    end
    for _, kind in ipairs(OFFICER_KINDS) do Sync.ShareOfficer(kind) end
    return n
end

---------------------------------------------------------------------------
-- Receiving
---------------------------------------------------------------------------
local partial = {}                       -- key -> { parts, n, got, at }

-- Collects chunk i of n; returns the joined data once all have arrived.
local function collect(key, i, n, data)
    local now = GetTime()
    for k, p in pairs(partial) do
        if now - p.at > PARTIAL_TTL then partial[k] = nil end
    end
    if n < 1 or n > MAX_CHUNKS or i < 1 or i > n then return nil end
    local p = partial[key]
    if not p or p.n ~= n then p = { parts = {}, n = n, got = 0 } partial[key] = p end
    p.at = now
    if not p.parts[i] then p.parts[i] = data p.got = p.got + 1 end
    if p.got < n then return nil end
    partial[key] = nil
    return table.concat(p.parts)
end

-- Someone holds a copy of my character newer than mine (a fake, or my data from another PC): send mine again,
-- newer still, so it replaces theirs. Revs others would refuse anyway are ignored.
local function myDocFor(key)
    if not PH.db.chars[ownerOf(key)] then return nil end
    if isRequests(key) then return Sync.Docs(myGuild())[key] end
    return PH.db.chars[key]
end

local function reclaim(guid, seen)
    local c = myDocFor(guid)
    if not c or seen <= (c.rev or 0) or seen > GetServerTime() + FUTURE_SLACK then return end
    c.rev = math.max(GetServerTime(), seen + 1)
    Sync.stats.reclaimed = Sync.stats.reclaimed + 1
    planRecord(guid, c)
end

local function reject(name, why)
    Sync.stats.rejected = Sync.stats.rejected + 1
    Sync.lastRejected = ("%s (%s)"):format(name or "?", why)
    Sync.Log("refused from %s: %s", tostring(name), tostring(why))
end

-- A poster's request list: same rules as a character record (owner, rev, roster), stored by Core/Guild.lua.
local function onRequests(gkey, key, rev, data, sender)
    local guid = ownerOf(key)
    local known = freshRoster().byGuid
    local fromOwner = sender ~= nil and known[guid] == sender
    local g = PH.Guild.Data(gkey)
    if not g then return end
    local old = g.requests[guid]
    if old and rev <= (old.rev or 0) and not (fromOwner and not old.confirmed and rev ~= old.rev) then return end
    local name = known[guid]
    if not fromOwner and rev > GetServerTime() + FUTURE_SLACK then reject(name, "rev in the future") return end
    if roster.complete and not name then reject(guid, "not in the guild") return end
    PH.Guild.StoreRequests(gkey, guid, rev, data, { confirmed = fromOwner or nil, name = name,
        via = sender ~= name and (sender or "?") or nil })
    Sync.stats.records = Sync.stats.records + 1
end

local function onRecord(gkey, guid, rev, data, sender)
    if PH.db.chars[ownerOf(guid)] then reclaim(guid, rev) return end   -- my own records: my copy is the truth
    if isRequests(guid) then onRequests(gkey, guid, rev, data, sender) return end
    local g = PH.db.guilds[gkey]
    if not g then return end
    g.members = g.members or {}
    local c = Sync.Decode(data)
    if not c then Sync.Log("drop record %s: could not decode", guid) return end
    local known = freshRoster().byGuid                 -- read first: Implausible needs it even when sender is hidden
    local fromOwner = sender ~= nil and known[guid] == sender
    local old = g.members[guid]
    -- Relayed: only newer replaces. From the owner: also replaces any relayed copy, however new it claims to be.
    if old and rev <= (old.rev or 0) and not (fromOwner and not old.confirmed and rev ~= old.rev) then return end
    local why = Sync.Implausible(c, guid, rev, fromOwner)
    if why then reject(c.name, why) return end
    c.rev, c.seen, c.guild, c.confirmed = rev, GetServerTime(), gkey, fromOwner or nil
    if not sameName(sender, c.name) then c.via = sender or "?" end -- relayed ("?": the game hid who sent it)
    g.members[guid] = c
    Sync.Log("stored %s (%s) rev=%d owner=%s", tostring(c.name), guid, rev, tostring(fromOwner))
    Sync.stats.records = Sync.stats.records + 1
    PH:Debounce("guild-updated", 0.5, function() PH:Fire("GUILD_UPDATED", gkey) end)
end

local function onInventory(gkey, entries)
    local hold = Sync.Docs(gkey)
    local theirs = {}
    for g, rev in entries:gmatch("([^:,]+):([0-9a-z]+)") do
        local guid = full(g)
        if guid then theirs[guid] = FROM36(rev) end
    end
    for guid, r in pairs(hold) do                       -- they lack it or hold it older: offer ours
        local t = theirs[guid]
        if not t or t < (r.rev or 0) then planRecord(guid, r) end
    end
    for guid, rev in pairs(theirs) do                   -- we lack it or hold it older: ask
        reclaim(guid, rev)                              -- (or it's my character and theirs is newer)
        local mine = hold[guid]
        if not PH.db.chars[ownerOf(guid)] and (not mine or (mine.rev or 0) < rev) then planQuery(guid, rev) end
    end
end

function Sync:OnMessage(prefix, msg, channel, sender)
    if prefix ~= PREFIX then return end
    if channel ~= "GUILD" or type(msg) ~= "string" or isSecret(msg) then
        Sync.Log("drop: channel=%s type=%s secret=%s", tostring(channel), type(msg), tostring(isSecret(msg)))
        return
    end
    local now = GetTime()
    if sentRecently[msg] and now - sentRecently[msg] < 60 then return end   -- our own message, echoed
    local name = plainName(sender)
    if name and PH.me and sameName(name, PH.me.name) then return end
    Sync.Log("recv from %s (%s): %s len=%d", tostring(name), tostring(sender), msg:sub(1, 40), #msg)
    local gkey = myGuild()
    if not gkey then Sync.Log("drop: I have no guild key") return end
    Sync.stats.heard, Sync.stats.lastHeard = Sync.stats.heard + 1, GetServerTime()

    local kind = msg:sub(1, 2)
    if kind == "D|" then
        local hash = msg:match("^D|([0-9a-z]+)|")
        local mine = Sync.Digest(Sync.Docs(gkey))
        if hash and FROM36(hash) ~= mine and not plannedInventory then planInventory(mine) end
        -- Officer documents: if theirs is older than mine and I may send it, I offer mine.
        local revs = msg:match("^D|[0-9a-z]+|[0-9a-z]+|(.*)$")
        if revs then
            for k, r in revs:gmatch("(%a)([0-9a-z]+)") do
                local doc = PH.Guild.OfficerDoc(k, gkey)
                if doc and (doc.rev or 0) > (FROM36(r) or 0) then Sync.ShareOfficer(k, false) end
            end
        end
    elseif kind == "I|" then
        local hash, i, n, data = msg:match("^I|([0-9a-z]+)|(%d+)/(%d+)|(.*)$")
        if not hash then return end
        -- Someone holds exactly what we hold: their inventory speaks for ours.
        if plannedInventory and FROM36(hash) == plannedInventory.hash then plannedInventory = nil end
        local entries = collect("I|" .. (name or "?") .. "|" .. hash, tonumber(i), tonumber(n), data)
        if entries then onInventory(gkey, entries) end
    elseif kind == "Q|" then
        local hold = Sync.Docs(gkey)
        for g in msg:sub(3):gmatch("[^,]+") do
            local guid = full(g)
            if guid then
                askedBy[guid] = now
                if hold[guid] then planRecord(guid, hold[guid]) end
            end
        end
    elseif kind == "F|" then
        local g, rev, i, n, data = msg:match("^F|([^|]+)|([0-9a-z]+)|(%d+)/(%d+)|(.*)$")
        local guid = full(g)
        if not guid then return end
        rev = FROM36(rev)
        -- Someone is already sending this record at least as new as ours: stay quiet. Not for a newer copy of my
        -- own character (that one gets reclaimed) nor for a rev others would refuse: a fake header must not
        -- silence real sends.
        local believable = rev <= GetServerTime() + FUTURE_SLACK
        local quiet = function(have) return have == rev or (have < rev and believable and not PH.db.chars[ownerOf(guid)]) end
        local plan = plannedRecords[guid]
        if plan and quiet(plan.rev) then plannedRecords[guid] = nil end
        local mine = Sync.Docs(gkey)[guid]
        if mine and quiet(mine.rev or 0) then dropQueued("F" .. guid) end
        local whole = collect(("F|%s|%s|%d"):format(name or "?", g, rev), tonumber(i), tonumber(n), data)
        if whole then onRecord(gkey, guid, rev, whole, name) end
    elseif kind == "O|" then
        local k, rev, i, n, data = msg:match("^O|(%a)|([0-9a-z]+)|(%d+)/(%d+)|(.*)$")
        if not k then return end
        rev = FROM36(rev)
        local doc = PH.Guild.OfficerDoc(k, gkey)
        if doc and (doc.rev or 0) <= rev and name then   -- someone (named) sends one at least as new: stay quiet
            plannedOfficer[k] = nil
            dropQueued("O" .. k)
        end
        local whole = collect(("O|%s|%s|%d"):format(name or "?", k, rev), tonumber(i), tonumber(n), data)
        if whole then
            local why = PH.Guild.ReceiveOfficer(gkey, k, rev, whole, name)
            if why then reject(name, why) end
        end
    elseif kind == "V|" then
        onVersion(name, msg:sub(3, 40))
    elseif kind == "T|" then
        local g, id, how = msg:match("^T|([^|]+)|([0-9a-z]+)|([01])$")
        local poster = fullGuid(g)
        if poster and PH.db.chars[poster] and poster == UnitGUID("player") then
            PH.Guild.OnTake(name, FROM36(id), how == "0")
        end
    end
end

---------------------------------------------------------------------------
-- Wiring
---------------------------------------------------------------------------
local function register()
    local reg = (C_ChatInfo and C_ChatInfo.RegisterAddonMessagePrefix) or RegisterAddonMessagePrefix
    local result = reg and reg(PREFIX)
    Sync.Log("login %s: guild=%s inGuild=%s prefix registered=%s", tostring(PH.me and PH.me.name),
        tostring(myGuild()), tostring(IsInGuild()), tostring(result))
end

Sync.MIN_INTERVAL, Sync.MAX_INTERVAL = 5 * 60, 120 * 60   -- shorter would load the guild channel for everyone

-- The periodic digest. A new generation starts whenever the interval changes, so the old timer stops itself.
local generation = 0
local function periodic(gen)
    local interval = PH.db.settings.syncInterval or 1800
    if interval > 0 and gen == generation then
        PH:After(interval + math.random() * 30, function()
            if gen ~= generation then return end
            Sync:SendDigest()
            periodic(gen)
        end)
    end
end

-- Minutes between digests: 0 = off, else clamped to 5..120. Returns the seconds saved.
function Sync:SetInterval(minutes)
    local s = math.floor((tonumber(minutes) or 0) * 60)
    if s > 0 then s = math.max(Sync.MIN_INTERVAL, math.min(Sync.MAX_INTERVAL, s)) end
    PH.db.settings.syncInterval = s
    generation = generation + 1
    periodic(generation)
    return s
end

PH:On("CHAT_MSG_ADDON", function(_, prefix, msg, channel, sender)
    if prefix == PREFIX then Sync:OnMessage(prefix, msg, channel, sender) end
end)

-- Drop guildmates no longer on the roster (left or removed). Only with the whole roster readable.
function Sync.PruneRoster()
    local gkey = myGuild()
    local g = gkey and PH.db.guilds[gkey]
    if not g or not Sync.ReadRoster().complete then return 0 end
    local gone = {}
    for guid in pairs(g.members or {}) do
        if not roster.byGuid[guid] then gone[#gone + 1] = guid Sync.Log("pruned %s: not on roster", guid) end
    end
    for _, guid in ipairs(gone) do g.members[guid] = nil end
    Sync.stats.pruned = Sync.stats.pruned + #gone
    if #gone > 0 then PH:Fire("GUILD_UPDATED", gkey) end
    return #gone
end

PH:On("GUILD_ROSTER_UPDATE", function()
    PH:Debounce("sync-roster", 2, function() Sync.PruneRoster() end)
end)

PH:On("PLAYER_LOGIN", function()
    register()
    local ask = (C_GuildInfo and C_GuildInfo.GuildRoster) or GuildRoster
    if ask and IsInGuild() then ask() end              -- ask the server for the roster (answer: GUILD_ROSTER_UPDATE)
    PH:After(LOGIN_DELAY, function()
        if PH.db.settings.syncOnLogin then Sync:SendDigest() end
        generation = generation + 1
        periodic(generation)
    end)
end)

-- My character changed (new recipe, skill-up, cooldown): share it, once things settle.
PH:Listen("CHAR_UPDATED", function(_, c)
    PH:Debounce("sync-own", 10, function()
        local guid = UnitGUID("player")
        if PH.me and PH.me.guild and guid then planRecord(guid, PH.me) end
    end)
end)
