-- github_install.lua - install Pyroet OS straight from GitHub into CraftOS.
--
-- Run inside CraftOS (the HTTP API must be enabled):
--
--   wget run https://gh-proxy.org/https://raw.githubusercontent.com/ymd1010cat/CC-Tweaked-Program-Storage/main/pyroet-os/tools/github_install.lua
--   wget run https://gh-proxy.org/https://raw.githubusercontent.com/ymd1010cat/CC-Tweaked-Program-Storage/main/pyroet-os/tools/github_install.lua /disk
--   wget run https://gh-proxy.org/https://raw.githubusercontent.com/ymd1010cat/CC-Tweaked-Program-Storage/main/pyroet-os/tools/github_install.lua / --force
--
-- Default target is "/" (the computer's own filesystem). "/disk" is useful
-- when a rescue computer writes the image onto a floppy. --force allows
-- overwriting an existing /system tree; normal in-system upgrades should use
-- the OTA client (desktop: appstore -> System update) instead.
--
-- The installed tree is the production Pyroet OS root filesystem layout:
--
--   /startup.lua           ROM starter (written last, only after every file)
--   /system/**             kernel, rpv subset, net services, system apps
--   /recovery/**           EDL-style rescue tools
--   /etc/install.set       image manifest (optional, used by Settings)
--   /pkgs/*.app/**         sample packages (optional, not image payload)
--
-- Every file is fetched into memory first. If any download fails, nothing is
-- written; on success files are written in dependency order and startup.lua
-- last, so an interrupted first install does not auto-run a half image.

local DEFAULT_REPO = "https://gh-proxy.org/https://raw.githubusercontent.com/ymd1010cat/CC-Tweaked-Program-Storage/main/pyroet-os"
local REPO = DEFAULT_REPO

local SYSTEM_FILES = {
    "boot.lua",
    "kernel/apps.lua", "kernel/desktop.lua", "kernel/init.lua",
    "kernel/installer.lua", "kernel/ota.lua", "kernel/permissions.lua",
    "net/dns.lua", "net/hosts.lua", "net/rhtp.lua", "net/rhtp_secure.lua",
    "net/service.lua",
    "rpv/arp.lua", "rpv/conn.lua", "rpv/crypto.lua", "rpv/ip.lua",
    "rpv/link.lua", "rpv/loader.lua", "rpv/node.lua", "rpv/route.lua",
    "rpv/udp.lua", "rpv/util.lua",
    "startup.lua",
    "system/appstore.app/main.lua", "system/appstore.app/manifest.lua",
    "system/installer.app/main.lua", "system/installer.app/manifest.lua",
    "system/launcher.app/main.lua", "system/launcher.app/manifest.lua",
    "system/settings.app/main.lua", "system/settings.app/manifest.lua",
}

local RECOVERY_FILES = {
    "bootstrap.lua", "flash.lua", "proto.lua",
}

local EXAMPLE_FILES = {
    "files.app/main.lua", "files.app/manifest.lua",
    "net.app/main.lua", "net.app/manifest.lua",
    "web.app/main.lua", "web.app/manifest.lua",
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

local function fetch(rel)
    local url = REPO:gsub("/+$", "") .. "/" .. rel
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
    local rok, data = pcall(res.readAll)
    pcall(res.close)
    if not rok then return nil, tostring(data) end
    if type(data) ~= "string" then return nil, "empty response body" end
    return data
end

local function write_file(path, data)
    ensure_dir(path:match("^(.*)/[^/]+$"))
    local f, err = fs.open(path, "wb")
    if not f then return false, tostring(err or "cannot open for writing (disk full or read-only?)") end
    local ok, werr = pcall(function() f.write(data) end)
    f.close()
    if not ok then return false, tostring(werr) end
    return true
end

-- Download everything into memory first; returns entries or nil, failures.
local function download_all(entries)
    local downloaded, failures = {}, {}
    local bytes = 0
    for i, entry in ipairs(entries) do
        local data, err = fetch(entry[1])
        if not data then
            failures[#failures + 1] = entry[1] .. ": " .. tostring(err)
            print(string.format("[%d/%d] FAILED %s: %s", i, #entries, entry[1], tostring(err)))
        else
            downloaded[#downloaded + 1] = { src = entry[1], dest = entry[2], data = data }
            bytes = bytes + #data
            print(string.format("[%d/%d] fetched %s (%d B)", i, #entries, entry[1], #data))
        end
        if sleep then sleep(0.03) end
    end
    if #failures > 0 then return nil, failures end
    return downloaded, bytes
end

local function show_usage()
    print("Usage: github_install.lua [target] [--force] [--repo=URL]")
    print("  target   filesystem directory to install into (default /)")
    print("  --force  allow installing over an existing /system tree")
    print("  --repo   override the raw repository base URL")
    print("Examples:")
    print("  wget run <this script URL>")
    print("  wget run <this script URL> /disk --force")
end

local function main(argv)
    local target = "/"
    local force = false
    for _, raw in ipairs(argv or {}) do
        local a = tostring(raw)
        if a == "--force" or a == "-f" then
            force = true
        elseif a == "--help" or a == "-h" then
            show_usage()
            return true
        elseif a:sub(1, 7) == "--repo=" then
            REPO = a:sub(8)
        elseif a:sub(1, 1) == "-" then
            print("ERROR: unknown option " .. a)
            show_usage()
            return false
        else
            target = a
        end
    end
    target = trim_slash(target)
    -- wget run puts its own command line ("wget", "run", URL) in the global
    -- `arg` table, while the script's real arguments arrive in `...`. Never
    -- fall back to `arg` here or a URL becomes an install target (and a huge
    -- bogus directory). Only absolute targets are accepted.
    if target:sub(1, 1) ~= "/" or target:find("://", 1, true) then
        print("ERROR: invalid target '" .. target .. "' (use an absolute path such as / or /disk)")
        return false
    end

    if type(http) ~= "table" or type(http.get) ~= "function" then
        print("ERROR: the CraftOS HTTP API is not enabled on this computer.")
        print("Enable http in the server/client config, or use the offline release package.")
        return false
    end
    if fs.exists(join(target, "system")) and not force then
        print("ERROR: " .. join(target, "system") .. " already exists.")
        print("A running Pyroet OS should be upgraded with OTA (appstore -> System update).")
        print("To reinstall/replace it from GitHub anyway, add --force.")
        return false
    end

    -- source path relative to pyroet-os/ -> destination relative to target root
    local entries = {}
    for _, rel in ipairs(SYSTEM_FILES) do
        if rel ~= "startup.lua" then entries[#entries + 1] = { "system/" .. rel, "system/" .. rel } end
    end
    for _, rel in ipairs(RECOVERY_FILES) do
        entries[#entries + 1] = { "recovery/" .. rel, "recovery/" .. rel }
    end
    entries[#entries + 1] = { "install.set", "etc/install.set" }
    for _, rel in ipairs(EXAMPLE_FILES) do
        entries[#entries + 1] = { "examples/" .. rel, "pkgs/" .. rel }
    end
    entries[#entries + 1] = { "system/startup.lua", "system/startup.lua" }
    -- ROM starter is written last, only after every other file landed.
    entries[#entries + 1] = { "startup.lua", "startup.lua" }

    print("Pyroet OS online install: " .. #entries .. " files -> " .. target)
    print("source: " .. REPO)
    local downloaded, bytes_or_failures = download_all(entries)
    if not downloaded then
        print(string.format("PYROET_INSTALL_FAIL downloaded=0 failed=%d (nothing written)", #bytes_or_failures))
        return false
    end
    local bytes = bytes_or_failures
    print(string.format("downloaded %d files, %d bytes", #downloaded, bytes))

    local written, failed, written_bytes = 0, 0, 0
    for _, item in ipairs(downloaded) do
        local dest = join(target, item.dest)
        local ok, werr = write_file(dest, item.data)
        if ok then
            written = written + 1
            written_bytes = written_bytes + #item.data
            print(string.format("[%d/%d] wrote %s", written, #downloaded, dest))
        else
            failed = failed + 1
            print("FAILED " .. dest .. ": " .. tostring(werr))
        end
        if sleep then sleep(0.02) end
    end
    if failed > 0 then
        print(string.format("PYROET_INSTALL_FAIL written=%d failed=%d bytes=%d target=%s",
            written, failed, written_bytes, target))
        return false
    end
    print(string.format("PYROET_INSTALL_OK files=%d bytes=%d target=%s version=1.0.0",
        written, written_bytes, target))
    if target == "/" then print("Reboot to start Pyroet OS.") end
    return true
end

local args = { ... }

if rawget(_G, "PYROET_GITHUB_INSTALL_TEST") then
    return { main = main, SYSTEM_FILES = SYSTEM_FILES, RECOVERY_FILES = RECOVERY_FILES,
             EXAMPLE_FILES = EXAMPLE_FILES, fetch = fetch, write_file = write_file }
end

local ok, result = pcall(main, args)
if not ok then
    print("PYROET_INSTALL_FAIL " .. tostring(result))
    error(result, 0)
end
if not result then error("Pyroet OS online install failed", 0) end
