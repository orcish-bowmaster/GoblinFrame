local _, ns = ...

--[[============================================================================
  GoblinFrame v0.1.0 — Presets.lua
  ----------------------------------------------------------------------------
  Purpose:
    Defines the 5 main graphics presets on the primary slider:
      1. My Settings   — User's saved baseline snapshot
      2. Performance   — Native Quality Level 5 (client level 6) + safety caps
      3. Balanced      — Native Quality Level 7 (client level 8) + safety caps
      4. Max In-Game   — Native Quality Level 9 (client level 10) + safety caps
      5. Ultra Natural — Native Quality Level 9 + atmospheric scenery overrides

  How Native Quality Cascading Works (100% Original, Zero Hardcoded Row Tables):
    - Stage 1 writes `graphicsQuality` (0..9) — WoW's C++ engine natively
      cascades all official graphics quality values for that tier.
    - Stage 2 writes the 3 level panel sliders (`graphicsViewDistance`,
      `graphicsEnvironmentDetail`, `graphicsGroundClutter`), queries
      `GetGraphicsCVarValueForQualityLevel` dynamically when exposed by the
      client, and forces `graphicsProjectedTextures = 1` (ground-danger
      visibility in dungeons/raids) and `graphicsLiquidDetail <= 2`.
    - Stage 3 enforces `projectedTextures = 1`, `waterDetail <= 2` (WoW Forever
      stability cap), and applies each preset's curated overrides.
    - When `RAIDsettingsEnabled == "1"` and `db.mirrorRaidCVars ~= false`,
      the matching `RAID*` / `raidGraphics*` CVars are mirrored automatically.

  Contributor Notes:
    - Cached ops tables are built lazily once per (presetKey, includeRaid) pair
      so repeated applies allocate zero temporary tables.
    - Never use pairs() in this file.
============================================================================]]

local Presets = {}
ns.Presets = Presets

-- Clamp liquid/water detail to <= 2 for WoW Forever 1.60.1 renderer stability.
local function ClampWater(v)
    local n = tonumber(v)
    if n and n > 2 then return 2 end
    return v
end

-- Safely query the client's native quality-level value for a CVar if the API exists.
-- Returns nil if unavailable, letting Stage 1's graphicsQuality cascade handle it natively.
local function QueryClientQualityValue(cvarName, rowIndex, isRaid)
    if type(GetGraphicsCVarValueForQualityLevel) ~= "function" then
        return nil
    end
    local ok, val = pcall(GetGraphicsCVarValueForQualityLevel, cvarName, rowIndex, isRaid and true or false)
    if ok and val ~= nil then
        return val
    end
    return nil
end

-- Build a deterministic 3-stage operation list for a native quality row (0..9) + curated overrides.
local function BuildRowOps(rowIndex, extraOps, includeRaid)
    local ops = {}

    -- Stage 1: Master quality slider (triggers Blizzard's native C++ quality cascade)
    ops[#ops + 1] = { name = "graphicsQuality", value = rowIndex, valueType = "number" }
    if includeRaid then
        ops[#ops + 1] = { name = "RAIDgraphicsQuality", value = rowIndex, valueType = "number" }
    end

    -- Stage 2: Dependent panel sliders (0..9) + dynamically queried panel dropdowns
    for i = 1, #ns.PANEL_LEVEL_ORDER do
        local p = ns.PANEL_LEVEL_ORDER[i]
        ops[#ops + 1] = { name = p.world, value = rowIndex, valueType = "number" }
        if includeRaid then
            ops[#ops + 1] = { name = p.raid, value = rowIndex, valueType = "number" }
        end
    end

    for i = 1, #ns.PANEL_DROPDOWN_ORDER do
        local p = ns.PANEL_DROPDOWN_ORDER[i]
        local schema = ns.SCHEMA_BY_NAME[p.world]
        local vt = schema and schema.valueType or "number"

        local worldVal = QueryClientQualityValue(p.world, rowIndex, false)
        if p.key == "projected" then worldVal = 1 end
        if p.key == "liquid" and worldVal ~= nil then worldVal = ClampWater(worldVal) end
        if worldVal ~= nil then
            ops[#ops + 1] = { name = p.world, value = worldVal, valueType = vt, optional = true }
        end

        if includeRaid then
            local raidVal = QueryClientQualityValue(p.raid, rowIndex, true)
            if raidVal == nil then raidVal = worldVal end
            if p.key == "projected" then raidVal = 1 end
            if p.key == "liquid" and raidVal ~= nil then raidVal = ClampWater(raidVal) end
            if raidVal ~= nil then
                ops[#ops + 1] = { name = p.raid, value = raidVal, valueType = vt, optional = true }
            end
        end
    end

    -- Stage 3: Mandatory safety invariants across all presets
    -- Keep ground-danger telegraphs visible and cap water detail at 2 for Forever stability.
    ops[#ops + 1] = { name = "projectedTextures", value = 1, valueType = "bool" }
    if includeRaid then
        ops[#ops + 1] = { name = "RAIDprojectedTextures", value = 1, valueType = "bool", optional = true }
    end

    local rawWater = QueryClientQualityValue("waterDetail", rowIndex, false)
    local safeWater = rawWater ~= nil and ClampWater(rawWater) or 2
    ops[#ops + 1] = { name = "waterDetail", value = safeWater, valueType = "number" }
    if includeRaid then
        local raidWater = QueryClientQualityValue("RAIDwaterDetail", rowIndex, true)
        local safeRaidWater = raidWater ~= nil and ClampWater(raidWater) or safeWater
        ops[#ops + 1] = { name = "RAIDwaterDetail", value = safeRaidWater, valueType = "number", optional = true }
    end

    -- Stage 3: Curated preset-specific visual/performance overrides
    if extraOps then
        for i = 1, #extraOps do
            local op = extraOps[i]
            ops[#ops + 1] = op
            if includeRaid and op.raidMirror then
                ops[#ops + 1] = {
                    name = "RAID" .. op.name,
                    value = op.value,
                    valueType = op.valueType,
                    optional = true,
                }
            end
        end
    end

    return ops
end

local function ShouldMirrorRaid(opts)
    if opts and opts.forceRaid ~= nil then return opts.forceRaid end
    local db = ns.Engine.DB()
    if db.mirrorRaidCVars == false then return false end
    return ns.Engine.GetCVar("RAIDsettingsEnabled") == "1"
end

-- 5-stop main slider tiers (displayed left-to-right on Tab 1)
Presets.TIERS = {
    { stop = 1, key = "my_settings",   short = "My Settings",   label = "1 - My Settings" },
    { stop = 2, key = "performance",   short = "Performance",   label = "2 - Performance" },
    { stop = 3, key = "balanced",      short = "Balanced",      label = "3 - Balanced" },
    { stop = 4, key = "max_ingame",    short = "Max In-Game",   label = "4 - Max In-Game" },
    { stop = 5, key = "ultra_natural", short = "Ultra Natural", label = "5 - Ultra Natural" },
}

-- Hand-tuned atmospheric Ultra Natural overrides (preserves natural zone fog while
-- pushing foliage, LOD fade distances, building detail, and gentle native sharpening).
local ULTRA_EXTRA = {
    { name = "farclip",               value = 10000, valueType = "number", raidMirror = true },
    { name = "horizonClip",           value = 10000, valueType = "number", raidMirror = true },
    { name = "horizonStart",          value = 4000,  valueType = "number", raidMirror = true },
    { name = "terrainLodDist",        value = 1000,  valueType = "number", raidMirror = true },
    { name = "terrainLodDiv",         value = 1024,  valueType = "number" },
    { name = "wmoLodDist",            value = 800,   valueType = "number", raidMirror = true },
    { name = "lodObjectFadeScale",    value = 300,   valueType = "number", raidMirror = true },
    { name = "lodObjectCullSize",     value = 5,     valueType = "number", raidMirror = true },
    { name = "lodObjectMinSize",      value = 20,    valueType = "number" },
    { name = "groundEffectDensity",   value = 128,   valueType = "number", raidMirror = true },
    { name = "groundEffectDist",      value = 480,   valueType = "number", raidMirror = true },
    -- Hardware-optional: skipped cleanly if renderer does not expose CMAA2 / VRS
    { name = "ffxAntiAliasingMode",   value = 4,     valueType = "number", optional = true },
    { name = "CMAA2Quality",          value = 3,     valueType = "number", optional = true },
    { name = "textureFilteringMode",  value = 5,     valueType = "number" },
    { name = "vrsValar",              value = 0,     valueType = "number", optional = true },
    { name = "ResampleAlwaysSharpen", value = 1,     valueType = "bool" },
    { name = "ResampleSharpness",     value = 0.9,   valueType = "number" },
}

local MAX_EXTRA = {
    { name = "ResampleAlwaysSharpen", value = 0, valueType = "bool" },
}

local PERF_EXTRA = {
    { name = "ResampleAlwaysSharpen", value = 0, valueType = "bool" },
}

-- Lazy cache keyed by "<presetKey>_w" (world only) or "<presetKey>_wr" (world + raid).
local opsCache = {}

local function GetCachedRowOps(cacheKey, rowIndex, extraOps, includeRaid)
    local fullKey = cacheKey .. (includeRaid and "_wr" or "_w")
    if not opsCache[fullKey] then
        opsCache[fullKey] = BuildRowOps(rowIndex, extraOps, includeRaid)
    end
    return opsCache[fullKey]
end

Presets.LIST = {
    {
        key = "my_settings",
        name = "1 - My Settings",
        build = function()
            ns.Engine.EnsureAutoBaseline()
            local db = ns.Engine.DB()
            return db.baseline or {}
        end,
    },
    {
        key = "performance",
        name = "2 - Performance",
        build = function(includeRaid)
            return GetCachedRowOps("performance", 5, PERF_EXTRA, includeRaid)
        end,
    },
    {
        key = "balanced",
        name = "3 - Balanced",
        build = function(includeRaid)
            return GetCachedRowOps("balanced", 7, PERF_EXTRA, includeRaid)
        end,
    },
    {
        key = "max_ingame",
        name = "4 - Max In-Game",
        build = function(includeRaid)
            return GetCachedRowOps("max_ingame", 9, MAX_EXTRA, includeRaid)
        end,
    },
    {
        key = "ultra_natural",
        name = "5 - Ultra Natural",
        build = function(includeRaid)
            return GetCachedRowOps("ultra_natural", 9, ULTRA_EXTRA, includeRaid)
        end,
    },
}

Presets.BY_KEY = {}
for i = 1, #Presets.LIST do
    Presets.BY_KEY[Presets.LIST[i].key] = Presets.LIST[i]
end

function Presets.BuildOps(key, opts)
    local p = Presets.BY_KEY[key]
    if not p then return nil end
    return p.build(ShouldMirrorRaid(opts))
end

function Presets.GetTargetLabel(targetKey)
    if not targetKey then return "None" end
    if Presets.BY_KEY[targetKey] then
        return Presets.BY_KEY[targetKey].name
    end
    local profName = targetKey:match("^profile:(.+)$")
    if profName then
        return "Profile: " .. profName
    end
    return tostring(targetKey)
end

function Presets.GetTargetShort(targetKey)
    if not targetKey then return "?" end
    for i = 1, #Presets.TIERS do
        if Presets.TIERS[i].key == targetKey then
            return Presets.TIERS[i].short
        end
    end
    local profName = targetKey:match("^profile:(.+)$")
    if profName then return profName end
    return tostring(targetKey)
end

function Presets.Apply(key, opts)
    local p = Presets.BY_KEY[key]
    if not p then
        ns.Print("Unknown preset: %s.", tostring(key))
        if opts and opts.onComplete then pcall(opts.onComplete, false, "unknown") end
        return false, "unknown"
    end
    local ops = p.build(ShouldMirrorRaid(opts))
    if #ops == 0 then
        ns.Print("No settings saved in %s yet.", p.name)
        if opts and opts.onComplete then pcall(opts.onComplete, false, "empty") end
        return false, "empty"
    end
    opts = opts or {}
    if opts.remember == nil then opts.remember = true end
    if opts.offerKeepRevert == nil and not opts.internal then opts.offerKeepRevert = true end
    opts.tierKey = key
    return ns.Engine.ApplyOperations(p.name, ops, opts)
end

-- Unified entry point for both built-in tier keys and named profiles ("profile:<name>").
function Presets.ApplyTarget(targetKey, opts)
    if not targetKey then return false, "empty" end
    local profName = targetKey:match("^profile:(.+)$")
    if profName then
        return ns.Engine.ApplyNamedProfile(profName, opts)
    end
    return Presets.Apply(targetKey, opts)
end

-- Detect which of the 5 slider stops best matches activeTierKey or live CVars.
function Presets.CurrentTierStop()
    local db = ns.Engine.DB()
    for i = 1, #Presets.TIERS do
        if db.activeTierKey == Presets.TIERS[i].key then
            return Presets.TIERS[i].stop
        end
    end
    local ged = tonumber(ns.Engine.GetCVar("groundEffectDensity")) or 48
    local lod = tonumber(ns.Engine.GetCVar("lodObjectFadeScale")) or 150
    if ged >= 96 and lod >= 250 then return 5 end
    local gq = tonumber(ns.Engine.GetCVar("graphicsQuality")) or 6
    if gq >= 9 then return 4 end
    if gq >= 7 then return 3 end
    if gq >= 4 then return 2 end
    return 1
end
