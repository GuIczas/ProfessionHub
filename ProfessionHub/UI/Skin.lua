-- ProfessionHub: the look. Every window builds from these helpers, so the whole look is changed here.
-- Decided 2026-12-14: the game's own look (like the profession window): ButtonFrameTemplate with a portrait,
-- tabs along the bottom edge, red panel buttons, the game's search box and checkboxes, recipe-list rows.
-- Each helper falls back to the earlier flat skin (2026-12-13) when this client lacks a template, so a missing
-- template changes the look, never breaks the window.
local _, PH = ...

local Skin = {}
PH.Skin = Skin

local WHITE = "Interface\\Buttons\\WHITE8X8"

-- Palette (r, g, b[, a]): the game's text colours, and the flat fallback's surfaces.
Skin.C = {
    bg       = { 0.067, 0.067, 0.078, 0.96 },
    bar      = { 0.035, 0.035, 0.043, 1 },
    border   = { 0.22, 0.22, 0.25, 1 },
    control  = { 0.13, 0.13, 0.15, 1 },
    hover    = { 0.19, 0.19, 0.22, 1 },
    accent   = { 1, 0.82, 0, 1 },                     -- the game's gold (NORMAL_FONT_COLOR)
    text     = { 1, 1, 1 },
    muted    = { 0.62, 0.62, 0.62 },
    stripe   = { 1, 1, 1, 0 },                        -- the profession list has no stripes
    rowHover = { 1, 1, 1, 0 },                        -- Blizzard highlight texture instead (Skin.RowHighlight)
}
local C = Skin.C

-- Source-kind colours: badge background (flat fallback only), text.
Skin.KIND = {
    T = { { 0.15, 0.31, 0.04 }, { 0.25, 1, 0.25 } },
    V = { { 0.05, 0.27, 0.49 }, { 0.45, 0.75, 1 } },
    L = { { 0.05, 0.27, 0.49 }, { 0.45, 0.75, 1 } },
    Q = { { 0.39, 0.22, 0.02 }, { 1, 0.82, 0 } },
    D = { { 0.44, 0.17, 0.07 }, { 1, 0.55, 0.35 } },
    O = { { 0.44, 0.17, 0.07 }, { 1, 0.55, 0.35 } },
    R = { { 0.24, 0.20, 0.54 }, { 0.75, 0.6, 1 } },
    X = { { 0.27, 0.27, 0.25 }, { 0.75, 0.75, 0.75 } },
}

-- Try a template; nil when this client doesn't have it.
local function make(kind, name, parent, template)
    local ok, f = pcall(CreateFrame, kind, name, parent, template)
    if ok and f then return f end
end

local function backdrop(f, bg, border)
    if not f.SetBackdrop then Mixin(f, BackdropTemplateMixin) end
    f:SetBackdrop({ bgFile = WHITE, edgeFile = WHITE, edgeSize = 1 })
    f:SetBackdropColor(unpack(bg))
    f:SetBackdropBorderColor(unpack(border or C.border))
end
Skin.Backdrop = backdrop

function Skin.Texture(parent, layer, color)
    local t = parent:CreateTexture(nil, layer or "BACKGROUND")
    t:SetTexture(WHITE)
    t:SetVertexColor(unpack(color))
    return t
end

function Skin.Text(parent, size, color, layer)
    local fs = parent:CreateFontString(nil, layer or "OVERLAY")
    fs:SetFontObject((size or 12) >= 12 and GameFontHighlight or GameFontHighlightSmall)
    if size and size ~= 12 and size ~= 11 then
        local font, _, flags = fs:GetFont()
        if font then fs:SetFont(font, size, flags) end
    end
    fs:SetTextColor(unpack(color or C.text))
    return fs
end

-- The mouse-over highlight of a list row: the game's quest-log highlight, else a flat tint.
function Skin.RowHighlight(row)
    local t = row:CreateTexture(nil, "HIGHLIGHT")
    t:SetAllPoints()
    if Skin.blizzard then
        t:SetTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight")
        t:SetBlendMode("ADD")
        t:SetAlpha(0.6)
    else
        t:SetTexture(WHITE)
        t:SetVertexColor(1, 1, 1, 0.08)
    end
    return t
end

---------------------------------------------------------------------------
-- Window
---------------------------------------------------------------------------
local function flatWindow(name, width, height)
    local f = CreateFrame("Frame", name, UIParent, "BackdropTemplate")
    f:SetSize(width, height)
    backdrop(f, C.bg)
    local bar = Skin.Texture(f, "BORDER", C.bar)
    bar:SetPoint("TOPLEFT", 1, -1)
    bar:SetPoint("TOPRIGHT", -1, -1)
    bar:SetHeight(22)
    f.title = Skin.Text(f, 13)
    f.title:SetPoint("LEFT", bar, "LEFT", 10, 0)
    local close = CreateFrame("Button", nil, f, "UIPanelCloseButton")
    close:SetPoint("TOPRIGHT", 2, 2)
    f.CloseButton = close
    function f:SetTitle(text) self.title:SetText(text) end
    return f
end

-- A movable window with a title, a close button and (Blizzard look) a portrait icon: f:SetTitle(text),
-- f:SetIcon(texture), f.dragHandle (the title bar), f.Inset (the list's sunken area, or nil).
function Skin.Window(name, width, height)
    local f = make("Frame", name, UIParent, "ButtonFrameTemplate")
    Skin.blizzard = f ~= nil and f.SetTitle ~= nil
    if not Skin.blizzard then
        if f then f:Hide() end
        f = flatWindow(name, width, height)
    end
    f:SetSize(width, height)
    f:SetFrameStrata("HIGH")
    f:SetToplevel(true)
    f:EnableMouse(true)
    f:SetMovable(true)
    f:SetClampedToScreen(true)

    -- Drag handle over the title bar, left of the close button.
    local handle = CreateFrame("Frame", nil, f)
    handle:SetPoint("TOPLEFT", Skin.blizzard and 58 or 1, 0)
    handle:SetPoint("TOPRIGHT", -26, 0)
    handle:SetHeight(22)
    handle:EnableMouse(true)
    handle:RegisterForDrag("LeftButton")
    f.dragHandle = handle

    function f:SetIcon(texture)
        if not texture then return end
        if self.SetPortraitToAsset then
            pcall(self.SetPortraitToAsset, self, texture)
        elseif self.SetPortraitTextureRaw then
            pcall(self.SetPortraitTextureRaw, self, texture)
        end
    end
    f:SetIcon("Interface\\Icons\\INV_Misc_Book_09")
    return f
end

-- The sunken area under the list, from `top` (offset from the window's top) to the bottom bar.
function Skin.ListArea(f, top)
    if Skin.blizzard and f.Inset then
        f.Inset:ClearAllPoints()
        f.Inset:SetPoint("TOPLEFT", 4, top)
        f.Inset:SetPoint("BOTTOMRIGHT", -6, 26)
        return f.Inset
    end
    local bg = CreateFrame("Frame", nil, f, "BackdropTemplate")
    bg:SetPoint("TOPLEFT", 10, top)
    bg:SetPoint("BOTTOMRIGHT", -10, 30)
    backdrop(bg, { 0, 0, 0, 0.25 })
    return bg
end

-- Tabs along the window's bottom edge, like the profession and character windows: returns the tab buttons.
-- tab:SetSelected(bool) like a Skin.Button.
function Skin.Tabs(f, labels)
    local tabs = {}
    for i, label in ipairs(labels) do
        local tab = Skin.blizzard and make("Button", f:GetName() .. "Tab" .. i, f, "PanelTabButtonTemplate")
        if tab then
            tab:SetID(i)
            tab:SetText(label)
            if PanelTemplates_TabResize then pcall(PanelTemplates_TabResize, tab, 0) end
            if i == 1 then
                tab:SetPoint("TOPLEFT", f, "BOTTOMLEFT", 12, 2)
            else
                tab:SetPoint("TOPLEFT", tabs[i - 1], "TOPRIGHT", 3, 0)
            end
            function tab:SetSelected(on)
                if on then PanelTemplates_SelectTab(self) else PanelTemplates_DeselectTab(self) end
            end
        else
            tab = Skin.Button(f, 80, 24, label)
            if i == 1 then
                tab:SetPoint("TOPLEFT", f, "BOTTOMLEFT", 12, -2)
            else
                tab:SetPoint("LEFT", tabs[i - 1], "RIGHT", 4, 0)
            end
        end
        tabs[i] = tab
    end
    return tabs
end

---------------------------------------------------------------------------
-- Controls
---------------------------------------------------------------------------
-- A button: the game's red panel button. b:SetSelected(bool) holds its highlight and turns its text white;
-- b.label is its text (for measuring).
function Skin.Button(parent, width, height, text)
    local b = make("Button", nil, parent, "UIPanelButtonTemplate")
    if b then
        b:SetSize(width, height or 22)
        b:SetText(text or "")
        b.label = b:GetFontString()
        b:SetNormalFontObject(GameFontNormal)
        b:SetHighlightFontObject(GameFontHighlight)
        function b:SetSelected(on)
            self.selected = on
            if on then self:LockHighlight() else self:UnlockHighlight() end
            self:SetNormalFontObject(on and GameFontHighlight or GameFontNormal)
        end
        return b
    end
    -- Flat fallback
    b = CreateFrame("Button", nil, parent, "BackdropTemplate")
    b:SetSize(width, height or 22)
    backdrop(b, C.control)
    b.label = Skin.Text(b, 12)
    b.label:SetPoint("LEFT", 6, 0)
    b.label:SetPoint("RIGHT", -6, 0)
    b.label:SetWordWrap(false)
    function b:SetText(t) self.label:SetText(t) end
    function b:SetSelected(on)
        self.selected = on
        self:SetBackdropBorderColor(unpack(on and C.accent or C.border))
    end
    b:SetScript("OnEnter", function(self) self:SetBackdropColor(unpack(C.hover)) end)
    b:SetScript("OnLeave", function(self) self:SetBackdropColor(unpack(C.control)) end)
    b:SetText(text or "")
    return b
end

-- Shift-clicking an item or spell link (bags, chat, profession window) while one of our search boxes has focus
-- puts its name there, like the chat box and the auction house. Recipe-item prefixes ("Pattern: ") are dropped, so
-- a shift-clicked pattern finds its recipe.
local inputs = {}
local PREFIXES = { "Pattern", "Plans", "Recipe", "Formula", "Schematic", "Manual", "Design" }

function Skin.LinkName(link)
    local name = type(link) == "string" and link:match("|h%[(.-)%]|h")
    if not name then return nil end
    for _, p in ipairs(PREFIXES) do
        local rest = name:match("^" .. p .. ": (.+)$")
        if rest then return rest end
    end
    return name
end

local function insertLink(link)
    for _, e in ipairs(inputs) do
        if e:IsVisible() and e:HasFocus() then
            local name = e.keepFullName and type(link) == "string" and link:match("|h%[(.-)%]|h") or Skin.LinkName(link)
            if name then
                e.link, e.linkName = link, name             -- Skin.Field: which item was shift-clicked in
                e:SetText(name)
                e:SetCursorPosition(#name)
            end
            return
        end
    end
end

local hooked = false
local function hookLinks()
    if hooked then return end
    hooked = true
    if ChatEdit_InsertLink then hooksecurefunc("ChatEdit_InsertLink", insertLink) end
    if ChatFrameUtil and ChatFrameUtil.InsertLink then hooksecurefunc(ChatFrameUtil, "InsertLink", insertLink) end
end

-- A search box (the game's, with the magnifier and clear button). e.hint is the placeholder text. Use
-- HookScript("OnTextChanged", ...) so the template's own handler (placeholder, clear button) keeps working.
function Skin.Input(parent, width, placeholder)
    local e = make("EditBox", nil, parent, "SearchBoxTemplate")
    if e then
        e:SetSize(width, 20)
        e:SetAutoFocus(false)
        e.hint = type(e.Instructions) == "table" and e.Instructions or Skin.Text(e, 12, C.muted)
        e.hint:SetText(placeholder or "")
        inputs[#inputs + 1] = e
        hookLinks()
        return e
    end
    e = CreateFrame("EditBox", nil, parent, "BackdropTemplate")
    e:SetSize(width, 22)
    backdrop(e, C.control)
    e:SetFontObject(ChatFontNormal)
    e:SetTextInsets(8, 8, 0, 0)
    e:SetAutoFocus(false)
    e.hint = Skin.Text(e, 12, C.muted)
    e.hint:SetPoint("LEFT", 8, 0)
    e.hint:SetText(placeholder or "")
    e:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
    e:SetScript("OnEnterPressed", function(self) self:ClearFocus() end)
    inputs[#inputs + 1] = e
    hookLinks()
    return e
end

-- A plain text field (quantity, note, item): e:GetText(); numeric = digits only. An item shift-clicked into it is
-- remembered: Skin.FieldItemID(e) gives its item ID while the text still shows that item's name.
function Skin.Field(parent, width, placeholder, numeric)
    local e = make("EditBox", nil, parent, "InputBoxTemplate")
    if e then
        e:SetSize(width, 20)
        e:SetAutoFocus(false)
        e.hint = Skin.Text(e, 11, C.muted)
        e.hint:SetPoint("LEFT", 2, 0)
    else
        e = CreateFrame("EditBox", nil, parent, "BackdropTemplate")
        e:SetSize(width, 22)
        backdrop(e, C.control)
        e:SetFontObject(ChatFontNormal)
        e:SetTextInsets(6, 6, 0, 0)
        e:SetAutoFocus(false)
        e.hint = Skin.Text(e, 11, C.muted)
        e.hint:SetPoint("LEFT", 6, 0)
    end
    if numeric then e:SetNumeric(true) e:SetMaxLetters(5) end
    e.keepFullName = true
    e.hint:SetText(placeholder or "")
    e:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
    e:SetScript("OnEnterPressed", function(self) self:ClearFocus() end)
    e:HookScript("OnTextChanged", function(self)
        self.hint:SetShown(self:GetText() == "")
        if self.linkName and self:GetText() ~= self.linkName then self.link, self.linkName = nil, nil end
    end)
    inputs[#inputs + 1] = e
    hookLinks()
    return e
end

function Skin.FieldItemID(e)
    local id = e.link and tonumber(e.link:match("|Hitem:(%d+)"))
    if id then return id end
    local text = e:GetText()
    if text == "" then return nil end
    local get = (C_Item and C_Item.GetItemInfoInstant) or GetItemInfoInstant
    return tonumber(text) or (get and get(text)) or nil
end

-- A checkbox with its label at the right, as one frame as wide as both (so it can be anchored by either side):
-- c:GetChecked(), c:SetChecked(bool), c.onChange(checked).
-- "Collapse all" and "Expand all", side by side; onFold(true) folds every group, onFold(false) opens them.
-- Returns the holder frame: anchor it, and hide it on lists without groups.
function Skin.FoldButtons(parent, onFold)
    local holder = CreateFrame("Frame", nil, parent)
    holder:SetSize(178, 20)
    local expand = Skin.Button(holder, 84, 20, "Expand all")
    expand:SetPoint("RIGHT", 0, 0)
    expand:SetScript("OnClick", function() onFold(false) end)
    local fold = Skin.Button(holder, 90, 20, "Collapse all")
    fold:SetPoint("RIGHT", expand, "LEFT", -4, 0)
    fold:SetScript("OnClick", function() onFold(true) end)
    holder.expand, holder.collapse = expand, fold
    return holder
end

function Skin.Check(parent, label)
    local c = CreateFrame("Frame", nil, parent)
    c:SetHeight(24)
    local box = make("CheckButton", nil, c, "UICheckButtonTemplate")
    if box then
        box:SetSize(24, 24)
        box:SetPoint("LEFT")
        for _, key in ipairs({ "Text", "text" }) do       -- the template's own label: ours sits beside it
            if type(box[key]) == "table" and box[key].SetText then box[key]:SetText("") end
        end
    else
        box = CreateFrame("CheckButton", nil, c, "BackdropTemplate")
        box:SetSize(14, 14)
        box:SetPoint("LEFT", 4, 0)
        backdrop(box, C.control)
        local mark = Skin.Texture(box, "ARTWORK", C.accent)
        mark:SetPoint("TOPLEFT", 3, -3)
        mark:SetPoint("BOTTOMRIGHT", -3, 3)
        box:SetCheckedTexture(mark)
    end
    c.box = box
    c.label = c:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    c.label:SetPoint("LEFT", box, "RIGHT", 2, 0)
    c.label:SetText(label)
    c:SetWidth(28 + c.label:GetStringWidth())
    function c:SetChecked(on) self.box:SetChecked(on and true or false) end
    function c:GetChecked() return self.box:GetChecked() and true or false end
    box:SetScript("OnClick", function()
        if c.onChange then c.onChange(c:GetChecked()) end
    end)
    return c
end

-- A short coloured label at the right of a row ("Trainer", "Vendor", "Quest"...): coloured text in the game
-- look, a coloured pill in the flat one. badge:Set(kind, text).
function Skin.Badge(parent)
    local f = CreateFrame("Frame", nil, parent)
    f:SetHeight(15)
    f.bg = Skin.Texture(f, "ARTWORK", { 1, 1, 1 })
    f.bg:SetAllPoints()
    f.text = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    f.text:SetPoint("CENTER", 0, 0)
    function f:Set(kind, text)
        local col = Skin.KIND[kind] or Skin.KIND.X
        self.bg:SetShown(not Skin.blizzard)
        self.bg:SetVertexColor(unpack(col[1]))
        self.text:SetTextColor(unpack(col[2]))
        self.text:SetText(text)
        self:SetWidth(self.text:GetStringWidth() + (Skin.blizzard and 4 or 10))
    end
    return f
end

-- The scrollbar of a FauxScrollFrame. The game look keeps the template's own bar; the flat fallback slims it.
-- Returns the scrollbar (a Slider) or nil.
function Skin.Scrollbar(scrollFrame)
    local name = scrollFrame:GetName()
    local bar = scrollFrame.ScrollBar or (name and _G[name .. "ScrollBar"])
    if not (bar and bar.SetValue and bar.GetValue) then return nil end
    if Skin.blizzard then return bar end
    local ok, err = pcall(function()
        local barName = bar:GetName()
        for _, key in ipairs({ "ScrollUpButton", "ScrollDownButton" }) do
            local btn = bar[key] or (barName and _G[barName .. key])
            if btn then btn:SetAlpha(0); btn:EnableMouse(false) end
        end
        if not bar.SetThumbTexture then return end
        for _, region in ipairs({ bar:GetRegions() }) do
            if region:IsObjectType("Texture") then region:SetAlpha(0) end
        end
        bar:SetWidth(6)
        bar:SetThumbTexture(WHITE)
        local thumb = bar:GetThumbTexture()
        if thumb then
            thumb:SetAlpha(1)
            thumb:SetVertexColor(0.45, 0.45, 0.5, 0.9)
            thumb:SetSize(6, 40)
        end
    end)
    if not ok then PH:Error("scrollbar skin skipped: " .. tostring(err)) end
    return bar
end
