# A/B runs of the CPU-side switches this fork added (docs/where-we-stand.md), one game session each,
# and a table of what each did to the frame time. Not run yet on Windows: report what goes wrong.
#
#   .\scripts\ab-nvidia.ps1 -Exe 'D:\MyDump\game_scarlett_master.exe'
#   .\scripts\ab-nvidia.ps1 -Exe ... -Only base,descriptors      just those runs
#   .\scripts\ab-nvidia.ps1 -Summary                              the table again from the logs already made
#   .\scripts\ab-nvidia.ps1 -Exe ... -Pgo                         the plain build against the profile-guided one (scripts\pgo.ps1)
#   .\scripts\ab-nvidia.ps1 -Exe ... -Hardware                    the runs that tune for this PC instead: threads
#                                                                  for 6 cores / 12 threads, Resizable BAR, more VRAM
#
# Each run starts the game through scripts\play-foxhound.ps1 (what play-nvidia.ps1 runs) with one set of switches. In each run:
#   1. load the same save and walk to the same spot (a busy street is best);
#   2. stand still there for about 90 seconds without touching anything;
#   3. quit the game (from its menu, or close the window). The next run starts after a key press.
# The layer writes a frame-rate line every 5 seconds; the table uses those of the last 60 seconds before
# the game ended (-LastSeconds).
#
# What victory-settings.txt (the F1 menu's saved choices) holds would go over these switches, so it is
# moved aside for the runs and put back at the end.
param(
    [string]$Exe,
    [string[]]$Only,
    [int]$LastSeconds = 60,
    [switch]$Summary,
    [switch]$Hardware,
    [switch]$Pgo,
    [hashtable]$More = @{}
)
# (Not 'Stop': Windows PowerShell 5.1 turns every line a program writes to its error stream, where the
# layer logs, into an error when that stream is redirected, as the launcher does.)
$ErrorActionPreference = 'Continue'
$repo = Split-Path $PSScriptRoot -Parent
$out = Join-Path $repo 'baseline\ab'
New-Item -ItemType Directory -Force $out | Out-Null

# name, switches
$runs = [ordered]@{
    'base'        = @{}
    # Upstream's descriptor heap hooks: the title's six record stores tell their slots (what this fork's
    # renderer port 2 did; upstream took the idea over, and it replaces the port here since 2026-11-29).
    'descriptors' = @{ VICTORY_HEAP_HOOKS = '1' }
    # Upstream's copy queue for buffer uploads (1: every upload; N: those of N MiB or more).
    'upqueue'     = @{ VICTORY_UPLOAD_QUEUE = '1' }
    'constants'   = @{ VICTORY_PORT_CONSTANTS = '1' }
    # Upstream's renderer port 5: constant buffers read as raw bytes where they are (tables and root ones).
    'cbvraw'      = @{ VICTORY_PORT_CONSTANTS = '1'; VICTORY_PORT_CBV = '1' }
    # Upstream's: a list copies each constant buffer once.
    'cbvonce'     = @{ VICTORY_CBV_ONCE = '1' }
    # Not this fork's: the other launcher here (play-gta6-framegen.ps1) sets it, play-foxhound.ps1 does not.
    # A small copy at its place in a list no longer holds a whole submission back (40-60 ms where it did).
    'placedorder' = @{ VICTORY_PLACED_ORDER = '1' }
    # In the code since fxceless's fork and set by no launcher: title memory used in place where the host
    # can open it (crate::inplace). 1: windows of title memory outside buffers; 2: small title buffers too
    # (its own notes say not to combine 2 with submissions that are not waited for, which the relay's are
    # not: expect a wrong picture or worse, it is here to see what happens). Not in 'all'.
    'inplace1'    = @{ VICTORY_INPLACE = '1' }
    'inplace2'    = @{ VICTORY_INPLACE = '2' }
    'all'         = @{
        VICTORY_HEAP_HOOKS = '1'; VICTORY_PLACED_ORDER = '1'; VICTORY_UPLOAD_QUEUE = '1'
        VICTORY_PORT_CONSTANTS = '1'; VICTORY_PORT_CBV = '1'; VICTORY_CBV_ONCE = '1'
    }
}}
# -Hardware: settings sized for a 6-core / 12-thread CPU and a 16 GB card with Resizable BAR. The base
# run is the same; each other run changes one number.
if ($Hardware) {
    $runs = [ordered]@{
        'base'        = @{}
        # Threads of ours: 8 translating list calls, 6 beside the submitting thread, 3 landing (for 12 logical
        # processors). The other launcher here raises them from 16 logical processors on (12/8/6: heavy
        # scenes +22-29 % on an 8-core processor); on 6 cores more may help or crowd, so both ways.
        'pools-up'    = @{ VICTORY_THIN_THREADS = '12'; VICTORY_UNDER_THREADS = '8'; VICTORY_LAND_THREADS = '6' }
        'pools-down'  = @{ VICTORY_THIN_THREADS = '6'; VICTORY_UNDER_THREADS = '4'; VICTORY_LAND_THREADS = '2' }
        'thin4'       = @{ VICTORY_THIN_THREADS = '4' }
        # The submitting thread on a core of its own; the title's threads and ours on the other five
        # (upstream's, where all cores are alike and there are six or more).
        'lanecore'    = @{ VICTORY_SUBMIT_CORE_ALONE = '1' }
        # What the game asks for processors (masks made for the console's eight cores) left to Windows.
        'noaffinity'  = @{ VICTORY_TITLE_AFFINITY = 'free' }
        # Buffer-view slots scanned by a word mask, not slot by slot (upstream's, measured on Ryzen).
        'ryzenprep'   = @{ VICTORY_RYZEN_PREP = '1' }
        # The process in the high priority class (above normal by default).
        'highpriority' = @{ VICTORY_PROCESS_PRIORITY = 'high' }
        # Windows the CPU fills straight into card memory over Resizable BAR (0 by default): needs BAR on
        # in the BIOS and a driver that offers it (the log says 'card memory the CPU maps supported=true').
        'bar1024'     = @{ VICTORY_WINDOWS_BAR_MB = '1024' }
        # Card memory for copies of title buffers (2048 MB by default on a 16 GB card).
        'cardbuf4096' = @{ VICTORY_CARD_BUFFERS_MB = '4096' }
    }
    $out = Join-Path $repo 'baseline\ab-hardware'
    New-Item -ItemType Directory -Force $out | Out-Null
}
# -Pgo: the same switches (none), the plain release build against target\pgo (scripts\pgo.ps1).
if ($Pgo) {
    $runs = [ordered]@{ 'release' = @{}; 'pgo' = @{} }
    $out = Join-Path $repo 'baseline\ab-pgo'
    New-Item -ItemType Directory -Force $out | Out-Null
}
if ($Only) { foreach ($k in @($runs.Keys)) { if ($k -notin $Only) { $runs.Remove($k) } } }

# The frame-rate lines: "<fps> fps, <ms> ms/frame (<cpu> preparing: ...".
$meter = '([0-9.]+) fps, ([0-9.]+) ms/frame \(([0-9.]+) preparing'
function Measure-Log([string]$file) {
    $rows = @()
    $colours = [regex]([string][char]27 + '\[[0-9;]*m')
    foreach ($raw in Get-Content $file) {
        # (The layer's lines to the window carry colour codes.)
        $line = $colours.Replace($raw, '')
        if ($line -match $meter) {
            $stamp = $null
            if ($line -match '^(\S+)\s') { [void][datetime]::TryParse($Matches[1], [ref]$stamp) }
            $null = $line -match $meter
            $rows += [pscustomobject]@{ At = $stamp; Fps = [double]$Matches[1]; Ms = [double]$Matches[2]; Cpu = [double]$Matches[3] }
        }
    }
    if (-not $rows) { return $null }
    $stamped = @($rows | Where-Object At)
    if ($stamped.Count -gt 0) {
        $end = ($stamped | Select-Object -Last 1).At
        $rows = @($stamped | Where-Object { ($end - $_.At).TotalSeconds -le $LastSeconds })
    } else {
        # No times read: the lines come every 5 s.
        $rows = @($rows | Select-Object -Last ([math]::Max(1, [int]($LastSeconds / 5))))
    }
    $ms = @($rows.Ms | Sort-Object)
    $cpu = @($rows.Cpu | Sort-Object)
    [pscustomobject]@{
        Lines     = $rows.Count
        MedianMs  = $ms[[int][math]::Floor($ms.Count / 2)]
        P95Ms     = $ms[[int][math]::Min($ms.Count - 1, [math]::Ceiling($ms.Count * 0.95) - 1)]
        MedianFps = [math]::Round(1000 / $ms[[int][math]::Floor($ms.Count / 2)], 1)
        CpuMs     = $cpu[[int][math]::Floor($cpu.Count / 2)]
    }
}

function Show-Table {
    $table = foreach ($name in $runs.Keys) {
        $file = Join-Path $out "$name.log"
        if (-not (Test-Path $file)) { continue }
        $m = Measure-Log $file
        if (-not $m) { [pscustomobject]@{ Run = $name; Note = 'no frame-rate lines in the log' }; continue }
        [pscustomobject]@{ Run = $name; 'Median ms' = $m.MedianMs; 'p95 ms' = $m.P95Ms; 'Median fps' = $m.MedianFps; 'Preparing ms' = $m.CpuMs; Lines = $m.Lines }
    }
    $table | Format-Table -AutoSize | Out-String | Tee-Object (Join-Path $out 'summary.txt')
    $cbv = Select-String -Path (Join-Path $out 'cbvplace.log') -Pattern 'table constant buffers in place' -ErrorAction SilentlyContinue | Select-Object -Last 1
    if ($cbv) { "Constant buffers in place: $($cbv.Line)" | Tee-Object -Append (Join-Path $out 'summary.txt') }
    $asks = @(Select-String -Path (Join-Path $out 'base.log') -Pattern 'the title asks for processors' -ErrorAction SilentlyContinue)
    if ($asks.Count) {
        "The game's askings for processors (base run): $($asks.Count) different ones; the first:" | Tee-Object -Append (Join-Path $out 'summary.txt')
        $asks | Select-Object -First 12 | ForEach-Object { '  ' + ($_.Line -replace '^.*the title asks for processors: ', '') } | Tee-Object -Append (Join-Path $out 'summary.txt')
    }
    $ports = Select-String -Path (Join-Path $out '*.log') -Pattern 'renderer port 2: \d+ of \d+' -ErrorAction SilentlyContinue |
        Select-Object -First 1
    if ($ports) { "Port 2 patch sites: $($ports.Line)" | Tee-Object -Append (Join-Path $out 'summary.txt') }
}

if ($Summary) { Show-Table; return }
if (-not $Exe -or -not (Test-Path $Exe)) { Write-Host 'Give -Exe <your copy''s game_scarlett_master.exe>.'; exit 1 }

$menuFile = Join-Path $repo 'victory-settings.txt'
$menuAside = "$menuFile.ab-aside"
if (Test-Path $menuFile) { Move-Item -Force $menuFile $menuAside; Write-Host 'victory-settings.txt moved aside for the runs.' }
$logs = Join-Path $env:LOCALAPPDATA 'victory\logs'
try {
    foreach ($name in $runs.Keys) {
        $switches = @{} + $More
        foreach ($k in $runs[$name].Keys) { $switches[$k] = $runs[$name][$k] }
        Write-Host ''
        Write-Host "=== Run '$name': $(if ($runs[$name].Count) { ($runs[$name].Keys | ForEach-Object { "$_=$($runs[$name][$_])" }) -join ' ' } else { 'no extra switches' })"
        Write-Host '    Load the save, go to the spot, stand still ~90 s, then quit the game.'
        $before = Get-Date
        $build = if ($Pgo -and $name -eq 'pgo') { 'pgo' } else { 'release' }
        & (Join-Path $PSScriptRoot 'play-foxhound.ps1') -Exe $Exe -Build $build -More $switches
        $log = Get-ChildItem $logs -Filter '*.log' -ErrorAction SilentlyContinue |
            Where-Object LastWriteTime -ge $before | Sort-Object LastWriteTime | Select-Object -Last 1
        if ($log) {
            Copy-Item $log.FullName (Join-Path $out "$name.log") -Force
            $m = Measure-Log $log.FullName
            if ($m) { Write-Host ("    median {0} ms ({1} fps), p95 {2} ms, preparing {3} ms over {4} lines" -f $m.MedianMs, $m.MedianFps, $m.P95Ms, $m.CpuMs, $m.Lines) }
            else { Write-Host '    no frame-rate lines found in the log' }
        } else {
            Write-Host "    no new log in $logs"
        }
        if ($name -ne @($runs.Keys)[-1]) { Read-Host '    Press Enter for the next run' | Out-Null }
    }
} finally {
    if (Test-Path $menuAside) { Move-Item -Force $menuAside $menuFile; Write-Host 'victory-settings.txt put back.' }
}
Write-Host ''
Show-Table
Write-Host "Logs and summary.txt are in $out; send that folder back."
