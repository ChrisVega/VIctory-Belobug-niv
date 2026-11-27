# Measures where this fork stands on an NVIDIA PC before anything is changed for it,
# and writes everything to one folder to send back (docs/nvidia-plan.md, "Step 0").
#   scripts\nvidia-baseline.ps1 -Exe <your copy's executable>
#   scripts\nvidia-baseline.ps1 -Exe <...> -SkipShaders        only the game run
#   scripts\nvidia-baseline.ps1 -Exe <...> -SkipRun            only the shader census
# -Console  series-s (default, the lighter profile) or series-x
# -At       seconds after start to record the timeline and profile (default 120): be in
#           the world by then, standing still in a busy street, and stay there ~30 s
# Build first, as README.md says:  cargo build --locked --profile diag -p victory --features diagnostics
# PowerShell 7 (pwsh) is recommended: Windows PowerShell 5.1 also works but its logs are noisier.
param(
    [Parameter(Mandatory)][string]$Exe,
    [ValidateSet('series-s', 'series-x')][string]$Console = 'series-s',
    [int]$At = 120,
    [switch]$SkipShaders,
    [switch]$SkipRun
)
$ErrorActionPreference = 'Stop'
$root = Resolve-Path (Join-Path $PSScriptRoot '..')
$victory = Join-Path $root 'target\diag\victory.exe'
if (-not (Test-Path $victory)) { Write-Host "No $victory. Build it first (README.md)."; exit 1 }
if (-not (Test-Path $Exe)) { Write-Host "No $Exe."; exit 1 }
$Exe = (Resolve-Path $Exe).Path
$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$out = Join-Path $root "baseline\$stamp"
New-Item -ItemType Directory -Force $out | Out-Null
Write-Host "Writing to $out"

# 1. The PC, the driver and the build.
$gpu = Get-CimInstance Win32_VideoController | Select-Object Name, DriverVersion, AdapterRAM
$cpu = Get-CimInstance Win32_Processor | Select-Object Name, NumberOfCores, NumberOfLogicalProcessors
$ram = [math]::Round((Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory / 1GB, 1)
$commit = git -C $root rev-parse --short HEAD 2>$null
$dirty = if (git -C $root status --porcelain 2>$null) { ' (with local changes)' } else { '' }
@(
    "date: $stamp"
    "commit: $commit$dirty"
    "console profile: $Console"
    "ram GB: $ram"
    ($cpu | Format-List | Out-String).Trim()
    ($gpu | Format-List | Out-String).Trim()
) | Set-Content (Join-Path $out 'system.txt')
if (Get-Command nvidia-smi -ErrorAction SilentlyContinue) {
    nvidia-smi -q | Set-Content (Join-Path $out 'nvidia-smi.txt')
}

# 2. Shader census: which of the title's console wave64 programs this card's 32-lane waves
# cannot take, and why (VICTORY_WAVE_WHY). Minutes; uses every core.
if (-not $SkipShaders) {
    $game = Split-Path $Exe -Parent
    Write-Host "Shader census over $game (a few minutes)..."
    $env:VICTORY_WAVE_WHY = '1'
    try {
        & $victory translate $game --list 1> (Join-Path $out 'shaders-list.txt') 2> (Join-Path $out 'shaders-why.txt')
    } finally { Remove-Item Env:VICTORY_WAVE_WHY }
    $why = Get-Content (Join-Path $out 'shaders-why.txt') | Where-Object { $_ -match '^WAVE64-' }
    $summary = @("WAVE64-WHY lines (programs kept at 64 lanes), by reason:")
    $summary += $why | Where-Object { $_ -match '^WAVE64-WHY' } | ForEach-Object { ($_ -replace '^.*\[', '[') } |
        Group-Object | Sort-Object Count -Descending | ForEach-Object { "{0,7}  {1}" -f $_.Count, $_.Name }
    $summary += ""
    $summary += "Retries (WAVE64-RETRY), by outcome:"
    $summary += $why | Where-Object { $_ -match '^WAVE64-RETRY' } | ForEach-Object { $_ -replace '0x[0-9a-f]+', '#' } |
        Group-Object | Sort-Object Count -Descending | Select-Object -First 30 | ForEach-Object { "{0,7}  {1}" -f $_.Count, $_.Name }
    $summary += ""
    $summary += "Last lines of the census:"
    $summary += Get-Content (Join-Path $out 'shaders-list.txt') -Tail 15
    $summary | Set-Content (Join-Path $out 'shaders-summary.txt')
    $summary | Select-Object -First 25 | Write-Host
}

# 3. One run of the game: the log, a timeline of 3 frames and a stack profile at -At seconds,
# and the process's memory and the card's memory every 5 s.
if (-not $SkipRun) {
    $timeline = Join-Path $out 'timeline.json'
    $stacks = Join-Path $out 'profile.txt'
    $more = @{
        VICTORY_TIMELINE        = $timeline
        VICTORY_TIMELINE_AT     = "$At"
        VICTORY_TIMELINE_FRAMES = '3'
        VICTORY_PROFILE         = "$($At + 5),$($At + 25),5,$stacks"
        VICTORY_FRAME_INTERVAL_MS = '16.667'
    }
    $memory = Join-Path $out 'memory.csv'
    $sampler = Start-Job -ArgumentList $memory {
        param($file)
        'seconds,private_GB,working_set_GB,gpu_used_MB' | Set-Content $file
        $start = Get-Date
        $smi = [bool](Get-Command nvidia-smi -ErrorAction SilentlyContinue)
        while ($true) {
            Start-Sleep 5
            $p = Get-Process victory -ErrorAction SilentlyContinue | Select-Object -First 1
            if (-not $p) { continue }
            $vram = if ($smi) { (nvidia-smi --query-gpu=memory.used --format=csv,noheader,nounits).Trim() } else { '' }
            '{0},{1:N2},{2:N2},{3}' -f [int]((Get-Date) - $start).TotalSeconds,
                ($p.PrivateMemorySize64 / 1GB), ($p.WorkingSet64 / 1GB), $vram | Add-Content $file
        }
    }
    Write-Host ""
    Write-Host "Starting the game. Get into the world and stand in a busy street before $At s;"
    Write-Host "stay there until about $($At + 30) s, then quit the game normally."
    $log = Join-Path $out 'run-log.txt'
    $settings = @{} + $more
    try {
        # play.ps1 sets the fork's usual settings and passes -Console on as --console.
        Push-Location $root
        & (Join-Path $PSScriptRoot 'play.ps1') -Exe $Exe -More $settings -Console $Console 2> $log
    } finally {
        Pop-Location
        Stop-Job $sampler; Remove-Job $sampler
    }
    $frames = Select-String -Path $log -Pattern 'frame account per frame|a frame in .* submissions|host wave lanes|adapter' |
        Select-Object -Last 20 | ForEach-Object { $_.Line }
    $frames | Set-Content (Join-Path $out 'run-summary.txt')
    $frames | Write-Host
}

Write-Host ""
Write-Host "Done. Send the folder $out (zip it; timeline.json can be large)."
