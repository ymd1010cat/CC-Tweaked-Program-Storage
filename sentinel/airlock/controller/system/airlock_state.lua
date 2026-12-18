-- airlock_state.lua -- pure two-door interlock state machine.
-- Deploy: /system/airlock_state.lua on the airlock controller.
--
-- The airlock has an outer and an inner door. They are never allowed to be open
-- at the same time. All timestamps are supplied by the caller in milliseconds,
-- so the controller can drive it from os.epoch("utc") and the offline suite can
-- drive it deterministically.
--
-- Stations:
--   OUTER_A, OUTER_B : the two external control terminals.
--   INNER            : the internal control terminal.
--
-- Operations:
--   open_outer / close_outer : manual outer door control (interlocked)
--   open_inner / close_inner : manual inner door control (interlocked)
--   cycle_in   : entry cycle  outer open -> close -> equalize -> inner open -> close
--   cycle_out  : exit cycle   inner open -> close -> equalize -> outer open -> close
--   abort      : close both outputs immediately and cancel any running cycle
--   status     : read-only state snapshot, never actuates anything

local M = {}

local function actionSet(list)
    local set = {}
    for i = 1, #list do set[list[i]] = true end
    return set
end

local STATION_ACTIONS = {
    OUTER_A = actionSet({ "open_outer", "close_outer", "cycle_in", "abort", "status" }),
    OUTER_B = actionSet({ "open_outer", "close_outer", "cycle_in", "abort", "status" }),
    INNER = actionSet({
        "open_outer", "close_outer", "open_inner", "close_inner",
        "cycle_in", "cycle_out", "abort", "status",
    }),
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

function M.new(cfg)
    cfg = type(cfg) == "table" and cfg or {}
    return {
        outerOpen = false,
        innerOpen = false,
        cycle = nil,
        phase = "idle",
        timings = {
            outer_hold_ms = positiveMs(cfg.outer_hold_ms, 4000),
            inner_hold_ms = positiveMs(cfg.inner_hold_ms, 4000),
            equalize_ms = positiveMs(cfg.equalize_ms, 1500),
        },
    }
end

function M.snapshot(s)
    return {
        outer_open = s.outerOpen == true,
        inner_open = s.innerOpen == true,
        phase = s.phase,
        busy = s.cycle ~= nil,
    }
end

local function okSnapshot(s, ok, reason)
    return ok, reason, M.snapshot(s)
end

-- Advance a timed cycle. Returns true when the state or an output changed.
function M.tick(s, now)
    local cycle = s.cycle
    if not cycle then return false end
    if now < cycle.untilAt then return false end

    if cycle.direction == "in" then
        if cycle.step == 1 then
            -- Outer door has been open long enough: close it first, then wait
            -- for it to finish closing / pressure to settle.
            s.outerOpen = false
            s.innerOpen = false
            cycle.step = 2
            cycle.untilAt = now + s.timings.equalize_ms
            s.phase = "cycle_in_equalizing"
        elseif cycle.step == 2 then
            s.outerOpen = false
            s.innerOpen = true
            cycle.step = 3
            cycle.untilAt = now + s.timings.inner_hold_ms
            s.phase = "cycle_in_inner_open"
        else
            s.outerOpen = false
            s.innerOpen = false
            s.cycle = nil
            s.phase = "idle"
        end
    else
        if cycle.step == 1 then
            s.innerOpen = false
            s.outerOpen = false
            cycle.step = 2
            cycle.untilAt = now + s.timings.equalize_ms
            s.phase = "cycle_out_equalizing"
        elseif cycle.step == 2 then
            s.innerOpen = false
            s.outerOpen = true
            cycle.step = 3
            cycle.untilAt = now + s.timings.outer_hold_ms
            s.phase = "cycle_out_outer_open"
        else
            s.innerOpen = false
            s.outerOpen = false
            s.cycle = nil
            s.phase = "idle"
        end
    end
    return true
end

-- Apply one station request at time `now` (milliseconds).
-- Returns ok, reason, snapshot.
function M.request(s, station, action, now)
    if not M.stationAllows(station, action) then
        return okSnapshot(s, false, "station_not_allowed")
    end

    if action == "status" then
        return okSnapshot(s, true, "state")
    end

    if action == "abort" then
        local active = s.cycle ~= nil or s.outerOpen or s.innerOpen
        s.cycle = nil
        s.outerOpen = false
        s.innerOpen = false
        s.phase = "idle"
        return okSnapshot(s, true, active and "aborted" or "already_closed")
    end

    if s.cycle ~= nil then
        return okSnapshot(s, false, "busy")
    end

    if action == "open_outer" then
        if s.innerOpen then
            return okSnapshot(s, false, "interlock_inner_open")
        end
        s.outerOpen = true
        s.phase = "manual_outer_open"
        return okSnapshot(s, true, "opened")
    elseif action == "close_outer" then
        s.outerOpen = false
        if not s.innerOpen then s.phase = "idle" end
        return okSnapshot(s, true, "closed")
    elseif action == "open_inner" then
        if s.outerOpen then
            return okSnapshot(s, false, "interlock_outer_open")
        end
        s.innerOpen = true
        s.phase = "manual_inner_open"
        return okSnapshot(s, true, "opened")
    elseif action == "close_inner" then
        s.innerOpen = false
        if not s.outerOpen then s.phase = "idle" end
        return okSnapshot(s, true, "closed")
    elseif action == "cycle_in" then
        if s.innerOpen then
            return okSnapshot(s, false, "interlock_inner_open")
        end
        if s.outerOpen then
            return okSnapshot(s, false, "outer_already_open")
        end
        s.outerOpen = true
        s.innerOpen = false
        s.cycle = {
            direction = "in",
            step = 1,
            untilAt = now + s.timings.outer_hold_ms,
        }
        s.phase = "cycle_in_outer_open"
        return okSnapshot(s, true, "started")
    elseif action == "cycle_out" then
        if s.outerOpen then
            return okSnapshot(s, false, "interlock_outer_open")
        end
        if s.innerOpen then
            return okSnapshot(s, false, "inner_already_open")
        end
        s.innerOpen = true
        s.outerOpen = false
        s.cycle = {
            direction = "out",
            step = 1,
            untilAt = now + s.timings.inner_hold_ms,
        }
        s.phase = "cycle_out_inner_open"
        return okSnapshot(s, true, "started")
    end

    return okSnapshot(s, false, "unknown_action")
end

return M
