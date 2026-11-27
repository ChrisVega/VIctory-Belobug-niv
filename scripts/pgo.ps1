# A profile-guided build of the layer: built once with counters in it, played once while they count
# which code runs and how often, then built again laid out and inlined for what was counted. Usually a
# few to 15 % less CPU time on code like this, which is what limits the frame rate here. Not run yet on
# Windows: report what goes wrong.
#
#   .\scripts\pgo.ps1 -Exe 'D:\MyDump\game_scarlett_master.exe'
#   .\scripts\pgo.ps1 -Exe ... -SkipPlay        build again from the profile recorded before
#   then play it:  .\scripts\play-nvidia.ps1 -Exe ... -Build pgo
#
# The session with counters runs slower than usual (that is the counters). Play it like a normal
# session (after at least one ordinary session, so its shaders are translated) for about 10 minutes: load a save, walk and drive through busy streets, open the map and
# menus once, so the profile holds what a session does. Then quit the game.
#
# After the code changes (a git pull), run this again: an old profile still works for what did not
# change, but helps less. The F1 menu's switches change what code runs: record with the ones you play
# with.
param(
    [Parameter(Mandatory)][string]$Exe,
    [switch]$SkipPlay,
    [hashtable]$More = @{}
)
$ErrorActionPreference = 'Continue'   # (see ab-nvidia.ps1)
# Flags for rustc, given so that a folder with a space in its name stays one word (cargo splits
# CARGO_ENCODED_RUSTFLAGS at this character only).
function Set-RustFlags([string[]]$flags) { $env:CARGO_ENCODED_RUSTFLAGS = $flags -join [char]0x1f }
$repo = Split-Path $PSScriptRoot -Parent
$data = Join-Path $repo 'target\pgo-data'
$merged = Join-Path $data 'merged.profdata'
Push-Location $repo
try {
    # llvm-profdata, which merges the counts, comes with the toolchain's llvm-tools.
    Write-Host 'Making sure the toolchain has llvm-tools...'
    rustup component add llvm-tools-preview | Out-Host
    $sysroot = (rustc --print sysroot).Trim()
    $profdata = Get-ChildItem $sysroot -Recurse -Filter 'llvm-profdata.exe' -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $profdata) { Write-Host "No llvm-profdata.exe under $sysroot."; exit 1 }

    if (-not $SkipPlay) {
        New-Item -ItemType Directory -Force $data | Out-Null
        Get-ChildItem $data -Filter '*.profraw' -ErrorAction SilentlyContinue | Remove-Item -Force
        Write-Host 'Building the layer with counters (a full build, several minutes)...'
        # RUSTFLAGS replaces .cargo/config.toml's flags: the processor's own target is given again.
        # victory_pgo: the counts are written out every 30 s too (apps/victory/src/main.rs).
        Set-RustFlags @('-C', 'target-cpu=native', '--cfg', 'victory_pgo', '-C', "profile-generate=$data")
        try {
            cargo build --locked --profile pgo -p victory --target-dir (Join-Path $repo 'target\pgo-gen')
        } finally { Remove-Item Env:CARGO_ENCODED_RUSTFLAGS -ErrorAction SilentlyContinue }
        $counted = Join-Path $repo 'target\pgo-gen\pgo\victory.exe'
        if (-not (Test-Path $counted)) { Write-Host "The build did not make $counted."; exit 1 }

        Write-Host ''
        Write-Host 'Starting the game with counters: play about 10 minutes (walk, drive, menus), then quit.'
        # -NoPrepare: the shaders earlier sessions translated are found again; translating them all with
        # the counted build would take several times as long.
        & (Join-Path $PSScriptRoot 'play-foxhound.ps1') -Exe $Exe -VictoryExe $counted -NoPrepare -More $More
    }

    $raw = @(Get-ChildItem $data -Filter '*.profraw' -ErrorAction SilentlyContinue)
    if ($raw.Count -eq 0) { Write-Host "No counts in $data (*.profraw): the session wrote none."; exit 1 }
    Write-Host "Merging $($raw.Count) count files..."
    & $profdata.FullName merge -o $merged @($raw.FullName)
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path $merged)) { Write-Host 'llvm-profdata merge failed.'; exit 1 }

    Write-Host 'Building the layer from the profile (a full build, several minutes)...'
    # (The launcher's -Build pgo gives the very same flags, so it does not build again.)
    Set-RustFlags @('-C', 'target-cpu=native', '-C', "profile-use=$merged", '-C', 'llvm-args=-pgo-warn-mismatch=false')
    try { cargo build --locked --profile pgo -p victory } finally { Remove-Item Env:CARGO_ENCODED_RUSTFLAGS -ErrorAction SilentlyContinue }
    $built = Join-Path $repo 'target\pgo\victory.exe'
    if (-not (Test-Path $built)) { Write-Host "The build did not make $built."; exit 1 }
} finally { Pop-Location }
Write-Host ''
Write-Host "Done: $built. Play it with:  .\scripts\play-nvidia.ps1 -Exe '$Exe' -Build pgo"
Write-Host "To compare it with the plain build:  .\scripts\ab-nvidia.ps1 -Exe '$Exe' -Pgo"
