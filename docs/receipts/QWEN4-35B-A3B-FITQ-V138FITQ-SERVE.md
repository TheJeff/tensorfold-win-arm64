# Qwen4-35B-A3B FITQ 4.00bpw + DFlash2 — win-arm64/v138-fitq serve receipt

2026-12-06. First native Windows-ARM64 serving of the aktor-lab FITQ (trellis) Qwen4-35B-A3B
pack with the DFlash2 speculative drafter, ported from `aktor-lab/TensorFold` branch
`qwen4-fitq` @ `0892d1ae`.

## Stack

| Item | Value |
|---|---|
| Engine | `tensorfold/zig-out-v138-fitq` = branch `win-arm64/v138-fitq` @ `68c3465fe` (= aktor `qwen4-fitq` @ `0892d1ae` + Windows fixes) |
| Build | `scripts/build/build-fitq.bat`: `zig build native install -Doptimize=safe -Dsm=121 -Dnvcc=13.4.59` (matches the aktor-lab receipted recipe), ~50 min cold, 3 fix iterations |
| Weights | `models/Qwen4-35B-A3B-FITQ-4.00bpw/model.fitq`, 40,005,459,712 B, sha256 `4067a980…32be2a` (verified against the published hash; full repo copy incl. LICENSE/README — the loader checks `meta.source_files`) |
| Drafter | `models/Qwen4-35B-A3B-DFlash2-FITQ-6.00bpw/drafter.fitq`, 455,691,840 B, sha256 `47406efe…39e9b2` (verified), `config.json` beside it |
| Serve | `serve-fitq.bat` → port 8083, `--backend cuda --drafter <dir> --context 132096 --parallel 1`, fp8 KV (branch default), `TF_FLASHNEXT_PLE_HOLD=mapped` (see caveat) |
| Load | 130.6 s cold: 74.8 s FITQ payload verify (33,166 records / 6 threads) + 30.7 s layers (16.2 GiB uploaded) + 10.9 s n-gram warm read |
| Resident | model 23.31 GiB (NVML peak 31.1 GiB with drafter + context); 75.5 GiB left after the 4 GiB reserve |

## Windows port delta (commit `68c3465fe`, 11 files)

1. `fitq_rot.cuh`: `__builtin_ctz` → constexpr `ctz_pow2` (nvcc+MSVC has no GCC builtins).
2. `fn_int4.cu`: explicit template instantiations must spell `__restrict__` like the
   declarations (house style), else EDG+MSVC rejects the match.
3. `cuda_ple_fitq.zig` / `cuda_ple_device.zig`: `std.posix.mmap`'s MAP is void on Windows →
   the anonymous table copy uses the page allocator; `releaseAnonymous()` replaces
   `std.posix.munmap` (absent from the MSVC CRT).
4. `cuda_fitq_pipe.zig`: `nowNs` via QPC on Windows (linux clock_gettime's vdso path does not
   compile for a Windows target); upload pipe reads the pack positionally via
   `std.Io.File.readPositionalAll` instead of raw `linux.pread` on a HANDLE; `epochMs()`.
5. `cuda_load_ahead.zig`: process CPU via `GetProcessTimes`.
6. `cuda_lanes_dflash/verify.zig`: DEPTH_LOG clocks via `epochMs()`.
7. `cuda_lanes_load.zig` + `cuda_prompt.zig`: TP2 mailbox fabric (std.c.open + dlopen +
   /dev/shm) comptime-gated off Windows; ranks>1 without NCCL refuses by name.

## Measured (this box, greedy, thinking off, unique-nonce prompts, cold prefill)

| Cell | This N1X | aktor-lab GB10 receipt (registered table) | old TF v138 TFQ-Ultra | llama.cpp Q4_K_M daily driver |
|---|---|---|---|---|
| decode c=1, code prompt, 256 tok | **79.3 tok/s** (accept 60.5%, 3.01 tok/round) | 76.5 | 17.8 | 69.7 solo |
| decode c=1, prose (story), 256 tok | 38.6–45.9 (accept 37–44%) | 62.7–65.7 | 17.8 | 69.7 |
| prefill ~4k prompt | 747–1,030 tok/s (TTFT 3.9–5.3 s) | — | 41 (TTFT 97 s) | ~1,200 (TTFT 2.6 s) |
| prefill ~31k prompt | 1,380–1,846 tok/s (TTFT 16.8–22.4 s) | 2,855–2,873 | — | — |
| first-request check | "Red is one of the primary colors", greedy, 35.2 tok/s | parity check, same prompt | — | — |

Raw JSON: `bench/results/qwen4-fitq-20261206.json` (`bench/bench-qwen4-fitq.py`).
Clocks during decode: boosts to 2,229–2,236 MHz (their receipts cap at 2,200 MHz) — clocks
are not the gap.

## Caveat: the PLE n-gram table is host-gathered here

The pack's 20.8 GB PLE n-gram table loads into host RAM and the engine then
`cuMemHostRegister`s it for the card. On this box that registration OOMs: WDDM will not pin
20.8 GB of the 32 GiB CPU partition, and the failed registration poisons the CUDA context
(the load dies at the following `cuStreamSynchronize`, not the engine's clean fallback). The
aktor-lab receipts assume a DGX Spark (121 GiB unified, Linux) where registration succeeds.

`TF_FLASHNEXT_PLE_HOLD=mapped` (baked into `serve-fitq.bat`) keeps the table in the model
file's page cache and gathers rows on the host. Measured cost vs the registered path: prose
decode 42–46 vs 62.7 tok/s, prefill ~55–65 % of receipt. Code decode is unaffected (79.3 vs
76.5). Revisit if a future engine/ driver exposes a way to register >20 GB host memory on
WDDM, or a card-resident table tier.

Other notes: `tfgrammar.dll` is built for this branch (`scripts/build/build-grammar-fitq.bat`,
xgrammar v0.2.8, installs into zig-out-v138-fitq/native/lib) — verified with a forced
tool call (HTTP 200, `tool_choice: required` → `get_weather {"city":"Kyoto"}`); thinking
is on by default (the template's default) — requests send `chat_template_kwargs
{"enable_thinking": false}` or the server takes `--no-thinking`; the pack's
`generation_config.json` defaults to temperature 1.0, so send `temperature: 0` for greedy.
The GUI lists this model in the middle `gui/models.json` slot (port 8083, per-model `exe`
pinning zig-out-v138-fitq — a GUI feature added for this: `models.zig`/`serve.zig`/`app.zig`);
GUI generation-2 plan: `docs/plan-gui-gen2-2026-12-06.md`.
