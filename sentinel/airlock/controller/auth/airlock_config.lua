-- airlock_config.lua -- Sentinel airlock controller configuration.
-- Deploy: /auth/airlock_config.lua on the airlock controller computer.
--
-- Multiple airlocks can share the same wired network: every controller gets a
-- unique airlock_id and only handles requests carrying that id. Stations map
-- this airlock's own Terminal IDs (registered globally on the auth server) to
-- OUTER_A, OUTER_B and INNER. Terminals use the matching airlock_id, station
-- and channel in their /auth/airlock_terminal.lua.
return {
    protocol = "sentinel_airlock_v2",
    airlock_id = "A1",

    -- Can stay 3 for every airlock (requests are filtered by airlock_id), or
    -- give each airlock its own channel to keep traffic isolated. The three
    -- terminals of this airlock must use the same channel.
    channel = 3,

    -- Redstone output sides on the controller computer. The controller owns
    -- these two sides; the Sentinel auth server uses its own "left" side for
    -- the vault pulse on a different computer.
    outer_side = "right",
    inner_side = "left",

    -- Timings for the automatic entry / exit cycles (milliseconds).
    outer_hold_ms = 4000,
    inner_hold_ms = 4000,
    equalize_ms = 1500,

    -- Fallback minimum Sentinel role for actions not listed in `permissions`.
    require_role = "operator",

    -- Per-action minimum role ("user" < "operator" < "admin" < "root").
    -- The role hierarchy is the Sentinel role_policy: a higher role always
    -- satisfies a lower requirement (root >= admin >= operator >= user).
    -- Defaults here: manual doors / abort / status need operator; automatic
    -- entry and exit cycles need at least admin. Change per airlock as needed.
    permissions = {
        open_outer = "operator",
        close_outer = "operator",
        open_inner = "operator",
        close_inner = "operator",
        cycle_in = "admin",
        cycle_out = "admin",
        abort = "operator",
        status = "operator",
    },

    -- Replay window for request nonces (milliseconds).
    nonce_window_ms = 15000,

    -- Terminal ID -> station for THIS airlock only. Replace these three IDs
    -- with the real ones registered through the auth server's root console.
    -- A second airlock uses its own controller, airlock_id and terminal IDs.
    stations = {
        ["TERM-OUTER-A"] = "OUTER_A",
        ["TERM-OUTER-B"] = "OUTER_B",
        ["TERM-INNER"] = "INNER",
    },
}
