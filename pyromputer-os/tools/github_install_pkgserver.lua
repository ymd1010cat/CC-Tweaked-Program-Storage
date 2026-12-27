-- github_install_pkgserver.lua - deploy a dedicated psh package repository
-- server over HTTP from GitHub raw, directly from a CraftOS shell.
--
-- Run on a BLANK/dedicated CraftOS computer with the HTTP API enabled:
--
--   wget run https://gh-proxy.org/https://raw.githubusercontent.com/ymd1010cat/CC-Tweaked-Program-Storage/main/pyromputer-os/tools/github_install_pkgserver.lua --key=<shared-secret>
--
-- This installs the same server-side files as the release package's pkgserver/
-- directory: pkgserver.lua, netd.lua, their 18-module lib/ closure, all 22 rpv
-- modules, the gnome example package (repo/gnome) and etc/pkg.conf.example.
-- It then writes /etc/pkg.conf and a tiny /startup.lua that launches
-- /pkgserver.lua, so the next reboot serves the repository. The installer
-- itself never starts the server in the foreground.
--
-- Options:
--   --key=SECRET          shared channel key; required unless --no-config
--   --channel=pkg-repo    application protocol name shared with clients
--   --modem=back          server modem side (modem_side= in pkg.conf)
--   --transport=rednet    rednet (default) or rpv; both ends must match
--   --repo-dir=/repo      repository directory served to clients
--   --rpv-channel=4700    RPV layer-2 modem channel (transport=rpv only)
--   --rpv-side=back       RPV interface side (defaults to --modem)
--   --rpv-cidr=ADDR/PFX   optional explicit RPV address (default 10.0.4.<id>/24)
--   --rpv-mtu=512         RPV interface MTU
--   --target=/            absolute filesystem root to install into
--   --source=URL          override the raw repository base URL (mirror/tests)
--   --force               allow overwriting files from a previous install
--   --no-config           do not write /etc/pkg.conf (key is then not required)
--   --no-startup          do not write /startup.lua (start pkgserver manually)
--
-- The script is for a dedicated server machine. It refuses existing install
-- files unless --force is given, because /lib and /rpv overlap a client OS.
-- Everything is downloaded into memory and checked for HTTP 200 first; if any
-- fetch fails nothing is written. /startup.lua is written last.

local DEFAULT_SOURCE = "https://gh-proxy.org/https://raw.githubusercontent.com/ymd1010cat/CC-Tweaked-Program-Storage/main/pyromputer-os"
local SOURCE = DEFAULT_SOURCE

local ROOT_FILES = { "pkgserver.lua", "netd.lua" }

local LIB_FILES = {
    "audit.lua", "bitops.lua", "checksum.lua", "crypto.lua", "cwd.lua",
    "jobs.lua", "logrotate.lua", "mounts.lua", "netcfg.lua", "osguard.lua",
    "perm.lua", "rexec.lua", "rpvnet.lua", "sha256.lua", "space.lua",
    "sysinfo.lua", "time.lua", "xfer.lua",
}

local RPV_FILES = {
    "arp.lua", "compat.lua", "conn.lua", "crypto.lua", "dv.lua",
    "fabric.lua", "icmp.lua", "ip.lua", "link.lua", "loader.lua",
    "mcast.lua", "nat.lua", "node-start.lua", "node.lua", "qos.lua",
    "route.lua", "services.lua", "topo.lua", "udp.lua", "util.lua",
    "wan.lua", "wansec.lua",
}

local GNOME_FILES = {
    "bin/desktop.lua",
    "lib/gnome/apps.lua", "lib/gnome/apps/calc.lua",
    "lib/gnome/apps/console.lua", "lib/gnome/apps/editor.lua",
    "lib/gnome/apps/files.lua", "lib/gnome/apps/settings.lua",
    "lib/gnome/apps/shellwin.lua", "lib/gnome/apps/taskman.lua",
    "lib/gnome/apps/terminal.lua", "lib/gnome/desktop.lua",
    "lib/gnome/fmt.lua", "lib/gnome/screen.lua", "manifest",
}

local function trim_slash(path)
    path = tostring(path or "/")
    path = path:gsub("/+$", "")
    if path == "" then return "/" end
    return path
end

local function join(root, rel)
    if root == "/" then return "/" .. rel end
    return root .. "/" .. rel
end

local function ensure_dir(path)
    if path == nil or path == "" or path == "/" or path == "." then return end
    if fs.exists(path) then
        if fs.isDir and not fs.isDir(path) then
            error(path .. " exists but is not a directory")
        end
        return
    end
    local parent = path:match("^(.*)/[^/]+$")
    if parent and parent ~= "" and parent ~= path then ensure_dir(parent) end
    local ok, err = pcall(fs.makeDir, path)
    if not ok and not fs.exists(path) then
        error("cannot create directory " .. path .. ": " .. tostring(err))
    end
end

local function one_line(value)
    return type(value) == "string" and value ~= "" and not value:find("[\r\n]") and not value:find("%z")
end

local function show_usage()
    print("Usage: github_install_pkgserver.lua --key=<shared-secret> [options]")
    print("  --key=SECRET         shared key written to /etc/pkg.conf (required unless --no-config)")
    print("  --channel=NAME       protocol/channel name (default pkg-repo)")
    print("  --modem=back         modem side (default back)")
    print("  --transport=rednet   rednet or rpv; clients must use the same one")
    print("  --repo-dir=/repo     directory containing packages (default /repo)")
    print("  --rpv-channel=4700   RPV layer-2 channel when transport=rpv")
    print("  --rpv-side=back      RPV interface side (defaults to --modem)")
    print("  --rpv-cidr=ADDR/PFX  optional explicit RPV address")
    print("  --rpv-mtu=512        RPV interface MTU")
    print("  --target=/           absolute install root")
    print("  --source=URL         raw repository mirror base")
    print("  --force              overwrite an existing install")
    print("  --no-config          do not write /etc/pkg.conf")
    print("  --no-startup         do not write /startup.lua")
    print("Example:")
    print("  wget run <this script URL> --key=change-me --transport=rednet --modem=back")
end

local function parse_args(argv)
    local o = {
        target = "/", force = false, write_config = true, write_startup = true,
        key = nil, channel = "pkg-repo", modem = "back", transport = "rednet",
        repo_dir = "/repo", rpv_channel = 4700, rpv_side = nil,
        rpv_cidr = nil, rpv_mtu = 512, help = false,
    }
    local setters = {
        key = function(v) o.key = v end,
        channel = function(v) o.channel = v end,
        modem = function(v) o.modem = v end,
        transport = function(v) o.transport = tostring(v):lower() end,
        ["repo-dir"] = function(v) o.repo_dir = v end,
        ["rpv-channel"] = function(v) o.rpv_channel = v end,
        ["rpv-side"] = function(v) o.rpv_side = v end,
        ["rpv-cidr"] = function(v) o.rpv_cidr = v end,
        ["rpv-mtu"] = function(v) o.rpv_mtu = v end,
        target = function(v) o.target = v end,
        source = function(v) SOURCE = v end,
    }
    for _, raw in ipairs(argv or {}) do
        local a = tostring(raw)
        if a == "--help" or a == "-h" then
            o.help = true
        elseif a == "--force" or a == "-f" then
            o.force = true
        elseif a == "--no-config" then
            o.write_config = false
        elseif a == "--no-startup" then
            o.write_startup = false
        elseif a:sub(1, 2) == "--" then
            local k, v = a:match("^%-%-([%w%-]+)=(.*)$")
            if not k or not setters[k] then return nil, "unknown option " .. a end
            setters[k](v)
        elseif a:sub(1, 1) == "-" then
            return nil, "unknown option " .. a
        elseif o._positional then
            return nil, "unexpected extra argument " .. a
        else
            o.target = a
            o._positional = true
        end
    end
    o.target = trim_slash(o.target)
    o.modem = tostring(o.modem):lower()
    o.rpv_side = tostring(o.rpv_side or o.modem):lower()
    o.rpv_channel = tonumber(o.rpv_channel)
    o.rpv_mtu = tonumber(o.rpv_mtu)
    if o.target:sub(1, 1) ~= "/" or o.target:find("://", 1, true) then
        return nil, "invalid target '" .. o.target .. "' (use an absolute path such as /)"
    end
    if o.transport ~= "rednet" and o.transport ~= "rpv" then
        return nil, "transport must be rednet or rpv"
    end
    for _, name in ipairs({ "channel", "modem", "repo_dir", "rpv_side" }) do
        if not one_line(o[name]) then return nil, "invalid " .. name end
    end
    if o.repo_dir:sub(1, 1) ~= "/" then return nil, "repo-dir must be an absolute path" end
    if not o.rpv_channel or o.rpv_channel ~= math.floor(o.rpv_channel)
        or o.rpv_channel < 1 or o.rpv_channel > 65532 then
        return nil, "rpv-channel must be an integer 1..65532"
    end
    if not o.rpv_mtu or o.rpv_mtu ~= math.floor(o.rpv_mtu) or o.rpv_mtu < 68 then
        return nil, "rpv-mtu must be an integer >= 68"
    end
    if o.rpv_cidr ~= nil then
        if not one_line(o.rpv_cidr) or not o.rpv_cidr:match("^%d+%.%d+%.%d+%.%d+/%d+$") then
            return nil, "rpv-cidr must look like 10.0.4.5/24"
        end
    end
    if o.write_config then
        if o.key == nil or o.key == "" then
            return nil, "--key=<shared-secret> is required when writing config (or pass --no-config)"
        end
        if not one_line(o.key) then return nil, "invalid key" end
    elseif o.key ~= nil and not one_line(o.key) then
        return nil, "invalid key"
    end
    return o
end

local function fetch(rel)
    local url = SOURCE:gsub("/+$", "") .. "/" .. rel
    local ok, res, err = pcall(http.get, url)
    if not ok then return nil, tostring(res) end
    if not res then return nil, tostring(err or "http request failed") end
    local code = 200
    if type(res.getResponseCode) == "function" then
        local cok, value = pcall(res.getResponseCode)
        if cok and type(value) == "number" then code = value end
    end
    if code ~= 200 then
        pcall(res.close)
        return nil, "HTTP " .. tostring(code)
    end
    -- readAll returns the exact body. Do not use response.read(count) for a
    -- short final chunk on CraftOS-PC: it fills the missing bytes with stale
    -- buffer content. Yield before close so the 100 KB gnome desktop source
    -- does not trip the watchdog at close time.
    local rok, data = pcall(res.readAll)
    if sleep then sleep(0.01) end
    pcall(res.close)
    if sleep then sleep(0.01) end
    if not rok then return nil, tostring(data) end
    if type(data) ~= "string" or data == "" then return nil, "empty response body" end
    return data
end

local function write_file(path, data)
    ensure_dir(path:match("^(.*)/[^/]+$"))
    local f, err = fs.open(path, "wb")
    if not f then return false, tostring(err or "cannot open for writing (disk full or read-only?)") end
    local ok, werr = pcall(function()
        local pos, chunk_bytes = 1, 8192
        while pos <= #data do
            local last = math.min(pos + chunk_bytes - 1, #data)
            f.write(data:sub(pos, last))
            pos = last + 1
            if pos <= #data and sleep then sleep(0.01) end
        end
    end)
    f.close()
    if not ok then return false, tostring(werr) end
    return true
end

local function config_text(o, computer_id)
    local lines = {
        "-- generated by tools/github_install_pkgserver.lua",
        "server_id=" .. tostring(computer_id),
        "modem_side=" .. o.modem,
        "channel=" .. o.channel,
        "key=" .. tostring(o.key),
        "repo_dir=" .. o.repo_dir,
        "transport=" .. o.transport,
    }
    if o.transport == "rpv" then
        lines[#lines + 1] = "rpv_side=" .. o.rpv_side
        lines[#lines + 1] = "rpv_channel=" .. tostring(o.rpv_channel)
        lines[#lines + 1] = "rpv_mtu=" .. tostring(o.rpv_mtu)
        lines[#lines + 1] = "rpv_cidr=" .. (o.rpv_cidr or ("10.0.4." .. tostring(computer_id) .. "/24"))
    end
    return table.concat(lines, "\n") .. "\n"
end

local function main(argv)
    local o, oerr = parse_args(argv)
    if not o then
        print("ERROR: " .. tostring(oerr))
        show_usage()
        return false
    end
    if o.help then show_usage() return true end
    if type(http) ~= "table" or type(http.get) ~= "function" then
        print("ERROR: the CraftOS HTTP API is not enabled on this computer.")
        return false
    end
    local computer_id = 0
    if type(os) == "table" and type(os.getComputerID) == "function" then
        computer_id = tonumber(os.getComputerID()) or 0
    end

    -- source relative to pyromputer-os/ -> destination relative to target root
    local entries = {}
    local function add(src, dest) entries[#entries + 1] = { src = src, dest = dest } end
    for _, rel in ipairs(LIB_FILES) do add("lib/" .. rel, "lib/" .. rel) end
    for _, rel in ipairs(RPV_FILES) do add("rpv/" .. rel, "rpv/" .. rel) end
    for _, rel in ipairs(GNOME_FILES) do add("tools/pkgs/gnome/" .. rel, "repo/gnome/" .. rel) end
    add("THIRD_PARTY_LICENSES", "repo/gnome/THIRD_PARTY_LICENSES")
    add("etc/pkg.conf", "etc/pkg.conf.example")
    for _, rel in ipairs(ROOT_FILES) do add(rel, rel) end

    local generated = {}
    if o.write_config then
        generated[#generated + 1] = { dest = "etc/pkg.conf", data = config_text(o, computer_id) }
    end
    if o.write_startup then
        generated[#generated + 1] = {
            dest = "startup.lua",
            data = "-- written by tools/github_install_pkgserver.lua\n"
                .. "shell.run(\"" .. join(o.target, "pkgserver.lua") .. "\")\n",
        }
    end

    local conflicts = {}
    for _, e in ipairs(entries) do
        if fs.exists(join(o.target, e.dest)) then conflicts[#conflicts + 1] = e.dest end
    end
    for _, g in ipairs(generated) do
        if fs.exists(join(o.target, g.dest)) then conflicts[#conflicts + 1] = g.dest end
    end
    if #conflicts > 0 and not o.force then
        print("ERROR: target already contains package-server files: " .. table.concat(conflicts, ", "))
        print("Use a blank dedicated computer, or pass --force to overwrite (it may replace lib/ and rpv/).")
        return false
    end

    print(string.format("psh pkgserver online deploy: %d files -> %s", #entries, o.target))
    print("source: " .. SOURCE)
    local downloaded, bytes = {}, 0
    for i, e in ipairs(entries) do
        local data, err = fetch(e.src)
        if not data then
            print(string.format("[%d/%d] FAILED %s: %s", i, #entries, e.src, tostring(err)))
            print(string.format("PSH_PKGSERVER_INSTALL_FAIL downloaded=0 failed=%d (nothing written)", #entries - (i - 1)))
            return false
        end
        downloaded[#downloaded + 1] = { dest = e.dest, data = data }
        bytes = bytes + #data
        print(string.format("[%d/%d] fetched %s (%d B)", i, #entries, e.src, #data))
        if sleep then sleep(0.02) end
    end
    for _, g in ipairs(generated) do
        downloaded[#downloaded + 1] = g
        bytes = bytes + #g.data
    end
    print(string.format("downloaded %d files, writing %d files (%d bytes)", #entries, #downloaded, bytes))

    local written, failed, written_bytes = 0, 0, 0
    for _, item in ipairs(downloaded) do
        local dest = join(o.target, item.dest)
        local ok, werr = write_file(dest, item.data)
        if ok then
            written = written + 1
            written_bytes = written_bytes + #item.data
            print(string.format("[%d/%d] wrote %s", written, #downloaded, dest))
        else
            failed = failed + 1
            print("FAILED " .. dest .. ": " .. tostring(werr))
        end
        if sleep then sleep(0.01) end
    end
    if failed > 0 then
        print(string.format("PSH_PKGSERVER_INSTALL_FAIL written=%d failed=%d bytes=%d target=%s",
            written, failed, written_bytes, o.target))
        return false
    end
    print(string.format("PSH_PKGSERVER_INSTALL_OK files=%d bytes=%d target=%s transport=%s channel=%s modem_side=%s repo_dir=%s autostart=%s config=%s",
        written, written_bytes, o.target, o.transport, o.channel, o.modem, o.repo_dir,
        tostring(o.write_startup), tostring(o.write_config)))
    if o.write_startup then
        print("Reboot this dedicated computer to serve the repository (startup.lua runs pkgserver.lua).")
    else
        print("Run: shell.run(\"" .. join(o.target, "pkgserver.lua") .. "\")")
    end
    print("Clients need server_id=" .. tostring(computer_id) .. ", channel=" .. o.channel
        .. ", the same key, transport=" .. o.transport .. " and matching modem/rpv settings.")
    return true
end

local args = { ... }

if rawget(_G, "PSH_PKGSERVER_INSTALL_TEST") then
    return { main = main, parse_args = parse_args, config_text = config_text,
             ROOT_FILES = ROOT_FILES, LIB_FILES = LIB_FILES, RPV_FILES = RPV_FILES,
             GNOME_FILES = GNOME_FILES, fetch = fetch, write_file = write_file }
end

local ok, result = pcall(main, args)
if not ok then
    print("PSH_PKGSERVER_INSTALL_FAIL " .. tostring(result))
    error(result, 0)
end
if not result then error("psh package server online deploy failed", 0) end
