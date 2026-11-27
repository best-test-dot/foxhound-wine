# Publishing this fork

Checklist before the repository goes public. GPL-3.0-or-later, like foxhound and
VIctory before it.

## Never commit

| | Why |
|---|---|
| Any file of the title (`.rpf`, `.exe`, `.dll` from the game, `data/`, `pack/`) | Not ours to distribute |
| Shaders or shader dumps derived from the title (`*.dxil`, `*.cdxil`, `*-ops.txt`, `prace/wine/dxil-dump/`) | Translations of the title's shaders are derived from its content |
| Microsoft's `d3dcompiler_47.dll` | Microsoft's licence; the launcher copies it from the user's own system |
| NVIDIA DLSS / Streamline files | NVIDIA's licence; upstream fetches them from NVIDIA |
| AMD FidelityFX files | AMD's licence |
| Logs, captures, crash dumps, screenshots from a run | They contain paths, memory contents and the title's output |
| A Wine prefix, `warm-done.txt`, `warm-bad.txt`, caches | Runtime state |

`.gitignore` and `cargo xtask policy` (run by `.githooks/`) already enforce most of this.
Run both before the first push.

## Must stay

- `LICENSE` (GPL-3.0) and the copyright notices of every upstream.
- Credit: [readmet3xt-lab/foxhound](https://github.com/readmet3xt-lab/foxhound),
  [Marvisak/VIctory](https://github.com/Marvisak/VIctory),
  [fxceless/victory-fork](https://github.com/fxceless/victory-fork) and the forks named
  in foxhound's README.
- A statement that the repository holds no game content and that the user supplies
  their own copy (already in `README.md` and `docs/asset-policy.md`).

## What this fork adds

See `WINE.md` for the details and the measurements. In short: making foxhound run under
Wine on Linux, where D3D12 goes through vkd3d-proton instead of the NVIDIA driver.

## Steps

```bash
cargo xtask policy            # the repo's own asset check
git status                    # nothing untracked that belongs to the lists above
git log --stat 9f8838b..HEAD  # what we changed against upstream
```

Then create the repository, push, and open with a README that states the base commit
(`9f8838b`) so users know what upstream version this tracks.

## Keeping it anonymous

The layer itself breaks no licence, but the repository should not be traceable to a
person. Before the first push:

| | |
|---|---|
| Commit identity | A neutral name and a non-existent address. GitHub shows such commits as unattributed: `git -c user.name=winefox -c user.email=winefox@users.noreply.github.com commit` |
| History | A single "Initial" commit made in a fresh repository (`git archive <tree> \| tar -x`, `git init`, one commit). Nothing from earlier local work travels with it. |
| Dates | `GIT_AUTHOR_DATE`/`GIT_COMMITTER_DATE` at a fixed UTC time, so commit timestamps do not reveal a timezone or a working rhythm |
| Files | No absolute paths (`$HOME` in scripts), no real names, no hostnames, no e-mail addresses |
| Hardware | No CPU model or other specific combination. "RTX 5080 Laptop, 32 GB" is enough. |
| Account | A separate account, no profile links, no personal e-mail, no other repositories that identify the owner |
| Push | `git push` over HTTPS from a network you do not mind being logged; GitHub records IP addresses |

Never add: game files, captured or translated shaders (`*.dxil`, `*.cdxil`), Microsoft's
`d3dcompiler_47.dll`, NVIDIA Streamline/DLSS files, AMD FidelityFX files, run logs and
screenshots.
