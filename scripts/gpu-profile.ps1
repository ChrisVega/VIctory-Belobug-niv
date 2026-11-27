# Where the card's time goes on this PC, and which of the title's shaders still need 64-lane waves on
# NVIDIA's 32-lane ones: the two things GPU-side work here is chosen from. Not run yet on Windows: report
# what goes wrong.
#
#   .\scripts\gpu-profile.ps1 -Exe 'D:\MyDump\game_scarlett_master.exe'            both parts
#   .\scripts\gpu-profile.ps1 -Exe ... -CensusOnly                                  only the shader census
#   .\scripts\gpu-profile.ps1 -Exe ... -TimingOnly                                  only the timed game run
#
# 1. Shader census (no game window; a few minutes, every core): `victory translate` over the game's folder
#    as a 32-lane card sees it, with VICTORY_WAVE_WHY=1, so each program kept at 64 lanes, and why, is
#    written down.
# 2. Timed run (the diagnostics build, which is slower; it is built first if missing): every list runs on
#    its own and is timed on the card (VICTORY_GPU_TIMING=1), and a timeline of 3 frames is written at
#    -At seconds. Load a save, stand still in a busy street before -At seconds, stay ~30 s, quit.
# Everything goes to baseline\gpu-<time>\: send that folder back (zip it; timeline.json can be large).
param(
    [Parameter(Mandatory)][string]$Exe,
    [int]$At = 150,
    [switch]$CensusOnly,
    [switch]$TimingOnly,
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

if (-not $TimingOnly) {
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

if (-not $CensusOnly) {
    $switches = @{
        VICTORY_GPU_TIMING      = '1'
        VICTORY_D3D12_DRED      = 'light'   # the commands are noted with it, so slow lists name theirs
        VICTORY_TIMELINE        = (Join-Path $out 'timeline.json')
        VICTORY_TIMELINE_AT     = "$At"
        VICTORY_TIMELINE_FRAMES = '3'
        # The census of which title memory the host could open in place (30 and 150 s in; crate::inplace).
        VICTORY_INPLACE_PROBE   = '1'
    }
    foreach ($k in $More.Keys) { $switches[$k] = $More[$k] }
    $menuFile = Join-Path $repo 'victory-settings.txt'
    $aside = "$menuFile.gpu-aside"
    if (Test-Path $menuFile) { Move-Item -Force $menuFile $aside }
    $logs = Join-Path $env:LOCALAPPDATA 'victory\logs'
    $before = Get-Date
    Write-Host ''
    Write-Host "Timed run (diagnostics build). Be standing in a busy street before $At s, stay until about $($At + 30) s, then quit."
    try {
        & (Join-Path $PSScriptRoot 'play-foxhound.ps1') -Exe $Exe -Build diag -More $switches
    } finally {
        if (Test-Path $aside) { Move-Item -Force $aside $menuFile }
    }
    $log = Get-ChildItem $logs -Filter '*.log' -ErrorAction SilentlyContinue |
        Where-Object LastWriteTime -ge $before | Sort-Object LastWriteTime | Select-Object -Last 1
    if ($log) {
        Copy-Item $log.FullName (Join-Path $out 'run.log')
        Select-String -Path $log.FullName -Pattern "the card's time by|ms/frame \(|host wave lanes|host view heaps hold|renderer port 2:|the title asks for processors|memory: |memory, what holds it|left out|in place" |
            Select-Object -Last 60 | ForEach-Object { $_.Line } | Set-Content (Join-Path $out 'run-summary.txt')
        Get-Content (Join-Path $out 'run-summary.txt') | Select-Object -Last 12 | Write-Host
    } else {
        Write-Host "No new log in $logs."
    }
}
Write-Host ''
Write-Host "Done. Send the folder $out back."
