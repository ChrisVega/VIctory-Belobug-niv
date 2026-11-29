# Where this fork stands (2026-11-27)

Target PC: Ryzen 5 7600X, 32 GB DDR5, GeForce RTX 4070 Ti SUPER 16 GB.
Nothing below has been run on that PC yet: every number is someone else's.

## 2026-11-29: upstream merged again (trustno1-coder/VIctory-NVIDIA fbe3dc20)

Upstream's 1,758 commits since df2daafe are in (DLSS/FSR frame generation work, the
F1 menu's new lines, heap hooks, renderer port 5, an upload copy queue, CPU placement
for Ryzen and two-CCD parts, many fixes). Where this fork and upstream had built the
same thing, upstream's is kept and this fork's is gone; the older notes below still
name them:

| This fork's switch | Upstream's in its place |
|---|---|
| `VICTORY_PORT_DESCRIPTORS` (renderer port 2) | `VICTORY_HEAP_HOOKS=1` (the same six stores, hooked) |
| `VICTORY_CBV_IN_PLACE`, `VICTORY_ROOT_CBV_RAW` | `VICTORY_PORT_CBV=1` (renderer port 5, tables and root) |
| `VICTORY_CBV_SHARE` | `VICTORY_CBV_ONCE=1` |
| `VICTORY_UP_QUEUE`, `VICTORY_JOIN_BARRIERS` | `VICTORY_UPLOAD_QUEUE=<MiB>` (no barrier joining) |
| `VICTORY_UNDER_FUSED` | always fused now (`word_runs_and_update`) |
| `VICTORY_LANE_CORE` | `VICTORY_SUBMIT_CORE_ALONE=1` |
| `VICTORY_TITLE_AFFINITY=0` | `VICTORY_TITLE_AFFINITY=free` (default `fast`) |
| `VICTORY_EXACT_REUSE` | upstream's exact-copy pool (`VICTORY_EXACT_POOL_MB`) |
| `VICTORY_METER_THREAD`, `VICTORY_UNWATCHED_DIFF` | none: left out, both were unmeasured |

Kept from this fork: stages of a draw sharing one descriptor snapshot (063496d3), the
Wave64 `s_cbranch_scc0/1` lowering (266b34e1, #66), the profile-guided build and the A/B
scripts (`scripts/ab-nvidia.ps1` now names upstream's switches). Upstream's three issue
moderation workflows (game requests, spam, title labels) are left out: they act on that
repository's issues.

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
   Belobug's renderer patches for this thread, where they stand here:

   | Belobug patch | Here | Why |
   |---|---|---|
   | Port 1 `VICTORY_PORT_CONSTANTS` | in (from trustno1-coder), off by default | |
   | Port 2 `VICTORY_PORT_DESCRIPTORS` | **ported** (c4af2432, d9f92143, 72d61a87), off by default, F1 menu "DESCRIPTOR STORES MARKED" | the title's six descriptor stores marked instead of scanning ~600,000 slots a frame; patch sites byte-checked |
   | Port 5 `VICTORY_PORT_CBV` | not ported | reads constant buffers through raw twin slots, which need 2^22-view heaps; NVIDIA caps at ~1M, so the base turns twins off there. Needs an NVIDIA design. |
   | Port 5 for NVIDIA `VICTORY_CBV_IN_PLACE` | **new here** (`crate::cbv_place`), off by default, F1 menu "CONSTANT BUFFERS IN PLACE"; needs `VICTORY_PORT_CONSTANTS=1` | no twins and no shader change: a table constant buffer in title memory in place whose address is on 256 bytes gets a view of the title's bytes, the rest are copied as before. Its log line says how many were which; the share on 256 bytes decides how much it saves. |
   | Port 5 root half `VICTORY_ROOT_CBV_RAW` | **new here**, off by default, F1 menu "ROOT CONSTANTS AS RAW" | root constant buffers read as root SRVs (no twins needed): one off 256 bytes is no longer copied, 64 KiB at a time. Such a slot stays a root descriptor of at most 64 KiB (`Translated::raw_constants`), not a one-view table of all that is left of its buffer as the title's own root SRVs are: that would have cost a descriptor slot each and refreshed megabytes. Shaders are translated again when it is switched. Unit test: `root_constant_buffers_read_as_raw_bytes_with_the_switch`. |
   | (new) `VICTORY_CBV_SHARE` | **written here**, off by default, F1 menu "SHARE CONSTANT COPIES" | a list copies each constant buffer (same heap, address and size) once: later tables naming the same bytes share that copy, since all of a list's fills are taken at submission. Card steps re-point every slot that shares a copy (`FillTo::Shared`). A line every second says what share was saved. |
   | (new) `VICTORY_UNWATCHED_DIFF` | **written here**, off by default, F1 menu "UNWATCHED MEMORY COMPARED" | memory neither write-watched nor guarded was copied whole into its copy at every refresh and sent to the card whole (~30 ms a frame when measured). Now, for copies with a side in the card's memory, title memory is read once and compared with the copy; only the dwords that differ are stored and sent (the existing `take` path of `VICTORY_SEND_CHANGED`, used for unwatched memory too). A first version kept a sum per page instead: dropped, because a page another path had written into the copy could be skipped when title memory came back to its old bytes. A line every second says how much was looked at and how much differed. |
   | Port 6 `VICTORY_PORT_GUARD` | not ported | rebuilds the write-guard lock (`watch.rs`) a different way from this base's own fix (faults settle outside the lock, from myokex); 11 conflicting places in the subtlest concurrency code. Not merged blind. |
   | Port 7 heaps' half | in as `VICTORY_HEAP_SYNC_AT_SUBMIT` (trustno1-coder), off by default, F1 menu "HEAP RECORDS AT SUBMIT" | |
   | Port 7 journal half | not ported | 760 lines of the same `watch.rs` lock rework as port 6 |

   A full merge of Belobug (146 commits) was tried: ~230 conflicts in the GPU core where
   foxhound and trustno1-coder rebuilt descriptor handling for NVIDIA. Not done.

   Smaller Belobug CPU commits taken since:

   | Switch | Default here | What it does | Belobug's measurement (RX 7900 XTX) |
   |---|---|---|---|
   | `VICTORY_UNDER_FUSED` (6f3ede5b) | off | changed bytes under shaders' writes compared and put in in one pass | compare 0.42 -> 0.27 ms, frame within noise |
   | `VICTORY_JOIN_BARRIERS` (d3a6c2c3) | off | barrier calls held and sent in one call | -2.4 of 79.5 ms (replay) |
   | `VICTORY_UP_QUEUE` (d3a6c2c3, 53ed64ec) | off | card-memory copies brought up on a copy queue | copies were 5-6 ms of the drawing queue |
   | `VICTORY_METER_THREAD` (f36a0fcf, redone on this base) | off | the meter's 5 s log block off the presenting thread | a ~30 ms hitch every 5 s gone |
   | memory-map walk every 60 lines (fb28d49e) | on (as there) | the walk held the memory map and stalled the submitting thread | 11-13 ms stalls every 30 s gone |
   | idle windows capped under RAM pressure (ffc2cf6f) | on (as there) | optional caches trimmed when system RAM is short | for 32 GB PCs |
   | 888bf1e2 | on | other parts masked out before scanning buffer descriptor slots | fix |

   **To try at home:** `scripts\ab-nvidia.ps1 -Exe <your game_scarlett_master.exe>` runs the game once
   per switch (base, each one alone, all together); in each, load the same save, stand still at the
   same spot ~60 s, quit. It prints a table of median/p95 frame time and keeps the logs in
   `baseline\ab\`. Every switch is also in the F1 menu. The log says
   `renderer port 2: N of 6 descriptor record stores of the title patched`; fewer than 6 means the
   game build's bytes differ there and those sites were left alone.

   Other projects looked at: **kelvaroq** (stellarr-studio) publishes ~10 fps in the prologue on an
   RTX 5080. Its public CPU patches are here already under other names: 0044 in-process copies
   (`safecopy`), 0045 one write-watch asking (`VICTORY_ASK_ONCE`), 0046/0048 present ahead
   (foxhound's relay), 0038/0039 constants in place and ReBAR copies (ports 1/5, `VICTORY_CBV_IN_PLACE`,
   `VICTORY_WINDOWS_BAR_MB`). Not here: 0041 (mesh draws launched by an amplification stage of
   theirs instead of a clamp pass each: GPU time; this base batches the clamps instead, and the
   GPU-timed run will say whether they still cost much) and 0063 (its unified memory, ~2,000 lines
   against an older base, not stable there either). **cool_fox** (codec-d, "CGBJ") was taken down on 2026-11-26; its mirrors
   are not used here.

   From the cool_fox line (DoubleGhosty/cool_fox; codec-d/cool_fox itself is gone, and its last
   commits are in this base already): 266b34e1 (wave64 SCC branches lowered wave-wide on 32-lane
   hosts: more programs translate for NVIDIA), 063496d3 (one descriptor snapshot shared by a draw's
   stages), 0904dc8f (AddressHash for per-draw maps), and VIctory fixes ba5b85eb, 4095721c,
   990f2687. DoubleGhosty's ports 6 and 7 conflict here as much as Belobug's (12 places in
   `watch.rs`) and are not taken.

   **Profiles, for Tuesday:** `scripts\gpu-profile.ps1 -Exe <...>` makes what the next work is
   chosen from, in three parts: a census of the shaders still kept at 64 lanes on a 32-lane card
   and why; a session for the processor's side (the busiest threads' stacks sampled for 30 s with
   `VICTORY_PROFILE`, a timeline of 3 frames with every wait and who ended it, the locks' waits on
   the frame-rate lines, the census of title memory the host could open in place); and a session
   for the card's side with every list timed (`VICTORY_GPU_TIMING=1`, which changes how the
   processor's side runs, hence its own session). Results go to `baseline\gpu-<time>\`, the
   build's symbols with them.

   The launchers now run `cargo build` at every start (nothing to do: seconds), so a pulled change
   is never played with the old build; `-NoBuild` skips it.

   **For this PC (7600X, 4070 Ti SUPER 16 GB, 32 GB):** `scripts\ab-nvidia.ps1 -Exe <...> -Hardware`
   tries our thread pools both ways (`pools-up`: 12 listing / 8 beside the lane / 6 landing, the
   profile the other launcher here uses from 16 logical processors on, +22-29 % in heavy scenes on
   an 8-core processor; `pools-down`: 6/4/2; `thin4`), the submitting thread on a core of its own
   (`VICTORY_LANE_CORE=1`, after Belobug 11511b81, made to work where all cores are alike), the
   game's own core pinning ignored (`VICTORY_TITLE_AFFINITY=0`), windows written into card memory
   over Resizable BAR (`VICTORY_WINDOWS_BAR_MB=1024`, default 0) and more card memory for title
   buffer copies (`VICTORY_CARD_BUFFERS_MB=4096`, default 2048 on 16 GB). Results in
   `baseline\ab-hardware\`. A measured comment in the code says why this matters: with every
   processor busy, the threads a frame waits for stood "woken, not running yet" 4-11 ms of a frame
   on an 8-core processor; this one has six.

   The scripts were proofread against what the launcher does and checked with a PowerShell
   grammar (tree-sitter): they no longer set `$ErrorActionPreference = 'Stop'` (Windows
   PowerShell 5.1 would have ended the run at the layer's first log line), read the frame-rate
   lines as they are (one every 5 s, with colour codes), and pass rustc flags so that a folder
   with a space in its name works. They have still not been run.

   **Built for this PC's processor:** `.cargo/config.toml` builds Windows binaries with
   `-C target-cpu=native` (on the 7600X: Zen 4, AVX-512 included). The first build after this is a
   full one. A binary made so may not start on an older processor; set `RUSTFLAGS` (even to a
   space) to build for any x86-64 one. The shader translator's tests pass built for `znver4`.

   **Profile-guided build:** `scripts\pgo.ps1 -Exe <...>` builds the layer with counters, starts a
   session (play ~10 minutes, it runs slower), merges the counts and builds `target\pgo\victory.exe`
   from them; play it with `play-nvidia.ps1 -Build pgo`, compare with `ab-nvidia.ps1 -Pgo`. The
   counted build writes its counts every 30 s (`--cfg victory_pgo`), as the title may never exit
   cleanly.

   **The game's own core pinning (new, `VICTORY_TITLE_AFFINITY`):** the title's calls that ask for
   processors (`SetThreadAffinityMask`, `SetThreadIdealProcessor(Ex)`, `SetThreadGroupAffinity`,
   `SetProcessAffinityMask`) went to Windows as they are, with masks made for the console's eight
   cores. They are now logged, each different one once (`the title asks for processors: ...`), and
   `VICTORY_TITLE_AFFINITY=0` (F1 "GAME'S CORE PINNING: IGNORED", `ab-nvidia.ps1 -Hardware` run
   `noaffinity`) answers them as done without asking Windows. Whether the title pins at all is not
   known yet: the first log says.

   **Before the first session:** `scripts\preflight.ps1` checks memory speed against what the
   modules are made for (EXPO off shows here), the page file, Resizable BAR, GPU scheduling, the
   power plan, and what the build needs; it changes nothing.

   **Other launchers' settings, compared with ours:** `play-foxhound.ps1` already sets
   `VICTORY_HEAP_SYNC_AT_SUBMIT=1` (so it is no test run), and does not set `VICTORY_PLACED_ORDER`
   (the other launcher here does) nor `VICTORY_INPLACE` (no launcher does): both are test runs now
   (`placedorder`, `inplace1`, `inplace2`). `VICTORY_PROCESS_PRIORITY=high` is new (`-Hardware`
   run `highpriority`). A merge of DoubleGhosty/cool_fox whole was tried for a side branch: 245
   conflicts in 34 files, 32 of them in the wave lowering both sides rewrote; not done.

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
