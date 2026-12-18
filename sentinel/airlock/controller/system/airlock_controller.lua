-- airlock_controller.lua -- Sentinel airlock controller service.
-- Deploy: /system/airlock_controller.lua on the controller computer.
--
-- The controller owns the two redstone outputs (outer / inner door) and the
-- two-door interlock. It accepts signed airlock_request packets from the three
-- registered control terminals (OUTER_A, OUTER_B, INNER) on the wired modem.
-- Every accepted terminal is mapped to its station in
-- /auth/airlock_config.lua; unknown terminals get no reply.
--
-- Authorization is re-checked here, not trusted from the wire:
--   * request signature must verify with the terminal key in terminal_keys.db
--   * claimed role must equal the role stored in the local /auth/users.db copy
--   * that stored role must satisfy the minimum role for this action from
--     cfg.permissions[action], falling back to cfg.require_role
-- Replay of a nonce inside the replay window is dropped without replying.
--
-- Audit is NOT written here. The three Sentinel terminals log the outcome with
-- their own PSK, username and role through /system/audit.lua to the Sentinel
-- audit server (channel 2), so the audit log shows the actual control station.

local M = {}

local CONFIG_PATH = "/auth/airlock_config.lua"
local STATE_PATH = "/system/airlock_state.lua"
local CRYPTO_PATH = "/auth/server_crypto.lua"
local POLICY_PATH = "/auth/role_policy.lua"
local USERS_DB_PATH = "/auth/users.db"

local stateLib = nil
local crypto = nil
local rolePolicy = nil
local state = nil
local cfg = nil
local modemSide = nil
local seenNonces = {}

local function nowMs()
    return os.epoch("utc")
end

local function readFile(path)
    if not fs.exists(path) then return nil end
    local handle = fs.open(path, "r")
    if not handle then return nil end
    local text = handle.readAll()
    handle.close()
    return text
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

-- Returns the stored role for a user, or nil plus a reason. The controller is
-- given a copy of the auth server's /auth/users.db just like the audit server;
-- a missing or unreadable database fails closed.
local function storedRole(username)
    local text = readFile(USERS_DB_PATH)
    if type(text) ~= "string" or text == "" then
        return nil, "users_db_unavailable"
    end
    local ok, users = pcall(textutils.unserialize, text)
    if not ok or type(users) ~= "table" then
        return nil, "users_db_unavailable"
    end
    local record = users[username]
    if type(record) ~= "table" then
        return nil, "unknown_user"
    end
    local role = rolePolicy.normalize(record.role)
    if not role then
        return nil, "unknown_stored_role"
    end
    return role
end

local function requiredRoleFor(action)
    local permissions = cfg.permissions
    if type(permissions) == "table" and permissions[action] ~= nil then
        return permissions[action]
    end
    return cfg.require_role or "operator"
end

local function authorizeRole(username, claimedRole, action)
    local claimed = rolePolicy.normalize(claimedRole)
    if not claimed then return false, "role" end
    local real = storedRole(username)
    if not real then return false, "role" end
    if real ~= claimed then return false, "role" end
    -- A valid session whose role is simply below this action's threshold is
    -- "insufficient_role", not a revoked identity. The terminal keeps the
    -- session and logs the denial with its real role.
    if not rolePolicy.allows(real, requiredRoleFor(action)) then
        return false, "insufficient_role"
    end
    return true, real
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

local function sendReply(replyChannel, message)
    if type(replyChannel) ~= "number" or not modemSide then return false end
    -- Like the auth server: the reply is sent on the terminal's random reply
    -- channel, and the senderReply field repeats it.
    local ok = pcall(peripheral.call, modemSide, "transmit",
        replyChannel, replyChannel, message)
    return ok == true
end

--- Drive the redstone outputs from the current state. Safe to call often.
function M.applyOutputs()
    if not state or not cfg then return false end
    local okOuter = pcall(redstone.setOutput, cfg.outer_side, state.outerOpen and 15 or 0)
    local okInner = pcall(redstone.setOutput, cfg.inner_side, state.innerOpen and 15 or 0)
    return okOuter and okInner
end

--- Advance time-based transitions (cycle timers). Returns true if outputs
--- changed. Tests may pass an explicit timestamp for deterministic cycles.
function M.tick(now)
    if not state or not stateLib then return false end
    now = tonumber(now) or nowMs()
    local changed = stateLib.tick(state, now)
    if changed then M.applyOutputs() end
    return changed
end

--- Boot the controller from /auth/airlock_config.lua. Returns true or
--- false plus a reason. Also used by the offline suite with injected globals.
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
    local okCrypto, c = pcall(dofile, CRYPTO_PATH)
    if not okCrypto or type(c) ~= "table" or type(c.verify) ~= "function"
        or type(c.sign) ~= "function" then
        return false, "cannot load " .. CRYPTO_PATH
    end
    local okPolicy, p = pcall(dofile, POLICY_PATH)
    if not okPolicy or type(p) ~= "table" or type(p.normalize) ~= "function"
        or type(p.allows) ~= "function" then
        return false, "cannot load " .. POLICY_PATH
    end

    local side, why = findWiredModem()
    if not side then return false, why end

    local outerSide = loaded.outer_side or "right"
    local innerSide = loaded.inner_side or "left"
    if outerSide == innerSide then return false, "door sides must differ" end
    local airlockId = loaded.airlock_id
    if type(airlockId) ~= "string" or airlockId == ""
        or airlockId:find("[^%w_%-]") then
        return false, "invalid airlock_id"
    end
    local requireRole = loaded.require_role or "operator"
    requireRole = p.normalize(requireRole)
    if not requireRole then return false, "invalid require_role" end
    local permissions = {}
    if loaded.permissions ~= nil then
        if type(loaded.permissions) ~= "table" then
            return false, "invalid permissions"
        end
        for action, role in pairs(loaded.permissions) do
            local normalized = type(action) == "string" and p.normalize(role) or nil
            if not normalized then return false, "invalid permissions" end
            permissions[action] = normalized
        end
    end

    cfg = {
        protocol = loaded.protocol or "sentinel_airlock_v2",
        airlock_id = airlockId,
        channel = tonumber(loaded.channel) or 3,
        outer_side = outerSide,
        inner_side = innerSide,
        outer_hold_ms = loaded.outer_hold_ms,
        inner_hold_ms = loaded.inner_hold_ms,
        equalize_ms = loaded.equalize_ms,
        require_role = requireRole,
        permissions = permissions,
        nonce_window_ms = tonumber(loaded.nonce_window_ms) or 15000,
        stations = type(loaded.stations) == "table" and loaded.stations or {},
    }
    stateLib = sl
    crypto = c
    rolePolicy = p
    state = sl.new(cfg)
    modemSide = side
    seenNonces = {}

    if not pcall(peripheral.call, modemSide, "open", cfg.channel) then
        return false, "cannot open airlock channel"
    end
    M.applyOutputs()
    return true, nil
end

--- State snapshot for diagnostics / tests.
function M.getState()
    if not state then return nil end
    return stateLib.snapshot(state)
end

--- Handle one decoded airlock_request. Returns true when a signed response was
--- sent (including denied responses), false plus an internal reason otherwise.
--- `now` is optional (milliseconds) for deterministic tests.
function M.handleMessage(message, replyChannel, now)
    if not state then return false, "not booted" end
    if type(message) ~= "table" then return false, "malformed" end
    if message.protocol ~= cfg.protocol or message.type ~= "airlock_request" then
        return false, "type"
    end
    if message.airlock_id ~= cfg.airlock_id then
        -- Another airlock's traffic on a shared channel: not ours, stay silent.
        return false, "airlock_mismatch"
    end
    local terminalId = message.terminal_id
    local username = message.username
    local role = message.role
    local action = message.action
    local nonce = message.nonce
    if not isFilledString(terminalId) or not isFilledString(username)
        or not isFilledString(role) or not isFilledString(action)
        or not isFilledString(nonce) or type(message.sig) ~= "string" then
        return false, "malformed"
    end

    local station = cfg.stations[terminalId]
    if type(station) ~= "string" or station == "" then
        return false, "unknown_terminal"
    end

    local signedRequest = cfg.airlock_id .. "|" .. terminalId .. "|" .. username
        .. "|" .. role .. "|" .. action .. "|" .. nonce
    local okVerify, valid = pcall(crypto.verify, terminalId, signedRequest, message.sig)
    if not okVerify or valid ~= true then return false, "signature" end

    now = tonumber(now) or nowMs()
    local window = pruneNonces(now)
    seenNonces[terminalId] = seenNonces[terminalId] or {}
    if seenNonces[terminalId][nonce] ~= nil then
        return false, "replay"
    end
    seenNonces[terminalId][nonce] = now + window

    M.tick(now)

    local ok, reason, snap
    local roleOk, roleWhy = authorizeRole(username, role, action)
    if not roleOk then
        ok = false
        reason = roleWhy or "role"
        snap = stateLib.snapshot(state)
    else
        ok, reason, snap = stateLib.request(state, station, action, now)
    end
    M.applyOutputs()

    local outerFlag = snap.outer_open and "1" or "0"
    local innerFlag = snap.inner_open and "1" or "0"
    local signedResponse = "airlock_response|" .. cfg.airlock_id .. "|"
        .. terminalId .. "|" .. nonce .. "|" .. tostring(ok) .. "|" .. reason
        .. "|" .. outerFlag .. "|" .. innerFlag .. "|" .. snap.phase .. "|" .. station
    local sig = crypto.sign(terminalId, signedResponse)
    if not sig then return false, "sign" end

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
        sig = sig,
    }
    if not sendReply(replyChannel, response) then return false, "reply" end
    return true, reason
end

--- Main loop. Never returns while healthy; a boot failure locks the machine
--- instead of dropping to a CraftOS shell.
function M.run()
    local ok, err = M.boot()
    if not ok then
        print("FATAL: airlock controller: " .. tostring(err))
        while true do os.sleep(100) end
    end

    local interval = 0.05
    local timer = os.startTimer(interval)
    while true do
        local event, a, b, c, d = os.pullEvent()
        local now = nowMs()
        M.tick(now)
        if event == "timer" and a == timer then
            timer = os.startTimer(interval)
        elseif event == "modem_message" and b == cfg.channel and type(d) == "table" then
            if d.protocol == cfg.protocol and d.type == "airlock_request" then
                M.handleMessage(d, c, now)
            end
        end
    end
end

return M
