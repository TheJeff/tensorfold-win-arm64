# port-144 — engine submodule → upstream TensorFold v1.4.4

**Date:** 2026-12-15 · **Box:** RTX Spark N1X (GB10, sm_121) · **Superproject branch:** `port-144`

## Why

The submodule tracks `win-arm64/pr6590-qwen4v` @ `2769ca3b8` = `1b6745f4b` (`v1.3.10-941`, main after the v1.3.10 tag `45aae07be`) + 22 fork commits.
Upstream `ashhart/TensorFold` is now at tag **v1.4.4** (`ede0ee294`, 2026-12-15), 4,447 commits past our
base, and `v1.4.4` *is* a descendant of our base (no re-root this time; tags are ancestors of `origin/main`).

What our 22 fork commits become on v1.4.4 (checked 2026-12-15):

| fork commits | upstream v1.4.4 | action |
|---|---|---|
| PR stack #6422 / #6544 / #6590 (qwen4_moe shape on Flash Next CUDA, MTP head, native vision + video) — 19 commits | merged (squash/rebased: `26c23208e`, `00e2adaf1`, `500035fa7`, `996c872bd`, `cb2418018`, `d070132a3`) | **drop**, verify content |
| `a360d7fed` tf-muse not installed on Windows, `53e11fcde` qwen3-asr Io.Clock | superseded by #6390 `756cabeed` (skips both on Windows) | **drop**, verify build |
| `2769ca3b8` `.gitignore` `zig-out-*/` | upstream ignores only `zig-out/` | **carry** |

Not covered upstream (stay on their pinned engines, untouched by this port):

- **Bolt** row → `zig-out-v127` (fork `bolt.dll` layer + `BOLT_*` envs; upstream native Bolt still unverified, port-138 T5).
- **Qwen3.8 Flash-Next FP4** row → `zig-out-v127`. A `-Dflashnext-qwen4-moe` build serves the qwen4_moe
  shape set *in place of* the 176B one (`zig/build/options.zig:69`), so it cannot serve this row.
- **Qwen4 FITQ** row → `zig-out-v138-fitq` (aktor-lab qwen4-fitq CUDA path, e.g. `cuda_fitq_pipe.zig`, is not upstream).

Moves to v1.4.4: the **Qwen4-35B-A3B-NVFP4 vision** row (live daily driver on :8888), `zig-out-qwen4v` → `zig-out-v144`.

## Tasks

| id | task | owner | gate |
|---|---|---|---|
| W1 | submodule branch `win-arm64/v1.4.4` off tag `v1.4.4`; carry the `.gitignore` line; verify fork content is upstream | codex worker | diff report — done |
| W2 | `scripts/build/build-144.bat` → `zig-out-v144` (`-Dflashnext-qwen4-moe=true -Doptimize=safe -Dsm=121`); fix win-arm64 build breaks as minimal submodule commits | codex worker | BUILD OK, `--version` = 1.4.4 — done |
| W3 | `tfgrammar.dll`, `turbojpeg.dll`, `libwebpdecoder.dll` (+`libsharpyuv.dll`) into `zig-out-v144/native/lib`; pins re-checked | codex worker | sha256 receipt — done |
| W4 | host gates `scripts/build/host-gates-144.bat` (adapted from `host-gates-138-qwen4moe.bat`) | codex worker | gates green — done (4/4 after review) |
| G1 | GUI: NVFP4 row `exe` + `TENSORFOLD_LIBWEBP` → `zig-out-v144`; `serve-qwen4v.bat` → v144; `--plan` check | orchestrator | plan argv correct — done |
| R1 | cross-family review of W1–W4 + G1 | reviewer | no blockers — done: fix-then-ship, 0 blockers; follow-ups applied |
| S1 | GPU swap: stop live :8888 (qwen4v), serve v144, text + image smoke | user OK'd 2026-12-15 | done — smoke 12/12, decode 79.1 / 31.7 tok/s (`docs/receipts/build-144.md`) |

## Rules for workers

- Never `git push`. Never merge `origin/main`. Branch the submodule off the **tag** `v1.4.4`.
- Do not start, stop or touch running `tensorfold-native.exe` / `tensorfold-gui.exe` processes; no GPU use.
- Never write into `zig-out-qwen4v`, `zig-out-v127`, `zig-out-v138*` (live / rollback installs) or `gui/`.
- Commit only on the submodule branch `win-arm64/v1.4.4`, locally. Do not commit in the superproject.
- Receipts → `docs/receipts/`, notes → `docs/port-144/`.
