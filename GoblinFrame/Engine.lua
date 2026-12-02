local _, ns = ...

--[[============================================================================
  GoblinFrame v0.1.0 — Engine.lua
  ----------------------------------------------------------------------------
  Purpose:
    Core transaction engine responsible for safely writing, verifying,
    rolling back, and protecting graphics CVars on WoW Forever (16001).

  Contributor Architecture & Invariants:
    1. EXPLICIT STATE MACHINE (Engine.STATE):
         IDLE -> APPLYING -> VERIFYING -> IDLE
                          \-> ROLLING_BACK -> IDLE
       Never bypass SetState() / FinishOperation(). Every exit path of
       ApplyOperations() MUST invoke opts.onComplete(ok, status) so callers
       (like Bench.lua's staged sampler) can never hang waiting for completion.
    2. DUAL PRIORITIZED COMBAT QUEUES:
       - Engine.criticalQueue (FIFO array): Non-cancellable recovery work
         (combat-deferred Verify, Rollback, Pre-Test Restore, Keep-Revert,
         Adaptive Restore, Uninstall). Never overwritten by user/zone actions.
       - Engine.userPending (single slot): Cancellable user/zone actions.
         Background zone switches never overwrite an explicit user action.
       - Engine.protectPending / Engine.zoneRecheckNeeded: Low-priority flags
         drained automatically in DrainPending() once IDLE & out of combat.
    3. IMMUTABLE FIRST-RUN BACKUP vs. EDITABLE "MY SETTINGS":
       - db.firstRunBaseline is captured once on first write/login and NEVER
         overwritten by "Save My Settings"; /gf uninstall always restores it.
       - db.baseline is the user's editable "1 - My Settings" tier.
    4. STRICT IMPORT ALLOWLIST & ZERO TAINT:
       - GF3/PF3 imports are validated case-insensitively against
         ALL_BASELINE_CVARS and DO_NOT_WRITE_LOWER with schema clamping.
       - External drift attribution uses hooksecurefunc(C_CVar, "SetCVar")
         with an internalWriteDepth guard (zero taint, zero self-trigger).
    5. DETERMINISM: Zero pairs() usage anywhere in this file.
============================================================================]]

local Engine = {}
ns.Engine = Engine

Engine.PRINT_PREFIX = "|cff6ee78aGoblinFrame|r: "
Engine.MAX_UNDO = 20
Engine.MAX_PROFILES = 5
Engine.MAX_EVENTS = 100
Engine.MAX_DRIFT_LOG = 30
Engine.MAX_BENCHMARKS = 30
Engine.MAX_COMPARE_HISTORY = 10
Engine.FRAME_BUDGET_MS = 13.5

Engine.STATE = {
    IDLE         = "IDLE",
    APPLYING     = "APPLYING",
    VERIFYING    = "VERIFYING",
    ROLLING_BACK = "ROLLING_BACK",
}

Engine.state = Engine.STATE.IDLE
Engine.criticalQueue = {}          -- FIFO array of non-cancellable critical recoveries ({ label, fn, quiet })
Engine.userPending = nil           -- Cancellable combat-deferred user/zone action ({ label, kind, fn })
Engine.protectPending = false      -- Low-priority flag: run Protect check once IDLE & out of combat
Engine.zoneRecheckNeeded = false   -- Deferred zone check when a zone event fired while busy/benchmarking
Engine.activeExpectedProfile = nil
Engine.expectedByName = nil
Engine.keepRevert = nil
Engine.lastExternalCaller = {}

local internalWriteDepth = 0
local driftCheckScheduled = false
local applyGen = 0

function Engine.InvalidateActiveApply()
    applyGen = applyGen + 1
end

-- Case-insensitive lookup tables built once at load time (zero pairs())
local BASELINE_BY_LOWER = {}
for i = 1, #ns.ALL_BASELINE_CVARS do
    local cname = ns.ALL_BASELINE_CVARS[i]
    BASELINE_BY_LOWER[cname:lower()] = cname
end

local DO_NOT_WRITE_LOWER = {}
for i = 1, #ns.SCHEMA do
    local entry = ns.SCHEMA[i]
    if ns.DO_NOT_WRITE[entry.name] or entry.tier == "diagnostic" or entry.restart ~= "none" then
        DO_NOT_WRITE_LOWER[entry.name:lower()] = true
    end
end
-- Explicit extra safety guards (case-insensitive)
local EXTRA_BLOCKED = { "gxapi", "gxadapter", "gxmaxframelatency", "physicslevel", "shadowrt", "gxmtdecals", "lodobjectsizescale", "gxallowcachelessshadermode" }
for i = 1, #EXTRA_BLOCKED do
    DO_NOT_WRITE_LOWER[EXTRA_BLOCKED[i]] = true
end

local function IsBlockedCVar(name)
    if type(name) ~= "string" then return true end
    return ns.DO_NOT_WRITE[name] == true or DO_NOT_WRITE_LOWER[name:lower()] == true
end

local function Print(fmt, ...)
    local text = select("#", ...) > 0 and fmt:format(...) or tostring(fmt)
    if DEFAULT_CHAT_FRAME then
        DEFAULT_CHAT_FRAME:AddMessage(Engine.PRINT_PREFIX .. text)
    else
        print(Engine.PRINT_PREFIX .. text)
    end
end
ns.Print = Print

local function AfterDelay(sec, fn)
    if C_Timer and type(C_Timer.After) == "function" then
        C_Timer.After(sec, fn)
    else
        fn()
    end
end
Engine.AfterDelay = AfterDelay

local function ScheduleNextFrame(fn)
    AfterDelay(0, fn)
end
Engine.ScheduleNextFrame = ScheduleNextFrame

local function ClearArrayInPlace(arr)
    for i = #arr, 1, -1 do
        arr[i] = nil
    end
end
Engine.ClearArrayInPlace = ClearArrayInPlace

local function CloneSnapshot(snap)
    local copy = {}
    for i = 1, #snap do
        local s = snap[i]
        copy[i] = { name = s.name, value = s.value, valueType = s.valueType }
    end
    return copy
end

-- ---- SavedVariables ----

local function DB()
    GoblinFrameDB = type(GoblinFrameDB) == "table" and GoblinFrameDB or {}
    local db = GoblinFrameDB
    db.undoStack = type(db.undoStack) == "table" and db.undoStack or {}
    db.redoStack = type(db.redoStack) == "table" and db.redoStack or {}
    db.lastLog = type(db.lastLog) == "table" and db.lastLog or {}
    db.eventLog = type(db.eventLog) == "table" and db.eventLog or {}
    db.driftLog = type(db.driftLog) == "table" and db.driftLog or {}
    db.benchmarks = type(db.benchmarks) == "table" and db.benchmarks or {}
    db.compareHistory = type(db.compareHistory) == "table" and db.compareHistory or {}
    db.profiles = type(db.profiles) == "table" and db.profiles or {}
    db.measuredCosts = type(db.measuredCosts) == "table" and db.measuredCosts or {}
    db.protectIgnore = type(db.protectIgnore) == "table" and db.protectIgnore or {}
    if db.rememberOnLogin == nil then db.rememberOnLogin = true end
    -- Protect Settings is opt-in (OFF by default) so new users can freely edit Blizzard's Options menu
    if db.protectSettings == nil then db.protectSettings = false end
    if db.keepRevertEnabled == nil then db.keepRevertEnabled = false end
    if db.mirrorRaidCVars == nil then db.mirrorRaidCVars = true end
    if type(db.zoneSwitch) ~= "table" then
        db.zoneSwitch = {
            enabled = false,
            world = "ultra_natural",
            city = "max_ingame",
            dungeon = "max_ingame",
            raid = "balanced",
            pvp = "balanced",
            mapOverrides = {},
        }
    else
        if db.zoneSwitch.dungeon == nil then db.zoneSwitch.dungeon = db.zoneSwitch.instance or "max_ingame" end
        if db.zoneSwitch.raid == nil then db.zoneSwitch.raid = db.zoneSwitch.instance or "balanced" end
        if db.zoneSwitch.pvp == nil then db.zoneSwitch.pvp = db.zoneSwitch.instance or "balanced" end
        if type(db.zoneSwitch.mapOverrides) ~= "table" then db.zoneSwitch.mapOverrides = {} end
    end
    if type(db.adaptive) ~= "table" then
        db.adaptive = {
            enabled = false,
            targetFps = 60,
            floorLevel = 3,
        }
    end
    if type(db.fpsPill) ~= "table" then
        db.fpsPill = { enabled = false, expanded = false }
    end
    return db
end
Engine.DB = DB

function Engine.LogEvent(kind, label, detail)
    local db = DB()
    db.eventLog[#db.eventLog + 1] = {
        at = date and date("%Y-%m-%d %H:%M:%S") or "",
        kind = kind,
        label = label,
        zone = GetRealZoneText and GetRealZoneText() or "",
        combat = InCombatLockdown and InCombatLockdown() == true or false,
        detail = detail,
    }
    while #db.eventLog > Engine.MAX_EVENTS do
        table.remove(db.eventLog, 1)
    end
end

-- ---- Safe CVar API wrappers ----

function Engine.GetCVar(name)
    local api = C_CVar and C_CVar.GetCVar or GetCVar
    if type(api) ~= "function" then return nil end
    local ok, value = pcall(api, name)
    if ok and type(value) == "string" then return value end
    return nil
end

function Engine.GetCVarDefault(name)
    local api = C_CVar and C_CVar.GetCVarDefault or GetCVarDefault
    if type(api) ~= "function" then return nil end
    local ok, value = pcall(api, name)
    if ok and type(value) == "string" then return value end
    return nil
end

function Engine.GetCVarInfo(name)
    if C_CVar and type(C_CVar.GetCVarInfo) == "function" then
        local ok, value, defaultValue, isStoredServerAccount, isStoredServerCharacter, isLockedFromUser, isSecure, isReadOnly = pcall(C_CVar.GetCVarInfo, name)
        if ok and value ~= nil then
            return {
                value = value,
                default = defaultValue,
                serverAccount = isStoredServerAccount,
                serverCharacter = isStoredServerCharacter,
                locked = isLockedFromUser,
                secure = isSecure,
                readOnly = isReadOnly,
            }
        end
    end
    local value = Engine.GetCVar(name)
    if value == nil then return nil end
    return {
        value = value,
        default = Engine.GetCVarDefault(name),
        locked = false,
        secure = false,
        readOnly = false,
    }
end

function Engine.SetCVar(name, value)
    local api = C_CVar and C_CVar.SetCVar or SetCVar
    if type(api) ~= "function" then return false end
    internalWriteDepth = internalWriteDepth + 1
    local ok, result = pcall(api, name, tostring(value))
    internalWriteDepth = internalWriteDepth - 1
    return ok and result ~= false
end

function Engine.ValuesEqual(actual, target, valueType)
    if actual == nil or target == nil then return false end
    local sActual = tostring(actual)
    local sTarget = tostring(target)
    if valueType == "string" then
        return sActual == sTarget
    end
    local nActual = tonumber(sActual)
    local nTarget = tonumber(sTarget)
    if nActual ~= nil and nTarget ~= nil then
        return math.abs(nActual - nTarget) < 1e-4
    end
    return sActual == sTarget
end

function Engine.Put(name, value, valueType)
    if IsBlockedCVar(name) then
        return Engine.GetCVar(name), "blocked"
    end
    local before = Engine.GetCVar(name)
    if before == nil then
        return nil, "unknown"
    end
    local schema = ns.SCHEMA_BY_NAME[name]
    local vt = valueType or (schema and schema.valueType) or "number"
    local ok = Engine.SetCVar(name, value)
    local after = Engine.GetCVar(name)
    if not ok then
        return after, "rejected"
    end
    if Engine.ValuesEqual(after, value, vt) then
        return after, "kept"
    end
    return after, "mismatch"
end

-- ---- Stage Classification & Dependency Expansion ----

local function GetStage(name)
    if name == "graphicsQuality" or name == "RAIDgraphicsQuality" then
        return 1
    end
    local schema = ns.SCHEMA_BY_NAME[name]
    if schema then
        if schema.tier == "master" then return 1 end
        if schema.tier == "panel" then return 2 end
        return 3
    end
    if name:match("^graphics") or name:match("^raidGraphics") or name == "RAIDsettingsEnabled" then
        return 2
    end
    return 3
end
Engine.GetStage = GetStage

function Engine.SortOperations(ops)
    local lastIndex = {}
    for i = 1, #ops do
        lastIndex[ops[i].name] = i
    end
    local s1, s2, s3 = {}, {}, {}
    for i = 1, #ops do
        local op = ops[i]
        if lastIndex[op.name] == i then
            local st = GetStage(op.name)
            if st == 1 then s1[#s1 + 1] = op
            elseif st == 2 then s2[#s2 + 1] = op
            else s3[#s3 + 1] = op end
        end
    end
    local out = {}
    for i = 1, #s1 do out[#out + 1] = s1[i] end
    for i = 1, #s2 do out[#out + 1] = s2[i] end
    for i = 1, #s3 do out[#out + 1] = s3[i] end
    return out
end

function Engine.BuildAffectedList(ops)
    local seen = {}
    local list = {}
    local function add(name)
        if name and not seen[name] and not IsBlockedCVar(name) then
            seen[name] = true
            list[#list + 1] = name
        end
    end

    local touchesWorldMaster = false
    local touchesRaidMaster = false
    local touchesAnyRaid = false

    for i = 1, #ops do
        local n = ops[i].name
        if n == "graphicsQuality" then touchesWorldMaster = true end
        if n == "RAIDgraphicsQuality" then touchesRaidMaster = true end
        if n:match("^RAID") or n:match("^raidGraphics") then touchesAnyRaid = true end
    end

    if touchesWorldMaster then add("graphicsQuality") end
    if touchesRaidMaster then add("RAIDgraphicsQuality") end
    for i = 1, #ops do
        if GetStage(ops[i].name) == 1 then add(ops[i].name) end
    end

    if touchesAnyRaid then add("RAIDsettingsEnabled") end
    if touchesWorldMaster then
        for _, p in ipairs(ns.PANEL_LEVEL_ORDER) do add(p.world) end
        for _, p in ipairs(ns.PANEL_DROPDOWN_ORDER) do add(p.world) end
    end
    if touchesRaidMaster then
        for _, p in ipairs(ns.PANEL_LEVEL_ORDER) do add(p.raid) end
        for _, p in ipairs(ns.PANEL_DROPDOWN_ORDER) do add(p.raid) end
    end
    for i = 1, #ops do
        if GetStage(ops[i].name) == 2 then add(ops[i].name) end
    end

    if touchesWorldMaster then
        for _, raw in ipairs(ns.ROW_CVARS) do add(raw) end
    end
    if touchesRaidMaster then
        for _, raw in ipairs(ns.ROW_CVARS) do add("RAID" .. raw) end
    end
    for i = 1, #ops do
        local worldName = ops[i].name
        local isRaidPanel = worldName:match("^raidGraphics") ~= nil
        local lookupKey = isRaidPanel and ("graphics" .. worldName:sub(13)) or worldName
        local indirect = ns.PANEL_INDIRECT_RAW[lookupKey]
        if indirect then
            for _, raw in ipairs(indirect) do
                add(isRaidPanel and ("RAID" .. raw) or raw)
            end
        end
    end
    for i = 1, #ops do
        if GetStage(ops[i].name) == 3 then add(ops[i].name) end
    end

    return list
end

function Engine.CaptureSnapshot(cvarNames)
    local snap = {}
    for i = 1, #cvarNames do
        local name = cvarNames[i]
        local v = Engine.GetCVar(name)
        if v ~= nil then
            local schema = ns.SCHEMA_BY_NAME[name]
            snap[#snap + 1] = {
                name = name,
                value = v,
                valueType = schema and schema.valueType or "number",
            }
        end
    end
    return snap
end

function Engine.SetExpectedProfile(snap)
    Engine.activeExpectedProfile = snap
    if not snap then
        Engine.expectedByName = nil
        return
    end
    local byName = {}
    for i = 1, #snap do
        byName[snap[i].name] = snap[i]
    end
    Engine.expectedByName = byName
end

-- ---- Immutable First-Run Baseline vs. Editable My Settings ----

function Engine.EnsureAutoBaseline()
    local db = DB()
    local captured = false
    if not db.firstRunBaseline or #db.firstRunBaseline == 0 then
        if db.baseline and #db.baseline > 0 then
            db.firstRunBaseline = CloneSnapshot(db.baseline)
            db.firstRunSavedAt = db.baselineSavedAt or (date and date("%Y-%m-%d %H:%M") or "")
        else
            db.firstRunBaseline = Engine.CaptureSnapshot(ns.ALL_BASELINE_CVARS)
            db.firstRunSavedAt = date and date("%Y-%m-%d %H:%M") or ""
            captured = true
        end
    end
    if not db.baseline or #db.baseline == 0 then
        db.baseline = CloneSnapshot(db.firstRunBaseline)
        db.baselineSavedAt = db.firstRunSavedAt or (date and date("%Y-%m-%d %H:%M") or "")
        captured = true
    end
    return captured
end

function Engine.SaveBaseline(quiet)
    if ns.Bench and ns.Bench.IsRunning() then
        Print("Cannot save My Settings while a benchmark is running.")
        return 0
    end
    Engine.EnsureAutoBaseline()
    local db = DB()
    db.baseline = Engine.CaptureSnapshot(ns.ALL_BASELINE_CVARS)
    db.baselineSavedAt = date and date("%Y-%m-%d %H:%M") or ""
    db.activeTierKey = "my_settings"
    if not quiet then
        Print("Saved current settings to My Settings (%d CVars). Original first-run backup remains protected for /gf uninstall.", #db.baseline)
    end
    if ns.UI and ns.UI.Refresh then ns.UI.Refresh() end
    return #db.baseline
end

-- ---- State Transitions, FIFO Critical Queue & Draining ----

local function InCombat()
    return InCombatLockdown and InCombatLockdown() == true
end
Engine.InCombat = InCombat

function Engine.IsBusy()
    return Engine.state ~= Engine.STATE.IDLE
end

function Engine.HasCriticalPending()
    return #Engine.criticalQueue > 0
end

function Engine.HasCancelablePending()
    return Engine.userPending ~= nil
end

local function SetState(newState)
    Engine.state = newState
end

local function DrainPending()
    if Engine.state ~= Engine.STATE.IDLE or InCombat() then return false end
    if #Engine.criticalQueue > 0 then
        local c = table.remove(Engine.criticalQueue, 1)
        if not c.quiet then
            Print("Running pending recovery: \"%s\".", c.label)
        end
        c.fn()
        return true
    end
    if Engine.userPending then
        local u = Engine.userPending
        Engine.userPending = nil
        Print("Combat ended: running queued \"%s\".", u.label)
        u.fn()
        return true
    end
    if Engine.zoneRecheckNeeded and ns.Bench and not ns.Bench.IsRunning() then
        Engine.zoneRecheckNeeded = false
        ns.Bench.CheckZoneSwitch(false)
        return true
    end
    if Engine.protectPending then
        Engine.protectPending = false
        if DB().protectSettings ~= false then
            Engine.CheckProtectSettings("Deferred")
        end
        return true
    end
    return false
end
Engine.DrainPending = DrainPending

local function FinishOperation(onComplete, ok, status)
    SetState(Engine.STATE.IDLE)
    if onComplete then pcall(onComplete, ok, status) end
    if ns.UI and ns.UI.Refresh then ns.UI.Refresh() end
    if #Engine.criticalQueue > 0 or ((Engine.userPending or Engine.zoneRecheckNeeded or Engine.protectPending) and not InCombat()) then
        ScheduleNextFrame(DrainPending)
    end
end

function Engine.CancelQueued(quiet)
    if not Engine.userPending then return false end
    local label = Engine.userPending.label
    Engine.userPending = nil
    if not quiet then
        Print("Cancelled queued action: %s.", label)
    end
    if ns.UI and ns.UI.Refresh then ns.UI.Refresh() end
    return true
end

function Engine.CancelPendingZone()
    if Engine.userPending and Engine.userPending.kind == "zone" then
        Engine.userPending = nil
        if ns.UI and ns.UI.Refresh then ns.UI.Refresh() end
        return true
    end
    return false
end

function Engine.QueueCritical(label, fn, quiet)
    Engine.criticalQueue[#Engine.criticalQueue + 1] = {
        label = label,
        fn = fn,
        quiet = quiet and true or false,
    }
    if Engine.state == Engine.STATE.IDLE and not InCombat() then
        ScheduleNextFrame(DrainPending)
    end
end

function Engine.RunOrQueue(label, fn, opts)
    opts = opts or {}
    if ns.Bench and ns.Bench.IsRunning() and not opts.internal then
        if not opts.quiet then
            Print("A benchmark is running; wait for it to finish or click Stop.")
        end
        if opts.onComplete then pcall(opts.onComplete, false, "bench_locked") end
        return false, "bench_locked"
    end
    if Engine.IsBusy() then
        if opts.critical then
            Engine.QueueCritical(label, fn, opts.quiet)
            return true, "queued_critical"
        end
        if not opts.quiet then
            Print("Busy finishing previous apply/verification; try again in a moment.")
        end
        if opts.onComplete then pcall(opts.onComplete, false, "busy") end
        return false, "busy"
    end
    if InCombat() then
        if opts.critical then
            Engine.QueueCritical(label, fn, opts.quiet)
            if not opts.quiet then
                Print("In combat: queued critical \"%s\" for when combat ends.", label)
            end
            if ns.UI and ns.UI.Refresh then ns.UI.Refresh() end
            return true, "queued_critical"
        end
        -- Never let a background zone switch overwrite an explicit user-queued action
        local newKind = opts.queueKind or "user"
        if Engine.userPending and Engine.userPending.kind == "user" and newKind ~= "user" then
            return false, "user_queued_priority"
        end
        Engine.userPending = { label = label, kind = newKind, fn = fn }
        if not opts.quiet then
            Print("In combat: queued \"%s\" for when combat ends.", label)
        end
        if ns.UI and ns.UI.Refresh then ns.UI.Refresh() end
        return true, "queued"
    end
    return fn()
end

-- ---- Keep-or-Revert Safety Countdown (Defers savedProfile until Confirmed) ----

function Engine.ConfirmKeep(quiet)
    local kr = Engine.keepRevert
    if not kr then return false end
    if kr.ticker then kr.ticker:Cancel() end
    Engine.keepRevert = nil
    local db = DB()
    if kr.pendingSavedProfile and db.rememberOnLogin ~= false then
        db.savedProfile = kr.pendingSavedProfile
    end
    if not quiet then
        Print("Kept \"%s\".", kr.label)
    end
    if ns.UI and ns.UI.Refresh then ns.UI.Refresh() end
    return true
end

function Engine.TriggerKeepRevert(reason)
    local kr = Engine.keepRevert
    if not kr then return false end
    if kr.ticker then kr.ticker:Cancel() end
    Engine.keepRevert = nil
    -- Remove the reverted preset's Undo entry if it is still on top of the stack
    local db = DB()
    if kr.undoEntry and db.undoStack[#db.undoStack] == kr.undoEntry then
        table.remove(db.undoStack)
    end
    Print("Reverting \"%s\" (%s)...", kr.label, reason or "cancelled")
    return Engine.ApplyOperations("Revert: " .. kr.label, kr.snapshot, {
        skipUndo = true,
        noRollback = true,
        critical = true,
        internal = true,
        remember = false,
        tierKey = kr.prevTierKey,
        clearTierKey = (kr.prevTierKey == nil),
    })
end

function Engine.StartKeepOrRevert(label, snapshot, prevTierKey, seconds, pendingSavedProfile, undoEntry)
    if Engine.keepRevert then
        Engine.ConfirmKeep(true)
    end
    local secs = tonumber(seconds) or 20
    local kr = {
        label = label,
        snapshot = snapshot,
        prevTierKey = prevTierKey,
        pendingSavedProfile = pendingSavedProfile,
        undoEntry = undoEntry,
        remaining = secs,
        ticker = nil,
    }
    Engine.keepRevert = kr
    if C_Timer and type(C_Timer.NewTicker) == "function" then
        kr.ticker = C_Timer.NewTicker(1, function()
            if Engine.keepRevert ~= kr then return end
            kr.remaining = kr.remaining - 1
            if kr.remaining <= 0 then
                Engine.TriggerKeepRevert("timed out")
                return
            end
            if ns.UI and ns.UI.UpdateKeepRevertBanner then ns.UI.UpdateKeepRevertBanner() end
        end)
    end
    return true
end

-- ---- Rollback & Ordered Apply ----

local function PushUndo(label, snapshot, prevTierKey, keepRedo)
    local db = DB()
    local entry = {
        label = label,
        savedAt = date and date("%H:%M") or "",
        snapshot = snapshot,
        prevTierKey = prevTierKey,
    }
    db.undoStack[#db.undoStack + 1] = entry
    while #db.undoStack > Engine.MAX_UNDO do
        table.remove(db.undoStack, 1)
    end
    if not keepRedo then
        ClearArrayInPlace(db.redoStack)
    end
    return entry
end

local function PushRedo(label, snapshot, prevTierKey)
    local db = DB()
    db.redoStack[#db.redoStack + 1] = {
        label = label,
        savedAt = date and date("%H:%M") or "",
        snapshot = snapshot,
        prevTierKey = prevTierKey,
    }
    while #db.redoStack > Engine.MAX_UNDO do
        table.remove(db.redoStack, 1)
    end
end

local function ExecuteRollback(label, snapshot, reason, prevTierKey, onComplete)
    local callback = onComplete
    local function doRollback()
        SetState(Engine.STATE.ROLLING_BACK)
        local failed = {}
        local ordered = Engine.SortOperations(snapshot)
        for i = 1, #ordered do
            local op = ordered[i]
            local after, status = Engine.Put(op.name, op.value, op.valueType)
            if status ~= "kept" and status ~= "unknown" then
                failed[#failed + 1] = ("%s=%s (got %s)"):format(op.name, tostring(op.value), tostring(after))
            end
        end
        if #failed > 0 then
            PushUndo("Incomplete rollback: " .. label, snapshot, prevTierKey, true)
            Engine.LogEvent("rollback_incomplete", label, table.concat(failed, "; "))
            Print("Rollback for \"%s\" incomplete (%d mismatches); snapshot retained on Undo stack.", label, #failed)
        else
            Engine.LogEvent("rollback", label, reason)
            Print("Rolled back \"%s\" (%s).", label, reason)
        end
        local cb = callback
        callback = nil
        FinishOperation(cb, false, "rolled_back")
        return #failed == 0
    end

    if InCombat() then
        SetState(Engine.STATE.IDLE)
        local cb = callback
        callback = nil -- Ensure onComplete is only invoked once (not again after combat ends)
        Engine.QueueCritical("Rollback: " .. label, doRollback, false)
        Print("Combat started before rollback of \"%s\"; queued rollback for combat end.", label)
        if cb then pcall(cb, false, "rollback_queued") end
        if ns.UI and ns.UI.Refresh then ns.UI.Refresh() end
        return false
    end
    return doRollback()
end

function Engine.ApplyOperations(label, rawOps, opts)
    opts = opts or {}
    return Engine.RunOrQueue(label, function()
        -- Auto-confirm any active Keep-or-Revert when a subsequent user edit begins
        if Engine.keepRevert and not opts.internal then
            Engine.ConfirmKeep(true)
        end

        if not opts.skipBaselineCapture then
            Engine.EnsureAutoBaseline()
        end

        local ordered = Engine.SortOperations(rawOps)
        for i = 1, #ordered do
            local op = ordered[i]
            if IsBlockedCVar(op.name) then
                Print("Blocked write to protected/read-only CVar: %s.", tostring(op.name))
                if opts.onComplete then pcall(opts.onComplete, false, "blocked") end
                return false, "blocked"
            end
            local schema = ns.SCHEMA_BY_NAME[op.name]
            if schema and schema.restart ~= "none" then
                Print("Blocked write to restart-required CVar: %s.", op.name)
                if opts.onComplete then pcall(opts.onComplete, false, "restart_readonly") end
                return false, "restart_readonly"
            end
        end

        SetState(Engine.STATE.APPLYING)
        local db = DB()
        local prevTierKey = db.activeTierKey

        -- Skip rollback snapshot allocation when rollback, Undo, and Keep-or-Revert are all disabled
        local needSnapshot = (not opts.noRollback) or (not opts.skipUndo) or (opts.offerKeepRevert and db.keepRevertEnabled)
        local snapshot = nil
        if needSnapshot then
            local affected = Engine.BuildAffectedList(ordered)
            snapshot = Engine.CaptureSnapshot(affected)
        end

        local immediateMatched = {}
        local immediateFailed = {}
        local appliedCount = 0

        for i = 1, #ordered do
            local op = ordered[i]
            local after, status = Engine.Put(op.name, op.value, op.valueType)
            if status == "kept" then
                appliedCount = appliedCount + 1
                immediateMatched[op.name] = true
            elseif status == "unknown" or op.optional then
                -- Skip unknown or hardware-optional CVars cleanly
            else
                immediateFailed[#immediateFailed + 1] = {
                    name = op.name,
                    want = op.value,
                    got = after,
                    status = status,
                }
            end
        end

        if #immediateFailed > 0 then
            local f = immediateFailed[1]
            local reason = ("%s rejected/mismatched: wanted %s, got %s"):format(f.name, tostring(f.want), tostring(f.got))
            if opts.noRollback or not snapshot then
                Engine.LogEvent("apply_mismatch", label, reason)
                if not opts.quiet then
                    Print("Apply \"%s\" had %d mismatches (%s).", label, #immediateFailed, reason)
                end
                FinishOperation(opts.onComplete, false, "mismatch")
                return false, "mismatch"
            end
            ExecuteRollback(label, snapshot, reason, prevTierKey, opts.onComplete)
            return false, "rolled_back"
        end

        -- Reject zero-write no-op (e.g. import containing only unknown CVars)
        if appliedCount == 0 then
            Engine.LogEvent("apply_noop", label, "0 writable CVars applied")
            if not opts.quiet then
                Print("Apply \"%s\" made no changes (0 recognized CVars).", label)
            end
            FinishOperation(opts.onComplete, false, "noop")
            return false, "noop"
        end

        SetState(Engine.STATE.VERIFYING)
        applyGen = applyGen + 1
        local myGen = applyGen
        local function verifyNextFrame(isRetry)
            local function runVerify()
                -- Abort cleanly if this apply was invalidated (e.g. benchmark cancelled by combat)
                if myGen ~= applyGen then
                    if Engine.state == Engine.STATE.VERIFYING then
                        FinishOperation(nil, false, "invalidated")
                    end
                    return
                end
                SetState(Engine.STATE.VERIFYING)
                local lateOverwrites = {}
                local otherMismatches = {}
                for i = 1, #ordered do
                    local op = ordered[i]
                    if immediateMatched[op.name] and not op.optional then
                        local now = Engine.GetCVar(op.name)
                        if not Engine.ValuesEqual(now, op.value, op.valueType) then
                            if GetStage(op.name) >= 2 and not isRetry then
                                lateOverwrites[#lateOverwrites + 1] = op
                            else
                                otherMismatches[#otherMismatches + 1] = { name = op.name, want = op.value, got = now }
                            end
                        end
                    end
                end

                if #lateOverwrites > 0 and not isRetry then
                    local retryFailed = nil
                    for i = 1, #lateOverwrites do
                        local op = lateOverwrites[i]
                        local after, status = Engine.Put(op.name, op.value, op.valueType)
                        if status ~= "kept" then
                            retryFailed = ("retry failed on %s (got %s)"):format(op.name, tostring(after))
                            break
                        end
                    end
                    if retryFailed then
                        if not opts.noRollback and snapshot then
                            ExecuteRollback(label, snapshot, retryFailed, prevTierKey, opts.onComplete)
                            return
                        end
                        Engine.LogEvent("apply_partial", label, retryFailed)
                        if not opts.quiet then
                            Print("Apply \"%s\" incomplete (%s).", label, retryFailed)
                        end
                        FinishOperation(opts.onComplete, false, "mismatch")
                        return
                    end
                    ScheduleNextFrame(function() verifyNextFrame(true) end)
                    return
                end

                if #otherMismatches > 0 then
                    local m = otherMismatches[1]
                    local reason = ("delayed mismatch on %s: wanted %s, got %s"):format(m.name, tostring(m.want), tostring(m.got))
                    if not opts.noRollback and snapshot then
                        ExecuteRollback(label, snapshot, reason, prevTierKey, opts.onComplete)
                        return
                    end
                    Engine.LogEvent("apply_partial", label, reason)
                    if not opts.quiet then
                        Print("Apply \"%s\" incomplete (%s).", label, reason)
                    end
                    FinishOperation(opts.onComplete, false, "mismatch")
                    return
                end

                -- Success!
                local undoEntry = nil
                if not opts.skipUndo and snapshot then
                    undoEntry = PushUndo(label, snapshot, prevTierKey, opts.keepRedo)
                end
                local curDb = DB()
                curDb.lastLog = {
                    label = label,
                    applied = appliedCount,
                    retried = isRetry and true or false,
                    at = date and date("%H:%M:%S") or "",
                }
                Engine.LogEvent("apply_ok", label, ("applied=%d retried=%s"):format(appliedCount, tostring(isRetry == true)))
                if opts.tierKey ~= nil then
                    curDb.activeTierKey = opts.tierKey
                elseif opts.clearTierKey then
                    curDb.activeTierKey = nil
                end

                -- Invalidate stale Adaptive step snapshots on any non-adaptive graphics change
                if not opts.fromAdaptive and not opts.internal and ns.Bench and ns.Bench.InvalidateAdaptiveSteps then
                    ns.Bench.InvalidateAdaptiveSteps()
                end

                local armKeepRevert = (opts.offerKeepRevert and curDb.keepRevertEnabled and appliedCount >= 5 and snapshot ~= nil)
                local liveSnap = nil
                if not opts.skipExpectedUpdate or (opts.remember ~= false and curDb.rememberOnLogin ~= false) then
                    liveSnap = Engine.CaptureSnapshot(ns.ALL_BASELINE_CVARS)
                end
                if not opts.skipExpectedUpdate and liveSnap then
                    Engine.SetExpectedProfile(liveSnap)
                end
                -- Defer writing savedProfile until ConfirmKeep if Keep-or-Revert is armed
                if opts.remember ~= false and curDb.rememberOnLogin ~= false and not armKeepRevert and liveSnap then
                    curDb.savedProfile = liveSnap
                end

                if not opts.quiet then
                    Print("Applied \"%s\" (%d settings verified%s).", label, appliedCount, isRetry and ", 1 delayed retry" or "")
                end

                if armKeepRevert then
                    Engine.StartKeepOrRevert(label, snapshot, prevTierKey, 20, (opts.remember ~= false) and liveSnap or nil, undoEntry)
                end

                FinishOperation(opts.onComplete, true, "applied")
            end

            if InCombat() then
                SetState(Engine.STATE.IDLE)
                if myGen == applyGen then
                    Engine.QueueCritical("Verify: " .. label, runVerify, false)
                    Print("Combat started before next-frame verification of \"%s\"; queued for combat end.", label)
                end
                if ns.UI and ns.UI.Refresh then ns.UI.Refresh() end
                return
            end
            runVerify()
        end

        ScheduleNextFrame(function() verifyNextFrame(false) end)
        return true, "applied"
    end, opts)
end

-- ---- Undo, Redo & Restore ----

function Engine.Undo()
    local db = DB()
    if #db.undoStack == 0 then
        Print("Nothing to undo.")
        return false, "empty"
    end
    return Engine.RunOrQueue("Undo", function()
        local entry = db.undoStack[#db.undoStack]
        if not entry then return false, "empty" end
        local curAffected = Engine.BuildAffectedList(entry.snapshot)
        local redoSnap = Engine.CaptureSnapshot(curAffected)
        local curTier = db.activeTierKey
        return Engine.ApplyOperations("Undo: " .. entry.label, entry.snapshot, {
            skipUndo = true,
            noRollback = true,
            tierKey = entry.prevTierKey,
            clearTierKey = (entry.prevTierKey == nil),
            onComplete = function(ok)
                if ok and db.undoStack[#db.undoStack] == entry then
                    table.remove(db.undoStack)
                    PushRedo(entry.label, redoSnap, curTier)
                end
            end,
        })
    end)
end

function Engine.Redo()
    local db = DB()
    if #db.redoStack == 0 then
        Print("Nothing to redo.")
        return false, "empty"
    end
    return Engine.RunOrQueue("Redo", function()
        local entry = db.redoStack[#db.redoStack]
        if not entry then return false, "empty" end
        local curAffected = Engine.BuildAffectedList(entry.snapshot)
        local undoSnap = Engine.CaptureSnapshot(curAffected)
        local curTier = db.activeTierKey
        return Engine.ApplyOperations("Redo: " .. entry.label, entry.snapshot, {
            skipUndo = true,
            noRollback = true,
            tierKey = entry.prevTierKey,
            clearTierKey = (entry.prevTierKey == nil),
            onComplete = function(ok)
                if ok and db.redoStack[#db.redoStack] == entry then
                    table.remove(db.redoStack)
                    PushUndo(entry.label, undoSnap, curTier, true)
                end
            end,
        })
    end)
end

function Engine.RestoreBaseline()
    local db = DB()
    if not db.baseline or #db.baseline == 0 then
        Print("No saved My Settings baseline found.")
        return false, "empty"
    end
    return Engine.ApplyOperations("Restore My Settings", db.baseline, {
        noRollback = true,
        tierKey = "my_settings",
    })
end

function Engine.ApplySingle(name, value, opts)
    local schema = ns.SCHEMA_BY_NAME[name]
    local vt = schema and schema.valueType or "number"
    local applyOpts = opts or {}
    if applyOpts.clearTierKey == nil and applyOpts.tierKey == nil then
        applyOpts.clearTierKey = true
    end
    return Engine.ApplyOperations(name .. " = " .. tostring(value), {
        { name = name, value = value, valueType = vt },
    }, applyOpts)
end

-- ---- Named Full Profiles (Max 5 so all are visible & manageable in UI) ----

function Engine.FindNamedProfile(name)
    local db = DB()
    for i = 1, #db.profiles do
        if db.profiles[i].name == name then
            return db.profiles[i], i
        end
    end
    return nil, nil
end

function Engine.SaveNamedProfile(name, customOps)
    if ns.Bench and ns.Bench.IsRunning() then
        Print("Cannot save a profile while a benchmark is running.")
        return false
    end
    local clean = (name or ""):match("^%s*(.-)%s*$")
    if clean == "" then
        Print("Please enter a profile name.")
        return false
    end
    local db = DB()
    local existing = Engine.FindNamedProfile(clean)
    if not existing and #db.profiles >= Engine.MAX_PROFILES then
        Print("Maximum of %d named profiles reached. Delete one before saving a new profile.", Engine.MAX_PROFILES)
        return false
    end
    local ops = customOps or Engine.CaptureSnapshot(ns.ALL_BASELINE_CVARS)
    local stamp = date and date("%Y-%m-%d %H:%M") or ""
    if existing then
        existing.ops = ops
        existing.savedAt = stamp
        Print("Updated profile \"%s\" (%d CVars).", clean, #ops)
    else
        db.profiles[#db.profiles + 1] = {
            name = clean,
            savedAt = stamp,
            ops = ops,
        }
        Print("Saved new profile \"%s\" (%d CVars).", clean, #ops)
    end
    if ns.UI and ns.UI.Refresh then ns.UI.Refresh() end
    return true
end

function Engine.DeleteNamedProfile(name)
    local db = DB()
    local _, idx = Engine.FindNamedProfile(name)
    if not idx then return false end
    table.remove(db.profiles, idx)
    -- Clean up any zone rules or map overrides pointing to the deleted profile
    local targetKey = "profile:" .. name
    local cats = { "world", "city", "dungeon", "raid", "pvp" }
    for i = 1, #cats do
        if db.zoneSwitch[cats[i]] == targetKey then
            db.zoneSwitch[cats[i]] = "max_ingame"
        end
    end
    local mo = db.zoneSwitch.mapOverrides
    for i = #mo, 1, -1 do
        if mo[i].target == targetKey then
            table.remove(mo, i)
        end
    end
    if db.activeTierKey == targetKey then
        db.activeTierKey = nil
    end
    Print("Deleted profile \"%s\".", name)
    if ns.UI and ns.UI.Refresh then ns.UI.Refresh() end
    return true
end

function Engine.ApplyNamedProfile(name, opts)
    local prof = Engine.FindNamedProfile(name)
    if not prof or not prof.ops or #prof.ops == 0 then
        Print("Profile \"%s\" not found or empty.", tostring(name))
        if opts and opts.onComplete then pcall(opts.onComplete, false, "not_found") end
        return false, "not_found"
    end
    opts = opts or {}
    opts.tierKey = "profile:" .. prof.name
    if opts.offerKeepRevert == nil then opts.offerKeepRevert = true end
    return Engine.ApplyOperations("Profile: " .. prof.name, prof.ops, opts)
end

-- ---- Diagnostics & Live Preset Diff ----

function Engine.GetDiagnostics(onlyChanged)
    local rows = {}
    for _, entry in ipairs(ns.SCHEMA) do
        local info = Engine.GetCVarInfo(entry.name)
        local changed = info and info.default ~= nil and not Engine.ValuesEqual(info.value, info.default, entry.valueType) or false
        if not onlyChanged or changed then
            rows[#rows + 1] = {
                name = entry.name,
                label = entry.label,
                tier = entry.tier,
                source = entry.source,
                restart = entry.restart,
                readOnly = (entry.tier == "diagnostic") or (info and info.readOnly) or IsBlockedCVar(entry.name),
                value = info and info.value or nil,
                default = info and info.default or nil,
                changed = changed,
            }
        end
    end
    return rows
end

function Engine.PreviewDiff(ops)
    local ordered = Engine.SortOperations(ops)
    local diffs = {}
    for i = 1, #ordered do
        local op = ordered[i]
        local cur = Engine.GetCVar(op.name)
        if cur == nil or not Engine.ValuesEqual(cur, op.value, op.valueType) then
            diffs[#diffs + 1] = {
                name = op.name,
                before = cur or "<missing>",
                after = tostring(op.value),
                optional = op.optional and true or false,
            }
        end
    end
    return diffs
end

-- ---- Diagnostics Snapshot & Anonymized Report ----

function Engine.SaveDiagnosticsSnapshot(quiet)
    local db = DB()
    local rows = Engine.GetDiagnostics(false)
    local out = {}
    for i = 1, #rows do
        local r = rows[i]
        out[i] = {
            name = r.name,
            value = r.value,
            default = r.default,
            readOnly = r.readOnly,
            changed = r.changed,
            restart = r.restart,
            source = r.source,
        }
    end
    db.diagSnapshot = {
        capturedAt = date and date("%Y-%m-%d %H:%M:%S") or "",
        build = GetBuildInfo and table.concat({ GetBuildInfo() }, " ") or "",
        rows = out,
    }
    Engine.LogEvent("diag_snapshot", "Diagnostics", ("captured %d CVars"):format(#out))
    if not quiet then
        Print("Saved Diagnostics snapshot (%d CVars) to GoblinFrameDB. /reload to flush to disk.", #out)
    end
    return #out
end

-- Anonymized, 100% opt-in diagnostics & benchmark report for GitHub Issues / Discord.
-- Uses only structured identifiers (never prints character names, realms, guilds, or custom profile names).
function Engine.BuildAnonymizedReport()
    local db = DB()
    local lines = {}
    lines[#lines + 1] = "=== GoblinFrame v0.1.0 — Anonymized Report ==="
    local buildStr = (type(GetBuildInfo) == "function") and table.concat({ GetBuildInfo() }, " ") or "unknown"
    local resStr = "unknown"
    if type(GetPhysicalScreenSize) == "function" then
        local w, h = GetPhysicalScreenSize()
        if w and h then resStr = ("%dx%d"):format(w, h) end
    end
    local hasQualityApi = (type(GetGraphicsCVarValueForQualityLevel) == "function") and "yes" or "no"
    lines[#lines + 1] = ("Client: %s | Res: %s | Refresh: %sHz | API: %s | QualityAPI: %s"):format(
        buildStr, resStr, tostring(Engine.GetCVar("gxRefresh") or "?"), tostring(Engine.GetCVar("gxApi") or "?"), hasQualityApi)
    lines[#lines + 1] = ("Graphics: Quality=%s | RenderScale=%s | Resample=%s | AA=%s | VRS=%s | Water=%s | RaidSep=%s"):format(
        tostring(Engine.GetCVar("graphicsQuality") or "?"),
        tostring(Engine.GetCVar("RenderScale") or "?"),
        tostring(Engine.GetCVar("ResampleQuality") or "?"),
        tostring(Engine.GetCVar("ffxAntiAliasingMode") or "?"),
        tostring(Engine.GetCVar("vrsValar") or "?"),
        tostring(Engine.GetCVar("waterDetail") or "?"),
        tostring(Engine.GetCVar("RAIDsettingsEnabled") or "?"))
    lines[#lines + 1] = ("Caps: useMaxFPS=%s (%s) | useMaxFPSBk=%s (%s) | vsync=%s"):format(
        tostring(Engine.GetCVar("useMaxFPS") or "?"), tostring(Engine.GetCVar("maxFPS") or "?"),
        tostring(Engine.GetCVar("useMaxFPSBk") or "?"), tostring(Engine.GetCVar("maxFPSBk") or "?"),
        tostring(Engine.GetCVar("vsync") or "?"))
    local safeTier = tostring(db.activeTierKey or "custom")
    if safeTier:match("^profile:") then safeTier = "custom_profile" end
    lines[#lines + 1] = ("GoblinFrame: Tier=%s | ZoneSwitch=%s | Adaptive=%s (%d FPS, floor %d) | Protect=%s | KeepRevert=%s"):format(
        safeTier,
        tostring(db.zoneSwitch and db.zoneSwitch.enabled == true),
        tostring(db.adaptive and db.adaptive.enabled == true),
        tonumber(db.adaptive and db.adaptive.targetFps) or 60,
        tonumber(db.adaptive and db.adaptive.floorLevel) or 3,
        tostring(db.protectSettings == true),
        tostring(db.keepRevertEnabled == true))

    local cmp = db.lastCompare
    if cmp and cmp.rows and #cmp.rows > 0 then
        lines[#lines + 1] = ("Last FPS Test (target %d FPS | uncapped=%s | rec=%s):"):format(
            cmp.targetFps or 60, tostring(cmp.uncapped == true), tostring(cmp.recommendedKey or "none"))
        for i = 1, #cmp.rows do
            local r = cmp.rows[i]
            lines[#lines + 1] = ("  - %s: %.0f Avg | %.0f P99-FPS | %d hitches [%s]"):format(
                r.name, r.avgFps or 0, r.low1Fps or 0, r.stutters or 0, r.grade or "?")
        end
    end

    local abKeys = { "shadows", "viewDist", "grassDensity", "particles", "renderScale" }
    local abLines = {}
    for i = 1, #abKeys do
        local m = db.measuredCosts[abKeys[i]]
        if m then
            abLines[#abLines + 1] = ("%s=%s"):format(abKeys[i], m.noise and "~noise" or ("%+.1f FPS (%+.2fms P99)"):format(m.deltaFps, m.deltaP99Ms))
        end
    end
    if #abLines > 0 then
        lines[#lines + 1] = "Measured A/B Costs: " .. table.concat(abLines, ", ")
    end

    local issues = {}
    for i = #db.eventLog, 1, -1 do
        local e = db.eventLog[i]
        if e.kind == "apply_mismatch" or e.kind == "apply_partial" or e.kind == "rollback_incomplete" then
            issues[#issues + 1] = ("[%s] %s"):format(e.kind, e.detail or "")
            if #issues >= 5 then break end
        end
    end
    if #issues > 0 then
        lines[#lines + 1] = "Recent Engine Errors:"
        for i = 1, #issues do
            lines[#lines + 1] = "  - " .. issues[i]
        end
    end
    return table.concat(lines, "\n")
end

-- ---- Live Drift Detection (CVAR_UPDATE) & Caller Attribution ----

local function ExtractCallerAddon()
    if type(debugstack) ~= "function" then return "External" end
    local stack = debugstack(3, 4, 0)
    if type(stack) ~= "string" then return "External" end
    for addon in stack:gmatch("Interface[/\\]AddOns[/\\]([^/\\]+)[/\\]") do
        if addon ~= "GoblinFrame" then
            return addon
        end
    end
    if stack:find("Blizzard_Settings") or stack:find("Blizzard_Options") then
        return "Blizzard Options"
    end
    return "Console/Macro"
end

local function RecordDrift(cvarName, expectedVal, actualVal, source)
    local db = DB()
    db.driftLog[#db.driftLog + 1] = {
        at = date and date("%H:%M:%S") or "",
        cvar = cvarName,
        expected = tostring(expectedVal),
        actual = tostring(actualVal),
        source = source or "External",
    }
    while #db.driftLog > Engine.MAX_DRIFT_LOG do
        table.remove(db.driftLog, 1)
    end
end

function Engine.CheckProtectSettings(triggerSource)
    local db = DB()
    if db.protectSettings == false then
        Engine.protectPending = false
        return false
    end
    local expected = Engine.activeExpectedProfile
    if not expected or #expected == 0 then return false end
    -- Never run Protect while busy, critical recovery pending, user action pending, keep-revert active, or benchmarking
    if Engine.IsBusy() or Engine.HasCriticalPending() or Engine.keepRevert or (ns.Bench and ns.Bench.IsRunning()) then
        Engine.protectPending = true
        return false
    end
    if InCombat() or Engine.userPending ~= nil then
        -- Never overwrite a user's queued combat action; defer via low-priority flag
        Engine.protectPending = true
        return false
    end

    local toRestore = {}
    local firstDrift = nil
    for i = 1, #expected do
        local op = expected[i]
        if not db.protectIgnore[op.name] then
            local cur = Engine.GetCVar(op.name)
            if cur ~= nil and not Engine.ValuesEqual(cur, op.value, op.valueType) then
                toRestore[#toRestore + 1] = op
                local callerInfo = Engine.lastExternalCaller[op.name]
                local src = (callerInfo and callerInfo.source) or triggerSource or "Blizzard/External"
                RecordDrift(op.name, op.value, cur, src)
                if not firstDrift then
                    firstDrift = ("%s (%s -> %s by %s)"):format(op.name, tostring(op.value), tostring(cur), src)
                end
            end
        end
    end
    if #toRestore == 0 then return false end

    return Engine.ApplyOperations("Protect Settings", toRestore, {
        skipUndo = true,
        noRollback = true,
        quiet = true,
        remember = false,
        skipExpectedUpdate = true,
        internal = true,
        onComplete = function(ok)
            if ok then
                Print("Protected %d setting(s) from drift (%s).", #toRestore, firstDrift or "external change")
            end
        end,
    })
end

local settingsHooked = false
local cvarHooked = false

local function HookExternalTracking()
    if not settingsHooked and SettingsPanel and SettingsPanel.HookScript then
        settingsHooked = true
        SettingsPanel:HookScript("OnHide", function()
            AfterDelay(0.25, function() Engine.CheckProtectSettings("Blizzard Options") end)
        end)
    end
    if not cvarHooked and type(hooksecurefunc) == "function" then
        cvarHooked = true
        if C_CVar and type(C_CVar.SetCVar) == "function" then
            hooksecurefunc(C_CVar, "SetCVar", function(name)
                if internalWriteDepth > 0 or type(name) ~= "string" then return end
                if Engine.expectedByName and Engine.expectedByName[name] then
                    Engine.lastExternalCaller[name] = {
                        source = ExtractCallerAddon(),
                        at = GetTime and GetTime() or 0,
                    }
                end
            end)
        end
    end
end

-- ---- Clean Uninstall (/gf uninstall) ----

function Engine.Uninstall()
    local db = DB()
    if ns.UI and ns.UI.CancelAllDebounces then ns.UI.CancelAllDebounces() end
    if Engine.keepRevert then Engine.ConfirmKeep(true) end
    if ns.Bench then ns.Bench.StopAllForUninstall() end
    Engine.CancelQueued(true)
    Engine.protectPending = false
    Engine.zoneRecheckNeeded = false

    db.rememberOnLogin = false
    db.protectSettings = false
    db.keepRevertEnabled = false
    db.zoneSwitch.enabled = false
    db.adaptive.enabled = false
    db.fpsPill.enabled = false
    db.savedProfile = nil
    db.activeTierKey = nil
    Engine.SetExpectedProfile(nil)

    if ns.UI and ns.UI.UpdateFpsPill then ns.UI.UpdateFpsPill() end

    local restoreTarget = (db.firstRunBaseline and #db.firstRunBaseline > 0) and db.firstRunBaseline or db.baseline
    if restoreTarget and #restoreTarget > 0 then
        Engine.ApplyOperations("Uninstall: Restore Original", restoreTarget, {
            skipUndo = true,
            noRollback = true,
            remember = false,
            skipExpectedUpdate = true,
            skipBaselineCapture = true,
            critical = true,
            internal = true,
            onComplete = function(ok)
                if ok then
                    Print("Uninstall complete: original pre-addon settings restored and auto-apply disabled. You can now safely disable or remove GoblinFrame.")
                else
                    Print("Uninstall finished with partial restore; auto-apply disabled. You can safely disable or remove GoblinFrame.")
                end
            end,
        })
    else
        Print("Uninstall complete: auto-apply disabled (no baseline had been modified). You can now safely disable or remove GoblinFrame.")
    end
    if ns.UI and ns.UI.Refresh then ns.UI.Refresh() end
    return true
end

-- ---- Export / Import (PF3 Strict Allowlist + PF2 Backward Compatible) ----

local function Clamp(v, lo, hi)
    return math.max(lo, math.min(hi, v))
end

function Engine.ExportString()
    local s  = (Engine.GetCVar("ResampleAlwaysSharpen") == "1") and 1 or 0
    local rs = tonumber(Engine.GetCVar("ResampleSharpness")) or 0.9
    local sh = Clamp(math.floor((1 - rs / 2.0) * 100 + 0.5), 0, 100)
    local gd = math.floor((tonumber(Engine.GetCVar("groundEffectDensity")) or 128) + 0.5)
    local gr = math.floor((tonumber(Engine.GetCVar("groundEffectDist")) or 480) + 0.5)
    local vd = math.floor((tonumber(Engine.GetCVar("farclip")) or 10000) + 0.5)
    local hc = math.floor((tonumber(Engine.GetCVar("horizonClip")) or vd) + 0.5)
    local fg = math.floor((tonumber(Engine.GetCVar("horizonStart")) or 4000) + 0.5)
    local pd = math.floor((tonumber(Engine.GetCVar("lodObjectFadeScale")) or 300) + 0.5)
    local cs = Clamp(tonumber(Engine.GetCVar("lodObjectCullSize")) or 5, 1, 35)
    local tp = Clamp(math.floor((1 - (cs - 1) / 34) * 100 + 0.5), 0, 100)
    local td = math.floor((tonumber(Engine.GetCVar("terrainLodDist")) or 1000) + 0.5)
    local bd = math.floor((tonumber(Engine.GetCVar("wmoLodDist")) or 800) + 0.5)
    return ("GF2:s=%d,sh=%d,gd=%d,gr=%d,vd=%d,hc=%d,fg=%d,pd=%d,tp=%d,td=%d,bd=%d"):format(
        s, sh, gd, gr, vd, hc, fg, pd, tp, td, bd)
end

function Engine.ExportFullString()
    local parts = {}
    for i = 1, #ns.ALL_BASELINE_CVARS do
        local name = ns.ALL_BASELINE_CVARS[i]
        if not IsBlockedCVar(name) then
            local v = Engine.GetCVar(name)
            if v ~= nil and not v:find("[;=]") then
                parts[#parts + 1] = name .. "=" .. v
            end
        end
    end
    return "GF3:" .. table.concat(parts, ";")
end

-- Strict case-insensitive allowlist parser for GF3 (full) + GF2 (short)
function Engine.ParseImportString(str)
    if type(str) ~= "string" then return nil, "Invalid import string." end
    local pf3 = str:match("^%s*[GP]F3:(.+)%s*$")
    if pf3 then
        local ops = {}
        local skipped = 0
        for rawK, rawV in pf3:gmatch("([%w_]+)=([^;]+)") do
            local canonical = BASELINE_BY_LOWER[rawK:lower()]
            if canonical and not IsBlockedCVar(canonical) then
                -- Fall back to base world CVar schema for RAID* raw CVars so every imported number is range-clamped
                local schema = ns.SCHEMA_BY_NAME[canonical]
                if not schema then
                    local baseName = canonical:match("^RAID(.+)$")
                    if baseName then schema = ns.SCHEMA_BY_NAME[baseName] end
                end
                if not schema or schema.restart == "none" then
                    local vt = schema and schema.valueType or "number"
                    local val = rawV
                    if vt == "number" or vt == "bool" then
                        local num = tonumber(rawV)
                        if num ~= nil then
                            if schema and schema.min ~= nil and schema.max ~= nil then
                                num = Clamp(num, schema.min, schema.max)
                            end
                            -- Enforce Forever water/liquid <= 2 stability cap on imports
                            if canonical == "waterDetail" or canonical == "RAIDwaterDetail"
                                or canonical == "graphicsLiquidDetail" or canonical == "raidGraphicsLiquidDetail" then
                                num = math.min(2, num)
                            end
                            val = num
                        else
                            val = nil
                        end
                    end
                    if val ~= nil then
                        ops[#ops + 1] = { name = canonical, value = val, valueType = vt }
                    else
                        skipped = skipped + 1
                    end
                else
                    skipped = skipped + 1
                end
            else
                skipped = skipped + 1
            end
        end
        if #ops == 0 then
            return nil, "GF3 import contained no allowlisted writable graphics CVars."
        end
        local suffix = skipped > 0 and (", %d skipped"):format(skipped) or ""
        return ops, ("Full Profile (%d CVars%s)"):format(#ops, suffix)
    end

    local pf2 = str:match("^%s*[GP]F2:(.+)%s*$")
    if pf2 then
        local vals = {}
        for k, v in pf2:gmatch("(%a+)=(%-?%d+)") do
            vals[k] = tonumber(v)
        end
        if vals.gd == nil or vals.vd == nil then
            return nil, "GF2 import string is incomplete or malformed."
        end
        local s  = (vals.s == 1) and 1 or 0
        local sh = Clamp(vals.sh or 55, 0, 100)
        local rs = math.floor((2.0 * (1 - sh / 100)) * 100 + 0.5) / 100
        local gd = Clamp(vals.gd, 16, 256)
        local gr = Clamp(vals.gr or 480, 40, 500)
        local vd = Clamp(vals.vd, 3000, 15000)
        local hc = Clamp(vals.hc or vd, 3000, 15000)
        local fg = Clamp(vals.fg or 4000, 400, 6000)
        local pd = Clamp(vals.pd or 300, 50, 500)
        local tp = Clamp(vals.tp or 90, 0, 100)
        local cs = Clamp(math.floor(1 + (1 - tp / 100) * 34 + 0.5), 1, 35)
        local td = Clamp(vals.td or 1000, 200, 1000)
        local bd = Clamp(vals.bd or 800, 250, 800)
        local ops = {
            { name = "ResampleAlwaysSharpen", value = s,  valueType = "bool" },
            { name = "ResampleSharpness",     value = rs, valueType = "number" },
            { name = "groundEffectDensity",   value = gd, valueType = "number" },
            { name = "groundEffectDist",      value = gr, valueType = "number" },
            { name = "farclip",               value = vd, valueType = "number" },
            { name = "horizonClip",           value = hc, valueType = "number" },
            { name = "horizonStart",          value = fg, valueType = "number" },
            { name = "lodObjectFadeScale",    value = pd, valueType = "number" },
            { name = "lodObjectCullSize",     value = cs, valueType = "number" },
            { name = "terrainLodDist",        value = td, valueType = "number" },
            { name = "wmoLodDist",            value = bd, valueType = "number" },
        }
        return ops, "Fine-Tune Profile (GF2)"
    end

    return nil, "Import string must start with GF3: or GF2: (also accepts PF3:/PF2:)"
end

function Engine.ImportString(str, previewFirst)
    local ops, labelOrErr = Engine.ParseImportString(str)
    if not ops then
        Print("%s", labelOrErr)
        return false
    end
    if previewFirst and ns.UI and ns.UI.ShowDiffPopup then
        ns.UI.ShowDiffPopup("Import " .. labelOrErr, ops, function()
            Engine.ApplyOperations("Import: " .. labelOrErr, ops, { clearTierKey = true, offerKeepRevert = true })
        end)
        return true
    end
    return Engine.ApplyOperations("Import: " .. labelOrErr, ops, { clearTierKey = true, offerKeepRevert = true })
end

-- ---- Event Frame ----

if type(CreateFrame) == "function" then
    local ev = CreateFrame("Frame")
    ev:RegisterEvent("PLAYER_ENTERING_WORLD")
    ev:RegisterEvent("ZONE_CHANGED_NEW_AREA")
    ev:RegisterEvent("PLAYER_UPDATE_RESTING")
    ev:RegisterEvent("PLAYER_REGEN_ENABLED")
    ev:RegisterEvent("PLAYER_REGEN_DISABLED")
    ev:RegisterEvent("CVAR_UPDATE")
    ev:SetScript("OnEvent", function(_, event, arg1, arg2)
        if event == "PLAYER_ENTERING_WORLD" then
            local isInitialLogin, isReloadingUi = arg1, arg2
            HookExternalTracking()
            if ns.UI and ns.UI.UpdateFpsPill then ns.UI.UpdateFpsPill() end
            if isInitialLogin or isReloadingUi then
                Engine.EnsureAutoBaseline()
                local db = DB()
                -- Seed Protect's expected profile from actual live state first (prevents false drift after reload!)
                Engine.SetExpectedProfile(Engine.CaptureSnapshot(ns.ALL_BASELINE_CVARS))
                if db.zoneSwitch and db.zoneSwitch.enabled then
                    AfterDelay(1.2, function()
                        if ns.Bench then ns.Bench.CheckZoneSwitch(true) end
                    end)
                elseif db.rememberOnLogin ~= false and db.savedProfile and #db.savedProfile > 0 then
                    AfterDelay(1.0, function()
                        if not Engine.IsBusy() and (not ns.Bench or not ns.Bench.IsRunning()) then
                            Engine.ApplyOperations("Remembered Settings", db.savedProfile, {
                                skipUndo = true,
                                noRollback = true,
                                quiet = true,
                                remember = false,
                                internal = true,
                            })
                        end
                    end)
                end
                if db.adaptive and db.adaptive.enabled then
                    AfterDelay(3.0, function()
                        if ns.Bench then ns.Bench.SyncAdaptiveState() end
                    end)
                end
            else
                AfterDelay(1.0, function()
                    if ns.Bench then ns.Bench.CheckZoneSwitch(false) end
                end)
            end
        elseif event == "ZONE_CHANGED_NEW_AREA" or event == "PLAYER_UPDATE_RESTING" then
            AfterDelay(0.8, function()
                if ns.Bench then ns.Bench.CheckZoneSwitch(false) end
            end)
        elseif event == "PLAYER_REGEN_DISABLED" then
            if ns.Bench then ns.Bench.OnCombatEnter() end
        elseif event == "PLAYER_REGEN_ENABLED" then
            DrainPending()
            if ns.Bench then ns.Bench.OnCombatLeave() end
        elseif event == "CVAR_UPDATE" then
            if internalWriteDepth > 0 or Engine.IsBusy() or Engine.HasCriticalPending() or Engine.keepRevert then return end
            if ns.Bench and ns.Bench.IsRunning() then return end
            if type(arg1) ~= "string" then return end
            if Engine.expectedByName and Engine.expectedByName[arg1] then
                if not driftCheckScheduled then
                    driftCheckScheduled = true
                    AfterDelay(0.4, function()
                        driftCheckScheduled = false
                        Engine.CheckProtectSettings("CVAR_UPDATE")
                    end)
                end
            end
        end
    end)
end
