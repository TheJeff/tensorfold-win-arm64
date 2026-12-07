# Patched upstream TensorFold 1.3.8 — Windows ARM64 build receipt (mia 0003 + 0004)

Checked 2026-12-03 on the reference box. Everything below is **measured on this machine**.

| | |
| --- | --- |
| Target | `win-arm64/v1.3.8` = tag `v1.3.8` (`fb00ac31e`) + T1's 2 build fixes (`fc0e5d182`, `9df667266`) + the 4 commits below |
| Build tree | `tensorfold/` submodule, `zig-out-v138` (new prefix; `zig-out-v138-stock`, `-v127` and `-v126` untouched) |
| Toolchain | Zig **0.17.0** aarch64-windows, CUDA **13.4** (V13.4.59), MSVC 2022 BuildTools `vcvarsall.bat arm64` |
| Scripts | `scripts\build\build-138-patched.bat` (new, same flags as `build-138.bat` with `--prefix zig-out-v138`), `scripts\build\build-grammar.bat`, `build-jpeg.bat`, `build-webp.bat` (their prefixes/`LIBDIR` edited to `zig-out-v138`; superproject only, not committed) |
| Logs | `docs\receipts\build-138-patched.log`, `docs\receipts\host-gates-138-patched.log`, `docs\receipts\build-jpeg-138.log`, `docs\receipts\build-webp-138.log` |

## Verdict in one line

**The surviving mia patches re-port onto v1.3.8 and the patched server builds and gates on win-arm64.** `--kv-cache fp8`
is admitted for Flash-Next again (mia 0003) and the MXFP8 prompt tile is back as an **opt-in that defaults to off**
(mia 0004). Stock `zig-out-v138-stock` is unchanged and still the reference.

## Commits (local only on `win-arm64/v1.3.8`; not pushed)

| sha | map step | one line |
| --- | --- | --- |
| `e2ccd0c76` | 1 | grammar via upstream `zig build grammar`; mia 0001 dropped (already upstream in a better form) |
| `2db63bff8` | 2 | `zig-out-*/` ignored, as the v1.2.7 fork scaffolding had |
| `474082582` | 3 | mia 0003: Flash-Next `--kv-cache fp8` re-ported (32 files, +1,370/−61) |
| `143befa0f` | 4 | mia 0004: relaxed MXFP8 prompt tile, default off (12 files, +384/−9) |

### Step 1 — grammar (`e2ccd0c76`)

`0001-grammar-dll-windows.patch` is **dropped**: v1.3.8's `zig/build/grammar.zig` already installs
`native/lib/tfgrammar.dll` for every OS (`:61-62`, `overlay()` `:130-135`), and
`core/lanes/grammar.zig:71-75` / `platform/optional_libraries.zig:42` already name the Windows DLL. The patch is neither
forward- nor backward-applicable (the text it wants *is* the upstream text).

No submodule source change: the install came from the upstream step. Superproject `scripts/build/build-grammar.bat` now
passes `--prefix zig-out-v138` (and lists that tree), `build-jpeg.bat`/`build-webp.bat` default `LIBDIR` to
`zig-out-v138\native\lib`. Ran `build-grammar.bat` → `zig-out-v138\native\lib\tfgrammar.dll`, 2,577,408 bytes, from the
`xgrammar` submodule at `9778737` (`git describe --tags --exact-match` = `v0.2.8`, which `grammar.zig:100` requires).
Pins for libjpeg-turbo (3.1.4.1) and libwebp (1.6.0) had not moved, so only the install target changed; both rebuilt into
the v138 tree (`turbojpeg.dll` 783,360 B, `libwebpdecoder.dll` 232,448 B + `libsharpyuv.dll` 129,536 B) and their own
version/export gates passed.

### Step 2 — `.gitignore` (`2db63bff8`)

One line, `zig-out-*/`, matching the v1.2.7 branch.

### Step 3 — mia 0003 (`474082582`)

**Applied verbatim** from `local-patches/mia-v1.2.7/0003-kv-cache-fp8.patch` (`git apply --include=`, each file checked
first): `cuda_kv.zig` (new, 414 lines, the format model + tests), `flashnext_attn.cu`'s 12 hunks (189 lines: the four
`*_kv8` kernels; the file is byte-identical to the fork's base, so no re-anchoring), `cuda_glue.zig` (the 4 `Fns`
fields, their loads, `allowDynamicShared`, `attnPrepKv8`/`attnChunksKv8`/`attnFusedKv8`), `cuda_launch.zig` (the
`kv_format`/`snap`/`lanes_load` exports the tests need, plus the three `Tri.*Kv8` wrappers), `cuda_media.zig`,
`cuda_snap.zig` (104 lines: `Snap.kv`/`head_kv`, `bytesKv`, `orderKv`, `layout.tail(n,kv)`, the `save`/`restore` format
checks), `cuda_seq_bytes.zig` (`seqBytesFor`), `cuda_seq_parts.zig`, `cuda_batch_state.zig` (`SeqState.kv`),
`cuda_batch_lanes.zig` (the lanes-ahead gate), `cuda_batch_marks.zig`, `cuda_mtp.zig` (`headFormat` re-export),
`cuda_mtp_ops.zig`, `cuda_lanes_explain.zig`, `cuda_lanes_snap.zig`, `cuda_paging_batch_test.zig`, the two new test files
(`zig/src/native/cuda_flashnext_kv8_test.zig`, `zig/tests/cuda/flashnext_kv8_tests.zig`) and the recipe paragraph.

**Hand-written against v1.3.8** (the fork's anchors moved; the map's §1.1 per-file notes followed):

- **`cuda_batch_cache.zig` — the new upstream split of `cuda_batch`'s KV write.** The fp8 write path (`m.attnKv8(...)` /
  `tri.attnPrepKv8(...)`) is wired **here**, in `rows()`, with its own `const fp8 = self.seq.kv == .fp8;`. Without this the
  bf16 write would be read back as e4m3 codes. `cuda_batch.zig`'s chunks/fused branches carry the same `fp8` declared in
  `attnRows` (v1.3.8 moved the cache write into `attnRowsCache`).
- `cuda_disk.zig`: `kvOf()` after `const words`, `error.KvFormat` as the first statement of `View.blank`, and
  `and st.kv == .bf16` on `View.whole`'s return.
- `cuda_mtp_draft.zig`: `bytesKv`/`initKv`/`initPartsKv` written against **v1.3.8's** `Layout.of(h)` / `l.rows` /
  `.layout = l` bodies (not the fork's `@max(rows, max_rows)`/`.spare` literal), plus `headFormat` and the fp8-bytes test.
- `cuda_lanes.zig`: `Options.kv8`, the `headKv(self, cap)` helper and the two `Draft.init*Kv` calls.
- `cuda_images.zig` (`.prep8` in `state`/`receive`, which v1.3.8 gives an extra `from: usize`), `cuda_lanes_load.zig`
  (`engine.kv`, the fp8 refusal, `.prep8`, the memory plan, `streamBytes`/`visionStreamBytes`), `cuda_prompt.zig`
  (`Engine.kv` after `taught_rows`, `Seq.kv`, the fp8 alloc sizes and `KvCacheFp8Unsupported`).
- `cuda_mtp_prefill_test.zig`: its fake `CacheTri` needs the three `*Kv8` stubs (the fork's patch never saw it).
- `native/cuda.zig` (`_ = @import("cuda_flashnext_kv8_test.zig")`), `tests/cuda/main.zig` (import + dispatch),
  `tests/cuda/main_usage.zig` (the usage line moved upstream).

`zig/src/native/cuda_refusal.zig:159` is **untouched**: Flash-Next now passes it only because its `Options` declares `kv8`
(`cuda_options.zig:57` copies it); every other family still refuses fp8 by name, and `cuda_refusal.zig:334-335`'s own test
(a fake family with and without the field) still runs.

**The batch_cache dtype agreement, and how it is proven.** Two independent checks:

1. `zig/src/families/flashnext/cuda_paging_batch_test.zig`, new test *"--kv-cache fp8: the write into e4m3 rows and every
   read take the fp8 route together, never one alone"*: it drives a real `Pass.attnBlock` over the new `cuda_batch_cache`
   write path for rows 1/16/17/256/257/1024/1025/4096 and asserts the counters — a bf16 sequence takes **1 `attnPrep` and
   0 fp8 launches** (write and every chunk/fused read on the bf16 kernels), and an fp8 sequence takes **1 `attnPrepKv8` and
   0 `attnPrep`** with its chunks (or its fused launch) on the `*Kv8` kernels. A missed branch in either file fails it,
   which is exactly the silent-corruption case (bf16 write + fp8 read) the map flags.
2. `tf-cuda-test flashnext-kv8` (below) compares the device bytes: the quantizing write against `cuda_kv.zig`'s CPU model
   byte for byte, and the widening reads against the bf16 kernels run on the dequantized rows, dense and sparse, chunked
   and fused. A write/read dtype mismatch cannot survive either.

**Disk-snapshot / `snap.ladder` (the highest-risk path).** `View.blank` returns `error.KvFormat` for a non-bf16 engine and
`View.whole` refuses a non-bf16 state, so an fp8 engine keeps states in memory only. On v1.3.8 the ladder
(`cuda_snap.zig:18`, `snap_intermediate`) reaches `blank` through `rows_read.read` (`rows_read.zig:23`) on every rung; that
call is inside `recall`'s two `attempt`s (`rows_read.zig:118-122`), each wrapped in `catch` → `failed` → the next shorter
state or the RAM prefix, so a refusal degrades to "no disk tier" rather than erroring the request. `whole`'s refusal is
`error.NotWhole`, which `rows_write_sync.zig:174/214` turn into a skipped save (`refusedQueue` → `counts.skipped`). **This
is reasoned from the code, not exercised on a real fp8 serve** — no model was loaded here (Phase E must confirm with
`--prompt-cache-gib` on an fp8 engine, as the map's §1.2 asks).

Not carried by any patch, as the map predicted: `cuda_lanes_load.zig`'s `facts.draft_kv` still labels the head cache bf16
and over-reports its bytes when `TF_FLASHNEXT_HEAD_KV=fp8`. Cosmetic; left upstream-shaped.

### Step 4 — mia 0004 (`143befa0f`)

**Applied verbatim**: `qmmf.cu`'s `prompt_mx_body` + the four `TF_PROMPT_MX` entries (below upstream's `HALF_N` macros,
which are untouched — `TF_QMMF_HALF_BN` is not modified), `cuda_tiles.zig` (`prompt` parameter), `cuda_zero_slice.zig`,
`cuda_batch.zig` (`hooks.prompt`), `cuda_disk.zig`'s `policyOf` line, `cuda_prompt_knobs.zig` and
`tests/cuda/qmmf_prompt_mx_tests.zig`.

**Hand-written**: `cuda/qmmf.zig`'s `Lane.prompt_mx`/`prompt_mx_min` fields after `prompt_sms` (upstream's
`half_n`/`half_below`/`pdl` kept), the shared-byte constants, `loadPromptMx`/`takesPromptMx`/`matmulPromptMx(Tile)` and the
shared-bytes test; `cuda_batch_kernels.zig`'s `Forms.mx_min_n`, its `resolve()`, `loadPromptMx` after `loadPrompt` and
`nativeMatmulFor`; `cuda_disk_policy_test.zig`'s env-name list, `Forms` literals and a changed-key case; `tests/cuda/main.zig`
+ `main_usage.zig` (the `qmmf-prompt-mx` dispatch and usage line).

**One deviation from the patch, deliberate:** the fork's `TF_PROMPT_MX` macro named its parameter `NAME`. The PDL scan
(`zig/tests/cuda/pdl_launch_scan.zig`) reads a macro's own `__global__` body as a definition called `NAME`, so
`TF_QMMF_GROUP_ENTRY`'s eight generated kernels stopped matching `qmmf_group_body` and `test-cuda-host` failed
(`contract_q35_launch_args_host`, 8 problems). The parameter is `ENTRY` here with a comment saying why; the kernels' names,
arguments and the scan's outcome are unchanged (that test is green below).

**Default off, as instructed:** `TF_FLASHNEXT_PROMPT_MX128` defaults to **0** (the fork shipped 1024), so `Forms.mx_min_n`
is 0, `loadPromptMx` returns immediately, `takesPromptMx` is false and every prompt pass stays on the exact upstream
kernels. Setting it to N (e.g. 1024) enables the tile; the port can therefore be dropped or A/B'd with one variable. The
fork's own default was 1024; Phase E should pin it explicitly either way.

## Build result

| step | outcome |
| --- | --- |
| `build-138-patched.bat` (step 3 tree) | **BUILD OK**, exit 0. `tensorfold-native.exe` 75,605,504 bytes |
| `build-138-patched.bat` (step 4 tree) | **BUILD OK**, exit 0. `tensorfold-native.exe` **75,727,872 bytes (72.22 MiB)**, sha256 `eacbc255e438571eca680d7b99c4c4a60e97129f90274cc0e96b9c9d484e6efe` |
| install tree | 337 MiB; 20 binaries under `zig-out-v138/bin/` (the 17 stock ones + `tf-cuda-test`, `tf-lfm3-check`, `tf-qwen3-asr-check`, `tf-tp-watch-check` and their `.pdb`s) |
| `native\lib` | `tfgrammar.dll` (2,577,408), `turbojpeg.dll` (783,360), `libwebpdecoder.dll` (232,448), `libsharpyuv.dll` (129,536) |

Rollback state intact: `zig-out-v138-stock` (330 MiB), `zig-out-v127` (240 MiB), `zig-out-v126` (232 MiB) untouched. No
model was loaded and no server was started; only `tf-cuda-test` kernel runs touched the GPU.

## Gates and tests (all run, all green except the four pre-existing failures noted)

| check | command | result |
| --- | --- | --- |
| host gates (patched tree) | `scripts\build\host-gates-138.bat` | **GATES OK**, exit 0 — codec diagnostics **12/12 tests** (16/16 steps), vision weights **17 passed, 0 skipped, 0 failed** (3/3 steps), `check-native-cuda-host` OK |
| kv8 host tests | `zig build test-flashnext-kv8-host` | **20/20 tests passed** (7/7 steps) — admission (`refusals.family` null for Flash-Next, `opts.kv8` set), stream bytes at the window, `memory.admit` 3→5 streams on 24.36 GiB, prompt-cache state counts, `headFormat` |
| batch cache dtype agreement | `zig build test-flashnext-kv8-family-host` (added in review, also under `test-cuda-host`) | **36/36 passed**. *Review correction (2026-12-03):* this row originally cited `test-flashnext-batch-host`, which is the Metal "batch widths:" filter and never compiled `cuda_paging_batch_test.zig`; no build step ran the new test. The new step runs it and the new `cuda_disk.zig` fp8 disk-refusal test; mutation-checked: forcing the write (cuda_batch_cache.zig) or the read (cuda_batch.zig) to bf16, or dropping either disk guard, fails it. |
| flashnext + refusal host suites | `zig build test-snap-fork-host test-snap-hooks-host test-flashnext-disk-host test-flashnext-memory-host test-flashnext-load-context-host test-flashnext-window-host test-flashnext-budget test-flashnext-buffer-plan-host test-flashnext-completion-host test-flashnext-pages-contract-host test-flashnext-warm-host test-flashnext-rank-lifetime-host test-flashnext-glue-contract-host test-flashnext-mtp-prefill-host test-release-cuda-refusal-host test-cuda-kept-host test-flashnext-ssd-review-host test-flashnext-ssd-budget-host test-flashnext-mtp-plan-host test-flashnext-draft-rule-host test-flashnext-loader-host` | **74/74 steps, 291/300 tests passed (9 skipped)** |
| CUDA host suite | `zig build test-cuda-host` | **586/586 steps, 382/386 tests passed (4 skipped)** |
| qmmf host suites | `zig build test-qmmf-prompt-contract-host test-qmmf-prompt-scratch-host test-qmmf-many-host` | 65/65 tests passed |
| every `test-flashnext*` step | all 53 steps | 168/178 steps, 913/951 tests; **the 4 failures are pre-existing** — `test-flashnext-pack-source-host`, `-pack-cache-host`, `-pack-host`, `-cleanup-host` fail identically on a clean `9df667266` worktree (checked: 165/175, 1983/2048, the same four) |
| GPU kernel tests (staged `zig-out-v138`) | `tf-cuda-test flashnext-kv8` | **PASS** — the quantizing write equals `cuda_kv.zig`'s model byte for byte; the widening reads equal the bf16 kernels on the dequantized rows, dense and sparse, chunked and fused |
| | `tf-cuda-test qmmf-prompt-mx` | **PASS** — FP64-bounded, row bytes independent of the call's rows and tile, bf16 out the rounded fp32; at 3,072 rows the tile beats the lane on DeltaNet input (3,840 vs 4,601 us), attention input (3,208 vs 3,862 us) and mixer output (1,259 vs 1,990 us), and loses on the small partial tile (118 vs 105 us) |
| | `tf-cuda-test flashnext-attn`, `flashnext-pages`, `lane-half`, `lane-half-n`, `nvfp4-nz5` | all **PASS** (unchanged bf16/FP4/FP8 paths still bit-equal) |
| `zig fmt --check` | every touched `.zig` | clean |

## Things to know for Phase E

1. **The disk tier under fp8 is reasoned, not measured.** `View.blank`/`View.whole` refuse fp8 states, and the ladder's
   reads/writes tolerate the refusal (`recall` retries, `rows_write_sync` skips), so `--kv-cache fp8` should degrade to
   "no disk tier" rather than fail. Confirm on a real fp8 serve with `--prompt-cache-gib 4`, and check `/stats` shows
   skipped saves instead of errors.
2. **`cuda_batch_cache.zig` is where the write lives now.** If a later upstream split moves it again, the test in
   `cuda_paging_batch_test.zig` is the guard; keep it.
3. **mia 0004 defaults off.** `TF_FLASHNEXT_PROMPT_MX128` unset → exact upstream prompt path. For an attributable A/B set
   it explicitly (fork value 1024) and keep `TF_QMMF_HALF_BN` pinned too; both change bits.
4. **`TF_FLASHNEXT_HEAD_KV=fp8`** keeps the MTP head's cache in the engine's format; the default keeps it bf16 while the
   stream fits its charge, so `facts.draft_kv`'s bf16 label is right for the common case and over-reports for the opt-in.
5. Nothing was pushed, `gui/` and `gui/models.json` were not touched, and `origin/main` was not merged.
