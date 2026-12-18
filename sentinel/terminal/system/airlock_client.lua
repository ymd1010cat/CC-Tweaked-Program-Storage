-- airlock_client.lua -- Sentinel terminal side of the airlock control link.
-- Deploy: /system/airlock_client.lua on the three airlock terminals.
--
-- Each terminal is bound to one airlock + station by /auth/airlock_terminal.lua:
--   return { airlock_id = "A1", station = "OUTER_A", channel = 3 }
-- The airlock_id namespaces the request, response and audit trail so several
-- airlocks (each with its own controller) can share one wired network. The
-- request is signed with the terminal PSK over
--   airlock_id|terminal_id|username|role|action|nonce
-- and the controller answers with an airlock_response signed over
--   airlock_response|airlock_id|terminal_id|nonce|ok|reason|outer|inner|phase|station
-- where outer/inner are "1"/"0". A response is accepted only when it is
-- addressed to this airlock and terminal and nonce, and its signature verifies
-- with our own PSK. The terminal cannot actuate a door by itself.

local psk = dofile("/auth/psk.lua")

local M = {}

local PROTOCOL = "sentinel_airlock_v2"
local DEFAULT_CHANNEL = 3
local CONFIG_PATH = "/auth/airlock_terminal.lua"
local EXCHANGE_TIMEOUT = 4
local REPLY_MIN = 1000
local REPLY_MAX = 9999

local function makeNonce()
    return tostring(math.random()) .. tostring(os.epoch("utc"))
end

-- Read this terminal's binding. Returns nil when the terminal is not
-- configured as an airlock station (ordinary Sentinel terminals have no file).
function M.getConfig()
    local ok, cfg = pcall(dofile, CONFIG_PATH)
    if not ok or type(cfg) ~= "table" then return nil end
    local airlockId = cfg.airlock_id
    if type(airlockId) ~= "string" or airlockId == ""
        or airlockId:find("[^%w_%-]") then
        return nil
    end
    local station = cfg.station
    if type(station) ~= "string" then return nil end
    station = station:upper()
    if station ~= "OUTER_A" and station ~= "OUTER_B" and station ~= "INNER" then
        return nil
    end
    local channel = cfg.channel
    if channel == nil then channel = DEFAULT_CHANNEL end
    if type(channel) ~= "number" then return nil end
    return { airlock_id = airlockId, station = station, channel = channel }
end

local function readTerminalId()
    if fs.exists("/auth/terminal_id.txt") then
        local handle = fs.open("/auth/terminal_id.txt", "r")
        if handle then
            local raw = handle.readAll()
            handle.close()
            local id = raw:gsub("%s+", "")
            if id ~= "" then return id end
        end
    end
    local label = os.getComputerLabel()
    if type(label) == "string" and label ~= "" then return label end
    return "computer_" .. tostring(os.getComputerID())
end

local function findWiredModem()
    if type(peripheral) ~= "table" or type(peripheral.getNames) ~= "function" then
        return nil
    end
    local okNames, names = pcall(peripheral.getNames)
    if not okNames or type(names) ~= "table" then return nil end
    for _, name in ipairs(names) do
        local ok, kind = pcall(peripheral.getType, name)
        if ok and kind == "modem" then
            local wok, wireless = pcall(peripheral.call, name, "isWireless")
            if not (wok and wireless) then return name end
        end
    end
    return nil
end

-- Wait for a reply on our random reply channel. The modem_message event is
-- (side, channel, replyChannel, message, distance); only the channel and the
-- message identify this terminal's answer.
local function waitForReply(ourChannel, airlockId, terminalId, nonceC)
    local timer = os.startTimer(EXCHANGE_TIMEOUT)
    while true do
        local event, side, channel, senderReply, message = os.pullEvent()
        if event == "timer" and (side == timer or senderReply == timer) then
            return nil
        elseif event == "modem_message" and channel == ourChannel
            and type(message) == "table" then
            if message.protocol == PROTOCOL
                and message.type == "airlock_response"
                and message.airlock_id == airlockId
                and message.terminal_id == terminalId
                and message.nonce_c == nonceC then
                return message
            end
        end
    end
end

-- Returns ok, reason, code, state.
--   ok=true  -> reason is the controller's action result ("opened", "closed",
--               "started", "aborted", "state", "already_closed")
--   ok=false -> code is "denied" (policy/interlock/busy; reason is the machine
--               reason such as "interlock_outer_open" or "role") or one of
--               "network", "timeout", "signature", "psk", "request".
function M.request(username, role, action)
    if type(username) ~= "string" or username == ""
        or type(role) ~= "string" or role == ""
        or type(action) ~= "string" or action == "" then
        return false, "invalid airlock request", "request", nil
    end

    local cfg = M.getConfig()
    if not cfg then
        return false, "Airlock terminal is not configured.", "config", nil
    end
    local airlockId = cfg.airlock_id
    local channel = cfg.channel

    local modem = findWiredModem()
    if not modem then
        return false, "Airlock controller unreachable", "network", nil
    end

    local terminalId = readTerminalId()
    local nonce = makeNonce()
    local okSign, sig = pcall(psk.sign,
        airlockId .. "|" .. terminalId .. "|" .. username .. "|" .. role
        .. "|" .. action .. "|" .. nonce)
    if not okSign then
        return false, "Cannot sign the airlock request.", "psk", nil
    end

    local ourChannel = math.random(REPLY_MIN, REPLY_MAX)
    if not pcall(peripheral.call, modem, "open", ourChannel) then
        return false, "Airlock controller unreachable", "network", nil
    end

    local request = {
        protocol = PROTOCOL,
        type = "airlock_request",
        airlock_id = airlockId,
        terminal_id = terminalId,
        username = username,
        role = role,
        action = action,
        nonce = nonce,
        sig = sig,
    }
    local sent = pcall(peripheral.call, modem, "transmit",
        channel, ourChannel, request)
    local response = nil
    if sent then response = waitForReply(ourChannel, airlockId, terminalId, nonce) end
    pcall(peripheral.call, modem, "close", ourChannel)

    if not sent then
        return false, "Airlock controller unreachable", "network", nil
    end
    if not response then
        return false, "Airlock controller did not answer.", "timeout", nil
    end
    if type(response.ok) ~= "boolean" or type(response.reason) ~= "string"
        or type(response.sig) ~= "string" or type(response.outer_open) ~= "boolean"
        or type(response.inner_open) ~= "boolean" or type(response.phase) ~= "string"
        or type(response.station) ~= "string" or type(response.airlock_id) ~= "string"
        or response.airlock_id ~= airlockId or response.station ~= cfg.station then
        return false, "Invalid response from airlock controller.", "signature", nil
    end

    local signed = "airlock_response|" .. airlockId .. "|" .. terminalId .. "|" .. nonce .. "|"
        .. tostring(response.ok) .. "|" .. response.reason .. "|"
        .. (response.outer_open and "1" or "0") .. "|"
        .. (response.inner_open and "1" or "0") .. "|"
        .. response.phase .. "|" .. response.station
    local okVerify, valid = pcall(psk.verify, signed, response.sig)
    if not okVerify or not valid then
        return false, "Invalid response signature.", "signature", nil
    end

    local state = {
        outer_open = response.outer_open,
        inner_open = response.inner_open,
        phase = response.phase,
        busy = response.busy == true,
        airlock_id = response.airlock_id,
        station = response.station,
    }
    if response.ok then
        return true, response.reason, nil, state
    end
    return false, response.reason, "denied", state
end

return M
