# Build the RPV1 deployment package into the repository's unified artifact tree:
#   staging tree : <repo>/dist/build/rpv1/        (git-ignored)
#   final package: <repo>/dist/release/rpv1-v<version>.zip
#
#   pwsh -File poc\build-dist.ps1                 # build + manifest + zip (default dirs)
#   pwsh -File poc\build-dist.ps1 -Version 1.1.0
#   pwsh -File poc\build-dist.ps1 -OutDir D:\out # another release output dir
#   pwsh -File poc\build-dist.ps1 -NoPackage     # deployment tree only, do not create/update the zip
#   pwsh -File poc\build-dist.ps1 -NoPackage -StageDir <dir>   # custom deployment tree dir
#
# Staging tree produced below dist/build/rpv1 (all ASCII, no BOM):
#   dist\rpv.lua                library entry point (folder layout)
#   dist\rpv\*.lua              the modules
#   dist\startup.lua            full-node boot entry (node2/startup.lua, reads role.txt)
#   dist\apps\*.lua             maintained network infrastructure programs
#   dist\standalone\*.lua       standalone ender bridge and WAN sniffer
#   dist\security\*.lua         link-security prototype modules
#   dist\docs\*.md              operations and protocol documents
#   dist\MAINTAINED.txt         the maintenance list this build read
#   dist\compat\rednet.lua      rednet compatibility shim
#   dist\examples\*.lua         external-program examples + library self-check
#   dist\rpv-bundle.lua         SINGLE-FILE build (drop one file on a computer)
#   dist\install.lua            on-computer installer (dir/floppy or http source)
#   dist\API.md dist\README.md
#   dist\LICENSE                MITNC-1.1 license (copied from the repository root)
#   dist\MANIFEST.txt           sha256 + crc32 + size for every shipped file
# Final package: dist\release\rpv1-v<version>.zip -- ONE package, production tree at zip root.
param(
    [string]$Version = "1.0.0",
    [string]$Root = $env:RPV_ROOT,
    [string]$OutDir = "",
    [string]$StageDir = "",
    [Alias("NoZip", "SkipPackage")]
    [switch]$NoPackage
)

$root = $Root
if (-not $root) { $root = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path) }
$env:RPV_ROOT = $root
$repoRoot = Split-Path -Parent $root
$poc = Join-Path $root "poc"
if (-not $StageDir) {
    $dist = Join-Path $repoRoot "dist\build\rpv1"
} else {
    if (-not [System.IO.Path]::IsPathRooted($StageDir)) { $StageDir = Join-Path $repoRoot $StageDir }
    $dist = [System.IO.Path]::GetFullPath($StageDir)
}
if (-not $OutDir) {
    $OutDir = Join-Path $repoRoot "dist\release"
} elseif (-not [System.IO.Path]::IsPathRooted($OutDir)) {
    $OutDir = Join-Path $repoRoot $OutDir
}
$OutDir = [System.IO.Path]::GetFullPath($OutDir)
$rpvdir = Join-Path $poc "rpv"
$examples = Join-Path $poc "examples"
$compat = Join-Path $poc "compat"

# Keep in lockstep with rpv1/poc/node2/startup.lua's load list. dad.lua is
# loaded by the production bootstrap (DAD is on by default) and was missing
# here, which made a packaged node die at startup.lua:26 "cannot load rpv/dad.lua".
$MODULES = @("crypto", "util", "ip", "route", "arp", "dad", "link", "icmp", "udp", "conn", "fabric", "wan", "services", "dv", "nat", "mcast", "qos", "wansec", "compat", "topo")

function Write-Ascii {
    param([string]$Path, [string]$Text)
    $dir = Split-Path -Parent $Path
    if ($dir) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    [System.IO.File]::WriteAllText($Path, $Text, (New-Object System.Text.ASCIIEncoding))
}

# ---- clean -----------------------------------------------------------------
if (Test-Path $dist) { Remove-Item -Recurse -Force $dist }
foreach ($sub in @("rpv", "compat", "examples")) { New-Item -ItemType Directory -Force -Path (Join-Path $dist $sub) | Out-Null }

# ---- folder layout ---------------------------------------------------------
Copy-Item (Join-Path $poc "rpv.lua") (Join-Path $dist "rpv.lua") -Force
foreach ($m in $MODULES + @("node")) {
    Copy-Item (Join-Path $rpvdir "$m.lua") (Join-Path $dist "rpv\$m.lua") -Force
}
Copy-Item (Join-Path $compat "rednet.lua") (Join-Path $dist "compat\rednet.lua") -Force
Copy-Item (Join-Path $examples "*.lua") (Join-Path $dist "examples") -Force
Copy-Item (Join-Path $rpvdir "API.md") (Join-Path $dist "API.md") -Force
Copy-Item (Join-Path $poc "dist-src\install.lua") (Join-Path $dist "install.lua") -Force

# ---- maintained programs ---------------------------------------------------
# ONE maintenance list: rpv1/maintained.txt (source under rpv1/ -> package path
# under dist/). Anything not listed stays source-only; every listed file must
# exist or the build fails before a package is written.
$maintainedList = Join-Path $root "maintained.txt"
if (-not (Test-Path $maintainedList -PathType Leaf)) { throw "missing maintained list: $maintainedList" }
$maintainedCount = 0
$seenDest = @{}
foreach ($raw in [System.IO.File]::ReadAllLines($maintainedList)) {
    $line = ($raw -replace '#.*$', '').Trim()
    if (-not $line) { continue }
    $parts = @($line -split '\s+')
    if ($parts.Count -ne 2) { throw "bad maintained.txt line (expected: source destination): $raw" }
    $srcRel = $parts[0].Replace('\', '/')
    $dstRel = $parts[1].Replace('\', '/')
    if ([System.IO.Path]::IsPathRooted($srcRel) -or [System.IO.Path]::IsPathRooted($dstRel) -or
        $srcRel -match '(^|/)\.\.(/|$)' -or $dstRel -match '(^|/)\.\.(/|$)') {
        throw "maintained.txt path leaves the project: $raw"
    }
    $src = Join-Path $root $srcRel
    if (-not (Test-Path $src -PathType Leaf)) { throw "maintained source missing: $srcRel" }
    if ($seenDest.ContainsKey($dstRel)) { throw "maintained.txt destination listed twice: $dstRel" }
    $dst = Join-Path $dist $dstRel
    $parent = Split-Path -Parent $dst
    if ($parent) { New-Item -ItemType Directory -Force -Path $parent | Out-Null }
    Copy-Item $src $dst -Force
    $seenDest[$dstRel] = $true
    $maintainedCount += 1
}
Copy-Item $maintainedList (Join-Path $dist "MAINTAINED.txt") -Force

# ---- production role folders ------------------------------------------------
# core_switch/ is the exact production root filesystem of the 133 core switch:
# copy its CONTENTS to the computer's filesystem root. role.txt is the tracked
# production template under rpv1/deploy/core_switch/.
$coreSwitch = Join-Path $dist "core_switch"
foreach ($sub in @("apps", "rpv")) {
    New-Item -ItemType Directory -Force -Path (Join-Path $coreSwitch $sub) | Out-Null
}
Copy-Item (Join-Path $dist "startup.lua") (Join-Path $coreSwitch "startup.lua") -Force
Copy-Item (Join-Path $dist "rpv.lua") (Join-Path $coreSwitch "rpv.lua") -Force
Copy-Item (Join-Path $dist "rpv\*.lua") (Join-Path $coreSwitch "rpv") -Force
Copy-Item (Join-Path $dist "apps\core_router.lua") (Join-Path $coreSwitch "apps\core_router.lua") -Force
$coreRole = Join-Path $root "deploy\core_switch\role.txt"
if (-not (Test-Path $coreRole -PathType Leaf)) { throw "missing production role template: $coreRole" }
Copy-Item $coreRole (Join-Path $coreSwitch "role.txt") -Force
foreach ($required in @("startup.lua", "role.txt", "rpv.lua", "apps\core_router.lua", "rpv\node.lua")) {
    if (-not (Test-Path (Join-Path $coreSwitch $required) -PathType Leaf)) {
        throw "core_switch production layout is missing $required"
    }
}

# ---- single-file bundle ----------------------------------------------------
function Embed-Lua {
    param([string]$Path, [string]$Name)
    $src = [System.IO.File]::ReadAllText($Path)
    if ($src -match "\]\]==\]") { throw "cannot embed ${Path}: contains the long-bracket terminator" }
    if ($src.Contains("`r")) { $src = $src.Replace("`r`n", "`n") }
    return "[==[`n$src]==]"
}

$sb = New-Object System.Text.StringBuilder
[void]$sb.AppendLine("--[[- rpv-bundle.lua - RPV1 single-file build (generated by poc/build-dist.ps1).")
[void]$sb.AppendLine("")
[void]$sb.AppendLine("  RPV1 = Rednet Protocol Version 1. Drop this ONE file on a CC:Tweaked computer and use it:")
[void]$sb.AppendLine("      local rpv = dofile(`"rpv-bundle.lua`")")
[void]$sb.AppendLine("      local node = rpv.node_new({ role=`"host`", ifaces={ { side=`"left`", name=`"LAN`",")
[void]$sb.AppendLine("          cidr=`"10.0.1.2/24`", channel=4001, mtu=256, linktype=`"wireless`" } } })")
[void]$sb.AppendLine("      node:setup(); node:bind(4100, function(d,src,sp) end); node:run()")
[void]$sb.AppendLine("")
[void]$sb.AppendLine("  The public API is identical to the folder build (rpv.lua + rpv/); see API.md.")
[void]$sb.AppendLine("  Every module is embedded verbatim and compiled with its original chunk name,")
[void]$sb.AppendLine("  so error messages and line numbers still point at rpv/<module>.lua.")
[void]$sb.AppendLine("]]")
[void]$sb.AppendLine("local M = { RPV_VERSION = `"RPV1`", dist_version = `"$Version`", lib = true, bundle = true }")
[void]$sb.AppendLine("")
$moduleList = ($MODULES | ForEach-Object { '"' + $_ + '"' }) -join ", "
[void]$sb.AppendLine("local MODULES = { $moduleList }")
[void]$sb.AppendLine("local SOURCES = {")
foreach ($m in $MODULES + @("node")) {
    [void]$sb.AppendLine("    $m = $(Embed-Lua (Join-Path $rpvdir "$m.lua") $m),")
}
[void]$sb.AppendLine("    rednet = $(Embed-Lua (Join-Path $compat "rednet.lua") "rednet"),")
[void]$sb.AppendLine("}")
[void]$sb.AppendLine("")
[void]$sb.AppendLine("local function chunk(name, src)")
[void]$sb.AppendLine("    local fn, err = load(src, `"@rpv/`" .. name .. `".lua`")")
[void]$sb.AppendLine("    assert(fn, `"rpv-bundle: cannot compile `" .. name .. `": `" .. tostring(err))")
[void]$sb.AppendLine("    return fn(M)")
[void]$sb.AppendLine("end")
[void]$sb.AppendLine("for _, name in ipairs(MODULES) do chunk(name, SOURCES[name]) end")
[void]$sb.AppendLine("chunk(`"node`", SOURCES.node)")
[void]$sb.AppendLine("")
[void]$sb.AppendLine("M.version = M.RPV_VERSION")
[void]$sb.AppendLine("M.modules = MODULES")
[void]$sb.AppendLine("M.new_node = M.node_new")
[void]$sb.AppendLine("")
[void]$sb.AppendLine("-- rednet compatibility shim, embedded (same behaviour as compat/rednet.lua)")
[void]$sb.AppendLine("function M.install_rednet_shim(node, opts)")
[void]$sb.AppendLine("    opts = opts or {}")
[void]$sb.AppendLine("    if not M.rednet_shim_new then chunk(`"rednet`", SOURCES.rednet) end")
[void]$sb.AppendLine("    local shim = M.rednet_shim_new(node, {")
[void]$sb.AppendLine("        dir_ip = opts.dir_ip and M.ip2int(opts.dir_ip) or nil,")
[void]$sb.AppendLine("        port = tonumber(opts.port) or 4100,")
[void]$sb.AppendLine("    })")
[void]$sb.AppendLine("    if opts.install_global ~= false then _G.rednet = shim end")
[void]$sb.AppendLine("    return shim")
[void]$sb.AppendLine("end")
[void]$sb.AppendLine("")
[void]$sb.AppendLine("return M")
Write-Ascii (Join-Path $dist "rpv-bundle.lua") $sb.ToString()

# ---- deployment readme -----------------------------------------------------
# The here-string below still says "no license" on purpose: postprocess-dist.py
# (run at the end of this script) replaces that paragraph with the MITNC-1.1 one and
# adds LICENSE to the file list, so this template stays the anchor it matches.

$readme = @"
# RPV1 library $Version - internal install notes

RPV1 (Rednet Protocol Version 1) is a user-space IPv4-like network stack for
CC:Tweaked computers: MAC/IPv4/ARP/ICMP/UDP, routing, fragmentation, PMTU,
a connection layer with congestion control, a cluster fabric, and rednet as WAN.

Requires: **CC:Tweaked 1.120.x** (Minecraft 1.21.1) or **CraftOS-PC 2.8.x**.

## Option A - single file (easiest)

Copy ``rpv-bundle.lua`` to a computer and:

    local rpv = dofile("rpv-bundle.lua")
    local node = rpv.node_new({ role = "host",
        ifaces = { { side = "left", name = "LAN", cidr = "10.0.1.2/24",
                     channel = 4001, mtu = 256, linktype = "wireless" } },
        gw = "10.0.1.1" })
    node:setup()
    node:bind(4100, function(data, src, sport)
        rpv.udp_send(node, src, 4100, sport, "pong")
    end)
    rpv.icmp_echo(node, rpv.ip2int("10.0.1.1"), 1, "hello")
    node:run()

## Option B - folder layout (recommended for projects)

    /rpv.lua          <- entry point
    /rpv/*.lua        <- modules
    /startup.lua      <- full-node boot entry (node2/startup.lua; reads role.txt)
    /apps/*.lua       <- maintained network infrastructure programs
    /compat/rednet.lua  (optional: legacy rednet programs)
    /examples/*.lua   (optional)

then in your program:

    local rpv = require("rpv")

## Core switch production folder (133)

``core_switch/`` is the complete production root filesystem for the main
core switch: startup.lua, role.txt (app=core_router, LAN right 192.168.1.1/24,
PUBLIC left 10.200.0.1/24, DHCP pool 10.200.0.50-10.200.0.150), rpv.lua,
rpv/*.lua and apps/core_router.lua. Copy the CONTENTS of core_switch/ to the
ROOT of the core switch computer, wire the modems as role.txt says, power the
configured startup redstone face (redstone_side, default bottom; set it to
front/back/left/right/top to change the face, or none/off/disabled to disable
the startup lock), then reboot. Success ends with CORE_ROUTER_READY; a
disabled lock logs CORE_ROUTER_REDSTONE_SKIP side=none.

## Option C - let the installer do it

Put ``install.lua`` + ``MANIFEST.txt`` + the files next to each other (e.g. on a
floppy or in a folder), then on the computer:

    install.lua                 -- from the current directory
    install.lua /disk           -- from a floppy/disk path
    install.lua https://<your-host>/rpv-release   -- from an HTTP(S) base URL (self-hosted)
    install.lua /disk --target /lib --no-examples

The installer copies every file listed in ``MANIFEST.txt``, verifies its CRC32 and
size in pure Lua, then loads the installed copy and builds a node, printing:

    INSTALL_OK files=.. verified=.. skipped=..
    INSTALL_VERIFY ok=true version=RPV1 modules=<n>

``MANIFEST.txt`` also carries SHA256 for every file (verify from your OS if you
want strong integrity; the installer's built-in check is CRC32 + size).

## Self-check

``examples/rpv-libtest.lua`` is a complete external program that only uses the
public API. Install it as ``startup.lua`` on two computers (edit the two IP
constants) and it checks ARP, ICMP with RTT, a UDP round trip, 4 KiB
fragmentation/reassembly and the stats surface, ending with
``LIBTEST_RESULT ... pass=true``.

## Files in this release

    rpv.lua rpv/*.lua            the library (folder layout)
    rpv-bundle.lua               the same library as one file
    install.lua                  on-computer installer
    compat/rednet.lua            rednet compatibility shim
    examples/rpv-echo.lua        minimal UDP/ICMP host
    examples/rpv-libtest.lua     library self-check (7 assertions)
    startup.lua                  full-node boot entry (reads role.txt)
    apps/*.lua                   maintained network infrastructure programs
    standalone/ender-bridge.lua  standalone secure ender-modem bridge
    standalone/wan-sniffer.lua   standalone WAN diagnostic / replay tool
    security/*.lua               link-security prototype modules
    docs/*.md                    operations and protocol documents
    MAINTAINED.txt               the maintenance list (source -> package paths)
    core_switch/                 133 core switch production root: copy CONTENTS to /
                                 (startup.lua role.txt rpv.lua rpv/*.lua apps/core_router.lua)
    API.md                       public API reference (stable surface)
    MANIFEST.txt                 sha256 / crc32 / size for every file

This package is an internal deployment artifact: no license is granted and it is
not published outside the project.
    

Public API and design notes live in ``API.md``; the project's roadmap, wire format
and real-machine measurements are in the source repository.
"@
Write-Ascii (Join-Path $dist "README.md") $readme

# ---- manifest --------------------------------------------------------------
function Get-Crc32 {
    param([byte[]]$Bytes)
    # decimal literals + [uint64] casts: PowerShell's 0xFFFFFFFF literal is a
    # negative int32, so [uint64]0xFFFFFFFF throws
    $M32 = [uint64]4294967295
    $POLY = [uint64]3988292384          # 0xEDB88320
    $table = New-Object uint64[] 256
    for ($i = 0; $i -lt 256; $i++) {
        $c = [uint64]$i
        for ($k = 0; $k -lt 8; $k++) {
            if ($c -band 1) { $c = ($POLY -bxor ($c -shr 1)) -band $M32 } else { $c = ($c -shr 1) -band $M32 }
        }
        $table[$i] = $c
    }
    $crc = $M32
    foreach ($b in $Bytes) {
        $idx = [int](($crc -bxor [uint64]$b) -band [uint64]255)
        $crc = ($table[$idx] -bxor ($crc -shr 8)) -band $M32
    }
    $crc = ($crc -bxor $M32) -band $M32
    return [uint32]$crc
}

$sha = [System.Security.Cryptography.SHA256]::Create()
$lines = New-Object System.Collections.Generic.List[string]
$lines.Add("# RPV1 library $Version - sha256 / crc32 / size / path")
$lines.Add("# generated by poc/build-dist.ps1 (do not edit)")
foreach ($f in (Get-ChildItem $dist -Recurse -File | Where-Object { $_.Name -ne "MANIFEST.txt" -and $_.Extension -ne ".zip" } | Sort-Object FullName)) {
    $rel = $f.FullName.Substring($dist.Length + 1).Replace("\", "/")
    $bytes = [System.IO.File]::ReadAllBytes($f.FullName)
    $h = ($sha.ComputeHash($bytes) | ForEach-Object { $_.ToString("x2") }) -join ""
    $crc = Get-Crc32 $bytes
    $lines.Add(("{0} {1:x8} {2} {3}" -f $h, $crc, $bytes.Length, $rel))
}
Write-Ascii (Join-Path $dist "MANIFEST.txt") (($lines -join "`n") + "`n")

# ---- license / manifest / zip post-processing ------------------------------
# The staged tree is built without the license. postprocess-dist.py adds LICENSE,
# prepends the MITNC-1.1 header, fixes the README, regenerates the manifest and
# writes the ONE final zip into $OutDir, so one build produces the final artifacts.
$python = Get-Command python -ErrorAction SilentlyContinue
if ($python -and $python.CommandType -eq "Application") {
    $pyExe = $python.Source
    $pyArgs = @()
} else {
    $launcher = Get-Command py -ErrorAction SilentlyContinue
    if (-not ($launcher -and $launcher.CommandType -eq "Application")) {
        throw "python not found: install Python 3 and make 'python' or 'py' available on PATH. poc/postprocess-dist.py is required to add the MITNC-1.1 license to the build."
    }
    $pyExe = $launcher.Source
    $pyArgs = @("-3")
}
$postprocess = Join-Path $poc "postprocess-dist.py"
# $root is the rpv1/ project folder; postprocess-dist.py wants the repo root,
# the version, the staging tree and the final release directory. -NoPackage
# finalizes the deployment tree in place (LICENSE/header/README/MANIFEST) and
# creates or updates no zip at all.
$ppArgs = @($repoRoot, $Version, $dist, $OutDir)
if ($NoPackage) { $ppArgs += "--no-package" }
& $pyExe @pyArgs $postprocess @ppArgs
if ($LASTEXITCODE -ne 0) { throw "postprocess-dist.py failed with exit code $LASTEXITCODE" }

# ---- summary ---------------------------------------------------------------
$files = Get-ChildItem $dist -Recurse -File | Sort-Object FullName
$zip = Join-Path $OutDir "rpv1-v$Version.zip"
"RPV1 staging tree: $dist"
if ($NoPackage) {
    "RPV1 package     : skipped (-NoPackage; deployment tree only at $dist)"
} else {
    "RPV1 package     : $zip"
}
"  version      : $Version"
"  files        : $($files.Count) in staging ($(if ($NoPackage) { 'no package' } else { '+ final zip' }))"
"  maintained   : $maintainedCount file(s) from maintained.txt (+ MAINTAINED.txt)"
"  core role    : core_switch/ (production root for the 133 core switch, role.txt included)"
"  bundle size  : $([math]::Round((Get-Item (Join-Path $dist 'rpv-bundle.lua')).Length / 1KB, 1)) KB"
if (-not $NoPackage) {
    "  zip size     : $([math]::Round((Get-Item $zip).Length / 1KB, 1)) KB"
}
$files | ForEach-Object { "  " + $_.FullName.Substring($dist.Length + 1).Replace("\", "/") }
