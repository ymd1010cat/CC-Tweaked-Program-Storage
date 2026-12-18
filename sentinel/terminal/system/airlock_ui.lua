-- airlock_ui.lua -- Sentinel airlock control menu for the three stations.
-- Deploy: /system/airlock_ui.lua on the three airlock terminals.
--
-- A terminal becomes an airlock control station only when the operator creates
-- /auth/airlock_terminal.lua, for example:
--   return { airlock_id = "A1", station = "OUTER_A", channel = 3 }
-- OUTER_A / OUTER_B are the two external terminals; INNER is the internal one.
--
-- Every control action (success or denial) is logged through the Sentinel
-- audit module with this terminal's PSK, so the audit server records the
-- actual terminal id, username, role and AIRLOCK_<airlock_id>_* action. Status
-- queries and local pre-checks are not audited.

local airlockClient = dofile("/system/airlock_client.lua")

local M = {}

local function loadAudit()
    local ok, module = pcall(dofile, "/system/audit.lua")
    if ok and type(module) == "table" and type(module.log) == "function" then
        return module
    end
    return { log = function() return false end }
end

local audit = loadAudit()

local function outerMenu()
    return {
        { id = "open_outer", label = "Open Outer Door" },
        { id = "close_outer", label = "Close Outer Door" },
        { id = "cycle_in", label = "Start Entry Cycle" },
        { id = "abort", label = "Abort / Close Both" },
        { id = "status", label = "Status" },
    }
end

local function innerMenu()
    return {
        { id = "open_inner", label = "Open Inner Door" },
        { id = "close_inner", label = "Close Inner Door" },
        { id = "cycle_out", label = "Start Exit Cycle" },
        { id = "open_outer", label = "Open Outer Door" },
        { id = "close_outer", label = "Close Outer Door" },
        { id = "cycle_in", label = "Start Entry Cycle" },
        { id = "abort", label = "Abort / Close Both" },
        { id = "status", label = "Status" },
    }
end

local function menuFor(station)
    if station == "OUTER_A" or station == "OUTER_B" then return outerMenu() end
    if station == "INNER" then return innerMenu() end
    return nil
end

local function sanitize(text)
    return tostring(text):upper():gsub("[^A-Z0-9_]+", "_")
end

local function actionPrefix(airlockId)
    return "AIRLOCK_" .. tostring(airlockId) .. "_"
end

local function successAction(airlockId, action)
    return sanitize(actionPrefix(airlockId) .. tostring(action))
end

local function deniedAction(airlockId, action, reason, code)
    local why = reason
    if code == "network" or code == "timeout" or code == "signature"
        or code == "psk" or code == "request" or code == "config" then
        why = code
    end
    return sanitize(actionPrefix(airlockId) .. tostring(action)
        .. "_DENIED_" .. tostring(why or "denied"))
end

function M.readStation()
    local cfg = airlockClient.getConfig()
    return cfg and cfg.station or nil
end

function M.menuFor(station)
    return menuFor(station)
end

--- Send one action and write the outcome to the Sentinel audit queue.
-- Returns ok, reason, code, state (same as airlockClient.request). All role
-- thresholds are enforced by the controller from its own permissions table;
-- the terminal does not keep a second copy that could drift out of sync.
function M.perform(user, action)
    if type(user) ~= "table" or type(user.name) ~= "string" or user.name == ""
        or type(user.role) ~= "string" or user.role == "" then
        return false, "invalid user", "request", nil
    end
    if type(action) ~= "string" or action == "" then
        return false, "invalid action", "request", nil
    end
    local cfg = airlockClient.getConfig()
    if not cfg or not menuFor(cfg.station) then
        return false, "airlock station not configured", "request", nil
    end
    local airlockId = cfg.airlock_id

    local ok, reason, code, state = airlockClient.request(user.name, user.role, action)
    if action ~= "status" then
        if ok then
            audit.log(user.name, user.role, successAction(airlockId, action))
        else
            -- "role" means the claimed role no longer matches users.db (revoked
            -- or forged identity): log with the empty "no role issued" sentinel
            -- so the audit server's role cross-check does not reject the alarm
            -- itself and wedge the queue forever. "insufficient_role" is a
            -- valid lower role: log it with the real role, and keep the session.
            local logRole = user.role
            if code == "denied" and reason == "role" then logRole = "" end
            audit.log(user.name, logRole,
                deniedAction(airlockId, action, reason, code))
        end
    end
    return ok, reason, code, state
end

function M.run(user, token, session)
    local cfg = airlockClient.getConfig()
    local menu = cfg and menuFor(cfg.station) or nil
    if not menu then
        print("[Error] airlock station is not configured on this terminal.")
        sleep(2)
        return nil
    end
    local station = cfg.station
    local airlockId = cfg.airlock_id

    while true do
        term.clear()
        term.setCursorPos(1, 1)
        print("Airlock " .. airlockId .. " [" .. station .. "]")
        print("User: " .. tostring(user.name) .. " (" .. tostring(user.role) .. ")")
        print("")
        for index, item in ipairs(menu) do
            print(index .. ". " .. item.label)
        end
        print("0. Back")
        print("")
        write("Select an option: ")
        local choice = tonumber(read())
        if choice == nil or choice == 0 then return nil end
        local item = menu[choice]
        if item then
            local ok, reason, code, state = M.perform(user, item.id)
            if ok then
                if item.id == "status" and state then
                    print("[OK] outer=" .. tostring(state.outer_open)
                        .. " inner=" .. tostring(state.inner_open)
                        .. " busy=" .. tostring(state.busy)
                        .. " phase=" .. tostring(state.phase))
                elseif state then
                    print("[OK] " .. tostring(reason)
                        .. " outer=" .. tostring(state.outer_open)
                        .. " inner=" .. tostring(state.inner_open)
                        .. " phase=" .. tostring(state.phase))
                else
                    print("[OK] " .. tostring(reason))
                end
            elseif code == "denied" then
                if reason == "role" then
                    print("[Denied] your role no longer permits airlock control.")
                    if type(session) == "table" and type(session.destroy) == "function" then
                        pcall(session.destroy, token)
                    end
                    sleep(1.5)
                    return "break"
                elseif reason == "insufficient_role" then
                    print("[Denied] your role is not high enough for this action.")
                else
                    print("[Denied] " .. tostring(reason))
                end
            else
                print("[Error] " .. tostring(reason))
            end
            print("")
            write("Press Enter to continue...")
            read()
        end
    end
end

return M
