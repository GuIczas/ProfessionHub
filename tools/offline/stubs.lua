-- Minimal stand-ins for the WoW API, enough to load ProfessionHub's Core and Data files outside the game.
-- Used by tools/offline/run.py. Not shipped with the addon.
local function noop() end
local frameMeta = {}
frameMeta.__index = function(t, k)
    if k == "GetWidth" or k == "GetHeight" then return function() return 1000 end end
    if k == "GetStringWidth" or k == "GetUnboundedStringWidth" then return function() return 50 end end
    -- Visibility is tracked, like the game: frames start shown; Show, Hide and SetShown change it.
    if k == "IsShown" then return function(self) return not rawget(self, "__hidden") end end
    if k == "Show" then return function(self) rawset(self, "__hidden", nil) end end
    if k == "Hide" then return function(self) rawset(self, "__hidden", true) end end
    if k == "SetShown" then return function(self, on) rawset(self, "__hidden", (not on) or nil) end end
    if k == "IsVisible" or k == "IsMouseOver" or k == "GetChecked" then return function() return false end end
    if k == "GetText" then return function() return "" end end
    -- Scripts and text are kept, so tests can press a button (GetScript("OnClick")()) or read a label (__text).
    if k == "SetScript" then return function(self, name, fn) rawset(self, "__script_" .. name, fn) end end
    if k == "GetScript" then return function(self, name) return rawget(self, "__script_" .. name) end end
    if k == "HookScript" then return function(self, name, fn)
        local old = rawget(self, "__script_" .. name)
        rawset(self, "__script_" .. name, old and function(...) old(...) fn(...) end or fn)
    end end
    if k == "SetText" then return function(self, text) rawset(self, "__text", text) end end
    -- Event frames are remembered by event, so tests can fire one: OFFLINE_EVENT_FRAMES[event]:GetScript("OnEvent").
    if k == "RegisterEvent" then return function(self, event)
        OFFLINE_EVENT_FRAMES = OFFLINE_EVENT_FRAMES or {}
        OFFLINE_EVENT_FRAMES[event] = self
    end end
    if k == "GetValue" then return function() return 0 end end
    if k == "GetName" then return function() return "Stub" end end
    if k == "GetFont" then return function() return "font", 12, "" end end
    if k == "GetLeft" or k == "GetTop" then return function() return 100 end end
    -- Anything else is a stub that is also callable: a method call returns a fresh stub (chained calls work), and
    -- a child region (frame.Inset, box.Text) is a stub frame. Cached, so a stored field stays the same object.
    local child = setmetatable({}, frameMeta)
    rawset(t, k, child)
    return child
end
frameMeta.__call = function() return setmetatable({}, frameMeta) end
function CreateFrame() return setmetatable({}, frameMeta) end
UIParent = CreateFrame()
Minimap = CreateFrame()
date = function(fmt) return "00:00:00 " end

C_Timer = { After = noop }
function wipe(t) for k in pairs(t) do t[k] = nil end return t end
tinsert, tremove = table.insert, table.remove
function CopyTable(t)
    local c = {}
    for k, v in pairs(t) do c[k] = type(v) == "table" and CopyTable(v) or v end
    return c
end
function Mixin(o, ...) for _, m in ipairs({ ... }) do for k, v in pairs(m) do o[k] = v end end return o end
BackdropTemplateMixin = {}
UISpecialFrames, SlashCmdList = {}, {}
NUM_CHAT_WINDOWS = 0
DEFAULT_CHAT_FRAME = { AddMessage = function(_, msg) print((msg:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", ""))) end }
function GetChatWindowInfo() end
function geterrorhandler() return function(e) print("ERROR: " .. tostring(e)) end end
function GetServerTime() return os.time() end
time = os.time
function GetTime() return os.clock() end
function GetZoneText() return "Orgrimmar" end
function UnitLevel() return 60 end
C_CurrencyInfo = {}
function C_CurrencyInfo.GetCoinTextureString(c) return string.format("%dg%02ds%02dc", c / 10000, (c / 100) % 100, c % 100) end

-- The character the harness pretends to be: set by run.py.
OFFLINE = OFFLINE or {}
function UnitGUID() return OFFLINE.guid end
function UnitFactionGroup() return OFFLINE.faction end
function UnitName() return OFFLINE.name end
function IsPlayerSpell(id) return OFFLINE.known and OFFLINE.known[id] == true end
function IsInGuild() return false end
function GetGuildInfo() end
function GetNormalizedRealmName() return "" end
function GetRealmName() return "" end

C_TradeSkillUI = {
    GetTradeSkillDisplayName = function(line) return "Skill " .. line end,
    GetRecipeSchematic = function() return nil end,
    GetRecipeSourceText = function() return nil end,
    GetBaseProfessionInfo = function() return nil end,
}
C_Item = {
    GetItemCount = function() return 0 end,
    GetItemInfo = function() return nil end,
    GetItemNameByID = function() return nil end,
    RequestLoadItemDataByID = noop,
    GetItemIconByID = noop,
}
C_Spell = {
    GetSpellName = function(id) return "Spell " .. id end,
    RequestLoadSpellData = noop,
}
C_Map = { GetMapInfo = function(id) return { name = "Map " .. id } end }
C_Traits = { GetConfigIDByTreeID = function() return nil end }
Constants = { LegacyConsts = { LEGACY_TREE_PROFESSIONS_ID = 0 } }
C_AddOns = { GetAddOnMetadata = function() return "offline" end }
-- Fake prices when OFFLINE_PRICES is set (run.py goal "cheapest"): deterministic, item-dependent.
if OFFLINE_PRICES then
    GoldwrightAPI = { version = 3,
        GetPrice = function(item) return 50 + (tonumber(item) or 0) % 997 end,
        GetPriceInfo = function(item) return { time = os.time() } end,
        RegisterCallback = function() end }
end

FauxScrollFrame_Update, FauxScrollFrame_GetOffset = function() end, function() return 0 end
GameTooltip = CreateFrame()
GameTooltip_Hide = noop
STANDARD_TEXT_FONT = "font"
-- More game-like answers when OFFLINE_REAL is set: items in bags, item info with sell prices, vendor prices.
if OFFLINE_REAL then
    C_Item.GetItemCount = function(item) return (tonumber(item) or 0) % 4 end
    C_Item.GetItemInfo = function(item)
        item = tonumber(item) or 0
        return "Item " .. item, "|Hitem:" .. item .. "|h", 1, 10, 0, "", "", 20, "", 0, item % 50, 7, 0, item % 3
    end
    C_Item.GetItemNameByID = function(item) return "Item " .. item end
    Auctionator = { API = { v1 = {
        GetAuctionPriceByItemID = function(_, item) return 70 + item % 300 end,
        GetVendorPriceByItemID = function(_, item) if item % 5 == 0 then return 40 end end,
        GetAuctionAgeByItemID = function() return 3 end,
        RegisterForDBUpdate = function() end,
    } } }
    C_TradeSkillUI.GetRecipeSchematic = function(id) return { quantityMin = 1, quantityMax = id % 3 + 1 } end
    C_TradeSkillUI.GetRecipeSourceText = function() return "|cffffd100Vendor:|r Somebody" end
    C_Spell.GetSpellLink = function(id) return "spell:" .. id end
end
-- Window building (UI/Skin.lua, UI/MissingWindow.lua): template helpers and font objects.
PanelTemplates_SelectTab, PanelTemplates_DeselectTab, PanelTemplates_TabResize = noop, noop, noop
GameFontNormal, GameFontHighlight, GameFontHighlightSmall, ChatFontNormal = {}, {}, {}, {}
ShowUIPanel, OpenWorldMap = noop, noop
function IsControlKeyDown() return false end
function IsShiftKeyDown() return false end
function IsAltKeyDown() return false end
function hooksecurefunc(a, b, c)
    if type(a) == "string" then local old = _G[a]; _G[a] = function(...) old(...); b(...) end
    else local old = a[b]; a[b] = function(...) old(...); c(...) end end
end
ChatEdit_InsertLink = function() return false end
