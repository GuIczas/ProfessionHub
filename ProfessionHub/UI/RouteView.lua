-- ProfessionHub: the Route tab. Draws PH.Route's steps; holds the route worked out last so skill-ups move it on
-- (and keep it) instead of working it out again. Goals: Fewest crafts and Cheapest (decided 2026-12-14).
local _, PH = ...

local UI, Skin = PH.MissingUI, PH.Skin
local Route = PH.Route
local Format = function(c) return PH.Prices.Format(c) end

local view = { key = "route", label = "Route", noProfession = "No profession with a leveling route here" }
local cache = {}                                          -- { key, route, who, saving, savingChecked }

local function cfg() return UI.cfg() end
local function goal() return cfg().goal or "cheapest" end

local function invalidate()
    cache.key, cache.route = nil, nil
end

local function itemName(item)
    local name = item and C_Item.GetItemNameByID(item)
    if not name and item then C_Item.RequestLoadItemDataByID(item) end
    return name or (item and ("item " .. item) or "?")
end

-- The colour a recipe has at `skill`: orange below yellow, then yellow, green, gray.
local function colorAt(recipeID, skill)
    local yellow, gray = PH.RecipeYellow[recipeID], PH.RecipeGray[recipeID]
    if not yellow then return UI.DIFFICULTY_COLOR.unknown end
    local green = math.ceil((yellow + gray) / 2)
    local d = skill < yellow and "orange" or skill < green and "yellow" or skill < gray and "green" or "gray"
    return UI.DIFFICULTY_COLOR[d]
end

---------------------------------------------------------------------------
-- Controls: goal, new route, reset skipped (row 3); summary and "owned is free" (row 4)
---------------------------------------------------------------------------
function view.build(_, panel)
    view.goals = {}
    for i, g in ipairs({ { "crafts", "Fewest crafts" }, { "cheapest", "Cheapest" } }) do
        local b = Skin.Button(panel, 100, 22, g[2])
        if i == 1 then b:SetPoint("TOPLEFT", 0, -4) else b:SetPoint("LEFT", view.goals[i - 1], "RIGHT", 4, 0) end
        b.key = g[1]
        b:SetScript("OnClick", function(self)
            cfg().goal = self.key
            invalidate()
            UI.scrollTop()
            UI:Refresh()
        end)
        view.goals[i] = b
    end

    -- Craft Exchange (optional): the route's crafts become a shopping list there. Only shown when it is installed.
    view.cx = Skin.Button(panel, 128, 22, "To Craft Exchange")
    view.cx:SetPoint("LEFT", view.goals[2], "RIGHT", 8, 0)
    view.cx:SetScript("OnClick", function()
        local route = cache.route
        if not route then return end
        local added, list = PH.CX.SendRoute(route)
        if not added then PH:Print("Craft Exchange couldn't take the route (is it up to date?).") return end
        UI.cfg().cxLists = UI.cfg().cxLists or {}
        UI.cfg().cxLists[cache.key] = list
        PH:Print(("Sent the route's materials to Craft Exchange's \"%s\" list (%d items)."):format(list, added))
        UI:Refresh()
    end)
    view.cx:HookScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
        GameTooltip:AddLine("Send the route to Craft Exchange")
        GameTooltip:AddLine("Makes a shopping list there with the materials of the whole route. Sending again", 1, 1, 1, true)
        GameTooltip:AddLine("rebuilds it. Alt-click a stretch header to send only that stretch.", 1, 1, 1, true)
        GameTooltip:Show()
    end)
    view.cx:HookScript("OnLeave", GameTooltip_Hide)
    view.cx:Hide()

    view.newRoute = Skin.Button(panel, 90, 22, "New route")
    view.newRoute:SetPoint("TOPRIGHT", 0, -4)
    view.newRoute:SetScript("OnClick", function()
        if cache.who then Route:Forget(cache.who) end
        invalidate()
        UI:Refresh()
    end)
    view.newRoute:HookScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
        GameTooltip:AddLine("Work the route out again")
        GameTooltip:AddLine("Once you level along a route its steps are kept, so materials you bought stay", 1, 1, 1, true)
        GameTooltip:AddLine("useful when prices change. This drops the kept plan.", 1, 1, 1, true)
        GameTooltip:Show()
    end)
    view.newRoute:HookScript("OnLeave", GameTooltip_Hide)

    view.unskip = Skin.Button(panel, 110, 22, "")
    view.unskip:SetPoint("RIGHT", view.newRoute, "LEFT", -4, 0)
    view.unskip:SetScript("OnClick", function()
        if cache.who then
            PH.db.route.skipped[cache.who.guid] = nil
            Route:Forget(cache.who)
        end
        invalidate()
        UI:Refresh()
    end)

    view.summary = Skin.Text(panel, 11, Skin.C.muted)
    view.summary:SetPoint("TOPLEFT", 2, -38)
    view.summary:SetPoint("RIGHT", -130, 0)
    view.summary:SetJustifyH("LEFT")
    view.summary:SetWordWrap(false)

    view.owned = Skin.Check(panel, "Owned is free")
    view.owned:SetPoint("TOPRIGHT", -2, -33)
    view.owned.onChange = function(on)
        PH.db.settings.ownedFree = on
        invalidate()
        UI:Refresh()
    end
end

function view.professions(line) return Route.Covers(line) end

---------------------------------------------------------------------------
-- The route: worked out once per character, profession and goal; moved on by skill-ups
---------------------------------------------------------------------------
local function current(guid, c, line)
    local who = Route.Subject(guid, c, line)
    if not who then return end
    local key = guid .. ":" .. line .. ":" .. goal() .. ":" .. tostring(PH.db.settings.ownedFree)
    if cache.key == key and cache.route then
        cache.who = who
        cache.route.who = who
        if who.rank > cache.route.from then
            -- A skill-up while the route is shown: keep its steps from now on (Route:Lock) and move it on.
            if not cache.route.locked then Route:Lock(cache.route) end
            if not Route:Advance(cache.route, who.rank) then invalidate() return current(guid, c, line) end
            cache.savingChecked = nil
        end
        return cache.route, who
    end
    local route = Route:For(who, goal())
    cache.key, cache.route, cache.who, cache.saving, cache.savingChecked = key, route, who, nil, nil
    return route, who
end

local function rowsOf(route)
    local out, lastCap = {}, nil
    local byCap = {}
    for _, b in ipairs(route.brackets or {}) do byCap[b.cap] = b end
    for _, s in ipairs(route.steps) do
        if s.bracket ~= lastCap then
            lastCap = s.bracket
            out[#out + 1] = { header = true, cap = s.bracket, bracket = byCap[s.bracket] }
        end
        out[#out + 1] = { step = s, recipeID = s.recipeID }
    end
    return out
end

function view.list(c, line)
    for _, b in ipairs(view.goals) do b:SetSelected(b.key == goal()) end
    view.owned:SetChecked(PH.db.settings.ownedFree)
    local guid = UI.state.guid
    local p = c.profs[line]
    view.newRoute:Hide()
    view.unskip:Hide()
    view.cx:Hide()
    if p and (p.rank or 0) >= 300 then
        view.summary:SetText("")
        return {}, "300/300", "Maxed out: nothing left to level"
    end
    local route, who = current(guid, c, line)
    if not route then
        view.summary:SetText("")
        return {}, nil, "This profession is leveled by gathering, not crafting"
    end

    local skipped = Route:Skipped(who)
    local nSkipped = 0
    for _ in pairs(skipped or {}) do nSkipped = nSkipped + 1 end
    if nSkipped > 0 then
        view.unskip:SetText(("Unskip %d"):format(nSkipped))
        view.unskip:Show()
    end
    if route.locked then view.newRoute:Show() end
    view.cx:SetShown(PH.CX.Available() and who.own)

    -- Summary: crafts, total cost, and notes.
    local crafts = 0
    for _, s in ipairs(route.steps) do
        if s.count then crafts = crafts + s.count end
    end
    local parts = { ("about %d crafts"):format(crafts) }
    if route.priced then
        parts[#parts + 1] = "total " .. Format(route.cost) .. (route.unpriced and " + unpriced" or "")
        if route.oldDays then parts[#parts + 1] = ("|cffff6060prices up to %d days old|r"):format(route.oldDays) end
    elseif goal() == "cheapest" then
        parts[#parts + 1] = "|cffff6060no price addon: showing fewest crafts|r"
    end
    if route.locked then
        if not cache.savingChecked then
            cache.savingChecked = true
            local ok, saving = pcall(Route.Better, Route, route)
            cache.saving = ok and saving or nil
        end
        parts[#parts + 1] = cache.saving and ("|cff62e0cckept plan: a new route saves %s|r"):format(Format(cache.saving))
            or "kept plan"
    end
    if not who.own then parts[#parts + 1] = "alt: bags not counted" end
    local list = PH.CX.Available() and UI.cfg().cxLists and UI.cfg().cxLists[cache.key]
    local left = list and PH.CX.ListSize(list)
    if left then parts[#parts + 1] = ("|cff62e0ccCraft Exchange: %d left|r"):format(left) end
    view.summary:SetText(table.concat(parts, "  ·  "))

    return rowsOf(route), ("%d/%d"):format(p.rank or 0, p.max or 0), "No steps left"
end

---------------------------------------------------------------------------
-- Rows
---------------------------------------------------------------------------
function view.draw(b, r)
    if r.header then
        local rank = 0
        for i, cap in ipairs({ 75, 150, 225, 300 }) do if cap == r.cap then rank = i end end
        local bk = r.bracket
        local cost = bk and (bk.cost + bk.learn) or 0
        UI.drawHeader(b, ("|cffe6c066Up to %d|r  |cff8c8c94%s|r"):format(r.cap, Route.RANK_NAMES[rank] or ""))
        if cache.route and cache.route.priced and cost > 0 then b.source:SetText(Format(cost)) end
        return
    end
    local s = r.step
    b.skill:SetWidth(52)
    if s.kind == "rank" then
        b.skill:SetText(tostring(s.skill))
        local what
        if s.book then
            what = "Buy " .. itemName(s.book)
        elseif s.rank == 4 and (s.cost == 0) then
            what = "Artisan quest"
        else
            what = "Train " .. Route.RANK_NAMES[s.rank]
        end
        local level = s.level and s.level > 0 and s.level > UnitLevel("player") and cache.who and cache.who.own
            and ("  |cffff6060level %d|r"):format(s.level) or ""
        b.name:SetText(("|cffe6c066%s|r  |cff8c8c94to %d|r%s"):format(what, s.cap, level))
        b.badge:Set("R", "Rank")
        if s.cost and s.cost > 0 then b.source:SetText(Format(s.cost)) end
    elseif s.kind == "gap" then
        b.skill:SetText(("%d-%d"):format(s.from, s.to))
        b.name:SetText("|cffff6060No recipe gives skill-ups here|r")
        b.badge:Hide()
    elseif s.kind == "buy" then
        b.name:SetText("Buy " .. itemName(s.itemID))
        b.badge:Set("X", "Tool")
        if s.cost then b.source:SetText(Format(s.cost)) end
    else
        if s.from ~= s.to then b.skill:SetText(("%d-%d"):format(s.from, s.to)) end
        local name = PH.Missing.RecipeName(s.recipeID)
        local prefix = s.kind == "part" and "Make " or ""
        b.name:SetText(("%s|cff%s%s|r  |cff8c8c94x%d|r"):format(prefix, colorAt(s.recipeID, s.from), name, s.count or 0))
        if s.learn then
            b.badge:Set(s.how == "vendor" and "V" or "T", s.how == "vendor" and "Vendor" or "Trainer")
        elseif s.tool then
            b.badge:Set("X", "Tool")
        elseif s.kind == "part" then
            b.badge:Set("Q", "Part")
        else
            b.badge:Hide()
        end
        if cache.route and cache.route.priced then
            local cost = (s.cost or 0) + (s.learnCost or 0)
            b.source:SetText((cost > 0 and Format(cost) or "") .. (s.unpriced and " ?" or ""))
        end
    end
end

function view.tooltip(_, r)
    local route = cache.route
    if r.header then
        local bk = r.bracket
        GameTooltip:AddLine(("Up to %d"):format(r.cap))
        if not (bk and #bk.items > 0) then
            GameTooltip:AddLine("Nothing to buy", 0.6, 0.6, 0.6)
            return
        end
        GameTooltip:AddLine("Materials to bring:", 1, 1, 1)
        for _, e in ipairs(bk.items) do
            local have = e.have > 0 and (" |cff8c8c94(have %d)|r"):format(e.have) or ""
            GameTooltip:AddDoubleLine(("%dx %s%s"):format(e.need, itemName(e.itemID), have),
                route.priced and Format(e.cost) or "", 0.9, 0.9, 0.9, 1, 1, 1)
        end
        if route.priced then
            GameTooltip:AddDoubleLine("Materials", Format(bk.cost), 1, 0.82, 0, 1, 1, 1)
            if bk.learn > 0 then GameTooltip:AddDoubleLine("Recipes and rank", Format(bk.learn), 1, 0.82, 0, 1, 1, 1) end
        end
        return
    end
    local s = r.step
    if s.kind == "rank" then
        GameTooltip:AddLine(("%s (skill cap %d)"):format(Route.RANK_NAMES[s.rank], s.cap))
        GameTooltip:AddLine(("From skill %d%s"):format(s.skill,
            s.level and s.level > 0 and (", character level " .. s.level) or ""), 1, 1, 1)
        if s.book then GameTooltip:AddLine("Learned from a skill book: " .. itemName(s.book), 1, 1, 1) end
        if s.rank == 4 and s.cost == 0 then GameTooltip:AddLine("Learned from a quest", 1, 1, 1) end
        if s.cost and s.cost > 0 then
            GameTooltip:AddDoubleLine("Cost", Format(s.cost) .. (s.classic and " (1.12 price)" or ""), 1, 0.82, 0, 1, 1, 1)
        end
        return
    end
    if s.kind == "gap" then
        GameTooltip:AddLine("No recipe gives skill-ups here")
        GameTooltip:AddLine("None of the recipes this character can learn from a trainer or a steady vendor is", 1, 1, 1, true)
        GameTooltip:AddLine("orange, yellow or green over this stretch: look for drop or quest recipes in Missing.", 1, 1, 1, true)
        return
    end
    if s.kind == "buy" then
        GameTooltip:AddLine("Buy " .. itemName(s.itemID))
        GameTooltip:AddLine("A tool the next recipes need, sold by vendors", 1, 1, 1)
        return
    end
    GameTooltip:AddLine(PH.Missing.RecipeName(s.recipeID))
    if s.tool then
        GameTooltip:AddLine("One craft for the tool the next recipes need", 1, 1, 1)
    elseif s.kind == "part" and s.from == s.to then
        GameTooltip:AddLine("Made for the next step's materials (cheaper than buying)", 1, 1, 1)
    elseif s.kind == "part" then
        GameTooltip:AddLine(("Skill %d to %d, and what it makes is used later"):format(s.from, s.to), 1, 1, 1)
    else
        GameTooltip:AddLine(("Skill %d to %d: about %.1f crafts expected"):format(s.from, s.to, s.crafts or 0), 1, 1, 1)
    end
    if s.learn then
        local src = Route.LearnSource(s, route.faction)
        GameTooltip:AddLine(("Learn from a %s at skill %s%s%s"):format(s.how or "trainer",
            s.learnSkill and tostring(s.learnSkill) or "?", s.guess and " (estimate)" or "",
            s.learnCost and s.learnCost > 0 and (": " .. Format(s.learnCost)) or ""), 0.4, 1, 0.4)
        if src then GameTooltip:AddLine("  " .. PH.Missing.SourceText(src), 0.8, 0.8, 0.8) end
    end
    if s.mats and #s.mats > 0 then
        GameTooltip:AddLine(" ")
        for _, m in ipairs(s.mats) do
            local extra = {}
            if m.parts > 0 then extra[#extra + 1] = m.parts .. " made earlier" end
            if m.have > 0 then extra[#extra + 1] = m.have .. " in bags" end
            local note = #extra > 0 and (" |cff8c8c94(" .. table.concat(extra, ", ") .. ")|r") or ""
            GameTooltip:AddDoubleLine(("%dx %s%s"):format(m.need, itemName(m.itemID), note),
                route.priced and (m.cost > 0 and Format(m.cost) or "") or "", 0.9, 0.9, 0.9, 1, 1, 1)
        end
        if s.unpriced then GameTooltip:AddLine("Some materials have no price", 1, 0.4, 0.4) end
    end
    GameTooltip:AddLine(" ")
    if s.learn then
        GameTooltip:AddLine("Left-click: waypoint to where it's learned  ·  right-click: map", 0.4, 0.8, 1)
    end
    GameTooltip:AddLine("Alt-click: skip this recipe (route around it)", 0.4, 0.8, 1)
    UI.modifierHint(s.recipeID)
end

function view.headerHint(r)
    local bk = r.bracket
    if bk and #bk.items > 0 and PH.CX.Available() and cache.who and cache.who.own then
        return "Alt-click: send these materials to Craft Exchange"
    end
end

-- Alt-click on a stretch header: only that stretch's materials go to Craft Exchange, as their own list.
function view.headerClick(_, r)
    local route = cache.route
    if not (route and r.cap and PH.CX.Available() and cache.who and cache.who.own) then return end
    local added, list = PH.CX.SendRoute(route, r.cap)
    if not added then PH:Print("Craft Exchange couldn't take the materials (is it up to date?).") return end
    if added == 0 then PH:Print("Nothing to buy in this stretch.") return end
    PH:Print(("Sent %d material(s) to Craft Exchange's \"%s\" list."):format(added, list))
end

function view.click(_, r, button)
    if r.header then return end
    local s = r.step
    if not s.recipeID then return end
    if IsAltKeyDown() then
        if cache.who then
            Route:SetSkipped(cache.who, s.recipeID, true)
            PH:Print(("route: skipping %s (Unskip button to undo)"):format(PH.Missing.RecipeName(s.recipeID)))
        end
        invalidate()
        UI:Refresh()
        return
    end
    if not s.learn then return end
    local src = Route.LearnSource(s, cache.route and cache.route.faction)
    if button == "RightButton" then UI.showOnMap(src) else UI.setWaypoint(src) end
end

UI:RegisterView(view)

---------------------------------------------------------------------------
-- Keeping the shown route current
---------------------------------------------------------------------------
local function routeShown()
    return UI:IsShown() and cfg().tab == "route" and cache.route ~= nil
end

local function reprice()
    if not routeShown() then return end
    PH:Safe(function() Route:Reprice(cache.route) end)
    cache.savingChecked = nil
    UI:Refresh()
end

PH:Listen("PRICES_CHANGED", function() PH:Debounce("route-prices", 1, reprice) end)
PH:On("BAG_UPDATE_DELAYED", function() PH:Debounce("route-bags", 1, reprice) end)
PH:On("GET_ITEM_INFO_RECEIVED", function()
    if routeShown() then PH:Debounce("route-items", 0.5, function() UI:Refresh() end) end
end)
-- New recipes or a new character change what the route may use.
PH:On("NEW_RECIPE_LEARNED", function() invalidate() end)

-- Craft Exchange counted its list down (a craft, a purchase) or it changed: redraw the "left" count.
PH:Listen("CX_SHOPPING", function()
    if UI:IsShown() and UI.cfg().tab == "route" then PH:Debounce("route-cx", 0.5, function() UI:Refresh() end) end
end)
