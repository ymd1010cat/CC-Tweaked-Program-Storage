-- airlock_config.lua -- standalone airlock controller configuration.
-- Deploy: /airlock_config.lua on the controller computer.
--
-- This build has NO Sentinel dependency and NO permission system: no PSK,
-- terminal_keys.db, users.db, auth/audit server, roles or permission groups.
-- Every configured terminal may use every action of its station. Physical
-- access to a terminal is the security boundary.
--
-- Multiple airlocks can share one wired network by giving every controller a
-- unique airlock_id (requests are filtered by airlock_id). They may share
-- channel 3 or use a separate channel per airlock; each terminal must use the
-- same airlock_id, channel and its own terminal_id as listed below.
return {
    protocol = "standalone_airlock_v1",
    airlock_id = "B1",
    channel = 3,

    -- Redstone output sides on this controller computer: 15 = open, 0 = close.
    outer_side = "right",
    inner_side = "left",

    -- Latching outputs: the open side stays high indefinitely until the next
    -- Cycle. Only the switch delay between closing one side and opening the
    -- other is timed: equalize_ms (milliseconds).
    equalize_ms = 1500,

    -- Replay window for request nonces (milliseconds).
    nonce_window_ms = 15000,

    -- Which door each station targets when it presses its single Cycle option:
    --   "outer" | "inner" = fixed side (the terminal at that door)
    --   "toggle"          = opposite of the currently latched side
    -- Default: A is at the outer door, B is at the other (inner) door, and the
    -- internal terminal toggles. Change here if your physical layout differs.
    station_targets = {
        OUTER_A = "outer",
        OUTER_B = "inner",
        INNER = "toggle",
    },

    -- Door state persistence across controller/computer restarts. Delete this
    -- file to reset to both doors closed.
    state_file = "/airlock_state.db",

    -- Terminal ID -> station for THIS airlock only. There is no role and no
    -- permission check: each terminal simply gets its station's action menu.
    -- IDs are standalone labels; each terminal puts its own ID in
    -- /airlock_terminal.lua.
    stations = {
        ["TERM-B1-OUTER-A"] = "OUTER_A",
        ["TERM-B1-OUTER-B"] = "OUTER_B",
        ["TERM-B1-INNER"]   = "INNER",
    },
}
