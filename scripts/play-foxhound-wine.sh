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
# With a retry for that crash it runs, but loses write notices: 2.4x more "changed after its upload
# with nothing to tell" warnings and black wall textures (run 1512).
# Light without the title's ray tracing: an estimate of indirect light and reflections.
# SPECULAR=0.3 (upstream script: 1): with 1 the estimate makes every face look wet; 0.3 is
# right. 0 is worse: it falls back to the title's own sky light, far brighter and blue.
export VICTORY_AMBIENT=0.8 VICTORY_AMBIENT_AIR=1.5 VICTORY_AMBIENT_SPECULAR=0.3
export VICTORY_EARLY_DEPTH=1
export VICTORY_LEAVE_OUT=02384a60fda6f2d0,731a39171b568298
export VICTORY_PIPELINE_BOOK=1
export VICTORY_NATIVE_1440P=1
# Linux: a draw whose pipeline never arrives must be dropped, not waited for (WINE.md).
export VICTORY_PIPELINE_WAIT_MS="${VICTORY_PIPELINE_WAIT_MS:-0}"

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
