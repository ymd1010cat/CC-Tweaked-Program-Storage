-- airlock_controller.lua -- standalone airlock controller (no Sentinel).
-- Deploy: /system/airlock_controller.lua on the controller computer.
--
-- Unlike the Sentinel edition this controller needs no PSK, terminal_keys.db,
-- users.db, auth server or audit server, and has NO permission system or role
-- groups. It owns the two redstone outputs and the two-door interlock and
-- accepts plain airlock_request packets on a wired modem. Each terminal_id in
-- /airlock_config.lua is mapped directly to a station; every configured
-- terminal may use every action of its station.
--
-- This standalone edition writes no audit at all: no Sentinel audit server,
-- no audit queue and no local controller log.
--
-- Requests are namespaced by airlock_id, so several standalone airlocks (each
-- with its own controller) can share one wired network and even one channel.

local M = {}

local CONFIG_PATH = "/airlock_config.lua"
local STATE_PATH = "/system/airlock_state.lua"
local DEFAULT_STATE_FILE = "/airlock_state.db"
local VALID_SIDES = {
    top = true, bottom = true, left = true,
    right = true, front = true, back = true,
}

local stateLib = nil
local state = nil
local cfg = nil
local modemSide = nil
local seenNonces = {}

local function nowMs()
    return os.epoch("utc")
end

local function isFilledString(value)
    return type(value) == "string" and value ~= ""
end

local function findWiredModem()
    if type(peripheral) ~= "table" or type(peripheral.getNames) ~= "function" then
        return nil, "no peripheral API"
    end
    local okNames, names = pcall(peripheral.getNames)
    if not okNames or type(names) ~= "table" then return nil, "cannot list peripherals" end
    table.sort(names)
    local sawModem = false
    for i = 1, #names do
        local name = names[i]
        local okType, kind = pcall(peripheral.getType, name)
        if okType and kind == "modem" then
            sawModem = true
            local okW, wireless = pcall(peripheral.call, name, "isWireless")
            if okW and wireless ~= true then return name end
        end
    end
    if sawModem then return nil, "wireless modem" end
    return nil, "no modem"
end

local function pruneNonces(now)
    local window = cfg.nonce_window_ms or 15000
    for terminalId, map in pairs(seenNonces) do
        for nonce, expiresAt in pairs(map) do
            if expiresAt <= now then map[nonce] = nil end
        end
        if next(map) == nil then seenNonces[terminalId] = nil end
    end
    return window
end

local function loadSavedState()
    local path = cfg.state_file
    if type(path) ~= "string" or path == "" or not fs.exists(path) then return nil end
    local handle = fs.open(path, "r")
    if not handle then return nil end
    local text = handle.readAll()
    handle.close()
    if type(text) ~= "string" or text == "" then return nil end
    local ok, data = pcall(textutils.unserialize, text)
    if not ok or type(data) ~= "table" then return nil end
    return data
end

local function saveState()
    if not cfg or not state or not stateLib or type(stateLib.serialize) ~= "function" then
        return false
    end
    local ok, text = pcall(textutils.serialize, stateLib.serialize(state))
    if not ok or type(text) ~= "string" then return false end
    local path = cfg.state_file
    local tmp = path .. ".tmp"
    local handle = fs.open(tmp, "w")
    if not handle then return false end
    local wrote = pcall(function() handle.write(text) end)
    pcall(function() handle.close() end)
    if not wrote then return false end
    if fs.exists(path) then pcall(fs.delete, path) end
    local moved = pcall(fs.move, tmp, path)
    if not moved then
        -- Fall back to a direct write if move is unavailable on this filesystem.
        local target = fs.open(path, "w")
        if not target then return false end
        pcall(function() target.write(text) end)
        pcall(function() target.close() end)
        if fs.exists(tmp) then pcall(fs.delete, tmp) end
    end
    return fs.exists(path)
end

local function sendReply(replyChannel, message)
    if type(replyChannel) ~= "number" or not modemSide then return false end
    local ok = pcall(peripheral.call, modemSide, "transmit",
        replyChannel, replyChannel, message)
    return ok == true
end

--- Drive the redstone outputs from the current state. Safe to call often.
function M.applyOutputs()
    if not state or not cfg then return false end
    if type(redstone) ~= "table" or type(redstone.setOutput) ~= "function" then
        return false
    end
    -- CC:Tweaked's redstone.setOutput(side, on) takes a BOOLEAN (`true` emits
    -- signal strength 15). Passing 15/0 works only on some emulators and
    -- raises "boolean expected, got number" on CraftOS in-game.
    local okOuter = pcall(redstone.setOutput, cfg.outer_side, state.outerOpen == true)
    local okInner = pcall(redstone.setOutput, cfg.inner_side, state.innerOpen == true)
    return okOuter and okInner
end

--- Advance time-based transitions (cycle timers). Returns true if outputs changed.
function M.tick(now)
    if not state or not stateLib then return false end
    now = tonumber(now) or nowMs()
    local changed = stateLib.tick(state, now)
    if changed then
        saveState()
        M.applyOutputs()
    end
    return changed
end

--- Boot from /airlock_config.lua (or an override table used by tests).
function M.boot(overrideCfg)
    local okCfg, loaded
    if overrideCfg ~= nil then
        okCfg, loaded = true, overrideCfg
    else
        okCfg, loaded = pcall(dofile, CONFIG_PATH)
    end
    if not okCfg or type(loaded) ~= "table" then
        return false, "cannot load " .. CONFIG_PATH
    end

    local okState, sl = pcall(dofile, STATE_PATH)
    if not okState or type(sl) ~= "table" or type(sl.new) ~= "function" then
        return false, "cannot load " .. STATE_PATH
    end
    local side, why = findWiredModem()
    if not side then return false, why end

    local outerSide = loaded.outer_side or "right"
    local innerSide = loaded.inner_side or "left"
    if outerSide == innerSide then return false, "door sides must differ" end
    if not VALID_SIDES[outerSide] then
        return false, "invalid outer_side: " .. tostring(outerSide)
    end
    if not VALID_SIDES[innerSide] then
        return false, "invalid inner_side: " .. tostring(innerSide)
    end
    local airlockId = loaded.airlock_id
    if type(airlockId) ~= "string" or airlockId == ""
        or airlockId:find("[^%w_%-]") then
        return false, "invalid airlock_id"
    end
    local stations = {}
    if type(loaded.stations) ~= "table" then return false, "missing stations" end
    for terminalId, entry in pairs(loaded.stations) do
        if type(terminalId) ~= "string" or terminalId == ""
            or terminalId:find("[%c|]") or #terminalId > 64 then
            return false, "invalid stations"
        end
        -- Only the station matters. A table entry with a leftover `role` or
        -- any permission-related field is still tolerated, but the role is
        -- ignored and never checked.
        local station = type(entry) == "table" and entry.station or entry
        if station ~= "OUTER_A" and station ~= "OUTER_B" and station ~= "INNER" then
            return false, "invalid station name"
        end
        stations[terminalId] = station
    end

    local channel = tonumber(loaded.channel)
    if channel == nil then channel = 3 end
    local stateFile = loaded.state_file
    if type(stateFile) ~= "string" or stateFile == "" then
        stateFile = DEFAULT_STATE_FILE
    end

    cfg = {
        protocol = loaded.protocol or "standalone_airlock_v1",
        airlock_id = airlockId,
        channel = channel,
        outer_side = outerSide,
        inner_side = innerSide,
        equalize_ms = loaded.equalize_ms,
        nonce_window_ms = tonumber(loaded.nonce_window_ms) or 15000,
        stations = stations,
        station_targets = type(loaded.station_targets) == "table" and loaded.station_targets or nil,
        state_file = stateFile,
    }
    stateLib = sl
    state = sl.new(cfg)
    modemSide = side
    seenNonces = {}

    -- Restore the last commanded door state across controller/computer restarts.
    -- A missing/corrupt file simply starts from both doors closed.
    local saved = loadSavedState()
    if saved and type(sl.restore) == "function" then
        local restored = pcall(sl.restore, state, saved, nowMs())
        if not restored then state = sl.new(cfg) end
    end
    if not pcall(peripheral.call, modemSide, "open", cfg.channel) then
        return false, "cannot open airlock channel"
    end
    if not M.applyOutputs() then
        return false, "redstone output failed (redstone API unavailable or side invalid)"
    end
    saveState()
    return true, nil
end

--- State snapshot for diagnostics / tests.
function M.getState()
    if not state then return nil end
    return stateLib.snapshot(state)
end

--- Handle one decoded airlock_request. Returns true when a response was sent
--- (including denied responses), false plus an internal reason otherwise.
--- `now` is optional (milliseconds) for deterministic tests.
function M.handleMessage(message, replyChannel, now)
    if not state then return false, "not booted" end
    if type(message) ~= "table" then return false, "malformed" end
    if message.protocol ~= cfg.protocol or message.type ~= "airlock_request" then
        return false, "type"
    end
    if message.airlock_id ~= cfg.airlock_id then
        return false, "airlock_mismatch"
    end
    local terminalId = message.terminal_id
    local action = message.action
    local nonce = message.nonce
    if not isFilledString(terminalId) or not isFilledString(action)
        or not isFilledString(nonce) or #nonce > 128 then
        return false, "malformed"
    end
    local station = cfg.stations[terminalId]
    if type(station) ~= "string" then
        return false, "unknown_terminal"
    end

    now = tonumber(now) or nowMs()
    local window = pruneNonces(now)
    seenNonces[terminalId] = seenNonces[terminalId] or {}
    if seenNonces[terminalId][nonce] ~= nil then
        return false, "replay"
    end
    seenNonces[terminalId][nonce] = now + window

    M.tick(now)

    local ok, reason, snap = stateLib.request(state, station, action, now)
    M.applyOutputs()
    if ok then saveState() end

    local response = {
        protocol = cfg.protocol,
        type = "airlock_response",
        airlock_id = cfg.airlock_id,
        terminal_id = terminalId,
        nonce_c = nonce,
        ok = ok,
        reason = reason,
        outer_open = snap.outer_open,
        inner_open = snap.inner_open,
        phase = snap.phase,
        busy = snap.busy,
        station = station,
    }
    if not sendReply(replyChannel, response) then return false, "reply" end
    return true, reason
end

--- Handle an action from a UI running on this same computer (the internal
--- terminal that hosts the controller). No modem round trip and no nonce are
--- involved; the terminal_id is still looked up in `stations` so the local
--- panel can only use its own configured station's actions.
-- Returns ok, reason, code, state (same shape as airlockClient.request).
function M.localRequest(terminalId, action, now)
    if not state then return false, "not booted", "request", nil end
    if not isFilledString(terminalId) or not isFilledString(action) then
        return false, "invalid airlock request", "request", nil
    end
    local station = cfg.stations[terminalId]
    if type(station) ~= "string" then
        return false, "unknown_terminal", "request", nil
    end
    now = tonumber(now) or nowMs()
    M.tick(now)
    local ok, reason, snap = stateLib.request(state, station, action, now)
    local applied = M.applyOutputs()
    if ok then saveState() end
    if type(snap) == "table" then
        snap.station = station
        snap.airlock_id = cfg.airlock_id
    end
    if not applied then
        return false, "redstone output failed", "output", snap
    end
    return ok, reason, (not ok) and "denied" or nil, snap
end

--- Main loop. A boot failure locks the machine instead of dropping to a shell.
--- Ctrl+T is not blocked in this standalone edition: an operator can stop the
--- controller and return to the CraftOS shell for maintenance.
-- Pass alreadyBooted=true when the caller has already run M.boot() (the
-- combined internal-terminal startup does this before starting parallel UI).
function M.run(alreadyBooted)
    if alreadyBooted ~= true then
        local ok, err = M.boot()
        if not ok then
            print("FATAL: airlock controller: " .. tostring(err))
            while true do os.sleep(100) end
        end
    end

    local interval = 0.05
    local timer = os.startTimer(interval)
    while true do
        -- Raw events: the internal UI owns the Ctrl+T terminate confirmation;
        -- the service must keep running while that prompt is open.
        local event, a, b, c, d = os.pullEventRaw()
        local now = nowMs()
        M.tick(now)
        if event == "terminate" then
            -- Ignore here. The UI handles confirmation and exits this whole
            -- parallel startup only after the user confirms.
        elseif event == "timer" and a == timer then
            timer = os.startTimer(interval)
        elseif event == "modem_message" and b == cfg.channel and type(d) == "table" then
            if d.protocol == cfg.protocol and d.type == "airlock_request" then
                M.handleMessage(d, c, now)
            end
        end
    end
end

return M
