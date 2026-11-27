# Checks this PC before the first session and says what to change: the settings that matter when the
# processor is the limit (memory speed, power plan), what the tests need (Resizable BAR, frame generation's
# GPU scheduling), and what the build needs. It changes nothing. Not run yet on Windows: report what goes wrong.
#
#   .\scripts\preflight.ps1
#   .\scripts\preflight.ps1 -Exe 'D:\MyDump\game_scarlett_master.exe'     also checks the game's folder
param([string]$Exe)
$ErrorActionPreference = 'Continue'
$repo = Split-Path $PSScriptRoot -Parent
$script:bad = 0
function Say([string]$state, [string]$what, [string]$more) {
    $colour = 'Red'
    if ($state -eq 'OK') { $colour = 'Green' } elseif ($state -eq 'CHECK') { $colour = 'Yellow' }
    if ($state -ne 'OK') { $script:bad++ }
    Write-Host ('[{0,-5}] ' -f $state) -ForegroundColor $colour -NoNewline
    Write-Host $what
    if ($more) { Write-Host "        $more" -ForegroundColor DarkGray }
}

Write-Host '--- The PC'
$cpu = Get-CimInstance Win32_Processor | Select-Object -First 1
Say 'OK' ("Processor: {0} ({1} cores, {2} logical)" -f $cpu.Name.Trim(), $cpu.NumberOfCores, $cpu.NumberOfLogicalProcessors)

# Memory: the speed it runs at against the speed its modules are made for (EXPO/XMP off: far below).
$sticks = @(Get-CimInstance Win32_PhysicalMemory)
$total = [math]::Round((($sticks | Measure-Object Capacity -Sum).Sum) / 1073741824)
$now = ($sticks | Measure-Object ConfiguredClockSpeed -Maximum).Maximum
$made = ($sticks | Measure-Object Speed -Maximum).Maximum
if ($total -lt 30) { Say 'BAD' "Memory: $total GB" 'The layer needs 32 GB or more.' }
elseif ($now -and $now -le 4800) { Say 'CHECK' "Memory: $total GB running at $now MHz" 'That is DDR5 without its profile: turn EXPO (or XMP) on in the BIOS. The frame rate here follows memory speed.' }
elseif ($now -and $made -and $now -lt $made) { Say 'CHECK' "Memory: $total GB running at $now MHz, modules made for $made MHz" 'Turn EXPO (or XMP) on in the BIOS.' }
else { Say 'OK' "Memory: $total GB at $now MHz" }
if ($sticks.Count -eq 1) { Say 'CHECK' 'Memory: one module' 'One module runs single-channel: about half the memory speed of two.' }

# Page file: 28 GB were committed on a 32 GB PC in the opening.
$page = @(Get-CimInstance Win32_PageFileUsage)
if ($page.Count -eq 0) { Say 'BAD' 'Page file: none' 'Turn it on (system managed): the layer commits close to 32 GB.' }
else { Say 'OK' ("Page file: {0} MB allocated" -f (($page | Measure-Object AllocatedBaseSize -Sum).Sum)) }

# The card and its driver.
$card = Get-CimInstance Win32_VideoController | Where-Object { $_.Name -match 'NVIDIA' } | Select-Object -First 1
if (-not $card) { Say 'BAD' 'No NVIDIA card found' }
else { Say 'OK' ("Card: {0}, driver {1}" -f $card.Name, $card.DriverVersion) }

# Resizable BAR: the card's memory window on the bus. 256 MB: off.
$smi = Get-Command nvidia-smi -ErrorAction SilentlyContinue
if ($smi) {
    $q = (& nvidia-smi -q 2>$null) -join "`n"
    if ($q -match 'Resizable BAR[^\r\n]*:\s*(Enabled|Yes)') { Say 'OK' 'Resizable BAR: on' }
    elseif ($q -match 'Resizable BAR[^\r\n]*:\s*(Disabled|No)') { Say 'CHECK' 'Resizable BAR: off' 'Turn "Above 4G decoding" and "Resizable BAR" on in the BIOS (the bar1024 test run needs it).' }
    else { Say 'CHECK' 'Resizable BAR: not told by nvidia-smi' 'NVIDIA Control Panel, Help, System Information shows it; the layer''s log says "card memory the CPU maps supported=true".' }
} else { Say 'CHECK' 'nvidia-smi not found' 'It comes with the driver; Resizable BAR could not be checked.' }

# Hardware-accelerated GPU scheduling (frame generation needs it): HwSchMode 2.
$hags = (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\GraphicsDrivers' -ErrorAction SilentlyContinue).HwSchMode
if ($hags -eq 2) { Say 'OK' 'Hardware-accelerated GPU scheduling: on' }
else { Say 'CHECK' 'Hardware-accelerated GPU scheduling: off' 'Settings, System, Display, Graphics, Default graphics settings (DLSS frame generation needs it). Restart after.' }

# Game Mode and the power plan.
$mode = (Get-ItemProperty 'HKCU:\Software\Microsoft\GameBar' -ErrorAction SilentlyContinue).AutoGameModeEnabled
if ($mode -eq 0) { Say 'CHECK' 'Game Mode: off' 'Settings, Gaming, Game Mode.' } else { Say 'OK' 'Game Mode: on' }
$plan = (powercfg /getactivescheme 2>$null) -join ' '
if ($plan -match 'Power saver') { Say 'CHECK' "Power plan: $plan" 'Use Balanced or High performance.' } else { Say 'OK' ("Power plan: {0}" -f ($plan -replace '^.*\(', '(')) }

Write-Host ''
Write-Host '--- The build'
foreach ($tool in @('git', 'cargo', 'rustup')) {
    if (Get-Command $tool -ErrorAction SilentlyContinue) { Say 'OK' "$tool found" }
    else { Say 'BAD' "$tool not found" $(if ($tool -eq 'git') { 'https://git-scm.com' } else { 'https://rustup.rs' }) }
}
$vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
if (Test-Path $vswhere) {
    $vc = & $vswhere -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath 2>$null
    if ($vc) { Say 'OK' "Visual C++ build tools: $vc" }
    else { Say 'BAD' 'Visual C++ build tools not found' 'Visual Studio Build Tools with "Desktop development with C++".' }
} else { Say 'BAD' 'Visual Studio Build Tools not found' 'https://visualstudio.microsoft.com/visual-cpp-build-tools/ with "Desktop development with C++".' }
$drive = (Get-Item $repo).PSDrive
$free = [math]::Round($drive.Free / 1073741824)
if ($free -lt 25) { Say 'CHECK' "Free space on $($drive.Name): $free GB" 'The builds take about 15 GB (release, diagnostics and the profile-guided ones together).' } else { Say 'OK' "Free space on $($drive.Name): $free GB" }
if (Test-Path (Join-Path $repo 'victory.toml')) { Say 'OK' 'victory.toml is there' }
else { Say 'CHECK' 'No victory.toml' 'copy victory.example.toml victory.toml, then set game_dir to your dump''s folder.' }
if (Test-Path (Join-Path $repo 'nvidia-sdk')) { Say 'OK' 'NVIDIA Streamline files are there (DLSS)' }
else { Say 'CHECK' 'No nvidia-sdk folder' 'Run .\Get-NVIDIA-DLSS.cmd once for DLSS and frame generation (the game runs without).' }

if ($Exe) {
    Write-Host ''
    Write-Host '--- The game'
    if (-not (Test-Path -LiteralPath $Exe)) { Say 'BAD' "No $Exe" }
    else {
        $item = Get-Item -LiteralPath $Exe
        Say 'OK' ("{0}, {1:N0} MB" -f $item.Name, ($item.Length / 1048576))
        if ($item.FullName.StartsWith($repo, [StringComparison]::OrdinalIgnoreCase)) { Say 'BAD' 'The game lies inside this folder' 'It must be outside the repository (the tools refuse otherwise).' }
        $disk = Get-PhysicalDisk -ErrorAction SilentlyContinue | Select-Object -First 8
        if ($disk -and -not ($disk | Where-Object MediaType -eq 'SSD')) { Say 'CHECK' 'No SSD found' 'The game streams from disk all the time: an SSD is needed.' }
    }
}
Write-Host ''
if ($script:bad -eq 0) { Write-Host 'All good.' -ForegroundColor Green }
else { Write-Host "$($script:bad) thing(s) to look at above." -ForegroundColor Yellow }
