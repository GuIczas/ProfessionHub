-- ProfessionHub: the guild's shared lists (decided 2026-12-14).
--   Request board: anyone posts "craft me N of recipe X"; a crafter takes it; the poster marks it done or cancels.
--     Each poster's list is one record owned by that character and synced like character records (Core/Sync.lua):
--     relayed by anyone, newest rev wins, the owner reclaims. Ideas from Guild Forge's request board (Unlicense).
--   Bank needs: items the guild bank should hold, with a wanted count and a note. Edited by the top ranks only.
--   Bank stock: what the guild bank held for those items, counted when someone with the addon opens the bank.
--   Guild settings: request expiry, max open requests per player, which ranks edit bank needs. Set by the GM.
--   Bank needs, stock and settings are accepted only straight from an allowed sender (never relayed by members).
local _, PH = ...

local Codec = PH.Codec
local B36, FROM36 = Codec.ToB36, Codec.FromB36

local Guild = {}
PH.Guild = Guild

Guild.DEFAULTS = { days = 3, max = 5, bankRank = 1 }    -- bankRank: rank index 0 (GM) up to this one edit bank needs
Guild.LIMITS = { days = { 1, 30 }, max = { 1, 20 }, bankRank = { 0, 9 } }
local MAX_QTY, MAX_NOTE, MAX_NEEDS = 99, 60, 200     -- 200: room for the officers' accepted-items list (115)

local function clean(s, n)
    s = tostring(s or ""):gsub("[;|=~\r\n]", ""):gsub("^%s+", ""):gsub("%s+$", "")
    return n and s:sub(1, n) or s
end
Guild.clean = clean

local function now() return GetServerTime() end
local function myGuild() return PH.me and PH.me.guild end

-- The guild's table with every part this module uses (older saves only had members/requests/news).
function Guild.Data(gkey)
    gkey = gkey or myGuild()
    local g = gkey and PH.db.guilds[gkey]
    if not g then return nil end
    g.requests = g.requests or {}                          -- poster GUID -> { rev, next, list = { [id] = entry } }
    g.bank = g.bank or { rev = 0, needs = {} }             -- needs: itemID -> { want, note }; want 0 = accepted, no target
    g.stock = g.stock or { rev = 0, counts = {} }          -- counts: itemID -> n; by, at
    g.config = g.config or { rev = 0 }                     -- days, max, bankRank, by
    return g
end

function Guild.Config(gkey)
    local g = Guild.Data(gkey)
    local c = g and g.config or {}
    local out = {}
    for k, v in pairs(Guild.DEFAULTS) do out[k] = c[k] or v end
    return out
end

-- My rank index in the guild (0 = Guild Master), or nil.
function Guild.MyRank()
    if not IsInGuild() then return nil end
    local _, _, rank = GetGuildInfo("player")
    return rank
end

function Guild.CanEditBank() local r = Guild.MyRank() return r ~= nil and r <= Guild.Config().bankRank end
function Guild.IsGM() return Guild.MyRank() == 0 end

-- May guildmate `name` (as the game names the sender) send bank needs / settings? Uses the guild roster.
function Guild.SenderAllowed(name)
    if not name then return false end
    local m = PH.Sync.RosterMember(name)
    return m ~= nil and m.rank ~= nil and m.rank <= Guild.Config().bankRank
end

local function changed(gkey) PH:Debounce("guild-lists", 0.3, function() PH:Fire("GUILD_LISTS_UPDATED", gkey) end) end
Guild.changed = changed

---------------------------------------------------------------------------
-- Request board
---------------------------------------------------------------------------
-- One poster's open requests, newest first, expired ones dropped. Entry: { id, recipe, line, qty, note, t, taken }.
function Guild.OpenRequests(doc, gkey)
    local out, limit = {}, Guild.Config(gkey).days * 86400
    for id, e in pairs(doc and doc.list or {}) do
        if now() - (e.t or 0) > limit then doc.list[id] = nil else out[#out + 1] = e end
    end
    table.sort(out, function(a, b) return a.t > b.t end)
    return out
end

-- Every poster's request list in the guild, mine included: "r"..guid -> doc (the shape Core/Sync.lua digests).
function Guild.RequestDocs(gkey)
    local g, out = Guild.Data(gkey), {}
    for guid, doc in pairs(g and g.requests or {}) do
        if (doc.rev or 0) > 0 then out["r" .. guid] = doc end
    end
    return out
end

function Guild.EncodeRequests(doc, gkey)
    local parts = {}
    for _, e in ipairs(Guild.OpenRequests(doc, gkey)) do
        parts[#parts + 1] = ("e=%s.%s.%s.%s.%s.%s.%s"):format(B36(e.id), B36(e.recipe), B36(e.line or 0), B36(e.qty),
            B36(math.max(0, e.t)), clean(e.taken), clean(e.note, MAX_NOTE))
    end
    return #parts > 0 and table.concat(parts, ";") or "e="
end

function Guild.DecodeRequests(s)
    local list = {}
    for entry in s:gmatch("e=([^;]*)") do
        local id, recipe, line, qty, t, taken, note = entry:match("^(%w+)%.(%w+)%.(%w+)%.(%w+)%.(%w+)%.([^.]*)%.(.*)$")
        id, recipe, qty, t = FROM36(id or ""), FROM36(recipe or ""), FROM36(qty or ""), FROM36(t or "")
        if id and recipe and qty and t then
            list[id] = { id = id, recipe = recipe, line = FROM36(line) or 0, qty = math.max(1, math.min(MAX_QTY, qty)),
                t = t, taken = taken ~= "" and taken or nil, note = note ~= "" and note:sub(1, MAX_NOTE) or nil }
        end
    end
    return list
end

local function myDoc(gkey)
    local g, guid = Guild.Data(gkey), UnitGUID("player")
    if not g or not guid then return nil end
    g.requests[guid] = g.requests[guid] or { rev = 0, next = 1, list = {} }
    return g.requests[guid], guid
end

local function touch(doc, guid)
    doc.rev = math.max((doc.rev or 0) + 1, now())
    PH.Sync.ShareRecord("r" .. guid, doc)
    changed(myGuild())
end

-- Post a request. Returns the entry, or nil and why.
function Guild.Post(recipe, line, qty, note)
    local doc, guid = myDoc()
    if not doc then return nil, "not in a guild" end
    local cfg = Guild.Config()
    if #Guild.OpenRequests(doc) >= cfg.max then
        return nil, ("you already have %d open requests (the guild allows %d)"):format(cfg.max, cfg.max)
    end
    local e = { id = doc.next or 1, recipe = recipe, line = line or 0, qty = math.max(1, math.min(MAX_QTY, qty or 1)),
        t = now(), note = clean(note, MAX_NOTE) }
    if e.note == "" then e.note = nil end
    doc.next = e.id + 1
    doc.list[e.id] = e
    touch(doc, guid)
    return e
end

-- Done or cancelled: either way it leaves the board.
function Guild.Close(id)
    local doc, guid = myDoc()
    if not doc or not doc.list[id] then return false end
    doc.list[id] = nil
    touch(doc, guid)
    return true
end

-- A crafter takes a request (or gives it back). The poster's client records it, so the poster must be online.
function Guild.Take(posterGuid, id, giveBack)
    PH.Sync.SendTake(posterGuid, id, giveBack)
end

-- On the poster's client: `who` (as the game named the sender) takes or gives back request `id`.
function Guild.OnTake(who, id, giveBack)
    local doc, guid = myDoc()
    local e = doc and doc.list[id]
    if not e or not who then return end
    if giveBack then
        if e.taken ~= who then return end
        e.taken = nil
    else
        if e.taken then return end                         -- first one wins; the re-sent list tells the others
        e.taken = who
        PH:Print(("%s will make your %dx %s."):format(who, e.qty, PH.Missing.RecipeName(e.recipe)))
    end
    touch(doc, guid)
end

-- Requests that arrive fresh (posted in the last 10 minutes) and that one of my characters can craft: tell me once.
local announced = {}
local function announce(posterName, list)
    for _, e in pairs(list) do
        local key = (posterName or "?") .. ":" .. e.id
        if not announced[key] and not e.taken and now() - e.t < 600 then
            announced[key] = true
            for _, c in pairs(PH.db.chars) do
                local str = c.known and c.known[e.line]
                local ids = str and Codec.DecodeList(str) or {}
                for _, id in ipairs(ids) do
                    if id == e.recipe then
                        PH:Print(("%s asks for %dx %s - %s can make it (/ph guild)."):format(posterName or "A guildmate",
                            e.qty, PH.Missing.RecipeName(e.recipe), c.name or "you"))
                        return
                    end
                end
            end
        end
    end
end

-- A poster's list arrived (Core/Sync.lua already checked rev, owner and roster). Keeps at most the guild's max.
function Guild.StoreRequests(gkey, guid, rev, data, meta)
    local g = Guild.Data(gkey)
    if not g then return end
    local list = Guild.DecodeRequests(data)
    local doc = { rev = rev, list = list, confirmed = meta.confirmed, via = meta.via, name = meta.name }
    local open = Guild.OpenRequests(doc, gkey)
    for i = Guild.Config(gkey).max + 1, #open do list[open[i].id] = nil end
    g.requests[guid] = doc
    announce(meta.name, list)
    changed(gkey)
end

-- Rows for the board: every open request with its poster. { poster, guid, mine, e, online }
function Guild.Board(gkey)
    local g, rows = Guild.Data(gkey), {}
    if not g then return rows end
    for guid, doc in pairs(g.requests) do
        local mine = PH.db.chars[guid] ~= nil
        local name = mine and PH.db.chars[guid].name or doc.name or PH.Sync.RosterName(guid) or "?"
        for _, e in ipairs(Guild.OpenRequests(doc, gkey)) do
            rows[#rows + 1] = { poster = name, guid = guid, mine = mine, e = e, confirmed = mine or doc.confirmed }
        end
    end
    return rows
end

---------------------------------------------------------------------------
-- Bank needs, bank stock, guild settings ("officer documents")
---------------------------------------------------------------------------
function Guild.EncodeNeeds(bank)
    local parts = { "by=" .. clean(bank.by) }
    local ids = {}
    for id in pairs(bank.needs or {}) do ids[#ids + 1] = id end
    table.sort(ids)
    for _, id in ipairs(ids) do
        local n = bank.needs[id]
        parts[#parts + 1] = ("n=%s.%s.%s"):format(B36(id), B36(n.want or 0), clean(n.note, MAX_NOTE))
    end
    return table.concat(parts, ";")
end

function Guild.DecodeNeeds(s)
    local bank, count = { needs = {} }, 0
    bank.by = s:match("by=([^;]*)")
    for id, want, note in s:gmatch("n=(%w+)%.(%w+)%.([^;]*)") do
        id, want = FROM36(id), FROM36(want)
        if id and want and count < MAX_NEEDS then
            count = count + 1
            bank.needs[id] = { want = math.min(want, 99999), note = note ~= "" and note or nil }
        end
    end
    return bank
end

function Guild.EncodeStock(stock)
    local parts = {}
    for id, n in pairs(stock.counts or {}) do parts[#parts + 1] = B36(id) .. "." .. B36(n) end
    table.sort(parts)
    return ("by=%s;at=%s;c=%s"):format(clean(stock.by), B36(stock.at or 0), table.concat(parts, ","))
end

function Guild.DecodeStock(s)
    local stock = { counts = {} }
    stock.by = s:match("by=([^;]*)")
    stock.at = FROM36(s:match("at=([%w]*)") or "") or 0
    for id, n in (s:match("c=([^;]*)") or ""):gmatch("(%w+)%.(%w+)") do
        id, n = FROM36(id), FROM36(n)
        if id and n then stock.counts[id] = n end
    end
    return stock
end

function Guild.EncodeConfig(c)
    return ("by=%s;d=%s;m=%s;r=%s"):format(clean(c.by), B36(c.days or 0), B36(c.max or 0), B36(c.bankRank or 0))
end

function Guild.DecodeConfig(s)
    local c = { by = s:match("by=([^;]*)") }
    for key, field in pairs({ d = "days", m = "max", r = "bankRank" }) do
        local v = FROM36(s:match(key .. "=([%w]*)") or "")
        local lim = Guild.LIMITS[field]
        if v and v >= lim[1] and v <= lim[2] then c[field] = v end
    end
    return c
end

-- kind: "n" bank needs, "s" bank stock, "k" settings. Returns the stored doc for that kind.
function Guild.OfficerDoc(kind, gkey)
    local g = Guild.Data(gkey)
    if not g then return nil end
    return kind == "n" and g.bank or kind == "s" and g.stock or kind == "k" and g.config or nil
end

function Guild.EncodeOfficer(kind, doc)
    if kind == "n" then return Guild.EncodeNeeds(doc) end
    if kind == "s" then return Guild.EncodeStock(doc) end
    return Guild.EncodeConfig(doc)
end

-- May my client send this kind? Needs and settings: allowed ranks (they relay too). Stock: also whoever counted it.
function Guild.MaySend(kind, doc)
    if Guild.CanEditBank() then return true end
    return kind == "s" and doc and doc.by == (PH.me and PH.me.name)
end

-- An officer document arrived from `sender` (nil when the game hid the sender: then it can't be checked).
-- Returns why it was refused, or nil when stored (or simply not newer).
function Guild.ReceiveOfficer(gkey, kind, rev, data, sender)
    local old = Guild.OfficerDoc(kind, gkey)
    if not old or rev <= (old.rev or 0) then return nil end
    if not sender then return "sender hidden by the game" end
    local doc
    if kind == "n" then doc = Guild.DecodeNeeds(data)
    elseif kind == "s" then doc = Guild.DecodeStock(data)
    elseif kind == "k" then doc = Guild.DecodeConfig(data)
    else return "unknown kind" end
    local allowed = Guild.SenderAllowed(sender) or (kind == "s" and PH.Sync.SameName(sender, doc.by) and PH.Sync.RosterMember(sender))
    if not allowed then return ("%s may not send the guild's %s"):format(sender,
        kind == "n" and "bank needs" or kind == "s" and "bank stock" or "settings") end
    if rev > now() + 300 then return "rev in the future" end
    doc.rev = rev
    local g = Guild.Data(gkey)
    if kind == "n" then g.bank = doc elseif kind == "s" then g.stock = doc else g.config = doc end
    changed(gkey)
    return nil
end

local function touchOfficer(kind, doc)
    doc.rev = math.max((doc.rev or 0) + 1, now())
    doc.by = PH.me and PH.me.name
    PH.Sync.ShareOfficer(kind)
    changed(myGuild())
end

-- Officers: add or change a bank need (want = how many the bank should hold; 0 = accepted, no target). Returns ok, why.
function Guild.SetNeed(itemID, want, note)
    if not Guild.CanEditBank() then return false, "only the guild's top ranks can edit bank needs" end
    local bank = Guild.OfficerDoc("n")
    local count = 0
    for _ in pairs(bank.needs) do count = count + 1 end
    if not bank.needs[itemID] and count >= MAX_NEEDS then return false, "the list is full" end
    bank.needs[itemID] = { want = math.max(0, math.min(99999, math.floor(want or 0))), note = clean(note, MAX_NOTE) }
    if bank.needs[itemID].note == "" then bank.needs[itemID].note = nil end
    touchOfficer("n", bank)
    return true
end

-- Officers: add the built-in accepted-items list (Data/BankList.lua) as "accepted" entries, the category as note.
-- Items already on the list keep their target and note. One change, shared once. Returns added, why.
function Guild.ImportList(list)
    if not Guild.CanEditBank() then return 0, "only the guild's top ranks can edit bank needs" end
    local bank = Guild.OfficerDoc("n")
    if not bank then return 0, "not in a guild" end
    local count, added, full = 0, 0, 0
    for _ in pairs(bank.needs) do count = count + 1 end
    for _, entry in ipairs(list or {}) do
        local id, cat = entry[1], entry[2]
        if not bank.needs[id] then
            if count >= MAX_NEEDS then
                full = full + 1
            else
                bank.needs[id] = { want = 0, note = clean(cat, MAX_NOTE) }
                count, added = count + 1, added + 1
            end
        end
    end
    if added > 0 then touchOfficer("n", bank) end
    return added, full > 0 and ("%d not added: the list is full (%d items)"):format(full, MAX_NEEDS) or nil
end

-- Officers: remove every "accepted" entry (want 0); targets stay. Returns how many were removed.
function Guild.ClearAccepted()
    if not Guild.CanEditBank() then return 0, "only the guild's top ranks can edit bank needs" end
    local bank = Guild.OfficerDoc("n")
    local gone = {}
    for id, n in pairs(bank and bank.needs or {}) do if (n.want or 0) == 0 then gone[#gone + 1] = id end end
    for _, id in ipairs(gone) do bank.needs[id] = nil end
    if #gone > 0 then touchOfficer("n", bank) end
    return #gone
end

function Guild.RemoveNeed(itemID)
    if not Guild.CanEditBank() then return false, "only the guild's top ranks can edit bank needs" end
    local bank = Guild.OfficerDoc("n")
    if not bank.needs[itemID] then return false, "not on the list" end
    bank.needs[itemID] = nil
    touchOfficer("n", bank)
    return true
end

-- GM: change a guild setting (days, max, bankRank). Returns ok, why.
function Guild.SetConfig(field, value)
    if not Guild.IsGM() then return false, "only the Guild Master can change guild settings" end
    local lim = Guild.LIMITS[field]
    value = tonumber(value)
    if not lim or not value or value < lim[1] or value > lim[2] then
        return false, lim and ("%s must be %d to %d"):format(field, lim[1], lim[2]) or "unknown setting"
    end
    local c = Guild.OfficerDoc("k")
    for k, v in pairs(Guild.Config()) do c[k] = c[k] or v end
    c[field] = math.floor(value)
    touchOfficer("k", c)
    return true
end

-- The bank was counted (UI/Bank code): keep counts for the items on the needs list and share them.
function Guild.SetStock(counts)
    local stock, bank = Guild.OfficerDoc("s"), Guild.OfficerDoc("n")
    if not stock then return end
    local kept, same = {}, true
    for id in pairs(bank.needs) do
        kept[id] = counts[id] or 0
        if stock.counts[id] ~= kept[id] then same = false end
    end
    for id in pairs(stock.counts) do if kept[id] == nil then same = false end end
    -- Unchanged counts from a recent count are not sent again (moving items inside the bank fires this often).
    if same and stock.at and now() - stock.at < 3600 then return end
    stock.counts, stock.at = kept, now()
    touchOfficer("s", stock)
end

-- Bank needs as rows: { itemID, want, have (nil = not counted), note }
function Guild.Needs(gkey)
    local bank, stock = Guild.OfficerDoc("n", gkey), Guild.OfficerDoc("s", gkey)
    local rows = {}
    for id, n in pairs(bank and bank.needs or {}) do
        rows[#rows + 1] = { itemID = id, want = n.want, note = n.note, have = stock and stock.counts[id] }
    end
    return rows
end

-- For item tooltips: the bank need of an item and the open requests whose recipe makes it.
function Guild.ForItem(itemID)
    local gkey = myGuild()
    if not gkey or not itemID then return nil end
    local bank, stock = Guild.OfficerDoc("n", gkey), Guild.OfficerDoc("s", gkey)
    local need = bank and bank.needs[itemID]
    local reqs = {}
    for _, row in ipairs(Guild.Board(gkey)) do
        if PH.RecipeOutputs[row.e.recipe] == itemID then reqs[#reqs + 1] = row end
    end
    if not need and #reqs == 0 then return nil end
    return need, need and stock and stock.counts[itemID], reqs
end
