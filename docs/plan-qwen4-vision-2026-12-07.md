# Plan: Qwen4-35B-A3B native vision on Windows ARM64 (PR stack #6422 + #6544 + #6590)

Written 2026-12-07, after the port-138 merge (PR #3). Resumable: this file is the
source of truth; the task board at the bottom tracks phase state.

## Goal

Serve **Qwen4-35B-A3B with its native vision tower** (images; video deferred) on
this box's Windows-ARM64 CUDA build, replacing the spliced-tower vision serving
(`models/Qwen3.8-Flash-Next-FP4-Local-vision`, bf16 tower grafted by
`scripts/splice-vision-tower.py`). The engine port = upstream's open PR stack
that adds qwen4_moe + vision to the Flash Next **CUDA** path, brought onto our
win-arm64 line **branch-from-their-tree** (the aktor/FITQ precedent).

## Why now — verified upstream facts

- **v1.4.0 (released 2026-12-07, cut `f1b0da3d1a`, tag `v1.4.0`) does NOT give
  us qwen4-35b vision on CUDA.** The changelog entry the request came from is
  "Flash Next **on Metal**: shape-generic `--vision` admission, weight loading,
  and residency sizing for Qwen4-35B-A3B checkpoints (#6908)" — commit
  `74f3abdda` touches `native/metal.zig` + `native/flashnext_images.zig` (the
  Metal hosts). On CUDA at v1.4.0: `families/qwen4/native_host.zig` still
  refuses `--vision` ("needs a published dense image schema"), and the Flash
  Next CUDA shape guard refuses qwen4-35b shapes entirely (#6281 open, 32
  comments). A v1.4.0 re-port of the fork (fork delta: 86 files, 71 of them in
  upstream churn) would not deliver the feature — not the plan.
- **The CUDA capability exists as an open PR stack with GB10 receipts:**
  - #6422 — comptime second shape set for Flash Next CUDA (one `Shape` threaded
    through host files + the 3 shape-specialised kernels; second compile).
  - #6544 — MTP drafter for the qwen4_moe checkpoint on Flash Next CUDA
    (head `48c690b86`, 10 commits; receipt: 68.9 tok/s with drafter vs 31.1
    without, DGX Spark, replies identical 32/32).
  - #6590 — **vision + video** on the qwen4_moe shape (head `b566fbeb4`,
    fetched locally as `pr6590`, 19 commits / 203 files; stacked on #6544 which
    is stacked on #6422; refs #6281). Receipts in `docs/receipts/qwen4-35b-vision/`
    on the PR: encoder within reference tolerance (≤43% of it), 8/8 answers,
    text replies identical with `--vision` on/off, drafted/concurrent/cached
    runs bit-equal. Reference model: `Qwen/Qwen4-35B-A3B@c06f0c19` BF16.
  - Stack base: `1b6745f4b` (post-v1.3.10 main, 1217 commits before the v1.4.0
    cut). Build switch: `-Dflashnext-qwen4-moe` (`zig/build/options.zig`).
  - Both PRs open, dirty vs main, updated 2026-12-07 — actively moving. Pin
    `b566fbeb4`; re-evaluate before landing if the stack rebases.
- **Checkpoint (receipted):** `RadixArk/Qwen4-35B-A3B-NVFP4@7d83fac3` — 11
  shards ≈ 47.2 GB, `preprocessor_config.json` + `processor_config.json` +
  `tokenizer-compat/` present (vision tower + processor in the pack). Served by
  #6544 with `--parallel 4`, up to 2 drafted tokens/round.
  Alternative admitted by the stack (`43420fdbd`): the published
  Qwen4-35B-A3B-FP8 config — fallback if NVFP4 admission misbehaves.

## Current live state (2026-12-07)

| Row (gui/models.json) | Engine | Port | State |
|---|---|---|---|
| Nemotron-3.5-Bolt-24GB | zig-out-v127 | 8082 | down |
| Qwen3.8-Flash-Next-FP4-Local | zig-out-v127 | 8084 | down |
| Qwen3.8-Flash-Next-FP4-Local-**vision** (spliced tower) | zig-out-v127 | 8888 | down — **the serving this replaces** |
| Qwen4-35B-A3B-FITQ-4.00bpw (+DFlash2) | zig-out-v138-fitq | 8888 | down; rollback target, stays hot |
| llama-server Q4_K_M 6x131k | llama.cpp-qwen4 | 8888 | **up**, ~32 GiB framebuffer |

Engine submodule on `win-arm64/v138-fitq` (= aktor `0892d1ae` + 4 win commits);
superproject main = port-138 merged (PR #3) + 5 GUI commits, ahead 5 of origin.

## Fork-delta triage for this port

| Piece | Status at pr6590 base | Action |
|---|---|---|
| 2411e88aa tf-muse POSIX TP guard | still POSIX-only upstream (grep: no fix after v1.3.8) | cherry-pick |
| 45499cdbb qwen3-asr Io.Clock | `std.c.clock_gettime` still in tree | cherry-pick |
| 2db63bff8 zig-out-* gitignore | n/a | cherry-pick |
| 68c3465fe fitq MSVC-host fixes (11 files) | FITQ-trellis-specific | **drop** — not this path |
| port-138 qwen4 TFQ commits (bac4f57f4, d4c7499ce, 1cb9aa92d) | superseded by the stack's flashnext qwen4_moe path | **drop** |
| mia 0003 fp8 KV | stack has its own fp8 story ("fp8 only with qwen4_moe") | verify at serve, don't pre-apply |
| Win break classes (clang/MSVC split, `_MSC_VER` intrinsics, posix mmap/clock, DynLib, `.cu` sweep) | expected in never-touched files | fix per file per references/windows-arm64-cuda-build.md |

## Breakage analysis (risk → mitigation)

1. **MSVC/nvcc host build breaks** in files the two Windows builds never saw
   (the stack is 1217 commits of drift past v1.3.10). Expected class, not
   exception. Fix the failing TU, keep going; catalog new pitfalls.
2. **PLE table under WDDM.** The NVFP4 pack carries PLE ("FP8 g32 attention +
   PLE"). `TF_FLASHNEXT_PLE_HOLD` does NOT exist at this base — but neither
   does aktor's `cuMemHostRegister` PLE path: upstream flashnext reads its PLE
   tables through the page cache (proven here by the 176B load). Watch the
   load; if a failed host-registration poisons the context (FITQ symptom:
   load dies at the next `cuStreamSynchronize`), port the mapped-hold fallback
   from 68c3465fe (`cuda_ple_device.zig`/`cuda_load_ahead.zig`).
3. **Vision decode DLLs.** Images need turbojpeg/webp in the new prefix
   (build-jpeg/build-webp pattern from port-138; TENSORFOLD_LIBWEBP env if the
   name is still Windows-absent). PDF (`--vision-pdf`) worked on v127 — test
   after. **Video needs tfvideo.dll/FFmpeg — deferred**, images only.
4. **`--vision-image-tokens` limits** — the old host capped at 4096 and
   over-cap values aborted the whole load (BadImageLimits). Read the stack's
   own `checkLimits` before setting the flag; default `--vision` only.
5. **Unmerged-stack drift.** We carry the delta until upstream absorbs #6422/
   #6544/#6590. Pin `b566fbeb4`; when the stack merges, converge the branch
   (re-port the delta onto the release tag then).
6. **VRAM.** 47.2 GB weights + MTP head + bf16 vision tower + ~4 GiB vision
   workspace + KV — fits 96 GiB beside llama's 32; stop llama-server for clean
   benches (skill: attribute VRAM before concluding).
7. **First-request image shape.** Prove with a real image chat completion
   (JPEG bytes, not re-encoded), not just /health.

## Phases

1. **Branch + Windows fixes + build** — `win-arm64/pr6590-qwen4v` from
   `pr6590` in the submodule; cherry-picks; `scripts/build/build-qwen4v.bat`
   (mirror build-fitq.bat + `-Dflashnext-qwen4-moe=true`), prefix
   `zig-out-qwen4v`. Est. 1–3 h (new kernel second-compile + break classes).
2. **Download** (parallel with phase 1): `hf download RadixArk/Qwen4-35B-A3B-NVFP4
   --revision 7d83fac3` → `models/Qwen4-35B-A3B-NVFP4`, ~47 GB, verify shard
   count/size against the HF tree JSON.
3. **Host gates**: `info` names family + vision; serve on a scratch port
   (8085) with `--vision`; /health; text chat; real JPEG chat; unload drains
   the framebuffer. jpeg/webp/grammar DLLs into the prefix as needed.
4. **Serve + GUI**: `serve-qwen4v.bat`; new models.json row (exe pin
   `zig-out-qwen4v`, port 8888 shared/one-at-a-time with the rows it joins);
   `--plan` proof. FITQ row untouched.
5. **Bench + receipt**: decode with/without drafter, image TTFT,
   `docs/receipts/QWEN4-35B-A3B-VISION-PR6590-SERVE.md`.
6. **Land**: commit receipts/scripts/plan + gitlink, push engine branch to
   the fork remote BEFORE the superproject branch (gitlink rule), PR, keep
   branch while soak/A/B open. Vault log + memory line at session end.

## Verification gates (in order)

1. `zig build native install ... --prefix zig-out-qwen4v` exits 0;
   `tensorfold-native --version` runs.
2. `tensorfold info models/Qwen4-35B-A3B-NVFP4` → qwen4_moe family, vision
   tower listed, no refusal.
3. Serve + `/health` ok; boot log shows the qwen4_moe shape admission.
4. Text completion sane; then a real image chat (JPEG bytes) answers about the
   image content — the vision proof.
5. Unload → framebuffer back to baseline.
6. A/B bench receipt written.

## Rollback

The FITQ row (`zig-out-v138-fitq`) and the qwen3.8-vision row stay hot and
untouched; removing the new row + prefix restores today's state exactly.

## Open questions

- FP8 checkpoint (Qwen/Qwen4-35B-A3B-FP8) vs NVFP4 — start with the receipted
  RadixArk NVFP4; FP8 is the fallback, admitted by `43420fdbd`.
- Video (tfvideo.dll + FFmpeg winarm64 + published video processor config) —
  separate follow-up, not this port.
- Whether upstream rebases/merges the stack this week — re-pin if so.

## Task board

- [x] P0 upstream verification (v1.4.0 Metal-only; stack #6422/#6544/#6590; receipts)
- [x] P0 plan written
- [x] P1 branch + cherry-picks + build-qwen4v.bat green (zero new Windows breaks, 25 min)
- [x] P1 checkpoint downloaded + verified (43.66 GiB, 333 visual tensors)
- [x] P2 host gates (info/serve/text/image — vision proof 2026-12-07)
- [x] P3 serve script + GUI row + --plan proof (GUI restarted, row visible)
- [x] P4 bench receipt (docs/receipts/QWEN4-35B-A3B-VISION-PR6590-SERVE.md)
- [x] P5 land (commit, push engine first, PR)
- [x] P6 model swap: the spliced qwen3.8-vision model DELETED at the user's call
      (2026-12-07; `scripts/splice-vision-tower.py` can rebuild that route); FITQ row stays
- [ ] P7 follow-ups: grammar DLL into zig-out-qwen4v if tool calling is needed on this
      model; video follow-up
