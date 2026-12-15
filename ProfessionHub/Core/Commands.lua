-- ProfessionHub: slash commands. Subcommands register themselves with PH:Command().
local _, PH = ...

local commands, order = {}, {}

function PH:Command(name, help, fn)
    commands[name] = { help = help, fn = fn }
    table.insert(order, name)
end

PH:Command("help", "list commands", function()
    for _, name in ipairs(order) do
        if commands[name].help then PH:Print("/ph " .. name .. " - " .. commands[name].help) end
    end
end)

PH:Command("status", "show version, schema and stored characters", function()
    local db = PH.db
    local chars, guilds = 0, 0
    for _ in pairs(db.chars) do chars = chars + 1 end
    for _ in pairs(db.guilds) do guilds = guilds + 1 end
    local recipes = 0
    for _ in pairs(PH.RecipeOutputs or {}) do recipes = recipes + 1 end
    PH:Print(("v%s, schema %s, %d characters, %d guilds, %d recipes in data%s"):format(
        PH.version, tostring(db.schema), chars, guilds, recipes, PH.disabled and ", READ-ONLY" or ""))
end)

local function profName(line)
    return C_TradeSkillUI.GetTradeSkillDisplayName(line) or ("skill " .. line)
end

local function duration(s)
    local d, h, m = math.floor(s / 86400), math.floor(s % 86400 / 3600), math.floor(s % 3600 / 60)
    if d > 0 then return ("%dd %dh"):format(d, h) end
    if h > 0 then return ("%dh %dm"):format(h, m) end
    return ("%dm"):format(math.max(m, 1))
end

PH:Command("alts", "list your characters' professions, recipe counts and cooldowns", function()
    local now = GetServerTime()
    for _, c in pairs(PH.db.chars) do
        local parts = {}
        for line, p in pairs(c.profs or {}) do
            local n = #PH.Codec.DecodeList(c.known[line])
            local spec = p.spec and (" " .. (C_Spell.GetSpellName(p.spec) or p.spec)) or ""
            parts[#parts + 1] = ("%s %d/%d, %d recipes%s"):format(profName(line), p.rank or 0, p.max or 0, n, spec)
        end
        local who = (c.realm and c.realm ~= "") and (c.name .. "-" .. c.realm) or (c.name or "?")
        PH:Print(("%s (rev %d): %s"):format(who, c.rev or 0,
            #parts > 0 and table.concat(parts, "; ") or "no professions"))
        for id, readyAt in pairs(c.cooldowns or {}) do
            local name = C_Spell.GetSpellName(id) or id
            PH:Print(("   %s: %s"):format(name, readyAt <= now and "|cff40ff40ready|r" or duration(readyAt - now)))
        end
    end
end)

-- A file that fails to load never reaches our error reporting; name the culprit instead of failing silently.
local function openWindow(tab)
    if not PH.Skin then PH:Print("UI/Skin.lua did not load: restart the game client (a /reload misses new files)") return end
    if not PH.MissingUI then PH:Print("UI/MissingWindow.lua did not load") return end
    if not PH.Route then PH:Print("Core/Route.lua did not load: restart the game client") return end
    local ui = PH.MissingUI
    if not (ui.views.route and ui.views.known) then PH:Print("UI/RouteView.lua or UI/KnownView.lua did not load") return end
    ui:Toggle(tab)
end

PH:Command("missing", "open the window on Missing recipes (/ph alone opens it on the last tab)", function()
    openWindow("missing")
end)
PH:Command("route", "open the window on the leveling Route", function() openWindow("route") end)
PH:Command("known", "open the window on Known recipes (what a character can craft)", function() openWindow("known") end)
PH:Command("window", nil, function() openWindow(nil) end)

PH:Command("scan", "rescan this character now (open a profession window for the exact list)", function()
    PH.Scan:Full("manual")
    PH.Scan:Window()
    PH:Print(("scanned, rev %d"):format(PH.me and PH.me.rev or 0))
end)

SLASH_PROFESSIONHUB1 = "/ph"
SLASH_PROFESSIONHUB2 = "/professionhub"
SlashCmdList.PROFESSIONHUB = function(msg)
    local name, rest = (msg or ""):match("^%s*(%S*)%s*(.-)%s*$")
    local cmd = commands[(name ~= "" and name or "window"):lower()]
    if not cmd then
        PH:Print("unknown command '" .. name .. "'. Try /ph help")
        return
    end
    PH:Safe(cmd.fn, rest)
end

-- Guild sync (Core/Sync.lua)
PH:Command("sync", "compare guild data with online guildmates now", function()
    if PH.Sync:SendDigest() then PH:Print("asked guildmates to compare data") else PH:Print("not in a guild") end
end)

PH:Command("log", "show the last guild sync events (also saved for troubleshooting)", function()
    local log = PH.db.syncLog or {}
    if #log == 0 then PH:Print("sync log is empty") return end
    for i = math.max(1, #log - 19), #log do PH:Print(log[i]) end
end)

PH:Command("interval", "minutes between automatic guild syncs (5-120, 0 = off)", function(rest)
    rest = (rest or ""):match("^%s*(.-)%s*$")
    if rest == "" then
        local s = PH.db.settings.syncInterval or 1800
        PH:Print(s > 0 and ("automatic guild sync every %d minutes"):format(s / 60) or "automatic guild sync is off")
        PH:Print("change it with /ph interval <minutes> (5-120, 0 = off)")
        return
    end
    if not tonumber(rest) then PH:Print("usage: /ph interval <minutes> (5-120, 0 = off)") return end
    local s = PH.Sync:SetInterval(rest)
    PH:Print(s > 0 and ("automatic guild sync every %d minutes"):format(s / 60)
        or "automatic guild sync is off (login sync and instant updates still run)")
end)

PH:Command("push", "send all your characters in this guild to guildmates now", function()
    local n = PH.Sync:PushMine()
    PH:Print(n > 0 and ("sending %d of your characters"):format(n) or "not in a guild")
end)

PH:Command("who", "who in the guild can craft <recipe>", function(text)
    local gkey = PH.me and PH.me.guild
    if not gkey then PH:Print("not in a guild") return end
    text = (text or ""):lower():gsub("^%s+", ""):gsub("%s+$", "")
    if text == "" then PH:Print("usage: /ph who <part of a recipe name>") return end
    local rows, total = PH.Known:Across(PH.Sync.Holdings(gkey), 0, { search = text })
    local shown = 0
    for _, r in ipairs(rows) do
        if not r.header and shown < 10 then
            local names = {}
            for i, w in ipairs(r.who) do names[i] = w.name end
            PH:Print(("%s: %s"):format(r.name, table.concat(names, ", ")))
            shown = shown + 1
        end
    end
    if total == 0 then PH:Print("nobody in the guild data knows a recipe matching \"" .. text .. "\"")
    elseif total > shown then PH:Print(("...and %d more: open /ph known, Guild"):format(total - shown)) end
end)

PH:Command("bank", "Bank needs tab; officers: /ph bank import (the guild's accepted-items list), /ph bank clear (remove accepted items)", function(rest)
    rest = (rest or ""):lower():match("^%s*(.-)%s*$")
    if rest == "import" then
        local list = PH.BankList and PH.BankList.items or {}
        local added, why = PH.Guild.ImportList(list)
        if added == 0 and why and not why:find("not added") then PH:Print(why) return end
        PH:Print(("added %d of %d accepted items to the guild bank list (%d were already on it)%s"):format(
            added, #list, #list - added - (why and tonumber(why:match("^(%d+)")) or 0), why and ("; " .. why) or ""))
        PH.GuildUI:Show(2)
    elseif rest == "clear" then
        local removed, why = PH.Guild.ClearAccepted()
        if why then PH:Print(why) return end
        PH:Print(("removed %d accepted items (items with a target stay)"):format(removed))
    else
        PH.GuildUI:Show(2)
    end
end)

PH:Command("guild", "open the Guild window (requests, bank needs); /ph guild status: sync status", function(rest)
    rest = (rest or ""):lower()
    if rest == "bank" then PH.GuildUI:Toggle(2) return end
    if rest ~= "status" then PH.GuildUI:Toggle(rest == "requests" and 1 or nil) return end
    local gkey = PH.me and PH.me.guild
    if not gkey then PH:Print("not in a guild") return end
    local members, mine = 0, 0
    for guid in pairs(PH.Sync.Holdings(gkey)) do
        if PH.db.chars[guid] then mine = mine + 1 else members = members + 1 end
    end
    local st = PH.Sync.stats
    PH:Print(("%s: %d guildmates' characters, %d of yours shared; this session sent %d, heard %d messages, got %d records%s"):format(
        gkey, members, mine, st.sent, st.heard, st.records,
        st.lastHeard and (", last heard " .. date("%H:%M", st.lastHeard)) or ""))
    local roster = PH.Sync.ReadRoster()
    PH:Print(("checks: roster %s; refused %d records%s; reclaimed mine %d times; dropped %d who left"):format(
        roster.complete and "on" or "off (roster not fully readable)", st.rejected,
        PH.Sync.lastRejected and (", last: " .. PH.Sync.lastRejected) or "", st.reclaimed, st.pruned))
    local versions = {}
    for name, v in pairs(PH.Sync.versions) do versions[#versions + 1] = name .. " " .. v end
    table.sort(versions)
    PH:Print(("versions: you %s%s"):format(tostring(PH.version),
        #versions > 0 and ("; " .. table.concat(versions, ", ")) or " (no other version heard yet this session)"))
end)

PH:Command("gm", "Guild Master: /ph gm days|max|bankrank <n> (request expiry, open requests per player, ranks that edit bank needs)", function(rest)
    local field, value = (rest or ""):lower():match("^(%a+)%s+(%d+)$")
    local map = { days = "days", max = "max", bankrank = "bankRank" }
    local c = PH.Guild.Config()
    if not field then
        PH:Print(("guild settings: requests expire after %d days, %d open per player, bank needs edited by ranks 0-%d")
            :format(c.days, c.max, c.bankRank))
        PH:Print("Guild Master: /ph gm days <1-30>, /ph gm max <1-20>, /ph gm bankrank <0-9> (0 = Guild Master only)")
        return
    end
    if not map[field] then PH:Print("unknown setting: use days, max or bankrank") return end
    local ok, why = PH.Guild.SetConfig(map[field], value)
    PH:Print(ok and ("%s set to %s for the whole guild"):format(field, value) or why)
end)

PH:Command("cx", "Craft Exchange link: /ph cx on|off (when both addons are installed)", function(rest)
    local arg = (rest or ""):lower():match("^%s*(%a*)")
    if arg == "on" or arg == "off" then PH.CX.SetEnabled(arg == "on") end
    local installed = type(_G.CraftExchangeAPI) == "table"
    PH:Print(("Craft Exchange link: %s%s"):format(PH.db.settings.craftExchange ~= false and "on" or "off",
        installed and (" (Craft Exchange API version %s)"):format(tostring(_G.CraftExchangeAPI.version))
            or " (Craft Exchange is not installed)"))
end)

PH:Command("minimap", "show or hide the minimap button", function()
    local show = PH.db.settings.minimapHidden == true
    PH.SetMinimapButton(show)
    PH:Print(show and "minimap button shown" or "minimap button hidden (/ph minimap brings it back)")
end)
