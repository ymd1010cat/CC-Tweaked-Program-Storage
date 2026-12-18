-- airlock_client.lua -- standalone airlock terminal client (no Sentinel).
-- Deploy: /system/airlock_client.lua on the three control terminals.
--
-- Reads /airlock_terminal.lua:
--   return { airlock_id = "B1", terminal_id = "TERM-B1-OUTER-A",
--            station = "OUTER_A", channel = 3 }
-- and sends a plain airlock_request on a wired modem. There is no PSK, login,
-- Sentinel auth/audit server, permission or audit logging in this edition; the
-- controller recognizes the terminal by its configured terminal_id and maps it
-- directly to a station with no role check.

local M = {}

local PROTOCOL = "standalone_airlock_v1"
local DEFAULT_CHANNEL = 3
local CONFIG_PATH = "/airlock_terminal.lua"
local EXCHANGE_TIMEOUT = 4
local REPLY_MIN = 1000
local REPLY_MAX = 9999

local function makeNonce()
    return tostring(math.random()) .. tostring(os.epoch("utc"))
end

local function validStation(station)
    return station == "OUTER_A" or station == "OUTER_B" or station == "INNER"
end

--- Read and validate this terminal's binding. Returns nil if not configured.
function M.getConfig()
    local ok, cfg = pcall(dofile, CONFIG_PATH)
    if not ok or type(cfg) ~= "table" then return nil end
    local airlockId = cfg.airlock_id
    if type(airlockId) ~= "string" or airlockId == ""
        or airlockId:find("[^%w_%-]") then
        return nil
    end
    local terminalId = cfg.terminal_id
    if type(terminalId) ~= "string" or terminalId == ""
        or terminalId:find("[%c|]") or #terminalId > 64 then
        return nil
    end
    if type(cfg.station) ~= "string" then return nil end
    local station = cfg.station:upper()
    if not validStation(station) then return nil end
    local channel = cfg.channel
    if channel == nil then channel = DEFAULT_CHANNEL end
    if type(channel) ~= "number" then return nil end
    return {
        airlock_id = airlockId,
        terminal_id = terminalId,
        station = station,
        channel = channel,
    }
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

local function waitForReply(ourChannel, airlockId, terminalId, nonceC)
    local timer = os.startTimer(EXCHANGE_TIMEOUT)
    while true do
        local event, side, channel, senderReply, message = os.pullEventRaw()
        if event == "terminate" then
            return nil, "terminate"
        elseif event == "timer" and (side == timer or senderReply == timer) then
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
--   ok=true  -> reason is "started" (the single "cycle" action accepted)
--   ok=false -> code "denied" (reason e.g. "busy",
--               "station_not_allowed", "door_not_closed") or
--               "network"/"timeout"/"request"/"config"
function M.request(action)
    if type(action) ~= "string" or action == "" then
        return false, "invalid airlock request", "request", nil
    end
    local cfg = M.getConfig()
    if not cfg then
        return false, "Airlock terminal is not configured.", "config", nil
    end

    local modem = findWiredModem()
    if not modem then
        return false, "Airlock controller unreachable", "network", nil
    end

    local nonce = makeNonce()
    local ourChannel = math.random(REPLY_MIN, REPLY_MAX)
    if not pcall(peripheral.call, modem, "open", ourChannel) then
        return false, "Airlock controller unreachable", "network", nil
    end

    local request = {
        protocol = PROTOCOL,
        type = "airlock_request",
        airlock_id = cfg.airlock_id,
        terminal_id = cfg.terminal_id,
        action = action,
        nonce = nonce,
    }
    local sent = pcall(peripheral.call, modem, "transmit", cfg.channel, ourChannel, request)
    local response, interrupt = nil, nil
    if sent then
        response, interrupt = waitForReply(ourChannel, cfg.airlock_id, cfg.terminal_id, nonce)
    end
    pcall(peripheral.call, modem, "close", ourChannel)

    if not sent then
        return false, "Airlock controller unreachable", "network", nil
    end
    if not response then
        if interrupt == "terminate" then
            return false, "Termination requested.", "terminate", nil
        end
        return false, "Airlock controller did not answer.", "timeout", nil
    end
    if type(response.ok) ~= "boolean" or type(response.reason) ~= "string"
        or type(response.outer_open) ~= "boolean" or type(response.inner_open) ~= "boolean"
        or type(response.phase) ~= "string" or type(response.station) ~= "string"
        or response.airlock_id ~= cfg.airlock_id or response.terminal_id ~= cfg.terminal_id
        or response.nonce_c ~= nonce or response.station ~= cfg.station then
        return false, "Invalid response from airlock controller.", "signature", nil
    end

    local state = {
        airlock_id = response.airlock_id,
        station = response.station,
        outer_open = response.outer_open,
        inner_open = response.inner_open,
        phase = response.phase,
        busy = response.busy == true,
    }
    if response.ok then
        return true, response.reason, nil, state
    end
    return false, response.reason, "denied", state
end

return M
