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
VICTORY_TEXSPK_PASS_MS=8 VICTORY_PASSES_HOT=1   # from pre.5's own script
VICTORY_TEXTURE_STAGE_MS=48                    # more texture bytes per frame
VICTORY_RIPE_BLOCKS=1                          # not 0: 0 gives rainbow textures under Wine
VICTORY_WINDOW_KB=256 VICTORY_WINDOW_TAILS=1   # finer memory windows: ~3 GB less host memory
```
plus the Wine prerequisites in [WINE.md](WINE.md) (Microsoft's `d3dcompiler_47`, `VICTORY_PIPELINE_WAIT_MS=0`,
logging to a file) and the two patches in this fork (single-latch DXIL, no address folding in placed views).

Result: **15–28 fps in the opening**, faces on side characters and guards, ~19 GB of real memory
footprint (Pss, not RSS — see below), and no swap after the first minutes.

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

## Still unexplained

**Story characters have no head skin.** Lucia and the other main characters render eyes, teeth,
hair and (sometimes) a nose, but not the skin of the head and neck; side characters and guards are
fine. This is **not** the `0x1c8` method, not the mips, not VRAM, not the memory budget, not the
texture queue and not the descriptor heap — each was ruled out by a run. It is also present in
0.2.0-pre.2, so it predates the `normal_placed` regression fixed in `aac8377`.

What the render-target capture did show (`VICTORY_CAPTURE` + `VICTORY_DUMP_TARGETS`: the head's
depth, normals and character mask are correct in the G-buffer, while the base-colour target holds a
dark value): the geometry and the skinning are fine, so the skin's pixels are either shaded wrongly
or not drawn at all. The frame's op list shows no unexpected dropped draws. The captures are the
place to continue from.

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
