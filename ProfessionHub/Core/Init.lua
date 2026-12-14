-- ProfessionHub: namespace and event dispatch. Loaded first.
-- The data files in Data/ do `local _, FP = ...` and fill FP.*, so they fill this table.
local ADDON, PH = ...

PH.name = ADDON
local getMeta = (C_AddOns and C_AddOns.GetAddOnMetadata) or GetAddOnMetadata
PH.version = getMeta(ADDON, "Version") or "dev"

-- Our chat output goes to a chat tab named "ProfessionHub" when the user has one (open or docked), else to the
-- main chat frame. Looked up on every message (at most NUM_CHAT_WINDOWS = 10 checks), so creating, renaming or
-- closing the tab takes effect at once.
local OUTPUT_TAB = "ProfessionHub"

local function outputFrame()
    for i = 1, NUM_CHAT_WINDOWS or 10 do
        local name, _, _, _, _, _, shown, _, docked = GetChatWindowInfo(i)
        if name == OUTPUT_TAB and (shown or docked) and _G["ChatFrame" .. i] then return _G["ChatFrame" .. i] end
    end
    return DEFAULT_CHAT_FRAME
end

local function say(text)
    outputFrame():AddMessage(text)
end

function PH:Print(...)
    local parts = {}
    for i = 1, select("#", ...) do parts[i] = tostring((select(i, ...))) end
    say("|cff33ccffProfessionHub|r: " .. table.concat(parts, " "))
end

-- WoW: Forever hides Lua errors by default (scriptErrors 0), so our own errors are also printed to chat,
-- each distinct message once per session, besides going to the normal error handler (BugSack and the like).
local reported = {}
function PH:Error(err)
    err = tostring(err)
    if not reported[err] then
        reported[err] = true
        say("|cffff5050ProfessionHub error:|r " .. err)
    end
    geterrorhandler()(err)
end

-- Call fn(...) and report instead of failing silently. Use for timers and UI scripts.
function PH:Safe(fn, ...)
    local ok, err = pcall(fn, ...)
    if not ok then PH:Error(err) end
    return ok
end

-- Minimal event bus: PH:On("EVENT", fn) can be called any number of times per event.
local frame = CreateFrame("Frame")
local handlers = {}

function PH:On(event, fn)
    if not handlers[event] then
        -- An event this client lacks would throw and stop the calling file from loading; skip it instead.
        if not pcall(frame.RegisterEvent, frame, event) then return end
        handlers[event] = {}
    end
    table.insert(handlers[event], fn)
end

frame:SetScript("OnEvent", function(_, event, ...)
    for _, fn in ipairs(handlers[event]) do PH:Safe(fn, event, ...) end
end)

-- Internal messages between modules (not game events): PH:Listen("CHAR_UPDATED", fn), PH:Fire("CHAR_UPDATED", ...).
local listeners = {}
function PH:Listen(msg, fn)
    listeners[msg] = listeners[msg] or {}
    table.insert(listeners[msg], fn)
end
function PH:Fire(msg, ...)
    for _, fn in ipairs(listeners[msg] or {}) do PH:Safe(fn, msg, ...) end
end

-- C_Timer.After with error reporting.
function PH:After(delay, fn)
    C_Timer.After(delay, function() PH:Safe(fn) end)
end

-- Run fn once, `delay` seconds after the last call with the same key (collapses event bursts).
local pending = {}
function PH:Debounce(key, delay, fn)
    pending[key] = (pending[key] or 0) + 1
    local ticket = pending[key]
    C_Timer.After(delay, function()
        if pending[key] == ticket then PH:Safe(fn) end
    end)
end

PH:On("ADDON_LOADED", function(_, name)
    if name ~= ADDON then return end
    PH.DB:Init()
end)

PH:On("PLAYER_LOGIN", function()
    PH.DB:InitCharacter()
end)

-- Guild info is often not ready at login; refresh the character's guild key when it arrives.
PH:On("PLAYER_GUILD_UPDATE", function(_, unit)
    if unit == nil or unit == "player" then PH.DB:UpdateGuild() end
end)
PH:On("GUILD_ROSTER_UPDATE", function() PH.DB:UpdateGuild() end)
