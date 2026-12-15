# TensorFold v1.4.4 Windows ARM64 build

- Engine branch `win-arm64/v1.4.4` at `1f5466a0276f42eabb7c891851e19788ec113bf9`.
- Base is tag `v1.4.4` at `ede0ee294dd58f0739f7677efad5aa563c0bd299`.
- Port commit `1f5466a02` carries the `zig-out-*/` ignore rule. `build-144.log` and `grammar-144.log` print
  HEAD `44c195bda`: the same commit before its message was reworded (amend at 15:36, after the 15:33 binary);
  both have tree `89b79c78`, so the binary is this source.
- [Fork delta](../port-144/fork-delta.md)

## Native build

From an MSVC ARM64 environment (`vcvarsall.bat arm64`), with CUDA 13.4.59
and the workspace Zig 0.17.0, run [build-144.bat](../../scripts/build/build-144.bat).
The tagged Windows guide uses `native install -Dsm=` and names 121 for GB10.
The RUNBOOK's `-Dgpu=spark` example is the single-server build and uses a
Linux CUDA toolkit path.

```bat
zig build native install -Doptimize=safe -Dsm=121 -Dnvcc="%CUDA_PATH%\bin\nvcc.exe" -Dflashnext-qwen4-moe=true --prefix zig-out-v144
```

The first attempt failed with `manifest_create AccessDenied`. The retry
redirected Zig's global cache to the workspace. See [build log](build-144.log).

The retry reported `BUILD OK`. The installed
`zig-out-v144/native/bin/tensorfold-native.exe` is 132,241,920 bytes.
Running it with `--version` exited 0 and printed `tensorfold-native 1.4.4`.

## Runtime DLLs

The pins are unchanged at `45aae07be`, `2769ca3b8` and `v1.4.4`.
The three codec DLLs were copied from `zig-out-qwen4v/native/lib` and
their source and destination hashes matched. The tagged Windows grammar
step built from the existing xgrammar checkout at tag `v0.2.8`
(`97787376faee5ed8466cfad57c99855e4ce2f6aa`).

```bat
zig build grammar -Dxgrammar="C:\Projects\tensorfold-win-arm64\xgrammar" --prefix zig-out-v144 --summary all
```

Grammar reported `3/3 steps succeeded` and installed `tfgrammar.dll` in
`native/lib`, the server's `../lib` location. Both v138 installations
place it there as well. All four PE headers report ARM64 (`0xAA64`).
See the [grammar log](grammar-144.log).

SHA-256 under `zig-out-v144/native/lib`:

```text
d017c1f6513e8ed3c08d4876eeeae40dc8a46911ca1015eacc4f1efd4f6775bc  tfgrammar.dll (xgrammar v0.2.8)
bc89c0d37141a04b3cebb2c8b8c5f86e5b8bac4e11e525bbfb8cc255a2b17294  turbojpeg.dll (libjpeg-turbo 3.1.4.1)
aa9514de3f6f6804e5cb7cacdb55cf4de47ad11261e5ab509d0411393e2977e4  libwebpdecoder.dll (libwebp 1.6.0)
26b5f3489dfe4af4cd598768c4ad9cf7a0237a0c5c2c9252be2ab933b251f271  libsharpyuv.dll (libwebp 1.6.0)
```

## Host gates

[host-gates-144.bat](../../scripts/build/host-gates-144.bat) returned
`GATES OK` (re-run after review with gate 4 added, at HEAD `1f5466a02`). See [gate log](host-gates-144.log).

- `test-codec-diagnostics-host` passed 12/12 tests and 17/17 steps.
- `test-qwen-vision-weights-host` passed 17/17 tests and 4/4 steps.
- `check-native-cuda-host` passed 13/13 steps. This upstream gate compiles
  for `aarch64-linux-gnu` with inert CUDA kernels and does no device execution,
  so it adds no Windows evidence beyond the native build itself.
- `test-flashnext-qwen4-fp8-config-host` (added in review): 6/6 tests, 8/8 steps — the published
  Qwen4-35B-A3B config admits as `qwen4_moe`, one-field mutations are refused by name, and the
  DFlash2 contract holds.

## GPU smoke (2026-12-15, this N1X, user-approved swap)

The GUI-owned `zig-out-qwen4v` server was unloaded by the user; `zig-out-v144` was then started from
an agent shell with the argv the GUI builds for the NVFP4 row (`gui/src/serve.zig:94-107`, checked
with `tensorfold-gui.exe --plan 3`) and the row's env set in that shell (not the GUI's `spawn`):
`Qwen4-35B-A3B-NVFP4`, `--parallel 4 --context 524288 --prompt-cache-gib 4 --backend cuda --vision`,
`TENSORFOLD_LIBWEBP` → `zig-out-v144/native/lib/libwebpdecoder.dll`. Log: `logs/serve-v144-smoke.log`.

- `/health`: `version 1.4.4`, `backend cuda`, `NVIDIA RTX Spark N1X`, 29.2 GB active after load.
- [smoke-144.json](smoke-144.json) — 12/12 (`scripts/port-144/smoke-qwen4v.py`; pictures fetched into `scratch/v144-vision/inputs`):
  - GUI contract: every key `gui/src/stats.zig:106-163` reads, in its own object, from `/health`,
    `/stats?poll=1` and `/metrics` — 21 required keys present. Absent and tolerated by the GUI, as on the old
    base: `fill_*` (only mid-fill), `memory.limit`, and `requests_total` (counted only with API-key auth,
    `server/responses_ws_turn.zig:219`, unchanged).
  - Structured output: a strict `json_schema` reply parses and matches the schema. New on this row:
    `zig-out-qwen4v` shipped no `tfgrammar.dll`, so such requests were refused there.
  - Greedy text identical drafted vs `"draft": false`.
  - The six pinned upstream pictures (`qwen4-35b-vision/inputs.json`, sha256-checked: JPEG, PNG, WebP)
    all answered within the accepted answers; a corrupt WebP refused with 400. Images need room to
    reason: at `max_tokens` 24 the reply is still in `reasoning_content`.
- [decode-144.json](decode-144.json) — one stream, 512 greedy tokens, wall clock incl. prefill, second
  of two runs each: **79.1 tok/s with MTP drafts** (first drafted run ≈76), 31.7 with `"draft": false`
  (upstream GB10 receipt: 68.9 / 31.1). MTP accepted 316 of 463 drafted on the 512-token run
  (1,383 / 2,033 summed over the whole smoke session).
- Video stays refused (`tfvideo.dll` not built — FFmpeg 9.0.2 is still a NEXT-STEPS item), as on `zig-out-qwen4v`.
