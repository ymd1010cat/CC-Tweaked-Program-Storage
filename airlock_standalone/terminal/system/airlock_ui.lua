-- airlock_ui.lua -- standalone airlock terminal menu (no Sentinel).
-- Deploy: /system/airlock_ui.lua on the three control terminals.
--
-- The terminal's station is configured on the controller (/airlock_config.lua).
-- Boot goes straight into this UI. There is no login, no role, no permission
-- group and no audit of any kind. Every station has exactly one option: "Cycle".
-- There is NO exit option in the menu. The only way to leave the program is the
-- native Ctrl+T terminate event, which opens a second confirmation prompt;
-- only typing YES at that prompt exits to the CraftOS shell.

local airlockClient = dofile("/system/airlock_client.lua")

local M = {}

local function cycleMenu()
    return {
        { id = "cycle", label = "Cycle" },
    }
end

local function menuFor(station)
    if station == "OUTER_A" or station == "OUTER_B" or station == "INNER" then
        return cycleMenu()
    end
    return nil
end

function M.menuFor(station)
    return menuFor(station)
end

function M.getConfig()
    return airlockClient.getConfig()
end

--- Send one action to the controller. The controller is the sole authority.
-- `requestFn` is optional: external terminals omit it and use the modem
-- client; the internal terminal that hosts the controller passes
-- controller.localRequest so no modem round trip is needed on the same machine.
function M.perform(action, requestFn)
    if type(action) ~= "string" or action == "" then
        return false, "invalid action", "request", nil
    end
    local cfg = airlockClient.getConfig()
    if not cfg or not menuFor(cfg.station) then
        return false, "airlock terminal not configured", "config", nil
    end
    local request = requestFn or airlockClient.request
    return request(action)
end

-- Raw line input: reads key/char/paste events via os.pullEventRaw so the
-- native "terminate" event (Ctrl+T) is delivered to us instead of throwing.
-- Returns line, "enter" or nil, "terminate".
local function readRawLine()
    local buffer = {}
    while true do
        local event, a = os.pullEventRaw()
        if event == "terminate" then
            return nil, "terminate"
        elseif event == "char" then
            buffer[#buffer + 1] = a
            write(a)
        elseif event == "paste" then
            local text = tostring(a or ""):gsub("[\r\n]", "")
            if text ~= "" then
                buffer[#buffer + 1] = text
                write(text)
            end
        elseif event == "key" then
            local key = a
            if keys and (key == keys.enter or key == keys.numPadEnter) then
                return table.concat(buffer), "enter"
            elseif keys and key == keys.backspace then
                if #buffer > 0 then
                    table.remove(buffer)
                    -- Never echo raw "\b" to the CraftOS terminal: it renders
                    -- as a glyph instead of moving the cursor. Move back one
                    -- cell, overwrite the character with a space, move back.
                    local x, y = term.getCursorPos()
                    if x > 1 then
                        term.setCursorPos(x - 1, y)
                        write(" ")
                        term.setCursorPos(x - 1, y)
                    end
                end
            elseif keys and key == keys.space then
                buffer[#buffer + 1] = " "
                write(" ")
            end
        end
    end
end

-- Ctrl+T second confirmation. Only typing YES exits; anything else (or another
-- terminate event) cancels and returns to the airlock menu.
local function confirmTerminate()
    term.clear()
    term.setCursorPos(1, 1)
    print("[!] Termination requested (Ctrl+T).")
    print("")
    print("This will exit the airlock program to the CraftOS shell")
    print("(on the internal terminal it also stops the controller).")
    print("")
    print("Type YES to confirm. Anything else cancels.")
    print("")
    write("Confirm: ")
    local line, eventType = readRawLine()
    if eventType == "terminate" then return false end
    if type(line) ~= "string" then return false end
    return (line:upper():gsub("%s+", "")) == "YES"
end

local function cancelledNotice()
    print("")
    print("Termination cancelled. Returning to the airlock menu.")
    sleep(1)
end

-- Wait for a timer while still listening for the native terminate event.
-- Returns "timer" or "terminate".
local function waitTimerOrTerminate(seconds)
    local timer = os.startTimer(seconds)
    while true do
        local event, a = os.pullEventRaw()
        if event == "terminate" then
            return "terminate"
        elseif event == "timer" and a == timer then
            return "timer"
        end
    end
end

-- Wait for any keyboard key (or paste) while still catching native terminate.
-- Printable keys emit a key event followed by a char event; we consume the key
-- event here and let the later any-key wait ignore leftover char events, so a
-- single press never triggers Cycle twice.
local function waitForKeyOrTerminate()
    while true do
        local event = os.pullEventRaw()
        if event == "terminate" then
            return "terminate"
        elseif event == "key" or event == "paste" then
            return "key"
        end
    end
end

function M.run(requestFn)
    local cfg = airlockClient.getConfig()
    local menu = cfg and menuFor(cfg.station) or nil
    if not menu then
        print("[Error] airlock terminal is not configured.")
        print("Create /airlock_terminal.lua first (see README).")
        sleep(2)
        return nil
    end
    local station = cfg.station
    local airlockId = cfg.airlock_id

    while true do
        term.clear()
        term.setCursorPos(1, 1)
        print("Airlock " .. airlockId .. " [" .. station .. "]")
        print("Terminal: " .. cfg.terminal_id)
        print("")
        print("Cycle")
        print("")
        write("Press any key to cycle...")
        local inputEvent = waitForKeyOrTerminate()
        if inputEvent == "terminate" then
            if confirmTerminate() then return nil end
            cancelledNotice()
        else
            local called, ok, reason, code, state =
                pcall(M.perform, "cycle", requestFn)
            local success = called and ok == true
            local terminateRequested = false
            if not called then
                local errText = tostring(ok)
                if errText:lower():find("terminat", 1, true) then
                    terminateRequested = true
                else
                    print("")
                    print("[Error] " .. errText)
                    print("The command failed; the menu will stay open.")
                end
            elseif code == "terminate" then
                terminateRequested = true
            elseif ok then
                if state then
                    print("[OK] " .. tostring(reason)
                        .. " outer=" .. tostring(state.outer_open)
                        .. " inner=" .. tostring(state.inner_open)
                        .. " phase=" .. tostring(state.phase))
                else
                    print("[OK] " .. tostring(reason))
                end
            elseif code == "denied" then
                print("[Denied] " .. tostring(reason))
            else
                print("[Error] " .. tostring(reason))
            end

            if terminateRequested then
                if confirmTerminate() then return nil end
                cancelledNotice()
            elseif success then
                -- Successful operation: show the result for 2 seconds and
                -- return to the menu automatically; no Enter key needed.
                print("")
                print("Returning to the menu in 2 seconds...")
                if waitTimerOrTerminate(2) == "terminate" then
                    if confirmTerminate() then return nil end
                    cancelledNotice()
                end
            else
                -- Denied / error results stay until the operator presses any
                -- key so the reason can be read.
                print("")
                write("Press any key to continue...")
                local waitEvent = waitForKeyOrTerminate()
                if waitEvent == "terminate" then
                    if confirmTerminate() then return nil end
                    cancelledNotice()
                end
                sleep(0.2)
            end
        end
    end
end

return M
