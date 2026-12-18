-- disk_install.lua -- Sentinel terminal installer placed on the provisioning floppy as /install.lua.
-- Not part of the terminal runtime; tools/build_client_bundle.ps1 embeds it in the server bundle.
--
-- On a new terminal, with the floppy in a drive:
--   disk/install
-- Copies the packaged Sentinel client plus this terminal's auth/psk.txt and
-- auth/terminal_id.txt from the floppy to the computer root. Optional first
-- argument overrides the destination root (used by the offline tests); the
-- optional second argument overrides the floppy directory.

local PAYLOAD = {
    --@PAYLOAD@
}

local target, sourceOverride = ...
if type(target) ~= "string" or target == "" then target = "/" end
if target:sub(1, 1) ~= "/" then target = "/" .. target end
if #target > 1 then target = target:gsub("/+$", "") end
if target == "" then target = "/" end

local function normalizeDir(path)
    if type(path) ~= "string" or path == "" then return nil end
    if path:sub(1, 1) ~= "/" then path = "/" .. path end
    if #path > 1 then path = path:gsub("/+$", "") end
    if path == "" then path = "/" end
    return path
end

local function findSourceDir()
    if type(sourceOverride) == "string" and sourceOverride ~= "" then
        return normalizeDir(sourceOverride)
    end
    local ok, program = pcall(function()
        return shell and shell.getRunningProgram and shell.getRunningProgram()
    end)
    if ok and type(program) == "string" then
        local dir = program:match("^(.*)[/\\][^/\\]+$")
        if dir and dir ~= "" then return normalizeDir(dir) end
    end
    local candidates = { "/disk", "/disk0", "/disk1" }
    for i = 1, #candidates do
        if fs.exists(candidates[i] .. "/install.lua") then return candidates[i] end
    end
    return nil
end

local function join(base, rel)
    if base == "/" then return "/" .. rel end
    return base .. "/" .. rel
end

local function ensureDir(path)
    if fs.exists(path) then return fs.isDir(path) end
    local parent = path:match("^(.*)/[^/]+$")
    if parent and parent ~= "" and parent ~= path and not fs.exists(parent) then
        if not ensureDir(parent) then return false end
    end
    pcall(fs.makeDir, path)
    return fs.exists(path) and fs.isDir(path)
end

local function readAll(path)
    local handle = fs.open(path, "rb") or fs.open(path, "r")
    if not handle then return nil end
    local ok, data = pcall(function()
        return handle.readAll()
    end)
    pcall(function()
        handle.close()
    end)
    if not ok then return nil end
    return data
end

local function writeAll(path, data)
    local handle = fs.open(path, "wb") or fs.open(path, "w")
    if not handle then return false end
    local ok = pcall(function()
        handle.write(data)
    end)
    pcall(function()
        handle.close()
    end)
    return ok
end

local source = findSourceDir()
if not source then
    print("[Error] cannot locate the install disk (run disk/install from the CraftOS shell)")
    return false
end
if source == target then
    print("[Error] source and destination are the same directory: " .. target)
    return false
end

local files = {}
for i = 1, #PAYLOAD do files[#files + 1] = PAYLOAD[i] end
files[#files + 1] = "auth/psk.txt"
files[#files + 1] = "auth/terminal_id.txt"

-- Refuse to touch the destination unless the complete package is on the disk.
for i = 1, #files do
    if not fs.exists(join(source, files[i])) then
        print("[Error] incomplete Sentinel install disk: missing " .. files[i])
        return false
    end
end

if not ensureDir(target) then
    print("[Error] cannot create destination directory: " .. target)
    return false
end

for i = 1, #files do
    local rel = files[i]
    local from = join(source, rel)
    local to = join(target, rel)
    local dir = to:match("^(.*)/[^/]+$")
    if dir and dir ~= "" and not ensureDir(dir) then
        print("[Error] cannot create directory: " .. dir)
        return false
    end
    local data = readAll(from)
    if data == nil then
        print("[Error] cannot read: " .. from)
        return false
    end
    if not writeAll(to, data) then
        print("[Error] cannot write: " .. to .. " (disk full?)")
        return false
    end
end

local id = readAll(join(target, "auth/terminal_id.txt")) or ""
id = id:gsub("%s+", "")
print("[OK] Installed Sentinel terminal (" .. tostring(#files) .. " files)")
print("  Terminal ID: " .. id)
print("  Reboot this computer to start Sentinel.")
return true
