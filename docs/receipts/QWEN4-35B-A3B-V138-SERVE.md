# QWEN4-35B-A3B-V138-SERVE — FAILED (engine refusal at serve start; no endpoint)

- **Date:** 2026-12-04, 09:53–09:55 EST
- **Host:** Windows 11 ARM64, NVIDIA RTX Spark N1X (98,304 MiB framebuffer), TensorFold 1.3.8 win-arm64
- **Status:** `failed` — the v138 engine refuses the checkpoint at serve start, before any
  weight is read. Nothing is left running on port 8083.

## Prerequisites (both were present before launch)

- Engine: `docs/receipts/PORT-138-QWEN4MOE.json` `"done": true` —
  `tensorfold/zig-out-v138/native/bin/tensorfold-native.exe` (built 2026-12-04 09:47,
  commits `bac4f57f4` qwen4_moe admission + `d4c7499ce` qwen4 dense schema), gates 3/3 OK.
- Checkpoint: `models/Qwen4-35B-A3B-NVFP4/.download-complete.json` `"verified": true` —
  7 shards, 45,681,341,778 bytes, all sha256 verified.

## Launcher

`serve-qwen4.bat` (new, modeled on `serve-qwen38.bat`; text-only, no `--vision`):

```bat
C:\Projects\tensorfold-win-arm64\tensorfold\zig-out-v138\native\bin\tensorfold-native.exe serve ^
  C:\Projects\tensorfold-win-arm64\models\Qwen4-35B-A3B-NVFP4 ^
  --name qwen4-35b-a3b --host 127.0.0.1 --port 8083 ^
  --parallel 2 --context 262144 --prompt-cache-gib 4 ^
  --kv-cache fp8 ^
  --dashboard --metrics-open
```

Env block (same as the serve-qwen38.bat template): `TENSORFOLD_NO_UPDATE_CHECK=1`,
`TF_FLASHNEXT_GATHER_READ=pread`, `TF_FLASHNEXT_DRAFTS=6`,
`TENSORFOLD_MEMORY_RESERVE_GIB=4`.

## Pre-flight state (before launch)

- NVML: 681 MiB / 98,304 MiB used (~97.6 GiB free); no tensorfold processes resident.
- Port 8083 (the Qwen3.8-Flash-Next slot from serve-qwen38.bat): **nothing listening** —
  the old Flash-Next server was already down, so no PID was killed. Ports 8082/8084/8086
  untouched (also idle at check time). No `--parallel` reduction was needed.
- Box on AC (Win32_Battery BatteryStatus 2, 80%); a SetThreadExecutionState guard was held
  during the (aborted) load and has been released.

## The refusal (exact lines, logs/serve-qwen4-20261204.err.log)

```
error: flashnext: config.json's hidden_size differs from the supported Flash Next CUDA layout
tensorfold: cannot read C:\Projects\tensorfold-win-arm64\models\Qwen4-35B-A3B-NVFP4/tokenizer.json (UnsupportedModel)
```

The server self-exited ~7 s after launch (09:53:52 → dead by 09:53:59), before reading any
weight; stdout log empty, stderr exactly the two lines above. Nothing had to be force-stopped.

## Root cause

The v138 qwen4_moe port (commit `bac4f57f4`, upstream `54c7d03af` cherry-picked) is
**routing-only** — its message: "No math, kernel, default or output path changes." It
canonicalizes `model_type qwen4_moe` into the `qwen4_exp` "Qwen3.8 Flash Next" family so
`info`/`capabilities` admit the checkpoint, but the Flash Next CUDA layout check
(`zig/src/families/flashnext/cuda_config.zig`, `shapes` table vs
`cuda_prompt_wt.zig`/`cuda_gdn.zig` constants) still hard-refuses any geometry other than
Qwen3.8-Flash-Next's compiled kernel shape:

| config field | engine constants (wt/gdn) | Qwen4-35B-A3B text_config |
|---|---|---|
| hidden_size | 2560 (`wt.dims`) | **2048** |
| num_hidden_layers | 48 (`wt.layers_n`) | **40** |
| num_attention_heads | 24 (`wt.q_heads`) | **16** |
| num_experts | 512 (`wt.experts_n`) | **256** |
| moe_intermediate_size | 640 (`wt.moe_w`) | **512** |
| hc_lowrank | 320 (`wt.low`) | **256** |
| linear_num_value_heads | 48 (`gdn.nv`) | **32** |
| num_experts_per_tok (default widths) | 10 | **8** |

The check reports the first mismatch by name — `hidden_size`. These are compiled kernel
constants, not flags or envs; no launcher or config change can make this exe serve this
checkpoint. (The tokenizer error is a second, independent packaging issue: the checkpoint
ships `tokenizer.json` only under `tokenizer-compat/`, while the loader requires it at the
model root. Hoisting it cannot fix the geometry refusal.)

A real fix needs engine work — Flash Next CUDA kernels generalized to (or a second layout
compiled for) the Qwen4-35B geometry: dims 2048, 40 layers, 16 heads, 256 experts / 8-top,
moe_w 512, hc_lowrank 256, gdn.nv 32 — plus `tokenizer.json` hoisted from
`tokenizer-compat/` to the model root. That is port work, out of scope for this serve task.

## Bench — none run (no endpoint ever came up)

- Load wall time: **n/a** — refused ~7 s after launch, before weight read. No /health 200
  was ever returned.
- Decode tok/s (3×256): **n/a**. TTFT ~100-token and ~4000-token prompts: **n/a**.
- MTP draft acceptance: **n/a**.
- Resident GiB: **n/a** — engine self-exited; NVML at rest unchanged (~681 MiB, no
  tensorfold process). No engine-reported figure exists (no boot completed).

## Rollback

`serve-qwen38.bat` is unchanged (git shows no modification) and still points at
`zig-out-v127` — relaunch it to restore Qwen3.8-Flash-Next on port 8083. It was already
down when this task started, so nothing was restored. `serve-qwen4.bat` is left in place
as the correct launcher for whenever the engine grows kernels for this geometry;
running it today reproduces the refusal above. `zig-out-v127/v126` untouched;
`gui/models.json` untouched (no GUI row added — parent decides after review).

## Stop command

Nothing to stop — the server is not running (self-exited on refusal; port 8083 free,
verified with netstat). If a future launch stays up: `taskkill /PID <pid> /F` where
`<pid>` comes from `netstat -ano | findstr 8083`.
