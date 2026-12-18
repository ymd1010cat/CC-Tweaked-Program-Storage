-- tests/startup.lua -- offline runner entry for the standalone airlock suite.
-- Staged as /startup.lua on a headless CraftOS-PC computer.

local ok, err = pcall(dofile, "/tests/run.lua")
if not ok then
    print("OFFLINE_CRASH " .. tostring(err))
    print("OFFLINE_PASS 0")
    print("OFFLINE_FAIL 1")
    print("TEST_DONE")
end
