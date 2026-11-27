# Running foxhound on Linux (Wine / Proton / vkd3d-proton)

This is a set of changes that make [foxhound](https://github.com/readmet3xt-lab/foxhound)
run under Wine on Linux. Upstream targets Windows, where D3D12 goes straight to the
NVIDIA driver. On Linux the same D3D12 goes through **vkd3d-proton → Vulkan**, and four
things break. Each is listed with the symptom it caused, so you can tell whether it
still applies to your build.

Measured on: Ryzen 9 9955HX3D, 32 GB RAM, **RTX 5080 Laptop 16 GB**, NVIDIA 620.73.04,
CachyOS, Proton Experimental (11.0-20261123b), Series X profile, 1440p.

| | before these changes | after |
|---|---|---|
| picture | **black** | renders (sky, geometry, lighting, shadows) |
| frame rate (light scene) | 3.6 fps | **14–17 fps** |
| frame rate (heavy scene) | — | ~2 fps, VRAM-limited (see *Known limits*) |
| frames waiting for pipelines | 500 ms every frame | 0 |

## 1. Microsoft's `d3dcompiler_47.dll` instead of Wine's

**Symptom:** the screen is black. Ambient light, indirect draws and the on-card
compare silently fall back.

foxhound compiles a handful of its own HLSL helpers at runtime with `D3DCompile`.
Wine's builtin `d3dcompiler_47` (vkd3d-shader, ~370 kB) cannot compile `isnan` or
`InterlockedOr` on `RWByteAddressBuffer` and returns `E_FAIL`. The failures are logged
only as warnings, so the layer carries on with those features missing — and the world
comes out black.

**Fix:** put Microsoft's `d3dcompiler_47.dll` (x64, ~4.4 MB, file version
10.0.15063.674 or newer) next to `victory.exe`. The launcher copies it from your system
if it finds it; you can also copy it by hand. Useful sources on Linux:

- `~/.local/share/lutris/runtime/d3d_extras/v2/x64/d3dcompiler_47.dll`
- any Steam game folder with a `d3dcompiler_47.dll` of that size
  (`find ~/.local/share/Steam -name d3dcompiler_47.dll -size +500k`)

Keep `WINEDLLOVERRIDES="d3dcompiler_47=n,b"`: with the file beside the executable the
native one wins.

**This file is Microsoft's and is not redistributable — it is not in this repository.**

## 2. `VICTORY_PIPELINE_WAIT_MS=0`

**Symptom:** ~3 fps, and each frame the log says `500.0 ms waiting for pipelines`.

A handful of host pipelines never finish (see *Known limits*). Threads that translate
list calls wait for them until the per-frame budget runs out — every frame, forever.
The submitting thread then waits for those threads, and the title waits at `Present()`.

With the budget at 0 a draw whose pipeline is not ready is dropped instead of waited
for. The frame rate goes from 3.6 to 14–17 fps. Objects whose pipeline is still being
made are missing for a moment, which is what `victory warm` prevents (see below).

The launcher sets this by default.

## 3. Log to a file (`VICTORY_LOG_FILE`)

**Symptom:** the log is empty even with `VICTORY_LOG=debug`.

`victory.exe` is a GUI-subsystem binary, so under Wine it has no console and its
stderr goes nowhere. `VICTORY_LOG_FILE=<path>` (see `crates/victory-core/src/logging.rs`)
also writes every event there, appended.

## 4. Pre-translate shaders and warm the pipelines

The first run translates shaders while you play: for about a minute each the picture
runs at a few frames a second and objects (faces included) are missing. Do it up front:

```bash
./scripts/play-foxhound-wine.sh --prepare /path/to/your/dump
./scripts/play-foxhound-wine.sh /path/to/your/dump
```

Upstream's `scripts/play-foxhound.ps1` does the same with `victory shaders <dir>` and
`victory warm`.

Two caches matter, and both are per-switch: **translate and play with the same
environment**, or nothing is found and it all happens again during play.

- Shader translations: `%LOCALAPPDATA%\victory\cache`.
- Pipelines: NVIDIA's own disk cache. Its default limit is about 1 GB and the title
  needs tens of thousands of pipelines, so the driver evicts them as you warm. Point it
  somewhere big:

  ```bash
  export __GL_SHADER_DISK_CACHE=1
  export __GL_SHADER_DISK_CACHE_PATH="$HOME/.cache/nv-cache"
  export __GL_SHADER_DISK_CACHE_SIZE=21474836480      # 20 GB
  export __GL_SHADER_DISK_CACHE_SKIP_CLEANUP=1
  ```

  (The launcher does this. `VKD3D_SHADER_CACHE_PATH` is set as well, but it only holds
  the small SPIR-V layer.)

Warm survives interruption: it records progress in `warm-done.txt` and can be re-run.
Pipelines that hang are listed in `warm-bad.txt` after 180 s each.

## Known limits

**Pipelines that hang in dxil-spirv.** Some of our compute programs (culling and
skinning via `prop_nocull`) make the DXIL→SPIR-V front end inside vkd3d-proton recurse
until the thread's stack overflows, after which that thread waits forever — 7 of 8
pipeline workers can be lost this way. A larger stack does not help (the recursion is
unbounded).

What the affected programs have in common is a **high number of `waveActiveBallot`
calls** (34, 101, 315), where the ones that compile have 0–3. On a 32-lane NVIDIA card
the layer emulates the console's 64-lane waves, which needs many ballots; on Windows
the driver takes the DXIL directly, so upstream never meets this.

Consequences: **faces are missing** (their culling/skinning pipelines never arrive) and
new objects appear slowly (one worker left).

Workaround if you just want to play: pass the affected hashes in `VICTORY_LEAVE_OUT`,
so they are never attempted and the workers stay free. The picture is the same as
without them; only the stall goes away.

**VRAM.** The driver's budget is about 13 GB of the card's 16 GB (the rest belongs to
the display, the driver and other programs). Once the title fills it, NVIDIA pushes
part of it back to system RAM and reads it over PCIe, and frame time explodes. The
`series-s` console profile is the biggest lever; `VICTORY_VRAM_BUDGET_MB` leaves a
margin so textures wait instead of spilling.

**DLSS / frame generation** need NVIDIA Streamline, which is not available under Wine.
The launcher does not enable them; the title's own upscaler is used.

**Pipeline library** (`ID3D12PipelineLibrary`) does not work under vkd3d-proton, so
pipelines are not kept across runs — only the shader translations and the driver's own
cache are.

## Licence

GPL-3.0-or-later, like foxhound and VIctory before it. See `LICENSE`.
