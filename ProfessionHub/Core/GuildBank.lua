-- ProfessionHub: the guild bank window and item tooltips for the guild's lists (Core/Guild.lua).
--   Opening the guild bank counts the items on the bank needs list (every tab this character may view) and shares
--   the counts; it also opens the Guild window on its Bank needs tab (setting guildAutoOpen).
--   Item tooltips show the bank need ("Guild bank needs 20, has 5") and open requests for that item.
local _, PH = ...

local Bank = {}
PH.GuildBank = Bank

local SLOTS = MAX_GUILDBANK_SLOTS_PER_TAB or 98
local isOpen = false

local function itemIDOf(link)
    return link and tonumber(link:match("|Hitem:(%d+)")) or nil
end

-- Count every viewable tab. Tabs the server has not sent yet read as empty, so this runs again as they arrive.
local function count()
    if not isOpen or not PH.me or not PH.me.guild then return end
    local counts, seen = {}, 0
    for tab = 1, (GetNumGuildBankTabs and GetNumGuildBankTabs() or 0) do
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
    if seen > 0 then
        Bank.lastCounts = counts
        PH.Guild.SetStock(counts)
    end
end

local function opened()
    if isOpen then return end
    isOpen = true
    for tab = 1, (GetNumGuildBankTabs and GetNumGuildBankTabs() or 0) do
        local _, _, viewable = GetGuildBankTabInfo(tab)
        if viewable and QueryGuildBankTab then QueryGuildBankTab(tab) end   -- ask the server for every tab's items
    end
    PH:Debounce("guildbank-count", 1.5, count)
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
PH:On("GUILDBANKBAGSLOTS_CHANGED", function() if isOpen then PH:Debounce("guildbank-count", 1.5, count) end end)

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
