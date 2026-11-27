# Where the time goes on this PC, on the processor and on the card, and which of the title's shaders still
# need 64-lane waves on NVIDIA's 32-lane ones: what the next work here is chosen from. Not run yet on
# Windows: report what goes wrong.
#
#   .\scripts\gpu-profile.ps1 -Exe 'D:\MyDump\game_scarlett_master.exe'            all three parts
#   .\scripts\gpu-profile.ps1 -Exe ... -CensusOnly                                  only the shader census
#   .\scripts\gpu-profile.ps1 -Exe ... -CpuOnly                                     only the processor's session
#   .\scripts\gpu-profile.ps1 -Exe ... -TimingOnly                                  only the card's session
#
# 1. Shader census (no game window; a few minutes, every core): `victory translate` over the game's folder
#    as a 32-lane card sees it, with VICTORY_WAVE_WHY=1, so each program kept at 64 lanes, and why, is
#    written down.
# 2. The processor's session (the diagnostics build, built first if missing): stacks of the busiest threads
#    sampled for 30 s, a timeline of 3 frames, the locks' waits. Load a save, stand still in a busy street
#    before -At seconds (150), stay ~45 s, quit.
# 3. The card's session: every list timed on the card (VICTORY_GPU_TIMING=1). Same spot, ~30 s, quit.
# Everything goes to baseline\gpu-<time>\: send that folder back (zip it; the timelines and victory.pdb,
# the build's symbols, are large but compress well).
param(
    [Parameter(Mandatory)][string]$Exe,
    [int]$At = 150,
    [switch]$CensusOnly,
    [switch]$TimingOnly,
    [switch]$CpuOnly,
    [hashtable]$More = @{}
)
# (Not 'Stop': Windows PowerShell 5.1 makes an error of every line a program writes to a redirected error
# stream, which is where the layer logs.)
$ErrorActionPreference = 'Continue'
$repo = Split-Path $PSScriptRoot -Parent
if (-not (Test-Path $Exe)) { Write-Host "No $Exe."; exit 1 }
$Exe = (Resolve-Path $Exe).Path
$out = Join-Path $repo ('baseline\gpu-{0:yyyyMMdd-HHmmss}' -f (Get-Date))
New-Item -ItemType Directory -Force $out | Out-Null
Write-Host "Writing to $out"

# The PC.
$gpu = Get-CimInstance Win32_VideoController | Select-Object -Property @('Name', 'DriverVersion')
$cpu = Get-CimInstance Win32_Processor | Select-Object -Property @('Name', 'NumberOfCores', 'NumberOfLogicalProcessors')
$ram = [math]::Round((Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory / 1073741824, 1)
@(
    "commit: $(git -C $repo rev-parse --short HEAD 2>$null)$(if (git -C $repo status --porcelain 2>$null) { ' (local changes)' })"
    "ram GB: $ram"
    ($cpu | Format-List | Out-String).Trim()
    ($gpu | Format-List | Out-String).Trim()
) | Set-Content (Join-Path $out 'system.txt')

if (-not $TimingOnly -and -not $CpuOnly) {
    $victory = Join-Path $repo 'target\release\victory.exe'
    if (-not (Test-Path $victory)) {
        Write-Host 'Building the release layer first...'
        Push-Location $repo; try { cargo build --locked --release -p victory } finally { Pop-Location }
    }
    Write-Host 'Shader census (a few minutes)...'
    $env:VICTORY_HOST_WAVE = '32'
    $env:VICTORY_WAVE_WHY = '1'
    Push-Location $repo
    try {
        & $victory translate (Split-Path $Exe -Parent) --list 1> (Join-Path $out 'census-list.txt') 2> (Join-Path $out 'census-why.txt')
    } finally {
        Pop-Location
        Remove-Item Env:VICTORY_HOST_WAVE -ErrorAction SilentlyContinue
        Remove-Item Env:VICTORY_WAVE_WHY -ErrorAction SilentlyContinue
    }
    $why = @(Get-Content (Join-Path $out 'census-why.txt') | Where-Object { $_ -match 'WAVE64-' })
    $summary = @("Programs kept at 64 lanes (WAVE64-WHY), by reason:")
    $summary += $why | Where-Object { $_ -match 'WAVE64-WHY' } | ForEach-Object { $_ -replace '^.*?\[', '[' } |
        Group-Object | Sort-Object Count -Descending | ForEach-Object { '{0,7}  {1}' -f $_.Count, $_.Name }
    $summary += ''
    $summary += 'Second tries (WAVE64-RETRY / WAVE64-WIDE), by outcome:'
    $summary += $why | Where-Object { $_ -match 'WAVE64-(RETRY|WIDE)' } | ForEach-Object { $_ -replace '0x[0-9a-f]+', '#' } |
        Group-Object | Sort-Object Count -Descending | Select-Object -First 30 | ForEach-Object { '{0,7}  {1}' -f $_.Count, $_.Name }
    $summary += ''
    $summary += 'Last lines of the census:'
    $summary += Get-Content (Join-Path $out 'census-list.txt') -Tail 12
    $summary | Set-Content (Join-Path $out 'census-summary.txt')
    $summary | Select-Object -First 30 | Write-Host
}

# One session of the diagnostics build with `$switches`, its log and a summary of it kept under `$label`.
function Start-Session([string]$label, [hashtable]$switches, [string]$say) {
    foreach ($k in $More.Keys) { $switches[$k] = $More[$k] }
    $menuFile = Join-Path $repo 'victory-settings.txt'
    $aside = "$menuFile.gpu-aside"
    if (Test-Path $menuFile) { Move-Item -Force $menuFile $aside }
    $logs = Join-Path $env:LOCALAPPDATA 'victory\logs'
    $before = Get-Date
    Write-Host ''
    Write-Host $say
    try {
        & (Join-Path $PSScriptRoot 'play-foxhound.ps1') -Exe $Exe -Build diag -More $switches
    } finally {
        if (Test-Path $aside) { Move-Item -Force $aside $menuFile }
    }
    $log = Get-ChildItem $logs -Filter '*.log' -ErrorAction SilentlyContinue |
        Where-Object LastWriteTime -ge $before | Sort-Object LastWriteTime | Select-Object -Last 1
    if ($log) {
        Copy-Item $log.FullName (Join-Path $out "$label.log")
        $wanted = "the card's time by|ms/frame \(|host wave lanes|host view heaps hold|renderer port 2:|the title asks for processors|memory: |memory, what holds it|left out|in place|ranges held|frame account|woken"
        Select-String -Path $log.FullName -Pattern $wanted |
            Select-Object -Last 80 | ForEach-Object { $_.Line } | Set-Content (Join-Path $out "$label-summary.txt")
        Get-Content (Join-Path $out "$label-summary.txt") | Select-Object -Last 8 | Write-Host
    } else {
        Write-Host "No new log in $logs."
    }
}

if (-not $CensusOnly -and -not $TimingOnly) {
    # Where the processor's time goes: stacks of the busiest threads every 2 ms for 30 s
    # (VICTORY_PROFILE), a timeline of 3 frames with every wait and who ended it, the locks' waits on the
    # frame-rate lines, and the census of title memory the host could open in place.
    Start-Session 'cpu' @{
        VICTORY_PROFILE         = "$($At + 5),$($At + 35),2,$(Join-Path $out 'cpu-stacks.txt')"
        VICTORY_TIMELINE        = (Join-Path $out 'cpu-timeline.json')
        VICTORY_TIMELINE_AT     = "$At"
        VICTORY_TIMELINE_FRAMES = '3'
        VICTORY_INPLACE_PROBE   = '1'
    } "Session 1 of 2, the processor's side (diagnostics build). Be standing in a busy street before $At s, stay until about $($At + 45) s, then quit."
    # The stacks name code by module and offset: the build's symbols turn them into function names.
    $pdb = Join-Path $repo 'target\diag\victory.pdb'
    if ((Test-Path $pdb) -and (Get-Item $pdb).Length -lt 1500000000) { Copy-Item $pdb $out }
    Copy-Item (Join-Path $repo 'target\diag\victory.exe') $out -ErrorAction SilentlyContinue
}
if (-not $CensusOnly -and -not $CpuOnly) {
    # Where the card's time goes: every list runs on its own and is timed (this changes how the
    # processor's side runs, which is why it is a session of its own).
    Start-Session 'gpu' @{
        VICTORY_GPU_TIMING      = '1'
        VICTORY_D3D12_DRED      = 'light'   # the commands are noted with it, so slow lists name theirs
        VICTORY_TIMELINE        = (Join-Path $out 'gpu-timeline.json')
        VICTORY_TIMELINE_AT     = "$At"
        VICTORY_TIMELINE_FRAMES = '3'
    } "Session 2 of 2, the card's side (every list timed: slower). Same spot before $At s, stay until about $($At + 30) s, then quit."
}
Write-Host ''
Write-Host "Done. Send the folder $out back."
