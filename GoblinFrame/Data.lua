local _, ns = ...

--[[============================================================================
  GoblinFrame v0.1.0 — Data.lua
  ----------------------------------------------------------------------------
  Purpose:
    Defines the single source of truth for every graphics Console Variable
    (CVar) that GoblinFrame reads, writes, snapshots, or explicitly blocks.

  Contributor Architecture Notes:
    1. DETERMINISM (ZERO pairs()):
       Never iterate Lua hash maps with pairs() when applying, snapshotting,
       or restoring CVars. WoW's graphics engine has strict write-order
       dependencies (Stage 1 Master -> Stage 2 Panel -> Stage 3 Raw). Always
       iterate ordered arrays with ipairs() or numeric for-loops.
    2. LIVE QUALITY CASCADING (NO HARDCODED ROW TABLES):
       Rather than shipping static quality-preset tables that drift across
       patches, Presets.lua sets the client's native master quality slider
       (graphicsQuality 0..9) in Stage 1, queries live client APIs when
       available, and layers Stage 2/3 safety & visual overrides on top.
    3. SAFETY ALLOWLIST & DO_NOT_WRITE:
       CVars in ns.DO_NOT_WRITE (or with restart ~= "none" / tier == "diagnostic")
       are blocked at both preflight and PF3/GF3 import time (case-insensitively).
       Never remove a CVar from DO_NOT_WRITE without verifying on WoW Forever
       (Interface 16001) that it cannot crash the renderer or force a gxRestart.
============================================================================]]

-- CVars that must NEVER be written by presets, imports, or sliders.
-- Displayed as read-only in Diagnostics only.
ns.DO_NOT_WRITE = {
    shadowRt = true,                   -- Ray-traced shadows: unsupported / unstable on Forever
    gxMTDecals = true,                 -- Engine threading flag: do not mutate live
    lodObjectSizeScale = true,         -- Internal LOD multiplier: use lodObjectFadeScale instead
    gxApi = true,                      -- Graphics API (DX11/DX12): requires full gxRestart
    physicsLevel = true,               -- Cloth physics: requires game restart
    gxAdapter = true,                  -- GPU adapter index: requires gxRestart
    gxMaxFrameLatency = true,          -- Swapchain queue depth: requires gxRestart
    GxAllowCachelessShaderMode = true, -- Shader cache flag: requires game restart
}

-- The 43 raw graphics CVars affected by Blizzard's Graphics Quality slider (0..9).
-- Used by Engine.BuildAffectedList() and ns.ALL_BASELINE_CVARS so Undo, Rollback,
-- Named Profiles, and /gf uninstall snapshot and restore every cascaded CVar cleanly.
ns.ROW_CVARS = {
    "farclip", "horizonClip", "horizonStart", "terrainLodDist", "terrainLodDiv", "wmoLodDist", "doodadLodScale",
    "entityLodDist", "lodObjectCullSize", "lodObjectCullDist", "lodObjectMinSize", "lodObjectFadeScale",
    "groundEffectDensity", "groundEffectDist", "shadowMode", "shadowTextureSize", "shadowSoft", "shadowNumCascades",
    "shadowBlendCascades", "entityShadowFadeScale", "giQuality", "SSAO", "sunShafts", "volumeFog", "volumeFogLevel",
    "waterDetail", "pbrLiquidDetail", "rippleDetail", "reflectionMode", "refraction", "particleDensity",
    "particleMTDensity", "particulatesEnabled", "weatherDensity", "spellClutter", "projectedTextures",
    "DepthBasedOpacity", "OutlineEngineMode", "clusteredShading", "RenderFormat", "terrainMipLevel", "worldBaseMip",
    "componentTextureLevel",
}

-- Ordered Stage 2 panel sliders that take a 0..9 quality index directly.
ns.PANEL_LEVEL_ORDER = {
    { world = "graphicsViewDistance", raid = "raidGraphicsViewDistance" },
    { world = "graphicsEnvironmentDetail", raid = "raidGraphicsEnvironmentDetail" },
    { world = "graphicsGroundClutter", raid = "raidGraphicsGroundClutter" },
}

ns.PANEL_DROPDOWN_ORDER = {
    { key = "shadow",    world = "graphicsShadowQuality",     raid = "raidGraphicsShadowQuality" },
    { key = "liquid",    world = "graphicsLiquidDetail",      raid = "raidGraphicsLiquidDetail" },
    { key = "pbr",       world = "graphicsPBRLiquidDetail",   raid = "raidGraphicsPBRLiquidDetail" },
    { key = "particles", world = "graphicsParticleDensity",   raid = "raidGraphicsParticleDensity" },
    { key = "ssao",      world = "graphicsSSAO",              raid = "raidGraphicsSSAO" },
    { key = "depth",     world = "graphicsDepthEffects",      raid = "raidGraphicsDepthEffects" },
    { key = "compute",   world = "graphicsComputeEffects",    raid = "raidGraphicsComputeEffects" },
    { key = "outline",   world = "graphicsOutlineMode",       raid = "raidGraphicsOutlineMode" },
    { key = "texture",   world = "graphicsTextureResolution", raid = "raidGraphicsTextureResolution" },
    { key = "spell",     world = "graphicsSpellDensity",      raid = "raidGraphicsSpellDensity" },
    { key = "projected", world = "graphicsProjectedTextures", raid = "raidGraphicsProjectedTextures" },
    { key = "light",     world = "graphicsLightMode",         raid = "raidGraphicsLightMode" },
}

-- Maps each panel control to the raw CVars it can indirectly reset.
-- Built programmatically for masters from ns.ROW_CVARS, and explicitly for sub-panels.
ns.PANEL_INDIRECT_RAW = {
    graphicsViewDistance      = { "farclip", "horizonClip", "horizonStart" },
    graphicsEnvironmentDetail = { "terrainLodDist", "terrainLodDiv", "wmoLodDist", "doodadLodScale", "entityLodDist", "lodObjectCullSize", "lodObjectCullDist", "lodObjectMinSize", "lodObjectFadeScale" },
    graphicsGroundClutter     = { "groundEffectDensity", "groundEffectDist" },
    graphicsShadowQuality     = { "shadowMode", "shadowTextureSize", "shadowSoft", "shadowNumCascades", "shadowBlendCascades", "entityShadowFadeScale" },
    graphicsLiquidDetail      = { "waterDetail", "rippleDetail", "reflectionMode", "refraction" },
    graphicsPBRLiquidDetail   = { "pbrLiquidDetail" },
    graphicsParticleDensity   = { "particleDensity", "particleMTDensity", "particulatesEnabled", "weatherDensity" },
    graphicsSSAO              = { "SSAO" },
    graphicsDepthEffects      = { "DepthBasedOpacity" },
    graphicsComputeEffects    = { "volumeFog", "volumeFogLevel" },
    graphicsOutlineMode       = { "OutlineEngineMode" },
    graphicsTextureResolution = { "terrainMipLevel", "worldBaseMip", "componentTextureLevel" },
    graphicsSpellDensity      = { "spellClutter" },
    graphicsProjectedTextures = { "projectedTextures" },
    graphicsLightMode         = { "giQuality" },
}

-- Ordered master CVar schema.
-- tier: "master" (Stage 1), "panel" (Stage 2), "raw" (Stage 3), "diagnostic" (read-only)
-- valueType: "number" | "bool" | "string"
-- source: "client" | "rows" | "panel" | "probe"
-- restart: "none" | "gx" | "game"
ns.SCHEMA = {
    -- Stage 1: Masters
    { name = "graphicsQuality",     label = "Graphics Quality (World)", tier = "master", valueType = "number", min = 0, max = 9, step = 1, offset = 1, raid = "RAIDgraphicsQuality", source = "panel", restart = "none", group = "world" },
    { name = "RAIDgraphicsQuality", label = "Graphics Quality (Raid)",  tier = "master", valueType = "number", min = 0, max = 9, step = 1, offset = 1, source = "panel", restart = "none", group = "raid" },

    -- Stage 2: World & Raid Panel Controls
    { name = "RAIDsettingsEnabled",         label = "Separate Raid/BG Settings",  tier = "panel", valueType = "bool",   min = 0, max = 1, step = 1, source = "panel", restart = "none", group = "raid" },
    { name = "graphicsViewDistance",        label = "View Distance (Panel)",      tier = "panel", valueType = "number", min = 0, max = 9, step = 1, offset = 1, raid = "raidGraphicsViewDistance", source = "panel", restart = "none", group = "world" },
    { name = "graphicsEnvironmentDetail",   label = "Environment Detail (Panel)", tier = "panel", valueType = "number", min = 0, max = 9, step = 1, offset = 1, raid = "raidGraphicsEnvironmentDetail", source = "panel", restart = "none", group = "world" },
    { name = "graphicsGroundClutter",       label = "Ground Clutter (Panel)",     tier = "panel", valueType = "number", min = 0, max = 9, step = 1, offset = 1, raid = "raidGraphicsGroundClutter", source = "panel", restart = "none", group = "world" },
    { name = "graphicsShadowQuality",       label = "Shadow Quality (Panel)",     tier = "panel", valueType = "number", min = 0, max = 5, step = 1, raid = "raidGraphicsShadowQuality", source = "panel", restart = "none", group = "world" },
    { name = "graphicsLiquidDetail",        label = "Liquid Detail (Panel)",      tier = "panel", valueType = "number", min = 0, max = 3, step = 1, raid = "raidGraphicsLiquidDetail", source = "panel", restart = "none", group = "world" },
    { name = "graphicsPBRLiquidDetail",     label = "PBR Liquid (Panel)",         tier = "panel", valueType = "number", min = 0, max = 2, step = 1, raid = "raidGraphicsPBRLiquidDetail", source = "panel", restart = "none", group = "world" },
    { name = "graphicsParticleDensity",     label = "Particle Density (Panel)",   tier = "panel", valueType = "number", min = 0, max = 5, step = 1, raid = "raidGraphicsParticleDensity", source = "panel", restart = "none", group = "world" },
    { name = "graphicsSSAO",                label = "SSAO (Panel)",               tier = "panel", valueType = "number", min = 0, max = 4, step = 1, raid = "raidGraphicsSSAO", source = "panel", restart = "none", group = "world" },
    { name = "graphicsDepthEffects",        label = "Depth Effects (Panel)",      tier = "panel", valueType = "number", min = 0, max = 3, step = 1, raid = "raidGraphicsDepthEffects", source = "panel", restart = "none", group = "world" },
    { name = "graphicsComputeEffects",      label = "Compute Effects (Panel)",    tier = "panel", valueType = "number", min = 0, max = 4, step = 1, raid = "raidGraphicsComputeEffects", source = "panel", restart = "none", group = "world" },
    { name = "graphicsOutlineMode",         label = "Outline Mode (Panel)",       tier = "panel", valueType = "number", min = 0, max = 2, step = 1, raid = "raidGraphicsOutlineMode", source = "panel", restart = "none", group = "world" },
    { name = "graphicsTextureResolution",   label = "Texture Resolution (Panel)", tier = "panel", valueType = "number", min = 0, max = 2, step = 1, raid = "raidGraphicsTextureResolution", source = "panel", restart = "none", group = "world" },
    { name = "graphicsSpellDensity",        label = "Spell Density (Panel)",      tier = "panel", valueType = "number", min = 0, max = 5, step = 1, raid = "raidGraphicsSpellDensity", source = "panel", restart = "none", group = "world" },
    { name = "graphicsProjectedTextures",   label = "Projected Textures (Panel)", tier = "panel", valueType = "bool",   min = 0, max = 1, step = 1, raid = "raidGraphicsProjectedTextures", source = "panel", restart = "none", group = "world" },
    { name = "graphicsLightMode",           label = "Lighting (Panel)",           tier = "panel", valueType = "number", min = 0, max = 3, step = 1, raid = "raidGraphicsLightMode", source = "panel", restart = "none", group = "world" },

    -- Stage 2: Raid Panel Controls
    { name = "raidGraphicsViewDistance",      label = "Raid View Distance (Panel)",      tier = "panel", valueType = "number", min = 0, max = 9, step = 1, offset = 1, source = "panel", restart = "none", group = "raid" },
    { name = "raidGraphicsEnvironmentDetail", label = "Raid Environment Detail (Panel)", tier = "panel", valueType = "number", min = 0, max = 9, step = 1, offset = 1, source = "panel", restart = "none", group = "raid" },
    { name = "raidGraphicsGroundClutter",     label = "Raid Ground Clutter (Panel)",     tier = "panel", valueType = "number", min = 0, max = 9, step = 1, offset = 1, source = "panel", restart = "none", group = "raid" },
    { name = "raidGraphicsShadowQuality",     label = "Raid Shadow Quality (Panel)",     tier = "panel", valueType = "number", min = 0, max = 5, step = 1, source = "panel", restart = "none", group = "raid" },
    { name = "raidGraphicsLiquidDetail",      label = "Raid Liquid Detail (Panel)",      tier = "panel", valueType = "number", min = 0, max = 3, step = 1, source = "panel", restart = "none", group = "raid" },
    { name = "raidGraphicsPBRLiquidDetail",   label = "Raid PBR Liquid (Panel)",         tier = "panel", valueType = "number", min = 0, max = 2, step = 1, source = "panel", restart = "none", group = "raid" },
    { name = "raidGraphicsParticleDensity",   label = "Raid Particle Density (Panel)",   tier = "panel", valueType = "number", min = 0, max = 5, step = 1, source = "panel", restart = "none", group = "raid" },
    { name = "raidGraphicsSSAO",              label = "Raid SSAO (Panel)",               tier = "panel", valueType = "number", min = 0, max = 4, step = 1, source = "panel", restart = "none", group = "raid" },
    { name = "raidGraphicsDepthEffects",      label = "Raid Depth Effects (Panel)",      tier = "panel", valueType = "number", min = 0, max = 3, step = 1, source = "panel", restart = "none", group = "raid" },
    { name = "raidGraphicsComputeEffects",    label = "Raid Compute Effects (Panel)",    tier = "panel", valueType = "number", min = 0, max = 4, step = 1, source = "panel", restart = "none", group = "raid" },
    { name = "raidGraphicsOutlineMode",       label = "Raid Outline Mode (Panel)",       tier = "panel", valueType = "number", min = 0, max = 2, step = 1, source = "panel", restart = "none", group = "raid" },
    { name = "raidGraphicsTextureResolution", label = "Raid Texture Resolution (Panel)", tier = "panel", valueType = "number", min = 0, max = 2, step = 1, source = "panel", restart = "none", group = "raid" },
    { name = "raidGraphicsSpellDensity",      label = "Raid Spell Density (Panel)",      tier = "panel", valueType = "number", min = 0, max = 5, step = 1, source = "panel", restart = "none", group = "raid" },
    { name = "raidGraphicsProjectedTextures", label = "Raid Projected Textures (Panel)", tier = "panel", valueType = "bool",   min = 0, max = 1, step = 1, source = "panel", restart = "none", group = "raid" },
    { name = "raidGraphicsLightMode",         label = "Raid Lighting (Panel)",           tier = "panel", valueType = "number", min = 0, max = 3, step = 1, source = "panel", restart = "none", group = "raid" },

    -- Stage 3: Raw World CVars (Distance, LOD, Ground, Shadows, Lighting, Water, Effects, Textures)
    { name = "farclip",               label = "World Draw Distance",       tier = "raw", valueType = "number", min = 1000, max = 15000, step = 250, raid = "RAIDfarclip", source = "rows", restart = "none", group = "world" },
    { name = "horizonClip",           label = "Horizon Clip",              tier = "raw", valueType = "number", min = 1000, max = 15000, step = 250, raid = "RAIDhorizonClip", source = "rows", restart = "none", group = "world" },
    { name = "horizonStart",          label = "Horizon Start",             tier = "raw", valueType = "number", min = 400,  max = 6000,  step = 100, raid = "RAIDhorizonStart", source = "rows", restart = "none", group = "world" },
    { name = "terrainLodDist",        label = "Terrain LOD Distance",      tier = "raw", valueType = "number", min = 100,  max = 1000,  step = 25,  raid = "RAIDterrainLodDist", source = "rows", restart = "none", group = "world" },
    { name = "terrainLodDiv",         label = "Terrain LOD Divisor",       tier = "raw", valueType = "number", min = 128,  max = 1024,  step = 64,  raid = "RAIDterrainLodDiv", source = "rows", restart = "none", group = "world" },
    { name = "wmoLodDist",            label = "Building LOD Distance",     tier = "raw", valueType = "number", min = 100,  max = 800,   step = 25,  raid = "RAIDwmoLodDist", source = "rows", restart = "none", group = "world" },
    { name = "wmoDoodadDist",         label = "Building Furnishings Dist", tier = "raw", valueType = "number", min = 500,  max = 4000,  step = 100, source = "probe", restart = "none", group = "world" },
    { name = "doodadLodScale",        label = "Doodad LOD Scale",          tier = "raw", valueType = "number", min = 25,   max = 300,   step = 5,   raid = "RAIDdoodadLodScale", source = "rows", restart = "none", group = "world" },
    { name = "entityLodDist",         label = "Creature LOD Distance",     tier = "raw", valueType = "number", min = 1,    max = 20,    step = 1,   raid = "RAIDentityLodDist", source = "rows", restart = "none", group = "world" },
    { name = "lodObjectCullSize",     label = "Smallest Object Drawn",     tier = "raw", valueType = "number", min = 1,    max = 100,   step = 1,   raid = "RAIDlodObjectCullSize", source = "client", restart = "none", group = "world", lowerIsMore = true },
    { name = "lodObjectCullDist",     label = "Small Object Cull Dist",    tier = "raw", valueType = "number", min = 1,    max = 200,   step = 5,   raid = "RAIDlodObjectCullDist", source = "client", restart = "none", group = "world" },
    { name = "lodObjectMinSize",      label = "Object Minimum Size",       tier = "raw", valueType = "number", min = 0,    max = 100,   step = 1,   raid = "RAIDlodObjectMinSize", source = "client", restart = "none", group = "world", lowerIsMore = true },
    { name = "lodObjectFadeScale",    label = "Object Fade Scale",         tier = "raw", valueType = "number", min = 50,   max = 500,   step = 10,  raid = "RAIDlodObjectFadeScale", source = "client", restart = "none", group = "world" },
    { name = "groundEffectDensity",   label = "Grass Density",             tier = "raw", valueType = "number", min = 16,   max = 256,   step = 8,   raid = "RAIDgroundEffectDensity", source = "rows", restart = "none", group = "world" },
    { name = "groundEffectDist",      label = "Grass Distance",            tier = "raw", valueType = "number", min = 40,   max = 500,   step = 10,  raid = "RAIDgroundEffectDist", source = "rows", restart = "none", group = "world" },
    { name = "shadowMode",            label = "Shadow Mode",               tier = "raw", valueType = "number", min = 0,    max = 4,     step = 1,   raid = "RAIDshadowMode", source = "rows", restart = "none", group = "world" },
    { name = "shadowTextureSize",     label = "Shadow Map Size",           tier = "raw", valueType = "number", min = 512,  max = 2048,  step = 256, raid = "RAIDshadowTextureSize", source = "client", restart = "none", group = "world" },
    { name = "shadowSoft",            label = "Soft Shadows",              tier = "raw", valueType = "bool",   min = 0,    max = 1,     step = 1,   raid = "RAIDshadowSoft", source = "client", restart = "none", group = "world" },
    { name = "shadowNumCascades",     label = "Shadow Cascades",           tier = "raw", valueType = "number", min = 1,    max = 4,     step = 1,   raid = "RAIDshadowNumCascades", source = "client", restart = "none", group = "world" },
    { name = "shadowBlendCascades",   label = "Blend Shadow Cascades",     tier = "raw", valueType = "bool",   min = 0,    max = 1,     step = 1,   raid = "RAIDshadowBlendCascades", source = "client", restart = "none", group = "world" },
    { name = "entityShadowFadeScale", label = "Creature Shadow Distance",  tier = "raw", valueType = "number", min = 10,   max = 100,   step = 5,   raid = "RAIDentityShadowFadeScale", source = "rows", restart = "none", group = "world" },
    { name = "giQuality",             label = "Global Illumination",       tier = "raw", valueType = "number", min = 0,    max = 4,     step = 1,   raid = "RAIDgiQuality", source = "rows", restart = "none", group = "world" },
    { name = "SSAO",                  label = "Ambient Occlusion (Raw)",   tier = "raw", valueType = "number", min = 0,    max = 4,     step = 1,   raid = "RAIDSSAO", source = "rows", restart = "none", group = "world" },
    { name = "sunShafts",             label = "Sun Shafts",                tier = "raw", valueType = "number", min = 0,    max = 2,     step = 1,   raid = "RAIDsunShafts", source = "rows", restart = "none", group = "world" },
    { name = "volumeFog",             label = "Volumetric Fog",            tier = "raw", valueType = "bool",   min = 0,    max = 1,     step = 1,   raid = "RAIDvolumeFog", source = "rows", restart = "none", group = "world" },
    { name = "volumeFogLevel",        label = "Volumetric Fog Quality",    tier = "raw", valueType = "number", min = 0,    max = 4,     step = 1,   raid = "RAIDvolumeFogLevel", source = "client", restart = "none", group = "world" },
    { name = "waterDetail",           label = "Water Detail (Raw)",        tier = "raw", valueType = "number", min = 0,    max = 3,     step = 1,   raid = "RAIDwaterDetail", source = "rows", restart = "none", group = "world" },
    { name = "pbrLiquidDetail",       label = "PBR Water (Raw)",           tier = "raw", valueType = "number", min = 0,    max = 2,     step = 1,   raid = "RAIDpbrLiquidDetail", source = "rows", restart = "none", group = "world" },
    { name = "rippleDetail",          label = "Ripple Detail",             tier = "raw", valueType = "number", min = 0,    max = 2,     step = 1,   raid = "RAIDrippleDetail", source = "client", restart = "none", group = "world" },
    { name = "reflectionMode",        label = "Reflection Mode",           tier = "raw", valueType = "number", min = 0,    max = 3,     step = 1,   raid = "RAIDreflectionMode", source = "client", restart = "none", group = "world" },
    { name = "reflectionDownscale",   label = "Reflection Downscale",      tier = "raw", valueType = "number", min = 0,    max = 4,     step = 1,   raid = "RAIDreflectionDownscale", source = "client", restart = "none", group = "world", lowerIsMore = true },
    { name = "refraction",            label = "Refraction",                tier = "raw", valueType = "number", min = 0,    max = 2,     step = 1,   raid = "RAIDrefraction", source = "rows", restart = "none", group = "world" },
    { name = "particleDensity",       label = "Particle Density (Raw)",    tier = "raw", valueType = "number", min = 10,   max = 100,   step = 10,  raid = "RAIDparticleDensity", source = "rows", restart = "none", group = "world" },
    { name = "particleMTDensity",     label = "Threaded Particles",        tier = "raw", valueType = "number", min = 0,    max = 100,   step = 10,  raid = "RAIDparticleMTDensity", source = "rows", restart = "none", group = "world" },
    { name = "particulatesEnabled",   label = "Particulates",              tier = "raw", valueType = "bool",   min = 0,    max = 1,     step = 1,   raid = "RAIDparticulatesEnabled", source = "rows", restart = "none", group = "world" },
    { name = "weatherDensity",        label = "Weather Density",           tier = "raw", valueType = "number", min = 0,    max = 3,     step = 1,   raid = "RAIDweatherDensity", source = "rows", restart = "none", group = "world" },
    { name = "spellClutter",          label = "Spell Clutter (Raw)",       tier = "raw", valueType = "number", min = 0,    max = 4,     step = 1,   raid = "RAIDspellClutter", source = "probe", restart = "none", group = "world" },
    { name = "projectedTextures",     label = "Projected Textures (Raw)",  tier = "raw", valueType = "bool",   min = 0,    max = 1,     step = 1,   raid = "RAIDprojectedTextures", source = "rows", restart = "none", group = "world" },
    { name = "DepthBasedOpacity",     label = "Depth-Based Opacity",       tier = "raw", valueType = "bool",   min = 0,    max = 1,     step = 1,   raid = "RAIDDepthBasedOpacity", source = "rows", restart = "none", group = "world" },
    { name = "OutlineEngineMode",     label = "Outline Engine Mode",       tier = "raw", valueType = "number", min = 0,    max = 3,     step = 1,   raid = "RAIDOutlineEngineMode", source = "rows", restart = "none", group = "world" },
    { name = "clusteredShading",      label = "Clustered Shading",         tier = "raw", valueType = "bool",   min = 0,    max = 1,     step = 1,   raid = "RAIDclusteredShading", source = "rows", restart = "none", group = "world" },
    { name = "RenderFormat",          label = "Render Format",             tier = "raw", valueType = "number", min = 0,    max = 3,     step = 1,   raid = "RAIDRenderFormat", source = "client", restart = "none", group = "world" },
    { name = "terrainMipLevel",       label = "Terrain Mip Level",         tier = "raw", valueType = "number", min = 0,    max = 1,     step = 1,   raid = "RAIDterrainMipLevel", source = "client", restart = "none", group = "world", lowerIsMore = true },
    { name = "worldBaseMip",          label = "World Base Mip",            tier = "raw", valueType = "number", min = 0,    max = 2,     step = 1,   raid = "RAIDworldBaseMip", source = "rows", restart = "none", group = "world", lowerIsMore = true },
    { name = "componentTextureLevel", label = "Character Texture Mip",     tier = "raw", valueType = "number", min = 0,    max = 2,     step = 1,   raid = "RAIDcomponentTextureLevel", source = "rows", restart = "none", group = "world", lowerIsMore = true },
    { name = "textureFilteringMode",  label = "Texture Filtering (AF)",    tier = "raw", valueType = "number", min = 0,    max = 5,     step = 1,   source = "client", restart = "none", group = "world" },

    -- Stage 3: Scaling, AA, VRS & Sharpening (Standalone)
    { name = "RenderScale",           label = "Render Scale",              tier = "raw", valueType = "number", min = 0.5,  max = 1.0,   step = 0.05, source = "client", restart = "none", group = "scaling" },
    { name = "ResampleQuality",       label = "Resample Quality",          tier = "raw", valueType = "number", min = 0,    max = 3,     step = 1,    source = "panel",  restart = "none", group = "scaling" },
    { name = "DynamicRenderScale",    label = "Dynamic Render Scale",      tier = "raw", valueType = "bool",   min = 0,    max = 1,     step = 1,    source = "panel",  restart = "none", group = "scaling" },
    { name = "ResampleAlwaysSharpen", label = "Native Sharpening",         tier = "raw", valueType = "bool",   min = 0,    max = 1,     step = 1,    source = "client", restart = "none", group = "scaling" },
    { name = "ResampleSharpness",     label = "Sharpening (0=Max, 2=Off)", tier = "raw", valueType = "number", min = 0.0,  max = 2.0,   step = 0.1,  source = "client", restart = "none", group = "scaling", lowerIsMore = true },
    { name = "ffxAntiAliasingMode",   label = "Anti-Aliasing Mode",        tier = "raw", valueType = "number", min = 0,    max = 4,     step = 1,    source = "panel",  restart = "none", group = "scaling" },
    { name = "CMAA2Quality",          label = "CMAA2 Quality",             tier = "raw", valueType = "number", min = 0,    max = 3,     step = 1,    source = "client", restart = "none", group = "scaling" },
    { name = "CMAA2HalfFloat",        label = "CMAA2 Half Float",          tier = "raw", valueType = "bool",   min = 0,    max = 1,     step = 1,    source = "client", restart = "none", group = "scaling", lowerIsMore = true },
    { name = "vrsValar",              label = "Variable Rate Shading",     tier = "raw", valueType = "number", min = 0,    max = 2,     step = 1,    source = "panel",  restart = "none", group = "scaling", lowerIsMore = true },
    { name = "LowLatencyMode",        label = "Low Latency Mode",          tier = "raw", valueType = "number", min = 0,    max = 5,     step = 1,    source = "client", restart = "none", group = "scaling" },
    { name = "useMaxFPS",             label = "Cap Foreground FPS",        tier = "raw", valueType = "bool",   min = 0,    max = 1,     step = 1,    source = "panel",  restart = "none", group = "scaling" },
    { name = "maxFPS",                label = "Foreground FPS Cap",        tier = "raw", valueType = "number", min = 8,    max = 240,   step = 1,    source = "probe",  restart = "none", group = "scaling" },
    { name = "useMaxFPSBk",           label = "Cap Background FPS",        tier = "raw", valueType = "bool",   min = 0,    max = 1,     step = 1,    source = "panel",  restart = "none", group = "scaling" },
    { name = "maxFPSBk",              label = "Background FPS Cap",        tier = "raw", valueType = "number", min = 8,    max = 200,   step = 1,    source = "probe",  restart = "none", group = "scaling" },
    { name = "vsync",                 label = "Vertical Sync",             tier = "raw", valueType = "bool",   min = 0,    max = 1,     step = 1,    source = "panel",  restart = "none", group = "scaling" },

    -- Stage 3: Key Raid Raw CVars (for Raid tab & Diagnostics)
    { name = "RAIDfarclip",               label = "Raid Draw Distance",        tier = "raw", valueType = "number", min = 1000, max = 15000, step = 250, source = "rows",   restart = "none", group = "raid" },
    { name = "RAIDhorizonClip",           label = "Raid Horizon Clip",         tier = "raw", valueType = "number", min = 1000, max = 15000, step = 250, source = "rows",   restart = "none", group = "raid" },
    { name = "RAIDhorizonStart",          label = "Raid Horizon Start",        tier = "raw", valueType = "number", min = 400,  max = 6000,  step = 100, source = "rows",   restart = "none", group = "raid" },
    { name = "RAIDshadowMode",            label = "Raid Shadow Mode",          tier = "raw", valueType = "number", min = 0,    max = 4,     step = 1,   source = "rows",   restart = "none", group = "raid" },
    { name = "RAIDreflectionMode",        label = "Raid Reflection Mode",      tier = "raw", valueType = "number", min = 0,    max = 3,     step = 1,   source = "client", restart = "none", group = "raid" },
    { name = "RAIDparticleDensity",       label = "Raid Particle Density",     tier = "raw", valueType = "number", min = 10,   max = 100,   step = 10,  source = "probe",  restart = "none", group = "raid" },
    { name = "RAIDspellClutter",          label = "Raid Spell Clutter",        tier = "raw", valueType = "number", min = 0,    max = 4,     step = 1,   source = "probe",  restart = "none", group = "raid" },
    { name = "RAIDlodObjectFadeScale",    label = "Raid Object Fade Scale",    tier = "raw", valueType = "number", min = 50,   max = 500,   step = 10,  source = "client", restart = "none", group = "raid" },
    { name = "RAIDgroundEffectDensity",   label = "Raid Grass Density",        tier = "raw", valueType = "number", min = 16,   max = 256,   step = 8,   source = "rows",   restart = "none", group = "raid" },
    { name = "RAIDprojectedTextures",     label = "Raid Projected Textures",   tier = "raw", valueType = "bool",   min = 0,    max = 1,     step = 1,   source = "rows",   restart = "none", group = "raid" },

    -- Read-Only Diagnostics (Restart-requiring, Engine/Threading/Streaming, and Do-Not-Write)
    { name = "gxApi",                        label = "Graphics API",               tier = "diagnostic", valueType = "string", source = "panel",  restart = "gx",   group = "diag" },
    { name = "physicsLevel",                 label = "Cloth Physics",              tier = "diagnostic", valueType = "number", source = "panel",  restart = "game", group = "diag" },
    { name = "gxMaxFrameLatency",            label = "Max Frame Latency",          tier = "diagnostic", valueType = "number", source = "probe",  restart = "gx",   group = "diag" },
    { name = "shadowRt",                     label = "Ray-Traced Shadows (Skip)",  tier = "diagnostic", valueType = "number", source = "client", restart = "none", group = "diag" },
    { name = "GxAllowCachelessShaderMode",   label = "Cacheless Shader Mode",      tier = "diagnostic", valueType = "bool",   source = "client", restart = "game", group = "diag" },
    { name = "ThreadPoolPerThreadAllocator", label = "ThreadPool Per-Thread Alloc",tier = "diagnostic", valueType = "number", source = "client", restart = "game", group = "diag" },
    { name = "M2UseThreads",                 label = "M2 Multithreading",          tier = "diagnostic", valueType = "bool",   source = "client", restart = "game", group = "diag" },
    { name = "M2UseInstancing",              label = "M2 Instancing",              tier = "diagnostic", valueType = "bool",   source = "client", restart = "game", group = "diag" },
    { name = "gxMTDisable",                  label = "MT Render Disabled",         tier = "diagnostic", valueType = "bool",   source = "client", restart = "gx",   group = "diag" },
    { name = "GxCompatAllowSM6",             label = "DX12 Shader Model 6",        tier = "diagnostic", valueType = "bool",   source = "client", restart = "gx",   group = "diag" },
    { name = "GxCompatAsyncComputeQueue",    label = "DX12 Async Compute",         tier = "diagnostic", valueType = "bool",   source = "client", restart = "gx",   group = "diag" },
    { name = "GxCompatAsyncShaderCompilation", label = "DX12 Async Shaders",       tier = "diagnostic", valueType = "bool",   source = "client", restart = "gx",   group = "diag" },
    { name = "GxCompatCommandListMultiThreading", label = "DX12 MT Command Lists", tier = "diagnostic", valueType = "bool",   source = "client", restart = "gx",   group = "diag" },
    { name = "GxCompatWorkSubmitOptimizations", label = "DX12 Work Submit Opt",    tier = "diagnostic", valueType = "bool",   source = "client", restart = "gx",   group = "diag" },
    { name = "vrsWorldGeo",                  label = "VRS World Geo",              tier = "diagnostic", valueType = "string", source = "probe",  restart = "none", group = "diag" },
    { name = "vrsParticles",                 label = "VRS Particles",              tier = "diagnostic", valueType = "string", source = "probe",  restart = "none", group = "diag" },
    { name = "worldPreloadHighResTextures",  label = "Preload High-Res Textures",  tier = "diagnostic", valueType = "bool",   source = "client", restart = "none", group = "diag" },
    { name = "preloadPlayerModels",          label = "Preload Player Models",      tier = "diagnostic", valueType = "bool",   source = "probe",  restart = "none", group = "diag" },
    { name = "animFrameSkipLOD",             label = "Anim Frame Skip LOD",        tier = "diagnostic", valueType = "bool",   source = "probe",  restart = "none", group = "diag" },
    { name = "componentCompress",            label = "Character Tex Compression",  tier = "diagnostic", valueType = "bool",   source = "probe",  restart = "none", group = "diag" },
}

ns.SCHEMA_BY_NAME = {}
for _, entry in ipairs(ns.SCHEMA) do
    ns.SCHEMA_BY_NAME[entry.name] = entry
end

-- Helper: build ordered list of ALL writable baseline CVars (masters, panels, all 43 world+raid row CVars, scaling/AA).
ns.ALL_BASELINE_CVARS = {}
do
    local seen = {}
    local function add(name)
        if name and not seen[name] and not ns.DO_NOT_WRITE[name] then
            seen[name] = true
            ns.ALL_BASELINE_CVARS[#ns.ALL_BASELINE_CVARS + 1] = name
        end
    end
    -- Stage 1: Masters
    add("graphicsQuality")
    add("RAIDgraphicsQuality")
    -- Stage 2: Panels
    add("RAIDsettingsEnabled")
    for _, p in ipairs(ns.PANEL_LEVEL_ORDER) do add(p.world); add(p.raid) end
    for _, p in ipairs(ns.PANEL_DROPDOWN_ORDER) do add(p.world); add(p.raid) end
    -- Stage 3: All 43 row CVars (world + raid twins) + remaining writable schema CVars
    for _, raw in ipairs(ns.ROW_CVARS) do
        add(raw)
        add("RAID" .. raw)
    end
    for _, entry in ipairs(ns.SCHEMA) do
        if entry.tier ~= "diagnostic" then
            add(entry.name)
            if entry.raid then add(entry.raid) end
        end
    end
end
