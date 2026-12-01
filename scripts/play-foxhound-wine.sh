#!/bin/bash
# Run foxhound on Linux through Wine/Proton (vkd3d-proton).
#
#   ./scripts/play-foxhound-wine.sh /path/to/your/dump            run the game
#   ./scripts/play-foxhound-wine.sh --prepare /path/to/dump      translate shaders + warm pipelines only
#
# The folder may be the one holding game_scarlett_master.exe, or the one above it.
# Needs: umu-run (umu-launcher), Proton, and a build of victory.exe for
# x86_64-pc-windows-msvc. See WINE.md for why each switch is here.
set -u

PREPARE=0
GAME=""
for a in "$@"; do
    case "$a" in
        --prepare) PREPARE=1 ;;
        -h|--help) sed -n '2,9p' "$0"; exit 0 ;;
        *) GAME="$a" ;;
    esac
done
[ -n "$GAME" ] || { echo "usage: $0 [--prepare] <folder with game_scarlett_master.exe>"; exit 2; }

REPO="$(cd "$(dirname "$0")/.." && pwd)"
BUILD="${VICTORY_BUILD:-release}"
BIN="$REPO/target/x86_64-pc-windows-msvc/$BUILD"
PROTON="${PROTONPATH:-$HOME/.local/share/Steam/steamapps/common/Proton - Experimental}"
PREFIX="${WINEPREFIX:-$HOME/.local/share/foxhound-wine/prefix}"
CACHE="$HOME/.local/share/foxhound-wine"
LOG="$CACHE/logs/foxhound-$(date +%Y%m%d-%H%M%S).log"

[ -x "$BIN/victory.exe" ] || { echo "no $BIN/victory.exe — build it first:"; echo "  cargo xwin build --target x86_64-pc-windows-msvc --profile $BUILD -p victory"; exit 1; }
[ -d "$PROTON" ] || { echo "no Proton at: $PROTON (set PROTONPATH)"; exit 1; }
command -v umu-run >/dev/null || { echo "umu-run not found (install umu-launcher)"; exit 1; }

# The folder above the .exe is found too.
while [ -d "$GAME" ] && [ ! -f "$GAME/game_scarlett_master.exe" ] && [ "$GAME" != "/" ]; do
    if ls "$GAME"/*.exe >/dev/null 2>&1; then break; fi
    GAME="$(dirname "$GAME")"
done
EXE="$(ls "$GAME"/game*.exe "$GAME"/*.exe 2>/dev/null | head -1)"
[ -n "$EXE" ] || { echo "no .exe in $GAME"; exit 2; }
GAME_DIR="$(dirname "$EXE")"
# Wine sees the same folder as a Z: path.
GAME_WIN="Z:$(printf '%s' "$GAME_DIR" | tr '/' '\\')"

mkdir -p "$CACHE/logs" "$CACHE/nv-cache" "$CACHE/vkd3d-cache"

# --- switches tested on an RTX 4070 SUPER (upstream play-foxhound.ps1) ---------
export VICTORY_HOST_WAVE=32
export VICTORY_THIN=1 VICTORY_JOIN_PARTS=8 VICTORY_RELAY=2 VICTORY_RELAY_COPY=1 VICTORY_WIDE_BACK=1
export VICTORY_CARD_REHASH_RUNS=1 VICTORY_JOIN_COPIES=1 VICTORY_CARD_STEPS=2 VICTORY_CARD_AWAKE=1
export VICTORY_CARD_BUFFERS_MIN_KB=64 VICTORY_INDIRECT_WINDOW=1 VICTORY_INDIRECT_BATCH=2
export VICTORY_UPLOAD_AHEAD=1 VICTORY_SHOW_AFTER=1 VICTORY_MAP_THREADS=1
export VICTORY_WC_NO_BACK=1 VICTORY_WC_NO_BACK_MIN_KB=1024
export VICTORY_SOFT_VIEWS=copies
# RIPE_BLOCKS=1: with 0 (the Windows script's old value) textures came out in rainbow colours under Wine
# TEXTURE_CATCHUP=1 (the Windows script has 0): a backlog gets three times the bytes and time until it
# drains; on Wine with no_upload_hvv it took the open map from blocky, half-loaded surfaces to 29 fps with faces.
export VICTORY_TEXTURE_POOL=1 VICTORY_RIPE_BLOCKS="${VICTORY_RIPE_BLOCKS:-1}" VICTORY_TEXTURE_NO_WAIT=1 VICTORY_TEXTURE_CATCHUP=1
# STAGE_MS=48 (Windows script: 16): the texture pass may take up to 48 ms a frame, 60 MB instead of ~34
# (2026-11-28). LEVELS_ON_DEMAND=1 turns off held levels and has no tiles to give on vkd3d: 2.8 fps.
export VICTORY_TEXTURE_STAGE_MS="${VICTORY_TEXTURE_STAGE_MS:-48}" VICTORY_LEVELS_ON_DEMAND=0
# ROOM_REAL=0 (v0.8 turns it on): no room for textures while the card's memory in use is within
# 256 MB of its budget. Under vkd3d-proton the budget the system gives falls from 15.6 GB to about
# 12.0 GB once the world loads, and in use stands at 11.4-11.7 GB from then on, so every texture
# waited: "the card has no room for more" all run, textures loading visibly slower than on
# 0.2.0-pre.5, which stood at the same 11.7 of 11.9 GB and drew (2026-11-29, runs 153607/154027).
export VICTORY_ROOM_REAL="${VICTORY_ROOM_REAL:-0}"
export VICTORY_PRELUDE_UPLOADS=1 VICTORY_SHOW_NEW_LATER=1 VICTORY_POOL_SMALL=0 VICTORY_TABLED_REREAD=1
export VICTORY_QUEUE_HOST_TEXTURES=0
export VICTORY_HEAP_SYNC_FIRST=1 VICTORY_SYNC_IN_PLACE=1 VICTORY_SPANS_QUICK=1 VICTORY_SYNC_FINE=1
export VICTORY_HEAP_SYNC_AT_SUBMIT=1 VICTORY_HELPER_PRIORITY=1
# From play-foxhound.ps1 of 0.2.0-pre.5: a frame's texture passes within 8 ms together, helpers
# woken at each submission's start (PR #13)
export VICTORY_TEXSPK_PASS_MS=8 VICTORY_PASSES_HOT=1
# NOT under Wine: VICTORY_FAULT_UNLOCKED=1 (the Windows script sets it). Write faults on guarded
# title memory without the guards' lock crashed the world's loading under Proton (2026-11-28,
# several threads faulting on one descriptor block at once, unhandled 0xc0000005 in copy_simple).
# With a retry for that crash it ran, but lost write notices: 2.4x more "changed after its upload
# with nothing to tell" warnings and black wall textures (run 1512). v0.8 rewrote that path (it waits
# for OPEN_DONE instead of asking Windows) and the retry was dropped with it; not yet run on Wine.
# New in v0.8's script, not yet run on Wine, so off here unless asked for: stores into guarded memory
# done beside the guard, and blocks written again and again left open for 50 ms (upstream measured
# waits for the guards 8.7 -> 2.5 ms a frame). This is the work our ~70 ms frame preparation was
# spent on, so it is the first thing to try: VICTORY_STORE_BESIDE=1 VICTORY_GUARD_HOT=50.
export VICTORY_STORE_BESIDE="${VICTORY_STORE_BESIDE:-0}"
# Memory windows of 256 KB with tails (default 4 MB): about 3 GB less of the PC's memory in the
# opening, at 29-31 fps (FINDINGS.md). A run with 256 KB and no tails went from 15 to 7 fps
# (2026-11-28), so keep the two together.
export VICTORY_WINDOW_KB="${VICTORY_WINDOW_KB:-256}" VICTORY_WINDOW_TAILS="${VICTORY_WINDOW_TAILS:-1}"
# Light without the title's ray tracing: an estimate of indirect light and reflections.
export VICTORY_AMBIENT=0.8 VICTORY_AMBIENT_AIR=1.5 VICTORY_AMBIENT_SPECULAR=1
export VICTORY_EARLY_DEPTH=1
export VICTORY_LEAVE_OUT=02384a60fda6f2d0,731a39171b568298
export VICTORY_PIPELINE_BOOK=1
export VICTORY_NATIVE_1440P=1
# Linux: a draw whose pipeline never arrives must be dropped, not waited for (WINE.md).
# Rechecked on v0.8.1: pipeline/make.rs waits as in 0.2.0-pre.5 (500 ms a frame by default; only
# the library's saves in a burst changed), so this stays. single_latches may have removed the
# pipelines that never finished; VICTORY_PIPELINE_WAIT_MS=5 tells whether a small wait now costs
# nothing (watch "waiting for pipelines" in the frame line).
export VICTORY_PIPELINE_WAIT_MS="${VICTORY_PIPELINE_WAIT_MS:-0}"
# Frame rate: the title's own limit is 30. The switch is the layer's VICTORY_FRAME_INTERVAL_MS (the
# Windows launcher's "Frame rate" list sets the same one: 25 for 40, 16.667 for 60): our frame clock
# ticks at it and the title's three reads of its 30 are patched to the matching rate, so its frame
# time, limiter and simulation step follow (the log says "frame rate: our clock ... 3 of 3 reads").
# Upstream's Recommended settings (aba2e9c) pick 60 only with 30 GB of RAM and 12 threads or more:
# gameplay 30.0 -> 38.8 fps median on an RTX 4070 SUPER, and the two stops at 60 (issue #9, "Failed
# to allocate upload buffer" where the world first loads) were PCs short of memory for programs.
# The same rule here, by what Linux counts (MemTotal; 32 GB installed commonly shows as 29-31).
# Not yet measured on Wine. VICTORY_FRAME_INTERVAL_MS=16.667 asks for 60 whatever the rule says,
# VICTORY_FRAME_INTERVAL_MS= (empty) keeps the title's 30.
if [ -z "${VICTORY_FRAME_INTERVAL_MS+x}" ]; then
    ram_gb=$(awk '/^MemTotal:/ { print int($2 / 1048576) }' /proc/meminfo 2>/dev/null)
    if [ "${ram_gb:-0}" -ge 30 ] && [ "$(nproc 2>/dev/null || echo 1)" -ge 12 ]; then
        VICTORY_FRAME_INTERVAL_MS=16.667
    fi
fi
if [ -n "${VICTORY_FRAME_INTERVAL_MS:-}" ]; then export VICTORY_FRAME_INTERVAL_MS; else unset VICTORY_FRAME_INTERVAL_MS; fi

# --- Wine / vkd3d-proton ------------------------------------------------------
export WINEDLLOVERRIDES="d3d12,d3d12core,dxgi=n;d3dcompiler_47=n,b"
# no_upload_hvv: upload heaps in the PC's memory, not the card's (vkd3d-proton puts them in
# DEVICE_LOCAL | HOST_COHERENT where resizable BAR allows). The layer stages and uploads a lot;
# on a 16 GB RTX 5080 Laptop the card filled up, 40,084 allocations fell back to system memory,
# the card stalled on PCIe (2-3 fps spikes) and characters' skin textures never reached it
# (heads without faces). With it: no fallbacks, 13.2 GB in use after long play, faces drawn.
export VKD3D_CONFIG="${VKD3D_CONFIG-descriptor_heap,no_upload_hvv}"
export VKD3D_DISABLE_EXTENSIONS="${VKD3D_DISABLE_EXTENSIONS-VK_NV_raw_access_chains}"
export VKD3D_SHADER_CACHE_PATH="$CACHE/vkd3d-cache"
# NVIDIA's own disk cache is the one that matters; its default limit would evict.
export __GL_SHADER_DISK_CACHE=1 __GL_SHADER_DISK_CACHE_PATH="$CACHE/nv-cache"
export __GL_SHADER_DISK_CACHE_SIZE=21474836480 __GL_SHADER_DISK_CACHE_SKIP_CLEANUP=1
export PROTONPATH="$PROTON" GAMEID=umu-default WINEPREFIX="$PREFIX" UMU_RUNTIME_UPDATE=0
export VICTORY_LOG="${VICTORY_LOG:-info}"
export VICTORY_LOG_FILE="$LOG"

# Microsoft's d3dcompiler_47 (Wine's builtin cannot compile the layer's helpers).
# Wine's is ~370 kB; Microsoft's is ~4.4 MB, so size tells them apart.
dll_ok() { [ -f "$BIN/d3dcompiler_47.dll" ] && [ "$(stat -c%s "$BIN/d3dcompiler_47.dll")" -gt 1000000 ]; }
if ! dll_ok; then
    for c in "${D3DCOMPILER47:-}" \
             "$HOME/.local/share/lutris/runtime/d3d_extras/v2/x64/d3dcompiler_47.dll"; do
        if [ -n "$c" ] && [ -f "$c" ]; then cp "$c" "$BIN/d3dcompiler_47.dll" && break; fi
    done
    if ! dll_ok; then
        found=$(find "$HOME/.local/share/Steam" -name d3dcompiler_47.dll -size +1000k 2>/dev/null | head -1)
        [ -n "$found" ] && cp "$found" "$BIN/d3dcompiler_47.dll"
    fi
fi
dll_ok || {
    echo "WARNING: no Microsoft d3dcompiler_47.dll found — the picture will be black."
    echo "         Set D3DCOMPILER47=/path/to/d3dcompiler_47.dll (see WINE.md)."
}

cd "$BIN" || exit 1
if [ "$PREPARE" = 1 ]; then
    echo "translating shaders → $LOG"
    umu-run ./victory.exe shaders "$GAME_WIN" >>"$LOG" 2>&1 || { echo "shaders failed, see $LOG"; exit 1; }
    echo "warming pipelines → $LOG (can take a long time; re-run to resume)"
    umu-run ./victory.exe warm >>"$LOG" 2>&1
    exit $?
fi

echo "log: $LOG"
exec umu-run ./victory.exe run "$GAME_WIN\\$(basename "$EXE")" --console "${CONSOLE:-series-x}" --execute >"$LOG" 2>&1
