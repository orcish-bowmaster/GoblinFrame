local _, ns = ...

--[[============================================================================
  GoblinFrame v0.1.0 — Bench.lua
  ----------------------------------------------------------------------------
  Purpose:
    Owns all frame-time measurement, automated tuning, and zone-context logic:
      1. Target-FPS Auto-Benchmark (Bench.StartCompareBench)
         - Explicit Bench.PHASE state machine: IDLE -> APPLYING -> SETTLE -> SAMPLE.
         - Tests Live + Performance + Balanced + Max In-Game + Ultra Natural.
         - Optional Uncapped mode disables useMaxFPS/vsync, verifies they took
           effect, and restores them cleanly via criticalQueue.
      2. Single-Setting A/B/A Cost Tester (Bench.StartSettingCostTest)
         - Sandwiches Baseline -> Candidate -> Baseline (~18s) to cancel out
           scene drift, computes FPS & P99 deltas, and flags run-to-run noise.
      3. Opt-In Adaptive Target-FPS (Bench.ADAPTIVE_STATE: OFF / MONITORING / COOLDOWN)
         - Runs out-of-combat on a 2s ticker with hysteresis (3 low ticks to
           step down, 6 high ticks to step up).
         - Checks live values before stepping down (never raises quality).
         - Uses adaptiveGen generation counter so disabling or manual edits
           invalidate stale step snapshots immediately.
      4. Zone / Context & Per-Map Auto-Switch (Bench.CheckZoneSwitch)
         - Separate World / City / Dungeon / Raid / PvP slots + C_Map overrides.
      5. Manual /gf bench frame-time logger.

  Contributor Notes:
    - Sample arrays are cleared in-place via Engine.ClearArrayInPlace() to
      avoid GC churn between stages.
    - All CVar writes go through Engine.ApplyOperations() with internal=true.
    - Zero pairs() usage anywhere in this file.
============================================================================]]

local Bench = {}
ns.Bench = Bench

local Engine = ns.Engine
local Presets = ns.Presets

Bench.PHASE = {
    IDLE     = "IDLE",
    APPLYING = "APPLYING",
    SETTLE   = "SETTLE",
    SAMPLE   = "SAMPLE",
}

Bench.ADAPTIVE_STATE = {
    OFF        = "OFF",
    MONITORING = "MONITORING",
    COOLDOWN   = "COOLDOWN",
}

Bench.manualBench = nil
Bench.compareBench = nil
Bench.abBench = nil
Bench.adaptiveState = Bench.ADAPTIVE_STATE.OFF
Bench.adaptiveLevel = 0          -- Current step-down depth (0 = untouched)
Bench.adaptiveSavedSteps = {}    -- Stack of snapshots for each adaptive step taken

local manualFrame = nil
local benchUpdateFrame = nil
local adaptiveTicker = nil
local adaptiveLowTicks = 0
local adaptiveHighTicks = 0
local adaptiveCooldownTicks = 0
local lastZoneKey = nil

local function Percentile(sorted, pct)
    local n = #sorted
    if n == 0 then return 0 end
    local idx = math.max(1, math.min(n, math.ceil((pct / 100) * n)))
    return sorted[idx]
end

local function Round2(x)
    return math.floor(x * 100 + 0.5) / 100
end

function Bench.IsRunning()
    return Bench.compareBench ~= nil or Bench.abBench ~= nil
end

function Bench.DetectTargetFps()
    local useCap = Engine.GetCVar("useMaxFPS")
    local cap = tonumber(Engine.GetCVar("maxFPS"))
    if useCap == "1" and cap and cap >= 8 then
        return math.min(240, math.floor(cap + 0.5))
    end
    local ref = tonumber(Engine.GetCVar("gxRefresh"))
    if ref and ref >= 50 and ref <= 360 then
        return math.floor(ref + 0.5)
    end
    return 60
end

local function GradeTier(avgFps, low1Fps, stutters, targetFps)
    if low1Fps >= targetFps * 0.90 and stutters <= 1 then
        return "Smooth", "green"
    elseif avgFps >= targetFps * 0.90 and low1Fps >= targetFps * 0.65 then
        return "Minor Dips", "yellow"
    end
    return "Struggling", "red"
end

-- ---- Manual /gf bench Frame-Time Logger ----

local BENCH_CVARS = {
    "graphicsQuality", "RAIDgraphicsQuality", "RAIDsettingsEnabled",
    "RenderScale", "DynamicRenderScale", "ResampleQuality", "ResampleAlwaysSharpen", "ResampleSharpness",
    "ffxAntiAliasingMode", "CMAA2Quality", "vrsValar", "LowLatencyMode", "useMaxFPS", "maxFPS", "vsync",
    "farclip", "horizonClip", "horizonStart", "lodObjectFadeScale", "groundEffectDensity", "groundEffectDist",
    "shadowMode", "shadowTextureSize", "giQuality", "SSAO", "volumeFogLevel", "reflectionMode",
    "RAIDfarclip", "RAIDshadowMode", "RAIDreflectionMode", "RAIDparticleDensity", "RAIDspellClutter",
    "raidGraphicsParticleDensity", "RAIDlodObjectFadeScale", "RAIDgroundEffectDensity",
}

function Bench.StopBench(reason)
    local b = Bench.manualBench
    if not b then return nil end
    Bench.manualBench = nil
    if manualFrame then manualFrame:SetScript("OnUpdate", nil) end

    local samples = b.samples
    local n = #samples
    if n == 0 then
        ns.Print("Benchmark \"%s\" stopped with 0 frames.", b.label)
        if ns.UI and ns.UI.Refresh then ns.UI.Refresh() end
        return nil
    end

    local totalMs, overBudget, hitches50 = 0, 0, 0
    for i = 1, n do
        local ms = samples[i]
        totalMs = totalMs + ms
        if ms > Engine.FRAME_BUDGET_MS then overBudget = overBudget + 1 end
        if ms > 50 then hitches50 = hitches50 + 1 end
    end
    table.sort(samples)

    local dur = totalMs / 1000
    local avgMs = totalMs / n
    local avgFps = dur > 0 and (n / dur) or 0
    local p50 = Percentile(samples, 50)
    local p95 = Percentile(samples, 95)
    local p99 = Percentile(samples, 99)
    local maxMs = samples[n]
    local overPct = (overBudget / n) * 100
    Engine.ClearArrayInPlace(samples)

    local cvars = {}
    for i = 1, #BENCH_CVARS do
        local cname = BENCH_CVARS[i]
        local v = Engine.GetCVar(cname)
        if v ~= nil then cvars[cname] = v end
    end

    local instName, instType = "", "none"
    if GetInstanceInfo then
        local nInst, tInst = GetInstanceInfo()
        instName = nInst or ""
        instType = tInst or "none"
    end

    local record = {
        label = b.label,
        capturedAt = date and date("%Y-%m-%d %H:%M:%S") or "",
        reason = reason or "manual",
        zone = GetRealZoneText and GetRealZoneText() or "",
        subzone = GetSubZoneText and GetSubZoneText() or "",
        instance = instName,
        instanceType = instType,
        inCombatStart = b.inCombatStart,
        inCombatEnd = Engine.InCombat(),
        durationSec = Round2(dur),
        frames = n,
        avgFps = Round2(avgFps),
        avgMs = Round2(avgMs),
        p50Ms = Round2(p50),
        p95Ms = Round2(p95),
        p99Ms = Round2(p99),
        maxMs = Round2(maxMs),
        budgetMs = Engine.FRAME_BUDGET_MS,
        overBudgetFrames = overBudget,
        overBudgetPct = Round2(overPct),
        hitches50ms = hitches50,
        luaMemStartKB = b.memStartKB,
        luaMemEndKB = collectgarbage and math.floor(collectgarbage("count")) or 0,
        cvars = cvars,
    }

    local db = Engine.DB()
    db.benchmarks[#db.benchmarks + 1] = record
    while #db.benchmarks > Engine.MAX_BENCHMARKS do
        table.remove(db.benchmarks, 1)
    end
    Engine.LogEvent("bench_done", b.label, ("avg=%.1fms p99=%.1fms max=%.1fms >13.5ms=%.1f%%"):format(avgMs, p99, maxMs, overPct))
    ns.Print("Bench \"%s\" saved (%d frames, %.1fs): avg %.1f fps (%.2f ms) | p50 %.2f | p99 %.2f | max %.2f ms | >13.5ms: %.1f%%.",
        b.label, n, dur, avgFps, avgMs, p50, p99, maxMs, overPct)
    if ns.UI and ns.UI.Refresh then ns.UI.Refresh() end
    return record
end

function Bench.StartBench(label, maxSeconds)
    if Bench.manualBench then
        return Bench.StopBench("toggled")
    end
    local cleanLabel = (label and label ~= "") and label or ("run-" .. (date and date("%H%M%S") or "1"))
    local limit = tonumber(maxSeconds) or 30
    if limit < 5 then limit = 5 elseif limit > 120 then limit = 120 end

    Bench.manualBench = {
        label = cleanLabel,
        maxSeconds = limit,
        elapsed = 0,
        samples = {},
        inCombatStart = Engine.InCombat(),
        memStartKB = collectgarbage and math.floor(collectgarbage("count")) or 0,
    }

    if not manualFrame and type(CreateFrame) == "function" then
        manualFrame = CreateFrame("Frame")
    end
    if manualFrame then
        manualFrame:SetScript("OnUpdate", function(_, dt)
            local b = Bench.manualBench
            if not b then return end
            b.elapsed = b.elapsed + dt
            b.samples[#b.samples + 1] = dt * 1000
            if b.elapsed >= b.maxSeconds then
                Bench.StopBench("timeout")
            end
        end)
    end

    ns.Print("Benchmark \"%s\" started (%ds max). Type /gf stop to finish early.", cleanLabel, limit)
    if ns.UI and ns.UI.Refresh then ns.UI.Refresh() end
    return true
end

-- ---- Shared Benchmark Update Frame ----

local function EnsureBenchUpdateFrame()
    if not benchUpdateFrame and type(CreateFrame) == "function" then
        benchUpdateFrame = CreateFrame("Frame")
    end
    return benchUpdateFrame
end

local function ComputeStats(samples, targetFps)
    local n = #samples
    local totalMs, stutters, bgFrames = 0, 0, 0
    for i = 1, n do
        local ms = samples[i]
        totalMs = totalMs + ms
        if ms > 50 then stutters = stutters + 1 end
        if ms >= 31 and ms <= 36 then bgFrames = bgFrames + 1 end
    end
    table.sort(samples)
    local dur = totalMs / 1000
    local avgFps = dur > 0 and (n / dur) or 0
    local p99Ms = Percentile(samples, 99)
    local low1Fps = p99Ms > 0 and (1000 / p99Ms) or 0
    local bgCapWarn = targetFps > 35 and n > 0 and (bgFrames / n) > 0.05
    return Round2(avgFps), Round2(low1Fps), Round2(p99Ms), stutters, bgCapWarn
end

-- ---- 1. Target-FPS Auto-Benchmark (Live + Performance + Balanced + Max In-Game + Ultra Natural) ----

function Bench.StopCompareBench(reason, skipRestore)
    local cb = Bench.compareBench
    if not cb then return false end
    Bench.compareBench = nil
    cb.phase = Bench.PHASE.IDLE
    if benchUpdateFrame then benchUpdateFrame:SetScript("OnUpdate", nil) end
    Engine.ClearArrayInPlace(cb.samples)
    -- Invalidate any in-flight stage verifier so it cannot queue behind our Pre-Test Restore
    Engine.InvalidateActiveApply()

    if not skipRestore and cb.restoreSnap and #cb.restoreSnap > 0 then
        local preTier = cb.preTestTierKey
        local isCancel = (reason ~= "done")
        local cancelReason = tostring(reason or "stopped")
        Engine.ApplyOperations("Restore Pre-Test", cb.restoreSnap, {
            skipUndo = true,
            noRollback = true,
            quiet = true,
            remember = false,
            critical = true,
            internal = true,
            tierKey = preTier,
            clearTierKey = (preTier == nil),
            onComplete = function(ok)
                -- Re-evaluate zone after benchmark restore in case player changed zones during test
                lastZoneKey = nil
                Engine.zoneRecheckNeeded = true
                if isCancel then
                    if ok then
                        ns.Print("Target-FPS Test cancelled (%s). Your previous settings were restored.", cancelReason)
                    else
                        ns.Print("Target-FPS Test cancelled (%s); restore had a partial mismatch.", cancelReason)
                    end
                end
            end,
        })
    elseif reason ~= "done" and not skipRestore then
        Engine.DB().activeTierKey = cb.preTestTierKey
        lastZoneKey = nil
        Engine.zoneRecheckNeeded = true
        ns.Print("Target-FPS Test cancelled (%s).", tostring(reason or "stopped"))
    end

    if reason ~= "done" then
        if ns.UI and ns.UI.Refresh then ns.UI.Refresh() end
        return false
    end

    -- Pick highest selectable preset tier (excluding "live_current") that graded Smooth, else Minor Dips
    local recommendedKey = nil
    for i = 1, #cb.results do
        local r = cb.results[i]
        if r.key ~= "live_current" and r.grade == "Smooth" then
            recommendedKey = r.key
        end
    end
    if not recommendedKey then
        for i = 1, #cb.results do
            local r = cb.results[i]
            if r.key ~= "live_current" and r.grade == "Minor Dips" then
                recommendedKey = r.key
            end
        end
    end

    local db = Engine.DB()
    local record = {
        capturedAt = date and date("%Y-%m-%d %H:%M") or "",
        zone = GetRealZoneText and GetRealZoneText() or "",
        targetFps = cb.targetFps,
        uncapped = cb.uncappedActual and true or false,
        recommendedKey = recommendedKey,
        rows = cb.results,
    }
    db.lastCompare = record
    db.compareHistory[#db.compareHistory + 1] = record
    while #db.compareHistory > Engine.MAX_COMPARE_HISTORY do
        table.remove(db.compareHistory, 1)
    end
    Engine.LogEvent("compare_done", "Target-FPS Test", ("target=%dfps uncapped=%s rec=%s"):format(
        cb.targetFps, tostring(cb.uncapped == true), tostring(recommendedKey or "none")))

    ns.Print("=== Target-FPS Test Complete (%s | target %d FPS%s) ===",
        record.zone ~= "" and record.zone or "Current Spot",
        cb.targetFps, cb.uncapped and " | Uncapped" or "")
    for i = 1, #cb.results do
        local r = cb.results[i]
        local recTag = (r.key == recommendedKey) and "  |cff6ee78a<-- Recommended|r" or ""
        local bgTag = r.bgCapWarn and " |cffffaa44(alt-tab!)|r" or ""
        ns.Print("  %s: |cffffffff%.0f Avg|r | %.0f P99-FPS | %d stutters [%s]%s%s",
            r.name, r.avgFps, r.low1Fps, r.stutters, r.grade, recTag, bgTag)
    end
    if not recommendedKey then
        ns.Print("Tip: Even Performance struggled at %d FPS. Try lowering Render Scale to 85%% in the Advanced tab.", cb.targetFps)
    end
    if ns.UI and ns.UI.Refresh then ns.UI.Refresh() end
    return true
end

function Bench.ApplyRecommended()
    local db = Engine.DB()
    local cmp = db.lastCompare
    if not cmp or not cmp.recommendedKey then
        ns.Print("No recommended preset available yet. Run the FPS Test first.")
        return false
    end
    return Presets.ApplyTarget(cmp.recommendedKey, { offerKeepRevert = false })
end

function Bench.StartCompareBench(opts)
    opts = opts or {}
    if Bench.compareBench then
        return Bench.StopCompareBench("manual")
    end
    if Bench.abBench then
        ns.Print("Wait for the Single-Setting A/B test to finish first.")
        return false
    end
    if Engine.IsBusy() then
        ns.Print("Busy finishing a previous apply; try again in a moment.")
        return false
    end
    if Engine.InCombat() then
        ns.Print("Cannot run Target-FPS Test during combat.")
        return false
    end

    if ns.UI and ns.UI.CancelAllDebounces then ns.UI.CancelAllDebounces() end
    if Engine.keepRevert then Engine.ConfirmKeep(true) end
    Engine.EnsureAutoBaseline()

    local db = Engine.DB()
    local restoreSnap = Engine.CaptureSnapshot(ns.ALL_BASELINE_CVARS)
    local uncapped = opts.uncapped == true
    local targetFps = tonumber(opts.targetFps) or Bench.DetectTargetFps()
    if targetFps < 8 then targetFps = 8 elseif targetFps > 240 then targetFps = 240 end

    local tiers = {
        { key = "live_current",  name = "Current Live" },
        { key = "performance",   name = "2 - Performance" },
        { key = "balanced",      name = "3 - Balanced" },
        { key = "max_ingame",    name = "4 - Max In-Game" },
        { key = "ultra_natural", name = "5 - Ultra Natural" },
    }

    local cb = {
        tiers = tiers,
        stage = 0,
        phase = Bench.PHASE.APPLYING,
        phaseElapsed = 0,
        settleSec = 1.5,
        sampleSec = 6.5,
        samples = {},
        results = {},
        restoreSnap = restoreSnap,
        preTestTierKey = db.activeTierKey,
        targetFps = targetFps,
        uncapped = uncapped,
        uncappedActual = false,
        lastUiTick = 0,
    }
    Bench.compareBench = cb

    local function beginStage(idx)
        if Bench.compareBench ~= cb then return end
        if idx > #cb.tiers then
            Bench.StopCompareBench("done")
            return
        end
        cb.stage = idx
        cb.phase = Bench.PHASE.APPLYING
        cb.phaseElapsed = 0
        Engine.ClearArrayInPlace(cb.samples)
        local t = cb.tiers[idx]
        ns.Print("FPS Test (%d/%d): %s...", idx, #cb.tiers, t.name)

        local onStageReady = function(ok, status)
            if Bench.compareBench ~= cb then return end
            if not ok then
                ns.Print("FPS Test stage %s failed (%s); aborting test.", t.name, tostring(status or "error"))
                Bench.StopCompareBench("apply_failed")
                return
            end
            if cb.uncapped and idx == 1 then
                local capOff = Engine.GetCVar("useMaxFPS") == "0"
                local vsyncOff = Engine.GetCVar("vsync") == "0"
                cb.uncappedActual = capOff and vsyncOff
                if not cb.uncappedActual then
                    ns.Print("Note: FPS cap or VSync remained active during Uncapped Test.")
                end
            end
            cb.phase = Bench.PHASE.SETTLE
            cb.phaseElapsed = 0
            if ns.UI and ns.UI.Refresh then ns.UI.Refresh() end
        end

        if t.key == "live_current" then
            if uncapped then
                Engine.ApplyOperations("Uncap For Headroom", {
                    { name = "useMaxFPS", value = 0, valueType = "bool", optional = true },
                    { name = "vsync", value = 0, valueType = "bool", optional = true },
                }, {
                    skipUndo = true, noRollback = true, quiet = true, remember = false,
                    skipExpectedUpdate = true, internal = true, onComplete = onStageReady,
                })
            else
                onStageReady(true, "live")
            end
            return
        end

        local ops = Presets.BuildOps(t.key)
        local stageOps = ops
        if uncapped then
            stageOps = {}
            for i = 1, #ops do stageOps[i] = ops[i] end
            stageOps[#stageOps + 1] = { name = "useMaxFPS", value = 0, valueType = "bool", optional = true }
            stageOps[#stageOps + 1] = { name = "vsync", value = 0, valueType = "bool", optional = true }
        end
        Engine.ApplyOperations(t.name, stageOps, {
            skipUndo = true,
            noRollback = true,
            quiet = true,
            remember = false,
            skipExpectedUpdate = true,
            internal = true,
            tierKey = t.key,
            onComplete = onStageReady,
        })
    end

    local uf = EnsureBenchUpdateFrame()
    if uf then
        uf:SetScript("OnUpdate", function(_, dt)
            local active = Bench.compareBench
            if not active then return end
            if Engine.InCombat() then
                Bench.StopCompareBench("combat")
                return
            end
            if active.phase == Bench.PHASE.APPLYING then return end

            active.phaseElapsed = active.phaseElapsed + dt
            if active.phase == Bench.PHASE.SETTLE then
                if active.phaseElapsed >= active.settleSec then
                    active.phase = Bench.PHASE.SAMPLE
                    active.phaseElapsed = 0
                    Engine.ClearArrayInPlace(active.samples)
                end
            elseif active.phase == Bench.PHASE.SAMPLE then
                active.samples[#active.samples + 1] = dt * 1000
                if active.phaseElapsed >= active.sampleSec then
                    local avgFps, low1Fps, p99Ms, stutters, bgWarn = ComputeStats(active.samples, active.targetFps)
                    local grade, color = GradeTier(avgFps, low1Fps, stutters, active.targetFps)
                    local t = active.tiers[active.stage]
                    active.results[#active.results + 1] = {
                        key = t.key,
                        name = t.name,
                        avgFps = avgFps,
                        low1Fps = low1Fps,
                        p99Ms = p99Ms,
                        stutters = stutters,
                        grade = grade,
                        color = color,
                        bgCapWarn = bgWarn,
                    }
                    beginStage(active.stage + 1)
                    return
                end
            end

            active.lastUiTick = active.lastUiTick + dt
            if active.lastUiTick >= 1.0 then
                active.lastUiTick = 0
                if ns.UI and ns.UI.UpdateBenchProgress then ns.UI.UpdateBenchProgress() end
            end
        end)
    end

    ns.Print("Starting 5-Stage Target-FPS Test (~40s | target %d FPS%s). Stand still and keep WoW focused.",
        targetFps, uncapped and " | Uncapped" or "")
    beginStage(1)
    if ns.UI and ns.UI.Refresh then ns.UI.Refresh() end
    return true
end

-- ---- 2. Single-Setting A/B/A Cost Test ----

Bench.AB_SETTINGS = {
    {
        key = "shadows",
        label = "Shadows (High vs Low)",
        ops = {
            { name = "graphicsShadowQuality", value = 1, valueType = "number" },
            { name = "shadowMode", value = 1, valueType = "number" },
            { name = "shadowTextureSize", value = 1024, valueType = "number" },
        },
    },
    {
        key = "viewDist",
        label = "View Distance (Cur vs 5000)",
        ops = {
            { name = "farclip", value = 5000, valueType = "number" },
            { name = "horizonClip", value = 5000, valueType = "number" },
        },
    },
    {
        key = "grassDensity",
        label = "Grass Thickness (Cur vs 32)",
        ops = {
            { name = "groundEffectDensity", value = 32, valueType = "number" },
        },
    },
    {
        key = "particles",
        label = "Particles (Cur vs Low)",
        ops = {
            { name = "graphicsParticleDensity", value = 1, valueType = "number" },
            { name = "particleDensity", value = 25, valueType = "number" },
        },
    },
    {
        key = "renderScale",
        label = "Render Scale (Cur vs 85%)",
        ops = {
            { name = "RenderScale", value = 0.85, valueType = "number" },
        },
    },
}

function Bench.StopSettingCostTest(reason, skipRestore)
    local ab = Bench.abBench
    if not ab then return false end
    Bench.abBench = nil
    ab.phase = Bench.PHASE.IDLE
    if benchUpdateFrame then benchUpdateFrame:SetScript("OnUpdate", nil) end
    Engine.ClearArrayInPlace(ab.samples)
    Engine.InvalidateActiveApply()

    -- Stage 3 already restored restoreSnap when reason == "done", so only restore on cancel/abort
    if reason ~= "done" and not skipRestore and ab.restoreSnap and #ab.restoreSnap > 0 then
        local cancelReason = tostring(reason or "stopped")
        Engine.ApplyOperations("Restore A/B Setting", ab.restoreSnap, {
            skipUndo = true, noRollback = true, quiet = true, remember = false,
            critical = true, internal = true, skipExpectedUpdate = true,
            onComplete = function(ok)
                if ok then
                    ns.Print("A/B Setting Test cancelled (%s). Original settings restored.", cancelReason)
                else
                    ns.Print("A/B Setting Test cancelled (%s); restore had a partial mismatch.", cancelReason)
                end
            end,
        })
        if ns.UI and ns.UI.Refresh then ns.UI.Refresh() end
        return false
    end

    if reason ~= "done" then
        if not skipRestore then
            ns.Print("A/B Setting Test cancelled (%s).", tostring(reason or "stopped"))
        end
        if ns.UI and ns.UI.Refresh then ns.UI.Refresh() end
        return false
    end

    local a1, b1, a2 = ab.results[1], ab.results[2], ab.results[3]
    local baseAvg = (a1.avgFps + a2.avgFps) / 2
    local baseP99 = (a1.p99Ms + a2.p99Ms) / 2
    local deltaFps = Round2(b1.avgFps - baseAvg)
    local deltaP99Ms = Round2(baseP99 - b1.p99Ms) -- positive = faster P99
    local noise = math.abs(deltaFps) < 2.0 and math.abs(deltaP99Ms) < 0.4

    local db = Engine.DB()
    db.measuredCosts[ab.spec.key] = {
        label = ab.spec.label,
        deltaFps = deltaFps,
        deltaP99Ms = deltaP99Ms,
        noise = noise,
        zone = GetRealZoneText and GetRealZoneText() or "",
        capturedAt = date and date("%H:%M") or "",
    }
    Engine.LogEvent("ab_cost_done", ab.spec.key, ("dFps=%.1f dP99=%.2fms noise=%s"):format(deltaFps, deltaP99Ms, tostring(noise)))
    if noise then
        ns.Print("A/B Test [%s]: Within run-to-run noise (%+.1f FPS, %+.2f ms P99) — virtually free on your PC.",
            ab.spec.label, deltaFps, deltaP99Ms)
    else
        ns.Print("A/B Test [%s]: Lowering saved |cff6ee78a%+.1f FPS|r (%+.2f ms P99 frame time).",
            ab.spec.label, deltaFps, deltaP99Ms)
    end
    if ns.UI and ns.UI.Refresh then ns.UI.Refresh() end
    return true
end

function Bench.StartSettingCostTest(settingKey)
    if Bench.abBench then
        return Bench.StopSettingCostTest("manual")
    end
    if Bench.compareBench then
        ns.Print("Wait for the Target-FPS Test to finish first.")
        return false
    end
    if Engine.IsBusy() or Engine.InCombat() then
        ns.Print("Cannot run A/B test while busy or in combat.")
        return false
    end

    local spec = nil
    for i = 1, #Bench.AB_SETTINGS do
        if Bench.AB_SETTINGS[i].key == settingKey then
            spec = Bench.AB_SETTINGS[i]
            break
        end
    end
    if not spec then
        ns.Print("Unknown A/B setting key: %s.", tostring(settingKey))
        return false
    end

    -- Verify the candidate would actually lower at least one live CVar (never measure an accidental upgrade)
    local wouldLower = false
    for i = 1, #spec.ops do
        local op = spec.ops[i]
        local cur = tonumber(Engine.GetCVar(op.name))
        local tgt = tonumber(op.value)
        if cur ~= nil and tgt ~= nil and cur > tgt + 1e-4 then
            wouldLower = true
            break
        end
    end
    if not wouldLower then
        ns.Print("A/B Test [%s]: Your current setting is already at or below the test target.", spec.label)
        return false
    end

    if Engine.keepRevert then Engine.ConfirmKeep(true) end
    local affected = Engine.BuildAffectedList(spec.ops)
    local restoreSnap = Engine.CaptureSnapshot(affected)

    local ab = {
        spec = spec,
        stage = 0, -- 1 = Baseline A1, 2 = Candidate B, 3 = Baseline A2
        phase = Bench.PHASE.APPLYING,
        phaseElapsed = 0,
        settleSec = 1.0,
        sampleSec = 5.0,
        samples = {},
        results = {},
        restoreSnap = restoreSnap,
        targetFps = Bench.DetectTargetFps(),
    }
    Bench.abBench = ab

    local function beginABStage(idx)
        if Bench.abBench ~= ab then return end
        if idx > 3 then
            Bench.StopSettingCostTest("done")
            return
        end
        ab.stage = idx
        ab.phase = Bench.PHASE.APPLYING
        ab.phaseElapsed = 0
        Engine.ClearArrayInPlace(ab.samples)

        local onReady = function(ok)
            if Bench.abBench ~= ab then return end
            if not ok then
                Bench.StopSettingCostTest("apply_failed")
                return
            end
            ab.phase = Bench.PHASE.SETTLE
            ab.phaseElapsed = 0
        end

        if idx == 1 then
            onReady(true)
        elseif idx == 2 then
            Engine.ApplyOperations("A/B Candidate: " .. spec.label, spec.ops, {
                skipUndo = true, noRollback = true, quiet = true, remember = false,
                skipExpectedUpdate = true, internal = true, onComplete = onReady,
            })
        else
            Engine.ApplyOperations("A/B Baseline Return", restoreSnap, {
                skipUndo = true, noRollback = true, quiet = true, remember = false,
                skipExpectedUpdate = true, internal = true, onComplete = onReady,
            })
        end
    end

    local uf = EnsureBenchUpdateFrame()
    if uf then
        uf:SetScript("OnUpdate", function(_, dt)
            local active = Bench.abBench
            if not active then return end
            if Engine.InCombat() then
                Bench.StopSettingCostTest("combat")
                return
            end
            if active.phase == Bench.PHASE.APPLYING then return end

            active.phaseElapsed = active.phaseElapsed + dt
            if active.phase == Bench.PHASE.SETTLE then
                if active.phaseElapsed >= active.settleSec then
                    active.phase = Bench.PHASE.SAMPLE
                    active.phaseElapsed = 0
                    Engine.ClearArrayInPlace(active.samples)
                end
            elseif active.phase == Bench.PHASE.SAMPLE then
                active.samples[#active.samples + 1] = dt * 1000
                if active.phaseElapsed >= active.sampleSec then
                    local avgFps, low1Fps, p99Ms, stutters = ComputeStats(active.samples, active.targetFps)
                    active.results[active.stage] = { avgFps = avgFps, low1Fps = low1Fps, p99Ms = p99Ms, stutters = stutters }
                    beginABStage(active.stage + 1)
                    return
                end
            end
        end)
    end

    ns.Print("Starting A/B/A cost test for %s (~18s)...", spec.label)
    beginABStage(1)
    if ns.UI and ns.UI.Refresh then ns.UI.Refresh() end
    return true
end

-- ---- 3. Opt-in Adaptive Target-FPS Engine (Least-Noticeable-First) ----

local ADAPTIVE_LADDER = {
    {
        label = "Grass Thickness",
        ops = { { name = "groundEffectDensity", value = 48, valueType = "number" } },
    },
    {
        label = "Grass Range",
        ops = { { name = "groundEffectDist", value = 160, valueType = "number" } },
    },
    {
        label = "Prop Draw Distance",
        ops = { { name = "lodObjectFadeScale", value = 100, valueType = "number" } },
    },
    {
        label = "Shadow Quality",
        ops = {
            { name = "graphicsShadowQuality", value = 1, valueType = "number" },
            { name = "shadowMode", value = 1, valueType = "number" },
        },
    },
    {
        label = "View Distance",
        ops = {
            { name = "farclip", value = 5000, valueType = "number" },
            { name = "horizonClip", value = 5000, valueType = "number" },
        },
    },
    {
        label = "Render Scale 85%",
        ops = { { name = "RenderScale", value = 0.85, valueType = "number" } },
    },
}

local adaptiveGen = 0

function Bench.InvalidateAdaptiveSteps()
    adaptiveGen = adaptiveGen + 1
    Engine.ClearArrayInPlace(Bench.adaptiveSavedSteps)
    Bench.adaptiveLevel = 0
    adaptiveLowTicks = 0
    adaptiveHighTicks = 0
end

local function StepWouldLowerLive(step)
    for i = 1, #step.ops do
        local op = step.ops[i]
        local cur = tonumber(Engine.GetCVar(op.name))
        local tgt = tonumber(op.value)
        if cur ~= nil and tgt ~= nil and cur > tgt + 1e-4 then
            return true
        end
    end
    return false
end

-- Dense stack of saved adaptive steps: each entry is { stepIdx = n, label = str, snap = ops }.
-- Always dense (1..#stack) so #Bench.adaptiveSavedSteps and ClearArrayInPlace are always exact.
function Bench.RevertAdaptive(quiet)
    if #Bench.adaptiveSavedSteps == 0 then
        Bench.adaptiveLevel = 0
        return false
    end
    local combined = {}
    for i = #Bench.adaptiveSavedSteps, 1, -1 do
        local entry = Bench.adaptiveSavedSteps[i]
        if entry and entry.snap then
            for j = 1, #entry.snap do
                combined[#combined + 1] = entry.snap[j]
            end
        end
    end
    if #combined == 0 then
        Bench.InvalidateAdaptiveSteps()
        return false
    end
    local gen = adaptiveGen
    return Engine.ApplyOperations("Adaptive FPS: Restore", combined, {
        skipUndo = true,
        noRollback = true,
        quiet = quiet and true or false,
        remember = false,
        critical = true,
        internal = true,
        fromAdaptive = true,
        onComplete = function(ok)
            if ok and gen == adaptiveGen then
                Engine.ClearArrayInPlace(Bench.adaptiveSavedSteps)
                Bench.adaptiveLevel = 0
                adaptiveLowTicks = 0
                adaptiveHighTicks = 0
            end
        end,
    })
end

local function OnAdaptiveTick()
    local db = Engine.DB()
    if not db.adaptive or not db.adaptive.enabled then
        Bench.SyncAdaptiveState()
        return
    end
    if Engine.InCombat() or Engine.IsBusy() or Engine.HasCriticalPending() or Engine.keepRevert or Bench.IsRunning() then
        adaptiveLowTicks = 0
        adaptiveHighTicks = 0
        return
    end
    if Bench.adaptiveState == Bench.ADAPTIVE_STATE.COOLDOWN then
        adaptiveCooldownTicks = adaptiveCooldownTicks - 1
        if adaptiveCooldownTicks <= 0 then
            Bench.adaptiveState = Bench.ADAPTIVE_STATE.MONITORING
        end
        return
    end

    local fps = GetFramerate and GetFramerate() or 0
    if fps <= 0 then return end
    local target = tonumber(db.adaptive.targetFps) or 60
    local maxFloor = math.max(1, math.min(#ADAPTIVE_LADDER, tonumber(db.adaptive.floorLevel) or 3))

    -- Do not step down when FPS is sitting right on the background FPS cap (window unfocused)
    if Engine.GetCVar("useMaxFPSBk") == "1" then
        local bkCap = tonumber(Engine.GetCVar("maxFPSBk"))
        if bkCap and bkCap < target * 0.90 and math.abs(fps - bkCap) <= 2.5 then
            adaptiveLowTicks = 0
            return
        end
    end

    if fps < target * 0.90 then
        adaptiveLowTicks = adaptiveLowTicks + 1
        adaptiveHighTicks = 0
        if adaptiveLowTicks >= 3 and Bench.adaptiveLevel < maxFloor then
            adaptiveLowTicks = 0
            local nextIdx = nil
            for cand = Bench.adaptiveLevel + 1, maxFloor do
                if StepWouldLowerLive(ADAPTIVE_LADDER[cand]) then
                    nextIdx = cand
                    break
                end
            end
            if not nextIdx then return end
            local step = ADAPTIVE_LADDER[nextIdx]
            local affected = Engine.BuildAffectedList(step.ops)
            local snap = Engine.CaptureSnapshot(affected)
            local gen = adaptiveGen
            Bench.adaptiveState = Bench.ADAPTIVE_STATE.COOLDOWN
            adaptiveCooldownTicks = 3
            Engine.ApplyOperations("Adaptive Step Down: " .. step.label, step.ops, {
                skipUndo = true,
                quiet = true,
                remember = false,
                internal = true,
                fromAdaptive = true,
                onComplete = function(ok)
                    if not ok then return end
                    if gen ~= adaptiveGen or Bench.adaptiveState == Bench.ADAPTIVE_STATE.OFF then
                        Engine.ApplyOperations("Adaptive Cancel Restore", snap, {
                            skipUndo = true, noRollback = true, quiet = true, remember = false,
                            critical = true, internal = true, fromAdaptive = true,
                        })
                        return
                    end
                    Bench.adaptiveLevel = nextIdx
                    Bench.adaptiveSavedSteps[#Bench.adaptiveSavedSteps + 1] = {
                        stepIdx = nextIdx,
                        label = step.label,
                        snap = snap,
                    }
                    ns.Print("Adaptive FPS (%.0f < %d): lowered %s (step %d/%d).", fps, target, step.label, nextIdx, maxFloor)
                end,
            })
        end
    elseif fps > target * 1.08 and #Bench.adaptiveSavedSteps > 0 then
        adaptiveHighTicks = adaptiveHighTicks + 1
        adaptiveLowTicks = 0
        if adaptiveHighTicks >= 6 then
            adaptiveHighTicks = 0
            local topEntry = Bench.adaptiveSavedSteps[#Bench.adaptiveSavedSteps]
            local gen = adaptiveGen
            Bench.adaptiveState = Bench.ADAPTIVE_STATE.COOLDOWN
            adaptiveCooldownTicks = 4
            Engine.ApplyOperations("Adaptive Step Up: " .. topEntry.label, topEntry.snap, {
                skipUndo = true,
                noRollback = true,
                quiet = true,
                remember = false,
                internal = true,
                fromAdaptive = true,
                onComplete = function(ok)
                    if ok and gen == adaptiveGen and Bench.adaptiveSavedSteps[#Bench.adaptiveSavedSteps] == topEntry then
                        table.remove(Bench.adaptiveSavedSteps)
                        local prev = Bench.adaptiveSavedSteps[#Bench.adaptiveSavedSteps]
                        Bench.adaptiveLevel = prev and prev.stepIdx or 0
                        ns.Print("Adaptive FPS (%.0f > %d): restored %s (step %d/%d).", fps, target, topEntry.label, Bench.adaptiveLevel, maxFloor)
                    end
                end,
            })
        end
    else
        adaptiveLowTicks = 0
        adaptiveHighTicks = 0
    end
end

function Bench.SyncAdaptiveState()
    local db = Engine.DB()
    local wantOn = db.adaptive and db.adaptive.enabled == true
    if wantOn then
        if Bench.adaptiveState == Bench.ADAPTIVE_STATE.OFF then
            Bench.adaptiveState = Bench.ADAPTIVE_STATE.MONITORING
            adaptiveLowTicks = 0
            adaptiveHighTicks = 0
            if not adaptiveTicker and C_Timer and type(C_Timer.NewTicker) == "function" then
                adaptiveTicker = C_Timer.NewTicker(2.0, OnAdaptiveTick)
            end
        end
    else
        Bench.adaptiveState = Bench.ADAPTIVE_STATE.OFF
        adaptiveGen = adaptiveGen + 1
        if adaptiveTicker then
            adaptiveTicker:Cancel()
            adaptiveTicker = nil
        end
        if #Bench.adaptiveSavedSteps > 0 then
            Bench.RevertAdaptive(true)
        end
    end
    if ns.UI and ns.UI.Refresh then ns.UI.Refresh() end
end

-- ---- 4. Expanded Zone / Context & Per-Map Auto-Switch ----

function Bench.GetCurrentMapInfo()
    local mapID = C_Map and C_Map.GetBestMapForUnit and C_Map.GetBestMapForUnit("player") or nil
    local mapName = (GetRealZoneText and GetRealZoneText()) or ""
    if mapID and C_Map and C_Map.GetMapInfo then
        local info = C_Map.GetMapInfo(mapID)
        if info and info.name and info.name ~= "" then
            mapName = info.name
        end
    end
    return mapID, mapName
end

function Bench.GetZoneCategory()
    if GetInstanceInfo then
        local _, instType = GetInstanceInfo()
        if instType == "raid" then return "raid" end
        if instType == "party" or instType == "scenario" then return "dungeon" end
        if instType == "pvp" or instType == "arena" then return "pvp" end
    end
    if IsResting and IsResting() then
        return "city"
    end
    return "world"
end

function Bench.FindMapOverride(mapID)
    if not mapID then return nil, nil end
    local db = Engine.DB()
    local list = db.zoneSwitch.mapOverrides
    for i = 1, #list do
        if list[i].mapID == mapID then
            return list[i], i
        end
    end
    return nil, nil
end

function Bench.SetCurrentMapOverride(targetKey)
    local mapID, mapName = Bench.GetCurrentMapInfo()
    if not mapID then
        ns.Print("Could not detect current map ID.")
        return false
    end
    local db = Engine.DB()
    local existing = Bench.FindMapOverride(mapID)
    if existing then
        existing.target = targetKey
        existing.mapName = mapName
    else
        db.zoneSwitch.mapOverrides[#db.zoneSwitch.mapOverrides + 1] = {
            mapID = mapID,
            mapName = mapName,
            target = targetKey,
        }
    end
    ns.Print("Pinned map \"%s\" (ID %d) -> %s.", mapName, mapID, Presets.GetTargetLabel(targetKey))
    if db.zoneSwitch.enabled then Bench.CheckZoneSwitch(true) end
    if ns.UI and ns.UI.Refresh then ns.UI.Refresh() end
    return true
end

function Bench.ClearCurrentMapOverride()
    local mapID, mapName = Bench.GetCurrentMapInfo()
    if not mapID then return false end
    local _, idx = Bench.FindMapOverride(mapID)
    if not idx then return false end
    table.remove(Engine.DB().zoneSwitch.mapOverrides, idx)
    ns.Print("Removed map override for \"%s\".", mapName)
    if Engine.DB().zoneSwitch.enabled then Bench.CheckZoneSwitch(true) end
    if ns.UI and ns.UI.Refresh then ns.UI.Refresh() end
    return true
end

function Bench.CheckZoneSwitch(force)
    local db = Engine.DB()
    if not db.zoneSwitch or not db.zoneSwitch.enabled then
        Engine.CancelPendingZone()
        return false
    end
    if Engine.IsBusy() or Bench.IsRunning() then
        Engine.zoneRecheckNeeded = true
        return false
    end

    local mapID, mapName = Bench.GetCurrentMapInfo()
    local cat = Bench.GetZoneCategory()
    local mapRule = Bench.FindMapOverride(mapID)
    local zoneKey = mapRule and ("map:" .. tostring(mapID)) or ("cat:" .. cat)
    local targetKey = mapRule and mapRule.target or db.zoneSwitch[cat]

    if not force and zoneKey == lastZoneKey then
        -- Returning to the original zone in combat clears any obsolete intervening queued zone switch
        Engine.CancelPendingZone()
        return false
    end
    if not targetKey then return false end

    if db.activeTierKey == targetKey then
        Engine.CancelPendingZone()
        lastZoneKey = zoneKey
        return false
    end

    local label = mapRule and ("Map: " .. mapName) or cat
    ns.Print("Zone Auto-Switch (%s) -> %s.", label, Presets.GetTargetLabel(targetKey))
    return Presets.ApplyTarget(targetKey, {
        skipUndo = true,
        remember = false,
        quiet = true,
        offerKeepRevert = false,
        queueKind = "zone",
        onComplete = function(ok)
            if ok then
                lastZoneKey = zoneKey
            end
        end,
    })
end

-- ---- Combat & Uninstall Hooks ----

function Bench.OnCombatEnter()
    if Bench.compareBench then Bench.StopCompareBench("combat") end
    if Bench.abBench then Bench.StopSettingCostTest("combat") end
end

function Bench.OnCombatLeave()
    -- Adaptive monitoring resumes automatically on next tick
end

function Bench.StopAllForUninstall()
    if Bench.compareBench then Bench.StopCompareBench("uninstall", true) end
    if Bench.abBench then Bench.StopSettingCostTest("uninstall", true) end
    if Bench.manualBench then Bench.StopBench("uninstall") end
    if adaptiveTicker then
        adaptiveTicker:Cancel()
        adaptiveTicker = nil
    end
    Bench.adaptiveState = Bench.ADAPTIVE_STATE.OFF
    Bench.adaptiveLevel = 0
    Engine.ClearArrayInPlace(Bench.adaptiveSavedSteps)
    lastZoneKey = nil
end
