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
#   2. stand still there for about 60 seconds without touching anything;
#   3. quit the game (from its menu, or close the window). The next run starts after a key press.
# The table uses the frame-rate lines of the last 45 seconds before the game ended.
#
# What victory-settings.txt (the F1 menu's saved choices) holds would go over these switches, so it is
# moved aside for the runs and put back at the end.
param(
    [string]$Exe,
    [string[]]$Only,
    [int]$LastSeconds = 45,
    [switch]$Summary,
    [switch]$Hardware,
    [switch]$Pgo,
    [hashtable]$More = @{}
)
$ErrorActionPreference = 'Stop'
$repo = Split-Path $PSScriptRoot -Parent
$out = Join-Path $repo 'baseline\ab'
New-Item -ItemType Directory -Force $out | Out-Null

# name, switches
$runs = [ordered]@{
    'base'        = @{}
    'descriptors' = @{ VICTORY_PORT_DESCRIPTORS = '1' }
    'heapsync'    = @{ VICTORY_HEAP_SYNC_AT_SUBMIT = '1' }
    'fused'       = @{ VICTORY_UNDER_FUSED = '1' }
    'barriers'    = @{ VICTORY_JOIN_BARRIERS = '1' }
    'upqueue'     = @{ VICTORY_UP_QUEUE = '1' }
    'meter'       = @{ VICTORY_METER_THREAD = '1' }
    'constants'   = @{ VICTORY_PORT_CONSTANTS = '1' }
    'cbvplace'    = @{ VICTORY_PORT_CONSTANTS = '1'; VICTORY_CBV_IN_PLACE = '1' }
    'rootraw'     = @{ VICTORY_ROOT_CBV_RAW = '1' }
    'cbvshare'    = @{ VICTORY_CBV_SHARE = '1' }
    'unwatched'   = @{ VICTORY_UNWATCHED_DIFF = '1' }
    'all'         = @{
        VICTORY_PORT_DESCRIPTORS = '1'; VICTORY_HEAP_SYNC_AT_SUBMIT = '1'; VICTORY_UNDER_FUSED = '1'
        VICTORY_JOIN_BARRIERS = '1'; VICTORY_UP_QUEUE = '1'; VICTORY_METER_THREAD = '1'
        VICTORY_PORT_CONSTANTS = '1'; VICTORY_CBV_IN_PLACE = '1'; VICTORY_ROOT_CBV_RAW = '1'
        VICTORY_CBV_SHARE = '1'; VICTORY_UNWATCHED_DIFF = '1'
    }
}
# -Hardware: settings sized for a 6-core / 12-thread CPU and a 16 GB card with Resizable BAR. The base
# run is the same; each other run changes one number.
if ($Hardware) {
    $runs = [ordered]@{
        'base'        = @{}
        # Threads translating list calls (8 by default) and parts a submission is joined from (8): with
        # 12 logical cores and the title's own threads, fewer may wait less for a core.
        'thin6'       = @{ VICTORY_THIN_THREADS = '6' }
        'thin4'       = @{ VICTORY_THIN_THREADS = '4' }
        'join4'       = @{ VICTORY_JOIN_PARTS = '4' }
        # The submitting thread on a core of its own; the title's threads and ours on the other five.
        'lanecore'    = @{ VICTORY_LANE_CORE = '1' }
        'lanecore-thin4' = @{ VICTORY_LANE_CORE = '1'; VICTORY_THIN_THREADS = '4' }
        # What the game asks for processors (masks made for the console's eight cores) not passed on.
        'noaffinity'  = @{ VICTORY_TITLE_AFFINITY = '0' }
        # Windows the CPU fills straight into card memory over Resizable BAR (0 by default): needs BAR on
        # in the BIOS and a driver that offers it (the log says 'card memory the CPU maps supported=true').
        'bar512'      = @{ VICTORY_WINDOWS_BAR_MB = '512' }
        'bar1024'     = @{ VICTORY_WINDOWS_BAR_MB = '1024' }
        # Card memory for copies of title buffers (2048 MB by default on a 16 GB card).
        'cardbuf3072' = @{ VICTORY_CARD_BUFFERS_MB = '3072' }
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
    foreach ($line in Get-Content $file) {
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
        $rows = @($rows | Select-Object -Last $LastSeconds)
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
        Write-Host '    Load the save, go to the spot, stand still ~60 s, then quit the game.'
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
