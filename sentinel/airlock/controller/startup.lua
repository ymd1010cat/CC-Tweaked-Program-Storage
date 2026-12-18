-- startup.lua -- Sentinel airlock controller boot entry.
-- Deploy as /startup.lua on the airlock controller computer.
--
-- The controller owns the two door redstone outputs and enforces the two-door
-- interlock. Terminals talk to it on the wired modem channel from
-- /auth/airlock_config.lua (default 3); audit stays on Sentinel channel 2.

-- Keep Ctrl+T from killing the controller or dropping this machine to a shell
-- where the copied users.db / terminal_keys.db would be readable.
os.pullEvent = os.pullEventRaw

local ok, controller = pcall(dofile, "/system/airlock_controller.lua")
if not ok or type(controller) ~= "table" or type(controller.run) ~= "function" then
    print("FATAL: cannot load /system/airlock_controller.lua")
    if not ok then print(tostring(controller)) end
    while true do
        os.sleep(100)
    end
end

local ran, err = pcall(controller.run)
print("FATAL: airlock controller stopped: " .. tostring(err))
while true do
    os.sleep(100)
end
