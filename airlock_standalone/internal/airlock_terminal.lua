-- airlock_terminal.lua -- INNER terminal that also hosts the controller.
-- Deploy: /airlock_terminal.lua on the internal terminal computer.
--
-- This terminal is both the controller (wired modem + redstone outputs) and
-- the internal control panel. Its terminal_id must be the INNER entry in
-- /airlock_config.lua `stations`; airlock_id and channel must match that
-- controller config.
return {
    airlock_id = "B1",
    terminal_id = "TERM-B1-INNER",
    station = "INNER",
    channel = 3,
}
