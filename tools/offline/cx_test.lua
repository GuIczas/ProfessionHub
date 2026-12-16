-- Craft Exchange integration checks, run by tools/offline/run.py through OFFLINE_EXTRA (PH is a global here):
--   python tools/offline/run.py <SavedVariables file> <skillLine> cheapest   with OFFLINE_EXTRA=tools/offline/cx_test.lua
-- First without Craft Exchange (nothing may show or break), then with a fake CraftExchangeAPI that records calls.
local fails, passes = 0, 0
local function check(label, ok)
    if ok then passes = passes + 1 print("PASS " .. label) else fails = fails + 1 print("FAIL " .. label) end
end

-- Game pieces the stubs lack.
for i, l in ipairs({ "Hated", "Hostile", "Unfriendly", "Neutral", "Friendly", "Honored", "Revered", "Exalted" }) do
    _G["FACTION_STANDING_LABEL" .. i] = l
end
ITEM_REQ_REPUTATION = "Requires %s - %s"
strsplit = strsplit or function(sep, s)
    local out = {}
    for part in (s .. sep):gmatch("(.-)" .. sep:gsub("%p", "%%%0")) do out[#out + 1] = part end
    return unpack(out)
end
local myStanding = { [576] = 4 }                       -- Timbermaw Hold: Neutral
GetFactionInfoByID = function(id) if myStanding[id] then return "Timbermaw Hold", "", myStanding[id] end end
local alt = false
IsAltKeyDown = function() return alt end
local printed = {}
PH.Print = function(_, msg) printed[#printed + 1] = msg end

local UI, API = PH.MissingUI, ProfessionHubAPI
local c = PH.db.chars[OFFLINE.guid]
local line = UI.state.line

-- A frame whose Hide runs its OnHide hooks, like the game's: stands in for Craft Exchange's crafting window.
local function anchorFrame()
    local a = CreateFrame()
    local hooks = {}
    rawset(a, "GetRight", function() return nil end)
    rawset(a, "HookScript", function(_, script, fn) if script == "OnHide" then hooks[#hooks + 1] = fn end end)
    rawset(a, "Hide", function(self) rawset(self, "__hidden", true) for _, fn in ipairs(hooks) do fn(self) end end)
    return a
end

-- A recipe with a quest source (level) and one with a drop inside a dungeon (instance, entrance).
local questSpell, dropSpell, dropRow
for spell, src in pairs(PH.RecipeSources) do
    if not questSpell and src:find("Q%l:") then
        for _, s in ipairs(API.GetRecipeSources(spell, OFFLINE.faction)) do
            if s.kind == "Q" and s.level then questSpell = spell end
        end
    end
    if not dropSpell and src:find("D%l:") then
        for _, s in ipairs(API.GetRecipeSources(spell, OFFLINE.faction == "Horde" and "Alliance" or "Horde")) do
            if s.kind == "D" and s.instance then dropSpell, dropRow = spell, s end
        end
    end
    if questSpell and dropSpell then break end
end

---------------------------------------------------------------------------
print("-- without Craft Exchange")
---------------------------------------------------------------------------
check("Craft Exchange not available", not PH.CX.Available())
check("ProfessionHubAPI is published with version 1", type(API) == "table" and API.version == 1)
check("quest sources carry the quest level", questSpell ~= nil)
check("dungeon drops carry the instance and the entrance flag",
    dropRow ~= nil and type(dropRow.instance) == "number" and (dropRow.entrance == true or dropRow.entrance == nil))
local rows = API.GetRecipeSources(questSpell)
rows[1].name = "changed by the caller"
check("GetRecipeSources returns copies", PH.Sources:For(questSpell, OFFLINE.faction)[1].name ~= "changed by the caller")
local notSoldSpell, notSoldNpc = next(PH.RecipeNotSold)
notSoldNpc = notSoldNpc and tonumber(notSoldNpc:match("%d+"))
check("GetNotSold gives the npc ids", notSoldNpc and API.GetNotSold(notSoldSpell)[notSoldNpc] == true)
check("GetNotSold of an unknown recipe is empty", next(API.GetNotSold(1)) == nil)
UI.cfg().tab = "route"
UI:Refresh()
check("no Craft Exchange button on the route", not UI.views.route.cx:IsShown())
alt = true
local missingRows = PH.Missing:List(c, line, {})
local ok = pcall(UI.views.missing.click, nil, missingRows[1], "LeftButton")
check("Alt-click in Missing without Craft Exchange does not error", ok)
alt = false

-- Reputation
local need = PH.Rep.Requirement(576, 5)
check("requirement: Friendly needed, Neutral held, not met", need and need.needLabel == "Friendly" and need.mineLabel == "Neutral"
    and need.met == false)
check("requirement text", PH.Rep.Text(need) == "reputation with Timbermaw Hold: Friendly (you: Neutral)")
check("requirement text, bare", PH.Rep.Text(need, false, true) == "Timbermaw Hold: Friendly (you: Neutral)")
check("label match ignores case and colour", PH.Rep.FromLabel("|cffffffffFRIENDLY|r ") == 5)
myStanding[576] = 6
check("met once the standing is high enough", PH.Rep.Requirement(576, 5).met == true)
check("a faction never met still has a name", PH.Rep.Requirement(270, 7).name == "Zandalar Tribe")
local recipeItem, recipeSpell = next(PH.RecipeItems)
C_TooltipInfo = {
    GetItemByID = function(id) return { lines = { { leftText = "Pattern" }, { leftText = "Requires Cenarion Circle - Honored" } } } end,
    GetMerchantItem = function(i) return { lines = { { leftText = "Requires Timbermaw Hold - Revered" } } } end,
}
local fname, standing = PH.Rep.FromItem(recipeItem)
check("reads a requirement from an item tooltip", fname == "Cenarion Circle" and standing == 6)
local realGUID = UnitGUID
UnitGUID = function(unit) if unit == "npc" then return "Creature-0-1-2-3-11557-00001" end return realGUID(unit) end
GetMerchantNumItems = function() return 2 end
GetMerchantItemID = function(i) return i == 1 and recipeItem or 2589 end
check("records one recipe at a merchant", PH.Rep.RecordMerchant() == 1)
local seen = PH.Rep.ForVendor(recipeSpell, 11557)
check("the vendor's recorded requirement wins", seen and seen.name == "Timbermaw Hold" and seen.need == 7)
UnitGUID = realGUID

-- The docked window on any anchor
local cxWindow = anchorFrame()
API.OpenWindow({ anchor = cxWindow, skillLine = line, tab = "missing", recipeID = missingRows[1] and missingRows[1].id })
check("OpenWindow docks to the given frame", API.IsWindowShown() and UI.DockedTo() == cxWindow)
check("OpenWindow chose the tab", UI.cfg().tab == "missing")
API.OpenWindow({ anchor = cxWindow, toggle = true })
check("toggle closes it again", not API.IsWindowShown())
API.OpenWindow({ anchor = cxWindow })
cxWindow:Hide()
check("closes together with the anchor", not API.IsWindowShown())
check("OpenWindow without arguments does not error", pcall(API.OpenWindow) and pcall(API.OpenWindow, "junk"))
UI:Toggle("route")

---------------------------------------------------------------------------
print("-- with a fake Craft Exchange")
---------------------------------------------------------------------------
local calls, callbacks, lists = {}, {}, {}
local unknown = {}                                     -- recipes the fake hasn't "read" yet
CraftExchangeAPI = {
    version = 1,
    AddToShoppingList = function(entries, name, opts)
        calls[#calls + 1] = { entries = entries, name = name, opts = opts }
        name = name or "Selected"
        if opts and opts.replace then lists[name] = {} end
        lists[name] = lists[name] or {}
        local added, skipped = 0, {}
        for _, e in ipairs(entries) do
            if e.recipe and unknown[e.recipe] then skipped[#skipped + 1] = { recipe = e.recipe, crafts = e.crafts, reason = "unknown recipe" }
            else added = added + 1 table.insert(lists[name], e) end
        end
        return added, skipped, name
    end,
    GetShoppingLists = function()
        local out = {}
        for name, entries in pairs(lists) do out[#out + 1] = { name = name, entries = entries } end
        return out
    end,
    RegisterCallback = function(event, fn, owner) callbacks[event] = { fn = fn, owner = owner } end,
    UnregisterCallback = function(event, owner) if callbacks[event] and callbacks[event].owner == owner then callbacks[event] = nil end end,
    GetRecipeWays = function(spell)
        return { { kind = "vendor", npcID = 9999, name = "Fake vendor",
            reputation = { factionID = 576, name = "Timbermaw Hold", standing = 8 } } }
    end,
    OpenCraftWindow = function(line, recipe) calls[#calls + 1] = { open = line, recipe = recipe } end,
    Broken = function() error("boom") end,
}
check("Craft Exchange available", PH.CX.Available())
check("a failing Craft Exchange call returns nil, no error", PH.CX.Call("Broken") == nil and PH.CX.Call("Missing") == nil)
PH.CX.Register()
check("listens to the three shopping events as ProfessionHub", callbacks.SHOPPING_LIST_CHANGED
    and callbacks.SHOPPING_ENTRY_DONE and callbacks.SHOPPING_LIST_DELETED and callbacks.SHOPPING_ENTRY_DONE.owner == "ProfessionHub")
check("per-vendor reputation from Craft Exchange", (PH.Rep.ForVendor(recipeSpell, 9999) or {}).need == 8)
check("own standing found by faction name alone", PH.Rep.Requirement(nil, 5, "Timbermaw Hold").mine == 6)
local listed = {}
for _, r in ipairs(PH.Missing:List(c, line, {})) do if r.id then listed[r.id] = r end end
local noSource
for v in (PH.RecipeLines[line] or ""):gmatch("%d+") do
    local id = tonumber(v)
    if listed[id] and #PH.Sources:For(id, OFFLINE.faction) == 0 then noSource = id break end
end
check("test data has a missing recipe with no source", noSource ~= nil)
check("a recipe with no source shows its reputation in the list", noSource and listed[noSource].kind == "R"
    and listed[noSource].best.name == "Timbermaw Hold" and listed[noSource].best.standing == 8)

UI.cfg().tab = "route"
UI:Refresh()
local view = UI.views.route
check("Craft Exchange button shown on the route", view.cx:IsShown())
local route = UI.views.route.__cache and UI.views.route.__cache.route or PH.Route:For(
    PH.Route.Subject(OFFLINE.guid, c, line), "cheapest")
local entries = PH.CX.RouteEntries(route)
local items, whole, recipes = 0, true, 0
for _, e in ipairs(entries) do
    if e.item then items = items + 1 whole = whole and e.count == math.floor(e.count) and e.count > 0 end
    if e.recipe then recipes = recipes + 1 end
end
check("route becomes material items in whole numbers, no crafts", items > 0 and whole and recipes == 0)
local want = {}
for _, b in ipairs(route.brackets) do for _, e in ipairs(b.items) do want[e.itemID] = (want[e.itemID] or 0) + e.need end end
local same = true
for _, e in ipairs(entries) do same = same and math.ceil(want[e.item] - 0.001) == e.count want[e.item] = nil end
check("items match the stretch headers' materials", same and next(want) == nil)
calls = {}
view.cx:GetScript("OnClick")()
local first = calls[1]
check("sent with replace and open, named after the route", first and first.opts.replace and first.opts.open
    and first.name:find(" route %d+%-%d+$") ~= nil and #calls == 1)
local bk = route.brackets[#route.brackets]
local header
for _, r in ipairs(UI.rows or {}) do if r.header and r.cap == bk.cap then header = r end end
header = header or { header = true, cap = bk.cap, bracket = bk }
check("stretch header offers the Alt-click", (view.headerHint(header) or ""):find("Alt%-click") ~= nil)
calls = {}
view.headerClick(nil, header)
local part = calls[1]
local partCount = 0
for _, e in ipairs(bk.items) do if e.need > 0 then partCount = partCount + 1 end end
check("Alt-click on a stretch sends only its materials to its own list", part and #part.entries == partCount
    and part.name:find(" route ") == nil and part.name:find("%d+%-%d+$") ~= nil and part.opts.replace)
local listName = first and first.name
UI:Refresh()
check("route shows how much is left", (view.summary.__text or ""):find("Craft Exchange: %d+ left") ~= nil)
local lines = {}
GameTooltip = setmetatable({ AddLine = function(_, t) lines[#lines + 1] = tostring(t) end,
    AddDoubleLine = function(_, l, r) lines[#lines + 1] = tostring(l) .. " | " .. tostring(r) end }, getmetatable(CreateFrame()))
local vendorRow
for _, r in ipairs(missingRows) do
    for _, s in ipairs(r.sources) do if s.kind == "V" and not vendorRow then vendorRow = r end end
end
lines = {}
local tipOk = vendorRow and pcall(UI.views.missing.tooltip, nil, vendorRow)
local shown = table.concat(lines, "\n")
check("Missing tooltip shows a vendor's reputation next to your standing", tipOk and shown:find("\nNeeds .*reputation with .*%(you: ") ~= nil)
check("Missing tooltip offers Alt-click when Craft Exchange is there", shown:find("Alt%-click: add the recipe item") ~= nil)
check("Craft Exchange's callback reaches ProfessionHub without error",
    pcall(callbacks.SHOPPING_LIST_CHANGED.fn, "SHOPPING_LIST_CHANGED", listName))

alt = true
calls = {}
UI.views.missing.click(nil, missingRows[1], "LeftButton")
check("Alt-click in Missing adds the recipe item", calls[1] and calls[1].name == UI.RECIPE_LIST and calls[1].entries[1].item ~= nil)
local knownId = next(OFFLINE.known)
calls = {}
UI.views.known.click(nil, { id = knownId, line = line })
check("Alt-click in Known opens Craft Exchange's crafting window", calls[1] and calls[1].open == line and calls[1].recipe == knownId)
alt = false

PH.CX.SetEnabled(false)
check("/ph cx off: not available and callbacks removed", not PH.CX.Available() and callbacks.SHOPPING_LIST_CHANGED == nil)
UI:Refresh()
check("/ph cx off: route button hidden", not view.cx:IsShown())
PH.CX.SetEnabled(true)
check("/ph cx on: available and listening again", PH.CX.Available() and callbacks.SHOPPING_LIST_CHANGED ~= nil)

print(("cx checks: %d passed, %d failed"):format(passes, fails))
if fails > 0 then error("cx checks failed") end
