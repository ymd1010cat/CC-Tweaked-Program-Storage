-- github_install.lua - pull a Pyromputer OS client/module tree straight from GitHub.
--
-- Run inside CraftOS (HTTP API must be enabled):
--
--   wget run https://gh-proxy.org/https://raw.githubusercontent.com/ymd1010cat/CC-Tweaked-Program-Storage/main/pyromputer-os/tools/github_install.lua base
--   wget run https://gh-proxy.org/https://raw.githubusercontent.com/ymd1010cat/CC-Tweaked-Program-Storage/main/pyromputer-os/tools/github_install.lua modules /disk
--
-- Optional target directory:
--   base    default "/"      (computer disk; use /disk from a rescue computer)
--   modules default "/disk"  (system module medium, gets .pkgsys)
--   all     base to arg[2] or "/", modules to arg[3] or "/disk"
--
-- The file lists mirror the release part1/part2 archives; server-only files
-- (pkgserver.lua, netd.lua) are deliberately not installed on clients.

local REPO = "https://gh-proxy.org/https://raw.githubusercontent.com/ymd1010cat/CC-Tweaked-Program-Storage/main/pyromputer-os"

local BASE_FILES = {
    ".settings",
    "firstboot.lua",
    "startup.lua",
    "etc/bios.conf", "etc/boot.conf", "etc/network.conf", "etc/passwd.policy",
    "etc/path.conf", "etc/pkg.conf", "etc/pkgstore.conf", "etc/sudo.conf",
    "etc/theme.conf", "etc/timezone.conf",
    "lib/alias.lua", "lib/arith.lua", "lib/audit.lua", "lib/awk.lua",
    "lib/bignum.lua", "lib/bios.lua", "lib/bitops.lua", "lib/boot.lua",
    "lib/complete.lua", "lib/cond.lua", "lib/cron.lua", "lib/cwd.lua",
    "lib/danger.lua", "lib/disk.lua", "lib/glob.lua", "lib/history.lua",
    "lib/interrupt.lua", "lib/jobs.lua", "lib/lang.lua", "lib/marker.lua",
    "lib/mounts.lua", "lib/netcfg.lua", "lib/osguard.lua", "lib/params.lua",
    "lib/path.lua", "lib/perm.lua", "lib/policy.lua", "lib/protect.lua",
    "lib/regex.lua", "lib/rpvnet.lua", "lib/sed.lua", "lib/services.lua",
    "lib/sessionlog.lua", "lib/sha256.lua", "lib/space.lua", "lib/sysinfo.lua",
    "lib/theme.lua", "lib/time.lua", "lib/vars.lua", "usr/dcnet-tabs.lua",
    "usr/psh.lua", "usr/cmd/chgrp.lua", "usr/cmd/chmod.lua", "usr/cmd/chown.lua",
    "usr/cmd/craftos.lua", "usr/cmd/last.lua", "usr/cmd/lastlog.lua",
    "usr/cmd/rexec.lua", "usr/cmd/rget.lua", "usr/cmd/rput.lua",
    "usr/cmd/w.lua", "usr/cmd/who.lua",
}

local PACKAGES = {
    { name = "psh-admin", files = { "logrotate", "sudocache", "sudorules", "who" } },
    { name = "psh-cjk", files = { "cc_chinese", "cc_font_shards", "cc_fonts" } },
    { name = "psh-crypto", files = { "base64", "checksum", "cksum", "crypto", "md5" } },
    { name = "psh-net", files = { "netcmds", "rexec", "xfer" } },
    { name = "psh-pkg", files = { "pkg", "semver" } },
    { name = "psh-shell", files = { "man" } },
    { name = "rpv", nested = "rpv", files = {
        "arp", "compat", "conn", "crypto", "dv", "fabric", "icmp", "ip",
        "link", "loader", "mcast", "nat", "node-start", "node", "qos",
        "route", "services", "topo", "udp", "util", "wan", "wansec",
    } },
}

local function trim_slash(path)
    if path == "/" then return "/" end
    return (path:gsub("/+$", ""))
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
    local ok, res, err = pcall(http.get, REPO .. "/" .. rel)
    if not ok then return nil, tostring(res) end
    if not res then return nil, tostring(err or "http request failed") end
    local data = res.readAll()
    res.close()
    return data
end

local function write_file(path, data)
    ensure_dir(path:match("^(.*)/[^/]+$"))
    local f, err = fs.open(path, "w")
    if not f then return false, tostring(err or "cannot open for writing (full or read-only?)") end
    local ok, werr = pcall(function() f.write(data) end)
    f.close()
    if not ok then return false, tostring(werr) end
    return true
end

local function install_base(target)
    target = trim_slash(target or "/")
    print("Installing base from GitHub into " .. target)
    local done, failed = 0, 0
    for i, rel in ipairs(BASE_FILES) do
        local data, err = fetch(rel)
        if not data then
            print(string.format("[%d/%d] FAILED %s: %s", i, #BASE_FILES, rel, tostring(err)))
            failed = failed + 1
        else
            if rel == "etc/pkgstore.conf" then
                data = data:gsub("# sys_required=1", "sys_required=1")
            end
            local dest = join(target, rel)
            local ok, werr = write_file(dest, data)
            if ok then
                done = done + 1
                print(string.format("[%d/%d] %s", i, #BASE_FILES, rel))
            else
                failed = failed + 1
                print(string.format("[%d/%d] FAILED %s: %s", i, #BASE_FILES, dest, tostring(werr)))
            end
        end
        -- Be gentle to the HTTP API / event loop between files.
        if sleep then sleep(0.05) end
    end
    print(string.format("base: installed=%d failed=%d", done, failed))
    return failed == 0
end

local function install_modules(target)
    target = trim_slash(target or "/disk")
    print("Installing system modules from GitHub into " .. target)
    ensure_dir(target)
    -- part1 and part2 cannot share the computer's 1 MB disk: together they are
    -- about 1.46 MB. Refuse up front instead of dying halfway with CC quota.
    if fs.exists(join(target, "startup.lua")) or fs.exists(join(target, "usr/psh.lua")) then
        print("ERROR: " .. target .. " already contains the computer base (startup.lua/usr/psh.lua).")
        print("Install modules to a separate medium, for example: modules /disk2")
        print("(or swap in a blank medium and use: modules /disk).")
        return false
    end
    if type(fs.getFreeSpace) == "function" then
        local ok_free, free = pcall(fs.getFreeSpace, target)
        if ok_free and type(free) == "number" and free < 650000 then
            print(string.format("ERROR: %s has only %d free bytes; modules need about 650000.", target, free))
            return false
        end
    end
    local ok_marker, mark_err = write_file(join(target, ".pkgsys"), "")
    if not ok_marker then
        print("FAILED marker .pkgsys: " .. tostring(mark_err))
        return false
    end
    print("created .pkgsys")
    local done, failed = 0, 0
    for _, pkg in ipairs(PACKAGES) do
        local pkgroot = join(target, "usr/pkgs/" .. pkg.name)
        ensure_dir(pkgroot)
        local mok, merr = write_file(join(pkgroot, "manifest"),
            "name=" .. pkg.name .. "\nversion=1.0.0\n")
        if not mok then
            print("FAILED manifest " .. pkg.name .. ": " .. tostring(merr))
            failed = failed + 1
        end
        local libroot = join(pkgroot, "lib")
        if pkg.nested then libroot = join(libroot, pkg.nested) end
        ensure_dir(libroot)
        for _, mod in ipairs(pkg.files) do
            local src
            if pkg.nested then
                src = pkg.nested .. "/" .. mod .. ".lua"
            else
                src = "lib/" .. mod .. ".lua"
            end
            local data, err = fetch(src)
            if not data then
                print("FAILED " .. pkg.name .. "/" .. mod .. ": " .. tostring(err))
                failed = failed + 1
            else
                local dest = join(libroot, mod .. ".lua")
                local wok, werr = write_file(dest, data)
                if wok then
                    done = done + 1
                    print("installed " .. pkg.name .. "/" .. mod)
                else
                    failed = failed + 1
                    print("FAILED " .. dest .. ": " .. tostring(werr))
                end
            end
            if sleep then sleep(0.05) end
        end
    end
    print(string.format("modules: installed=%d failed=%d", done, failed))
    return failed == 0
end

local function show_usage()
    print("Usage: github_install.lua base [target]")
    print("       github_install.lua modules [target]")
    print("       github_install.lua all [base_target] [modules_target]")
    print("Defaults: base target '/', modules target '/disk'.")
    print("Example (rescue computer): base /disk ; modules /disk2")
end

local args = { ... }
if #args == 0 and type(arg) == "table" then
    for i = 1, #arg do args[i] = arg[i] end
end

if type(http) ~= "table" or type(http.get) ~= "function" then
    print("ERROR: the CraftOS HTTP API is not enabled on this computer.")
    show_usage()
    return
end

local mode = tostring(args[1] or "base"):lower()
if mode == "base" or mode == "part1" then
    if not install_base(args[2] or "/") then error("base install had failures") end
elseif mode == "modules" or mode == "medium" or mode == "part2" then
    if not install_modules(args[2] or "/disk") then error("modules install had failures") end
elseif mode == "all" then
    local base_ok = install_base(args[2] or "/")
    local mod_ok = install_modules(args[3] or "/disk")
    if not (base_ok and mod_ok) then error("install had failures") end
elseif mode == "help" or mode == "--help" or mode == "-h" then
    show_usage()
else
    print("Unknown mode: " .. mode)
    show_usage()
end
