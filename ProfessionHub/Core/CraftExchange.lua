-- ProfessionHub: optional link with Craft Exchange (a friend's addon, decided 2026-12-15) through its public
-- CraftExchangeAPI table. Runtime calls only: nothing of Craft Exchange is copied or bundled. Without Craft Exchange,
-- or with /ph cx off, every function here returns nil and no Craft Exchange button is shown.
local _, PH = ...

local CX = {}
PH.CX = CX

local LISTENER = "ProfessionHub"

-- Craft Exchange is installed, loaded and the link is on.
function CX.Available()
    return PH.db ~= nil and PH.db.settings.craftExchange ~= false and type(_G.CraftExchangeAPI) == "table"
end

-- Calls CraftExchangeAPI[fn](...) guarded: nil when unavailable, missing (older version) or when it errors.
function CX.Call(fn, ...)
    if not CX.Available() then return nil end
    local f = _G.CraftExchangeAPI[fn]
    if type(f) ~= "function" then return nil end
    local result = { pcall(f, ...) }
    if not result[1] then
        PH.CX.lastError = tostring(result[2])
        return nil
    end
    return unpack(result, 2, table.maxn(result))
end

function CX.Has(fn)
    return CX.Available() and type(_G.CraftExchangeAPI[fn]) == "function"
end

---------------------------------------------------------------------------
-- How to learn a recipe, from Craft Exchange's own data (per-vendor reputation, currencies). Cached per session.
---------------------------------------------------------------------------
local ways = {}
function CX.Ways(spellID)
    if not CX.Has("GetRecipeWays") then return nil end
    if ways[spellID] == nil then
        local got = CX.Call("GetRecipeWays", spellID)
        ways[spellID] = type(got) == "table" and got or false
    end
    return ways[spellID] or nil
end
PH:On("MERCHANT_SHOW", function() wipe(ways) end)       -- Craft Exchange learns vendors as they are visited

---------------------------------------------------------------------------
-- Shopping lists
---------------------------------------------------------------------------
function CX.ListSize(name)
    for _, list in ipairs(CX.Call("GetShoppingLists") or {}) do
        if list.name == name then return #(list.entries or {}) end
    end
end

-- Adds entries; recipes Craft Exchange hasn't read yet are added as their materials instead.
-- Returns added, name, asMaterials (recipes that went in as materials), or nil when Craft Exchange can't take them.
function CX.Add(entries, name, opts)
    if not CX.Has("AddToShoppingList") or #entries == 0 then return nil end
    local added, skipped, listName = CX.Call("AddToShoppingList", entries, name, opts)
    if added == nil then return nil end
    local extra, asMaterials = {}, 0
    for _, s in ipairs(skipped or {}) do
        if s.recipe and s.crafts then
            asMaterials = asMaterials + 1
            for _, r in ipairs(PH.Prices.ReagentsOf(s.recipe)) do
                extra[r.itemID] = (extra[r.itemID] or 0) + r.qty * s.crafts
            end
        end
    end
    local items = {}
    for itemID, count in pairs(extra) do items[#items + 1] = { item = itemID, count = math.ceil(count) } end
    table.sort(items, function(a, b) return a.item < b.item end)
    if #items > 0 then
        local more = CX.Call("AddToShoppingList", items, listName or name, { open = opts and opts.open })
        added = added + (tonumber(more) or 0)
    end
    return added, listName or name, asMaterials
end

-- The list a route goes to: "<Profession> route <from>-<to>"; a route sent again replaces its list.
function CX.RouteListName(route)
    return ("%s route %d-%d"):format(PH.MissingUI.profName(route.skillLine), route.from, route.to)
end

-- One craft entry per recipe of the route (parts included), plus tools the character doesn't hold.
function CX.RouteEntries(route)
    local crafts, order, tools = {}, {}, {}
    for _, s in ipairs(route.steps or {}) do
        if (s.kind == "craft" or s.kind == "part") and s.recipeID and s.crafts and s.crafts > 0 then
            if not crafts[s.recipeID] then order[#order + 1] = s.recipeID end
            crafts[s.recipeID] = (crafts[s.recipeID] or 0) + s.crafts
        end
        if s.tool and not tools[s.tool] then tools[s.tool] = true end
    end
    local entries = {}
    for _, id in ipairs(order) do entries[#entries + 1] = { recipe = id, crafts = math.ceil(crafts[id] - 0.001) } end
    for item in pairs(tools) do
        if (C_Item.GetItemCount(item, true) or 0) == 0 then entries[#entries + 1] = { item = item, count = 1 } end
    end
    return entries
end

function CX.SendRoute(route)
    return CX.Add(CX.RouteEntries(route), CX.RouteListName(route), { replace = true, open = true })
end

function CX.OpenCraft(skillLine, recipeID)
    if CX.Has("OpenCraftWindow") then CX.Call("OpenCraftWindow", skillLine, recipeID) return true end
end

-- Craft Exchange tells us when its lists change, so the route can show what is left.
local registered
local function register()
    if registered or not CX.Has("RegisterCallback") then return end
    registered = true
    for _, event in ipairs({ "SHOPPING_LIST_CHANGED", "SHOPPING_ENTRY_DONE", "SHOPPING_LIST_DELETED" }) do
        CX.Call("RegisterCallback", event, function(_, listName) PH:Fire("CX_SHOPPING", event, listName) end, LISTENER)
    end
end
CX.Register = register
PH:On("PLAYER_LOGIN", function() PH:After(1, register) end)

function CX.SetEnabled(on)
    if not on and registered and type(_G.CraftExchangeAPI) == "table" then   -- stop listening before switching off
        for _, event in ipairs({ "SHOPPING_LIST_CHANGED", "SHOPPING_ENTRY_DONE", "SHOPPING_LIST_DELETED" }) do
            CX.Call("UnregisterCallback", event, LISTENER)
        end
        registered = false
    end
    PH.db.settings.craftExchange = on and true or false
    if on then register() end
    PH:Fire("CX_SHOPPING")
end
