local _, ns = ...

--[[============================================================================
  GoblinFrame v0.1.0 — UI.lua
  ----------------------------------------------------------------------------
  Purpose:
    Renders the 3-tab GoblinFrame window (/gf), auxiliary popups, expanded
    FPS/frame-time pill, and Blizzard Settings launcher.

  Contributor Architecture & Performance Notes:
    1. LAYOUT (3 TABS):
       - Tab 1 (Graphics): 5-stop tier slider, Mirror Raid toggle, Preview Diff,
         9 plain-English scenery sliders (with real measured A/B FPS tags when
         available), and 5-stage Target-FPS Results + Apply Recommended.
       - Tab 2 (Zones & Profiles): World/City/Dungeon/Raid/PvP cycling, Map Pin,
         up to 5 Named Full Profiles, GF3/GF2 Export & Import, Live Drift Log.
       - Tab 3 (Advanced & Adaptive): Adaptive Target-FPS controls, Single-
         Setting A/B Cost Tester, Static FSR/AA/Shadows/Caps, Changed CVars,
         and opt-in Anonymized Report (/gf report).
    2. ZERO MEMORY LEAKS / ZERO PER-FRAME ALLOCATIONS:
       - The FPS Pill uses a fixed 120-frame ring buffer (ringBuf / ringSortBuf)
         pre-allocated once at load time.
       - Slider debouncing tracks unique keys via debounceKeySeen (bounded).
       - Corner resize grip reuses a single OnDragUpdate handler (zero closures
         allocated on drag).
    3. WOW FOREVER 16001 CLIENT NOTES:
       - ResampleQuality values: 0=Point, 1=Bilinear, 2=Bicubic, 3=FSR 1.0.
       - DynamicRenderScale is intentionally omitted (known 1.60.1 instability).
       - waterDetail slider is capped at 2 (level 3 reported unstable).
       - Zero pairs() usage anywhere in this file.
============================================================================]]

local UI = {}
ns.UI = UI

local Engine = ns.Engine
local Presets = ns.Presets
local Bench = ns.Bench

local MAIN_W, MAIN_H = 688, 642
local DEBOUNCE_SEC = 0.3

local frame
local fpsPill
local textPopup
local reportPopup
local diffPopup
local activeTab = 1
local debounceTimers = {}
local debounceKeys = {}
local debounceKeySeen = {}
local syncingUI = false

local function CancelDebounce(key)
    if debounceTimers[key] then
        debounceTimers[key]:Cancel()
        debounceTimers[key] = nil
    end
end

function UI.CancelAllDebounces()
    for i = #debounceKeys, 1, -1 do
        local k = debounceKeys[i]
        CancelDebounce(k)
        debounceKeySeen[k] = nil
        debounceKeys[i] = nil
    end
end

local function Debounce(key, fn)
    if debounceTimers[key] then
        debounceTimers[key]:Cancel()
        debounceTimers[key] = nil
    end
    if not debounceKeySeen[key] then
        debounceKeySeen[key] = true
        debounceKeys[#debounceKeys + 1] = key
    end
    if C_Timer and C_Timer.NewTimer then
        debounceTimers[key] = C_Timer.NewTimer(DEBOUNCE_SEC, function()
            debounceTimers[key] = nil
            fn()
        end)
    else
        fn()
    end
end

-- ---- Corner Scale Grip (zero per-drag closure allocation) ----

local function AddScaleGrip(f)
    local BASE_W, BASE_H = f:GetWidth(), f:GetHeight()
    local MIN_SCALE, MAX_SCALE = 0.7, 1.5
    local db = Engine.DB()
    local saved = tonumber(db.frameScale)
    if saved then f:SetScale(math.min(MAX_SCALE, math.max(MIN_SCALE, saved))) end

    local grip = CreateFrame("Button", nil, f)
    grip:SetSize(16, 16)
    grip:SetPoint("BOTTOMRIGHT", -8, 8)
    grip:SetFrameLevel(f:GetFrameLevel() + 20)
    grip:SetNormalTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Up")
    grip:SetHighlightTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Highlight")
    grip:SetPushedTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Down")

    local function OnDragUpdate(self)
        local ui = UIParent:GetEffectiveScale()
        local x, y = GetCursorPosition()
        x, y = x / ui, y / ui
        local s = math.max((x - self.dragLeft) / BASE_W, (self.dragTop - y) / BASE_H)
        s = math.min(MAX_SCALE, math.max(MIN_SCALE, s))
        f:SetScale(s)
        f:ClearAllPoints()
        f:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", self.dragLeft / s, self.dragTop / s)
    end

    grip:SetScript("OnMouseDown", function(self, btn)
        if btn ~= "LeftButton" then return end
        local s = f:GetScale()
        self.dragLeft = f:GetLeft() * s
        self.dragTop = f:GetTop() * s
        self:SetScript("OnUpdate", OnDragUpdate)
    end)
    grip:SetScript("OnMouseUp", function(self)
        self:SetScript("OnUpdate", nil)
        Engine.DB().frameScale = math.floor(f:GetScale() * 100 + 0.5) / 100
    end)
    grip:SetScript("OnDoubleClick", function()
        local s = f:GetScale()
        local left, top = f:GetLeft() * s, f:GetTop() * s
        f:SetScale(1)
        f:ClearAllPoints()
        f:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", left, top)
        Engine.DB().frameScale = 1
    end)
    grip:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:AddLine("Drag to resize window", 1, 0.82, 0)
        GameTooltip:AddLine("Double-click to reset size", 0.8, 0.8, 0.8)
        GameTooltip:Show()
    end)
    grip:SetScript("OnLeave", function() GameTooltip:Hide() end)
end

-- ---- Widget Helpers ----

local function MakeCard(parent, width, height)
    local card = CreateFrame("Frame", nil, parent, "BackdropTemplate")
    card:SetSize(width, height)
    card:SetBackdrop({
        bgFile = "Interface\\Buttons\\WHITE8X8",
        edgeFile = "Interface\\Buttons\\WHITE8X8",
        edgeSize = 1,
    })
    card:SetBackdropColor(0.10, 0.088, 0.070, 0.90)
    card:SetBackdropBorderColor(0.32, 0.26, 0.16, 0.95)
    return card
end

-- Sleek flat dark-gold button matching the GoblinFrame aesthetic (crimson accent when isPrimary=true).
-- Automatically expands width if the label text exceeds minWidth so text NEVER clips or juts out.
local function MakeButton(parent, width, height, text, onClick, isPrimary, fixedWidth)
    local b = CreateFrame("Button", nil, parent, "BackdropTemplate")
    b:SetHeight(height)
    b:SetBackdrop({
        bgFile = "Interface\\Buttons\\WHITE8X8",
        edgeFile = "Interface\\Buttons\\WHITE8X8",
        edgeSize = 1,
    })

    local fs = b:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    fs:SetPoint("CENTER", 0, 0)
    b.labelFs = fs
    b.isPrimary = isPrimary and true or false
    b.minWidth = width
    b.fixedWidth = fixedWidth and true or false

    local function ApplyVisualState(self, hovered)
        local enabled = self:IsEnabled()
        if not enabled then
            self:SetBackdropColor(0.11, 0.10, 0.085, 0.65)
            self:SetBackdropBorderColor(0.28, 0.24, 0.17, 0.65)
            self.labelFs:SetTextColor(0.50, 0.46, 0.39, 1)
        elseif self.isPrimary then
            if hovered then
                self:SetBackdropColor(0.46, 0.14, 0.11, 0.98)
                self:SetBackdropBorderColor(0.86, 0.68, 0.30, 1)
            else
                self:SetBackdropColor(0.36, 0.10, 0.08, 0.96)
                self:SetBackdropBorderColor(0.68, 0.50, 0.22, 0.98)
            end
            self.labelFs:SetTextColor(1.0, 0.85, 0.28, 1)
        else
            if hovered then
                self:SetBackdropColor(0.20, 0.17, 0.13, 0.98)
                self:SetBackdropBorderColor(0.72, 0.58, 0.30, 1)
            else
                self:SetBackdropColor(0.14, 0.12, 0.095, 0.95)
                self:SetBackdropBorderColor(0.38, 0.31, 0.19, 0.95)
            end
            self.labelFs:SetTextColor(0.92, 0.89, 0.82, 1)
        end
    end
    b.ApplyVisualState = ApplyVisualState

    function b:SetText(str)
        self.labelFs:SetText(str or "")
        if self.fixedWidth then
            self:SetWidth(self.minWidth)
        else
            local textW = math.ceil(self.labelFs:GetStringWidth() or 0)
            self:SetWidth(math.max(self.minWidth, textW + 22))
        end
    end

    local origSetEnabled = b.SetEnabled
    function b:SetEnabled(flag)
        origSetEnabled(self, flag)
        self:ApplyVisualState(false)
    end

    b:SetScript("OnEnter", function(self) self:ApplyVisualState(true) end)
    b:SetScript("OnLeave", function(self) self:ApplyVisualState(false) end)
    b:SetScript("OnClick", onClick)
    b:SetText(text)
    b:ApplyVisualState(false)
    return b
end

local function ColorGrade(grade)
    if grade == "Smooth" then return "|cff6ee78aSmooth|r" end
    if grade == "Minor Dips" then return "|cffffcc44Minor Dips|r" end
    return "|cffff6666Struggling|r"
end

-- ---- 9 Plain-English Fine-Tune Sliders (Tab 1) ----

local COST_TAG = {
    low  = " |cff6ee78a[Low]|r",
    med  = " |cffffcc44[Med]|r",
    high = " |cffff7766[High]|r",
}

local FINE_SLIDERS = {
    {
        key = "sharpness", label = "Sharpness", cost = "low",
        min = 0, max = 100, step = 5,
        read = function()
            local v = tonumber(Engine.GetCVar("ResampleSharpness"))
            if v == nil then return 55 end
            return math.max(0, math.min(100, math.floor((1 - v / 2.0) * 100 + 0.5)))
        end,
        fmt = function(v) return ("%d%%"):format(v) end,
        apply = function(v)
            local cvarVal = math.floor((2.0 * (1 - v / 100)) * 100 + 0.5) / 100
            Engine.ApplyOperations(("Sharpness %d%%"):format(v), {
                { name = "ResampleSharpness", value = cvarVal, valueType = "number" },
            }, { clearTierKey = true })
        end,
    },
    {
        key = "grassDensity", label = "Grass Thickness", cost = "high", abKey = "grassDensity",
        min = 16, max = 256, step = 8,
        read = function() return tonumber(Engine.GetCVar("groundEffectDensity")) or 48 end,
        fmt = function(v) return tostring(v) end,
        apply = function(v) Engine.ApplySingle("groundEffectDensity", v) end,
    },
    {
        key = "grassDist", label = "Grass View Range", cost = "med",
        min = 40, max = 500, step = 10,
        read = function() return tonumber(Engine.GetCVar("groundEffectDist")) or 320 end,
        fmt = function(v) return ("%d yd"):format(v) end,
        apply = function(v) Engine.ApplySingle("groundEffectDist", v) end,
    },
    {
        key = "viewDist", label = "World View Distance", cost = "high", abKey = "viewDist",
        min = 3000, max = 15000, step = 500,
        read = function() return tonumber(Engine.GetCVar("farclip")) or 10000 end,
        fmt = function(v) return tostring(v) end,
        apply = function(v)
            Engine.ApplyOperations(("World View Distance %d"):format(v), {
                { name = "farclip", value = v, valueType = "number" },
                { name = "horizonClip", value = v, valueType = "number" },
            }, { clearTierKey = true })
        end,
    },
    {
        key = "fogDist", label = "Distant Mist / Fog", cost = "low",
        min = 400, max = 6000, step = 200,
        read = function() return tonumber(Engine.GetCVar("horizonStart")) or 4000 end,
        fmt = function(v) return tostring(v) end,
        apply = function(v) Engine.ApplySingle("horizonStart", v) end,
    },
    {
        key = "propDist", label = "Prop Draw Distance", cost = "high",
        min = 50, max = 500, step = 10,
        read = function() return tonumber(Engine.GetCVar("lodObjectFadeScale")) or 150 end,
        fmt = function(v) return ("%d%%"):format(v) end,
        apply = function(v) Engine.ApplySingle("lodObjectFadeScale", v) end,
    },
    {
        key = "tinyProps", label = "Tiny Prop Detail", cost = "med",
        min = 0, max = 100, step = 5,
        read = function()
            local c = tonumber(Engine.GetCVar("lodObjectCullSize")) or 14
            local pct = math.floor((1 - (math.max(1, math.min(35, c)) - 1) / 34) * 100 + 0.5)
            return math.floor((pct / 5) + 0.5) * 5
        end,
        fmt = function(v) return ("%d%%"):format(v) end,
        apply = function(v)
            local c = math.max(1, math.min(35, math.floor(1 + (1 - v / 100) * 34 + 0.5)))
            Engine.ApplyOperations(("Tiny Prop Detail %d%%"):format(v), {
                { name = "lodObjectCullSize", value = c, valueType = "number" },
            }, { clearTierKey = true })
        end,
    },
    {
        key = "terrainDist", label = "Ground & Hill Detail", cost = "med",
        min = 200, max = 1000, step = 25,
        read = function() return tonumber(Engine.GetCVar("terrainLodDist")) or 650 end,
        fmt = function(v) return tostring(v) end,
        apply = function(v) Engine.ApplySingle("terrainLodDist", v) end,
    },
    {
        key = "buildingDist", label = "Building Detail Range", cost = "med",
        min = 250, max = 800, step = 25,
        read = function() return tonumber(Engine.GetCVar("wmoLodDist")) or 400 end,
        fmt = function(v) return tostring(v) end,
        apply = function(v) Engine.ApplySingle("wmoLodDist", v) end,
    },
}

-- ---- Curated Advanced Controls (Tab 3) ----

-- Build 71139 exact ResampleQuality labels (0=Point, 1=Bilinear, 2=Bicubic, 3=FSR 1.0)
local RESAMPLE_NAMES = { [0] = "Point", [1] = "Bilinear", [2] = "Bicubic", [3] = "FSR 1.0" }
local AA_NAMES = { [0] = "Off", [1] = "FXAA Low", [2] = "FXAA High", [3] = "CMAA", [4] = "CMAA2" }

local ADV_SLIDERS = {
    {
        key = "renderScale", label = "Static Render Scale",
        min = 50, max = 100, step = 5,
        read = function() return math.floor(((tonumber(Engine.GetCVar("RenderScale")) or 1.0) * 100) + 0.5) end,
        fmt = function(v) return ("%d%%"):format(v) end,
        apply = function(v) Engine.ApplySingle("RenderScale", math.floor(v) / 100) end,
    },
    {
        key = "resample", label = "Upscale / Resample",
        min = 0, max = 3, step = 1,
        read = function() return tonumber(Engine.GetCVar("ResampleQuality")) or 3 end,
        fmt = function(v) return RESAMPLE_NAMES[v] or tostring(v) end,
        apply = function(v) Engine.ApplySingle("ResampleQuality", v) end,
    },
    {
        key = "aa", label = "Anti-Aliasing",
        min = 0, max = 4, step = 1,
        read = function() return tonumber(Engine.GetCVar("ffxAntiAliasingMode")) or 0 end,
        fmt = function(v) return AA_NAMES[v] or tostring(v) end,
        apply = function(v) Engine.ApplySingle("ffxAntiAliasingMode", v) end,
    },
    {
        key = "shadows", label = "Shadow Quality",
        min = 0, max = 5, step = 1,
        read = function() return tonumber(Engine.GetCVar("graphicsShadowQuality")) or 3 end,
        fmt = function(v) return tostring(v) end,
        apply = function(v) Engine.ApplySingle("graphicsShadowQuality", v) end,
    },
    {
        key = "particles", label = "Particle Density",
        min = 0, max = 5, step = 1,
        read = function() return tonumber(Engine.GetCVar("graphicsParticleDensity")) or 3 end,
        fmt = function(v) return tostring(v) end,
        apply = function(v) Engine.ApplySingle("graphicsParticleDensity", v) end,
    },
    {
        key = "maxFps", label = "Foreground FPS Cap",
        min = 30, max = 240, step = 5,
        read = function() return tonumber(Engine.GetCVar("maxFPS")) or 120 end,
        fmt = function(v) return ("%d FPS"):format(v) end,
        apply = function(v) Engine.ApplySingle("maxFPS", v) end,
    },
    {
        key = "maxFpsBk", label = "Background FPS Cap",
        min = 8, max = 120, step = 2,
        read = function() return tonumber(Engine.GetCVar("maxFPSBk")) or 30 end,
        fmt = function(v) return ("%d FPS"):format(v) end,
        apply = function(v) Engine.ApplySingle("maxFPSBk", v) end,
    },
    {
        key = "water", label = "Water Detail (Safe <=2)",
        min = 0, max = 2, step = 1,
        read = function() return math.min(2, tonumber(Engine.GetCVar("waterDetail")) or 2) end,
        fmt = function(v) return tostring(v) end,
        apply = function(v) Engine.ApplySingle("waterDetail", v) end,
    },
}

-- ---- Helper: Build ordered list of Zone/Profile selectable targets ----

local function BuildTargetCycleList()
    local list = {}
    for i = 1, #Presets.TIERS do
        list[#list + 1] = Presets.TIERS[i].key
    end
    local db = Engine.DB()
    for i = 1, #db.profiles do
        list[#list + 1] = "profile:" .. db.profiles[i].name
    end
    return list
end

local function NextTargetKey(cur)
    local list = BuildTargetCycleList()
    for i = 1, #list do
        if list[i] == cur then
            return list[(i % #list) + 1]
        end
    end
    return list[1] or "ultra_natural"
end

-- ---- Popups: PreviewDiff & Import/Export ----

function UI.ShowDiffPopup(titleText, ops, onConfirm)
    if not diffPopup then
        diffPopup = CreateFrame("Frame", "GoblinFrameDiff", UIParent, "BackdropTemplate")
        diffPopup:SetFrameStrata("FULLSCREEN_DIALOG")
        diffPopup:SetSize(480, 340)
        diffPopup:SetPoint("CENTER")
        diffPopup:SetMovable(true)
        diffPopup:EnableMouse(true)
        diffPopup:RegisterForDrag("LeftButton")
        diffPopup:SetScript("OnDragStart", diffPopup.StartMoving)
        diffPopup:SetScript("OnDragStop", diffPopup.StopMovingOrSizing)
        diffPopup:SetBackdrop({
            bgFile = "Interface\\FrameGeneral\\UI-Background-Rock",
            edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
            tile = true, tileSize = 16, edgeSize = 20,
            insets = { left = 5, right = 5, top = 5, bottom = 5 },
        })
        diffPopup:SetBackdropColor(0.05, 0.045, 0.04, 0.99)

        diffPopup.title = diffPopup:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        diffPopup.title:SetPoint("TOPLEFT", 16, -14)

        local close = CreateFrame("Button", nil, diffPopup, "UIPanelCloseButton")
        close:SetPoint("TOPRIGHT", -4, -4)

        local sf = CreateFrame("ScrollFrame", nil, diffPopup, "UIPanelScrollFrameTemplate")
        sf:SetPoint("TOPLEFT", 16, -38)
        sf:SetPoint("BOTTOMRIGHT", -34, 46)
        local body = CreateFrame("Frame", nil, sf)
        body:SetSize(420, 400)
        sf:SetScrollChild(body)

        diffPopup.text = body:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        diffPopup.text:SetPoint("TOPLEFT", 2, -2)
        diffPopup.text:SetWidth(414)
        diffPopup.text:SetJustifyH("LEFT")
        diffPopup.body = body

        diffPopup.applyBtn = MakeButton(diffPopup, 120, 24, "Apply Changes", function()
            local fn = diffPopup.confirmFn
            diffPopup:Hide()
            if fn then fn() end
        end)
        diffPopup.applyBtn:SetPoint("BOTTOMRIGHT", -16, 14)

        diffPopup.cancelBtn = MakeButton(diffPopup, 90, 24, "Close", function()
            diffPopup:Hide()
        end)
        diffPopup.cancelBtn:SetPoint("RIGHT", diffPopup.applyBtn, "LEFT", -8, 0)
    end

    local diffs = Engine.PreviewDiff(ops)
    diffPopup.title:SetText(("|cffffd100%s|r  |cff9f9480(%d changes)|r"):format(titleText or "Preview Changes", #diffs))
    local lines = {}
    if #diffs == 0 then
        lines[1] = "|cff6ee78aNo changes needed — live settings already match.|r"
    else
        for i = 1, #diffs do
            local d = diffs[i]
            lines[#lines + 1] = ("|cffe8e0d0%s|r:  |cff9f9480%s|r  ->  |cff6ee78a%s|r"):format(d.name, d.before, d.after)
        end
    end
    diffPopup.text:SetText(table.concat(lines, "\n"))
    diffPopup.body:SetHeight(math.max(240, #lines * 14 + 20))
    diffPopup.confirmFn = onConfirm
    if onConfirm and #diffs > 0 then
        diffPopup.applyBtn:Show()
    else
        diffPopup.applyBtn:Hide()
    end
    diffPopup:Show()
end

function UI.ShowTextPopup(titleText, initialText, actionLabel, onSubmit)
    if not textPopup then
        textPopup = CreateFrame("Frame", "GoblinFrameText", UIParent, "BackdropTemplate")
        textPopup:SetFrameStrata("FULLSCREEN_DIALOG")
        textPopup:SetSize(500, 118)
        textPopup:SetPoint("CENTER")
        textPopup:SetMovable(true)
        textPopup:EnableMouse(true)
        textPopup:RegisterForDrag("LeftButton")
        textPopup:SetScript("OnDragStart", textPopup.StartMoving)
        textPopup:SetScript("OnDragStop", textPopup.StopMovingOrSizing)
        textPopup:SetBackdrop({
            bgFile = "Interface\\FrameGeneral\\UI-Background-Rock",
            edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
            tile = true, tileSize = 16, edgeSize = 20,
            insets = { left = 5, right = 5, top = 5, bottom = 5 },
        })
        textPopup:SetBackdropColor(0.05, 0.045, 0.04, 0.99)

        textPopup.title = textPopup:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        textPopup.title:SetPoint("TOPLEFT", 16, -14)

        local close = CreateFrame("Button", nil, textPopup, "UIPanelCloseButton")
        close:SetPoint("TOPRIGHT", -4, -4)

        local eb = CreateFrame("EditBox", nil, textPopup, "InputBoxTemplate")
        eb:SetSize(460, 26)
        eb:SetPoint("TOP", 0, -40)
        eb:SetAutoFocus(true)
        eb:SetScript("OnEscapePressed", function() textPopup:Hide() end)
        textPopup.eb = eb

        textPopup.submitBtn = MakeButton(textPopup, 140, 24, "Submit", function()
            local txt = textPopup.eb:GetText()
            local fn = textPopup.submitFn
            textPopup:Hide()
            if fn then fn(txt) end
        end)
        textPopup.submitBtn:SetPoint("BOTTOMRIGHT", -16, 14)
    end

    textPopup.title:SetText(titleText)
    textPopup.eb:SetText(initialText or "")
    textPopup.submitFn = onSubmit
    if onSubmit then
        textPopup.submitBtn:SetText(actionLabel or "Import")
        textPopup.submitBtn:Show()
    else
        textPopup.submitBtn:Hide()
    end
    textPopup:Show()
    textPopup.eb:HighlightText()
    textPopup.eb:SetFocus()
end

function UI.ShowReportPopup(titleText, bodyText)
    if not reportPopup then
        reportPopup = CreateFrame("Frame", "GoblinFrameReport", UIParent, "BackdropTemplate")
        reportPopup:SetFrameStrata("FULLSCREEN_DIALOG")
        reportPopup:SetSize(520, 320)
        reportPopup:SetPoint("CENTER")
        reportPopup:SetMovable(true)
        reportPopup:EnableMouse(true)
        reportPopup:RegisterForDrag("LeftButton")
        reportPopup:SetScript("OnDragStart", reportPopup.StartMoving)
        reportPopup:SetScript("OnDragStop", reportPopup.StopMovingOrSizing)
        reportPopup:SetBackdrop({
            bgFile = "Interface\\FrameGeneral\\UI-Background-Rock",
            edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
            tile = true, tileSize = 16, edgeSize = 20,
            insets = { left = 5, right = 5, top = 5, bottom = 5 },
        })
        reportPopup:SetBackdropColor(0.05, 0.045, 0.04, 0.99)

        reportPopup.title = reportPopup:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        reportPopup.title:SetPoint("TOPLEFT", 16, -14)

        local close = CreateFrame("Button", nil, reportPopup, "UIPanelCloseButton")
        close:SetPoint("TOPRIGHT", -4, -4)

        local sf = CreateFrame("ScrollFrame", nil, reportPopup, "UIPanelScrollFrameTemplate")
        sf:SetPoint("TOPLEFT", 16, -38)
        sf:SetPoint("BOTTOMRIGHT", -34, 42)

        local eb = CreateFrame("EditBox", nil, sf)
        eb:SetMultiLine(true)
        eb:SetFontObject("GameFontHighlightSmall")
        eb:SetWidth(460)
        eb:SetAutoFocus(true)
        eb:SetScript("OnEscapePressed", function() reportPopup:Hide() end)
        sf:SetScrollChild(eb)
        reportPopup.eb = eb

        local closeBtn = MakeButton(reportPopup, 90, 22, "Close", function() reportPopup:Hide() end)
        closeBtn:SetPoint("BOTTOMRIGHT", -16, 12)
    end

    reportPopup.title:SetText(titleText)
    reportPopup.eb:SetText(bodyText or "")
    reportPopup:Show()
    reportPopup.eb:HighlightText()
    reportPopup.eb:SetFocus()
end

-- ---- Tab Switching ----

local function SelectTab(idx)
    activeTab = idx
    if not frame then return end
    for i = 1, #frame.tabPages do
        local isSelected = (i == idx)
        if isSelected then
            frame.tabPages[i]:Show()
        else
            frame.tabPages[i]:Hide()
        end
        frame.tabBtns[i].isPrimary = isSelected
        frame.tabBtns[i]:ApplyVisualState(false)
    end
    UI.Refresh()
end

-- ---- Main Window Construction ----

local function BuildFrame()
    if frame then return frame end

    frame = CreateFrame("Frame", "GoblinFrameMain", UIParent, "BackdropTemplate")
    frame:SetFrameStrata("DIALOG")
    frame:SetSize(MAIN_W, MAIN_H)
    frame:SetPoint("CENTER")
    frame:SetMovable(true)
    frame:EnableMouse(true)
    frame:SetClampedToScreen(true)
    frame:RegisterForDrag("LeftButton")
    frame:SetScript("OnDragStart", frame.StartMoving)
    frame:SetScript("OnDragStop", frame.StopMovingOrSizing)
    frame:SetBackdrop({
        bgFile = "Interface\\FrameGeneral\\UI-Background-Rock",
        edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
        tile = true, tileSize = 16, edgeSize = 24,
        insets = { left = 6, right = 6, top = 6, bottom = 6 },
    })
    frame:SetBackdropColor(0.045, 0.042, 0.037, 0.99)

    if UISpecialFrames then
        local exists = false
        for _, n in ipairs(UISpecialFrames) do
            if n == "GoblinFrameMain" then exists = true break end
        end
        if not exists then table.insert(UISpecialFrames, "GoblinFrameMain") end
    end

    AddScaleGrip(frame)

    -- Header
    local icon = frame:CreateTexture(nil, "ARTWORK")
    icon:SetSize(28, 28)
    icon:SetPoint("TOPLEFT", 18, -14)
    icon:SetTexture("Interface\\AddOns\\GoblinFrame\\Media\\GoblinFrame")
    icon:SetTexCoord(0.07, 0.93, 0.07, 0.93)

    local title = frame:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    title:SetPoint("TOPLEFT", icon, "TOPRIGHT", 10, 1)
    title:SetText("|cffffd100GoblinFrame|r |cff8c7a56v0.1.0|r")

    local subtitle = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    subtitle:SetPoint("TOPLEFT", title, "BOTTOMLEFT", 0, -2)
    subtitle:SetText("|cff9f9480WoW Forever 1.60.1|r")

    local close = CreateFrame("Button", nil, frame, "UIPanelCloseButton")
    close:SetPoint("TOPRIGHT", -6, -6)

    -- Header Action Buttons
    frame.benchBtn = MakeButton(frame, 92, 24, "FPS Test", function()
        if Bench.compareBench then
            Bench.StopCompareBench("manual")
        else
            Bench.StartCompareBench({ uncapped = frame.uncapCb and frame.uncapCb:GetChecked() })
        end
    end, true)
    frame.benchBtn:SetPoint("TOPRIGHT", -38, -16)

    frame.saveBtn = MakeButton(frame, 124, 24, "Save My Settings", function()
        Engine.SaveBaseline()
    end)
    frame.saveBtn:SetPoint("RIGHT", frame.benchBtn, "LEFT", -6, 0)

    frame.redoBtn = MakeButton(frame, 70, 24, "Redo (0)", function()
        Engine.Redo()
    end)
    frame.redoBtn:SetPoint("RIGHT", frame.saveBtn, "LEFT", -6, 0)

    frame.undoBtn = MakeButton(frame, 72, 24, "Undo (0)", function()
        Engine.Undo()
    end)
    frame.undoBtn:SetPoint("RIGHT", frame.redoBtn, "LEFT", -6, 0)

    -- Tab Bar (3 equal-width tabs spanning the exact card width)
    frame.tabBtns = {}
    frame.tabPages = {}
    local tabNames = { "1. Graphics", "2. Zones & Profiles", "3. Advanced & Adaptive" }
    local cardW = MAIN_W - 36
    local tabW = math.floor((cardW - 12) / 3)
    local prevTab = nil
    for i = 1, #tabNames do
        local tb = MakeButton(frame, tabW, 24, tabNames[i], function() SelectTab(i) end, i == 1, true)
        if not prevTab then
            tb:SetPoint("TOPLEFT", 18, -50)
        else
            tb:SetPoint("LEFT", prevTab, "RIGHT", 6, 0)
        end
        frame.tabBtns[i] = tb
        prevTab = tb

        local page = CreateFrame("Frame", nil, frame)
        page:SetPoint("TOPLEFT", 18, -80)
        page:SetPoint("BOTTOMRIGHT", -18, 42)
        page:Hide()
        frame.tabPages[i] = page
    end

    -- Keep-or-Revert Floating Banner (top of tab area when active)
    local krBar = MakeCard(frame, cardW, 30)
    krBar:SetBackdropColor(0.28, 0.16, 0.05, 0.97)
    krBar:SetBackdropBorderColor(0.85, 0.58, 0.15, 1.0)
    krBar:SetPoint("TOPLEFT", 18, -74)
    krBar:SetFrameLevel(frame:GetFrameLevel() + 15)
    krBar.text = krBar:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    krBar.text:SetPoint("LEFT", 10, 0)
    krBar.revertBtn = MakeButton(krBar, 88, 20, "Revert Now", function() Engine.TriggerKeepRevert("manual") end)
    krBar.revertBtn:SetPoint("RIGHT", -8, 0)
    krBar.keepBtn = MakeButton(krBar, 68, 20, "Keep", function() Engine.ConfirmKeep() end)
    krBar.keepBtn:SetPoint("RIGHT", krBar.revertBtn, "LEFT", -6, 0)
    krBar:Hide()
    frame.krBar = krBar

    -- =========================================================================
    -- TAB 1: GRAPHICS (5-Stop Preset + 9 Plain-English Sliders + FPS Test Strip)
    -- =========================================================================
    local p1 = frame.tabPages[1]

    local presetCard = MakeCard(p1, cardW, 90)
    presetCard:SetPoint("TOPLEFT", 0, 0)

    local pHead = presetCard:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    pHead:SetPoint("TOPLEFT", 12, -9)
    pHead:SetText("|cffb4a892GRAPHICS PRESET (5 TIERS)|r")

    local raidCb = CreateFrame("CheckButton", nil, presetCard, "UICheckButtonTemplate")
    raidCb:SetSize(20, 20)
    raidCb:SetPoint("LEFT", pHead, "RIGHT", 12, 0)
    raidCb:SetScript("OnClick", function(self)
        Engine.DB().mirrorRaidCVars = self:GetChecked() and true or false
        ns.Print("Mirror Raid/BG CVars in Presets: %s.", Engine.DB().mirrorRaidCVars and "ON" or "OFF")
    end)
    frame.raidMirrorCb = raidCb

    local raidLbl = presetCard:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    raidLbl:SetPoint("LEFT", raidCb, "RIGHT", 2, 0)
    raidLbl:SetText("Mirror Raid CVars")

    frame.previewTierBtn = MakeButton(presetCard, 86, 18, "Preview Diff", function()
        local stop = math.max(1, math.min(5, math.floor(frame.tierSlider:GetValue() + 0.5)))
        local t = Presets.TIERS[stop]
        if not t then return end
        local ops = Presets.BuildOps(t.key)
        if ops then
            UI.ShowDiffPopup("Preview: " .. t.label, ops, function() Presets.Apply(t.key) end)
        end
    end)
    frame.previewTierBtn:SetPoint("TOPRIGHT", -10, -7)

    frame.tierBadge = presetCard:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    frame.tierBadge:SetPoint("RIGHT", frame.previewTierBtn, "LEFT", -8, 0)

    local tierSl = CreateFrame("Slider", nil, presetCard, "OptionsSliderTemplate")
    tierSl:SetPoint("TOPLEFT", 16, -36)
    tierSl:SetSize(cardW - 32, 18)
    tierSl:SetMinMaxValues(1, 5)
    tierSl:SetValueStep(1)
    tierSl:SetObeyStepOnDrag(true)
    if tierSl.Low then tierSl.Low:SetText("") end
    if tierSl.High then tierSl.High:SetText("") end
    if tierSl.Text then tierSl.Text:SetText("") end
    tierSl:SetScript("OnValueChanged", function(_, value, userInput)
        if syncingUI or not userInput then return end
        local stop = math.max(1, math.min(5, math.floor(value + 0.5)))
        local t = Presets.TIERS[stop]
        if not t then return end
        frame.tierBadge:SetText("|cff6ee78a" .. t.label .. "|r")
        Debounce("main_tier_slider", function() Presets.Apply(t.key) end)
    end)
    frame.tierSlider = tierSl

    frame.tierLabels = {}
    local stepW = (cardW - 24) / 5
    for i, t in ipairs(Presets.TIERS) do
        local btn = CreateFrame("Button", nil, presetCard)
        btn:SetSize(stepW, 18)
        btn:SetPoint("BOTTOMLEFT", 12 + (i - 1) * stepW, 8)
        local fs = btn:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        fs:SetAllPoints()
        fs:SetJustifyH("CENTER")
        fs:SetText(t.short)
        btn.fs = fs
        btn:SetScript("OnClick", function() Presets.Apply(t.key) end)
        frame.tierLabels[i] = btn
    end

    -- Card 2: 9 Plain-English Fine-Tune Sliders
    local tuneCard = MakeCard(p1, cardW, 266)
    tuneCard:SetPoint("TOPLEFT", presetCard, "BOTTOMLEFT", 0, -8)

    local tHead = tuneCard:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    tHead:SetPoint("TOPLEFT", 12, -9)
    tHead:SetText("|cffffd100FINE-TUNE SCENERY|r  |cff8c7a56(Right = Higher Quality)|r")

    local sharpCb = CreateFrame("CheckButton", nil, tuneCard, "UICheckButtonTemplate")
    sharpCb:SetSize(20, 20)
    sharpCb:SetPoint("TOPRIGHT", -122, -5)
    sharpCb:SetScript("OnClick", function(self)
        Engine.ApplySingle("ResampleAlwaysSharpen", self:GetChecked() and 1 or 0)
    end)
    frame.sharpCb = sharpCb

    local sharpLbl = tuneCard:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    sharpLbl:SetPoint("LEFT", sharpCb, "RIGHT", 3, 0)
    sharpLbl:SetText("Image Sharpening")

    frame.fineList = {}
    local colW = math.floor((cardW - 44) / 2)
    local colX = { 14, 28 + colW }
    local rowH = 45
    for idx, spec in ipairs(FINE_SLIDERS) do
        local col = ((idx - 1) % 2) + 1
        local row = math.floor((idx - 1) / 2)
        local holder = CreateFrame("Frame", nil, tuneCard)
        holder:SetSize(colW, 42)
        holder:SetPoint("TOPLEFT", colX[col], -32 - row * rowH)

        local lbl = holder:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        lbl:SetPoint("TOPLEFT", 2, 0)

        local valFs = holder:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        valFs:SetPoint("TOPRIGHT", -2, 0)

        local sl = CreateFrame("Slider", nil, holder, "OptionsSliderTemplate")
        sl:SetPoint("TOPLEFT", 2, -16)
        sl:SetSize(colW - 4, 16)
        sl:SetMinMaxValues(spec.min, spec.max)
        sl:SetValueStep(spec.step)
        sl:SetObeyStepOnDrag(true)
        if sl.Low then sl.Low:SetText("") end
        if sl.High then sl.High:SetText("") end
        if sl.Text then sl.Text:SetText("") end
        sl:SetScript("OnValueChanged", function(_, value, userInput)
            local snapped = math.floor((value / spec.step) + 0.5) * spec.step
            valFs:SetText("|cffffd866" .. spec.fmt(snapped) .. "|r")
            if syncingUI or not userInput then return end
            Debounce("fine_" .. spec.key, function() spec.apply(snapped) end)
        end)

        frame.fineList[#frame.fineList + 1] = { key = spec.key, holder = holder, lbl = lbl, slider = sl, valFs = valFs, spec = spec }
    end

    -- Card 3: 5-Stage Target-FPS Test Results + Apply Recommended + Uncapped Toggle
    local resCard = MakeCard(p1, cardW, 146)
    resCard:SetPoint("TOPLEFT", tuneCard, "BOTTOMLEFT", 0, -8)

    frame.resHead = resCard:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    frame.resHead:SetPoint("TOPLEFT", 12, -9)
    frame.resHead:SetText("|cffb4a892TARGET-FPS TEST RESULTS|r")

    frame.applyRecBtn = MakeButton(resCard, 140, 22, "Apply Recommended", function()
        Bench.ApplyRecommended()
    end, true)
    frame.applyRecBtn:SetPoint("TOPRIGHT", -10, -6)

    local uncapLbl = resCard:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    uncapLbl:SetPoint("RIGHT", frame.applyRecBtn, "LEFT", -12, 0)
    uncapLbl:SetText("Uncapped Test")

    local uncapCb = CreateFrame("CheckButton", nil, resCard, "UICheckButtonTemplate")
    uncapCb:SetSize(20, 20)
    uncapCb:SetPoint("RIGHT", uncapLbl, "LEFT", -2, 0)
    frame.uncapCb = uncapCb

    frame.resLines = {}
    for i = 1, 5 do
        local fs = resCard:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        fs:SetPoint("TOPLEFT", 14, -30 - (i - 1) * 20)
        fs:SetWidth(cardW - 28)
        fs:SetJustifyH("LEFT")
        frame.resLines[i] = fs
    end

    -- =========================================================================
    -- TAB 2: ZONES & PROFILES (5 Contexts + Map Pin + Named Profiles + Drift Log)
    -- =========================================================================
    local p2 = frame.tabPages[2]

    local zoneCard = MakeCard(p2, cardW, 126)
    zoneCard:SetPoint("TOPLEFT", 0, 0)

    local zCb = CreateFrame("CheckButton", nil, zoneCard, "UICheckButtonTemplate")
    zCb:SetSize(22, 22)
    zCb:SetPoint("TOPLEFT", 8, -6)
    zCb:SetScript("OnClick", function(self)
        local db = Engine.DB()
        db.zoneSwitch.enabled = self:GetChecked() and true or false
        ns.Print("Zone Auto-Switch: %s.", db.zoneSwitch.enabled and "ON" or "OFF")
        if db.zoneSwitch.enabled then
            Bench.CheckZoneSwitch(true)
        else
            Engine.CancelPendingZone()
        end
        UI.Refresh()
    end)
    frame.zoneCb = zCb

    local zHead = zoneCard:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    zHead:SetPoint("LEFT", zCb, "RIGHT", 4, 0)
    zHead:SetText("|cffffd100ZONE & CONTEXT AUTO-SWITCH|r  |cff8c7a56(Click any context to cycle presets/profiles)|r")

    frame.zoneList = {}
    local zCats = {
        { key = "world",   prefix = "World: " },
        { key = "city",    prefix = "City: " },
        { key = "dungeon", prefix = "Dungeon: " },
        { key = "raid",    prefix = "Raid: " },
        { key = "pvp",     prefix = "PvP: " },
    }
    for i = 1, #zCats do
        local zc = zCats[i]
        local col = ((i - 1) % 3)
        local row = math.floor((i - 1) / 3)
        local zBtnW = math.floor((cardW - 36) / 3)
        local b = MakeButton(zoneCard, zBtnW, 24, zc.prefix .. "?", function()
            local db = Engine.DB()
            db.zoneSwitch[zc.key] = NextTargetKey(db.zoneSwitch[zc.key])
            UI.Refresh()
            if db.zoneSwitch.enabled then Bench.CheckZoneSwitch(true) end
        end, false, true)
        b:SetPoint("TOPLEFT", 12 + col * (zBtnW + 6), -34 - row * 28)
        b.zoneKey = zc.key
        b.prefix = zc.prefix
        frame.zoneList[#frame.zoneList + 1] = b
    end

    -- Per-Map Override Row
    frame.mapInfoFs = zoneCard:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    frame.mapInfoFs:SetPoint("BOTTOMLEFT", 14, 12)
    frame.mapInfoFs:SetWidth(350)
    frame.mapInfoFs:SetJustifyH("LEFT")

    frame.clearPinBtn = MakeButton(zoneCard, 86, 20, "Clear Pin", function()
        Bench.ClearCurrentMapOverride()
    end)
    frame.clearPinBtn:SetPoint("BOTTOMRIGHT", -12, 8)

    frame.pinMapBtn = MakeButton(zoneCard, 134, 20, "Pin Current Map", function()
        local mapID = Bench.GetCurrentMapInfo()
        local curRule = Bench.FindMapOverride(mapID)
        local nextKey = NextTargetKey(curRule and curRule.target or Engine.DB().activeTierKey)
        Bench.SetCurrentMapOverride(nextKey)
    end)
    frame.pinMapBtn:SetPoint("RIGHT", frame.clearPinBtn, "LEFT", -6, 0)

    -- Card 2: Named Full Profiles + Full PF3 / Short PF2 Export & Import
    local profCard = MakeCard(p2, cardW, 208)
    profCard:SetPoint("TOPLEFT", zoneCard, "BOTTOMLEFT", 0, -8)

    local prHead = profCard:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    prHead:SetPoint("TOPLEFT", 12, -10)
    prHead:SetText("|cffffd100NAMED FULL PROFILES & SHARE CODES|r")

    local profInput = CreateFrame("EditBox", nil, profCard, "InputBoxTemplate")
    profInput:SetSize(180, 22)
    profInput:SetPoint("TOPLEFT", 16, -30)
    profInput:SetAutoFocus(false)
    profInput:SetMaxLetters(24)
    frame.profInput = profInput

    local saveProfBtn = MakeButton(profCard, 114, 22, "Save Profile", function()
        if Engine.SaveNamedProfile(profInput:GetText()) then
            profInput:SetText("")
            profInput:ClearFocus()
        end
    end)
    saveProfBtn:SetPoint("LEFT", profInput, "RIGHT", 6, 0)

    local expFullBtn = MakeButton(profCard, 92, 22, "Export Full", function()
        UI.ShowTextPopup("|cffffd100Full Profile Export (GF3)|r  |cff9f9480(Ctrl+C to copy)|r", Engine.ExportFullString())
    end)
    expFullBtn:SetPoint("LEFT", saveProfBtn, "RIGHT", 6, 0)

    local expShortBtn = MakeButton(profCard, 86, 22, "Export Short", function()
        UI.ShowTextPopup("|cffffd100Short Fine-Tune Export (GF2)|r  |cff9f9480(Ctrl+C to copy)|r", Engine.ExportString())
    end)
    expShortBtn:SetPoint("LEFT", expFullBtn, "RIGHT", 4, 0)

    local impBtn = MakeButton(profCard, 84, 22, "Import...", function()
        UI.ShowTextPopup("|cffffd100Import Profile (GF3: or GF2:)|r", "", "Preview & Import", function(txt)
            Engine.ImportString(txt, true)
        end)
    end)
    impBtn:SetPoint("LEFT", expShortBtn, "RIGHT", 4, 0)

    frame.profileRows = {}
    for i = 1, 5 do
        local row = CreateFrame("Frame", nil, profCard)
        row:SetSize(cardW - 24, 24)
        row:SetPoint("TOPLEFT", 12, -62 - (i - 1) * 27)
        row.nameFs = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        row.nameFs:SetPoint("LEFT", 4, 0)
        row.nameFs:SetWidth(290)
        row.nameFs:SetJustifyH("LEFT")

        row.delBtn = MakeButton(row, 58, 20, "Delete", function()
            if row.profName then Engine.DeleteNamedProfile(row.profName) end
        end)
        row.delBtn:SetPoint("RIGHT", 0, 0)

        row.diffBtn = MakeButton(row, 56, 20, "Diff", function()
            local p = row.profName and Engine.FindNamedProfile(row.profName)
            if p then
                UI.ShowDiffPopup("Profile: " .. p.name, p.ops, function() Engine.ApplyNamedProfile(p.name) end)
            end
        end)
        row.diffBtn:SetPoint("RIGHT", row.delBtn, "LEFT", -4, 0)

        row.applyBtn = MakeButton(row, 62, 20, "Apply", function()
            if row.profName then Engine.ApplyNamedProfile(row.profName) end
        end)
        row.applyBtn:SetPoint("RIGHT", row.diffBtn, "LEFT", -4, 0)

        row:Hide()
        frame.profileRows[i] = row
    end

    frame.profEmptyFs = profCard:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    frame.profEmptyFs:SetPoint("TOPLEFT", 16, -70)
    frame.profEmptyFs:SetText("|cff9f9480No named profiles yet. Type a name above and click Save Profile.|r")

    -- Card 3: Live Drift Log (CVAR_UPDATE + Caller Attribution)
    local driftCard = MakeCard(p2, cardW, 154)
    driftCard:SetPoint("TOPLEFT", profCard, "BOTTOMLEFT", 0, -8)

    local dHead = driftCard:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    dHead:SetPoint("TOPLEFT", 12, -9)
    dHead:SetText("|cffb4a892LIVE DRIFT & PROTECTION LOG|r  |cff8c7a56(CVAR_UPDATE + External Caller Attribution)|r")

    frame.driftLines = {}
    for i = 1, 6 do
        local fs = driftCard:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        fs:SetPoint("TOPLEFT", 14, -28 - (i - 1) * 19)
        fs:SetWidth(cardW - 28)
        fs:SetJustifyH("LEFT")
        frame.driftLines[i] = fs
    end

    -- =========================================================================
    -- TAB 3: ADVANCED & ADAPTIVE (Adaptive FPS + Single-Setting A/B + Curated CVars)
    -- =========================================================================
    local p3 = frame.tabPages[3]

    -- Card 1: Opt-In Adaptive Target-FPS
    local adapCard = MakeCard(p3, cardW, 108)
    adapCard:SetPoint("TOPLEFT", 0, 0)

    local aCb = CreateFrame("CheckButton", nil, adapCard, "UICheckButtonTemplate")
    aCb:SetSize(22, 22)
    aCb:SetPoint("TOPLEFT", 8, -6)
    aCb:SetScript("OnClick", function(self)
        local db = Engine.DB()
        db.adaptive.enabled = self:GetChecked() and true or false
        Bench.SyncAdaptiveState()
        ns.Print("Adaptive Target-FPS: %s (target %d FPS).", db.adaptive.enabled and "ON" or "OFF", db.adaptive.targetFps)
    end)
    frame.adapCb = aCb

    local aHead = adapCard:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    aHead:SetPoint("LEFT", aCb, "RIGHT", 4, 0)
    aHead:SetText("|cffffd100ADAPTIVE TARGET-FPS|r  |cff8c7a56(Out-of-combat least-noticeable stepping)|r")

    frame.adapRevertBtn = MakeButton(adapCard, 108, 20, "Revert Adaptive", function()
        Bench.RevertAdaptive(false)
    end)
    frame.adapRevertBtn:SetPoint("TOPRIGHT", -10, -7)

    frame.adapStatusFs = adapCard:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    frame.adapStatusFs:SetPoint("TOPLEFT", 14, -32)

    local aTgtSl = CreateFrame("Slider", nil, adapCard, "OptionsSliderTemplate")
    aTgtSl:SetPoint("TOPLEFT", 16, -64)
    aTgtSl:SetSize(260, 16)
    aTgtSl:SetMinMaxValues(30, 200)
    aTgtSl:SetValueStep(5)
    aTgtSl:SetObeyStepOnDrag(true)
    if aTgtSl.Low then aTgtSl.Low:SetText("") end
    if aTgtSl.High then aTgtSl.High:SetText("") end
    if aTgtSl.Text then aTgtSl.Text:SetText("") end
    frame.adapTargetFs = adapCard:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    frame.adapTargetFs:SetPoint("BOTTOMLEFT", aTgtSl, "TOPLEFT", 0, 2)
    aTgtSl:SetScript("OnValueChanged", function(_, val, userInput)
        local snapped = math.floor((val / 5) + 0.5) * 5
        frame.adapTargetFs:SetText(("Target FPS: |cffffd866%d|r"):format(snapped))
        if syncingUI or not userInput then return end
        Engine.DB().adaptive.targetFps = snapped
    end)
    frame.adapTargetSl = aTgtSl

    local aFlrSl = CreateFrame("Slider", nil, adapCard, "OptionsSliderTemplate")
    aFlrSl:SetPoint("LEFT", aTgtSl, "RIGHT", 40, 0)
    aFlrSl:SetSize(260, 16)
    aFlrSl:SetMinMaxValues(1, 6)
    aFlrSl:SetValueStep(1)
    aFlrSl:SetObeyStepOnDrag(true)
    if aFlrSl.Low then aFlrSl.Low:SetText("") end
    if aFlrSl.High then aFlrSl.High:SetText("") end
    if aFlrSl.Text then aFlrSl.Text:SetText("") end
    frame.adapFloorFs = adapCard:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    frame.adapFloorFs:SetPoint("BOTTOMLEFT", aFlrSl, "TOPLEFT", 0, 2)
    aFlrSl:SetScript("OnValueChanged", function(_, val, userInput)
        local snapped = math.max(1, math.min(6, math.floor(val + 0.5)))
        frame.adapFloorFs:SetText(("Max Step-Down Floor: |cffffd866%d / 6|r"):format(snapped))
        if syncingUI or not userInput then return end
        Engine.DB().adaptive.floorLevel = snapped
    end)
    frame.adapFloorSl = aFlrSl

    -- Card 2: Single-Setting A/B Cost Tester
    local abCard = MakeCard(p3, cardW, 86)
    abCard:SetPoint("TOPLEFT", adapCard, "BOTTOMLEFT", 0, -8)

    local abHead = abCard:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    abHead:SetPoint("TOPLEFT", 12, -9)
    abHead:SetText("|cffffd100SINGLE-SETTING A/B COST TEST|r  |cff8c7a56(Measures real FPS & P99 gain on your PC)|r")

    frame.abBtns = {}
    local abLabels = {
        { key = "shadows",      short = "Shadows" },
        { key = "viewDist",     short = "View Dist" },
        { key = "grassDensity", short = "Grass" },
        { key = "particles",    short = "Particles" },
        { key = "renderScale",  short = "Render 85%" },
    }
    local abBtnW = math.floor((cardW - 48) / 5)
    for i = 1, #abLabels do
        local item = abLabels[i]
        local b = MakeButton(abCard, abBtnW, 24, item.short, function()
            Bench.StartSettingCostTest(item.key)
        end, false, true)
        b:SetPoint("TOPLEFT", 12 + (i - 1) * (abBtnW + 6), -28)
        b.abKey = item.key
        b.short = item.short
        local resFs = abCard:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        resFs:SetPoint("TOP", b, "BOTTOM", 0, -4)
        b.resFs = resFs
        frame.abBtns[#frame.abBtns + 1] = b
    end

    -- Card 3: Curated Advanced Controls + Changed CVars Viewer
    local advCard = MakeCard(p3, cardW, 294)
    advCard:SetPoint("TOPLEFT", abCard, "BOTTOMLEFT", 0, -8)

    local advHead = advCard:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    advHead:SetPoint("TOPLEFT", 12, -9)
    advHead:SetText("|cffffd100CURATED ADVANCED CONTROLS|r  |cff8c7a56(Static FSR/AA/Shadows/Caps)|r")

    local changedBtn = MakeButton(advCard, 118, 20, "Changed CVars...", function()
        local rows = Engine.GetDiagnostics(true)
        local ops = {}
        for i = 1, #rows do
            ops[i] = { name = rows[i].name, value = rows[i].default or "", valueType = "string" }
        end
        UI.ShowDiffPopup("Modified Graphics CVars (Live vs Default)", ops, nil)
    end)
    changedBtn:SetPoint("TOPRIGHT", -10, -6)

    local reportBtn = MakeButton(advCard, 96, 20, "Copy Report", function()
        UI.ShowReportPopup("|cffffd100Anonymized Diagnostics Report|r  |cff9f9480(Ctrl+C to copy for GitHub/Discord)|r", Engine.BuildAnonymizedReport())
    end)
    reportBtn:SetPoint("RIGHT", changedBtn, "LEFT", -4, 0)

    local vsyncCb = CreateFrame("CheckButton", nil, advCard, "UICheckButtonTemplate")
    vsyncCb:SetSize(20, 20)
    vsyncCb:SetPoint("TOPLEFT", 10, -30)
    vsyncCb:SetScript("OnClick", function(self) Engine.ApplySingle("vsync", self:GetChecked() and 1 or 0) end)
    frame.vsyncCb = vsyncCb
    local vsyncLbl = advCard:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    vsyncLbl:SetPoint("LEFT", vsyncCb, "RIGHT", 2, 0)
    vsyncLbl:SetText("VSync")

    local capFgCb = CreateFrame("CheckButton", nil, advCard, "UICheckButtonTemplate")
    capFgCb:SetSize(20, 20)
    capFgCb:SetPoint("LEFT", vsyncLbl, "RIGHT", 16, 0)
    capFgCb:SetScript("OnClick", function(self) Engine.ApplySingle("useMaxFPS", self:GetChecked() and 1 or 0) end)
    frame.capFgCb = capFgCb
    local capFgLbl = advCard:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    capFgLbl:SetPoint("LEFT", capFgCb, "RIGHT", 2, 0)
    capFgLbl:SetText("Cap Foreground FPS")

    local capBkCb = CreateFrame("CheckButton", nil, advCard, "UICheckButtonTemplate")
    capBkCb:SetSize(20, 20)
    capBkCb:SetPoint("LEFT", capFgLbl, "RIGHT", 16, 0)
    capBkCb:SetScript("OnClick", function(self) Engine.ApplySingle("useMaxFPSBk", self:GetChecked() and 1 or 0) end)
    frame.capBkCb = capBkCb
    local capBkLbl = advCard:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    capBkLbl:SetPoint("LEFT", capBkCb, "RIGHT", 2, 0)
    capBkLbl:SetText("Cap Background FPS")

    frame.advList = {}
    for idx, spec in ipairs(ADV_SLIDERS) do
        local col = ((idx - 1) % 2) + 1
        local row = math.floor((idx - 1) / 2)
        local holder = CreateFrame("Frame", nil, advCard)
        holder:SetSize(colW, 42)
        holder:SetPoint("TOPLEFT", colX[col], -58 - row * 54)

        local lbl = holder:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        lbl:SetPoint("TOPLEFT", 2, 0)
        lbl:SetText(spec.label)

        local valFs = holder:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        valFs:SetPoint("TOPRIGHT", -2, 0)

        local sl = CreateFrame("Slider", nil, holder, "OptionsSliderTemplate")
        sl:SetPoint("TOPLEFT", 2, -16)
        sl:SetSize(colW - 4, 16)
        sl:SetMinMaxValues(spec.min, spec.max)
        sl:SetValueStep(spec.step)
        sl:SetObeyStepOnDrag(true)
        if sl.Low then sl.Low:SetText("") end
        if sl.High then sl.High:SetText("") end
        if sl.Text then sl.Text:SetText("") end
        sl:SetScript("OnValueChanged", function(_, value, userInput)
            local snapped = math.floor((value / spec.step) + 0.5) * spec.step
            valFs:SetText("|cffffd866" .. spec.fmt(snapped) .. "|r")
            if syncingUI or not userInput then return end
            Debounce("adv_" .. spec.key, function() spec.apply(snapped) end)
        end)

        frame.advList[#frame.advList + 1] = { key = spec.key, holder = holder, slider = sl, valFs = valFs, spec = spec }
    end

    -- =========================================================================
    -- FOOTER (Always Visible)
    -- =========================================================================
    local remCb = CreateFrame("CheckButton", nil, frame, "UICheckButtonTemplate")
    remCb:SetSize(20, 20)
    remCb:SetPoint("BOTTOMLEFT", 16, 12)
    remCb:SetScript("OnClick", function(self)
        if Bench.IsRunning() then
            self:SetChecked(Engine.DB().rememberOnLogin ~= false)
            return
        end
        local db = Engine.DB()
        db.rememberOnLogin = self:GetChecked() and true or false
        if db.rememberOnLogin then
            local snap = Engine.CaptureSnapshot(ns.ALL_BASELINE_CVARS)
            db.savedProfile = snap
            Engine.SetExpectedProfile(snap)
        end
        ns.Print("Remember on Login: %s.", db.rememberOnLogin and "ON" or "OFF")
    end)
    frame.rememberCb = remCb
    local remLbl = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    remLbl:SetPoint("LEFT", remCb, "RIGHT", 2, 0)
    remLbl:SetText("Remember")

    local protCb = CreateFrame("CheckButton", nil, frame, "UICheckButtonTemplate")
    protCb:SetSize(20, 20)
    protCb:SetPoint("LEFT", remLbl, "RIGHT", 10, 0)
    protCb:SetScript("OnClick", function(self)
        local db = Engine.DB()
        db.protectSettings = self:GetChecked() and true or false
        ns.Print("Protect Settings: %s.", db.protectSettings and "ON" or "OFF")
    end)
    frame.protectCb = protCb
    local protLbl = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    protLbl:SetPoint("LEFT", protCb, "RIGHT", 2, 0)
    protLbl:SetText("Protect")

    local krCb = CreateFrame("CheckButton", nil, frame, "UICheckButtonTemplate")
    krCb:SetSize(20, 20)
    krCb:SetPoint("LEFT", protLbl, "RIGHT", 10, 0)
    krCb:SetScript("OnClick", function(self)
        local db = Engine.DB()
        db.keepRevertEnabled = self:GetChecked() and true or false
        ns.Print("Keep-or-Revert 20s Timer: %s.", db.keepRevertEnabled and "ON" or "OFF")
    end)
    frame.keepRevertCb = krCb
    local krLbl = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    krLbl:SetPoint("LEFT", krCb, "RIGHT", 2, 0)
    krLbl:SetText("20s Confirm")

    local pillCb = CreateFrame("CheckButton", nil, frame, "UICheckButtonTemplate")
    pillCb:SetSize(20, 20)
    pillCb:SetPoint("LEFT", krLbl, "RIGHT", 10, 0)
    pillCb:SetScript("OnClick", function(self)
        Engine.DB().fpsPill.enabled = self:GetChecked() and true or false
        UI.UpdateFpsPill()
    end)
    frame.pillCb = pillCb
    local pillLbl = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    pillLbl:SetPoint("LEFT", pillCb, "RIGHT", 2, 0)
    pillLbl:SetText("FPS Pill")

    frame.cancelBtn = MakeButton(frame, 104, 20, "Cancel Pending", function()
        Engine.CancelQueued()
    end)
    frame.cancelBtn:SetPoint("BOTTOMRIGHT", -30, 12)
    frame.cancelBtn:Hide()

    SelectTab(1)
    frame:Hide()
    return frame
end

-- ---- Live Banner & Progress Updaters ----

function UI.UpdateKeepRevertBanner()
    if not frame then return end
    local kr = Engine.keepRevert
    if kr then
        frame.krBar.text:SetText(("|cffffd100Keep \"%s\"?|r  Auto-reverting in |cffff7766%ds|r..."):format(kr.label, kr.remaining))
        frame.krBar:Show()
    else
        frame.krBar:Hide()
    end
end

function UI.UpdateBenchProgress()
    if not frame or not frame:IsShown() then return end
    local cb = Bench.compareBench
    if not cb then return end
    local remaining = 0
    if cb.phase == Bench.PHASE.SETTLE then
        remaining = math.max(0, cb.settleSec - cb.phaseElapsed) + cb.sampleSec
    elseif cb.phase == Bench.PHASE.SAMPLE then
        remaining = math.max(0, cb.sampleSec - cb.phaseElapsed)
    else
        remaining = cb.settleSec + cb.sampleSec
    end
    remaining = remaining + (#cb.tiers - cb.stage) * (cb.settleSec + cb.sampleSec)
    frame.benchBtn:SetText(("Stop (%ds)"):format(math.ceil(remaining)))
    local t = cb.tiers[cb.stage]
    local phaseWord = (cb.phase == Bench.PHASE.SAMPLE) and "Sampling" or "Switching to"
    frame.resLines[1]:SetText(("|cffffd100Running Target-FPS Test (%d/%d):|r %s %s... (%ds left)"):format(
        cb.stage, #cb.tiers, phaseWord, t and t.name or "", math.ceil(remaining)))
    frame.resLines[2]:SetText("|cff9f9480Stand still and keep WoW focused. Previous settings will auto-restore when finished.|r")
    for i = 3, 5 do frame.resLines[i]:SetText("") end
end

-- ---- Full UI Sync ----

function UI.Refresh()
    if not frame or not frame:IsShown() then return end
    syncingUI = true
    local db = Engine.DB()
    local benchActive = Bench.IsRunning()
    local controlsEnabled = not Engine.IsBusy() and not benchActive

    frame.undoBtn:SetText(("Undo (%d)"):format(#db.undoStack))
    frame.undoBtn:SetEnabled(#db.undoStack > 0 and controlsEnabled)
    frame.redoBtn:SetText(("Redo (%d)"):format(#db.redoStack))
    frame.redoBtn:SetEnabled(#db.redoStack > 0 and controlsEnabled)
    frame.saveBtn:SetEnabled(controlsEnabled)

    if Bench.compareBench then
        UI.UpdateBenchProgress()
    else
        frame.benchBtn:SetText("FPS Test")
    end
    frame.benchBtn:SetEnabled(Bench.abBench == nil)

    UI.UpdateKeepRevertBanner()

    if Engine.HasCancelablePending() then frame.cancelBtn:Show() else frame.cancelBtn:Hide() end

    -- Footer
    frame.rememberCb:SetChecked(db.rememberOnLogin ~= false)
    frame.rememberCb:SetEnabled(not benchActive)
    frame.protectCb:SetChecked(db.protectSettings == true)
    frame.keepRevertCb:SetChecked(db.keepRevertEnabled == true)
    frame.pillCb:SetChecked(db.fpsPill and db.fpsPill.enabled == true)

    -- Tab 1
    if activeTab == 1 then
        frame.raidMirrorCb:SetChecked(db.mirrorRaidCVars ~= false)
        local stop = Presets.CurrentTierStop()
        frame.tierSlider:SetValue(stop)
        frame.tierSlider:SetEnabled(not benchActive)
        frame.previewTierBtn:SetEnabled(not benchActive)
        frame.tierBadge:SetText("|cff6ee78a" .. Presets.TIERS[stop].label .. "|r")
        for i, btn in ipairs(frame.tierLabels) do
            btn:SetEnabled(not benchActive)
            btn.fs:SetText((i == stop and "|cffffd100" or "|cff9f9480") .. Presets.TIERS[i].short .. "|r")
        end

        local sharpOn = Engine.GetCVar("ResampleAlwaysSharpen") == "1"
        frame.sharpCb:SetChecked(sharpOn)
        frame.sharpCb:SetEnabled(not benchActive)
        for _, w in ipairs(frame.fineList) do
            local v = w.spec.read()
            local clamped = math.max(w.spec.min, math.min(w.spec.max, v))
            w.slider:SetValue(clamped)
            w.valFs:SetText("|cffffd866" .. w.spec.fmt(clamped) .. "|r")
            -- Show real measured FPS delta if A/B tested, else static cost badge
            local badge = COST_TAG[w.spec.cost] or ""
            if w.spec.abKey and db.measuredCosts[w.spec.abKey] then
                local m = db.measuredCosts[w.spec.abKey]
                badge = m.noise and " |cff6ee78a[~0 FPS]|r" or (" |cffffcc44[%+.0f FPS]|r"):format(m.deltaFps)
            end
            w.lbl:SetText(w.spec.label .. badge)
            if w.key == "sharpness" then
                w.holder:SetAlpha((sharpOn and not benchActive) and 1.0 or 0.4)
                w.slider:SetEnabled(sharpOn and not benchActive)
            else
                w.holder:SetAlpha(benchActive and 0.45 or 1.0)
                w.slider:SetEnabled(not benchActive)
            end
        end

        if not Bench.compareBench then
            local cmp = db.lastCompare
            frame.applyRecBtn:SetEnabled(cmp ~= nil and cmp.recommendedKey ~= nil and controlsEnabled)
            if cmp and cmp.rows and #cmp.rows > 0 then
                frame.resHead:SetText(("|cffb4a892TARGET-FPS RESULTS|r  |cff8c7a56(%s · %d FPS%s)|r"):format(
                    cmp.zone ~= "" and cmp.zone or "Last Run", cmp.targetFps or 60, cmp.uncapped and " · Uncapped" or ""))
                for i = 1, 5 do
                    local r = cmp.rows[i]
                    if r then
                        local rec = (r.key == cmp.recommendedKey) and "  |cff6ee78a(Recommended)|r" or ""
                        local warn = r.bgCapWarn and " |cffffaa44[alt-tab]|r" or ""
                        frame.resLines[i]:SetText(("|cffe8e0d0%-18s|r  |cffffd866%3.0f Avg|r | %3.0f P99-FPS | %d hitches [%s]%s%s"):format(
                            r.name, r.avgFps, r.low1Fps, r.stutters, ColorGrade(r.grade), rec, warn))
                    else
                        frame.resLines[i]:SetText("")
                    end
                end
            else
                frame.resHead:SetText("|cffb4a892TARGET-FPS TEST RESULTS|r")
                frame.resLines[1]:SetText("|cff9f9480Click |cffffd866FPS Test|r above to benchmark Live + all 4 tiers (~40s).|r")
                frame.resLines[2]:SetText("|cff9f9480Enable |cffffd866Uncapped Test|r to measure true GPU/CPU headroom above your FPS cap.|r")
                for i = 3, 5 do frame.resLines[i]:SetText("") end
            end
        end
    end

    -- Tab 2
    if activeTab == 2 then
        frame.zoneCb:SetChecked(db.zoneSwitch and db.zoneSwitch.enabled == true)
        frame.zoneCb:SetEnabled(not benchActive)
        for _, btn in ipairs(frame.zoneList) do
            local tk = db.zoneSwitch and db.zoneSwitch[btn.zoneKey] or "max_ingame"
            btn:SetText(btn.prefix .. Presets.GetTargetShort(tk))
            btn:SetEnabled(not benchActive)
            btn:SetAlpha((db.zoneSwitch and db.zoneSwitch.enabled and not benchActive) and 1.0 or 0.55)
        end

        local mapID, mapName = Bench.GetCurrentMapInfo()
        local rule = Bench.FindMapOverride(mapID)
        if rule then
            frame.mapInfoFs:SetText(("Map Pin: |cffffd100%s|r -> |cff6ee78a%s|r"):format(mapName, Presets.GetTargetShort(rule.target)))
            frame.clearPinBtn:SetEnabled(true)
        else
            frame.mapInfoFs:SetText(("Current Map: |cffe8e0d0%s|r |cff8c7a56(no pin; using %s)|r"):format(mapName, Bench.GetZoneCategory()))
            frame.clearPinBtn:SetEnabled(false)
        end

        local count = #db.profiles
        frame.profEmptyFs:SetShown(count == 0)
        for i = 1, #frame.profileRows do
            local row = frame.profileRows[i]
            local p = db.profiles[i]
            if p then
                row.profName = p.name
                row.nameFs:SetText(("|cffffd866%s|r  |cff8c7a56(%d CVars · %s)|r"):format(p.name, p.ops and #p.ops or 0, p.savedAt or ""))
                row.applyBtn:SetEnabled(controlsEnabled)
                row:Show()
            else
                row.profName = nil
                row:Hide()
            end
        end

        local dlog = db.driftLog
        if #dlog == 0 then
            frame.driftLines[1]:SetText("|cff9f9480No external CVar drift detected yet.|r")
            for i = 2, 6 do frame.driftLines[i]:SetText("") end
        else
            for i = 1, 6 do
                local idx = #dlog - (i - 1)
                local entry = dlog[idx]
                if entry then
                    frame.driftLines[i]:SetText(("|cff8c7a56[%s]|r |cffe8e0d0%s|r: %s -> |cffff7766%s|r  |cffffcc44(by %s)|r"):format(
                        entry.at, entry.cvar, entry.expected, entry.actual, entry.source))
                else
                    frame.driftLines[i]:SetText("")
                end
            end
        end
    end

    -- Tab 3
    if activeTab == 3 then
        frame.adapCb:SetChecked(db.adaptive and db.adaptive.enabled == true)
        frame.adapTargetSl:SetValue(db.adaptive.targetFps or 60)
        frame.adapFloorSl:SetValue(db.adaptive.floorLevel or 3)
        frame.adapTargetFs:SetText(("Target FPS: |cffffd866%d|r"):format(db.adaptive.targetFps or 60))
        frame.adapFloorFs:SetText(("Max Step-Down Floor: |cffffd866%d / 6|r"):format(db.adaptive.floorLevel or 3))
        frame.adapStatusFs:SetText(("Status: |cff6ee78a%s|r  |cff8c7a56(Active step-down: %d / %d)|r"):format(
            Bench.adaptiveState, Bench.adaptiveLevel, db.adaptive.floorLevel or 3))
        frame.adapRevertBtn:SetEnabled(#Bench.adaptiveSavedSteps > 0 and controlsEnabled)

        for _, b in ipairs(frame.abBtns) do
            b:SetEnabled(controlsEnabled)
            local m = db.measuredCosts[b.abKey]
            if m then
                b.resFs:SetText(m.noise and "|cff6ee78a~Noise|r" or ("|cffffcc44%+.1f FPS|r"):format(m.deltaFps))
            else
                b.resFs:SetText("|cff8c7a56Untested|r")
            end
        end

        frame.vsyncCb:SetChecked(Engine.GetCVar("vsync") == "1")
        frame.capFgCb:SetChecked(Engine.GetCVar("useMaxFPS") == "1")
        frame.capBkCb:SetChecked(Engine.GetCVar("useMaxFPSBk") == "1")
        for _, w in ipairs(frame.advList) do
            local v = w.spec.read()
            local clamped = math.max(w.spec.min, math.min(w.spec.max, v))
            w.slider:SetValue(clamped)
            w.valFs:SetText("|cffffd866" .. w.spec.fmt(clamped) .. "|r")
            w.slider:SetEnabled(not benchActive)
        end
    end

    syncingUI = false
end

function UI.Toggle()
    local f = BuildFrame()
    if f:IsShown() then
        f:Hide()
    else
        if Engine.EnsureAutoBaseline() then
            ns.Print("Saved your original settings to 1 - My Settings (%d CVars).", #Engine.DB().baseline)
        end
        f:Show()
        UI.Refresh()
    end
end

-- ---- Expanded Movable FPS / Frame-Time Pill (Zero Per-Frame Allocation Ring Buffer) ----

local RING_SIZE = 120
local ringBuf = {}
local ringSortBuf = {}
for i = 1, RING_SIZE do ringBuf[i] = 0; ringSortBuf[i] = 0 end
local ringIdx = 0
local ringCount = 0

local function GetTopAddonCpuText()
    if not (C_AddOnProfiler and type(C_AddOnProfiler.GetOverallMetric) == "function" and Enum and Enum.AddOnProfilerMetric) then
        return ""
    end
    local metric = Enum.AddOnProfilerMetric.RecentAverageTime
    if not metric then return "" end
    local ok, total = pcall(C_AddOnProfiler.GetOverallMetric, metric)
    if ok and type(total) == "number" then
        return (" | AddOns %.1fms"):format(total)
    end
    return ""
end

function UI.UpdateFpsPill()
    local db = Engine.DB()
    local enabled = db.fpsPill and db.fpsPill.enabled == true
    if not enabled then
        if fpsPill then fpsPill:Hide() end
        return
    end
    if not fpsPill then
        -- Clean, borderless top-left FPS text (no background box) with crisp outline shadow
        fpsPill = CreateFrame("Frame", "GoblinFrameFpsPill", UIParent)
        fpsPill:SetFrameStrata("HIGH")
        fpsPill:SetMovable(true)
        fpsPill:EnableMouse(true)
        fpsPill:SetClampedToScreen(true)
        fpsPill:RegisterForDrag("LeftButton")
        fpsPill:SetScript("OnDragStart", fpsPill.StartMoving)
        fpsPill:SetScript("OnDragStop", function(self)
            self:StopMovingOrSizing()
            local pt, _, _, x, y = self:GetPoint()
            local d = Engine.DB().fpsPill
            d.point, d.x, d.y = pt, math.floor(x + 0.5), math.floor(y + 0.5)
        end)
        fpsPill:SetScript("OnMouseUp", function(_, btn)
            if btn == "RightButton" then
                UI.Toggle()
            elseif btn == "LeftButton" then
                local d = Engine.DB().fpsPill
                d.expanded = not (d.expanded == true)
                UI.UpdateFpsPill()
            end
        end)
        fpsPill:SetScript("OnEnter", function(self)
            GameTooltip:SetOwner(self, "ANCHOR_BOTTOMRIGHT")
            GameTooltip:AddLine("GoblinFrame FPS Display", 1, 0.82, 0)
            GameTooltip:AddLine("Left-click: Toggle compact / expanded metrics", 0.85, 0.85, 0.85)
            GameTooltip:AddLine("Right-click: Open /gf window  |  Drag: Move", 0.85, 0.85, 0.85)
            GameTooltip:Show()
        end)
        fpsPill:SetScript("OnLeave", function() GameTooltip:Hide() end)

        fpsPill.text = fpsPill:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        fpsPill.text:SetAllPoints()
        fpsPill.text:SetJustifyH("LEFT")
        local fontPath, fontSize = fpsPill.text:GetFont()
        if fontPath then
            fpsPill.text:SetFont(fontPath, fontSize or 13, "OUTLINE")
        end
        fpsPill.text:SetShadowOffset(1, -1)

        local accum = 0
        fpsPill:SetScript("OnUpdate", function(self, dt)
            ringIdx = (ringIdx % RING_SIZE) + 1
            ringBuf[ringIdx] = dt * 1000
            if ringCount < RING_SIZE then ringCount = ringCount + 1 end

            accum = accum + dt
            if accum < 0.5 then return end
            accum = 0

            local fps = GetFramerate and GetFramerate() or 0
            local target = Bench.DetectTargetFps()
            local col = fps >= target * 0.90 and "|cff6ee78a" or (fps >= target * 0.65 and "|cffffcc44" or "|cffff6666")
            if not (Engine.DB().fpsPill and Engine.DB().fpsPill.expanded) then
                self.text:SetText(("%s%.0f FPS|r"):format(col, fps))
                return
            end

            local hitches = 0
            for i = 1, ringCount do
                local v = ringBuf[i]
                ringSortBuf[i] = v
                if v > 50 then hitches = hitches + 1 end
            end
            for i = ringCount + 1, RING_SIZE do ringSortBuf[i] = 99999 end
            table.sort(ringSortBuf)
            local p95 = ringSortBuf[math.max(1, math.ceil(ringCount * 0.95))] or 0
            local p99 = ringSortBuf[math.max(1, math.ceil(ringCount * 0.99))] or 0
            local latStr = ""
            if type(GetNetStats) == "function" then
                local _, _, homeMs, worldMs = GetNetStats()
                latStr = (" | %dms"):format(math.max(homeMs or 0, worldMs or 0))
            end
            local cpuStr = GetTopAddonCpuText()
            self.text:SetText(("%s%.0f FPS|r | P95 %.1f | P99 %.1fms | %dh%s%s"):format(col, fps, p95, p99, hitches, latStr, cpuStr))
        end)
    end

    local d = db.fpsPill
    fpsPill:SetSize(d.expanded and 360 or 86, 20)
    fpsPill:ClearAllPoints()
    if d.point and d.x and d.y then
        fpsPill:SetPoint(d.point, UIParent, d.point, d.x, d.y)
    else
        fpsPill:SetPoint("TOPLEFT", UIParent, "TOPLEFT", 12, -10)
    end
    fpsPill:Show()
end

-- ---- Blizzard Settings Panel Entry ----

if Settings and type(Settings.RegisterCanvasLayoutCategory) == "function" and type(CreateFrame) == "function" then
    local panel = CreateFrame("Frame")
    panel.name = "GoblinFrame"
    local h = panel:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    h:SetPoint("TOPLEFT", 16, -16)
    h:SetText("|cffffd100GoblinFrame v0.1.0|r")
    local desc = panel:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    desc:SetPoint("TOPLEFT", h, "BOTTOMLEFT", 0, -8)
    desc:SetText("Open the full GoblinFrame graphics & FPS tuner window (/gf).")
    local openBtn = MakeButton(panel, 200, 26, "Open GoblinFrame", function()
        if SettingsPanel and SettingsPanel:IsShown() then
            if type(SettingsPanel.Close) == "function" then
                SettingsPanel:Close()
            elseif type(HideUIPanel) == "function" then
                HideUIPanel(SettingsPanel)
            end
        end
        UI.Toggle()
    end)
    openBtn:SetPoint("TOPLEFT", desc, "BOTTOMLEFT", 0, -14)
    local ok, category = pcall(Settings.RegisterCanvasLayoutCategory, panel, "GoblinFrame")
    if ok and category then
        pcall(Settings.RegisterAddOnCategory, category)
    end
end

-- ---- Slash Command & Addon Compartment ----

SLASH_GOBLINFRAME1 = "/gf"
SLASH_GOBLINFRAME2 = "/goblinframe"
SlashCmdList.GOBLINFRAME = function(msg)
    local raw = (msg or ""):match("^%s*(.-)%s*$")
    local cmd, rest = raw:match("^(%S*)%s*(.-)$")
    cmd = (cmd or ""):lower()
    if cmd == "" or cmd == "ui" then
        UI.Toggle()
    elseif cmd == "undo" then
        Engine.Undo()
    elseif cmd == "redo" then
        Engine.Redo()
    elseif cmd == "save" or cmd == "baseline" then
        Engine.SaveBaseline()
    elseif cmd == "restore" then
        Engine.RestoreBaseline()
    elseif cmd == "cancel" then
        Engine.CancelQueued()
    elseif cmd == "test" or cmd == "compare" then
        Bench.StartCompareBench({ uncapped = (rest:lower() == "uncapped") })
    elseif cmd == "ab" and rest ~= "" then
        local abMap = {
            shadows = "shadows",
            viewdist = "viewDist",
            grassdensity = "grassDensity",
            particles = "particles",
            renderscale = "renderScale",
        }
        Bench.StartSettingCostTest(abMap[rest:lower()] or rest)
    elseif cmd == "bench" then
        Bench.StartBench(rest ~= "" and rest or nil, 30)
    elseif cmd == "stop" then
        if Bench.compareBench then Bench.StopCompareBench("manual")
        elseif Bench.abBench then Bench.StopSettingCostTest("manual")
        else Bench.StopBench("manual") end
    elseif cmd == "logdiag" then
        Engine.SaveDiagnosticsSnapshot(false)
    elseif cmd == "report" then
        UI.ShowReportPopup("|cffffd100Anonymized Diagnostics Report|r  |cff9f9480(Ctrl+C to copy for GitHub/Discord)|r", Engine.BuildAnonymizedReport())
    elseif cmd == "export" then
        local s = (rest:lower() == "short") and Engine.ExportString() or Engine.ExportFullString()
        UI.ShowTextPopup("|cffffd100Export Profile|r  |cff9f9480(Ctrl+C to copy)|r", s)
    elseif cmd == "import" and rest ~= "" then
        Engine.ImportString(rest, true)
    elseif cmd == "pill" then
        local db = Engine.DB()
        db.fpsPill.enabled = not (db.fpsPill.enabled == true)
        UI.UpdateFpsPill()
        if frame and frame:IsShown() then UI.Refresh() end
    elseif cmd == "uninstall" then
        Engine.Uninstall()
    elseif Presets.BY_KEY[cmd] then
        Presets.Apply(cmd)
    else
        ns.Print("Commands: /gf, /gf test [uncapped], /gf ab <shadows|viewDist|grassDensity|particles|renderScale>, /gf stop, /gf cancel, /gf report, /gf export [short], /gf import <str>, /gf undo, /gf redo, /gf save, /gf restore, /gf pill, /gf uninstall")
    end
end

function GoblinFrame_OnAddonCompartmentClick()
    UI.Toggle()
end
