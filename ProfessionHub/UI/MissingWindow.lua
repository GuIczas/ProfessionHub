-- ProfessionHub: the main window. Tabs Missing | Route | Known (decided 2026-12-14) share the character and
-- profession pickers and one scrolling list; each tab is a "view" that turns PH data into rows and draws them.
-- No game logic here, so the look can be swapped by rewriting UI files alone.
-- Look: the game's own (UI/Skin.lua, decided 2026-12-14). Placement A (2026-12-13) = a free window from /ph, which also docks beside
-- the profession window through a "Missing recipes" button under it (next to Craft Exchange's).
local _, PH = ...

local UI = {}
PH.MissingUI = UI
local Skin = PH.Skin

local WIDTH, HEIGHT = 600, 580
local ROWS, ROW_H = 20, 20
local LIST_TOP = -124
local CONTROLS_TOP = -62                                  -- each view's own controls sit between y -62 and -118

local f                                                   -- the frame, built on first open
local rows = {}                                           -- display list of the active view
local state = { guid = nil, line = nil, docked = false }
UI.state = state
UI.views, UI.viewOrder = {}, {}

local function cfg()
    PH.cdb.missing = PH.cdb.missing or { learnableOnly = false, dockOpen = false }
    return PH.cdb.missing
end
UI.cfg = cfg

-- Portrait icons by skill line.
UI.PROFESSION_ICONS = {
    [164] = "Interface\\Icons\\Trade_BlackSmithing", [165] = "Interface\\Icons\\INV_Misc_ArmorKit_17",
    [171] = "Interface\\Icons\\Trade_Alchemy", [197] = "Interface\\Icons\\Trade_Tailoring",
    [202] = "Interface\\Icons\\Trade_Engineering", [333] = "Interface\\Icons\\Trade_Engraving",
    [186] = "Interface\\Icons\\Trade_Mining", [182] = "Interface\\Icons\\Trade_Herbalism",
    [393] = "Interface\\Icons\\INV_Misc_Pelt_Wolf_01", [185] = "Interface\\Icons\\INV_Misc_Food_15",
    [129] = "Interface\\Icons\\Spell_Holy_SealOfSacrifice", [356] = "Interface\\Icons\\Trade_Fishing",
}

-- Line 0 stands for "all professions" (the Known tab's All button).
local function profName(line)
    if line == 0 then return "All professions" end
    return C_TradeSkillUI.GetTradeSkillDisplayName(line) or ("Skill " .. line)
end
UI.profName = profName

-- Colors for PH.Missing.Difficulty (the data layer decides the difficulty; the UI only picks the color).
UI.DIFFICULTY_COLOR = { orange = "ff8040", yellow = "ffff00", green = "40c040", gray = "909090",
    red = "ff6060", unknown = "c0c0c0" }

-- A view: { key, label, build(f, parent) (its controls), list(c, line) -> rows, status, draw(b, r),
-- tooltip(b, r), click(b, r, button), professions(line) -> bool (default: has recipes) }.
function UI:RegisterView(view)
    self.views[view.key] = view
    table.insert(self.viewOrder, view.key)
end

local function activeView()
    return UI.views[cfg().tab or "missing"] or UI.views.missing
end

-- Character records that have at least one profession with recipes, sorted by name.
local function characters()
    local list = {}
    for guid, c in pairs(PH.db.chars) do
        for line in pairs(c.profs or {}) do
            if PH.Missing.HasRecipes(line) then list[#list + 1] = guid break end
        end
    end
    table.sort(list, function(a, b) return (PH.db.chars[a].name or "") < (PH.db.chars[b].name or "") end)
    return list
end

local function professionsOf(c, view)
    local list = {}
    for line, p in pairs(c.profs or {}) do
        local ok = view.professions and view.professions(line) or (not view.professions and PH.Missing.HasRecipes(line))
        if ok then list[#list + 1] = { line = line, rank = p.rank or 0, slot = p.slot } end
    end
    -- The game's own order: the GetProfessions() slot (primary in learn order, then secondary).
    -- Records scanned before slots were saved: primary first, then Fishing, Cooking, First Aid.
    local FALLBACK = { [356] = 4, [185] = 5, [129] = 6 }
    local function key(e) return e.slot or FALLBACK[e.line] or 1 end
    table.sort(list, function(a, b)
        if key(a) ~= key(b) then return key(a) < key(b) end
        return profName(a.line) < profName(b.line)
    end)
    return list
end
UI._professionsOf = professionsOf                    -- for the offline tests

---------------------------------------------------------------------------
-- Shared actions: waypoints, map, item tooltips
---------------------------------------------------------------------------
-- Left-click: TomTom when installed, else the game's own tracked user waypoint.
function UI.setWaypoint(s)
    if not (s and s.uiMap and s.x and s.y) then
        PH:Print("no map position known for " .. ((s and s.name) or "this recipe"))
        return
    end
    if TomTom and TomTom.AddWaypoint then
        pcall(TomTom.AddWaypoint, TomTom, s.uiMap, s.x, s.y, { title = s.name })
    else
        local ok = pcall(function()
            C_Map.SetUserWaypoint(UiMapPoint.CreateFromCoordinates(s.uiMap, s.x, s.y))
            if C_SuperTrack then C_SuperTrack.SetSuperTrackedUserWaypoint(true) end
        end)
        if not ok then PH:Print("could not place a map pin there") return end
    end
    PH:Print(("waypoint: %s (%.1f, %.1f)"):format(PH.Missing.SourceText(s), s.x * 100, s.y * 100))
end

-- Right-click: open the world map on the source's zone with a pin on the spot (the game allows one user pin, so
-- this replaces an earlier one; it is not tracked, unlike a left-click waypoint).
function UI.showOnMap(s)
    if not (s and s.uiMap) then
        PH:Print("no map position known for " .. ((s and s.name) or "this recipe"))
        return
    end
    PH:Safe(function()
        if s.x and s.y and (not C_Map.CanSetUserWaypointOnMap or C_Map.CanSetUserWaypointOnMap(s.uiMap)) then
            C_Map.SetUserWaypoint(UiMapPoint.CreateFromCoordinates(s.uiMap, s.x, s.y))
        end
        if OpenWorldMap then
            OpenWorldMap(s.uiMap)
        else
            ShowUIPanel(WorldMapFrame)
            WorldMapFrame:SetMapID(s.uiMap)
        end
    end)
end

-- Holding Ctrl shows the crafted item (the spell for enchants), Shift the recipe/pattern item. True when shown.
local function modifierTooltip(recipeID)
    if not recipeID then return false end
    if IsControlKeyDown() then
        local item = PH.Missing.CraftedItem(recipeID)
        if item then GameTooltip:SetItemByID(item) else GameTooltip:SetSpellByID(recipeID) end
        GameTooltip:Show()
        return true
    end
    local pattern = IsShiftKeyDown() and PH.Missing.PatternItem(recipeID)
    if pattern then
        GameTooltip:SetItemByID(pattern)
        GameTooltip:Show()
        return true
    end
    return false
end

-- The hint line every recipe tooltip ends with.
function UI.modifierHint(recipeID)
    GameTooltip:AddLine(PH.Missing.PatternItem(recipeID) and "Hold Ctrl: crafted item  ·  Shift: pattern"
        or "Hold Ctrl: crafted item", 0.6, 0.6, 0.6)
end

---------------------------------------------------------------------------
-- Drawing
---------------------------------------------------------------------------
-- Draw the icon row for `profs` ({ line, rank }; line 0 = All). An empty list hides it.
function UI.drawProfessionIcons(profs, chosen)
    local hasAll = false
    for _, p in ipairs(profs) do if p.line == 0 then hasAll = true end end
    f.allProf:SetShown(hasAll)
    if hasAll then f.allProf:SetSelected(chosen == 0) end
    local prev, i = hasAll and f.allProf or nil, 0
    for _, p in ipairs(profs) do
        if p.line ~= 0 and i < #f.profIcons then
            i = i + 1
            local b = f.profIcons[i]
            b.line, b.rank = p.line, p.rank
            b.icon:SetTexture(UI.PROFESSION_ICONS[p.line] or "Interface\\Icons\\INV_Misc_QuestionMark")
            b.ring:SetShown(p.line == chosen)
            b.icon:SetDesaturated(chosen ~= 0 and p.line ~= chosen)
            b:ClearAllPoints()
            if prev then
                b:SetPoint("LEFT", prev, "RIGHT", prev == f.allProf and 8 or 4, 0)
            else
                b:SetPoint("TOPLEFT", f, "TOPLEFT", Skin.blizzard and 62 or 12, -29)
            end
            prev = b
            b:Show()
        end
    end
    for j = i + 1, #f.profIcons do f.profIcons[j]:Hide() end
end

function UI:Refresh()
    if not (f and f:IsShown()) then return end
    local view = activeView()
    for key, b in pairs(f.tabs) do b:SetSelected(key == view.key) end
    for key, v in pairs(UI.views) do
        if v.panel then v.panel:SetShown(key == view.key) end
    end

    local c = state.guid and PH.db.chars[state.guid]
    if not c then
        local me = UnitGUID("player")
        state.guid = PH.db.chars[me] and me or characters()[1]
        c = state.guid and PH.db.chars[state.guid]
    end
    if not c then
        f:SetTitle("ProfessionHub")
        UI.drawProfessionIcons({}, nil)
        rows = {}
        f.empty:SetText("No professions scanned yet")
        UI:DrawRows()
        return
    end

    -- A view may list its own professions ({ line, rank, label }), e.g. Known across characters with "All".
    local profs = view.professionList and view.professionList(c) or professionsOf(c, view)
    local valid = false
    for _, p in ipairs(profs) do if p.line == state.line then valid = true end end
    if not valid and profs[1] then
        -- Keep the profession of another tab when this tab can't show it, so switching back restores it.
        state.line = profs[1].line
    end

    f.charButton:SetText(c.name or "?")
    f.charButton:SetShown(not (view.hidesCharacter and view.hidesCharacter()))
    local shown = (valid and state.line) or (profs[1] and profs[1].line)
    if shown and f.SetIcon then f:SetIcon(UI.PROFESSION_ICONS[shown]) end
    local icons = view.iconProfessions and true or false
    UI.drawProfessionIcons(icons and profs or {}, state.line)
    for i, b in ipairs(f.profButtons) do
        local p = not icons and profs[i]
        if p then
            b.line = p.line
            b:SetText(p.label or ("%s  |cff8c8c94%d|r"):format(profName(p.line), p.rank))
            local w = b.label.GetUnboundedStringWidth and b.label:GetUnboundedStringWidth() or b.label:GetStringWidth()
            b:SetWidth(math.max(60, math.min(w + 16, 180)))
            b:SetSelected(p.line == state.line)
            b:Show()
        else
            b:Hide()
        end
    end

    local line = valid and state.line or (profs[1] and profs[1].line)
    local status, empty
    if line then
        -- A failing view must not leave the previous tab's rows on screen: show the error in the list instead.
        local ok, a, b, e = pcall(view.list, c, line)
        if ok then
            rows, status, empty = a, b, e
        else
            PH:Error(a)
            rows, status = {}, "error"
            empty = "|cffff6060" .. tostring(a):gsub("^.-AddOns\\ProfessionHub\\", ""):sub(1, 200) .. "|r"
        end
    else
        rows, status, empty = {}, nil, view.noProfession or "No profession here"
    end
    rows = UI.collapseRows(view, rows or {})
    local headers = false
    for _, r in ipairs(rows) do if r.header then headers = true break end end
    f.fold:SetShown(headers)
    f.empty:SetText(empty or "Nothing here")
    f:SetTitle(("%s  |cff8c8c94%s%s|r"):format(view.label, line and profName(line) or "",
        status and ("  ·  " .. status) or ""))
    UI:DrawRows()
end

-- Collapsible groups (decided 2026-12-14): every header row (zone, profession, rank bracket) can be folded away.
-- Folded groups are kept per character and tab in cfg().collapsed[tab][group].
local function groupKey(r) return tostring(r.group or r.zone or r.line or r.cap) end

local function collapsedSet(view)
    local all = cfg()
    all.collapsed = all.collapsed or {}
    all.collapsed[view.key] = all.collapsed[view.key] or {}
    return all.collapsed[view.key]
end

-- Drops the rows under folded headers; the headers stay, marked r.collapsed.
function UI.collapseRows(view, list)
    local folded, out, hiding = collapsedSet(view), {}, false
    for _, r in ipairs(list) do
        if r.header then
            r.collapsed = folded[groupKey(r)] and true or false
            hiding = r.collapsed
            out[#out + 1] = r
        elseif not hiding then
            out[#out + 1] = r
        end
    end
    return out
end

-- Click: fold or unfold this group. Shift-click: fold all when this one is open, else unfold all.
local function toggleGroup(r)
    local view = activeView()
    local folded = collapsedSet(view)
    local fold = not r.collapsed
    if IsShiftKeyDown() then
        for _, row in ipairs(rows) do
            if row.header then folded[groupKey(row)] = fold or nil end
        end
    else
        folded[groupKey(r)] = fold or nil
    end
    UI:Refresh()
end

-- Collapse all (true) or expand all (false) groups of the list on screen (the "Collapse all" / "Expand all" buttons).
function UI:FoldAll(fold)
    local folded = collapsedSet(activeView())
    for _, row in ipairs(rows) do
        if row.header then folded[groupKey(row)] = fold or nil end
    end
    UI:Refresh()
end

function UI:DrawRows()
    FauxScrollFrame_Update(f.scroll, #rows, ROWS, ROW_H)
    local offset = FauxScrollFrame_GetOffset(f.scroll)
    local view = activeView()
    for i = 1, ROWS do
        local b, r = f.rows[i], rows[offset + i]
        if r then
            b.data = r
            b.headerBg:Hide()
            if b.toggle then b.toggle:Hide() end
            b.badge:Show()
            b.skill:SetWidth(26)
            b.skill:SetText("")
            b.source:SetText("")
            if state.highlight and (r.id or r.recipeID) == state.highlight then b:LockHighlight() else b:UnlockHighlight() end
            local ok, err = pcall(view.draw, b, r)
            if not ok then
                PH:Error(err)
                b.name:SetText("|cffff6060draw error (see the ProfessionHub chat tab)|r")
            end
            local w = b.source.GetUnboundedStringWidth and b.source:GetUnboundedStringWidth() or b.source:GetStringWidth()
            b.source:SetWidth(math.min(w + 2, 170))
            b:Show()
        else
            b.data = nil
            b:Hide()
        end
    end
    f.empty:SetShown(#rows == 0)
end

-- Header rows (zone, rank bracket) share one look.
function UI.drawHeader(b, text)
    b.headerBg:Show()
    if b.toggle then
        b.toggle:SetTexture(b.data and b.data.collapsed and "Interface\\Buttons\\UI-PlusButton-Up"
            or "Interface\\Buttons\\UI-MinusButton-Up")
        b.toggle:Show()
    end
    b.badge:Hide()
    b.name:SetText(text)
end

local function showTooltip(b)
    local r = b.data
    if not r then return end
    UI.hovered = b
    b.hover:Show()
    GameTooltip:SetOwner(b, "ANCHOR_RIGHT")
    if not r.header and modifierTooltip(r.recipeID or r.id) then return end
    local view = activeView()
    if view.tooltip(b, r) == false then
        if not r.header then GameTooltip:Hide() return end
        GameTooltip:ClearLines()
    end
    if r.header then
        if GameTooltip:NumLines() > 0 then GameTooltip:AddLine(" ") end
        GameTooltip:AddLine(r.collapsed and "Click: expand" or "Click: collapse", 0.4, 0.8, 1)
        GameTooltip:AddLine("Shift-click: collapse or expand all", 0.4, 0.8, 1)
        local hint = view.headerHint and view.headerHint(r)
        if hint then GameTooltip:AddLine(hint, 0.4, 0.8, 1) end
    end
    GameTooltip:Show()
end

local function hideTooltip(b)
    if UI.hovered == b then UI.hovered = nil end
    b.hover:Hide()
    GameTooltip:Hide()
end

PH:On("MODIFIER_STATE_CHANGED", function()
    local b = UI.hovered
    if b and b:IsVisible() and b:IsMouseOver() then showTooltip(b) end
end)

-- Scroll the list back to the top (after a filter or tab change).
function UI.scrollTop()
    local sb = f and (f.scroll.ScrollBar or _G["ProfessionHubMissingScrollScrollBar"])
    if sb then sb:SetValue(0) end
end

---------------------------------------------------------------------------
-- The Missing view
---------------------------------------------------------------------------
local missing = { key = "missing", label = "Missing" }

function missing.build(_, panel)
    local search = Skin.Input(panel, 240, "Search recipes")
    search:SetPoint("TOPLEFT", 0, -4)
    search:HookScript("OnTextChanged", function(self)
        local t = self:GetText()
        self.hint:SetShown(t == "")
        missing.search = t ~= "" and t:lower() or nil
        PH:Debounce("missing-search", 0.2, function() UI:Refresh() end)
    end)

    missing.learnable = Skin.Check(panel, "Learnable now")
    missing.learnable:SetPoint("LEFT", search, "RIGHT", 14, 0)
    missing.learnable.onChange = function(on)
        cfg().learnableOnly = on
        UI:Refresh()
    end

    -- Source filter (one at a time) + group by zone
    missing.filterButtons = {}
    for i, flt in ipairs(PH.Missing.FILTERS) do
        local b = Skin.Button(panel, 60, 22, flt.label)
        local w = b.label.GetUnboundedStringWidth and b.label:GetUnboundedStringWidth() or b.label:GetStringWidth()
        b:SetWidth(math.max(44, w + 18))
        if i == 1 then
            b:SetPoint("TOPLEFT", 0, -32)
        else
            b:SetPoint("LEFT", missing.filterButtons[i - 1], "RIGHT", 4, 0)
        end
        b.key = flt.key
        b:SetScript("OnClick", function(self)
            cfg().filter = self.key
            UI.scrollTop()
            UI:Refresh()
        end)
        missing.filterButtons[i] = b
    end

    missing.byZone = Skin.Check(panel, "By zone")
    missing.byZone:SetPoint("TOPRIGHT", -2, -33)
    missing.byZone.onChange = function(on)
        cfg().byZone = on
        UI:Refresh()
    end
end

function missing.list(c, line)
    local filter = cfg().filter or "all"
    for _, b in ipairs(missing.filterButtons) do b:SetSelected(b.key == filter) end
    missing.byZone:SetChecked(cfg().byZone)
    missing.learnable:SetChecked(cfg().learnableOnly)
    local list = PH.Missing:List(c, line, {
        search = missing.search, learnableOnly = cfg().learnableOnly, filter = filter,
    })
    local prof = c.profs[line]
    local out = cfg().byZone and PH.Missing.GroupByZone(list) or list
    return out, ("%d missing  ·  %d/%d"):format(#list, prof and prof.rank or 0, prof and prof.max or 0),
        "Nothing missing here"
end

function missing.draw(b, r)
    if r.header then
        UI.drawHeader(b, ("|cff%s%s|r  |cff8c8c94%d|r"):format(r.here and "62e0cc" or "e6c066", r.zone, r.count))
        return
    end
    b.skill:SetText(r.skill or "?")
    b.name:SetText(("|cff%s%s|r"):format(UI.DIFFICULTY_COLOR[r.difficulty] or "ffffff", r.name))
    b.badge:Set(r.kind, PH.Sources.KIND_LABEL[r.kind] or r.kind)
    local s = r.best
    b.source:SetText(s and s.kind ~= "X" and s.name or "")
end

-- Where a map spot is in the world: continent and world coordinates, or nil when the client can't tell.
local function worldPos(uiMap, x, y)
    if not (C_Map and C_Map.GetWorldPosFromMapPos and CreateVector2D and uiMap and x) then return nil end
    local ok, continent, pos = pcall(C_Map.GetWorldPosFromMapPos, uiMap, CreateVector2D(x, y))
    if not ok or not continent or not pos then return nil end
    return continent, pos.x, pos.y
end

local function playerPos()
    local map = C_Map and C_Map.GetBestMapForUnit and C_Map.GetBestMapForUnit("player")
    local spot = map and C_Map.GetPlayerMapPosition and C_Map.GetPlayerMapPosition(map, "player")
    if not spot then return nil end
    return worldPos(map, spot.x, spot.y)
end

-- The source to point at (decided 2026-12-18: the nearest): among the sources of the row's best kind (the
-- filter's) that have a map spot, the closest on the player's continent; when none is there or the client
-- can't tell positions, the best source, else the first placed one.
local function placedSource(r)
    local kind = r.best and r.best.kind
    local pc, px, py = playerPos()
    if pc then
        local near, dist
        for _, s in ipairs(r.sources) do
            if s.uiMap and s.x and (not kind or s.kind == kind) then
                local c, x, y = worldPos(s.uiMap, s.x, s.y)
                if c == pc then
                    local d = (x - px) ^ 2 + (y - py) ^ 2
                    if not dist or d < dist then near, dist = s, d end
                end
            end
        end
        if near then return near end
    end
    if r.best and r.best.uiMap and r.best.x then return r.best end
    for _, s in ipairs(r.sources) do
        if s.uiMap and s.x then return s end
    end
end
UI._placedSource = placedSource                          -- for the offline tests

function missing.tooltip(_, r)
    if r.header then return false end
    GameTooltip:AddLine(r.name)
    GameTooltip:AddLine(("Learn at skill %s%s"):format(r.skill and tostring(r.skill) or "unknown",
        (r.yellow and r.gray) and ("  |  yellow %d, gray %d"):format(r.yellow, r.gray) or ""), 1, 1, 1)
    if r.needSpec then
        GameTooltip:AddLine("Requires " .. (PH.Missing.RecipeName(r.needSpec)), 1, 0.4, 0.4)
    end
    local Rep, vendors, hasR = PH.Rep, 0, false
    local hasVendor = false                               -- vendors carry the requirement on their own "needs" line
    for _, s in ipairs(r.sources) do if s.kind == "V" or s.kind == "L" then hasVendor = true end end
    for i, s in ipairs(r.sources) do
        if i > 10 then GameTooltip:AddLine(("... and %d more"):format(#r.sources - 10), 0.6, 0.6, 0.6) break end
        if s.kind == "R" then
            hasR = true
            if not hasVendor then
                local need = Rep.Requirement(s.factionID, s.standing, s.name)
                GameTooltip:AddLine("Needs " .. (Rep.Text(need, true) or PH.Missing.SourceText(s)), 1, 1, 1)
            end
        else
            local cost = s.cost and (" " .. PH.Prices.Format(s.cost)) or ""
            GameTooltip:AddDoubleLine(PH.Sources.KIND_LABEL[s.kind], PH.Missing.SourceText(s) .. cost, 0.8, 0.8, 0.8, 1, 1, 1)
        end
        if s.kind == "V" or s.kind == "L" then          -- what this vendor asks, next to your own standing
            vendors = vendors + 1
            local need = Rep.ForVendor(r.id, s.id, r.sources)
            if need then GameTooltip:AddLine("Needs " .. Rep.Text(need, true), 1, 1, 1) end
        end
    end
    if #r.sources == 0 then GameTooltip:AddLine("No source known", 0.6, 0.6, 0.6) end
    if vendors == 0 and not hasR then                     -- no vendor line to put it on: the recipe's own requirement
        local need = Rep.ForRecipe(r.id, r.sources)
        if need then GameTooltip:AddLine("Needs " .. Rep.Text(need, true), 1, 1, 1) end
    end
    local p = placedSource(r)
    GameTooltip:AddLine(" ")
    if p then
        GameTooltip:AddLine("Left-click: waypoint to " .. p.name, 0.4, 0.8, 1)
        GameTooltip:AddLine("Right-click: show on the map", 0.4, 0.8, 1)
    else
        GameTooltip:AddLine("No map position known", 0.6, 0.6, 0.6)
    end
    if PH.CX.Available() and PH.Missing.PatternItem(r.id) then
        GameTooltip:AddLine("Alt-click: add the recipe item to a Craft Exchange shopping list", 0.4, 0.8, 1)
    end
    UI.modifierHint(r.id)
end

-- Recipes you'd buy (from the auction house or a vendor) go to one Craft Exchange list.
UI.RECIPE_LIST = "Recipes to buy"

function missing.click(_, r, button)
    if r.header then return end
    if IsAltKeyDown() and PH.CX.Available() then
        local item = PH.Missing.PatternItem(r.id)
        if not item then PH:Print("No recipe item to buy for " .. r.name .. ".") return end
        local added, list = PH.CX.Add({ { item = item, count = 1 } }, UI.RECIPE_LIST, { open = true })
        PH:Print(added and ("Added %s to Craft Exchange's \"%s\" list."):format(r.name, list)
            or "Craft Exchange couldn't take it (is it up to date?).")
        return
    end
    local s = placedSource(r)
    if button == "RightButton" then UI.showOnMap(s) else UI.setWaypoint(s) end
end

UI:RegisterView(missing)

---------------------------------------------------------------------------
-- Building the frame
---------------------------------------------------------------------------
local function build()
    f = Skin.Window("ProfessionHubMissingFrame", WIDTH, HEIGHT)
    f:SetPoint("CENTER")
    tinsert(UISpecialFrames, "ProfessionHubMissingFrame")

    -- Drag from the title bar or any empty area. Dragging a docked window turns it into a free one.
    local function startDrag()
        if state.docked then
            state.docked = false
            cfg().dockOpen = false
        end
        f:StartMoving()
    end
    -- Saved as the window's top-left corner in screen coordinates, so it never depends on what it was anchored to.
    local function stopDrag()
        f:StopMovingOrSizing()
        local left, top = f:GetLeft(), f:GetTop()
        if left and top then
            cfg().pos = { x = left, y = top }
            f:ClearAllPoints()
            f:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", left, top)
        end
    end
    for _, region in ipairs({ f, f.dragHandle }) do
        region:RegisterForDrag("LeftButton")
        region:SetScript("OnDragStart", startDrag)
        region:SetScript("OnDragStop", stopDrag)
    end
    f:SetScript("OnHide", function()
        f:StopMovingOrSizing()
        if state.docked and not UI.closingWithProfession then cfg().dockOpen = false end
    end)

    -- Tabs along the bottom edge, like the profession window
    f.tabs = {}
    local labels = {}
    for i, key in ipairs(UI.viewOrder) do labels[i] = UI.views[key].label end
    for i, b in ipairs(Skin.Tabs(f, labels)) do
        local key = UI.viewOrder[i]
        b:SetScript("OnClick", function()
            cfg().tab = key
            rows = {}                                     -- the old tab's rows mean nothing to the new view
            UI.scrollTop()
            UI:Refresh()
        end)
        f.tabs[key] = b
    end

    -- Row 1: professions (right of the portrait) and the character (click: next, right-click: previous)
    f.charButton = Skin.Button(f, 140, 22, "")
    f.charButton:SetPoint("TOPRIGHT", -10, -30)
    f.charButton:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    f.charButton:SetScript("OnClick", function(_, button)
        local list = characters()
        if #list == 0 then return end
        local at = 1
        for i, g in ipairs(list) do if g == state.guid then at = i end end
        at = (button == "RightButton") and (at - 2) % #list + 1 or at % #list + 1
        state.guid = list[at]
        UI:Refresh()
    end)
    f.charButton:HookScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
        GameTooltip:AddLine("Character")
        GameTooltip:AddLine("Click: next, right-click: previous", 1, 1, 1)
        GameTooltip:Show()
    end)
    f.charButton:HookScript("OnLeave", GameTooltip_Hide)

    f.profButtons = {}
    for i = 1, 8 do
        local b = Skin.Button(f, 96, 22, "")
        if i == 1 then
            b:SetPoint("TOPLEFT", Skin.blizzard and 62 or 12, -30)
        else
            b:SetPoint("LEFT", f.profButtons[i - 1], "RIGHT", 4, 0)   -- chained, so widths can vary
        end
        b:SetScript("OnClick", function(self) state.line = self.line; UI.scrollTop(); UI:Refresh() end)
        f.profButtons[i] = b
    end

    -- The same row as icons (views with iconProfessions, like the Guild window): an "All" button for line 0,
    -- then one icon per profession; the chosen one is lit and the others greyed.
    f.allProf = Skin.Button(f, 46, 24, "All")
    f.allProf:SetPoint("TOPLEFT", Skin.blizzard and 62 or 12, -30)
    f.allProf:SetScript("OnClick", function() state.line = 0; UI.scrollTop(); UI:Refresh() end)
    f.profIcons = {}
    for i = 1, 12 do
        local b = CreateFrame("Button", nil, f)
        b:SetSize(24, 24)
        b.icon = b:CreateTexture(nil, "ARTWORK")
        b.icon:SetAllPoints()
        b.icon:SetTexCoord(0.07, 0.93, 0.07, 0.93)
        b:SetHighlightTexture("Interface\\Buttons\\ButtonHilight-Square", "ADD")
        b.ring = b:CreateTexture(nil, "OVERLAY")
        b.ring:SetPoint("TOPLEFT", -3, 3)
        b.ring:SetPoint("BOTTOMRIGHT", 3, -3)
        b.ring:SetTexture("Interface\\Buttons\\CheckButtonHilight")
        b.ring:SetBlendMode("ADD")
        b:SetScript("OnClick", function(self) state.line = self.line; UI.scrollTop(); UI:Refresh() end)
        b:SetScript("OnEnter", function(self)
            GameTooltip:SetOwner(self, "ANCHOR_TOP")
            GameTooltip:AddLine(profName(self.line) .. (self.rank and ("  |cffffffff%d|r"):format(self.rank) or ""))
            GameTooltip:Show()
        end)
        b:SetScript("OnLeave", GameTooltip_Hide)
        f.profIcons[i] = b
    end

    -- Rows 2-3: each view's own controls, in a panel shown only with its tab
    for _, key in ipairs(UI.viewOrder) do
        local view = UI.views[key]
        local panel = CreateFrame("Frame", nil, f)
        panel:SetPoint("TOPLEFT", 12, CONTROLS_TOP)
        panel:SetPoint("TOPRIGHT", -12, CONTROLS_TOP)
        panel:SetHeight(56)
        panel:Hide()
        view.panel = panel
        if view.build then view.build(f, panel) end
    end

    -- List
    local listBg = Skin.ListArea(f, LIST_TOP + 4)

    f.scroll = CreateFrame("ScrollFrame", "ProfessionHubMissingScroll", f, "FauxScrollFrameTemplate")
    f.scroll:SetPoint("TOPLEFT", 12, LIST_TOP)
    f.scroll:SetPoint("BOTTOMRIGHT", -32, 32)
    f.scroll:SetScript("OnVerticalScroll", function(self, delta)
        FauxScrollFrame_OnVerticalScroll(self, delta, ROW_H, function() UI:DrawRows() end)
    end)
    local bar = Skin.Scrollbar(f.scroll)

    local function wheel(_, delta)                         -- rows sit on top of the scroll frame
        if bar then bar:SetValue(bar:GetValue() - delta * ROW_H * 3) end
    end

    f.rows = {}
    for i = 1, ROWS do
        local b = CreateFrame("Button", nil, f)
        b:SetSize(WIDTH - 44, ROW_H)
        b:SetPoint("TOPLEFT", 12, LIST_TOP - (i - 1) * ROW_H)
        b.headerBg = Skin.Texture(b, "BACKGROUND", { 1, 0.82, 0, 0.06 })
        b.headerBg:SetAllPoints()
        b.headerBg:Hide()
        b.hover = Skin.RowHighlight(b)
        b.skill = Skin.Text(b, 11, Skin.C.muted)
        b.skill:SetPoint("LEFT", 2, 0)
        b.skill:SetWidth(26)
        b.skill:SetJustifyH("RIGHT")
        b.skill:SetWordWrap(false)
        b.source = Skin.Text(b, 11, Skin.C.muted)
        b.source:SetPoint("RIGHT", -6, 0)
        b.source:SetJustifyH("RIGHT")
        b.source:SetWordWrap(false)
        b.badge = Skin.Badge(b)
        b.badge:SetPoint("RIGHT", b.source, "LEFT", -6, 0)
        b.toggle = b:CreateTexture(nil, "ARTWORK")
        b.toggle:SetSize(14, 14)
        b.toggle:SetPoint("RIGHT", b.skill, "RIGHT", 2, 0)
        b.toggle:Hide()
        b.name = Skin.Text(b, 12)
        b.name:SetPoint("LEFT", b.skill, "RIGHT", 8, 0)
        b.name:SetPoint("RIGHT", b.badge, "LEFT", -8, 0)
        b.name:SetJustifyH("LEFT")
        b.name:SetWordWrap(false)
        b:EnableMouseWheel(true)
        b:SetScript("OnMouseWheel", wheel)
        b:SetScript("OnEnter", showTooltip)
        b:SetScript("OnLeave", hideTooltip)
        b:RegisterForClicks("LeftButtonUp", "RightButtonUp")
        b:SetScript("OnClick", function(self, button)
            if not self.data then return end
            local view = activeView()
            if self.data.header then
                if button == "LeftButton" and IsAltKeyDown() and view.headerClick then
                    view.headerClick(self, self.data, button)
                elseif button == "LeftButton" then
                    toggleGroup(self.data)
                end
                return
            end
            if view.click then view.click(self, self.data, button) end
        end)
        f.rows[i] = b
    end

    f.empty = Skin.Text(f, 12, Skin.C.muted)
    f.empty:SetWidth(WIDTH - 60)
    f.empty:SetWordWrap(true)
    f.empty:SetPoint("TOP", listBg, "TOP", 0, -30)

    f.footer = Skin.Text(f, 11, Skin.C.muted)
    f.footer:SetPoint("BOTTOMLEFT", 14, 8)
    f.fold = Skin.FoldButtons(f, function(fold) UI:FoldAll(fold) end)
    f.fold:SetPoint("BOTTOMRIGHT", -12, 6)
    f.fold:Hide()
    f.footer:SetText("Left-click: waypoint  ·  right-click: map  ·  Ctrl/Shift: item tooltips")
end

-- Build on first use. A failed build is reported in chat and leaves no half-built window behind.
local function ensure()
    if not f and not PH:Safe(build) then
        if f then f:Hide() end
        f = nil
        return false
    end
    return true
end

---------------------------------------------------------------------------
-- Open, close, dock
---------------------------------------------------------------------------
local function placeFree()
    f:ClearAllPoints()
    local pos = cfg().pos
    -- Older saves were { point, relPoint, x, y } and could point off-screen: those are dropped.
    if type(pos) == "table" and pos.x and pos.y
        and pos.x >= 0 and pos.x < UIParent:GetWidth() - 40 and pos.y > 40 and pos.y <= UIParent:GetHeight() then
        f:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", pos.x, pos.y)
    else
        cfg().pos = nil
        f:SetPoint("CENTER")
    end
end

-- Open on a tab (nil keeps the last one). /ph toggles; /ph route opens the Route tab.
function UI:Toggle(tab)
    if not ensure() then return end
    if f:IsShown() and not state.docked and (not tab or tab == cfg().tab) then f:Hide() return end
    if tab then cfg().tab = tab end
    state.docked, state.anchor, state.highlight = false, nil, nil
    placeFree()
    f:Show()
    UI:Refresh()
end

function UI:IsShown() return f ~= nil and f:IsShown() end
function UI.Frame() return f end                          -- for the offline tester

local function openLine()
    local base = C_TradeSkillUI.GetBaseProfessionInfo()
    return base and base.professionID
end

-- How far right of the profession window to dock: past anything that sticks out of its right edge (Forever's
-- column of profession icons, seen 2026-12-14), else a gap as wide as that column, so nothing is covered.
local DEFAULT_GAP, MARGIN = 70, 6
function UI.DockGap(pf)
    local edge = pf:GetRight()
    if not edge then return DEFAULT_GAP end
    local far = edge
    local ok = pcall(function()
        for _, child in ipairs({ pf:GetChildren() }) do
            local r = child:IsShown() and child:GetRight()
            if r and r > far and child ~= f then far = r end
        end
    end)
    if not ok or far <= edge + 1 then return DEFAULT_GAP end
    return math.floor(far - edge + MARGIN)
end

-- Docks the window to the right of opts.anchor (default the game's profession window) and closes with it.
-- opts: anchor, skillLine, tab, toggle (close when already docked there), recipeID (highlight it). Also what
-- ProfessionHubAPI.OpenWindow does for Craft Exchange's crafting window.
local hookedAnchors = {}
function UI:OpenDocked(opts)
    opts = opts or {}
    local anchor = opts.anchor or _G.ProfessionsFrame
    if not anchor then return end
    if not ensure() then return end
    if opts.toggle and f:IsShown() and state.docked and state.anchor == anchor then f:Hide() return end
    if opts.tab and UI.views[opts.tab] then cfg().tab = opts.tab end
    state.docked, state.anchor = true, anchor
    state.guid = UnitGUID("player")
    state.line = opts.skillLine or (anchor == _G.ProfessionsFrame and openLine()) or state.line
    state.highlight = opts.recipeID
    if not hookedAnchors[anchor] and anchor.HookScript then
        hookedAnchors[anchor] = true
        anchor:HookScript("OnHide", function()
            if f and f:IsShown() and state.docked and state.anchor == anchor then
                UI.closingWithProfession = true
                f:Hide()
                UI.closingWithProfession = false
            end
        end)
    end
    f:ClearAllPoints()
    f:SetPoint("TOPLEFT", anchor, "TOPRIGHT", UI.DockGap(anchor), 0)
    f:Show()
    UI:Refresh()
    if state.highlight then                               -- scroll the highlighted recipe into view
        for i, r in ipairs(rows) do
            if (r.id or r.recipeID) == state.highlight then
                local sb = f.scroll.ScrollBar or _G["ProfessionHubMissingScrollScrollBar"]
                if sb and i > ROWS then sb:SetValue((i - 1) * ROW_H) UI:DrawRows() end
                break
            end
        end
    end
end

function UI:ShowDocked() return UI:OpenDocked({}) end
function UI.DockedTo() return f and f:IsShown() and state.docked and state.anchor or nil end

-- The button sits under the profession window, left of Craft Exchange's button when that addon is loaded
-- (CraftExchangeProfessionButton, anchored TOPRIGHT to the frame's BOTTOMRIGHT), else in that same spot.
-- Re-anchored on every open, since Craft Exchange may create its button after ours.
local function anchorTab()
    local pf, tab = _G.ProfessionsFrame, UI.tab
    if not (pf and tab) then return end
    tab:ClearAllPoints()
    local cx = _G.CraftExchangeProfessionButton
    if cx and cx:IsShown() then
        tab:SetPoint("TOPRIGHT", cx, "TOPLEFT", -4, 0)
    else
        tab:SetPoint("TOPRIGHT", pf, "BOTTOMRIGHT", 0, -2)
    end
end

local function ensureTab()
    local pf = _G.ProfessionsFrame
    if not pf then return end
    if UI.tab then anchorTab() return end
    local tab = CreateFrame("Button", nil, pf, "UIPanelButtonTemplate")
    tab:SetSize(130, 22)
    tab:SetText("ProfessionHub")
    UI.tab = tab
    anchorTab()
    tab:SetScript("OnClick", function()
        if f and f:IsShown() and state.docked and state.anchor == _G.ProfessionsFrame then
            cfg().dockOpen = false
            f:Hide()
        else
            cfg().dockOpen = true
            UI:ShowDocked()
        end
    end)
end

-- The profession window loads on demand, and opening it from the spellbook fires no TRADE_SKILL_SHOW, so the
-- button is also made as soon as that window exists (as Craft Exchange does).
PH:On("ADDON_LOADED", function(_, name)
    if name == "Blizzard_Professions" then PH:After(0.1, ensureTab) end
end)
PH:On("PLAYER_LOGIN", function() PH:After(1, ensureTab) end)

PH:On("TRADE_SKILL_SHOW", function()
    PH:After(0.1, function()
        ensureTab()
        if cfg().dockOpen and not (C_TradeSkillUI.IsTradeSkillLinked and C_TradeSkillUI.IsTradeSkillLinked()) then
            UI:ShowDocked()
        end
    end)
end)

PH:On("TRADE_SKILL_CLOSE", function()
    if f and f:IsShown() and state.docked and state.anchor == _G.ProfessionsFrame then
        UI.closingWithProfession = true
        f:Hide()
        UI.closingWithProfession = false
    end
end)

PH:On("TRADE_SKILL_DATA_SOURCE_CHANGED", function()       -- switched to another profession while docked
    if f and f:IsShown() and state.docked and state.anchor == _G.ProfessionsFrame then
        PH:Debounce("missing-dock-line", 0.3, function()
            state.line = openLine() or state.line
            UI:Refresh()
        end)
    end
end)

PH:Listen("CHAR_UPDATED", function() PH:Debounce("missing-refresh", 0.5, function() UI:Refresh() end) end)

-- Spell names arrive asynchronously the first time; redraw once a burst of them has loaded.
PH:On("SPELL_DATA_LOAD_RESULT", function()
    if f and f:IsShown() then PH:Debounce("missing-names", 0.5, function() UI:Refresh() end) end
end)
