-- airlock_terminal.lua -- standalone airlock terminal binding (no Sentinel).
-- Deploy: /airlock_terminal.lua on each of the three control terminals.
--
-- airlock_id and channel must match the controller that serves this terminal;
-- terminal_id must be one of that controller's `stations` keys. station is
-- used for the local menu and response validation.
-- Copy this template to each terminal and edit the values:
--   OUTER_A terminal : station = "OUTER_A"
--   OUTER_B terminal : station = "OUTER_B"
--   INNER   terminal : station = "INNER"
return {
    airlock_id = "B1",
    terminal_id = "TERM-B1-OUTER-A",
    station = "OUTER_A",
    channel = 3,
}
