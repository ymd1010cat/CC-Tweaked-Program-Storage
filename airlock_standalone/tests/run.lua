-- Standalone airlock offline test suite (CraftOS-PC headless, no Sentinel).
-- Staged as /tests/run.lua and started by /startup.lua.
-- Single "Cycle" action; latching outputs; state persistence; no permissions,
-- no audit, no local logs.

local pass, fail = 0, 0

local function check(name, ok, detail)
    if ok then
        pass = pass + 1
        print("TEST " .. name .. " ok=true")
    else
        fail = fail + 1
        print("TEST " .. name .. " ok=false")
        print("TEST_FAIL " .. name .. ": " .. tostring(detail or ""))
    end
end

local function readFile(path)
    if not fs.exists(path) then return nil end
    local handle = fs.open(path, "r")
    if not handle then return nil end
    local text = handle.readAll()
    handle.close()
    return text
end

local function writeFile(path, text)
    local handle = fs.open(path, "w")
    if not handle then return false end
    handle.write(text)
    handle.close()
    return true
end

local function ensureDir(path)
    if not fs.exists(path) then pcall(fs.makeDir, path) end
    return fs.exists(path)
end

local function deleteIfExists(path)
    if fs.exists(path) then fs.delete(path) end
end

---------------------------------------------------------------------------
-- stubs: fake wired modem, strict boolean redstone recorder, timers
---------------------------------------------------------------------------

local eventQueue = {}
local redstoneCalls = {}
local bus = { sent = {}, handler = nil }
local activeTimer = 0

local function clearQueue()
    for i = #eventQueue, 1, -1 do eventQueue[i] = nil end
end

local function clearSent()
    for i = #bus.sent, 1, -1 do bus.sent[i] = nil end
end

local function clearRedstone()
    for i = #redstoneCalls, 1, -1 do redstoneCalls[i] = nil end
end

local fakeModem = {
    transmit = function(channel, replyChannel, message)
        bus.sent[#bus.sent + 1] = {
            channel = channel,
            replyChannel = replyChannel,
            message = message,
        }
        if type(message) == "table" and message.type == "airlock_request" then
            if bus.handler then bus.handler(message, replyChannel) end
            return
        end
        eventQueue[#eventQueue + 1] = {
            "modem_message", "left", channel, replyChannel, message,
        }
    end,
    open = function(channel) return true end,
    close = function(channel) return true end,
    isWireless = function() return false end,
}

peripheral = {
    getNames = function() return { "left" } end,
    getType = function(name)
        if name == "left" then return "modem" end
        return nil
    end,
    call = function(name, method, ...)
        local fn = fakeModem[method]
        if type(fn) ~= "function" then return nil end
        return fn(...)
    end,
    wrap = function(name) return fakeModem end,
}

redstone = {
    setOutput = function(side, level)
        if type(level) ~= "boolean" then
            error("redstone.setOutput expects boolean, got " .. type(level))
        end
        level = level and 15 or 0
        redstoneCalls[#redstoneCalls + 1] = { side = side, level = level }
    end,
}

os.startTimer = function(seconds)
    activeTimer = activeTimer + 1
    return activeTimer
end

os.pullEvent = function()
    if #eventQueue > 0 then
        local ev = table.remove(eventQueue, 1)
        return ev[1], ev[2], ev[3], ev[4], ev[5]
    end
    return "timer", activeTimer
end
os.pullEventRaw = os.pullEvent

os.sleep = function(seconds) end

local function lastLevel(side)
    for i = #redstoneCalls, 1, -1 do
        if redstoneCalls[i].side == side then return redstoneCalls[i].level end
    end
    return nil
end

local function countSentMessage(kind)
    local count = 0
    for i = 1, #bus.sent do
        local message = bus.sent[i].message
        if type(message) == "table" and message.type == kind then count = count + 1 end
    end
    return count
end

local function writeTerminalConfig(airlockId, terminalId, station, channel)
    return writeFile("/airlock_terminal.lua", "return " .. textutils.serialize({
        airlock_id = airlockId,
        terminal_id = terminalId,
        station = station,
        channel = channel or 3,
    }))
end

local function clientRequest(airlockId, terminalId, station, action, channel)
    writeTerminalConfig(airlockId, terminalId, station, channel)
    clearQueue()
    local client = dofile("/system/airlock_client.lua")
    return client.request(action)
end

---------------------------------------------------------------------------
-- pure latching state machine
---------------------------------------------------------------------------

local function stateTests()
    local stateLib = dofile("/system/airlock_state.lua")
    local s = stateLib.new({ equalize_ms = 100 })
    local snap = stateLib.snapshot(s)
    check("state.initial_idle", snap.outer_open == false and snap.inner_open == false
        and snap.busy == false and snap.phase == "idle", tostring(snap.phase))

    local removed = {
        "open_outer", "close_outer", "open_inner", "close_inner",
        "abort", "status", "cycle_in", "cycle_out",
    }
    local removedOk = true
    for _, action in ipairs(removed) do
        if stateLib.request(s, "INNER", action, 99) ~= false then removedOk = false end
    end
    check("state.old_actions_removed", removedOk)

    local now = 1000
    local okOpen, reasonOpen = stateLib.request(s, "OUTER_A", "cycle", now)
    snap = stateLib.snapshot(s)
    check("state.external_opens_outer", okOpen == true and reasonOpen == "opened"
        and snap.outer_open == true and snap.inner_open == false and snap.busy == false
        and snap.phase == "outer_open", tostring(reasonOpen))
    check("state.latched_does_not_timeout", stateLib.tick(s, now + 1000000) == false)
    snap = stateLib.snapshot(s)
    check("state.outer_still_latched", snap.outer_open == true and snap.inner_open == false
        and snap.phase == "outer_open")

    -- Terminal A at the outer side pressing again while outer is open keeps
    -- outer latched; it never targets inner.
    local okHold, reasonHold = stateLib.request(s, "OUTER_A", "cycle", now + 2000)
    snap = stateLib.snapshot(s)
    check("state.station_a_holds_outer", okHold == true and reasonHold == "holding"
        and snap.outer_open == true and snap.inner_open == false and snap.busy == false,
        tostring(reasonHold))

    -- Terminal B at the other side targets its own inner door: close outer
    -- first, wait equalize_ms with both outputs false, then latch inner.
    local switchNow = now + 3000
    local okSwitch, reasonSwitch = stateLib.request(s, "OUTER_B", "cycle", switchNow)
    snap = stateLib.snapshot(s)
    check("state.station_b_switches_to_own_inner", okSwitch == true and reasonSwitch == "switching"
        and snap.outer_open == false and snap.inner_open == false and snap.busy == true
        and snap.phase == "switching_to_inner", tostring(snap.phase))
    local okBusy, reasonBusy = stateLib.request(s, "OUTER_B", "cycle", switchNow + 1)
    check("state.busy_during_switch", okBusy == false and reasonBusy == "busy")
    check("state.switch_not_early", stateLib.tick(s, switchNow + 99) == false)
    check("state.switch_finishes", stateLib.tick(s, switchNow + 100) == true)
    snap = stateLib.snapshot(s)
    check("state.inner_latched", snap.outer_open == false and snap.inner_open == true
        and snap.busy == false and snap.phase == "inner_open")
    check("state.inner_latched_no_timeout", stateLib.tick(s, switchNow + 1000000) == false)
    check("state.inner_still_latched", stateLib.snapshot(s).inner_open == true)

    -- Terminal B while inner is already latched just holds inner.
    local okHoldB, reasonHoldB = stateLib.request(s, "OUTER_B", "cycle", switchNow + 5000)
    snap = stateLib.snapshot(s)
    check("state.station_b_holds_inner", okHoldB == true and reasonHoldB == "holding"
        and snap.inner_open == true and snap.outer_open == false, tostring(reasonHoldB))

    -- Internal terminal toggles to the opposite of the active side:
    -- while inner is open it switches to outer and latches it.
    local backNow = switchNow + 5000
    local okBack, reasonBack = stateLib.request(s, "INNER", "cycle", backNow)
    snap = stateLib.snapshot(s)
    check("state.internal_switches_to_outer", okBack == true and reasonBack == "switching"
        and snap.outer_open == false and snap.inner_open == false
        and snap.phase == "switching_to_outer" and snap.busy == true)
    stateLib.tick(s, backNow + 100)
    snap = stateLib.snapshot(s)
    check("state.outer_relatched", snap.outer_open == true and snap.inner_open == false
        and snap.busy == false and snap.phase == "outer_open")

    -- Fresh internal press defaults to outer.
    local s2 = stateLib.new({ equalize_ms = 100 })
    local okFresh, reasonFresh = stateLib.request(s2, "INNER", "cycle", 5000)
    snap = stateLib.snapshot(s2)
    check("state.fresh_internal_defaults_outer", okFresh == true
        and reasonFresh == "opened" and snap.outer_open == true)
end

---------------------------------------------------------------------------
-- controller / terminal client protocol
---------------------------------------------------------------------------

local function controllerTests()
    ensureDir("/system")
    deleteIfExists("/airlock_state.db")
    deleteIfExists("/airlock_state_b2.db")
    deleteIfExists("/airlock_state_cycle.db")
    clearQueue()
    clearSent()
    clearRedstone()
    local controller = dofile("/system/airlock_controller.lua")
    local booted, bootErr = controller.boot()
    check("controller.boots", booted == true, tostring(bootErr))
    check("controller.boot_outputs_low",
        lastLevel("right") == 0 and lastLevel("left") == 0,
        tostring(lastLevel("right")) .. "/" .. tostring(lastLevel("left")))

    local controllers = { controller }
    local fakeNow = 100000
    local handlerFailure = nil
    bus.handler = function(message, replyChannel)
        if type(message) == "table" and message.type == "airlock_request" then
            local handledAny = false
            local lastWhy = nil
            for _, ctrl in ipairs(controllers) do
                local handled, why = ctrl.handleMessage(message, replyChannel, fakeNow)
                if handled then handledAny = true else lastWhy = why end
            end
            handlerFailure = (not handledAny) and lastWhy or nil
        end
    end

    local okManual, reasonManual, codeManual =
        clientRequest("B1", "TERM-B1-OUTER-A", "OUTER_A", "open_outer")
    check("client.manual_action_removed", okManual == false and codeManual == "denied"
        and reasonManual == "station_not_allowed", tostring(reasonManual))
    check("controller.manual_no_outputs", lastLevel("right") == 0 and lastLevel("left") == 0)

    local ok1, reason1, code1, state1 =
        clientRequest("B1", "TERM-B1-OUTER-A", "OUTER_A", "cycle")
    check("client.external_cycle_opens_outer", ok1 == true and code1 == nil
        and reason1 == "opened", tostring(reason1) .. "/" .. tostring(code1))
    check("client.state_outer_latched", state1 ~= nil and state1.outer_open == true
        and state1.inner_open == false and state1.phase == "outer_open"
        and state1.busy == false and state1.station == "OUTER_A"
        and state1.airlock_id == "B1")
    check("controller.outer_output_high",
        lastLevel("right") == 15 and lastLevel("left") == 0)

    -- Latch: no automatic timeout; ticking far into the future keeps the output.
    fakeNow = fakeNow + 1000000
    controller.tick(fakeNow)
    check("controller.outer_never_times_out",
        lastLevel("right") == 15 and lastLevel("left") == 0
        and controller.getState().outer_open == true)

    -- Internal Cycle switches to inner: both outputs go low during switch.
    fakeNow = fakeNow + 1000
    local okSwitch, reasonSwitch, _, switchState =
        clientRequest("B1", "TERM-B1-INNER", "INNER", "cycle")
    check("client.internal_switching", okSwitch == true and reasonSwitch == "switching"
        and switchState ~= nil and switchState.busy == true
        and switchState.outer_open == false and switchState.inner_open == false
        and switchState.phase == "switching_to_inner", tostring(reasonSwitch))
    check("controller.switch_outputs_low",
        lastLevel("right") == 0 and lastLevel("left") == 0)

    local okBusy, reasonBusy, codeBusy =
        clientRequest("B1", "TERM-B1-OUTER-A", "OUTER_A", "cycle")
    check("client.busy_switch_denied", okBusy == false and codeBusy == "denied"
        and reasonBusy == "busy", tostring(reasonBusy))
    check("controller.busy_no_outputs_change",
        lastLevel("right") == 0 and lastLevel("left") == 0)

    fakeNow = fakeNow + 1500
    controller.tick(fakeNow)
    local cs = controller.getState()
    check("controller.inner_opens_and_latches", cs.phase == "inner_open"
        and cs.outer_open == false and cs.inner_open == true and cs.busy == false
        and lastLevel("right") == 0 and lastLevel("left") == 15)
    controller.tick(fakeNow + 1000000)
    check("controller.inner_never_times_out",
        lastLevel("left") == 15 and lastLevel("right") == 0
        and controller.getState().inner_open == true)

    local okUnknown, _, codeUnknown =
        clientRequest("B1", "TERM-UNKNOWN", "OUTER_A", "cycle")
    check("controller.unknown_terminal_silent", okUnknown == false
        and codeUnknown == "timeout", tostring(codeUnknown))
    check("controller.unknown_terminal_internal", handlerFailure == "unknown_terminal",
        tostring(handlerFailure))

    -- Replay of the same nonce is dropped without a second reply.
    local replayNonce = "standalone-replay-1"
    local replayReq = {
        protocol = "standalone_airlock_v1",
        type = "airlock_request",
        airlock_id = "B1",
        terminal_id = "TERM-B1-OUTER-A",
        action = "cycle",
        nonce = replayNonce,
    }
    local repliesBefore = countSentMessage("airlock_response")
    local first, whyFirst = controller.handleMessage(replayReq, 4321, fakeNow)
    check("controller.replay_first_accepted", first == true, tostring(whyFirst))
    check("controller.replay_switches_to_outer", controller.getState().busy == true
        and controller.getState().phase == "switching_to_outer")
    local second, whySecond = controller.handleMessage(replayReq, 4321, fakeNow)
    check("controller.replay_second_dropped", second == false and whySecond == "replay",
        tostring(whySecond))
    check("controller.replay_single_reply",
        countSentMessage("airlock_response") == repliesBefore + 1)
    check("audit.no_local_log_created", not fs.exists("/airlock_audit.log"))
end

---------------------------------------------------------------------------
-- latch switching path through client + controller timing
---------------------------------------------------------------------------

local function latchTests()
    deleteIfExists("/airlock_state.db")
    clearQueue()
    clearSent()
    clearRedstone()
    local controller = dofile("/system/airlock_controller.lua")
    local cfg = {
        protocol = "standalone_airlock_v1",
        airlock_id = "B1",
        channel = 3,
        outer_side = "right",
        inner_side = "left",
        equalize_ms = 1500,
        nonce_window_ms = 15000,
        stations = {
            ["TERM-B1-OUTER-A"] = "OUTER_A",
            ["TERM-B1-OUTER-B"] = "OUTER_B",
            ["TERM-B1-INNER"] = "INNER",
        },
    }
    local booted, bootErr = controller.boot(cfg)
    check("latch.controller_boots", booted == true, tostring(bootErr))

    local fakeNow = 200000
    bus.handler = function(message, replyChannel)
        if type(message) == "table" and message.type == "airlock_request" then
            controller.handleMessage(message, replyChannel, fakeNow)
        end
    end

    local okDenied, reasonDenied, codeDenied =
        clientRequest("B1", "TERM-B1-OUTER-A", "OUTER_A", "abort")
    check("latch.abort_not_available", okDenied == false and codeDenied == "denied"
        and reasonDenied == "station_not_allowed", tostring(reasonDenied))
    check("latch.outputs_low_after_denied", lastLevel("right") == 0 and lastLevel("left") == 0)

    local okCycle, reasonCycle, _, latchState =
        clientRequest("B1", "TERM-B1-OUTER-A", "OUTER_A", "cycle")
    check("latch.outer_started", okCycle == true and reasonCycle == "opened"
        and latchState ~= nil and latchState.outer_open == true and latchState.busy == false
        and lastLevel("right") == 15 and lastLevel("left") == 0, tostring(reasonCycle))
    fakeNow = fakeNow + 500000
    controller.tick(fakeNow)
    check("latch.outer_holds_long", controller.getState().phase == "outer_open"
        and lastLevel("right") == 15 and lastLevel("left") == 0)

    -- Terminal B (at the inner side) switches outer -> its own inner door.
    fakeNow = fakeNow + 1000
    local okSwitch, reasonSwitch, _, switchState =
        clientRequest("B1", "TERM-B1-OUTER-B", "OUTER_B", "cycle")
    check("latch.station_b_switch_started", okSwitch == true and reasonSwitch == "switching"
        and switchState ~= nil and switchState.busy == true
        and switchState.station == "OUTER_B"
        and lastLevel("right") == 0 and lastLevel("left") == 0, tostring(reasonSwitch))
    fakeNow = fakeNow + 1499
    controller.tick(fakeNow)
    check("latch.switch_delay_respected", controller.getState().phase == "switching_to_inner"
        and lastLevel("right") == 0 and lastLevel("left") == 0)
    fakeNow = fakeNow + 1
    controller.tick(fakeNow)
    local cs = controller.getState()
    check("latch.inner_latched", cs.phase == "inner_open" and cs.inner_open == true
        and cs.outer_open == false and cs.busy == false
        and lastLevel("left") == 15 and lastLevel("right") == 0)
    controller.tick(fakeNow + 500000)
    check("latch.inner_holds_long", lastLevel("left") == 15 and lastLevel("right") == 0)

    -- Terminal B again: inner is already its own side, so it just holds.
    fakeNow = fakeNow + 1000
    local okHoldB, reasonHoldB =
        clientRequest("B1", "TERM-B1-OUTER-B", "OUTER_B", "cycle")
    check("latch.station_b_holds_inner", okHoldB == true and reasonHoldB == "holding"
        and lastLevel("left") == 15 and lastLevel("right") == 0, tostring(reasonHoldB))

    -- Internal terminal toggles inner -> outer and latches outer.
    fakeNow = fakeNow + 1000
    local okBack, reasonBack = clientRequest("B1", "TERM-B1-INNER", "INNER", "cycle")
    check("latch.internal_switch_started", okBack == true and reasonBack == "switching"
        and controller.getState().phase == "switching_to_outer"
        and lastLevel("left") == 0 and lastLevel("right") == 0, tostring(reasonBack))
    fakeNow = fakeNow + 1500
    controller.tick(fakeNow)
    cs = controller.getState()
    check("latch.outer_relatched", cs.phase == "outer_open" and cs.outer_open == true
        and cs.inner_open == false and lastLevel("right") == 15 and lastLevel("left") == 0)
    check("audit.no_log_after_latch_tests", not fs.exists("/airlock_audit_strict.log"))
end

---------------------------------------------------------------------------
-- internal terminal hosts controller and runs its UI locally
---------------------------------------------------------------------------

local function internalModeTests()
    deleteIfExists("/airlock_state.db")
    clearQueue()
    clearSent()
    clearRedstone()
    local controller = dofile("/system/airlock_controller.lua")
    local booted, bootErr = controller.boot()
    check("internal.default_controller_boots", booted == true, tostring(bootErr))

    local fn, compileErr = loadfile("/tests/internal_startup.lua")
    check("internal.startup_compiles", type(fn) == "function", tostring(compileErr))
    local okTemplate, template = pcall(dofile, "/tests/internal_terminal_template.lua")
    check("internal.template_is_inner", okTemplate and type(template) == "table"
        and template.airlock_id == "B1" and template.terminal_id == "TERM-B1-INNER"
        and template.station == "INNER" and template.channel == 3)

    local fakeNow = 500000
    writeTerminalConfig("B1", "TERM-B1-INNER", "INNER", 3)
    local ui = dofile("/system/airlock_ui.lua")
    local function localRequest(action)
        return controller.localRequest("TERM-B1-INNER", action, fakeNow)
    end

    local okManual, reasonManual, codeManual = ui.perform("open_inner", localRequest)
    check("internal.manual_ui_action_removed", okManual == false and codeManual == "denied"
        and reasonManual == "station_not_allowed", tostring(reasonManual))
    check("internal.denied_outputs_low", lastLevel("right") == 0 and lastLevel("left") == 0)

    local okOpen, reasonOpen, _, openedState = ui.perform("cycle", localRequest)
    check("internal.fresh_cycle_opens_outer", okOpen == true and reasonOpen == "opened"
        and openedState ~= nil and openedState.outer_open == true
        and openedState.busy == false and openedState.station == "INNER"
        and lastLevel("right") == 15 and lastLevel("left") == 0, tostring(reasonOpen))
    controller.tick(fakeNow + 100000)
    check("internal.outer_stays_latched", controller.getState().outer_open == true
        and lastLevel("right") == 15 and lastLevel("left") == 0)

    local okSwitch, reasonSwitch, _, switchState = ui.perform("cycle", localRequest)
    check("internal.internal_alternates_inner", okSwitch == true and reasonSwitch == "switching"
        and switchState ~= nil and switchState.busy == true
        and lastLevel("right") == 0 and lastLevel("left") == 0, tostring(reasonSwitch))
    local okBusy, reasonBusy = ui.perform("cycle", localRequest)
    check("internal.local_busy_denied", okBusy == false and reasonBusy == "busy",
        tostring(reasonBusy))
    controller.tick(fakeNow + 1500)
    local cs = controller.getState()
    check("internal.inner_latched", cs.phase == "inner_open" and cs.inner_open == true
        and cs.busy == false and lastLevel("left") == 15 and lastLevel("right") == 0)
    controller.tick(fakeNow + 1000000)
    check("internal.inner_stays_latched", lastLevel("left") == 15 and lastLevel("right") == 0)

    local okUnknown, reasonUnknown, codeUnknown =
        controller.localRequest("TERM-NOT-ME", "cycle", fakeNow)
    check("internal.local_unknown_terminal_rejected", okUnknown == false
        and reasonUnknown == "unknown_terminal" and codeUnknown == "request",
        tostring(reasonUnknown))
end

---------------------------------------------------------------------------
-- latch state persistence across controller / internal-terminal restarts
---------------------------------------------------------------------------

local function statePersistenceTests()
    deleteIfExists("/airlock_state.db")
    clearQueue()
    clearSent()
    clearRedstone()
    local cfg = {
        protocol = "standalone_airlock_v1",
        airlock_id = "B1",
        channel = 3,
        outer_side = "right",
        inner_side = "left",
        equalize_ms = 60000,
        nonce_window_ms = 15000,
        state_file = "/airlock_state.db",
        stations = {
            ["TERM-B1-OUTER-A"] = "OUTER_A",
            ["TERM-B1-INNER"] = "INNER",
        },
    }
    local controller = dofile("/system/airlock_controller.lua")
    local booted, bootErr = controller.boot(cfg)
    check("persist.controller_boots", booted == true, tostring(bootErr))

    local now = os.epoch("utc")
    local okOpen, reasonOpen = controller.localRequest("TERM-B1-INNER", "cycle", now)
    check("persist.outer_opened", okOpen == true and reasonOpen == "opened",
        tostring(reasonOpen))
    local saved = textutils.unserialize(readFile("/airlock_state.db") or "")
    check("persist.state_file_latch",
        type(saved) == "table" and saved.version == 3 and saved.outerOpen == true
        and saved.innerOpen == false and saved.last_target == "outer"
        and saved.pending == nil)

    -- Reboot while outer is latched: outer stays open and never times out.
    clearRedstone()
    local rebooted = dofile("/system/airlock_controller.lua")
    local booted2, bootErr2 = rebooted.boot(cfg)
    check("persist.reboot_boots", booted2 == true, tostring(bootErr2))
    local rs = rebooted.getState()
    check("persist.reboot_restores_outer_latch", rs ~= nil and rs.outer_open == true
        and rs.inner_open == false and rs.busy == false and rs.phase == "outer_open",
        rs and rs.phase or "nil")
    check("persist.reboot_reapplies_outer_output", lastLevel("right") == 15 and lastLevel("left") == 0)
    rebooted.tick(now + 1000000)
    check("persist.reboot_latch_no_timeout", rebooted.getState().outer_open == true
        and lastLevel("right") == 15 and lastLevel("left") == 0)

    -- Switch to inner: both outputs closed while pending; reboot during the
    -- pending delay and verify it resumes then latches inner open.
    local switchNow = os.epoch("utc")
    local okSwitch, reasonSwitch = rebooted.localRequest("TERM-B1-INNER", "cycle", switchNow)
    check("persist.switch_started", okSwitch == true and reasonSwitch == "switching"
        and rebooted.getState().busy == true and lastLevel("right") == 0
        and lastLevel("left") == 0, tostring(reasonSwitch))
    local savedPending = textutils.unserialize(readFile("/airlock_state.db") or "")
    check("persist.pending_state_saved", type(savedPending) == "table"
        and type(savedPending.pending) == "table" and savedPending.pending.target == "inner"
        and savedPending.outerOpen == false and savedPending.innerOpen == false)
    clearRedstone()
    local rebootedPending = dofile("/system/airlock_controller.lua")
    local booted3, bootErr3 = rebootedPending.boot(cfg)
    check("persist.pending_reboot_boots", booted3 == true, tostring(bootErr3))
    local ps = rebootedPending.getState()
    check("persist.pending_reboot_restores_wait", ps.busy == true
        and ps.phase == "switching_to_inner" and ps.outer_open == false
        and ps.inner_open == false and lastLevel("right") == 0 and lastLevel("left") == 0,
        ps.phase)
    rebootedPending.tick(switchNow + 60000)
    ps = rebootedPending.getState()
    check("persist.pending_finishes_inner_latch", ps.busy == false
        and ps.phase == "inner_open" and ps.inner_open == true and ps.outer_open == false
        and lastLevel("left") == 15 and lastLevel("right") == 0, ps.phase)
    clearRedstone()
    local rebootedInner = dofile("/system/airlock_controller.lua")
    check("persist.inner_reboot_boots", rebootedInner.boot(cfg) == true)
    local is = rebootedInner.getState()
    check("persist.reboot_restores_inner_latch", is.inner_open == true
        and is.outer_open == false and is.busy == false and is.phase == "inner_open"
        and lastLevel("left") == 15 and lastLevel("right") == 0)
    rebootedInner.tick(switchNow + 1000000)
    check("persist.inner_latch_no_timeout", lastLevel("left") == 15 and lastLevel("right") == 0)

    -- A pending switch whose deadline elapsed while off finishes immediately on boot.
    local pendingNow = os.epoch("utc")
    local okNext = rebootedInner.localRequest("TERM-B1-INNER", "cycle", pendingNow)
    check("persist.pending_outer_started", okNext == true and rebootedInner.getState().busy == true)
    local expiredReboot = dofile("/system/airlock_controller.lua")
    local okExpired = expiredReboot.boot(cfg)
    -- Force the saved deadline into the past before booting one more instance.
    local pdata = textutils.unserialize(readFile("/airlock_state.db") or "")
    if type(pdata) == "table" and type(pdata.pending) == "table" then
        pdata.pending.untilAt = 0
        writeFile("/airlock_state.db", textutils.serialize(pdata))
        local expiredController = dofile("/system/airlock_controller.lua")
        local bootedExpired = expiredController.boot(cfg)
        local es = expiredController.getState()
        check("persist.expired_pending_opens_target", okExpired == true and bootedExpired == true
            and es.busy == false and es.phase == "outer_open" and es.outer_open == true
            and lastLevel("right") == 15 and lastLevel("left") == 0, tostring(es.phase))
    else
        check("persist.expired_pending_opens_target", false, "saved pending missing")
    end

    -- Old version state / corrupt / conflicting state fail closed.
    writeFile("/airlock_state.db", textutils.serialize({
        version = 1, outerOpen = true, innerOpen = false, phase = "manual_outer_open",
    }))
    clearRedstone()
    local legacy = dofile("/system/airlock_controller.lua")
    local legacyBooted = legacy.boot(cfg)
    local ls = legacy.getState()
    check("persist.old_version_fails_closed", legacyBooted == true
        and ls.phase == "idle" and ls.outer_open == false and ls.inner_open == false
        and lastLevel("right") == 0 and lastLevel("left") == 0)
    writeFile("/airlock_state.db", "this is not valid serialized lua {{{")
    local bad = dofile("/system/airlock_controller.lua")
    local badBooted, badErr = bad.boot(cfg)
    local bs = bad.getState()
    check("persist.corrupt_file_fails_closed", badBooted == true and bs.phase == "idle"
        and bs.outer_open == false and bs.inner_open == false, tostring(badErr))
    writeFile("/airlock_state.db", textutils.serialize({
        version = 3, outerOpen = true, innerOpen = true, phase = "outer_open",
    }))
    local conflict = dofile("/system/airlock_controller.lua")
    check("persist.conflict_boots", conflict.boot(cfg) == true)
    local cf = conflict.getState()
    check("persist.conflicting_state_fails_closed", cf.outer_open == false
        and cf.inner_open == false and cf.phase == "idle")
end

---------------------------------------------------------------------------
-- bad menu input / action errors must not exit the UI or stop controller
---------------------------------------------------------------------------

local function uiInputTests()
    deleteIfExists("/airlock_state.db")
    writeTerminalConfig("B1", "TERM-B1-INNER", "INNER", 3)
    local realWrite, realSleep, realTerm, realPrint = write, sleep, term, print
    local enterKey = keys and (keys.enter or keys.numPadEnter) or 28
    local function pushLine(text)
        for i = 1, #text do
            eventQueue[#eventQueue + 1] = { "char", text:sub(i, i) }
        end
        eventQueue[#eventQueue + 1] = { "key", enterKey }
    end
    local function pushAnyKey()
        eventQueue[#eventQueue + 1] = { "key", 30 }
    end
    local function pushTerminate()
        eventQueue[#eventQueue + 1] = { "terminate" }
    end

    local outputs = {}
    local called = 0
    local lastAction = nil
    clearQueue()
    -- Native terminate cancels on "no"; then any single key triggers Cycle;
    -- a later terminate with "YES" exits.
    pushTerminate()
    pushLine("no")
    pushAnyKey()
    pushTerminate()
    pushLine("YES")
    local ok, err = pcall(function()
        write = function(text) outputs[#outputs + 1] = tostring(text or "") end
        sleep = function(seconds) end
        term = {
            clear = function() end,
            setCursorPos = function() end,
        }
        print = function(text) outputs[#outputs + 1] = tostring(text or "") end
        local ui = dofile("/system/airlock_ui.lua")
        ui.run(function(action)
            called = called + 1
            lastAction = action
            return true, "opened", nil, {
                outer_open = true, inner_open = false, phase = "outer_open", busy = false,
            }
        end)
    end)
    write, sleep, term, print = realWrite, realSleep, realTerm, realPrint
    local text = table.concat(outputs, "\n")
    check("ui.any_key_triggers_cycle", ok == true and err == nil
        and #eventQueue == 0 and called == 1 and lastAction == "cycle",
        tostring(err) .. " remaining=" .. tostring(#eventQueue) .. " called=" .. tostring(called))
    check("ui.any_key_prompt_and_result",
        text:find("Press any key to cycle...", 1, true) ~= nil
        and text:find("[OK] opened", 1, true) ~= nil, text)
    check("ui.no_exit_option_in_menu", text:find("Exit to shell", 1, true) == nil)
    check("ui.success_auto_returns_without_enter",
        text:find("Returning to the menu in 2 seconds...", 1, true) ~= nil, text)
    check("ui.terminate_requires_confirmation",
        text:find("[!] Termination requested (Ctrl+T).", 1, true) ~= nil
        and text:find("Type YES to confirm", 1, true) ~= nil
        and text:find("Termination cancelled", 1, true) ~= nil, text)

    -- Runtime error from the action itself is caught and redisplays the menu.
    outputs = {}
    called = 0
    clearQueue()
    pushAnyKey()
    pushAnyKey() -- any key dismisses the error
    pushTerminate()
    pushLine("YES")
    local ok2, err2 = pcall(function()
        write = function(text) outputs[#outputs + 1] = tostring(text or "") end
        sleep = function(seconds) end
        term = { clear = function() end, setCursorPos = function() end }
        print = function(text) outputs[#outputs + 1] = tostring(text or "") end
        local ui = dofile("/system/airlock_ui.lua")
        ui.run(function(action)
            called = called + 1
            error("simulated action failure")
        end)
    end)
    write, sleep, term, print = realWrite, realSleep, realTerm, realPrint
    local text2 = table.concat(outputs, "\n")
    check("ui.action_error_does_not_exit", ok2 == true and err2 == nil
        and #eventQueue == 0 and called == 1, tostring(err2))
    check("ui.action_error_reported_and_menu_kept",
        text2:find("simulated action failure", 1, true) ~= nil
        and text2:find("menu will stay open", 1, true) ~= nil, text2)
end

---------------------------------------------------------------------------
-- multiple standalone airlocks on one wired network / one shared channel
---------------------------------------------------------------------------

local function multiAirlockTests()
    deleteIfExists("/airlock_state.db")
    deleteIfExists("/airlock_state_b2.db")
    clearQueue()
    clearSent()
    clearRedstone()
    local controllerB1 = dofile("/system/airlock_controller.lua")
    local okB1, errB1 = controllerB1.boot()
    check("multi.b1_boots", okB1 == true, tostring(errB1))
    local controllerB2 = dofile("/system/airlock_controller.lua")
    local okB2, errB2 = controllerB2.boot({
        protocol = "standalone_airlock_v1",
        airlock_id = "B2",
        channel = 3,
        outer_side = "top",
        inner_side = "bottom",
        equalize_ms = 1500,
        nonce_window_ms = 15000,
        state_file = "/airlock_state_b2.db",
        stations = {
            ["TERM-B2-OUTER-A"] = "OUTER_A",
            ["TERM-B2-OUTER-B"] = "OUTER_B",
            ["TERM-B2-INNER"] = "INNER",
        },
    })
    check("multi.b2_boots", okB2 == true, tostring(errB2))

    local fakeNow = 300000
    local controllers = { controllerB1, controllerB2 }
    bus.handler = function(message, replyChannel)
        if type(message) == "table" and message.type == "airlock_request" then
            for _, ctrl in ipairs(controllers) do
                ctrl.handleMessage(message, replyChannel, fakeNow)
            end
        end
    end

    local ok, reason, code, state =
        clientRequest("B2", "TERM-B2-OUTER-A", "OUTER_A", "cycle")
    check("multi.b2_outer_latched", ok == true and reason == "opened" and state ~= nil
        and state.airlock_id == "B2" and state.outer_open == true and state.busy == false,
        tostring(reason) .. "/" .. tostring(code))
    check("multi.b2_outputs_isolated",
        lastLevel("top") == 15 and lastLevel("bottom") == 0
        and lastLevel("right") == 0 and lastLevel("left") == 0,
        tostring(lastLevel("top")) .. "/" .. tostring(lastLevel("bottom"))
        .. "/" .. tostring(lastLevel("right")) .. "/" .. tostring(lastLevel("left")))
    controllerB2.tick(fakeNow + 100000)
    check("multi.b2_latch_holds", lastLevel("top") == 15 and lastLevel("bottom") == 0
        and controllerB1.getState().phase == "idle")

    -- Wrong airlock_id is dropped by the other controller with no reply.
    local cross = {
        protocol = "standalone_airlock_v1",
        type = "airlock_request",
        airlock_id = "B1",
        terminal_id = "TERM-B2-OUTER-A",
        action = "cycle",
        nonce = "multi-cross-1",
    }
    local crossHandled, crossWhy = controllerB2.handleMessage(cross, 4321, fakeNow)
    check("multi.wrong_airlock_dropped", crossHandled == false
        and crossWhy == "airlock_mismatch", tostring(crossWhy))
    check("multi.cross_no_state_change", controllerB2.getState().outer_open == true)

    -- B2 internal UI switches outer -> inner and latches inner.
    writeTerminalConfig("B2", "TERM-B2-INNER", "INNER", 3)
    clearQueue()
    local ui = dofile("/system/airlock_ui.lua")
    local okUi, reasonUi = ui.perform("cycle")
    check("multi.b2_ui_switches", okUi == true and reasonUi == "switching"
        and controllerB2.getState().phase == "switching_to_inner"
        and lastLevel("top") == 0 and lastLevel("bottom") == 0, tostring(reasonUi))
    fakeNow = fakeNow + 100000 + 1500
    controllerB2.tick(fakeNow)
    check("multi.b2_inner_latched", controllerB2.getState().phase == "inner_open"
        and lastLevel("bottom") == 15 and lastLevel("top") == 0)
    controllerB2.tick(fakeNow + 100000)
    check("multi.b2_latch_holds_inner", lastLevel("bottom") == 15 and lastLevel("top") == 0)
    check("multi.b1_still_idle", controllerB1.getState().phase == "idle"
        and lastLevel("right") == 0 and lastLevel("left") == 0)
    check("audit.no_log_created_multi",
        not fs.exists("/airlock_audit.log") and not fs.exists("/airlock_audit_b2.log"))
end

---------------------------------------------------------------------------
-- run
---------------------------------------------------------------------------

print("STANDALONE AIRLOCK OFFLINE SUITE")

ensureDir("/system")
stateTests()
controllerTests()
latchTests()
internalModeTests()
statePersistenceTests()
uiInputTests()
multiAirlockTests()

print("OFFLINE_PASS " .. tostring(pass))
print("OFFLINE_FAIL " .. tostring(fail))
print("OFFLINE_RESULT pass=" .. tostring(pass) .. " fail=" .. tostring(fail))
print("TEST_DONE")
