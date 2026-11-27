# Where this fork stands (2026-11-27)

Target PC: Ryzen 5 7600X, 32 GB DDR5, GeForce RTX 4070 Ti SUPER 16 GB.
Nothing below has been run on that PC yet: every number is someone else's.

## What the branch `nvidia` is

| Layer | From | What it brings |
|---|---|---|
| Base | [readmet3xt-lab/foxhound](https://github.com/readmet3xt-lab/foxhound) 454ffead | DLSS SR, native 1440p Series X profile, 64-lane compute on 32-lane NVIDIA waves, descriptor-heap work for NVIDIA's capped view heap, shader/pipeline warm-up in the launcher. 30 fps steady to the first boat ride on an RTX 4070 SUPER 12 GB + 7800X3D + 32 GB. |
| Merged | [trustno1-coder/VIctory-NVIDIA](https://github.com/trustno1-coder/VIctory-NVIDIA) 9341f431 | DLSS frame generation 2x-6x (Streamline), F1 settings menu, F3 stats panel, water without dark blocks, community fixes (ambient probe, dynamic slot heap). |
| Taken | [Elsupremo20/VIctory-NVIDIA](https://github.com/Elsupremo20/VIctory-NVIDIA) dfee8a79, `shadow.rs` only | Exact-copy buffers pooled and made outside the global lock (1.5-3 s to 0.26 s of list-translation CPU a frame on an RTX 4070). `VICTORY_EXACT_REUSE=0` turns it off. |

foxhound publishes one squashed commit; its history is trustno1-coder's up to
02fc18a2, so the branch keeps that history and adds foxhound's difference as one commit.

Checked here (Linux, no GPU): the whole Windows workspace type-checks with and
without `diagnostics` (`scripts/check-windows.sh`), and the shader translator's
unit tests pass (205). Not checked: linking, running, anything on a GPU.
`clippy -D warnings` fails on test code that foxhound and trustno1-coder carry already
(lint only).

## How to run it (at home)

```powershell
git clone -b nvidia https://github.com/ChrisVega/VIctory-Belobug-niv
cd VIctory-Belobug-niv
copy victory.example.toml victory.toml      # set game_dir to your dump's folder, outside this one
.\Get-NVIDIA-DLSS.cmd                        # once: NVIDIA's own Streamline files from NVIDIA-RTX's GitHub
scripts\play-nvidia.ps1 -Exe 'D:\path\to\game_scarlett_master.exe'
```

Build from source; do not use prebuilt `victory.exe` downloads from other forks' releases.

## What to expect on this PC

The layer, not the card, sets the frame rate: one CPU thread submits the title's work
(about 33 ms a frame on foxhound's PC). foxhound's own reports:

| PC | Reported |
|---|---|
| RTX 4070 SUPER, 7800X3D, 32 GB | 30 fps (the PC it is tuned on) |
| RTX 4070 SUPER, i5-12600KF, 32 GB DDR4 | 10-15 fps in the prologue, 30 in the opening |
| RX 9060 XT, Ryzen 5 7500F, 32 GB DDR5 | 10-25 fps |

The 7600X has fast cores but no 3D V-Cache, so expect between those rows: roughly
15-30 fps depending on the scene. The 16 GB card is an advantage: the code gives
2 GB of VRAM to title buffers on 16 GB cards (512 MB on 12 GB), and frame generation
has more room.

## Most pressing issues, in order

1. **The CPU-bound submit thread.** On a non-X3D CPU this is the frame rate.
   Belobug's newest renderer patches cut exactly this thread on the 7900 XTX and are
   *not* in this base: `VICTORY_PORT_DESCRIPTORS` (no scan of ~600,000 descriptor
   slots a frame), `VICTORY_PORT_CBV` (constant buffers read in place, ~22,000 fills a
   frame to none, -4.7 ms), `VICTORY_PORT_GUARD` (-2 ms) and the newer
   `VICTORY_PORT_JOURNAL`. They are CPU-side and should help NVIDIA too, but the base is
   146 commits / ~20,000 lines behind Belobug, so porting them is real work. Largest
   expected gain.
2. **A baseline on the real PC.** Nothing is measured on a 7600X + 4070 Ti SUPER. One
   run with `-Build diag` and the F3 panel, the log in `%LOCALAPPDATA%\victory\logs`,
   decides what comes first.
3. **32 GB of RAM.** foxhound uses 20 GB in use / 28 GB committed to the first boat
   ride; nothing after it (city, driving, combat) is measured. Keep the page file on.
4. **Hitches** when scenes stream in, a 4 s freeze at the first 3D frame of a new game,
   and a stutter on the first run of each build (the launcher warms pipelines ahead;
   it gets better over launches).
5. **Picture:** no ray tracing (an estimate stands in), the heat-haze pass left out,
   square blocks in some clouds, water reflects only the sky.
6. **Lint debt:** `clippy -D warnings` on test code, inherited.
