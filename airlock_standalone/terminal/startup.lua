-- startup.lua -- standalone airlock terminal boot entry (no Sentinel).
-- Deploy as /startup.lua on each of the three control terminals.
--
-- No login, PSK, Sentinel client, sandbox or audit queue is required. The
-- terminal's binding and controller address are in /airlock_terminal.lua.

local ok, ui = pcall(dofile, "/system/airlock_ui.lua")
if not ok or type(ui) ~= "table" or type(ui.run) ~= "function" then
    print("FATAL: cannot load /system/airlock_ui.lua")
    if not ok then print(tostring(ui)) end
    return
end

-- Bad input inside the menu is handled by the UI itself and simply redisplays
-- the menu. If the UI itself errors, report it and restart the panel instead
-- of dropping the control terminal to the CraftOS shell. "0. Exit to shell"
-- returns normally and is the only normal exit.
while true do
    local ok, err = pcall(ui.run)
    if ok then return end
    print("UI error: " .. tostring(err))
    sleep(2)
end
