-- ProfessionHub: the Guild window (decided 2026-12-14): its own window, opened from the minimap button, /ph guild and
-- with the guild bank. Two tabs: Requests (the request board) and Bank needs (what the guild bank should hold).
-- Data and rules live in Core/Guild.lua; this file only draws and calls it.
local _, PH = ...

local Skin = PH.Skin
local GuildUI = {}
PH.GuildUI = GuildUI

local WIDTH, HEIGHT = 560, 540
local ROW_H, ROWS = 20, 18
local LIST_TOP = -92                                        -- row 1: search; row 2: profession icons (Requests tab)
local MAX_PROFS = 12
local f
local state = { tab = 1, mode = "board", selected = nil, rows = {} }
GuildUI.state = state

local function cfg()
    PH.cdb.guildWindow = PH.cdb.guildWindow or {}
    return PH.cdb.guildWindow
end

local function ago(t)
    local d = GetServerTime() - (t or 0)
    if d < 3600 then return ("%d min ago"):format(math.max(1, math.floor(d / 60))) end
    if d < 86400 then return ("%d h ago"):format(math.floor(d / 3600)) end
    return ("%d days ago"):format(math.floor(d / 86400))
end

local function itemInfo(id)
    local get = (C_Item and C_Item.GetItemInfo) or GetItemInfo
    local name, link, quality = get(id)
    if not name and C_Item and C_Item.RequestLoadItemDataByID then C_Item.RequestLoadItemDataByID(id) end
    return name or ("item " .. id), link, quality
end

local function qualityHex(q)
    local c = q and ITEM_QUALITY_COLORS and ITEM_QUALITY_COLORS[q]
    return c and c.hex or "|cffffffff"
end

-- Recipes one of my characters knows: recipeID -> character name.
local function myCrafts()
    local out = {}
    for _, c in pairs(PH.db.chars) do
        for _, str in pairs(c.known or {}) do
            for _, id in ipairs(PH.Codec.DecodeList(str)) do out[id] = out[id] or c.name end
        end
    end
    return out
end

---------------------------------------------------------------------------
-- Lists
---------------------------------------------------------------------------
local function search() return f.search:GetText():lower() end

-- Profession filter (Requests tab, board and New request): 0 = all.
local function line() return cfg().line or 0 end

-- Collapsed groups, per list ("board", "pick", "bank"): group key -> true (folded) or false (open). Remembered across
-- sessions. A group with no saved choice uses defaultFold: the bank tab starts with its categories folded (decided
-- 2026-12-14), "Needed" open; with "Only what I have" every group starts open.
-- "Only what I have" keeps its own fold memory ("bankhave"), starting open, so a fold in the full list never hides
-- the items you could send.
local function listKey()
    if state.tab == 3 then return "cooldowns" end
    return state.tab == 2 and (cfg().haveOnly and "bankhave" or "bank") or state.mode
end
local function collapsedSet()
    cfg().collapsed = cfg().collapsed or {}
    cfg().collapsed[listKey()] = cfg().collapsed[listKey()] or {}
    return cfg().collapsed[listKey()]
end

-- Drop rows under collapsed headers; headers stay and show + or -.
local function defaultFold(r)
    return listKey() == "bank" and r.group ~= "Needed"
end

local function collapse(rows)
    local set, out, hiding = collapsedSet(), {}, false
    for _, r in ipairs(rows) do
        if r.header then
            local v = set[tostring(r.group)]
            if v == nil then v = defaultFold(r) end
            r.collapsed = v and true or false
            hiding = r.collapsed
            out[#out + 1] = r
        elseif not hiding then
            out[#out + 1] = r
        end
    end
    return out
end

local function toggleGroup(r, all)
    local set = collapsedSet()
    if all then
        local fold = not r.collapsed
        for _, h in ipairs(state.allRows or {}) do
            if h.header then set[tostring(h.group)] = fold end
        end
    else
        set[tostring(r.group)] = not r.collapsed
    end
    GuildUI:Refresh()
end
GuildUI.__toggle = toggleGroup                             -- for the offline tester

-- Collapse all (fold = true) or expand all (false) groups of the list on screen.
function GuildUI:FoldAll(fold)
    local set = collapsedSet()
    for _, h in ipairs(state.allRows or {}) do
        if h.header then set[tostring(h.group)] = fold end
    end
    GuildUI:Refresh()
end

local function boardRows()
    local text, crafts = search(), myCrafts()
    local groups = { { title = "Your requests", rows = {} }, { title = "You can make", rows = {} },
        { title = "Other requests", rows = {} } }
    local want = line()
    for _, row in ipairs(PH.Guild.Board()) do
        row.name = PH.Missing.RecipeName(row.e.recipe)
        local match = text == "" or row.name:lower():find(text, 1, true) or row.poster:lower():find(text, 1, true)
        if match and (want == 0 or row.e.line == want) then
            row.crafter = crafts[row.e.recipe]
            local g = row.mine and 1 or row.crafter and 2 or 3
            if not (f.onlyMine:GetChecked() and g == 3) then table.insert(groups[g].rows, row) end
        end
    end
    local out = {}
    for _, g in ipairs(groups) do
        if #g.rows > 0 then
            table.sort(g.rows, function(a, b) return a.e.t > b.e.t end)
            out[#out + 1] = { header = true, group = g.title, text = g.title, count = #g.rows }
            for _, r in ipairs(g.rows) do out[#out + 1] = r end
        end
    end
    return out
end

-- New request: every recipe someone in the guild (or one of my characters) knows.
local function pickRows()
    local gkey = PH.me and PH.me.guild
    if not gkey then return {} end
    local text = search()
    local rows = PH.Known:Across(PH.Sync.Holdings(gkey), line(), { search = text ~= "" and text or nil })
    for _, r in ipairs(rows) do if r.header then r.group = r.line end end
    return rows
end

-- Professions to offer in the filter: any the guild can craft, plus any with an open request.
local function professionLines()
    local gkey = PH.me and PH.me.guild
    if not gkey then return {} end
    local lines, seen = PH.Known.LinesOf(PH.Sync.Holdings(gkey)), {}
    for _, l in ipairs(lines) do seen[l] = true end
    for _, row in ipairs(PH.Guild.Board(gkey)) do
        local l = row.e.line
        if l and l > 0 and not seen[l] then seen[l] = true lines[#lines + 1] = l end
    end
    table.sort(lines, function(a, b) return PH.MissingUI.profName(a) < PH.MissingUI.profName(b) end)
    return lines
end

-- Bank tab: "Needed" (items with a target, short ones first), then accepted items (no target) grouped by their
-- note, in the order of the officers' list (Data/BankList.lua), then the "Also accepted" guide.
-- How many of an item this character holds: bags + bank (the game's own count).
local function mine(id)
    local count = (C_Item and C_Item.GetItemCount) or GetItemCount
    return count and tonumber(count(id, true)) or 0
end

local function needRows()
    local text = search()
    local haveOnly = cfg().haveOnly                         -- "Only what I have", remembered
    local needed, groups, order = {}, {}, {}
    for i, e in ipairs(PH.BankList and PH.BankList.items or {}) do order[e[2]] = order[e[2]] or i end
    for _, r in ipairs(PH.Guild.Needs()) do
        local name, link, quality = itemInfo(r.itemID)
        r.name, r.link, r.quality = name, link, quality
        r.myCount = mine(r.itemID)
        local match = text == "" or name:lower():find(text, 1, true) or (r.note or ""):lower():find(text, 1, true)
        if match and not (haveOnly and r.myCount == 0) then
            if (r.want or 0) > 0 then
                needed[#needed + 1] = r
            else
                local cat = r.note or "Accepted"
                groups[cat] = groups[cat] or {}
                table.insert(groups[cat], r)
            end
        end
    end
    local out = {}
    -- The "Also accepted" guide: plain text on top (kinds of items, not single items), not a group.
    if not haveOnly and text == "" and PH.BankList and #(PH.BankList.guide or {}) > 0 and next(groups) then
        out[#out + 1] = { guide = true, intro = true, id = 0, label = "Also accepted",
            text = "kinds of items, not single items (hover for more):" }
        for i, g in ipairs(PH.BankList.guide) do out[#out + 1] = { guide = true, id = i, label = g[1], text = g[2] } end
    end
    local function add(title, rows)
        if #rows == 0 then return end
        out[#out + 1] = { header = true, group = title, text = title, count = #rows }
        for _, r in ipairs(rows) do out[#out + 1] = r end
    end
    table.sort(needed, function(a, b)
        local ma, mb = a.want - (a.have or 0), b.want - (b.have or 0)
        if (ma > 0) ~= (mb > 0) then return ma > 0 end
        return a.name < b.name
    end)
    add("Needed", needed)
    local cats = {}
    for cat in pairs(groups) do cats[#cats + 1] = cat end
    table.sort(cats, function(a, b)
        local oa, ob = order[a] or math.huge, order[b] or math.huge
        if oa ~= ob then return oa < ob end
        return a < b
    end)
    for _, cat in ipairs(cats) do
        table.sort(groups[cat], function(a, b) return a.name < b.name end)
        add(cat, groups[cat])
    end
    return out
end

-- Cooldowns tab (decided 2026-12-18: a tab in the Guild window): every crafting cooldown of the guild's characters
-- (guildmates with ProfessionHub and my own in this guild), grouped by cooldown; transmutes share one cooldown
-- (category 310), so they are one group. Rows: ready first, then soonest. Times come from synced records.
local CATEGORY_NAMES = { [310] = "Transmutes" }

local function cooldownText(readyAt, now)
    local left = (readyAt or 0) - now
    if left <= 0 then return "|cff40c040ready|r" end
    local h, m = math.floor(left / 3600), math.floor(left % 3600 / 60)
    if h >= 24 then return ("|cffffd100in %dd %dh|r"):format(math.floor(h / 24), h % 24) end
    if h > 0 then return ("|cffffd100in %dh %dm|r"):format(h, m) end
    return ("|cffffd100in %dm|r"):format(math.max(1, m))
end

local function cooldownRows()
    local text, now = search(), GetServerTime()
    local groups, order = {}, {}
    for guid, c in pairs(PH.Sync.Holdings(PH.me and PH.me.guild)) do
        local byGroup = {}
        for id, readyAt in pairs(c.cooldowns or {}) do
            local d = PH.CooldownData[id]
            if d then
                local key = d[3] and ("c" .. d[3]) or ("s" .. id)
                local title = d[3] and CATEGORY_NAMES[d[3]] or PH.Missing.RecipeName(id)
                local e = byGroup[key]
                if not e then
                    e = { title = title, readyAt = readyAt, spells = {} }
                    byGroup[key] = e
                end
                e.readyAt = math.max(e.readyAt, readyAt)          -- a shared cooldown: the same time on each spell
                e.spells[#e.spells + 1] = PH.Missing.RecipeName(id)
            end
        end
        local name = c.name or "?"
        for key, e in pairs(byGroup) do
            local match = text == "" or name:lower():find(text, 1, true) or e.title:lower():find(text, 1, true)
            if match then
                if not groups[key] then groups[key] = { title = e.title, rows = {} } order[#order + 1] = key end
                table.sort(e.spells)
                table.insert(groups[key].rows, { cd = true, id = guid .. key, guid = guid, name = name,
                    mine = PH.db.chars[guid] ~= nil, readyAt = e.readyAt, spells = e.spells, now = now })
            end
        end
    end
    table.sort(order, function(a, b) return groups[a].title < groups[b].title end)
    local out = {}
    for _, key in ipairs(order) do
        local g = groups[key]
        table.sort(g.rows, function(a, b)
            local ra, rb = math.max(0, a.readyAt - now), math.max(0, b.readyAt - now)
            if ra ~= rb then return ra < rb end
            return a.name < b.name
        end)
        local ready = 0
        for _, r in ipairs(g.rows) do if r.readyAt <= now then ready = ready + 1 end end
        out[#out + 1] = { header = true, group = g.title, text = g.title, readyCount = ready, count = #g.rows }
        for _, r in ipairs(g.rows) do out[#out + 1] = r end
    end
    return out
end

GuildUI.__cooldownRows = cooldownRows                     -- for the offline tester
GuildUI.__cooldownText = cooldownText

---------------------------------------------------------------------------
-- Drawing
---------------------------------------------------------------------------
local function drawRow(b, r)
    b.data = r
    b.headerBg:SetShown(r.header and true or false)
    b.sel:SetShown(state.selected ~= nil and state.selected == r.key)
    b.toggle:SetShown(r.header and true or false)
    b.name:SetPoint("LEFT", r.header and 24 or 6, 0)
    if r.header then
        b.toggle:SetTexture(r.collapsed and "Interface\\Buttons\\UI-PlusButton-Up" or "Interface\\Buttons\\UI-MinusButton-Up")
        b.name:SetText("|cffffd100" .. (r.text or PH.MissingUI.profName(r.line)) .. "|r")
        if r.readyCount then
            b.right:SetText(("|cff40c040%d ready|r |cff8c8c94/ %d|r"):format(r.readyCount, r.count))
        else
            b.right:SetText(r.count and ("|cff8c8c94%d|r"):format(r.count) or "")
        end
        return
    end
    if r.cd then
        b.name:SetText(r.name .. (r.mine and "  |cff8c8c94(you)|r" or ""))
        b.right:SetText(cooldownText(r.readyAt, GetServerTime()))
        return
    end
    if state.tab == 1 and state.mode == "pick" then
        local col = PH.MissingUI.DIFFICULTY_COLOR[r.difficulty] or "ffffff"
        b.name:SetText(("|cff%s%s|r"):format(col, r.name))
        local who = {}
        for i, w in ipairs(r.who) do if i <= 3 then who[#who + 1] = w.name end end
        b.right:SetText("|cff8c8c94" .. table.concat(who, ", ") .. (#r.who > 3 and (" +" .. (#r.who - 3)) or "") .. "|r")
    elseif state.tab == 1 then
        b.name:SetText(("%dx %s%s"):format(r.e.qty, r.crafter and "|cff40c040" or "|cffffffff", r.name .. "|r"))
        local status = r.e.taken and ("|cff66ccff taken by %s|r"):format(r.e.taken) or ""
        b.right:SetText(("|cff8c8c94%s|r%s"):format(r.mine and "you" or r.poster, status))
    elseif r.guide then
        b.name:SetText(r.intro and ("|cff66ccff%s|r |cff8c8c94%s|r"):format(r.label, r.text)
            or ("   |cffffd100%s:|r |cffbbbbbb%s|r"):format(r.label, r.text))
        b.right:SetText("")
    else
        local you = (r.myCount or 0) > 0 and ("|cff66ccffyou %d|r   "):format(r.myCount) or ""
        b.name:SetText(qualityHex(r.quality) .. r.name .. "|r")
        if (r.want or 0) == 0 then                            -- accepted, no target: just what the bank has
            b.right:SetText(you .. (r.have == nil and "|cff8c8c94bank ?|r" or ("|cff8c8c94bank|r %d"):format(r.have)))
        else
            local done = r.have and r.have >= r.want
            b.right:SetText(you .. ("|cff8c8c94bank|r %s%s|r / %d"):format(r.have == nil and "|cff8c8c94"
                or done and "|cff40c040" or "|cffff8040", r.have == nil and "?" or tostring(r.have), r.want))
        end
    end
end

function GuildUI:DrawRows()
    if not f then return end
    local rows = state.rows
    FauxScrollFrame_Update(f.scroll, #rows, ROWS, ROW_H)
    local offset = FauxScrollFrame_GetOffset(f.scroll)
    for i = 1, ROWS do
        local b, r = f.rows[i], rows[offset + i]
        if r then
            local ok, err = pcall(drawRow, b, r)
            if not ok then PH:Error(err) end
            b:Show()
        else
            b.data = nil
            b:Hide()
        end
    end
    f.empty:SetShown(#rows == 0)
end

local function rowKey(r)
    if r.header then return nil end
    if r.e then return r.guid .. ":" .. r.e.id end
    if r.cd then return "c" .. r.id end
    if r.itemID then return "i" .. r.itemID end
    if r.guide then return "g" .. r.id end
    return "s" .. (r.id or 0)
end

---------------------------------------------------------------------------
-- The action bar at the bottom: what can be done with the selected row
---------------------------------------------------------------------------
local function hideActions()
    for _, w in ipairs(f.actionWidgets) do w:Hide() end
    f.actionLabel:SetText("")
end

local function button(i, text, fn)
    local b = f.actionButtons[i]
    b:SetText(text)
    b:SetWidth(math.max(70, (b.label and b.label:GetStringWidth() or 60) + 24))
    b:SetScript("OnClick", fn)
    b:Show()
    return b
end

local function selectedRow()
    for _, r in ipairs(state.rows) do
        if not r.header and r.key == state.selected then return r end
    end
end

local function layoutButtons(n)
    local prev
    for i = n, 1, -1 do
        local b = f.actionButtons[i]
        b:ClearAllPoints()
        if prev then b:SetPoint("RIGHT", prev, "LEFT", -4, 0) else b:SetPoint("BOTTOMRIGHT", -12, 34) end
        prev = b
    end
    return prev
end

function GuildUI:UpdateActions()
    hideActions()
    local r = selectedRow()
    if state.tab == 3 then
        f.actionLabel:SetText(r and ("%s: %s"):format(r.name, table.concat(r.spells, ", "))
            or "Crafting cooldowns of guildmates with ProfessionHub and your characters.")
        f.actionLabel:Show()
        return
    end
    if state.tab == 1 and state.mode == "pick" then
        if not r then f.actionLabel:SetText("Pick the recipe you want made.") f.actionLabel:Show() return end
        f.actionLabel:SetText(r.name) f.actionLabel:Show()
        f.qty:Show() f.note:Show()
        button(1, "Post", function()
            local e, why = PH.Guild.Post(r.id, r.line, tonumber(f.qty:GetText()) or 1, f.note:GetText())
            if not e then PH:Print("request not posted: " .. why) return end
            PH:Print(("posted %dx %s on the guild's request board"):format(e.qty, r.name))
            f.note:SetText("")
            state.mode, state.selected = "board", nil
            f.search:SetText("")
            GuildUI:Refresh()
        end)
        local first = layoutButtons(1)
        f.note:ClearAllPoints() f.note:SetPoint("RIGHT", first, "LEFT", -8, 0)
        f.qty:ClearAllPoints() f.qty:SetPoint("RIGHT", f.note, "LEFT", -8, 0)
        return
    end
    if state.tab == 1 then
        if not r then
            f.actionLabel:SetText("Click a request for what you can do with it.") f.actionLabel:Show()
            return
        end
        f.actionLabel:SetText(r.e.note and ("|cffd0d0d0\"" .. r.e.note .. "\"|r") or "") f.actionLabel:Show()
        local me = PH.me and PH.me.name
        if r.mine then
            button(1, "Done", function() PH.Guild.Close(r.e.id) state.selected = nil end)
            button(2, "Cancel", function() PH.Guild.Close(r.e.id) state.selected = nil end)
            layoutButtons(2)
        else
            local n = 0
            if PH.Sync.SameName(r.e.taken, me) then
                n = n + 1 button(n, "Give back", function() PH.Guild.Take(r.guid, r.e.id, true) end)
            elseif not r.e.taken then
                local online = PH.Sync.RosterOnline(r.guid)
                n = n + 1
                local b = button(n, "Take", function()
                    PH.Guild.Take(r.guid, r.e.id, false)
                    PH:Print(("asked %s to give you the request; whisper them to arrange the craft"):format(r.poster))
                end)
                if not online then b:Disable() else b:Enable() end
                b.tip = not online and (r.poster .. " is offline: a request can only be taken while its poster is online") or nil
            end
            n = n + 1
            button(n, "Whisper", function()
                if ChatFrame_SendTell then ChatFrame_SendTell(r.poster) end
            end).tip = nil
            layoutButtons(n)
        end
        return
    end
    -- Bank needs: officers edit, everyone else reads
    if not PH.Guild.CanEditBank() then
        f.actionLabel:SetText(("Only guild ranks up to %d (0 = Guild Master) edit this list."):format(PH.Guild.Config().bankRank))
        f.actionLabel:Show()
        return
    end
    f.item:Show() f.qty:Show() f.note:Show()
    local n = 1
    button(1, "Save", function()
        local id = Skin.FieldItemID(f.item)
        if not id then PH:Print("shift-click an item into the item box first") return end
        local ok, why = PH.Guild.SetNeed(id, tonumber(f.qty:GetText()) or 0, f.note:GetText())   -- empty = accepted
        if not ok then PH:Print(why) return end
        state.selected = "i" .. id
    end)
    if r then
        n = 2
        button(2, "Remove", function()
            PH.Guild.RemoveNeed(r.itemID)
            state.selected = nil
            f.item:SetText("") f.qty:SetText("") f.note:SetText("")
        end)
    end
    local first = layoutButtons(n)
    f.note:ClearAllPoints() f.note:SetPoint("RIGHT", first, "LEFT", -8, 0)
    f.qty:ClearAllPoints() f.qty:SetPoint("RIGHT", f.note, "LEFT", -8, 0)
    f.item:ClearAllPoints() f.item:SetPoint("RIGHT", f.qty, "LEFT", -8, 0)
end

-- The profession row: shown on the Requests tab; the chosen one is lit, All when none is.
function GuildUI:UpdateProfessions()
    local show = state.tab == 1
    f.allProfs:SetShown(show)
    local lines = show and professionLines() or {}
    local chosen = line()
    local listed = false
    for i, b in ipairs(f.profButtons) do
        local l = lines[i]
        if l then
            b.line = l
            b.icon:SetTexture(PH.MissingUI.PROFESSION_ICONS[l] or "Interface\\Icons\\INV_Misc_QuestionMark")
            b.ring:SetShown(l == chosen)
            b.icon:SetDesaturated(chosen ~= 0 and l ~= chosen)
            if l == chosen then listed = true end
            b:Show()
        else
            b:Hide()
        end
    end
    f.allProfs:SetSelected(chosen == 0 or not listed)
    if show and chosen ~= 0 and not listed then             -- the saved choice is gone (no recipes, no requests)
        cfg().line = 0
        PH:After(0, function() GuildUI:Refresh() end)
    end
end

---------------------------------------------------------------------------
-- Refresh
---------------------------------------------------------------------------
function GuildUI:Refresh()
    if not f or not f:IsShown() then return end
    local gkey = PH.me and PH.me.guild
    f:SetTitle(gkey and ("Guild - " .. gkey:gsub("%-$", "")) or "Guild (not in a guild)")
    for i, t in ipairs(f.tabs) do t:SetSelected(i == state.tab) end
    local cfgG = PH.Guild.Config()
    f.newButton:SetShown(state.tab == 1)
    f.onlyMine:SetShown(state.tab == 1 and state.mode == "board")
    f.haveOnly:SetShown(state.tab == 2)
    f.haveOnly:SetChecked(cfg().haveOnly)
    f.newButton:SetText(state.mode == "pick" and "Back" or "New request")
    f.search.hint:SetText(state.tab == 3 and "Search names" or state.tab == 2 and "Search items"
        or state.mode == "pick" and "Search recipes" or "Search requests")
    local ok, rows = pcall(function()
        if not gkey then return {} end
        if state.tab == 2 then return needRows() end
        if state.tab == 3 then return cooldownRows() end
        return state.mode == "pick" and pickRows() or boardRows()
    end)
    if not ok then PH:Error(rows) rows = {} end
    for _, r in ipairs(rows) do r.key = rowKey(r) end
    state.allRows = rows
    rows = collapse(rows)
    state.rows = rows
    local headers = false
    for _, r in ipairs(rows) do if r.header then headers = true break end end
    f.fold:SetShown(headers)
    GuildUI:UpdateProfessions()
    if state.tab == 1 and state.mode == "board" then
        f.footer:SetText(("Requests expire after %d days  -  up to %d open per player"):format(cfgG.days, cfgG.max))
        f.empty:SetText(gkey and "No open requests. Click New request to ask the guild for a craft." or "Not in a guild.")
    elseif state.tab == 3 then
        f.footer:SetText("Times as last shared: a guildmate's cooldown updates when they are online")
        f.empty:SetText("No crafting cooldowns known yet (transmutes, Mooncloth...).")
    elseif state.tab == 1 then
        f.footer:SetText("Recipes known by guildmates with ProfessionHub and your characters")
        f.empty:SetText("No recipe matches. Guildmates' recipes appear once they use ProfessionHub.")
    else
        local stock = PH.Guild.OfficerDoc("s")
        f.footer:SetText(stock and stock.at and stock.at > 0 and ("Bank counted by %s, %s"):format(stock.by or "?", ago(stock.at))
            or "Bank not counted yet: open the guild bank once")
        f.empty:SetText(PH.Guild.CanEditBank() and "Nothing on the list. Shift-click an item into the item box below and Save."
            or "The guild has not listed any bank needs yet.")
    end
    GuildUI:DrawRows()
    GuildUI:UpdateActions()
end

---------------------------------------------------------------------------
-- Build
---------------------------------------------------------------------------
local function onRowClick(b, button)
    local r = b.data
    if not r then return end
    if r.header then
        if button == "LeftButton" then toggleGroup(r, IsShiftKeyDown()) end
        return
    end
    if IsModifiedClick and IsModifiedClick("CHATLINK") then
        local link = r.link or (r.e and PH.RecipeOutputs[r.e.recipe] and select(2, itemInfo(PH.RecipeOutputs[r.e.recipe])))
        if link and ChatEdit_InsertLink then ChatEdit_InsertLink(link) end
        return
    end
    if r.guide then return end
    if IsAltKeyDown() and PH.CX.Available() then           -- Craft Exchange: a request's crafts, a bank need's items
        local entries, list
        if state.tab == 2 and r.itemID then
            local short = (r.want or 0) - (r.have or 0)
            entries, list = { { item = r.itemID, count = short > 0 and short or 1 } }, "Guild bank"
        elseif r.e and r.e.recipe then
            entries, list = { { recipe = r.e.recipe, crafts = r.e.qty or 1 } }, "Guild requests"
        end
        if entries then
            local added, name = PH.CX.Add(entries, list, { open = true })
            PH:Print(added and ("Added %s to Craft Exchange's \"%s\" list."):format(r.name, name)
                or "Craft Exchange couldn't take it (is it up to date?).")
            return
        end
    end
    state.selected = (state.selected == r.key) and nil or r.key
    if state.tab == 2 and state.selected and PH.Guild.CanEditBank() then
        f.item:SetText(r.name) f.item.link, f.item.linkName = r.link or ("|Hitem:" .. r.itemID .. "|h[" .. r.name .. "]|h"), r.name
        f.qty:SetText((r.want or 0) > 0 and tostring(r.want) or "") f.note:SetText(r.note or "")
    end
    GuildUI:DrawRows()
    GuildUI:UpdateActions()
end

local function onRowEnter(b)
    local r = b.data
    if not r then return end
    b.hover:Show()
    GameTooltip:SetOwner(b, "ANCHOR_RIGHT")
    if r.header then
        GameTooltip:AddLine(r.text or PH.MissingUI.profName(r.line))
        GameTooltip:AddLine(r.collapsed and "Click: expand" or "Click: collapse", 0.4, 0.8, 1)
        GameTooltip:AddLine("Shift-click: collapse or expand all", 0.4, 0.8, 1)
        GameTooltip:Show()
        return
    end
    if r.cd then
        GameTooltip:AddLine(r.name .. (r.mine and " (you)" or ""))
        GameTooltip:AddLine(cooldownText(r.readyAt, GetServerTime()), 1, 1, 1)
        for _, sp in ipairs(r.spells) do GameTooltip:AddLine("  " .. sp, 0.9, 0.9, 0.9) end
        GameTooltip:Show()
        return
    end
    if state.tab == 2 and r.guide then
        GameTooltip:AddLine(r.label)
        GameTooltip:AddLine(r.text, 1, 1, 1, true)
        if r.intro then
            for _, g in ipairs(PH.BankList.guide) do GameTooltip:AddLine(g[1] .. ": " .. g[2], 1, 1, 1, true) end
        else
            GameTooltip:AddLine("Also accepted: kinds of items, not single items", 0.6, 0.6, 0.6, true)
        end
        GameTooltip:Show()
        return
    end
    if state.tab == 2 then
        if C_Item and GameTooltip.SetItemByID then GameTooltip:SetItemByID(r.itemID) else GameTooltip:SetHyperlink("item:" .. r.itemID) end
        if r.note then GameTooltip:AddLine(" ") GameTooltip:AddLine(r.note, 1, 1, 1, true) end
        if PH.CX.Available() then GameTooltip:AddLine("Alt-click: add to a Craft Exchange shopping list", 0.4, 0.8, 1) end
    elseif state.mode == "pick" then
        GameTooltip:AddLine(r.name)
        GameTooltip:AddLine("Known by:", 1, 0.82, 0)
        for _, w in ipairs(r.who) do GameTooltip:AddLine("  " .. w.name, 1, 1, 1) end
    else
        GameTooltip:AddLine(("%dx %s"):format(r.e.qty, r.name))
        GameTooltip:AddLine(("Requested by %s, %s"):format(r.mine and "you" or r.poster, ago(r.e.t)), 1, 1, 1)
        if r.e.note then GameTooltip:AddLine(r.e.note, 0.9, 0.9, 0.9, true) end
        if r.e.taken then GameTooltip:AddLine("Taken by " .. r.e.taken, 0.4, 0.8, 1) end
        if r.crafter then GameTooltip:AddLine(r.crafter .. " can make it", 0.25, 0.75, 0.25) end
        if not r.confirmed then GameTooltip:AddLine("unconfirmed: relayed by a guildmate", 0.55, 0.55, 0.6) end
        if PH.CX.Available() then GameTooltip:AddLine("Alt-click: add the crafts to a Craft Exchange shopping list", 0.4, 0.8, 1) end
    end
    GameTooltip:Show()
end

local function build()
    f = Skin.Window("ProfessionHubGuildFrame", WIDTH, HEIGHT)
    tinsert(UISpecialFrames, "ProfessionHubGuildFrame")
    f:SetIcon("Interface\\Icons\\INV_Misc_Bag_10")
    local function stopDrag()
        f:StopMovingOrSizing()
        local left, top = f:GetLeft(), f:GetTop()
        if left and top then cfg().pos = { x = left, y = top } end
    end
    for _, region in ipairs({ f, f.dragHandle }) do
        region:RegisterForDrag("LeftButton")
        region:SetScript("OnDragStart", function() f:StartMoving() end)
        region:SetScript("OnDragStop", stopDrag)
    end
    f:SetScript("OnHide", function() f:StopMovingOrSizing() end)

    f.tabs = Skin.Tabs(f, { "Requests", "Bank needs", "Cooldowns" })
    for i, t in ipairs(f.tabs) do
        t:SetScript("OnClick", function()
            state.tab, state.selected, state.mode = i, nil, "board"
            f.search:SetText("")
            GuildUI:Refresh()
        end)
    end

    f.search = Skin.Input(f, 210, "Search")
    f.search:SetPoint("TOPLEFT", Skin.blizzard and 66 or 14, -32)
    f.search:HookScript("OnTextChanged", function() GuildUI:Refresh() end)
    f.newButton = Skin.Button(f, 110, 22, "New request")
    f.newButton:SetPoint("TOPRIGHT", -12, -30)
    f.newButton:SetScript("OnClick", function()
        state.mode = state.mode == "pick" and "board" or "pick"
        state.selected = nil
        f.search:SetText("")
        GuildUI:Refresh()
    end)
    f.onlyMine = Skin.Check(f, "Only ones I can make")
    f.onlyMine:SetPoint("LEFT", f.search, "RIGHT", 12, 0)
    f.onlyMine.onChange = function() GuildUI:Refresh() end
    f.haveOnly = Skin.Check(f, "Only what I have")
    f.haveOnly:SetPoint("LEFT", f.search, "RIGHT", 12, 0)
    f.haveOnly.onChange = function(on) cfg().haveOnly = on or nil GuildUI:Refresh() end
    f.haveOnly:Hide()

    -- Bottom right: collapse / expand every group of the list on screen
    f.fold = Skin.FoldButtons(f, function(fold) GuildUI:FoldAll(fold) end)
    f.fold:SetPoint("BOTTOMRIGHT", -12, 6)

    -- Row 2: profession filter (All + one icon per profession)
    f.allProfs = Skin.Button(f, 46, 24, "All")
    f.allProfs:SetPoint("TOPLEFT", Skin.blizzard and 64 or 12, -60)
    f.allProfs:SetScript("OnClick", function() cfg().line = 0 state.selected = nil GuildUI:Refresh() end)
    f.profButtons = {}
    for i = 1, MAX_PROFS do
        local b = CreateFrame("Button", nil, f)
        b:SetSize(24, 24)
        b:SetPoint("LEFT", i == 1 and f.allProfs or f.profButtons[i - 1], "RIGHT", i == 1 and 8 or 4, 0)
        b.icon = b:CreateTexture(nil, "ARTWORK")
        b.icon:SetAllPoints()
        b.icon:SetTexCoord(0.07, 0.93, 0.07, 0.93)
        b:SetHighlightTexture("Interface\\Buttons\\ButtonHilight-Square", "ADD")
        b.ring = b:CreateTexture(nil, "OVERLAY")
        b.ring:SetPoint("TOPLEFT", -3, 3)
        b.ring:SetPoint("BOTTOMRIGHT", 3, -3)
        b.ring:SetTexture("Interface\\Buttons\\CheckButtonHilight")
        b.ring:SetBlendMode("ADD")
        b:SetScript("OnClick", function(self)
            cfg().line = (cfg().line == self.line) and 0 or self.line
            state.selected = nil
            GuildUI:Refresh()
        end)
        b:SetScript("OnEnter", function(self)
            GameTooltip:SetOwner(self, "ANCHOR_TOP")
            GameTooltip:AddLine(PH.MissingUI.profName(self.line))
            GameTooltip:AddLine("Click: only this profession (again: all)", 0.4, 0.8, 1)
            GameTooltip:Show()
        end)
        b:SetScript("OnLeave", function() GameTooltip:Hide() end)
        f.profButtons[i] = b
    end

    local listBg = Skin.ListArea(f, LIST_TOP + 4)
    listBg:SetPoint("BOTTOMRIGHT", -6, 64)
    f.scroll = CreateFrame("ScrollFrame", "ProfessionHubGuildScroll", f, "FauxScrollFrameTemplate")
    f.scroll:SetPoint("TOPLEFT", 12, LIST_TOP)
    f.scroll:SetPoint("BOTTOMRIGHT", -32, 70)
    f.scroll:SetScript("OnVerticalScroll", function(self, delta)
        FauxScrollFrame_OnVerticalScroll(self, delta, ROW_H, function() GuildUI:DrawRows() end)
    end)
    local bar = Skin.Scrollbar(f.scroll)
    local function wheel(_, delta) if bar then bar:SetValue(bar:GetValue() - delta * ROW_H * 3) end end

    f.rows = {}
    for i = 1, ROWS do
        local b = CreateFrame("Button", nil, f)
        b:SetSize(WIDTH - 50, ROW_H)
        b:SetPoint("TOPLEFT", 12, LIST_TOP - (i - 1) * ROW_H)
        b.headerBg = Skin.Texture(b, "BACKGROUND", { 1, 0.82, 0, 0.06 })
        b.headerBg:SetAllPoints()
        b.sel = Skin.Texture(b, "BACKGROUND", { 0.3, 0.6, 1, 0.18 })
        b.sel:SetAllPoints()
        b.hover = Skin.RowHighlight(b)
        b.toggle = b:CreateTexture(nil, "ARTWORK")
        b.toggle:SetSize(14, 14)
        b.toggle:SetPoint("LEFT", 5, 0)
        b.toggle:Hide()
        b.right = Skin.Text(b, 11, Skin.C.muted)
        b.right:SetPoint("RIGHT", -6, 0)
        b.right:SetJustifyH("RIGHT")
        b.right:SetWordWrap(false)
        b.name = Skin.Text(b, 12)
        b.name:SetPoint("LEFT", 6, 0)
        b.name:SetPoint("RIGHT", b.right, "LEFT", -8, 0)
        b.name:SetJustifyH("LEFT")
        b.name:SetWordWrap(false)
        b:EnableMouseWheel(true)
        b:SetScript("OnMouseWheel", wheel)
        b:SetScript("OnEnter", onRowEnter)
        b:SetScript("OnLeave", function(self) self.hover:Hide() GameTooltip:Hide() end)
        b:SetScript("OnClick", onRowClick)
        f.rows[i] = b
    end
    f.empty = Skin.Text(f, 12, Skin.C.muted)
    f.empty:SetWidth(WIDTH - 80)
    f.empty:SetWordWrap(true)
    f.empty:SetPoint("TOP", listBg, "TOP", 0, -30)

    -- Action bar
    f.actionLabel = Skin.Text(f, 12)
    f.actionLabel:SetPoint("BOTTOMLEFT", 14, 38)
    f.actionLabel:SetWidth(WIDTH - 260)
    f.actionLabel:SetJustifyH("LEFT")
    f.actionLabel:SetWordWrap(false)
    f.item = Skin.Field(f, 150, "Shift-click an item")
    f.qty = Skin.Field(f, 40, "Qty", true)
    f.note = Skin.Field(f, 140, "Note (optional)")
    f.note:SetMaxLetters(60)
    f.actionButtons = {}
    for i = 1, 3 do
        local b = Skin.Button(f, 80, 22, "")
        b:HookScript("OnEnter", function(self)
            if self.tip then GameTooltip:SetOwner(self, "ANCHOR_TOP") GameTooltip:AddLine(self.tip, 1, 1, 1, true) GameTooltip:Show() end
        end)
        b:HookScript("OnLeave", function() GameTooltip:Hide() end)
        f.actionButtons[i] = b
    end
    f.actionWidgets = { f.actionLabel, f.item, f.qty, f.note, f.actionButtons[1], f.actionButtons[2], f.actionButtons[3] }

    f.footer = Skin.Text(f, 11, Skin.C.muted)
    f.footer:SetPoint("BOTTOMLEFT", 14, 8)
    f:Hide()                                               -- a new frame starts shown; Toggle decides
end

local function ensure()
    if not f and not PH:Safe(build) then
        if f then f:Hide() end
        f = nil
        return false
    end
    return true
end

local function place()
    f:ClearAllPoints()
    local pos = cfg().pos
    if type(pos) == "table" and pos.x and pos.y and pos.x >= 0 and pos.x < UIParent:GetWidth() - 40
        and pos.y > 40 and pos.y <= UIParent:GetHeight() then
        f:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", pos.x, pos.y)
    else
        f:SetPoint("CENTER", 200, 0)
    end
end

-- tab: 1 Requests, 2 Bank needs (nil keeps the last).
function GuildUI:Toggle(tab)
    if not ensure() then return end
    if f:IsShown() and (not tab or tab == state.tab) then f:Hide() return end
    if tab then state.tab, state.mode, state.selected = tab, "board", nil end
    state.openedByBank = false
    place()
    f:Show()
    GuildUI:Refresh()
end

function GuildUI:Show(tab)
    if not ensure() then return end
    if tab then state.tab, state.mode, state.selected = tab, "board", nil end
    place()
    f:Show()
    GuildUI:Refresh()
end

-- Opened with the guild bank (Bank needs tab); closed with it unless the player opened it themselves.
function GuildUI:OpenForBank()
    if f and f:IsShown() then return end
    GuildUI:Show(2)
    state.openedByBank = true
end

function GuildUI:CloseForBank()
    if f and f:IsShown() and state.openedByBank then f:Hide() end
    state.openedByBank = false
end

local function refreshSoon() PH:Debounce("guild-window", 0.2, function() GuildUI:Refresh() end) end

-- The Cooldowns tab counts down: redraw its times once a minute while it is on screen.
local function tick()
    if f and f:IsShown() and state.tab == 3 then GuildUI:DrawRows() end
    PH:After(60, tick)
end
PH:On("PLAYER_LOGIN", function() PH:After(60, tick) end)
PH:Listen("GUILD_LISTS_UPDATED", refreshSoon)
PH:Listen("GUILD_UPDATED", refreshSoon)
PH:On("GUILD_ROSTER_UPDATE", refreshSoon)
PH:On("GET_ITEM_INFO_RECEIVED", function() if f and f:IsShown() and state.tab == 2 then refreshSoon() end end)
