-- ProfessionHub: the guild bank window and item tooltips for the guild's lists (Core/Guild.lua).
--   Opening the guild bank counts the items on the bank needs list (every tab this character may view) and shares
--   the counts; it also opens the Guild window on its Bank needs tab (setting guildAutoOpen).
--   Item tooltips show the bank need ("Guild bank needs 20, has 5") and open requests for that item.
local _, PH = ...

local Bank = {}
PH.GuildBank = Bank

local SLOTS = MAX_GUILDBANK_SLOTS_PER_TAB or 98
local isOpen = false
local expected, arrived, visit = 0, 0, 0   -- tabs asked for at this visit, tab updates received so far

local function itemIDOf(link)
    return link and tonumber(link:match("|Hitem:(%d+)")) or nil
end

-- Count every viewable tab. Only a count that saw every tab is shared: a tab this rank can't view would read as
-- empty and reset its items to 0 for the whole guild. Those counts stay on this client (Bank.lastCounts).
local function count()
    if not isOpen or not PH.me or not PH.me.guild then return end
    local counts, seen, tabs = {}, 0, (GetNumGuildBankTabs and GetNumGuildBankTabs() or 0)
    for tab = 1, tabs do
        local _, _, viewable = GetGuildBankTabInfo(tab)
        if viewable then
            seen = seen + 1
            for slot = 1, SLOTS do
                local id = itemIDOf(GetGuildBankItemLink(tab, slot))
                if id then
                    local _, n = GetGuildBankItemInfo(tab, slot)
                    counts[id] = (counts[id] or 0) + (n or 1)
                end
            end
        end
    end
    if seen == 0 then return end
    Bank.lastCounts = counts
    if seen < tabs then
        if not Bank.partialNoted then
            Bank.partialNoted = true
            PH.Sync.Log("bank count not shared: this rank views %d of %d tabs", seen, tabs)
        end
        return
    end
    PH.Guild.SetStock(counts)
end

-- Tabs arrive from the server one by one after QueryGuildBankTab; until they have, they read as empty.
-- So the first count waits for an update per tab asked for (or the 6 s fallback in opened()).
local function tabArrived()
    if not isOpen then return end
    arrived = arrived + 1
    if arrived >= expected then PH:Debounce("guildbank-count", 1.5, count) end
end

local function opened()
    if isOpen then return end
    isOpen = true
    expected, arrived, visit = 0, 0, visit + 1
    for tab = 1, (GetNumGuildBankTabs and GetNumGuildBankTabs() or 0) do
        local _, _, viewable = GetGuildBankTabInfo(tab)
        if viewable and QueryGuildBankTab then               -- ask the server for every tab's items
            QueryGuildBankTab(tab)
            expected = expected + 1
        end
    end
    local this = visit
    -- A tab that never sends its update: count after 6 s anyway, but only once some tab has come in (none at all:
    -- every slot still reads empty, and sharing that would reset the guild's counts to 0).
    PH:After(6, function() if isOpen and visit == this and arrived > 0 and arrived < expected then count() end end)
    if PH.db.settings.guildAutoOpen ~= false and PH.GuildUI then PH.GuildUI:OpenForBank() end
end

local function closed()
    if not isOpen then return end
    isOpen = false
    if PH.GuildUI then PH.GuildUI:CloseForBank() end
end

function Bank.IsOpen() return isOpen end

local GUILD_BANKER = Enum and Enum.PlayerInteractionType and Enum.PlayerInteractionType.GuildBanker
PH:On("PLAYER_INTERACTION_MANAGER_FRAME_SHOW", function(_, kind) if GUILD_BANKER and kind == GUILD_BANKER then opened() end end)
PH:On("PLAYER_INTERACTION_MANAGER_FRAME_HIDE", function(_, kind) if GUILD_BANKER and kind == GUILD_BANKER then closed() end end)
PH:On("GUILDBANKFRAME_OPENED", opened)
PH:On("GUILDBANKFRAME_CLOSED", closed)
PH:On("GUILDBANKBAGSLOTS_CHANGED", tabArrived)    -- also fires when items move: counts again once all tabs are in

---------------------------------------------------------------------------
-- Item tooltips
---------------------------------------------------------------------------
local function addLines(tooltip, itemID)
    if PH.db.settings.tooltips == false or not itemID then return end
    local need, have, reqs = PH.Guild.ForItem(itemID)
    if not need and not (reqs and #reqs > 0) then return end
    if need and (need.want or 0) == 0 then                   -- accepted, no target
        tooltip:AddLine(have and ("Guild bank accepts this  (has %d)"):format(have) or "Guild bank accepts this",
            0.4, 0.8, 1)
        if need.note then tooltip:AddLine("  " .. need.note, 0.8, 0.8, 0.8, true) end
    elseif need then
        local text = have and ("Guild bank needs %d  (has %d)"):format(need.want, have)
            or ("Guild bank needs %d"):format(need.want)
        local done = have and have >= need.want
        tooltip:AddLine(text, done and 0.5 or 1, done and 0.8 or 0.82, done and 0.5 or 0)
        if need.note then tooltip:AddLine("  " .. need.note, 0.8, 0.8, 0.8, true) end
    end
    for i, row in ipairs(reqs or {}) do
        if i > 3 then tooltip:AddLine(("  and %d more requests"):format(#reqs - 3), 0.6, 0.6, 0.6) break end
        tooltip:AddLine(("Guild request: %s wants %d%s"):format(row.poster, row.e.qty,
            row.e.taken and (" (taken by " .. row.e.taken .. ")") or ""), 0.4, 0.8, 1)
    end
end

if TooltipDataProcessor and Enum and Enum.TooltipDataType and Enum.TooltipDataType.Item then
    TooltipDataProcessor.AddTooltipPostCall(Enum.TooltipDataType.Item, function(tooltip, data)
        if tooltip ~= GameTooltip and tooltip ~= ItemRefTooltip then return end
        PH:Safe(addLines, tooltip, data and data.id)
    end)
else
    for _, tip in ipairs({ GameTooltip, ItemRefTooltip }) do
        if tip and tip.HookScript then
            tip:HookScript("OnTooltipSetItem", function(self)
                local _, link = self:GetItem()
                PH:Safe(addLines, self, itemIDOf(link))
            end)
        end
    end
end
