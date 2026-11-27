# The first session on the real PC

Nothing here has run on a PC yet. If a script stops with an error, copy the error text and send it.

## Before anything

1. BIOS: turn **EXPO** on for the memory, and **Resizable BAR** (with "Above 4G decoding") on.
2. Install [Rust](https://rustup.rs) and the
   [Visual Studio Build Tools](https://visualstudio.microsoft.com/visual-cpp-build-tools/) with
   "Desktop development with C++".
3. Have your own dump of the game on an SSD, in a folder **outside** this one.

## Get it and check the PC

```powershell
git clone -b nvidia https://github.com/ChrisVega/VIctory-Belobug-niv
cd VIctory-Belobug-niv
copy victory.example.toml victory.toml      # then set game_dir to the dump's folder
.\Get-NVIDIA-DLSS.cmd                        # once: NVIDIA's DLSS files, from NVIDIA's own GitHub
.\scripts\preflight.ps1 -Exe 'D:\path\to\game_scarlett_master.exe'
```

Fix what `preflight.ps1` marks, then play once to see that it runs at all (the first start builds the
layer and translates the shaders: several minutes):

```powershell
.\scripts\play-nvidia.ps1 -Exe 'D:\path\to\game_scarlett_master.exe'
```

In the game: **F1** settings, **F3** numbers. Save somewhere busy (a street): the tests load that save.

## The tests, most useful first

In every test run: load the save, stand still at the same spot for about 90 seconds, quit the game.

1. The switches most likely to matter (7 runs):
   ```powershell
   .\scripts\ab-nvidia.ps1 -Exe '...' -Only base,placedorder,constants,cbvplace,cbvshare,descriptors,all
   ```
2. Where the time goes (a shader report, then two sessions; follow what it says):
   ```powershell
   .\scripts\gpu-profile.ps1 -Exe '...'
   ```
3. Settings for this processor and card (10 runs):
   ```powershell
   .\scripts\ab-nvidia.ps1 -Exe '...' -Hardware
   ```
4. If there is time: the rest of the switches (`.\scripts\ab-nvidia.ps1 -Exe '...'`), and the
   profile-guided build (`.\scripts\pgo.ps1 -Exe '...'`, then `.\scripts\ab-nvidia.ps1 -Exe '...' -Pgo`).

If a run shows a wrong picture or crashes, that is a result too: note which run, and go on with the next
(`-Only <names>` picks runs).

## What to send back

Zip the folder `baseline` inside the project folder and attach it. If that is too large, the files named
`summary.txt` and `*-summary.txt` in it are the part that matters most; `cpu-stacks.txt` next.
