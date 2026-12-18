-- Sentinel offline test suite (CraftOS-PC headless, no real modems/redstone).
-- Staged as /tests/run.lua and started by /startup.lua.
--
-- The suite drives the real modules:
--   * role_policy pure functions
--   * auth_server.handleMessage (login role downlink + open_request actuator)
--   * login.lua / login_client.lua against a loopback modem bus backed by the
--     real auth_server handlers and the real PSK/terminal_keys databases
--   * terminal audit.lua -> audit_server.handleEvent (role in the signature)
-- plus static assertions on the cleaned-up source files.

local pass, fail = 0, 0

local function check(name, ok, detail)
    if ok then
        pass = pass + 1
        print("TEST " .. name .. " ok=true")
    else
        fail = fail + 1
        print("TEST " .. name .. " ok=false")
        print("TEST_FAIL " .. name .. ": " .. tostring(detail or ""))
    end
end

local function readFile(path)
    if not fs.exists(path) then return nil end
    local handle = fs.open(path, "r")
    if not handle then return nil end
    local text = handle.readAll()
    handle.close()
    return text
end

-- Byte-exact read for comparing packaged files with their sources.
local function readRaw(path)
    if not fs.exists(path) then return nil end
    local handle = fs.open(path, "rb") or fs.open(path, "r")
    if not handle then return nil end
    local text = handle.readAll()
    handle.close()
    return text
end

local function writeFile(path, text)
    local handle = fs.open(path, "w")
    if not handle then return false end
    handle.write(text)
    handle.close()
    return true
end

local function ensureDir(path)
    if not fs.exists(path) then
        pcall(fs.makeDir, path)
    end
    return fs.exists(path)
end

local function source(path)
    return readFile(path) or ""
end

local function contains(text, needle)
    return text:find(needle, 1, true) ~= nil
end

---------------------------------------------------------------------------
-- stubs: fake modem bus, redstone recorder, timers and console input
---------------------------------------------------------------------------

local eventQueue = {}
local readQueue = {}
local redstoneCalls = {}
local bus = { sent = {}, handler = nil }
local activeTimer = 0

local function clearQueue()
    for i = #eventQueue, 1, -1 do eventQueue[i] = nil end
end

local function clearSent()
    for i = #bus.sent, 1, -1 do bus.sent[i] = nil end
end

local function clearRedstone()
    for i = #redstoneCalls, 1, -1 do redstoneCalls[i] = nil end
end

local function isRequestType(kind)
    return kind == "salt_request" or kind == "auth_request"
        or kind == "open_request" or kind == "airlock_request"
end

local fakeModem = {
    transmit = function(channel, replyChannel, message)
        bus.sent[#bus.sent + 1] = {
            channel = channel,
            replyChannel = replyChannel,
            message = message,
        }
        if type(message) == "table" and isRequestType(message.type) then
            if bus.handler then bus.handler(message, replyChannel) end
            return
        end
        eventQueue[#eventQueue + 1] = {
            "modem_message", "left", channel, replyChannel, message,
        }
    end,
    open = function(channel) return true end,
    close = function(channel) return true end,
    isWireless = function() return false end,
}

peripheral = {
    getNames = function() return { "left" } end,
    getType = function(name)
        if name == "left" then return "modem" end
        return nil
    end,
    call = function(name, method, ...)
        local fn = fakeModem[method]
        if type(fn) ~= "function" then return nil end
        return fn(...)
    end,
    wrap = function(name) return fakeModem end,
}

redstone = {
    setOutput = function(side, level)
        redstoneCalls[#redstoneCalls + 1] = { side = side, level = level }
    end,
}

os.startTimer = function(seconds)
    activeTimer = activeTimer + 1
    return activeTimer
end

-- No event means "the peer never answered": hand back the armed timer, which
-- is exactly the timeout path the modules expect.
os.pullEvent = function()
    if #eventQueue > 0 then
        local ev = table.remove(eventQueue, 1)
        return ev[1], ev[2], ev[3], ev[4], ev[5]
    end
    return "timer", activeTimer
end

-- Disable real waiting: the door pulse and the netcheck window are never slept.
os.sleep = function(seconds) end

read = function(mask)
    return table.remove(readQueue, 1)
end

local function setInputs(...)
    for i = #readQueue, 1, -1 do readQueue[i] = nil end
    local args = { ... }
    for i = 1, #args do readQueue[i] = args[i] end
end

local function seedHeartbeat()
    eventQueue[#eventQueue + 1] = {
        "modem_message", "left", 1, 0, {
            protocol = "secure_auth_v5",
            type = "heartbeat",
            server_id = "TEST-SERVER",
        },
    }
end

local function lastSentMessage(kind)
    for i = #bus.sent, 1, -1 do
        local message = bus.sent[i].message
        if type(message) == "table" and message.type == kind then
            return message
        end
    end
    return nil
end

local function countSentMessage(kind)
    local count = 0
    for i = 1, #bus.sent do
        local message = bus.sent[i].message
        if type(message) == "table" and message.type == kind then
            count = count + 1
        end
    end
    return count
end

local function countPulses(side, level)
    local count = 0
    for i = 1, #redstoneCalls do
        if redstoneCalls[i].side == side and redstoneCalls[i].level == level then
            count = count + 1
        end
    end
    return count
end

---------------------------------------------------------------------------
-- static assertions (the cleanup this stage is about)
---------------------------------------------------------------------------

local function staticTests()
    local login = source("/auth/login.lua")
    check("static.login_loads_client", contains(login, "login_client.lua"))
    check("static.login_exports_request_open", contains(login, "requestOpen"))

    local client = source("/auth/login_client.lua")
    check("static.client_v5", contains(client, "secure_auth_v5"))
    check("static.client_no_guest_fallback", not contains(client, 'or "guest"'))
    check("static.client_request_open", contains(client, "open_request"))
    check("static.client_role_policy", contains(client, "role_policy"))

    local authServer = source("/system/auth_server.lua")
    check("static.auth_server_v5", contains(authServer, "secure_auth_v5"))
    check("static.auth_server_no_guest_fallback", not contains(authServer, 'or "guest"'))
    check("static.auth_server_open_request", contains(authServer, "open_request"))
    check("static.auth_server_policy", contains(authServer, "role_policy"))

    local ui = source("/system/ui.lua")
    check("static.ui_no_redstone", not contains(ui, "redstone"))
    check("static.ui_no_root_compare", not contains(ui, 'user.role == "root"'))
    check("static.ui_request_open", contains(ui, "requestOpen"))
    check("static.ui_policy", contains(ui, "role_policy"))
    check("static.ui_denied_logout", contains(ui, "session.destroy"))

    local admin = source("/system/user_admin.lua")
    check("static.user_admin_no_root_compare", not contains(admin, 'user.role == "root"'))
    check("static.user_admin_policy", contains(admin, "role_policy"))
    check("static.user_admin_exit_flag", contains(admin, "SENTINEL_CONSOLE_EXIT"))
    check("static.user_admin_shell_gate",
        contains(admin, 'rolePolicy.allows(actor.role, "root")'))
    check("static.user_admin_shell_menu", contains(admin, "Exit to Shell"))
    check("static.user_admin_shell_repassword",
        contains(admin, "Security Check Required"))

    -- The root console may hand the machine back to the shell, so the startup
    -- file must be able to undo its process-wide terminate immunity.
    local authStartup = source("/tests/auth_startup.lua")
    check("static.auth_startup_raw_events",
        contains(authStartup, "os.pullEvent = os.pullEventRaw"))
    check("static.auth_startup_saves_native",
        contains(authStartup, "local nativePullEvent = os.pullEvent"))
    check("static.auth_startup_restores_native",
        contains(authStartup, "os.pullEvent = nativePullEvent"))
    check("static.auth_startup_exit_flag",
        contains(authStartup, "SENTINEL_CONSOLE_EXIT"))
    -- runConsoleLock is referenced by runService, so it must be declared first;
    -- a later declaration would leave runService calling a nil global.
    check("static.auth_startup_lock_declared_first",
        (authStartup:find("local function runConsoleLock", 1, true) or math.huge)
            < (authStartup:find("local function runService", 1, true) or -1))

    local terminalAudit = source("/system/audit.lua")
    check("static.audit_client_v5", contains(terminalAudit, "secure_auth_v5"))
    check("static.audit_client_role_arg", contains(terminalAudit, "role"))

    local auditServer = source("/system/audit_server.lua")
    check("static.audit_server_v5", contains(auditServer, "secure_auth_v5"))
    check("static.audit_server_role", contains(auditServer, "ROLE="))
    check("static.audit_server_reject_log",
        contains(auditServer, "audit_reject.log"))
    check("static.audit_server_users_db", contains(auditServer, "users.db"))

    local netcheck = source("/system/netcheck.lua")
    check("static.netcheck_v5", contains(netcheck, "secure_auth_v5"))

    local v4 = {}
    local function scan(path)
        if fs.isDir(path) then
            for _, name in ipairs(fs.list(path)) do
                scan(path == "/" and ("/" .. name) or (path .. "/" .. name))
            end
        elseif path:sub(-4) == ".lua" then
            if contains(source(path), "secure_auth_v4") then
                v4[#v4 + 1] = path
            end
        end
    end
    pcall(scan, "/auth")
    pcall(scan, "/system")
    pcall(scan, "/sha256.lua")
    check("static.no_v4_tokens_left", #v4 == 0, table.concat(v4, ","))
end

---------------------------------------------------------------------------
-- role_policy
---------------------------------------------------------------------------

local function rolePolicyTests()
    local policy = dofile("/auth/role_policy.lua")
    check("role.normalize_root", policy.normalize("ROOT") == "root")
    check("role.normalize_trim", policy.normalize(" Admin ") == "admin")
    check("role.normalize_guest_alias", policy.normalize("guest") == "user")
    check("role.normalize_unknown", policy.normalize("wizard") == nil)
    check("role.normalize_nil", policy.normalize(nil) == nil)
    check("role.normalize_empty", policy.normalize("") == nil)
    check("role.weight_root", policy.weight("root") == 4)
    check("role.weight_admin", policy.weight("admin") == 3)
    check("role.weight_operator", policy.weight("operator") == 2)
    check("role.weight_user", policy.weight("user") == 1)
    check("role.weight_guest_is_user", policy.weight("guest") == policy.weight("user"))
    check("role.weight_unknown", policy.weight("wizard") == nil)
    check("role.allows_admin_operator", policy.allows("admin", "operator") == true)
    check("role.allows_operator_admin", policy.allows("operator", "admin") == false)
    check("role.allows_root_root", policy.allows("root", "root") == true)
    check("role.allows_guest_operator", policy.allows("guest", "operator") == false)
    check("role.allows_user_guest", policy.allows("user", "guest") == true)
    check("role.allows_nil", policy.allows(nil, "operator") == false)
    check("role.allows_unknown_required", policy.allows("root", "wizard") == false)
end

---------------------------------------------------------------------------
-- server fixtures
---------------------------------------------------------------------------

_G.SENTINEL_TEST = true

local TERMINAL_ID = "TEST-TERM-1"
local SERVER_ID = "TEST-SERVER"

local sha = dofile("/sha256.lua")
local crypto = dofile("/auth/server_crypto.lua")
local userManager = dofile("/auth/user_manager.lua")

local function prepareDatabases()
    ensureDir("/auth")
    writeFile("/auth/terminal_id.txt", TERMINAL_ID)
    writeFile("/auth/server_id", SERVER_ID)

    local terminalKeys = dofile("/auth/terminal_keys.lua")
    local key = terminalKeys.add(TERMINAL_ID)
    writeFile("/auth/psk.txt", key or "")

    if fs.exists("/auth/users.db") then fs.delete("/auth/users.db") end
    userManager.addUser("alice", "alicepw", "operator")
    userManager.addUser("ada", "adapw", "admin")
    userManager.addUser("bob", "bobpw", "guest")
    userManager.addUser("dave", "davepw", "user")

    local users = textutils.unserialize(readFile("/auth/users.db")) or {}
    local function rawUser(name, password, role)
        local salt = "0123456789abcdef"
        users[name] = {
            salt = salt,
            hash = sha.hash(password .. salt),
            role = role,
        }
    end
    rawUser("rootuser", "rootpw", "root")
    rawUser("charlie", "charliepw", "superuser")
    rawUser("norole", "norolepw", nil)
    writeFile("/auth/users.db", textutils.serialize(users))
end

local authServer = nil
local function getServer()
    if not authServer then
        authServer = dofile("/system/auth_server.lua")
        authServer.init({ server_id = SERVER_ID, modem = fakeModem })
    end
    return authServer
end

local nonceCounter = 0
local function nextNonce()
    nonceCounter = nonceCounter + 1
    return "nonce-" .. tostring(nonceCounter) .. "-" .. tostring(os.epoch("utc"))
end

local function userRecord(name)
    local users = textutils.unserialize(readFile("/auth/users.db")) or {}
    return users[name]
end

local function makeAuthRequest(username, password, nonceC, nonceS)
    local record = userRecord(username)
    -- The wire derivation uses the password actually typed, exactly like the
    -- client: hash = sha256(password .. salt), derived = sha256(hash|nonce_c|nonce_s).
    local salt = record and record.salt or "ffffffffffffffff"
    local hash = sha.hash(password .. salt)
    local derived = sha.hash(hash .. "|" .. nonceC .. "|" .. nonceS)
    local data = TERMINAL_ID .. "|" .. username .. "|" .. derived .. "|"
        .. nonceC .. "|" .. nonceS
    return {
        protocol = "secure_auth_v5",
        type = "auth_request",
        terminal_id = TERMINAL_ID,
        username = username,
        derived = derived,
        nonce_c = nonceC,
        nonce_s = nonceS,
        sig = crypto.sign(TERMINAL_ID, data),
    }
end

local function makeOpenRequest(username, nonce)
    local data = TERMINAL_ID .. "|" .. username .. "|" .. nonce
    return {
        protocol = "secure_auth_v5",
        type = "open_request",
        terminal_id = TERMINAL_ID,
        username = username,
        nonce = nonce,
        sig = crypto.sign(TERMINAL_ID, data),
    }
end

local function askServer(message, replyChannel)
    local before = #bus.sent
    getServer().handleMessage(message, replyChannel)
    local response = nil
    for i = before + 1, #bus.sent do
        local candidate = bus.sent[i].message
        if type(candidate) == "table" and candidate.type ~= nil
            and not isRequestType(candidate.type) then
            response = candidate
        end
    end
    return response
end

---------------------------------------------------------------------------
-- auth_server: role downlink
---------------------------------------------------------------------------

local function serverAuthTests()
    getServer()
    local nonceC, nonceS = nextNonce(), nextNonce()
    local response = askServer(makeAuthRequest("alice", "alicepw", nonceC, nonceS), 7001)
    check("auth.operator.success", response ~= nil and response.success == true)
    check("auth.operator.role", response ~= nil and response.role == "operator",
        response and response.role)
    local signed = SERVER_ID .. "|" .. nonceC .. "|" .. nonceS .. "|true|operator"
    check("auth.operator.signature_includes_role",
        response ~= nil and response.sig == crypto.sign(TERMINAL_ID, signed))

    nonceC, nonceS = nextNonce(), nextNonce()
    response = askServer(makeAuthRequest("bob", "bobpw", nonceC, nonceS), 7002)
    check("auth.guest.success", response ~= nil and response.success == true)
    -- The server signs the stored role verbatim ("guest"), not the alias.
    check("auth.guest.real_role", response ~= nil and response.role == "guest")

    nonceC, nonceS = nextNonce(), nextNonce()
    response = askServer(makeAuthRequest("rootuser", "rootpw", nonceC, nonceS), 7003)
    check("auth.root.role", response ~= nil and response.role == "root")

    nonceC, nonceS = nextNonce(), nextNonce()
    response = askServer(makeAuthRequest("charlie", "charliepw", nonceC, nonceS), 7004)
    check("auth.unknown_role.denied", response ~= nil and response.success == false)
    check("auth.unknown_role.no_role", response ~= nil and response.role == nil)

    nonceC, nonceS = nextNonce(), nextNonce()
    response = askServer(makeAuthRequest("norole", "norolepw", nonceC, nonceS), 7005)
    check("auth.missing_role.denied", response ~= nil and response.success == false)
    check("auth.missing_role.no_role", response ~= nil and response.role == nil)

    nonceC, nonceS = nextNonce(), nextNonce()
    response = askServer(makeAuthRequest("alice", "wrongpw", nonceC, nonceS), 7006)
    check("auth.wrong_password.denied", response ~= nil and response.success == false)

    local beforeRequests = countSentMessage("auth_response")
    local old = {
        protocol = "secure_auth_v4",
        type = "auth_request",
    }
    getServer().handleMessage(old, 7007)
    check("auth.v4_ignored", countSentMessage("auth_response") == beforeRequests)
end

---------------------------------------------------------------------------
-- auth_server: open_request actuator
---------------------------------------------------------------------------

local function serverOpenTests()
    getServer()
    clearRedstone()
    local response = askServer(makeOpenRequest("alice", nextNonce()), 7101)
    check("open.operator.granted", response ~= nil and response.ok == true
        and response.reason == "granted", response and response.reason)
    check("open.operator.pulsed_left", countPulses("left", 1) == 1
        and countPulses("left", 0) == 1)
    local nonce = response and response.nonce_c
    local signed = SERVER_ID .. "|" .. tostring(nonce) .. "|true|granted"
    check("open.operator.signature",
        response ~= nil and response.sig == crypto.sign(TERMINAL_ID, signed))

    clearRedstone()
    response = askServer(makeOpenRequest("ada", nextNonce()), 7102)
    check("open.admin.granted", response ~= nil and response.ok == true)
    check("open.admin.pulsed", countPulses("left", 1) == 1)

    clearRedstone()
    response = askServer(makeOpenRequest("rootuser", nextNonce()), 7103)
    check("open.root.granted", response ~= nil and response.ok == true)

    clearRedstone()
    response = askServer(makeOpenRequest("bob", nextNonce()), 7104)
    check("open.guest.denied", response ~= nil and response.ok == false
        and response.reason == "denied")
    check("open.guest.no_pulse", #redstoneCalls == 0)

    clearRedstone()
    response = askServer(makeOpenRequest("dave", nextNonce()), 7105)
    check("open.user.denied", response ~= nil and response.ok == false)
    check("open.user.no_pulse", #redstoneCalls == 0)

    clearRedstone()
    response = askServer(makeOpenRequest("nobody", nextNonce()), 7106)
    check("open.unknown_user.denied", response ~= nil and response.ok == false)

    local before = countSentMessage("open_response")
    local unregistered = makeOpenRequest("alice", nextNonce())
    unregistered.terminal_id = "NO-SUCH-TERMINAL"
    unregistered.sig = string.rep("0", 64)
    getServer().handleMessage(unregistered, 7107)
    check("open.unregistered.silent", countSentMessage("open_response") == before)

    local replay = makeOpenRequest("alice", nextNonce())
    response = askServer(replay, 7108)
    check("open.replay.first", response ~= nil and response.ok == true)
    local afterFirst = countSentMessage("open_response")
    getServer().handleMessage(replay, 7109)
    check("open.replay.silent", countSentMessage("open_response") == afterFirst)
end

---------------------------------------------------------------------------
-- client login against the loopback bus
---------------------------------------------------------------------------

local function useServer()
    bus.handler = getServer().handleMessage
    clearSent()
    clearQueue()
end

local function noServer()
    bus.handler = nil
    clearSent()
    clearQueue()
end

local function loginAs(username, password)
    seedHeartbeat()
    setInputs(username, password)
    local module = dofile("/auth/login.lua")
    return module.login()
end

local function loginRole(username, password)
    useServer()
    local user = loginAs(username, password)
    return user
end

local function clientLoginTests()
    local user = loginRole("alice", "alicepw")
    check("client.operator.login", user ~= nil and user.name == "alice")
    check("client.operator.role_from_server", user ~= nil and user.role == "operator")

    user = loginRole("bob", "bobpw")
    check("client.guest.login", user ~= nil and user.role == "user")

    user = loginRole("charlie", "charliepw")
    check("client.unknown_role.rejected", user == nil)

    user = loginRole("alice", "wrongpw")
    check("client.wrong_password.rejected", user == nil)

    -- The server is answering but claims success with no usable role.
    useServer()
    bus.handler = function(message, replyChannel)
        if message.type ~= "auth_request" then return end
        local signed = SERVER_ID .. "|" .. message.nonce_c .. "|"
            .. message.nonce_s .. "|true|"
        fakeModem.transmit(replyChannel, replyChannel, {
            protocol = "secure_auth_v5",
            type = "auth_response",
            server_id = SERVER_ID,
            terminal_id = TERMINAL_ID,
            nonce_c = message.nonce_c,
            nonce_s = message.nonce_s,
            success = true,
            role = nil,
            message = "OK",
            sig = crypto.sign(TERMINAL_ID, signed),
        })
    end
    user = loginAs("alice", "alicepw")
    check("client.nil_role.rejected", user == nil)

    -- Success with an unknown role must be rejected too.
    useServer()
    bus.handler = function(message, replyChannel)
        if message.type ~= "auth_request" then return end
        local role = "wizard"
        local signed = SERVER_ID .. "|" .. message.nonce_c .. "|"
            .. message.nonce_s .. "|true|" .. role
        fakeModem.transmit(replyChannel, replyChannel, {
            protocol = "secure_auth_v5",
            type = "auth_response",
            server_id = SERVER_ID,
            terminal_id = TERMINAL_ID,
            nonce_c = message.nonce_c,
            nonce_s = message.nonce_s,
            success = true,
            role = role,
            message = "OK",
            sig = crypto.sign(TERMINAL_ID, signed),
        })
    end
    user = loginAs("alice", "alicepw")
    check("client.unknown_role_response.rejected", user == nil)
end

local function offlineLoginTests()
    -- A leftover standalone switch must not change anything any more.
    writeFile("/auth/mode.lua", 'return { mode = "standalone" }')

    noServer()
    local user = loginAs("alice", "alicepw")
    check("offline.login.rejected", user == nil)

    noServer()
    local module = dofile("/auth/login.lua")
    local verified = module.verifyPassword("alice", "alicepw")
    check("offline.verify_password.rejected", verified == false)

    noServer()
    seedHeartbeat()
    user = loginAs("alice", "alicepw")
    check("offline.mode_ignored_when_server_missing", user == nil)

    fs.delete("/auth/mode.lua")
end

---------------------------------------------------------------------------
-- client open_request
---------------------------------------------------------------------------

local function clientOpenTests()
    useServer()
    clearRedstone()
    seedHeartbeat()
    local dispatcher = dofile("/auth/login.lua")
    local ok, reason = dispatcher.requestOpen("alice")
    check("client.open.operator.ok", ok == true)
    check("client.open.operator.reason", reason == "granted", reason)
    check("client.open.operator.redstone_on_server",
        countPulses("left", 1) == 1 and countPulses("left", 0) == 1)

    useServer()
    clearRedstone()
    seedHeartbeat()
    ok, reason, code = dofile("/auth/login.lua").requestOpen("bob")
    check("client.open.guest.denied", ok == false and code == "denied", reason)
    check("client.open.guest.no_pulse", #redstoneCalls == 0)

    noServer()
    seedHeartbeat()
    ok, reason, code = dofile("/auth/login.lua").requestOpen("alice")
    check("client.open.offline.fails", ok == false and code == "timeout")

    useServer()
    bus.handler = function(message, replyChannel)
        if message.type ~= "open_request" then return end
        fakeModem.transmit(replyChannel, replyChannel, {
            protocol = "secure_auth_v5",
            type = "open_response",
            server_id = SERVER_ID,
            terminal_id = TERMINAL_ID,
            nonce_c = message.nonce,
            ok = true,
            reason = "granted",
            sig = string.rep("f", 64),
        })
    end
    seedHeartbeat()
    ok, reason, code = dofile("/auth/login.lua").requestOpen("alice")
    check("client.open.bad_signature.rejected", ok == false and code == "signature")
end

---------------------------------------------------------------------------
-- terminal: a denied open_request clears the local session (revocation)
--------------------------------------------------------------------------

local function uiDeniedTests()
    local destroyed = nil
    local active = true
    local token = "ui-token-" .. tostring(os.epoch("utc"))
    local session = {
        validate = function(value)
            if active and value == token then
                return { name = "alice", role = "operator" }
            end
            return false
        end,
        destroy = function(value)
            destroyed = value
            active = false
        end,
    }
    local auth = {
        requestOpen = function(username)
            return false, "Access denied by auth server.", "denied", nil
        end,
        verifyPassword = function() return false end,
    }
    local sandbox = { restore = function() end }

    local output = {}
    local realPrint, realSleep = print, sleep
    local ok, result, err = pcall(function()
        print = function(text) output[#output + 1] = tostring(text) end
        sleep = function() end
        -- "1" opens the vault; "" (Enter) closes the denial alert.
        setInputs("1", "")
        local chunk = assert(loadfile("/system/ui.lua"))
        return chunk(token, session, sandbox, auth)
    end)
    print, sleep = realPrint, realSleep

    check("ui.denied.returns_to_login", ok and result == "break",
        tostring(result) .. " / " .. tostring(err))
    check("ui.denied.session_destroyed", destroyed == token and active == false,
        tostring(destroyed))
    check("ui.denied.session_invalid_after", session.validate(token) == false)

    local text = table.concat(output, "\n")
    check("ui.denied.alert_mentions_revoked",
        contains(text, "Permission denied") and contains(text, "revoked"), text)
end

---------------------------------------------------------------------------
-- console: root Exit to Shell needs the password again
---------------------------------------------------------------------------

-- Drives the real /system/user_admin.lua through its login screen and menu with
-- the stubbed read(). Input order per run: username, password, menu choice,
-- confirmation password, and a trailing "0" so an unexpected loop cannot spin
-- forever (read() returns nil and the menu would retry with no yield).
local function consoleExitTests()
    local outputs = {}
    local function runAdmin(inputs)
        for i = #outputs, 1, -1 do outputs[i] = nil end
        setInputs(table.unpack(inputs))
        local realPrint = print
        local ok, err = pcall(function()
            print = function(text) outputs[#outputs + 1] = tostring(text) end
            dofile("/system/user_admin.lua")
        end)
        print = realPrint
        setInputs()
        return ok, err, table.concat(outputs, "\n")
    end

    _G.SENTINEL_CONSOLE_EXIT = nil
    local okWrong, errWrong, textWrong =
        runAdmin({ "rootuser", "rootpw", "6", "wrongpw", "0" })
    check("console.exit.wrong_password_ran", okWrong, tostring(errWrong))
    check("console.exit.prompts_password",
        contains(textWrong, "Security Check Required"))
    check("console.exit.wrong_password_blocked",
        _G.SENTINEL_CONSOLE_EXIT ~= true)
    check("console.exit.wrong_password_message",
        contains(textWrong, "Incorrect password."))

    _G.SENTINEL_CONSOLE_EXIT = nil
    local okRight, errRight, textRight =
        runAdmin({ "rootuser", "rootpw", "6", "rootpw", "0" })
    check("console.exit.right_password_ran", okRight, tostring(errRight))
    check("console.exit.right_password_requests_shell",
        _G.SENTINEL_CONSOLE_EXIT == true)
    check("console.exit.right_password_message",
        contains(textRight, "Dropping to the CraftOS shell"))
    _G.SENTINEL_CONSOLE_EXIT = nil

    local log = readFile("/auth/console.log") or ""
    check("console.exit.denied_attempt_logged",
        contains(log, "CONSOLE_SHELL_DENIED")
            and contains(log, "reason=bad_password"))
    check("console.exit.handover_logged",
        contains(log, "CONSOLE_EXIT_TO_SHELL user=rootuser"))
end

---------------------------------------------------------------------------
-- console: "4. Write Client + Key to Disk" provisions the whole terminal
---------------------------------------------------------------------------

local function consoleDiskTests()
    local realPeripheral = peripheral
    ensureDir("/disk")
    local diskMount = "/disk"

    local function runAdmin(inputs)
        local out = {}
        setInputs(table.unpack(inputs))
        local realPrint = print
        local ok, err = pcall(function()
            print = function(text) out[#out + 1] = tostring(text) end
            dofile("/system/user_admin.lua")
        end)
        print = realPrint
        setInputs()
        return ok, err, table.concat(out, "\n")
    end

    local function useDrive()
        peripheral = {
            getNames = function() return { "left", "drive_1" } end,
            getType = function(name)
                if name == "left" then return "modem" end
                if name == "drive_1" then return "drive" end
                return nil
            end,
            call = function(name, method)
                if name ~= "drive_1" then return nil end
                if method == "isDiskPresent" then return true end
                if method == "getMountPath" then return diskMount end
                if method == "getDiskID" then return 1 end
                return nil
            end,
            wrap = function() return {} end,
        }
    end

    local function removeTree(path)
        if not fs.exists(path) then return end
        if fs.isDir(path) then
            for _, name in ipairs(fs.list(path)) do
                removeTree(path .. "/" .. name)
            end
            fs.delete(path)
        else
            fs.delete(path)
        end
    end

    local terminalKeys = dofile("/auth/terminal_keys.lua")
    local expectedKey = terminalKeys.get(TERMINAL_ID)
    local bundle = dofile("/auth/client_bundle.lua")

    -- 1. No drive: the flow must say so and write nothing.
    peripheral = {
        getNames = function() return { "left" } end,
        getType = function(name)
            if name == "left" then return "modem" end
            return nil
        end,
        call = function() return nil end,
        wrap = function() return {} end,
    }
    removeTree("/disk/auth")
    if fs.exists("/disk/install.lua") then fs.delete("/disk/install.lua") end
    if fs.exists("/disk/startup.lua") then fs.delete("/disk/startup.lua") end
    -- login, menu 5, submenu 4, pause, submenu 0, menu 0
    local okNoDrive, errNoDrive, textNoDrive =
        runAdmin({ "rootuser", "rootpw", "5", "4", "", "0", "0" })
    check("console.disk.no_drive_ran", okNoDrive, tostring(errNoDrive))
    check("console.disk.no_drive_reported",
        contains(textNoDrive, "no disk drive"))
    check("console.disk.no_drive_wrote_nothing",
        readRaw("/disk/auth/psk.txt") == nil
            and readRaw("/disk/install.lua") == nil
            and readRaw("/disk/startup.lua") == nil)

    -- 2. Drive present: client files, installer, key and id all land.
    useDrive()
    local okDrive, errDrive, textDrive =
        runAdmin({ "rootuser", "rootpw", "5", "4", TERMINAL_ID, "", "0", "0" })
    check("console.disk.write_ran", okDrive, tostring(errDrive))
    check("console.disk.reports_ok", contains(textDrive, "[OK] Wrote client + key for"))
    check("console.disk.psk_matches_db",
        readRaw("/disk/auth/psk.txt") == expectedKey, tostring(readRaw("/disk/auth/psk.txt")))
    check("console.disk.id_matches",
        readRaw("/disk/auth/terminal_id.txt") == TERMINAL_ID)
    check("console.disk.installer_written",
        readRaw("/disk/install.lua") == bundle.installer)
    local allOnDisk = true
    local firstMissing = nil
    for i = 1, #bundle.files do
        local entry = bundle.files[i]
        if readRaw("/disk/" .. entry.path) ~= entry.data then
            allOnDisk = false
            firstMissing = firstMissing or entry.path
        end
    end
    check("console.disk.client_files_match_bundle", allOnDisk, tostring(firstMissing))

    -- The packaged files must be the real terminal sources staged at their
    -- deploy paths. startup.lua is checked at /tests/expected_startup.lua
    -- because the test runner owns /startup.lua on this machine.
    local sourceMatches = true
    local firstMismatch = nil
    for i = 1, #bundle.files do
        local entry = bundle.files[i]
        local staged = "/" .. entry.path
        if entry.path == "startup.lua" then
            staged = "/tests/expected_startup.lua"
        end
        if readRaw("/disk/" .. entry.path) ~= readRaw(staged) then
            sourceMatches = false
            firstMismatch = firstMismatch or entry.path
        end
    end
    check("console.disk.client_files_match_sources", sourceMatches, tostring(firstMismatch))
    check("console.disk.no_server_files_leaked",
        not fs.exists("/disk/auth/users.db")
            and not fs.exists("/disk/auth/user_manager.lua")
            and not fs.exists("/disk/auth/terminal_keys.db"))

    -- 3. Installer: copy the floppy onto a fresh target root.
    local chunk, loadErr = loadfile("/disk/install.lua")
    check("console.disk.installer_loads", type(chunk) == "function", tostring(loadErr))
    local previousStartup = readRaw("/disk/startup.lua")
    if type(chunk) == "function" then
        local out = {}
        local realPrint = print
        local okInstall, installResult = pcall(function()
            print = function(text) out[#out + 1] = tostring(text) end
            return chunk("/installtest", "/disk")
        end)
        print = realPrint
        check("console.disk.installer_runs", okInstall and installResult == true,
            tostring(installResult))
        check("console.disk.installer_reports_ok",
            contains(table.concat(out, "\n"), "[OK] Installed Sentinel terminal"))
        local installedAll = true
        local firstBad = nil
        for i = 1, #bundle.files do
            local entry = bundle.files[i]
            if entry.path ~= "startup.lua"
                and readRaw("/installtest/" .. entry.path) ~= readRaw("/" .. entry.path) then
                installedAll = false
                firstBad = firstBad or entry.path
            end
        end
        if readRaw("/installtest/startup.lua") ~= previousStartup then
            installedAll = false
            firstBad = firstBad or "startup.lua"
        end
        check("console.disk.installed_client_matches", installedAll, tostring(firstBad))
        check("console.disk.installed_psk_matches",
            readRaw("/installtest/auth/psk.txt") == expectedKey)
        check("console.disk.installed_id_matches",
            readRaw("/installtest/auth/terminal_id.txt") == TERMINAL_ID)
        check("console.disk.installed_no_installer",
            not fs.exists("/installtest/install.lua"))
    end
    removeTree("/installtest")

    -- When run from the CraftOS shell ("disk/install") the installer finds the
    -- floppy directory from its own program path. The raw test environment has
    -- no shell API, so only that handle is stubbed here.
    removeTree("/installtestpath")
    local realShell = rawget(_G, "shell")
    rawset(_G, "shell", {
        getRunningProgram = function() return "disk/install.lua" end,
    })
    local outPathRun = {}
    local realPrintPath = print
    local okPathRun, pathResult = pcall(function()
        print = function(text) outPathRun[#outPathRun + 1] = tostring(text) end
        return chunk("/installtestpath")
    end)
    print = realPrintPath
    rawset(_G, "shell", realShell)
    check("console.disk.path_detected", okPathRun and pathResult == true,
        tostring(pathResult))
    check("console.disk.path_installed_psk",
        readRaw("/installtestpath/auth/psk.txt") == expectedKey)
    check("console.disk.path_installed_id",
        readRaw("/installtestpath/auth/terminal_id.txt") == TERMINAL_ID)
    check("console.disk.path_installed_startup",
        readRaw("/installtestpath/startup.lua") == previousStartup)
    check("console.disk.path_installed_core",
        readRaw("/installtestpath/system/kernel.lua") == readRaw("/system/kernel.lua")
            and readRaw("/installtestpath/auth/login.lua") == readRaw("/auth/login.lua"))
    removeTree("/installtestpath")

    -- 4. Unknown terminal id: refused, and the disk keeps the previous values.
    local okUnknown, errUnknown, textUnknown =
        runAdmin({ "rootuser", "rootpw", "5", "4", "no-such-id", "", "0", "0" })
    check("console.disk.unknown_ran", okUnknown, tostring(errUnknown))
    check("console.disk.unknown_refused",
        contains(textUnknown, "terminal id not registered"))
    check("console.disk.unknown_keeps_previous",
        readRaw("/disk/auth/psk.txt") == expectedKey
            and readRaw("/disk/startup.lua") == previousStartup)

    -- 5. Incomplete floppy: installer refuses and leaves the target untouched.
    local chunkBroken = loadfile("/disk/install.lua")
    ensureDir("/brokenfloppy")
    local outBroken = {}
    local realPrintBroken = print
    local okBroken, brokenResult = pcall(function()
        print = function(text) outBroken[#outBroken + 1] = tostring(text) end
        return chunkBroken("/brokentarget", "/brokenfloppy")
    end)
    print = realPrintBroken
    check("console.disk.installer_refuses_incomplete",
        okBroken and brokenResult == false, tostring(brokenResult))
    check("console.disk.incomplete_reports_missing",
        contains(table.concat(outBroken, "\n"), "incomplete Sentinel install disk"))
    check("console.disk.incomplete_wrote_nothing",
        not fs.exists("/brokentarget"))
    removeTree("/brokenfloppy")

    -- 6. Missing bundle: the console refuses before writing anything to disk.
    local bundleText = readRaw("/auth/client_bundle.lua")
    fs.delete("/auth/client_bundle.lua")
    local okNoBundle, errNoBundle, textNoBundle =
        runAdmin({ "rootuser", "rootpw", "5", "4", TERMINAL_ID, "", "0", "0" })
    writeFile("/auth/client_bundle.lua", bundleText)
    check("console.disk.no_bundle_ran", okNoBundle, tostring(errNoBundle))
    check("console.disk.no_bundle_reported",
        contains(textNoBundle, "/auth/client_bundle.lua is not loadable"))
    check("console.disk.no_bundle_keeps_previous",
        readRaw("/disk/auth/psk.txt") == expectedKey
            and readRaw("/disk/startup.lua") == previousStartup)

    peripheral = realPeripheral
    removeTree("/disk/auth")
    if fs.exists("/disk/install.lua") then fs.delete("/disk/install.lua") end
    if fs.exists("/disk/startup.lua") then fs.delete("/disk/startup.lua") end
end

---------------------------------------------------------------------------
-- audit: terminal signing with role -> audit server verification
---------------------------------------------------------------------------

local function findQueuedEvent()
    if not fs.exists("/audit_queue") then return nil, nil end
    local newest, newestSize = nil, -1
    for _, name in ipairs(fs.list("/audit_queue")) do
        if name:sub(-4) == ".evt" then
            local size = fs.getSize("/audit_queue/" .. name) or 0
            if size > newestSize then
                newest, newestSize = name, size
            end
        end
    end
    if not newest then return nil, nil end
    local path = "/audit_queue/" .. newest
    return path, textutils.unserialize(readFile(path))
end

---------------------------------------------------------------------------
-- airlock: two-door interlock + three Sentinel terminals + audit trail
---------------------------------------------------------------------------

local function airlockTests()
    -----------------------------------------------------------------------
    -- pure state machine: two doors, interlock, timed entry/exit cycles
    -----------------------------------------------------------------------
    local stateLib = dofile("/system/airlock_state.lua")
    local s = stateLib.new({ outer_hold_ms = 100, inner_hold_ms = 120, equalize_ms = 50 })
    local snap = stateLib.snapshot(s)
    check("airlock.state.initial_closed", snap.outer_open == false and snap.inner_open == false
        and snap.phase == "idle" and snap.busy == false, tostring(snap.phase))

    local okOpen, reasonOpen = stateLib.request(s, "OUTER_A", "open_outer", 1000)
    snap = stateLib.snapshot(s)
    check("airlock.state.outer_opens", okOpen == true and reasonOpen == "opened"
        and snap.outer_open == true and snap.inner_open == false, tostring(reasonOpen))

    local okLocked, reasonLocked = stateLib.request(s, "INNER", "open_inner", 1001)
    snap = stateLib.snapshot(s)
    check("airlock.state.inner_interlocked", okLocked == false
        and reasonLocked == "interlock_outer_open" and snap.inner_open == false
        and snap.outer_open == true, tostring(reasonLocked))
    local okStation, reasonStation = stateLib.request(s, "OUTER_A", "cycle_out", 1002)
    check("airlock.state.outer_station_restricted", okStation == false
        and reasonStation == "station_not_allowed", tostring(reasonStation))

    check("airlock.state.outer_closes",
        stateLib.request(s, "OUTER_A", "close_outer", 1010) == true)
    check("airlock.state.inner_opens",
        stateLib.request(s, "INNER", "open_inner", 1011) == true)
    snap = stateLib.snapshot(s)
    check("airlock.state.inner_open_phase", snap.inner_open == true and snap.outer_open == false
        and snap.phase == "manual_inner_open", tostring(snap.phase))
    local okOuterLocked, reasonOuterLocked = stateLib.request(s, "INNER", "open_outer", 1012)
    check("airlock.state.outer_interlocked", okOuterLocked == false
        and reasonOuterLocked == "interlock_inner_open", tostring(reasonOuterLocked))
    check("airlock.state.inner_closes",
        stateLib.request(s, "INNER", "close_inner", 1020) == true)

    local now = 2000
    local okCycle, reasonCycle = stateLib.request(s, "OUTER_A", "cycle_in", now)
    snap = stateLib.snapshot(s)
    check("airlock.state.entry_cycle_starts", okCycle == true and reasonCycle == "started"
        and snap.outer_open == true and snap.inner_open == false and snap.busy == true
        and snap.phase == "cycle_in_outer_open", tostring(snap.phase))
    local okBusy, reasonBusy = stateLib.request(s, "INNER", "open_inner", now + 1)
    check("airlock.state.cycle_rejects_other_actions", okBusy == false
        and reasonBusy == "busy", tostring(reasonBusy))
    check("airlock.state.cycle_not_early", stateLib.tick(s, now + 99) == false)
    check("airlock.state.entry_outer_closes_for_equalize", stateLib.tick(s, now + 100) == true)
    snap = stateLib.snapshot(s)
    check("airlock.state.entry_equalizing_both_closed", snap.outer_open == false
        and snap.inner_open == false and snap.busy == true
        and snap.phase == "cycle_in_equalizing", tostring(snap.phase))
    check("airlock.state.entry_equalize_not_early", stateLib.tick(s, now + 149) == false)
    check("airlock.state.entry_inner_opens", stateLib.tick(s, now + 150) == true)
    snap = stateLib.snapshot(s)
    check("airlock.state.entry_inner_phase", snap.outer_open == false and snap.inner_open == true
        and snap.busy == true and snap.phase == "cycle_in_inner_open", tostring(snap.phase))
    check("airlock.state.entry_inner_closes_done", stateLib.tick(s, now + 270) == true)
    snap = stateLib.snapshot(s)
    check("airlock.state.entry_done_idle", snap.outer_open == false and snap.inner_open == false
        and snap.busy == false and snap.phase == "idle", tostring(snap.phase))

    now = 3000
    local okOut, reasonOut = stateLib.request(s, "INNER", "cycle_out", now)
    snap = stateLib.snapshot(s)
    check("airlock.state.exit_cycle_starts", okOut == true and reasonOut == "started"
        and snap.inner_open == true and snap.outer_open == false and snap.busy == true
        and snap.phase == "cycle_out_inner_open", tostring(snap.phase))
    check("airlock.state.exit_inner_closes", stateLib.tick(s, now + 120) == true)
    snap = stateLib.snapshot(s)
    check("airlock.state.exit_equalizing", snap.outer_open == false and snap.inner_open == false
        and snap.phase == "cycle_out_equalizing", tostring(snap.phase))
    check("airlock.state.exit_outer_opens", stateLib.tick(s, now + 170) == true)
    snap = stateLib.snapshot(s)
    check("airlock.state.exit_outer_phase", snap.outer_open == true and snap.inner_open == false
        and snap.phase == "cycle_out_outer_open", tostring(snap.phase))
    check("airlock.state.exit_done_idle", stateLib.tick(s, now + 270) == true)
    snap = stateLib.snapshot(s)
    check("airlock.state.exit_done_closed", snap.outer_open == false and snap.inner_open == false
        and snap.busy == false, tostring(snap.phase))

    now = 4000
    check("airlock.state.abort_cycle_request", stateLib.request(s, "OUTER_B", "cycle_in", now) == true)
    stateLib.tick(s, now + 100)
    local okAbort, reasonAbort = stateLib.request(s, "OUTER_B", "abort", now + 110)
    snap = stateLib.snapshot(s)
    check("airlock.state.abort_closes_both", okAbort == true and reasonAbort == "aborted"
        and snap.outer_open == false and snap.inner_open == false and snap.busy == false
        and snap.phase == "idle", tostring(reasonAbort))
    local okAbort2, reasonAbort2 = stateLib.request(s, "OUTER_A", "abort", now + 120)
    check("airlock.state.abort_idle", okAbort2 == true and reasonAbort2 == "already_closed")
    local okStatus, reasonStatus, statusSnap = stateLib.request(s, "OUTER_A", "status", now + 130)
    check("airlock.state.status_readonly", okStatus == true and reasonStatus == "state"
        and statusSnap.outer_open == false and statusSnap.inner_open == false)

    -----------------------------------------------------------------------
    -- controller + signed terminal protocol against the fake modem/redstone
    -----------------------------------------------------------------------
    local oldId = readFile("/auth/terminal_id.txt")
    local oldPsk = readFile("/auth/psk.txt")
    local hadTerminalCfg = fs.exists("/auth/airlock_terminal.lua")
    local oldTerminalCfg = hadTerminalCfg and readFile("/auth/airlock_terminal.lua") or nil
    local oldHandler = bus.handler
    local stationIds = { "TERM-OUTER-A", "TERM-OUTER-B", "TERM-INNER" }
    local stationForId = {
        ["TERM-OUTER-A"] = "OUTER_A",
        ["TERM-OUTER-B"] = "OUTER_B",
        ["TERM-INNER"] = "INNER",
    }
    local keys = {}
    keys[oldId] = oldPsk
    local terminalKeys = dofile("/auth/terminal_keys.lua")
    for _, id in ipairs(stationIds) do
        terminalKeys.add(id)
        keys[id] = terminalKeys.get(id)
    end
    -- Add a temporary admin account so the suite can verify both sides of the
    -- per-action threshold (operator denied for cycles, admin allowed).
    local oldUsersDb = readFile("/auth/users.db")
    local usersWithAdmin = textutils.unserialize(oldUsersDb)
    usersWithAdmin.adminuser = { salt = "testsalt", hash = "testhash", role = "admin" }
    writeFile("/auth/users.db", textutils.serialize(usersWithAdmin))
    clearQueue()
    clearSent()
    clearRedstone()
    local controller = dofile("/system/airlock_controller.lua")
    local bootOk, bootErr = controller.boot()
    check("airlock.controller.boots", bootOk == true, tostring(bootErr))

    local function lastLevel(side)
        for i = #redstoneCalls, 1, -1 do
            if redstoneCalls[i].side == side then return redstoneCalls[i].level end
        end
        return nil
    end
    check("airlock.controller.boot_outputs_low",
        lastLevel("right") == 0 and lastLevel("left") == 0,
        tostring(lastLevel("right")) .. "/" .. tostring(lastLevel("left")))

    local airlockControllers = { controller }
    local fakeNow = 100000
    local handlerFailure = nil
    bus.handler = function(message, replyChannel)
        if type(message) == "table" and message.type == "airlock_request" then
            local handledAny = false
            local lastWhy = nil
            for _, ctrl in ipairs(airlockControllers) do
                local handled, why = ctrl.handleMessage(message, replyChannel, fakeNow)
                if handled then handledAny = true else lastWhy = why end
            end
            if handledAny then handlerFailure = nil else handlerFailure = lastWhy end
            return
        end
        if oldHandler then oldHandler(message, replyChannel) end
    end

    local function writeTerminalConfig(airlockId, station, channel)
        writeFile("/auth/airlock_terminal.lua", "return " .. textutils.serialize({
            airlock_id = airlockId or "A1",
            station = station,
            channel = channel or 3,
        }))
    end
    local function useStation(id, airlockId, station, channel)
        writeFile("/auth/terminal_id.txt", id)
        writeFile("/auth/psk.txt", keys[id] or "")
        writeTerminalConfig(airlockId or "A1", station or stationForId[id] or "OUTER_A", channel)
    end
    local function clientRequest(id, username, role, action, airlockId, station, channel)
        useStation(id, airlockId, station, channel)
        clearQueue()
        local client = dofile("/system/airlock_client.lua")
        return client.request(username, role, action)
    end

    local ok1, reason1, code1, state1 =
        clientRequest("TERM-OUTER-A", "alice", "operator", "open_outer")
    check("airlock.client.open_outer_ok", ok1 == true and code1 == nil,
        tostring(reason1) .. "/" .. tostring(code1))
    check("airlock.client.state_outer_open", state1 ~= nil and state1.outer_open == true
        and state1.inner_open == false and state1.phase == "manual_outer_open"
        and state1.station == "OUTER_A", state1 and state1.phase or "nil")
    check("airlock.controller.outer_output_high",
        lastLevel("right") == 15 and lastLevel("left") == 0,
        tostring(lastLevel("right")) .. "/" .. tostring(lastLevel("left")))

    local ok2, reason2, code2 = clientRequest("TERM-INNER", "alice", "operator", "open_inner")
    check("airlock.client.interlock_denied", ok2 == false and code2 == "denied"
        and reason2 == "interlock_outer_open", tostring(reason2) .. "/" .. tostring(code2))
    check("airlock.controller.inner_output_low", lastLevel("left") == 0)

    local ok3, reason3, code3 =
        clientRequest("TERM-OUTER-B", "adminuser", "admin", "cycle_out")
    check("airlock.controller.station_restricted", ok3 == false and code3 == "denied"
        and reason3 == "station_not_allowed", tostring(reason3))

    local okRole, reasonRole, codeRole =
        clientRequest("TERM-OUTER-A", "alice", "root", "status")
    check("airlock.controller.forged_role_denied", okRole == false and codeRole == "denied"
        and reasonRole == "role", tostring(reasonRole))

    local okGhost, _, codeGhost = clientRequest(oldId, "alice", "operator", "status")
    check("airlock.controller.unknown_terminal_silent", okGhost == false and codeGhost == "timeout",
        tostring(codeGhost))
    check("airlock.controller.unknown_terminal_no_handler_failure",
        handlerFailure == "unknown_terminal", tostring(handlerFailure))

    -- Replay: the same signed request twice must only actuate and answer once.
    local replayNonce = "airlock-replay-1"
    local replayData = "A1|TERM-OUTER-B|alice|operator|close_outer|" .. replayNonce
    local replayReq = {
        protocol = "sentinel_airlock_v2",
        type = "airlock_request",
        airlock_id = "A1",
        terminal_id = "TERM-OUTER-B",
        username = "alice",
        role = "operator",
        action = "close_outer",
        nonce = replayNonce,
        sig = crypto.sign("TERM-OUTER-B", replayData),
    }
    local responsesBefore = countSentMessage("airlock_response")
    local handledFirst, whyFirst = controller.handleMessage(replayReq, 4321, fakeNow)
    local handledSecond, whySecond = controller.handleMessage(replayReq, 4321, fakeNow)
    check("airlock.controller.replay_first_accepted", handledFirst == true, tostring(whyFirst))
    check("airlock.controller.replay_second_dropped",
        handledSecond == false and whySecond == "replay", tostring(whySecond))
    check("airlock.controller.replay_single_reply",
        countSentMessage("airlock_response") == responsesBefore + 1,
        tostring(countSentMessage("airlock_response") - responsesBefore))

    local badNonce = "airlock-badsig-1"
    local badReq = {
        protocol = "sentinel_airlock_v2",
        type = "airlock_request",
        airlock_id = "A1",
        terminal_id = "TERM-OUTER-B",
        username = "alice",
        role = "operator",
        action = "open_outer",
        nonce = badNonce,
        sig = crypto.sign("TERM-INNER",
            "A1|TERM-OUTER-B|alice|operator|open_outer|" .. badNonce),
    }
    local handledBad, whyBad = controller.handleMessage(badReq, 4321, fakeNow)
    check("airlock.controller.bad_signature_dropped",
        handledBad == false and whyBad == "signature", tostring(whyBad))
    clearQueue()

    -----------------------------------------------------------------------
    -- terminal UI -> controller -> Sentinel audit queue
    -----------------------------------------------------------------------
    local function clearAuditQueue()
        if fs.exists("/audit_queue") then
            for _, name in ipairs(fs.list("/audit_queue")) do
                fs.delete("/audit_queue/" .. name)
            end
        end
    end
    local function auditEvents()
        local events = {}
        if not fs.exists("/audit_queue") then return events end
        for _, name in ipairs(fs.list("/audit_queue")) do
            if name:sub(-4) == ".evt" then
                local event = textutils.unserialize(readFile("/audit_queue/" .. name))
                if type(event) == "table" then events[#events + 1] = event end
            end
        end
        return events
    end
    local function hasAuditEvent(events, terminalId, action, username, role)
        for _, event in ipairs(events) do
            if event.terminal_id == terminalId and event.action == action
                and event.username == username and event.role == role
                and event.protocol == "secure_auth_v5" and event.type == "audit_event" then
                local data = terminalId .. "|" .. username .. "|" .. role .. "|"
                    .. action .. "|" .. tostring(event.timestamp) .. "|" .. tostring(event.nonce)
                if crypto.verify(terminalId, data, event.sig) == true then return true end
            end
        end
        return false
    end
    local function uiPerform(stationId, stationName, username, role, action, airlockId, channel)
        useStation(stationId, airlockId or "A1", stationName, channel)
        clearQueue()
        local ui = dofile("/system/airlock_ui.lua")
        return ui.perform({ name = username, role = role }, action)
    end

    clearAuditQueue()
    local okAuditOpen, reasonAuditOpen =
        uiPerform("TERM-OUTER-A", "OUTER_A", "alice", "operator", "open_outer")
    check("airlock.ui.open_outer_ok", okAuditOpen == true, tostring(reasonAuditOpen))
    local events = auditEvents()
    check("airlock.audit.success_logged",
        hasAuditEvent(events, "TERM-OUTER-A", "AIRLOCK_A1_OPEN_OUTER", "alice", "operator"),
        "events=" .. tostring(#events))

    local okAuditDenied, reasonAuditDenied, codeAuditDenied =
        uiPerform("TERM-INNER", "INNER", "adminuser", "admin", "cycle_out")
    check("airlock.ui.interlock_denied", okAuditDenied == false and codeAuditDenied == "denied"
        and reasonAuditDenied == "interlock_outer_open", tostring(reasonAuditDenied))
    events = auditEvents()
    check("airlock.audit.denied_logged",
        hasAuditEvent(events, "TERM-INNER",
            "AIRLOCK_A1_CYCLE_OUT_DENIED_INTERLOCK_OUTER_OPEN", "adminuser", "admin"),
        "events=" .. tostring(#events))

    local okAbortUi, reasonAbortUi =
        uiPerform("TERM-INNER", "INNER", "alice", "operator", "abort")
    check("airlock.ui.abort_ok", okAbortUi == true and reasonAbortUi == "aborted",
        tostring(reasonAbortUi))
    events = auditEvents()
    check("airlock.audit.abort_logged",
        hasAuditEvent(events, "TERM-INNER", "AIRLOCK_A1_ABORT", "alice", "operator"),
        "events=" .. tostring(#events))
    check("airlock.controller.abort_outputs_low",
        lastLevel("right") == 0 and lastLevel("left") == 0)

    local okLowRole, _, codeLowRole =
        uiPerform("TERM-OUTER-A", "OUTER_A", "bob", "user", "open_outer")
    check("airlock.ui.low_role_refused", okLowRole == false and codeLowRole == "denied",
        tostring(codeLowRole))
    events = auditEvents()
    check("airlock.audit.low_role_logged",
        hasAuditEvent(events, "TERM-OUTER-A",
            "AIRLOCK_A1_OPEN_OUTER_DENIED_INSUFFICIENT_ROLE", "bob", "user"),
        "events=" .. tostring(#events))

    -- Operator is below the default "admin" threshold for automatic cycles:
    -- the controller denies the action without changing outputs or session.
    local okCycleDeniedUi, reasonCycleDeniedUi, codeCycleDeniedUi =
        uiPerform("TERM-OUTER-A", "OUTER_A", "alice", "operator", "cycle_in")
    check("airlock.ui.operator_cycle_denied", okCycleDeniedUi == false
        and codeCycleDeniedUi == "denied" and reasonCycleDeniedUi == "insufficient_role",
        tostring(reasonCycleDeniedUi) .. "/" .. tostring(codeCycleDeniedUi))
    events = auditEvents()
    check("airlock.audit.insufficient_role_logged",
        hasAuditEvent(events, "TERM-OUTER-A",
            "AIRLOCK_A1_CYCLE_IN_DENIED_INSUFFICIENT_ROLE", "alice", "operator"),
        "events=" .. tostring(#events))
    check("airlock.perms.denied_cycle_outputs_low",
        lastLevel("right") == 0 and lastLevel("left") == 0
        and controller.getState().phase == "idle", tostring(controller.getState().phase))

    -- Timed entry cycle through the real controller/client path (fake clock).
    fakeNow = 200000
    local okOpCycleOut, reasonOpCycleOut, codeOpCycleOut =
        clientRequest("TERM-INNER", "alice", "operator", "cycle_out")
    check("airlock.perms.operator_cycle_out_denied", okOpCycleOut == false
        and codeOpCycleOut == "denied" and reasonOpCycleOut == "insufficient_role",
        tostring(reasonOpCycleOut) .. "/" .. tostring(codeOpCycleOut))
    local okCycleClient, reasonCycleClient, codeCycleClient, cycleState =
        clientRequest("TERM-OUTER-A", "adminuser", "admin", "cycle_in")
    check("airlock.controller.entry_cycle_started", okCycleClient == true and codeCycleClient == nil
        and reasonCycleClient == "started" and cycleState ~= nil and cycleState.busy == true
        and lastLevel("right") == 15 and lastLevel("left") == 0,
        tostring(reasonCycleClient) .. "/" .. tostring(codeCycleClient))
    fakeNow = fakeNow + 4000
    controller.tick(fakeNow)
    local cs = controller.getState()
    check("airlock.controller.entry_equalize_outputs_low",
        cs.phase == "cycle_in_equalizing" and cs.outer_open == false and cs.inner_open == false
        and lastLevel("right") == 0 and lastLevel("left") == 0, tostring(cs.phase))
    fakeNow = fakeNow + 1500
    controller.tick(fakeNow)
    cs = controller.getState()
    check("airlock.controller.entry_inner_opens",
        cs.phase == "cycle_in_inner_open" and cs.inner_open == true and cs.outer_open == false
        and lastLevel("left") == 15 and lastLevel("right") == 0, tostring(cs.phase))
    fakeNow = fakeNow + 4000
    controller.tick(fakeNow)
    cs = controller.getState()
    check("airlock.controller.entry_finishes_closed",
        cs.phase == "idle" and cs.outer_open == false and cs.inner_open == false
        and lastLevel("right") == 0 and lastLevel("left") == 0, tostring(cs.phase))

    -----------------------------------------------------------------------
    -- two airlocks on the same network: same channel 3, separate airlock_id
    -----------------------------------------------------------------------
    local a2Ids = { "TERM-A2-OUTER-A", "TERM-A2-OUTER-B", "TERM-A2-INNER" }
    for _, id in ipairs(a2Ids) do
        terminalKeys.add(id)
        keys[id] = terminalKeys.get(id)
    end
    local controllerA2 = dofile("/system/airlock_controller.lua")
    local bootA2, bootA2Err = controllerA2.boot({
        protocol = "sentinel_airlock_v2",
        airlock_id = "A2",
        channel = 3,
        outer_side = "top",
        inner_side = "bottom",
        outer_hold_ms = 4000,
        inner_hold_ms = 4000,
        equalize_ms = 1500,
        require_role = "operator",
        nonce_window_ms = 15000,
        stations = {
            ["TERM-A2-OUTER-A"] = "OUTER_A",
            ["TERM-A2-OUTER-B"] = "OUTER_B",
            ["TERM-A2-INNER"] = "INNER",
        },
    })
    check("airlock.multi.second_controller_boots", bootA2 == true, tostring(bootA2Err))
    airlockControllers[#airlockControllers + 1] = controllerA2

    fakeNow = 300000
    local okA2, reasonA2, codeA2, stateA2 =
        clientRequest("TERM-A2-OUTER-A", "alice", "operator", "open_outer", "A2", "OUTER_A", 3)
    check("airlock.multi.second_airlock_opens", okA2 == true and reasonA2 == "opened"
        and stateA2 ~= nil and stateA2.outer_open == true and stateA2.airlock_id == "A2",
        tostring(reasonA2) .. "/" .. tostring(codeA2))
    check("airlock.multi.second_airlock_outputs_isolated",
        lastLevel("top") == 15 and lastLevel("bottom") == 0
        and lastLevel("right") == 0 and lastLevel("left") == 0,
        tostring(lastLevel("top")) .. "/" .. tostring(lastLevel("bottom"))
        .. "/" .. tostring(lastLevel("right")) .. "/" .. tostring(lastLevel("left")))
    local stateA1 = controller.getState()
    local stateA2b = controllerA2.getState()
    check("airlock.multi.first_airlock_untouched",
        stateA1.outer_open == false and stateA1.inner_open == false and stateA1.phase == "idle"
        and stateA2b.outer_open == true and stateA2b.phase == "manual_outer_open",
        tostring(stateA1.phase) .. "/" .. tostring(stateA2b.phase))

    -- A request carrying A1's id signed by an A2 terminal must not operate A2,
    -- and an A2 request naming an A1 terminal must not operate A1.
    local crossNonce1 = "airlock-cross-a1-1"
    local crossReq1 = {
        protocol = "sentinel_airlock_v2", type = "airlock_request",
        airlock_id = "A1", terminal_id = "TERM-A2-OUTER-A",
        username = "alice", role = "operator", action = "abort",
        nonce = crossNonce1,
        sig = crypto.sign("TERM-A2-OUTER-A",
            "A1|TERM-A2-OUTER-A|alice|operator|abort|" .. crossNonce1),
    }
    local a2Handled, a2Why = controllerA2.handleMessage(crossReq1, 4321, fakeNow)
    check("airlock.multi.wrong_airlock_id_dropped", a2Handled == false
        and a2Why == "airlock_mismatch", tostring(a2Why))
    local crossNonce2 = "airlock-cross-a2-1"
    local crossReq2 = {
        protocol = "sentinel_airlock_v2", type = "airlock_request",
        airlock_id = "A2", terminal_id = "TERM-OUTER-A",
        username = "alice", role = "operator", action = "abort",
        nonce = crossNonce2,
        sig = crypto.sign("TERM-OUTER-A",
            "A2|TERM-OUTER-A|alice|operator|abort|" .. crossNonce2),
    }
    local a1Handled, a1Why = controller.handleMessage(crossReq2, 4321, fakeNow)
    check("airlock.multi.cross_airlock_terminal_dropped", a1Handled == false
        and (a1Why == "airlock_mismatch" or a1Why == "unknown_terminal"), tostring(a1Why))
    check("airlock.multi.cross_attempt_no_state_change",
        controllerA2.getState().outer_open == true and controller.getState().outer_open == false)

    -- The audit action is namespaced with the airlock_id too.
    clearQueue()
    clearAuditQueue()
    local okA2Abort, reasonA2Abort =
        uiPerform("TERM-A2-OUTER-A", "OUTER_A", "alice", "operator", "abort", "A2")
    check("airlock.multi.second_airlock_abort_ok", okA2Abort == true
        and reasonA2Abort == "aborted", tostring(reasonA2Abort))
    events = auditEvents()
    check("airlock.multi.audit_namespaced",
        hasAuditEvent(events, "TERM-A2-OUTER-A", "AIRLOCK_A2_ABORT", "alice", "operator"),
        "events=" .. tostring(#events))
    check("airlock.multi.second_airlock_abort_outputs_low",
        lastLevel("top") == 0 and lastLevel("bottom") == 0)

    -- Restore the terminal identity and files used by later test groups.
    bus.handler = oldHandler
    clearQueue()
    clearSent()
    clearRedstone()
    clearAuditQueue()
    writeFile("/auth/terminal_id.txt", oldId or "")
    writeFile("/auth/psk.txt", oldPsk or "")
    if oldUsersDb then writeFile("/auth/users.db", oldUsersDb) end
    if hadTerminalCfg then
        writeFile("/auth/airlock_terminal.lua", oldTerminalCfg)
    elseif fs.exists("/auth/airlock_terminal.lua") then
        fs.delete("/auth/airlock_terminal.lua")
    end
    for _, id in ipairs(stationIds) do
        pcall(terminalKeys.remove, id)
    end
    for _, id in ipairs(a2Ids) do
        pcall(terminalKeys.remove, id)
    end
end

local function auditTests()
    local auditServer = dofile("/system/audit_server.lua")
    local booted = pcall(auditServer.boot)
    check("audit.server.boots", booted)

    local config = source("/auth/audit_config.lua")
    check("audit.config_v5", contains(config, "secure_auth_v5"))
    check("audit.config_role_check", contains(config, "role_check"))
    check("audit.config_reject_log", contains(config, "audit_reject.log"))

    local function lineCount(path)
        local text = readFile(path) or ""
        return select(2, text:gsub("\n", ""))
    end

    -- A well-signed event with an arbitrary role: enough to test the
    -- cross-check without pretending the terminal key is unknown.
    local forgedCount = 0
    local function signedEvent(username, role, action)
        forgedCount = forgedCount + 1
        local timestamp = tostring(os.epoch("utc"))
        local nonce = "forged-" .. tostring(forgedCount) .. "-" .. timestamp
        local data = TERMINAL_ID .. "|" .. username .. "|" .. role .. "|"
            .. action .. "|" .. timestamp .. "|" .. nonce
        return {
            protocol = "secure_auth_v5",
            type = "audit_event",
            terminal_id = TERMINAL_ID,
            username = username,
            role = role,
            action = action,
            timestamp = timestamp,
            nonce = nonce,
            sig = crypto.sign(TERMINAL_ID, data),
        }
    end

    if fs.exists("/audit_queue") then
        for _, name in ipairs(fs.list("/audit_queue")) do
            fs.delete("/audit_queue/" .. name)
        end
    end

    local terminalAudit = dofile("/system/audit.lua")
    local logged = terminalAudit.log("alice", "operator", "OPEN_VAULT")
    check("audit.client.log_ok", logged == true)

    local path, event = findQueuedEvent()
    check("audit.client.event_queued", path ~= nil and type(event) == "table")
    if type(event) == "table" then
        check("audit.client.role_field", event.role == "operator", event.role)
        local data = TERMINAL_ID .. "|alice|operator|OPEN_VAULT|"
            .. tostring(event.timestamp) .. "|" .. tostring(event.nonce)
        check("audit.client.signature_includes_role",
            crypto.verify(TERMINAL_ID, data, event.sig) == true)

        local accepted = auditServer.handleEvent(2, event)
        check("audit.server.role_event_accepted", accepted == true)
        local logText = source("/logs/seg_0001.log")
        check("audit.server.log_has_role", contains(logText, "ROLE=operator"))

        -- Cross-check: a genuine signature with a forged role claim must be
        -- dropped, alarmed in /auth/audit_reject.log, and never acked.
        if fs.exists("/auth/audit_reject.log") then
            fs.delete("/auth/audit_reject.log")
        end
        local segmentBefore = lineCount("/logs/seg_0001.log")
        local acksBefore = countSentMessage("audit_ack")
        local forged = signedEvent("alice", "root", "OPEN_VAULT")
        check("audit.server.forged_role_rejected",
            auditServer.handleEvent(2, forged) == false)
        check("audit.server.forged_role_no_log",
            lineCount("/logs/seg_0001.log") == segmentBefore)
        check("audit.server.forged_role_no_ack",
            countSentMessage("audit_ack") == acksBefore)
        local rejectText = readFile("/auth/audit_reject.log") or ""
        check("audit.server.forged_role_alarm",
            contains(rejectText, "REJECT reason=role_mismatch")
            and contains(rejectText, "TERMINAL=" .. TERMINAL_ID)
            and contains(rejectText, "USER=alice")
            and contains(rejectText, "CLAIMED=root")
            and contains(rejectText, "REAL=operator"), rejectText)

        -- A username that has no account at all is just as forged.
        local ghost = signedEvent("ghost", "admin", "OPEN_VAULT")
        check("audit.server.unknown_user_rejected",
            auditServer.handleEvent(2, ghost) == false)
        rejectText = readFile("/auth/audit_reject.log") or ""
        check("audit.server.unknown_user_alarm",
            contains(rejectText, "REJECT reason=unknown_user")
            and contains(rejectText, "USER=ghost"), rejectText)

        -- The empty role is the "no role issued" sentinel of failed logins,
        -- which claims no privilege and must still be accepted.
        local failEvent = signedEvent("alice", "", "LOGIN_FAIL")
        check("audit.server.empty_role_accepted",
            auditServer.handleEvent(2, failEvent) == true)

        -- The terminal normalises guest to user, so the stored "guest" role
        -- and the claimed "user" role must compare equal.
        local aliasEvent = signedEvent("bob", "user", "OPEN_VAULT")
        check("audit.server.guest_alias_accepted",
            auditServer.handleEvent(2, aliasEvent) == true)

        -- A role-less event (or the old 5-field signature) is rejected.
        local timestamp = tostring(os.epoch("utc"))
        local nonce = "roleless-" .. tostring(os.epoch("utc"))
        local roleless = {
            protocol = "secure_auth_v5",
            type = "audit_event",
            terminal_id = TERMINAL_ID,
            username = "alice",
            action = "OPEN_VAULT",
            timestamp = timestamp,
            nonce = nonce,
            sig = crypto.sign(TERMINAL_ID,
                TERMINAL_ID .. "|alice|OPEN_VAULT|" .. timestamp .. "|" .. nonce),
        }
        local okRoleless = auditServer.handleEvent(2, roleless)
        check("audit.server.role_required", okRoleless == false)

        local nonce2 = "old-sig-" .. tostring(os.epoch("utc"))
        local old = {
            protocol = "secure_auth_v5",
            type = "audit_event",
            terminal_id = TERMINAL_ID,
            username = "alice",
            role = "operator",
            action = "OPEN_VAULT",
            timestamp = timestamp,
            nonce = nonce2,
            sig = crypto.sign(TERMINAL_ID,
                TERMINAL_ID .. "|alice|OPEN_VAULT|" .. timestamp .. "|" .. nonce2),
        }
        check("audit.server.old_signature_rejected",
            auditServer.handleEvent(2, old) == false)
    end
end

---------------------------------------------------------------------------
-- run
---------------------------------------------------------------------------

print("SENTINEL OFFLINE SUITE")
print("Protocol: secure_auth_v5")

ensureDir("/auth")
ensureDir("/system")

staticTests()
rolePolicyTests()
prepareDatabases()
serverAuthTests()
serverOpenTests()
clientLoginTests()
offlineLoginTests()
clientOpenTests()
uiDeniedTests()
consoleExitTests()
consoleDiskTests()
airlockTests()
auditTests()

print("OFFLINE_PASS " .. tostring(pass))
print("OFFLINE_FAIL " .. tostring(fail))
print("OFFLINE_GROUPS 13")
print("OFFLINE_RESULT pass=" .. tostring(pass) .. " fail=" .. tostring(fail))
print("TEST_DONE")
