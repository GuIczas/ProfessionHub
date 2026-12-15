-- ProfessionHub: the Known tab: what characters can craft. Decided 2026-12-14: a third tab in the same window;
-- scope buttons "This character" | "My characters" (a "Guild" scope comes with guild sync, and can simply be left
-- off); across characters an "All" profession button lists every profession, grouped under headers, and each row
-- says who knows the recipe.
local _, PH = ...

local UI, Skin = PH.MissingUI, PH.Skin

local view = { key = "known", label = "Known" }
local SCOPES = { { "char", "This character" }, { "mine", "My characters" }, { "guild", "Guild" } }

local function guildKey() return PH.me and PH.me.guild end
local function scope()
    local s = UI.cfg().knownScope or "char"
    if s == "guild" and not guildKey() then s = "mine" end
    return s
end
local function across() return scope() ~= "char" end

-- The records a scope covers: my characters, or the guild (guildmates and my characters in that guild).
local function records()
    if scope() == "guild" then return PH.Sync.Holdings(guildKey()) end
    return PH.db.chars
end

local function itemName(item)
    local name = item and C_Item.GetItemNameByID(item)
    if not name and item then C_Item.RequestLoadItemDataByID(item) end
    return name or (item and ("item " .. item) or "?")
end

-- "Garrak", "Garrak, Zuna", "Garrak +2"
local function whoText(who)
    if #who <= 2 then
        local names = {}
        for i, w in ipairs(who) do names[i] = w.name end
        return table.concat(names, ", ")
    end
    return ("%s +%d"):format(who[1].name, #who - 1)
end

function view.build(_, panel)
    local search = Skin.Input(panel, 200, "Search known recipes")
    search:SetPoint("TOPLEFT", 6, -4)
    search:HookScript("OnTextChanged", function(self)
        local t = self:GetText()
        self.hint:SetShown(t == "")
        view.search = t ~= "" and t:lower() or nil
        PH:Debounce("known-search", 0.2, function() UI:Refresh() end)
    end)

    view.scopeButtons = {}
    for i = #SCOPES, 1, -1 do                             -- laid out from the right edge
        local s = SCOPES[i]
        local b = Skin.Button(panel, s[1] == "guild" and 70 or 112, 22, s[2])
        if i == #SCOPES then b:SetPoint("TOPRIGHT", 0, -4) else b:SetPoint("RIGHT", view.scopeButtons[i + 1], "LEFT", -4, 0) end
        b.key = s[1]
        b:SetScript("OnClick", function(self)
            UI.cfg().knownScope = self.key
            if self.key ~= "char" and not view.search then UI.state.line = 0 end   -- start on "All"
            UI.scrollTop()
            UI:Refresh()
        end)
        view.scopeButtons[i] = b
    end

    local hint = Skin.Text(panel, 11, Skin.C.muted)
    hint:SetPoint("TOPLEFT", 2, -38)
    hint:SetText("Shift-click a recipe to link what it makes in chat")
end

function view.hidesCharacter() return across() end

view.iconProfessions = true                               -- All + icons, like the Guild window

-- Across characters: "All" first, then every profession any of them has recipes in.
function view.professionList(c)
    if not across() then return nil end
    local list = { { line = 0, label = "All" } }
    for _, l in ipairs(PH.Known.LinesOf(records())) do
        list[#list + 1] = { line = l, label = UI.profName(l) }
    end
    return list
end

function view.list(c, line)
    for _, b in ipairs(view.scopeButtons) do
        b:SetSelected(b.key == scope())
        if b.key == "guild" then b:SetEnabled(guildKey() ~= nil) end
    end
    if across() then
        local recs, n = records(), 0
        for _ in pairs(recs) do n = n + 1 end
        local rows, total = PH.Known:Across(recs, line, { search = view.search })
        local empty = view.search and "No character knows a matching recipe"
            or (scope() == "guild" and "No guild data yet: guildmates need ProfessionHub" or "No recipes scanned yet")
        return rows, ("%d recipes  ·  %d characters"):format(total, n), empty
    end
    local rows = PH.Known:List(c, line, { search = view.search })
    local prof = c.profs[line]
    return rows, ("%d known  ·  %d/%d"):format(#rows, prof and prof.rank or 0, prof and prof.max or 0),
        view.search and "No known recipe matches" or "No recipes scanned for this profession yet"
end

local function reagentsText(r)
    local parts = {}
    for i, rg in ipairs(r.reagents) do
        if i > 2 then parts[#parts + 1] = "..." break end
        parts[#parts + 1] = (rg.qty > 1 and (rg.qty .. "x ") or "") .. itemName(rg.itemID)
    end
    return table.concat(parts, ", ")
end

function view.draw(b, r)
    if r.header then
        UI.drawHeader(b, ("|cffe6c066%s|r  |cff8c8c94%d|r"):format(UI.profName(r.line), r.count))
        return
    end
    b.skill:SetText(r.skill or "")
    b.name:SetText(("|cff%s%s|r"):format(UI.DIFFICULTY_COLOR[r.difficulty] or "ffffff", r.name))
    b.badge:Hide()
    -- Across characters the right column says who knows it; for one character, what one craft needs.
    b.source:SetText(r.who and whoText(r.who) or reagentsText(r))
end

function view.tooltip(_, r)
    if r.header then return false end
    GameTooltip:AddLine(r.name)
    if r.yellow and r.gray then
        GameTooltip:AddLine(("Skill-ups until %d (yellow %d)"):format(r.gray, r.yellow), 1, 1, 1)
    end
    if r.who then
        GameTooltip:AddLine(" ")
        GameTooltip:AddLine("Known by:", 1, 0.82, 0)
        for _, w in ipairs(r.who) do
            local mine = PH.db.chars[w.guid] and "  |cff8c8c94(you)|r"
                or w.unconfirmed and ("  |cff8c8c94(unconfirmed%s)|r"):format(w.via and w.via ~= w.name and (", via " .. w.via) or "")
                or ""
            GameTooltip:AddDoubleLine(w.name .. mine, ("%s %d"):format(UI.profName(r.line), w.rank), 1, 1, 1, 0.6, 0.6, 0.6)
        end
    end
    if #r.reagents > 0 then
        GameTooltip:AddLine(" ")
        for _, rg in ipairs(r.reagents) do
            local have = C_Item.GetItemCount(rg.itemID, true)
            GameTooltip:AddDoubleLine(("%dx %s"):format(rg.qty, itemName(rg.itemID)),
                have and have > 0 and ("you have " .. have) or "", 0.9, 0.9, 0.9, 0.6, 0.6, 0.6)
        end
    end
    GameTooltip:AddLine(" ")
    GameTooltip:AddLine("Shift-click: link in chat", 0.4, 0.8, 1)
    if PH.CX.Available() and IsPlayerSpell and IsPlayerSpell(r.id) then
        GameTooltip:AddLine("Alt-click: open in Craft Exchange", 0.4, 0.8, 1)
    end
    UI.modifierHint(r.id)
end

-- Alt-click a recipe this character knows: open it in Craft Exchange's crafting window.
local function knowsIt(r) return IsPlayerSpell and IsPlayerSpell(r.id) end

function view.click(_, r)
    if r.header then return end
    if IsAltKeyDown() and PH.CX.Available() and knowsIt(r) then
        if not PH.CX.OpenCraft(r.line, r.id) then PH:Print("This Craft Exchange can't open recipes (is it up to date?).") end
        return
    end
    if not IsShiftKeyDown() then return end
    local link
    if r.item then
        link = select(2, C_Item.GetItemInfo(r.item))
        if not link then C_Item.RequestLoadItemDataByID(r.item) end
    end
    link = link or (C_Spell.GetSpellLink and C_Spell.GetSpellLink(r.id))
    if link then ChatEdit_InsertLink(link) end
end

UI:RegisterView(view)

PH:Listen("GUILD_UPDATED", function()
    if UI:IsShown() and UI.cfg().tab == "known" and scope() == "guild" then UI:Refresh() end
end)

PH:On("GET_ITEM_INFO_RECEIVED", function()
    if UI:IsShown() and UI.cfg().tab == "known" then PH:Debounce("known-items", 0.5, function() UI:Refresh() end) end
end)
