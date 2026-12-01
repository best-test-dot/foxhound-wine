# What was tried on Linux, and what it cost

Everything below was measured on the machine in "The machine" below, with foxhound at
0.2.0-pre.5, Series X profile, the scene rendered at 1920×1080. Read this before changing
switches: several of the plausible-looking ones make things clearly worse, and two of them cost
us a whole day of chasing the wrong cause.

## The machine

| | |
|---|---|
| CPU | AMD Ryzen 9 9955HX3D, 16 cores / 32 threads, 128 MB L3 in two instances (one CCD has 3D V-Cache: 96 MB, the other 32 MB) |
| GPU | NVIDIA GeForce RTX 5080 Laptop, 16 GB VRAM, proprietary driver 620.73.04 |
| Integrated GPU | AMD Radeon 610M (drives the display; the title renders on the RTX through PRIME) |
| RAM | 32 GB, minus 2 GB reserved for the integrated GPU's frame buffer |
| Swap | zram only, 14 GB, no disk swap |
| OS | CachyOS, kernel 7.3.5 |
| Runtime | Proton Experimental (11.0-…) through `umu-run`, vkd3d-proton, `VKD3D_CONFIG=descriptor_heap` |

Two consequences worth knowing before comparing your numbers:

- **32 GB is tight.** The layer's real footprint (Pss) peaked around 19 GB, but `/proc`'s RSS read
  28–30 GB because the title's pages are mapped at several addresses. Once the machine swaps, the
  frame time goes from ~60 ms to 300–600 ms and the game appears to freeze. A larger machine will
  not show many of the stalls described here.
- **16 GB of VRAM is the other edge.** The driver's budget is about 13.5–15.5 GB depending on what
  else uses the card. Anything that pushes textures over it lands them in system memory, and the
  card then reads them across PCIe — see the `VRAM_BUDGET_MB` entry below.

Frame rates are the layer's own count, in the same corner of the prologue unless stated otherwise.

## The configuration that works

```bash
VKD3D_CONFIG=descriptor_heap,no_upload_hvv     # THE one that matters — see below
VICTORY_TEXSPK_PASS_MS=8 VICTORY_PASSES_HOT=1  # from pre.5's own script
VICTORY_TEXTURE_CATCHUP=1                      # the Windows script has 0; see below
VICTORY_TEXTURE_STAGE_MS=48                    # 60 MB of texture bytes a frame instead of ~34
VICTORY_RIPE_BLOCKS=1                          # not 0: 0 gives rainbow textures under Wine
VICTORY_WINDOW_KB=256 VICTORY_WINDOW_TAILS=1   # finer memory windows: ~3 GB less host memory
```
plus the Wine prerequisites in [WINE.md](WINE.md) (Microsoft's `d3dcompiler_47`, `VICTORY_PIPELINE_WAIT_MS=0`,
logging to a file) and the two patches in this fork (single-latch DXIL, no address folding in placed views).

Result: **29–31 fps in the opening and the story scenes, faces drawn, textures loading almost at
once, no stalls**, ~19 GB of real memory footprint (Pss, not RSS — see below).

### `no_upload_hvv` — the single biggest find

vkd3d-proton puts **upload heaps in the card's own memory** where resizable BAR allows it
(`DEVICE_LOCAL | HOST_COHERENT`), and **the layer does not see them in its accounting**. On a
16 GB card the consequences snowballed:

1. the layer thought it had room and kept admitting textures;
2. the card filled to 15.5 GB, and vkd3d fell back to system memory **40,084 times in one run**;
3. render targets and textures ended up in RAM, so the card **wrote 24 GB/s across PCIe** and sat
   at 100 % "busy" with 1 % memory throughput and 63 W — stalled, not computing: the **2–3 fps
   spikes**;
4. the characters' skin textures never reached the card, so **heads had no faces**.

With `no_upload_hvv` (upload heaps stay in RAM, where they belong — the CPU writes them): **no
fallbacks, 13.2 GB in use after long play, the card at 88 % and 112 W doing real work, faces
drawn, spikes gone.** If you take one thing from this document, take this one.

### `VICTORY_TEXTURE_CATCHUP=1`

The Windows script sets it to 0. With 0 a backlog gets the plain per-frame budget; with 1 it gets
**three times the bytes and the time until it drains**. On Wine it took the open map from blocky,
half-loaded surfaces to fully textured ones almost at once.

Do **not** set `VICTORY_TEXTURE_ROOM_PERCENT` or `VICTORY_VRAM_BUDGET_MB` once upload heaps are in
RAM — there is room, and capping textures only makes them wait (measured: 0 fallbacks and 11 GB in
use without either).



## Do not use these under Wine

| Switch | What it does here |
|---|---|
| **`VICTORY_VRAM_BUDGET_MB=13000`** | **The most expensive mistake of the day.** Under the cap, textures that do not fit are made in system memory (`VICTORY_TEXTURES_IN_PC`, on by default in pre.5) and the card reads them over PCIe. The card then sits at 100 % "busy" with 1 % memory throughput and 65 W — it is stalled on the bus, not computing. Result: **2–3 fps in cutscenes, and missing faces** (the face textures were among the ones pushed out). Without the cap the picture and the faces are fine. |
| **`VICTORY_LEVELS_ON_DEMAND=1`** | Turns off the `held_only` saving, so every texture uploads its **whole mip chain**. 2.8 fps, a queue of 19,000 textures, black walls. pre.5's own release notes confirm the mechanism: on-demand texture loading under 11 GB leaves textures blurry or missing on a full card. |
| **`VICTORY_HELD_LEVELS=0`** | Same as above by another route (it is what `held_only` keys on). Full mip chains, fps collapse, black textures. Both were tried independently and produced the same picture. |
| **`VICTORY_FAULT_UNLOCKED=1`** | Crashes the world's loading (`0xc0000005`, three threads faulting on one descriptor block, `descriptor::copy_simple`). With the retry added in `b0f07fa` it runs, but **loses write notices**: 2.4× more "changed after its upload with nothing to tell" warnings and black wall textures. Upstream sets it in its Windows launcher; under Proton it does not hold. |
| **`VICTORY_CARD_ROOM_FOR_TARGETS_SETTLE_MS=0`** | Keeps the ~1.4 GB render-target reserve forever. That room comes out of the textures, which then wait: **the faces disappear**. Zero-sum against textures on a 16 GB card. |
| **`VICTORY_CARD_BUFFERS_MB=1024`, `VICTORY_CARD_WINDOWS_MB=512`** | Frees card memory, but the copies then cross to the CPU side and cost 74–119 ms a frame (against ~20 ms). No net gain, and it did not bring the faces back either. |
| **`--console series-s`** | Measured 25.0 GB of RAM (not the 22.7 GB expected), swap, 4.7–10.7 fps, no faces, and a black scene start. Series S is barely tested upstream; keep to Series X. |
| **`VICTORY_1C8_PIPELINES=1`** | 11,041 pipelines built from method `0x1c8`, but the title bound only **6** of them, all `POSITION COLOR TEXCOORD` UI ones — and those turn the screen white. No 3D, skinned or mesh pipeline of that method ever bound. `0x1c8` is not the way to the missing heads. |
| **`VICTORY_FSPX_PIPELINES=1`** (`0x218`) | Partly decoded; a subset of the translated programs compute wrongly and the screen goes grey. Off by default. |
| **`VICTORY_BVH_BUILDER=1`** | Upstream's own README: about 3 fps and a broken picture. Not tried here. |

## Tried, measured, and simply not worth it

- **3D V-Cache pinning** (`taskset` on the 96 MB-L3 CCD, whole process, ABAB over 60 s windows):
  **60.0 vs 61.0 ms**, i.e. nothing. We are GPU- and bus-bound, not cache-bound.
  (`VICTORY_FAST_CORES` cannot do this itself: it classifies cores by `EfficiencyClass`, which is an
  Intel P/E notion; on a Ryzen both CCDs report the same class, so it finds nothing to prefer —
  on Windows as well.)
- **A larger descriptor heap.** The probe now finds 1,040,714 views instead of 1,000,000 (the title
  asks for 1,245,184), but the title never reads a slot past our cap — the "title slot past the host
  heap" warning never fires — so it changed nothing. Kept only because the cap was needlessly tight.
- **Texture stage budget** (`VICTORY_TEXTURE_STAGE_MB=512`): a real but small gain in how fast the
  queue drains; 256 MB a frame is rarely the limit.
- **`VICTORY_TEXTURE_STAGE_MS`** above ~48: the pass gets longer, the queue drains faster, and the
  cost is a few frames while the backlog lasts. 48 is the point where it stopped helping.

## Where the time actually goes (measured)

On this machine a frame in the opening splits roughly: **card ~65 ms, preparing the submission
30–45 ms**, and the two wait for each other. Inside "preparing", the write watch and the guards
dominate — 170–330 ms a frame summed over threads before the fix in `b0f07fa` brought it to
84–200 ms. That is the price of emulating the console's shared memory with page protection, and
under Wine each `VirtualProtect` and each fault is far more expensive than on Windows, with every
thread queueing on one lock.

**Read memory as Pss, not RSS.** This layer maps the title's physical pages at several virtual
addresses, and `/proc/<pid>/status`'s `RssShmem` counts each mapping. It read 15–16 GB where the
real shared footprint was **6.4 GB** (`smaps_rollup`'s `Pss_Shmem`), and 28–30 GB of RSS was
**19.3 GB** of Pss. `prace/sber-pamet.sh` in the working tree samples Pss, the zram figures and
`vmstat`; use something like it before believing a memory number.

## Heads without faces: three separate faults

Heads without faces took two days and turned out to be **three unrelated faults**, each of which
hides the others. If you see it, check all three.

### 1. The card was full, so skin textures never reached it

Upload heaps sat in VRAM (see `no_upload_hvv` above); with the card full, the skin's textures were
among the ones that never made it. Fixing the card brought back most faces.

### 2. Address folding put a buffer view off its host copy

`aac8377`: upstream's fix for shapes of placed views growing without end also moved a buffer view's
first element into its address. Under vkd3d-proton that address need not suit the host's view
("buffer view not on an element of its host copy"), and characters lost the skin of their heads **at
a distance** while keeping it close up. With the fold off (`VICTORY_PLACED_FOLD=1` turns it back on)
and the padding words still cleared, the shapes stay few (27,000 after 3 minutes, ~8 MB, slowing).

### 3. A one-shot compute is dropped while its pipeline is being translated — this is the cutscene one

The remaining heads — the detailed ones cutscenes use — drew nothing at all: no colour, not even
depth. The geometry is correct in the G-buffer's other targets, and the eyes, teeth and hair
rendered, because those are separate meshes.

The cause: `ped_standard_head_cs` `CS_ComputeBlendshapeMappings` runs **once**, when a character is
loaded, and fills a mapping buffer the head's vertex shader reads. Under Wine vkd3d-proton does not
persist pipelines, so at the first world frame about **eighty pipelines are used for the first time
at once**, and every draw or dispatch whose pipeline is still being translated is **dropped**
(`VICTORY_PIPELINE_WAIT_MS=0`). The mapping computation is one of them. The buffer stays filled with
NaN (bit pattern `0xFFFFFFFF`, "never written"), the head's vertices are NaN, and nothing is drawn.
It is never retried, so the head stays faceless for the rest of the run.

Measured in a capture: Lucia's mapping buffer held valid increasing numbers; the boat man's, of the
same size, was NaN in all 6,686 words.

**Fix** (`efe9ed4`): `VICTORY_WAIT_FOR=<hash>[,<hash>...]` (default `61e54e90adccaf6a`, that one
shader) waits for those programs' pipelines regardless of the frame's budget, up to 5 s, and logs
`a program the title runs once was waited for … ms= made=`. In the run that fixed it the wait was
**13 ms, once**, and the frame rate did not move (median 30 fps, minimum 17.8 against 3.5 with a
blunt `VICTORY_PIPELINE_WAIT_MS=500`).

Two cheaper-looking fixes that are not enough: raising `VICTORY_PIPELINE_WAIT_MS` to 500 (works,
but the half-second budget of the first world frame is spent on other pipelines first, so faces
come back only by luck of timing), and waiting on compute pipelines in general (that dispatch is
not reached in time).

### Skin looked wet

With `VICTORY_AMBIENT_SPECULAR=1` the skin's reflection estimate is too strong and every face looks
wet. **0.3** looks right. `=0` is worse: it falls back to the title's own sky light, which the code
notes is 10–30 against the estimate's 0.01–0.1, and blue.

### Not the cause

- **The `0x1c8` pipeline method**: 11,041 pipelines were built from it and the title bound **6**,
  all `POSITION COLOR TEXTURE` UI ones.
- **Occlusion culling / the HiZ pyramid**: leaving the pyramid builders out changed nothing.
- **Indirect batching** (`VICTORY_INDIRECT_BATCH`, `VICTORY_INDIRECT_WINDOW`): off changed nothing.
- **The BVH builder**: run with `VICTORY_BVH_BUILDER=1` the builder ran whole and the faces did not
  come back (and the run fell to 4 fps).
- **The facial-animation compute graph** and its blendshape translation pass: skipping the graph
  output translation removes the face of a character that *had* one, which proves the vertex offsets
  matter, but the graph itself computes correctly.

## The 3.7 GB the layer could not find

For a day the process held ~15.4 GB of the card's 16.3 GB while vkd3d counted only ~11.7 GB, and the
card's reported budget fell from 15.7 GB to 11.9 GB as the run went on. Pipelines, command allocators,
the texture pool, card buffer copies, the draws themselves, descriptor heaps and memory holes were each
ruled out by measurement.

**It was the shader translator.** A program that reads its own code through `s_getpc_b64` had its
constant table embedded into a per-thread (Private in SPIR-V) array, taken from the *lowest* byte read
to the end of the code. When the address went through a `phi`, the offset hid in the dynamic part, the
table was taken to start at 0, and **the whole 17–18 KB of code** went into that array. The driver
allocates Private memory for **every thread on the card** (~116,000) when the pipeline is made — 16 KB a
thread is 1.4 GB — and it is not `VkDeviceMemory`, so vkd3d never counts it, and it is never given back.

Two programs did it: `smh_gen_130:CS_InterpolateStrands` (hair) and
`scattering_transmittance_system:CS_ReconstructRaymarchClassifiedFull`. Measured in a warm process:
**1,586 and 1,670 MiB → 56 and 52 MiB** after the fix; all 2,725 early pipelines went from 1,910 MiB to
348 MiB. In the game the gap fell from 3.7 GB to ~1.5 GB and the card's budget rose to 14.2 GB; the
rest was immediately taken by textures, which is the point.

**If you see this again** (a budget that shrinks as the card fills, and `nvidia-smi` ahead of vkd3d):
look at what the translator puts into Private arrays, not at the resources. `victory-shader`'s
`code_table` example lists every program that reads its own code and where its table starts.

## Texture streaming

The layer's queue is not the bottleneck (only ~150 slots due, 8 frames old, 22–33 MB a frame used of the
48 ms / 60 MB allowed). The title fills a texture's memory **after** the upload, and the layer notices
only at its next look; the looks were at fixed frames (4, 12, 40, 120, 400), so a texture whose fill
landed just after a look waited up to 400 frames.

`VICTORY_RECHECK_FRAMES` with a denser schedule (12 looks: 2, 4, 8, 12, 16, 24, 32, 48, 64, 96, 120,
150) is now the default: measured over comparable runs, **2.3× fewer textures stayed late**, the worst
case fell from **563 frames to 213**, and the texture pass got *cheaper* (3.4 → 2.0 ms a frame).

## The write guards

`VICTORY_STORE_BESIDE=1 VICTORY_GUARD_HOT=50` does a store that faults where it faulted instead of
opening the block and continuing behind it. Measured on AC over two runs at matched draw counts, the
guards cost **1.5–2.5× less** (23 vs 61 ms a frame, 42 vs 71, 48 vs 110) for **+0.6 to +1.9 fps**, and
it did not add "changed after its upload" warnings or change the textures. Worth turning on; not the
default until it has run through several long sessions without a new fault.

**Careful when reading the log:** the guards are the `guards N X ms` field on the
`waits for the write trackers' locks` line. `ranges held N X ms` on the same line is a different
counter, and comparing that one makes the switch look useless.

## Still open

- **CPU-bound frames.** A frame is ~45–60 ms: 27–35 ms preparing in the layer (the copies of the title's
  memory are the largest single item, then the write watch) and 16–23 ms on the card. Both have to come
  down for a steady 30 fps.
- **Ray tracing.** The builder does run with enough free RAM (800–1,300 dispatches a frame), but the
  traced shaders ask for 2,000–3,000 title pages a frame that have no copy, and the layer made at most
  128 a frame and 2,048 a run: past that every page reads 0, the structures have holes, the rays wander
  and a frame takes 5 s. `VICTORY_MEMORY_FAULTS=<per frame>,<total>` lifts the cap; with `512,20000`
  the frame rate went from 0.2 to 6.6 fps. The builder's own CPU cost (~550 ms) is what limits it now.
  Memory plus builder costs ~4.6 GB of RAM more than a run without it.
- **An `Xid 32` at game start** (the card faults, the run dies with `device removed`, a retry works):
  18 of 123 starts since 28 Nov, none of 17 on 27 Nov, with the same driver throughout, and it happens
  on builds from before any of the recent work.
- **A new build's first cutscene can be black** while its pipelines are made (the vkd3d shader cache
  is per configuration); the second scene is fine and later runs are fine.

## A note on judging a build

- A **new build always holds the last picture** for a while at the first 3D scene
  (`VICTORY_FIRST_HOLD`) while its pipelines are made — up to 120 s, and on a slow machine a whole
  cutscene. That is not a freeze. `VICTORY_FIRST_HOLD=0` shows the scene instead (broken for the
  first seconds).
- **Screenshots cannot be taken from the desktop on Wayland** (`import` and `x11grab` return black,
  the Shell's screenshot API is refused). Use the layer's own `VICTORY_CAPTURE`, which writes every
  8th world frame.
- **Do not judge faces from a log line.** They come and go per character, distance and run; only
  the picture decides.
