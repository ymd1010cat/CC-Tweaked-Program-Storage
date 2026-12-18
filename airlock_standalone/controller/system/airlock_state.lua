-- airlock_state.lua -- latching two-door interlock state machine (Cycle only).
-- Deploy: /system/airlock_state.lua on the airlock controller.
--
-- Only one action exists: "cycle". Outputs are LATCHED: once a side is opened
-- its redstone output stays true indefinitely (no automatic timeout) until a
-- later "cycle" switches to the other side. While switching, the currently
-- open side is closed first, both outputs stay false for equalize_ms, then the
-- target side opens and latches.
--
-- Direction rules:
-- Per-station targets come from cfg.station_targets (defaults below):
--   OUTER_A : "outer"  (terminal A at the outer door; target fixed outer)
--   OUTER_B : "inner"  (terminal B at the other side; target fixed inner)
--   INNER   : "toggle" (internal terminal; target opposite of active side)
-- A fixed side target keeps holding if that side is already latched; if the
-- other side is active, it closes that side, waits equalize_ms, then opens and
-- latches its fixed side. "toggle" switches to the opposite of what is active
-- (fresh idle defaults to outer). INVARIANT: never both outputs true.
-- INVARIANT: outerOpen and innerOpen are never true at the same time.
-- All timestamps are supplied by the caller in milliseconds.

local M = {}

local function actionSet(list)
    local set = {}
    for i = 1, #list do set[list[i]] = true end
    return set
end

local STATION_ACTIONS = {
    OUTER_A = actionSet({ "cycle" }),
    OUTER_B = actionSet({ "cycle" }),
    INNER = actionSet({ "cycle" }),
}

function M.stationAllows(station, action)
    local allowed = STATION_ACTIONS[station]
    return allowed ~= nil and allowed[action] == true
end

function M.stationActions(station)
    local allowed = STATION_ACTIONS[station]
    if not allowed then return {} end
    local list = {}
    for action in pairs(allowed) do list[#list + 1] = action end
    table.sort(list)
    return list
end

local function positiveMs(value, fallback)
    value = tonumber(value)
    if value == nil or value < 0 then return fallback end
    return value
end

local function otherSide(side)
    if side == "outer" then return "inner" end
    if side == "inner" then return "outer" end
    return nil
end

local function sideFromOutputs(outerOpen, innerOpen)
    if outerOpen and not innerOpen then return "outer" end
    if innerOpen and not outerOpen then return "inner" end
    return nil
end

local function phaseForSide(side)
    if side == "outer" then return "outer_open" end
    if side == "inner" then return "inner_open" end
    return "idle"
end

function M.new(cfg)
    cfg = type(cfg) == "table" and cfg or {}
    local targets = {
        OUTER_A = "outer",
        OUTER_B = "inner",
        INNER = "toggle",
    }
    if type(cfg.station_targets) == "table" then
        for station in pairs(targets) do
            local value = cfg.station_targets[station]
            if value == "outer" or value == "inner" or value == "toggle" then
                targets[station] = value
            end
        end
    end
    return {
        outerOpen = false,
        innerOpen = false,
        pending = nil,
        phase = "idle",
        last_target = nil,
        targets = targets,
        timings = {
            equalize_ms = positiveMs(cfg.equalize_ms, 1500),
        },
    }
end

function M.snapshot(s)
    local active = sideFromOutputs(s.outerOpen, s.innerOpen)
    return {
        outer_open = s.outerOpen == true,
        inner_open = s.innerOpen == true,
        phase = s.phase,
        busy = s.pending ~= nil,
        active = active,
        last_target = s.last_target,
    }
end

local function okSnapshot(s, ok, reason)
    return ok, reason, M.snapshot(s)
end

-- Finish a pending switch when its delay expires. Returns true if state or
-- outputs changed. A latched open side with no pending switch never changes on
-- tick (it stays open indefinitely).
function M.tick(s, now)
    local pending = s.pending
    if not pending then return false end
    if now < pending.untilAt then return false end
    local target = pending.target
    s.pending = nil
    s.outerOpen = target == "outer"
    s.innerOpen = target == "inner"
    s.last_target = target
    s.phase = phaseForSide(target)
    return true
end

-- Apply one station request at time `now` (milliseconds).
-- Only the single action "cycle" exists. Returns ok, reason, snapshot.
function M.request(s, station, action, now)
    if not M.stationAllows(station, action) then
        return okSnapshot(s, false, "station_not_allowed")
    end
    if action ~= "cycle" then
        return okSnapshot(s, false, "unknown_action")
    end
    if s.pending ~= nil then
        return okSnapshot(s, false, "busy")
    end

    local active = sideFromOutputs(s.outerOpen, s.innerOpen)
    local target
    local mode = s.targets and s.targets[station] or "toggle"
    if mode == "outer" or mode == "inner" then
        -- Fixed-side terminal: always target the door on its own side.
        target = mode
    else
        -- Internal terminal switches to the opposite of what is active. With
        -- nothing active yet, use the opposite of the last target, or outer
        -- as the very first default.
        if active then
            target = otherSide(active)
        elseif s.last_target then
            target = otherSide(s.last_target)
        else
            target = "outer"
        end
    end

    s.last_target = target
    if active == target then
        -- Already latched open on the requested side: keep it latched.
        s.phase = phaseForSide(target)
        return okSnapshot(s, true, "holding")
    end

    -- Never have both outputs high: close the active side first.
    s.outerOpen = false
    s.innerOpen = false
    if active ~= nil then
        s.pending = {
            target = target,
            untilAt = now + s.timings.equalize_ms,
        }
        s.phase = "switching_to_" .. target
        return okSnapshot(s, true, "switching")
    end

    -- Idle (nothing open): open the target side and latch it.
    s.outerOpen = target == "outer"
    s.innerOpen = target == "inner"
    s.pending = nil
    s.phase = phaseForSide(target)
    return okSnapshot(s, true, "opened")
end

-- Persistence helpers used by the standalone controller.
function M.serialize(s)
    local data = {
        version = 3,
        outerOpen = s.outerOpen == true,
        innerOpen = s.innerOpen == true,
        phase = s.phase,
        last_target = s.last_target,
    }
    if s.pending then
        data.pending = {
            target = s.pending.target,
            untilAt = s.pending.untilAt,
        }
    end
    return data
end

-- Restore a saved latch state into `s` at time `now` (ms). Only version 3
-- latch state is accepted; older timed-cycle/manual state files and any
-- corrupt or conflicting data fail closed to both doors closed/idle.
function M.restore(s, data, now)
    if type(data) ~= "table" or data.version ~= 3 then return false end
    now = tonumber(now) or 0

    local pending = nil
    if type(data.pending) == "table" then
        local target = data.pending.target
        if target == "outer" or target == "inner" then
            pending = {
                target = target,
                untilAt = tonumber(data.pending.untilAt) or now,
            }
        end
    end

    local outer = data.outerOpen == true
    local inner = data.innerOpen == true
    if outer and inner then
        -- Conflicting saved outputs: fail closed.
        s.outerOpen, s.innerOpen, s.pending = false, false, nil
        s.phase, s.last_target = "idle", nil
        return true
    end

    local active = sideFromOutputs(outer, inner)
    local lastTarget = nil
    if data.last_target == "outer" or data.last_target == "inner" then
        lastTarget = data.last_target
    end

    if pending then
        -- During a switch both outputs are closed while waiting for target.
        s.outerOpen, s.innerOpen = false, false
        s.last_target = pending.target
        if pending.untilAt <= now then
            -- The delay already elapsed while the computer was off: finish the
            -- switch now and latch the target side.
            s.pending = nil
            s.outerOpen = pending.target == "outer"
            s.innerOpen = pending.target == "inner"
            s.phase = phaseForSide(pending.target)
        else
            s.pending = pending
            s.phase = "switching_to_" .. pending.target
        end
        return true
    end

    s.pending = nil
    s.outerOpen = active == "outer"
    s.innerOpen = active == "inner"
    s.phase = phaseForSide(active)
    s.last_target = active or lastTarget
    return true
end

return M
