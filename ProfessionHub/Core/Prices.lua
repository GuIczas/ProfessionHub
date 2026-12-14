-- ProfessionHub: item prices, read at runtime from price addons when they are installed (no data copied).
-- Decided 2026-12-13: auction price from Goldwright first, then Auctionator; vendor prices from Auctionator.
-- Pricing ideas follow ProfessionsForever's Core/Prices.lua (GPL v3).
local _, PH = ...

local P = {}
PH.Prices = P

local CALLER = "ProfessionHub"
P.CUT = 0.05                                              -- auction house cut on a sale
local OLD_DAYS = 2                                        -- an auction price older than this is flagged
local MAX_DEPTH = 4                                       -- crafted reagents inside crafted reagents, at most

local function goldwright()
    local api = _G.GoldwrightAPI
    return api and api.GetPrice and api
end

local function auctionator()
    local A = _G.Auctionator
    return A and A.API and A.API.v1
end

local SOURCES = {
    goldwright = function(itemID)
        local api = goldwright()
        if not api then return end
        local ok, price = pcall(api.GetPrice, itemID)
        if ok and type(price) == "number" and price > 0 then return price end
    end,
    auctionator = function(itemID)
        local api = auctionator()
        if not api then return end
        local ok, price = pcall(api.GetAuctionPriceByItemID, CALLER, itemID)
        if ok and type(price) == "number" and price > 0 then return price end
    end,
}

-- Whether any auction price source is installed. Without one, routes fall back to Fewest crafts.
function P:Available()
    return goldwright() ~= nil or auctionator() ~= nil
end

-- Names of the installed sources, in the order they are asked, for the window's status line.
function P:SourceNames()
    local out = {}
    for _, key in ipairs(PH.db.settings.priceOrder) do
        if (key == "goldwright" and goldwright()) or (key == "auctionator" and auctionator()) then
            out[#out + 1] = key == "goldwright" and "Goldwright" or "Auctionator"
        end
    end
    return out
end

-- One item's auction price in copper, from the first source in settings.priceOrder that has one; nil if none.
-- The second result names the source.
function P:Unit(itemID)
    for _, key in ipairs(PH.db.settings.priceOrder) do
        local fn = SOURCES[key]
        local price = fn and fn(itemID)
        if price then return price, key end
    end
end

-- What a vendor sells the item for, in copper; nil when unknown (only Auctionator records vendor prices).
function P:VendorUnit(itemID)
    local api = auctionator()
    if not (api and api.GetVendorPriceByItemID) then return end
    local ok, price = pcall(api.GetVendorPriceByItemID, CALLER, itemID)
    if ok and type(price) == "number" and price > 0 then return price end
end

-- What one costs to buy: the cheaper of vendor and auction, a tie going to the vendor. Second result:
-- "vendor" or "auction". nil when neither is known.
function P:BuyUnit(itemID)
    local vendor, auction = self:VendorUnit(itemID), self:Unit(itemID)
    if vendor and not (auction and auction < vendor) then return vendor, "vendor" end
    if auction then return auction, "auction" end
end

-- Days since the auction price was seen, when that makes it old (OLD_DAYS or more); nil for a fresh price.
function P:OldDays(itemID)
    local _, source = self:Unit(itemID)
    local days
    if source == "goldwright" and GoldwrightAPI.GetPriceInfo then
        local ok, info = pcall(GoldwrightAPI.GetPriceInfo, itemID)
        if ok and info and info.time then days = (GetServerTime() - info.time) / 86400 end
    elseif source == "auctionator" then
        local api = auctionator()
        if api and api.GetAuctionAgeByItemID then
            local ok, d = pcall(api.GetAuctionAgeByItemID, CALLER, itemID)
            if ok and type(d) == "number" then days = d end
        end
    end
    if days and days >= OLD_DAYS then return math.floor(days) end
end

---------------------------------------------------------------------------
-- Recipe output and reagents (from the game data)
---------------------------------------------------------------------------
local schematics = {}
local function schematic(recipeID)
    local s = schematics[recipeID]
    if s ~= nil then return s or nil end
    local ok, sc = pcall(C_TradeSkillUI.GetRecipeSchematic, recipeID, false)
    s = ok and sc and { min = sc.quantityMin, max = sc.quantityMax } or false
    schematics[recipeID] = s
    return s or nil
end

-- Items one craft makes, a range averaged.
function P:AverageMade(recipeID)
    local s = schematic(recipeID)
    local lo, hi = s and s.min, s and s.max
    if lo and hi and lo > 0 then return (lo + hi) / 2 end
    return 1
end

-- [recipe] = { { itemID, qty } } and [item] = { recipe, ... }, from PH.ReagentUses ("recipe,qty,line;..."),
-- built on first use.
local byRecipe, byOutput
function P.ReagentsOf(recipeID)
    if not byRecipe then
        byRecipe = {}
        for itemID, data in pairs(PH.ReagentUses) do
            for recipe, qty in data:gmatch("(%d+),(%d+),%d+") do
                recipe = tonumber(recipe)
                byRecipe[recipe] = byRecipe[recipe] or {}
                table.insert(byRecipe[recipe], { itemID = itemID, qty = tonumber(qty) })
            end
        end
        for _, list in pairs(byRecipe) do table.sort(list, function(a, b) return a.itemID < b.itemID end) end
    end
    return byRecipe[recipeID] or {}
end

function P.MakersOf(itemID)
    if not byOutput then
        byOutput = {}
        for recipe, item in pairs(PH.RecipeOutputs) do
            byOutput[item] = byOutput[item] or {}
            table.insert(byOutput[item], recipe)
        end
    end
    return byOutput[itemID] or {}
end

---------------------------------------------------------------------------
-- A reagent's cheapest price: bought (vendor or auction) or crafted with a recipe this character knows.
-- Cached until the next frame, since a route prices many recipes at once.
---------------------------------------------------------------------------
local cache, clearing = {}, false
local function remember(itemID, cost)
    cache[itemID] = cost
    if not clearing then
        clearing = true
        C_Timer.After(0, function() wipe(cache) clearing = false end)
    end
end

local resolve
local function craftCost(recipeID, depth, visiting)
    local reagents = P.ReagentsOf(recipeID)
    if #reagents == 0 then return end
    local total, cut = 0, false
    for _, r in ipairs(reagents) do
        local cost, c = resolve(r.itemID, depth + 1, visiting)
        cut = cut or c
        if not cost then return nil, cut end
        total = total + cost.unit * r.qty
    end
    return { unit = total / P:AverageMade(recipeID), source = "crafted", recipe = recipeID }, cut
end

-- Transmutes and the like make each other's reagents: an item already being priced further up, or past MAX_DEPTH,
-- is priced without crafting, and such a "cut" result is not remembered.
function resolve(itemID, depth, visiting)
    local hit = cache[itemID]
    if hit ~= nil then return hit or nil, false end
    local best
    local unit, source = P:BuyUnit(itemID)
    if unit then best = { unit = unit, source = source } end
    local cut = false
    local makers = P.MakersOf(itemID)
    if #makers > 0 then
        if visiting[itemID] or depth > MAX_DEPTH then
            cut = true
        else
            visiting[itemID] = true
            for _, recipe in ipairs(makers) do
                if IsPlayerSpell(recipe) then
                    local craft, c = craftCost(recipe, depth, visiting)
                    cut = cut or c
                    if craft and not (best and best.unit <= craft.unit) then best = craft end
                end
            end
            visiting[itemID] = nil
        end
    end
    if not cut then remember(itemID, best or false) end
    return best, cut
end

-- A reagent's unit price and where it comes from ("vendor", "auction" or "crafted"); nil without a price.
function P:ReagentUnit(itemID)
    local cost = resolve(itemID, 1, {})
    if cost then return cost.unit, cost.source end
end

-- Copper as gold/silver/copper with coin icons. Forever's client has this only as C_CurrencyInfo's (seen
-- 2026-12-14: the global GetCoinTextureString is nil there); a plain-text fallback keeps it from ever failing.
local coinString = (C_CurrencyInfo and C_CurrencyInfo.GetCoinTextureString) or _G.GetCoinTextureString
function P.Format(copper)
    copper = math.floor((copper or 0) + 0.5)
    if coinString then return coinString(copper) end
    return ("%dg %ds %dc"):format(copper / 10000, (copper / 100) % 100, copper % 100)
end

-- Redraw price-dependent windows when a source reports new prices.
PH:On("PLAYER_LOGIN", function()
    local gw = goldwright()
    if gw and gw.RegisterCallback and (gw.version or 0) >= 2 then
        pcall(gw.RegisterCallback, "PRICES_CHANGED", function() PH:Fire("PRICES_CHANGED") end)
    end
    local api = auctionator()
    if api and api.RegisterForDBUpdate then
        pcall(api.RegisterForDBUpdate, CALLER, function() PH:Fire("PRICES_CHANGED") end)
    end
end)
