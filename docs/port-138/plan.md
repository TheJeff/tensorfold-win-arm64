# plan.md — Engine submodule re-port: `win-arm64/v1.2.7` → upstream `v1.3.8` (Inkling 2 Mini native)

**Date:** 2026-12-03 · **Box:** RTX Spark N1X (GB10, sm_121, 96 GiB GPU partition / 30.48 GiB OS RAM)
**Superproject:** `C:\Projects\tensorfold-win-arm64` · **Engine submodule:** `tensorfold/` = `TheJeff/TensorFold` fork, branch `win-arm64/v1.2.7` @ `ffef98102` (= v1.2.7 + MiaAI 0001–0005 + fork scaffolding)
**Goal:** serve **Inkling 2 Mini natively** from the upstream v1.3.8 CUDA stack, keep Bolt + Qwen3.8 Flash-Next serving at parity, keep `zig-out-v127`/`-v126` hot for rollback.
**Predecessor doc:** the GPU-OOM diagnosis plan (P0 still unapplied) moved to **`docs/plan-oom-2026-11-27.md`** — it interacts with this port, see §4b.

All upstream facts below were verified on 2026-12-03 against `ashhart/TensorFold` (fetched into `C:\Projects\Tensorfold-n1x\qwen38-flash-next_N1X-128`, refs `v1.3.8` = `f4dd4e10b` and `upstream/release/1.3.8`).

---

## 1. Why now — what upstream v1.3.8 has that v1.2.7 doesn't

Delta: **5,764 commits, 7,413 files, +1.21 M / −39.5 k lines** (tags v1.2.8–v1.2.10, v1.3.0–v1.3.8 in between).

1. **Inkling 2 Mini served end-to-end on CUDA** — the reason for this port. Landed mostly in v1.3.8 (tagged 2026-12-02) after plan PR #4274 merged 2026-11-23:
   - family `inkling2_loop` registered in the engine (host slices, 48-visit loop, rank-64 gates, cross-pass messages);
   - text **and** vision (23-layer tower), logprobs/`top_logprobs` (#5210), multi-stream shared cache allocation (#5696), prompt-cache snapshots incl. kept images (#5731);
   - speculative: DSpark via the bundled `mtp.safetensors` drafter, opt-in `--drafter` (#5346), and DFlash2 drafting exact vs plain decode (#5762);
   - GB10-tuned receipts in the changelog: prompts ~**2.2×** on a DGX Spark (#5841), CUDA-graph decode +5–10 % on GB10, +13 % and +16 % prompt gains, +2.5 % row-dot staging — all token-identical;
   - **no grammar/structured output on CUDA Inkling yet** (400-refusal of `tool_choice`, #6132 unreleased); Inkling **EXL3 is Metal-only** (#5610) — irrelevant to us, we run the native-quant path;
   - model side needs **no re-quant**: original `thinkingmachines/Inkling-2-Mini` checkpoint (19.5 GB safetensors + 0.64 GB `mtp.safetensors`, Apache-2.0), NVFP4 experts L0–19 / MXFP8 L20–23 decoded in registers, sm_12x-first design (per `docs/design/inkling-2-mini.md`).
2. **Nemotron 3.5 Bolt is now a native upstream CUDA family** — `families/nemotron/bolt.zig`, `config_bolt.zig` (shape-checked for exactly **74B-A9B**: hidden 4096, vocab 131072, mamba 128×64, latent 1024, shared 5376, top-k 9), GB10-tuned (#2847 shared-expert side stream, #1354 router top-k, #1628 squared-ReLU NaN semantics, #2003 `TF_LOAD_PREFETCH`). Our fork's bolt.dll recipe layer is superseded (§3.1).
3. **Part of our own fork got upstreamed**: ModelOpt NVFP4/MXFP8 vision-tower dequant at load (upstream `174cfff34`, 2026-11-16, adds `zig/src/vision/qwen_cuda_dequant.zig`); `--kv-cache fp8` exists upstream since Oct for the Qwen3.5 CUDA path (#886, `6c44787a7`) — but **not for Flash-Next** (§3.4).
4. **Flash-Next-relevant fixes**: #1116/#1216 — a refused allocation no longer kills queued-write destinations, CUDA graphs the driver refuses to instantiate (error 800) fall back to eager, and `/health` returns 503 on a sticky CUDA context fault. All in the neighborhood of our OOM findings.
5. **History trap (verified):** upstream **rewrote `main`** around 2026-12-02 — fresh 274-commit root, **no merge-base** with our lineage. The old lineage survives on tags and `upstream/release/*` branches; our v1.2.7 base (`93a2e93e`) **is an ancestor of v1.3.8**. → **Track the `v1.3.8` tag / `release/1.3.8`; never merge `upstream/main` into the fork.**

---

## 2. Current live state — the things this port must not break

| piece | state today |
|---|---|
| Engine binary | `tensorfold\zig-out-v127\native\bin\tensorfold-native.exe` (staged install; `zig-out-v126` kept hot) |
| Bolt | `serve-bolt.bat` → `:8082`, model `models\Nemotron-3.5-Bolt-74B-A9B-24GB`, draft `models\Nemotron-3.5-Bolt-LiLiCorr`, env `BOLT_KV=bf16 BOLT_KV_PIN=0 BOLT_SSM_LAZY=1 BOLT_DRAFT_Q8=1 BOLT_NV4_FP4=1`, `PARALLEL=4 CONTEXT=131072 PROMPT_CACHE_GIB=4` |
| Qwen3.8 Flash-Next | `serve-qwen38.bat` → `:8083`; GUI-served vision profile on `:8888` from `gui/models.json` (`exe` → zig-out-v127 path; `extra_args`: `--vision --vision-pdf --vision-max-images 8 --vision-image-tokens 4096`) |
| GUI | `gui\zig-out\bin\tensorfold-gui.exe`, built from `gui/build.zig` — **no imports from the engine tree** (verified), couples only via `models.json` exe path + `/health` + `/stats` |
| Submodules | `tensorfold` (TheJeff/TensorFold fork), `xgrammar` **v0.2.8**, `bolt-recipe` (MiaAI-Lab/Nemotron-3.5-Bolt-TensorFold-DGX-Spark, PR #7) |
| Toolchain | `tools\zig-aarch64-windows-0.17.0\zig.exe`, CUDA 13.4, MSVC 2022 BuildTools `vcvarsall.bat arm64`; build receipt in `README.md` (`zig build native install -Dsm=121 -Dstrip=true -Dnvcc=... --prefix zig-out-v127`) |
| Port scripts | `scripts/port-127/` (ab-127 rounds 1–3, bolt-check-127, gates-build), `scripts/build/` (build-bolt-127, build-grammar, build-jpeg, build-webp, host-gates-127) |
| Ports in use | 8080 (WSL flashnext), 8081 (ornith EXL3), 8082 (Bolt), 8083 (qwen38), 8084 (Hy4), 8086 (llama.cpp Inkling) — **Inkling native target: 8087** |

---

## 3. Fork-delta triage — what survives, what's superseded, what must be re-ported

The fork is **56 files, +3,026/−87** over stock v1.2.7. Per-piece disposition (all "upstream status" columns verified by numstat/diff against v1.3.8):

| # | fork piece | files (fork churn) | upstream v1.3.8 status | action |
|---|---|---|---|---|
| 3.1 | v1.2.6→v1.2.7 re-port incl. **Bolt via bolt.dll** (`bolt_api.zig` +140, `bolt_native.zig` +580, `zig/build/bolt.zig`, `cli/hub.zig`, `cuda_families.zig`, `server/main.zig`, `build/cuda.zig` hunks) | ~1,500 lines | **Superseded**: upstream serves Bolt 74B-A9B natively (`families/nemotron/bolt*`, GB10-tuned); our files absent upstream | **DROP** the fork Bolt layer; verify upstream Bolt on our checkpoint (Phase C); retire `bolt-recipe` submodule + `BOLT_*` envs + `build-bolt*.bat` after soak |
| 3.2 | mia 0001 — ModelOpt NVFP4/MXFP4 vision-tower dequant (`qwen_cuda_dequant.zig` +143, weights hunks) | ~230 | **Superseded**: upstream `174cfff34` (2026-11-16) adds the same file (142 lines) + `qwen_cuda_weights_quant_test.zig` | **DROP** |
| 3.3 | mia 0002 — image row budget 4096→16384 (`qwen_cuda_media.zig`) | ~30 | Upstream still caps at 4096 (`Limits` + `checkLimits`, v1.3.8 verified); our live profile uses exactly 4096 | **SKIP** initially (optional re-add if we ever want >4096; the cap is a kernel constraint) |
| 3.4 | mia 0003 — **Flash-Next `--kv-cache fp8`** (`cuda_kv.zig` +414 new, `flashnext_attn.cu` +180/−9, integration hunks in `cuda_batch/cuda_disk/cuda_lanes/…`) | ~700 | **Still fork-only**: upstream fp8 KV is the Qwen3.5 path; `kv8`/`e4m3` grep in `families/flashnext/*` = zero hits. `flashnext_attn.cu` **unchanged upstream** (kernel hunks apply clean); the .zig integration files churned upstream | **RE-PORT** — required by the OOM plan P0#1 (§4b) |
| 3.5 | mia 0004 — MXFP8 prompt rows on relaxed 128×128 tile (`qmmf.cu` +140, `cuda/qmmf.zig` +66) | ~200 | Upstream added exactly 140 lines to `qmmf.cu` (`9adc6e0c3`, ashhart, 2026-11-22, "opt-in half-column tiles for FP4/FP8/FP8G on **many-SM GPUs**") | **DIFF first** — if equivalent, drop; else re-port and bench (GB10 has 48 SMs, upstream's variant targets many-SM cards) |
| 3.6 | mia 0005 — video into Flash-Next CUDA lanes (`cuda_glue` +51, `cuda_media`, `cuda_images`, `cuda_launch`, FFmpeg 9.0.2 pin per `docs/NEXT-STEPS.md`) | ~120 | Video not used by any live profile (models.json has no video flag) | **DEFER** (Phase E optional) |
| 3.7 | `0001-grammar-dll-windows.patch` (`core/lanes/grammar.zig`, `platform/optional_libraries.zig`) | ~60 | **Neither file changed upstream** v1.2.7→v1.3.8 (numstat: absent) — patch re-applies clean. But upstream now has a `zig build grammar` step that installs `libtfgrammar` beside the native server **on every OS** | Prefer the **upstream step + `scripts/build/build-grammar.bat`**; keep the DLL patch as fallback; xgrammar v0.2.8 pin unchanged |
| 3.8 | `fork-v126.patch`, FORK.md, README receipts, `.gitignore` zig-out entries | — | — | v126 patch → archive; regenerate FORK.md/README receipts for v1.3.8 |

Net: **the re-port is smaller than v1.2.7's** — the Bolt recipe layer (~1,500 lines, the churniest part against `native/cuda.zig` 87/76, `server/main.zig` 86/15, `build/cuda.zig` 159/72) is dropped, not re-applied. The surviving patch surface is mia 0003 (+3.5/3.7, both small or clean).

---

## 4. Breakage analysis — what the bump could break in the existing stack

**(a) Flash-Next serving regression (daily driver, highest exposure).** Upstream churn on the files our Flash-Next path runs: `cuda_disk` 56/139, `cuda_lanes` 35/45, `cuda_batch` 32/24, `cuda_batch_kernels` 81/14, `cuda_mtp` 187/27, `cuda_mtp_draft` 107/47, `cuda_mtp_ops` 126/21, `cuda_tiles` +70, `cuda_prompt` 32/17, `cuda_lanes_load` 41/15, `tests/cuda/main.zig` 113/228. Five months of active upstream work lands on the family we serve. *Mitigation:* Phase-E A/B bench (`ab-138.ps1`, mirroring the ab-127 rounds) against the v127 receipts — greedy-reply comparison, tok/s, TTFT, `/stats` prompt-cache counters; vision smoke test (PDF round-trip, since `--vision-pdf` is in the live profile).

**(b) The unresolved OOM plan (`docs/plan-oom-2026-11-27.md`).**
- Its P0#1 (`--kv-cache fp8` in the GUI vision profile) **depends on mia 0003 being re-ported** — upstream Flash-Next does not have fp8 KV. Until Phase D lands, the new engine must run bf16 KV (or reduced ctx / 1 lane — the plan's §5 table).
- P0#2 env vars all still exist upstream (verified file counts): `TENSORFOLD_CUDA_MEMORY_LIMIT_GB` (16 files — wiring *expanded* vs v1.2.7), `TENSORFOLD_MEMORY_RESERVE_GIB` (20), `TENSORFOLD_NO_UPDATE_CHECK` (3). Re-verify plan-time vs runtime enforcement on the flashnext path.
- RC1 (static `cuMemGetInfo` 110.5/103.2 GiB on driver 13050) is **not fixed upstream** (no changelog hit) — the whole diagnosis carries over. v1.3.8's #1116/#1216 (queued-write keepalive, graph-eager fallback, 503-on-fault) improves the failure neighborhood but not admission.
- fp8-KV + disk-snapshot caveat (bf16 rows, `cuda_disk.zig:95` note) — **re-verify on v1.3.8**, `cuda_disk` churned 56/139.

**(c) `serve-bolt.bat` breaks by design.** The `BOLT_*` env vars, `bolt.dll` loading, and the `zig build … bolt -Dbolt-src=…` step all disappear with the fork Bolt layer. Upstream Bolt: different env surface, same checkpoint formats (MLX-affine / GGUF / NVFP4 grouped experts — our `Nemotron-3.5-Bolt-74B-A9B-24GB` dir should load; `config_bolt.zig` will reject-by-name if shapes mismatch). **Draft (`LiLiCorr`, Q8) support upstream is unverified** — first serve without draft, then test `--drafter`. *Mitigation:* new `serve-bolt-v138.bat` on a scratch port; parity vs the README receipt before swapping :8082.

**(d) GUI.** Build is independent (no engine imports — verified in `gui/build.zig`). Coupling points: (1) `models.json` `exe` — add a **new profile row** pointing at `zig-out-v138`; keep the v127 row intact for one-click rollback; (2) `/health` + `/stats` parsing — v1.3.8 changes are additive (richer prompt-cache block #2682, draft-KV fields #4538, `version`/`backend`/`device` #854, 503-on-fault) so `stats.zig`/`app.zig` field reads should survive; verify `memory.active` still emitted before the swap. The OOM plan's P1 (GUI honesty) is unaffected and even easier with the new fields.

**(e) Build graph.** `zig build native` survives upstream (`zig/build/cuda.zig:256`, "tensorfold-native with the CUDA engines into zig-out/native/bin"), but `build/cuda.zig` churned 159/72 and gained new objects (fatbins step, `modelopt-startup`, flashnext window/budget compile objects) — **the first stock build on win-arm64 is the biggest unknown of this port** (upstream CI is Linux/macOS; 5,764 commits of build drift). Verify `-Dsm=121 -Dstrip -Dnvcc` options still exist before building. Zig: `tools/zig-aarch64-windows-0.17.0` already satisfies v1.3.8's `minimum_zig_version = "0.17.0"` — no toolchain change. Multimedia pins (libjpeg-turbo 3.1.4.1, libwebp 1.6.0, FFmpeg 9.0.2 — recorded in engine source per NEXT-STEPS.md) may have moved upstream: re-run `scripts/build/build-jpeg.bat` / `build-webp.bat` receipts against v1.3.8's pins; `--vision-pdf` in the live profile depends on them.

**(f) Engine-swap mechanics (box rules).** Run only the staged `zig-out-v138` package — never the build-tree exe (`0xC0000139` rule). Never rebuild the GUI while it is the live process. Keep AC connected / `ES_SYSTEM_REQUIRED` during long model loads (the 0x19C Modern-Standby watchdog bugcheck). Don't grow the pagefile onto `D:`.

**(g) Co-residency / scheduling.** Inkling-2-Mini resident ≈ 20.2 GiB weights + KV (design-doc numbers: 32 KiB/token global → 4 GiB @ 128k, 32 GiB @ 1M; sliding rings ~160 MiB/stream) ≈ **~24–28 GiB at 131k ctx**. Qwen3.8 resident is 72.7 GiB — Inkling **replaces** the :8086 llama.cpp instance for benchmarking, and swaps with (not beside) heavy profiles at runtime. First bench config: `--parallel 2 --context 131072 --prompt-cache-gib 4`, `--drafter` off, then on.

**(h) Process traps.** Never merge `upstream/main` (re-rooted, no merge-base — §1.5). Pin the submodule to the `v1.3.8` tag SHA `f4dd4e10b`. If upstream tags a v1.3.9 before we finish, re-evaluate; the unreleased-main fixes (grammar 400-refusal #6132, prompt-gate norms #5929) are nice-to-have, not gates.

---

## 5. Port procedure

**Phase A — prep (½ h).** In the submodule: add remote `upstream` → `ashhart/TensorFold`, `git fetch upstream tag v1.3.8`, branch `win-arm64/v1.3.8` off tag `v1.3.8` (never off main), push to `TheJeff/TensorFold`. Superproject: branch `port-138`.

**Phase B — stock build (1–2 h).** `scripts\build\build-138.bat` mirroring the v127 receipt:
`vcvarsall.bat arm64` → `"%ZIG%" build native install -Dsm=121 -Dstrip=true -Dnvcc="%CUDA_PATH%\bin\nvcc.exe" --prefix zig-out-v138-stock`.
Expect build-graph fixes on win-arm64 (§4e). Gate: `zig build test-codec-diagnostics-host --summary all` (12/12 precedent on v127) + `host-gates-138.bat`. Receipts → `docs/receipts/`.

**Phase C — stock Bolt verify (1 h).** `serve-bolt-v138.bat` (no `BOLT_*` envs, no draft) on a scratch port; greedy parity prompts + tok/s vs the README Bolt receipt; then try `--drafter` with the LiLiCorr checkpoint. Decision point: if the 74B-A9B-24GB dir is refused, check checkpoint format expectations before re-downloading.

**Phase D — surviving patches (2–4 h).** Order: (1) grammar via upstream `zig build grammar` + `build-grammar.bat` (fallback: 0001 patch — applies clean); (2) **mia 0003 re-port**: re-add `families/flashnext/cuda_kv.zig` verbatim, apply `flashnext_attn.cu` hunks (file unchanged upstream — clean), re-apply the integration hunks by hand into the churned `.zig` files, port its tests (`cuda_flashnext_kv8_test.zig`, `tests/cuda/flashnext_kv8_tests.zig`); (3) mia 0004: `diff` fork `qmmf.cu`/`qmmf.zig` vs upstream's additions, drop if equivalent, else re-port + bench; (4) rebuild jpeg/webp if pins moved. Build → `zig-out-v138`.

**Phase E — Flash-Next parity (1–2 h).** `scripts\port-138\ab-138.ps1`: v127 vs v138 on the qwen38 vision profile — greedy replies identical, tok/s, TTFT, `/stats` prompt-cache (hits/evicted/refused), vision PDF smoke, and the OOM-plan §5 re-measure (fp8 KV per-token bytes: `/stats.prompt_cache.bytes ÷ at`). Acceptance: no reply drift; decode within ±5 % of v127 (upstream changelog claims net-positive); OOM counters not worse at the P0 config.

**Phase F — Inkling 2 Mini (2 h + download).** Download `thinkingmachines/Inkling-2-Mini` (19.5 GB + `mtp.safetensors` 0.64 GB) with `scratch/hy4/par_dl.sh`-style parallel curls (~50 MiB/s — single-stream is 1.1 MiB/s here) into `models\Inkling-2-Mini`. Serve on **:8087**: `--parallel 2 --context 131072 --prompt-cache-gib 4 --vision`, then `--drafter` on. Bench vs :8086 llama.cpp Q8_0 (31.5 tok/s solo reference): decode tok/s, TTFT at 4k/45k prompts, 8-stream aggregate, logprobs spot-check. Receipt → `docs/receipts/`, numbers → vault card.

**Phase G — swap + soak (½ day).** Add the `zig-out-v138` profile row to `gui/models.json` (keep v127 row); restart GUI; soak a day of real use; then retire: `bolt-recipe` submodule, `BOLT_*` scaffolding, `build-bolt*.bat`, `fork-v126.patch` → `docs/`. Update `FORK.md` (the v1.3.8 branch story: "stock + grammar + mia 0003 [+ 0004]"), README receipts, NEXT-STEPS pins; session log + vault card per convention.

---

## 6. Verification gates (in order)

1. **Stock build** compiles on win-arm64 (`zig-out-v138-stock`) — *the go/no-go for the whole plan.*
2. Upstream **Bolt** serves our 74B-A9B-24GB checkpoint; greedy replies match v127 Bolt within expectation (different kernels — compare quality + tok/s, not bytes).
3. **Flash-Next A/B**: no greedy-reply drift; perf within ±5 %; vision works (incl. `--vision-pdf`); fp8 KV functional and re-measured.
4. **Inkling 2 Mini** serves on :8087 with text+vision+logprobs; receipt written; decode competitive with llama.cpp Q8_0.
5. **Rollback**: flipping `models.json` back to the v127 row boots and serves — at every phase.

## 7. Effort and open questions

**Estimate:** 1–2 working days to Phase F; Phase G is a soak.

1. Does upstream Bolt take the LiLiCorr drafter (`--drafter`)? (Phase C)
2. Is fork mia 0004 identical to upstream's qmmf additions? (Phase D — one diff)
3. Does stock v1.3.8 build clean on win-arm64, or how many build-graph fixes? (Phase B — biggest unknown)
4. Do we want >4096 vision image tokens (mia 0002) or CUDA-Inkling grammar (upstream has none — affects agentic use on :8087)? Both deferred, both small follow-ups.
