# Standalone airlock offline test runner (no Sentinel, no game, no modem).
#
#   pwsh -File tests\run-tests.ps1
#
# Stages the standalone controller + terminal files on a throwaway headless
# CraftOS-PC computer, runs tests/startup.lua and parses OFFLINE_* / TEST_*
# markers. On PASS the staging directory is removed; on FAIL it is kept.
param(
    [int]$TimeoutSec = 120,
    [string]$DataDir = $env:AIRLOCK_OFFLINE_DIR
)

$ErrorActionPreference = 'Stop'

$testsDir = $PSScriptRoot
$root = Split-Path -Parent $testsDir
$exe = 'C:\Program Files\CraftOS-PC\CraftOS-PC_console.exe'
if (-not (Test-Path $exe)) {
    throw "CraftOS-PC console not found: $exe"
}
if (-not $DataDir) {
    $DataDir = Join-Path $root '.offline'
}

for ($attempt = 0; $attempt -lt 5; $attempt++) {
    if (-not (Test-Path $DataDir)) { break }
    try {
        Remove-Item -Recurse -Force $DataDir -ErrorAction Stop
        break
    } catch {
        Start-Sleep -Milliseconds 400
    }
}

$computer = Join-Path $DataDir 'computer\20'
foreach ($sub in @('system', 'tests')) {
    New-Item -ItemType Directory -Force (Join-Path $computer $sub) | Out-Null
}

$copies = [ordered]@{
    'controller\config\airlock_config.lua'   = 'airlock_config.lua'
    'controller\system\airlock_state.lua'    = 'system\airlock_state.lua'
    'controller\system\airlock_controller.lua' = 'system\airlock_controller.lua'
    'terminal\system\airlock_client.lua'     = 'system\airlock_client.lua'
    'terminal\system\airlock_ui.lua'         = 'system\airlock_ui.lua'
    'internal\startup.lua'                   = 'tests\internal_startup.lua'
    'internal\airlock_terminal.lua'          = 'tests\internal_terminal_template.lua'
    'tests\run.lua'                          = 'tests\run.lua'
    'tests\startup.lua'                      = 'startup.lua'
}
foreach ($pair in $copies.GetEnumerator()) {
    $source = Join-Path $root $pair.Key
    if (-not (Test-Path $source)) {
        throw "missing source file: $source"
    }
    Copy-Item $source (Join-Path $computer $pair.Value) -Force
}

$stdout = Join-Path $DataDir 'offline.stdout.txt'
$stderr = Join-Path $DataDir 'offline.stderr.txt'

$proc = Start-Process -FilePath $exe -ArgumentList @('-d', "`"$DataDir`"", '--headless', '--id', '20') `
    -RedirectStandardOutput $stdout -RedirectStandardError $stderr -PassThru -NoNewWindow

$deadline = (Get-Date).AddSeconds($TimeoutSec)
$done = $false
while ((Get-Date) -lt $deadline) {
    Start-Sleep -Milliseconds 300
    if ($proc.HasExited) { break }
    if (Test-Path $stdout) {
        $probe = Get-Content $stdout -Raw
        if ($probe -match 'TEST_DONE') { $done = $true; break }
    }
}
Start-Sleep -Milliseconds 400
if (-not $proc.HasExited) {
    try { $proc.Kill() } catch { }
    try { $proc.WaitForExit(5000) | Out-Null } catch { }
}

$text = if (Test-Path $stdout) { (Get-Content $stdout -Raw) -replace "`r", "" } else { "" }

function Get-Uniq([string]$pattern) {
    @([regex]::Matches($text, $pattern) | ForEach-Object { $_.Value.Trim() } | Select-Object -Unique)
}

$passLine = (Get-Uniq 'OFFLINE_PASS \d+' | Select-Object -Last 1)
$failLine = (Get-Uniq 'OFFLINE_FAIL \d+' | Select-Object -Last 1)
$crashes = Get-Uniq 'OFFLINE_CRASH [^\n]*'
$fails = Get-Uniq 'TEST_FAIL [^\n]*'
if (-not $passLine) { $passLine = 'OFFLINE_PASS 0' }
if (-not $failLine) { $failLine = 'OFFLINE_FAIL 1' }

$passCount = [int]([regex]::Match($passLine, '\d+').Value)
$failCount = [int]([regex]::Match($failLine, '\d+').Value)
$verdict = if ($done -and $failCount -eq 0 -and $passCount -gt 0) { 'PASS' } else { 'FAIL' }

"RESULT offline done=$done verdict=$verdict data=$DataDir"
"$passLine | $failLine"
if ($fails.Count -gt 0) {
    "FAILURES:"
    $fails | Select-Object -First 30 | ForEach-Object { '  ' + $_ }
}
if ($crashes.Count -gt 0) {
    "CRASHES:"
    $crashes | Select-Object -First 5 | ForEach-Object { '  ' + $_ }
}

if ($verdict -eq 'PASS') {
    for ($attempt = 0; $attempt -lt 5; $attempt++) {
        try {
            Remove-Item -Recurse -Force $DataDir -ErrorAction Stop
            break
        } catch {
            Start-Sleep -Milliseconds 300
        }
    }
    exit 0
}
exit 1
