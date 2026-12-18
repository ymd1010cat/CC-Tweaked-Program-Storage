-- startup.lua -- combined internal terminal + standalone airlock controller.
-- Deploy as /startup.lua on the INNER terminal computer.
--
-- The internal terminal is the controller: it owns the wired modem and the two
-- door redstone outputs, serves airlock_request packets from the two external
-- terminals, and runs the INNER control UI on its own screen at the same time.
-- No separate controller computer and no Sentinel dependency are required.
--
-- Required files on this computer:
--   /airlock_config.lua, /airlock_terminal.lua (station = "INNER"),
--   /system/airlock_state.lua, /system/airlock_controller.lua,
--   /system/airlock_client.lua, /system/airlock_ui.lua

local okController, controller = pcall(dofile, "/system/airlock_controller.lua")
if not okController or type(controller) ~= "table"
    or type(controller.boot) ~= "function" or type(controller.run) ~= "function"
    or type(controller.localRequest) ~= "function" then
    print("FATAL: cannot load /system/airlock_controller.lua")
    if not okController then print(tostring(controller)) end
    return
end

local okUi, ui = pcall(dofile, "/system/airlock_ui.lua")
if not okUi or type(ui) ~= "table" or type(ui.run) ~= "function"
    or type(ui.getConfig) ~= "function" then
    print("FATAL: cannot load /system/airlock_ui.lua")
    if not okUi then print(tostring(ui)) end
    return
end

local cfg = ui.getConfig()
if not cfg then
    print("[Error] airlock terminal is not configured.")
    print("Create /airlock_terminal.lua on this internal terminal (station = \"INNER\").")
    return
end
if cfg.station ~= "INNER" then
    print("[Error] this boot file is the INNER controller terminal;")
    print("station in /airlock_terminal.lua is " .. tostring(cfg.station))
    return
end

local booted, bootErr = controller.boot()
if not booted then
    print("FATAL: airlock controller: " .. tostring(bootErr))
    while true do os.sleep(100) end
end

-- The local UI talks directly to the controller module on this computer; it
-- does not send a modem packet to itself.
local function localRequest(action)
    return controller.localRequest(cfg.terminal_id, action)
end

local function serviceTask()
    local ok, err = pcall(controller.run, true)
    print("FATAL: airlock controller stopped: " .. tostring(err))
    while true do os.sleep(100) end
end

local function uiTask()
    -- A UI runtime error must not stop the controller: report it and restart
    -- the panel. Only an explicit "0. Exit to shell" returns normally.
    while true do
        local ok, err = pcall(ui.run, localRequest)
        if ok then return end
        print("UI error: " .. tostring(err))
        os.sleep(2)
    end
end

parallel.waitForAny(serviceTask, uiTask)
