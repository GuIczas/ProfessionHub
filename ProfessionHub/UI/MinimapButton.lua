-- ProfessionHub: a button on the minimap's edge (our own, no library). Left-click: Guild window; right-click: the main
-- window. Drag it around the minimap; /ph minimap hides or shows it. Position and visibility are per account.
local _, PH = ...

local RADIUS_PAD = 10
local button

local function settings() return PH.db.settings end

local function place()
    local angle = math.rad(settings().minimapAngle or 200)
    local r = (Minimap:GetWidth() / 2) + RADIUS_PAD
    button:ClearAllPoints()
    button:SetPoint("CENTER", Minimap, "CENTER", math.cos(angle) * r, math.sin(angle) * r)
end

local function onDragUpdate()
    local mx, my = Minimap:GetCenter()
    local scale = Minimap:GetEffectiveScale()
    local cx, cy = GetCursorPosition()
    cx, cy = cx / scale, cy / scale
    settings().minimapAngle = math.deg(math.atan2(cy - my, cx - mx)) % 360
    place()
end

local function build()
    button = CreateFrame("Button", "ProfessionHubMinimapButton", Minimap)
    button:SetSize(31, 31)
    button:SetFrameStrata("MEDIUM")
    button:SetFrameLevel(8)
    button:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    button:RegisterForDrag("LeftButton")
    button:SetHighlightTexture("Interface\\Minimap\\UI-Minimap-ZoomButton-Highlight")

    local icon = button:CreateTexture(nil, "BACKGROUND")
    icon:SetSize(20, 20)
    icon:SetPoint("TOPLEFT", 7, -5)
    icon:SetTexture("Interface\\Icons\\INV_Misc_Bag_10")
    icon:SetTexCoord(0.05, 0.95, 0.05, 0.95)
    local border = button:CreateTexture(nil, "OVERLAY")
    border:SetSize(53, 53)
    border:SetPoint("TOPLEFT")
    border:SetTexture("Interface\\Minimap\\MiniMap-TrackingBorder")

    button:SetScript("OnClick", function(_, which)
        if which == "RightButton" then PH.MissingUI:Toggle() else PH.GuildUI:Toggle() end
    end)
    button:SetScript("OnDragStart", function(self) self:SetScript("OnUpdate", onDragUpdate) end)
    button:SetScript("OnDragStop", function(self) self:SetScript("OnUpdate", nil) end)
    button:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_LEFT")
        GameTooltip:AddLine("ProfessionHub")
        GameTooltip:AddLine("Left-click: guild requests and bank needs", 1, 1, 1)
        GameTooltip:AddLine("Right-click: missing recipes, route, known", 1, 1, 1)
        GameTooltip:AddLine("Drag: move  -  /ph minimap: hide", 0.6, 0.6, 0.6)
        GameTooltip:Show()
    end)
    button:SetScript("OnLeave", function() GameTooltip:Hide() end)
    place()
end

function PH.SetMinimapButton(show)
    settings().minimapHidden = not show
    if show and not button then build() end
    if button then button:SetShown(show) end
end

PH:On("PLAYER_LOGIN", function()
    if not settings().minimapHidden then PH:Safe(build) end
end)
