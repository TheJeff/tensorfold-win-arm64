# QWEN4-35B-A3B-TFQULTRA-V138-SERVE — SUCCESS (serving, left running)

- **Date:** 2026-12-04, 10:03–10:55 EST
- **Host:** Windows 11 ARM64, NVIDIA RTX Spark N1X (98,304 MiB framebuffer), TensorFold 1.3.8 win-arm64
- **Status:** `success` — qwen4-35b-a3b serving TFQ-Ultra on the v138 engine, port 8083, verified with real greedy chat completions, benched, **left running** (PID 3024). This replaces the failed NVFP4 attempt (`QWEN4-35B-A3B-V138-SERVE.md`, flashnext shape-guard refusal, issue #6281).

## Prerequisites (both markers polled at 60 s; ready 10:33, ~30 min wait)

- Engine: `docs/receipts/PORT-138-QWEN4-TFQULTRA.json` `"done": true` — upstream PR #6286 (TFQ-Ultra packed admission) ported as commit `1cb9aa92d`, `tensorfold/zig-out-v138/native/bin/tensorfold-native.exe` rebuilt 2026-12-04 10:13 (75,918,848 bytes), host gates 7/7 OK (`host-gates-138-qwen4-tfqultra.log`).
- Checkpoint: `models/Qwen4-35B-A3B-TFQ-Ultra/.download-complete.json` `"verified": true` — 47,069,251,820 bytes (43.81 GiB), 88 files, 40 × `moe_L*.tffp5` (TFQ5 experts), 8 × `ngram-fp8-*.safetensors`, all sha256 verified, revision `5453343ff`.

## Launcher

`serve-qwen4.bat` (rewritten for TFQ-Ultra; modeled on `serve-qwen38.bat`):

```bat
C:\Projects\tensorfold-win-arm64\tensorfold\zig-out-v138\native\bin\tensorfold-native.exe serve ^
  C:\Projects\tensorfold-win-arm64\models\Qwen4-35B-A3B-TFQ-Ultra ^
  --name qwen4-35b-a3b --host 127.0.0.1 --port 8083 ^
  --parallel 2 --context 262144 --prompt-cache-gib 4 ^
  --chat-template C:\Projects\tensorfold-win-arm64\models\Qwen4-35B-A3B-TFQ-Ultra\tokenizer-compat\chat_template.jinja ^
  --dashboard --metrics-open
```

Env: `TENSORFOLD_NO_UPDATE_CHECK=1`, `TENSORFOLD_MEMORY_RESERVE_GIB=4`. The
`TF_FLASHNEXT_DRAFTS` / `TF_FLASHNEXT_GATHER_READ` envs from the NVFP4 bat were
**dropped** (flashnext-family readers; the engine never complained about their
absence). Text-only: no `--vision`. No `gui/models.json` change; zig-out-v127/v126
untouched; the NVFP4 pack stays on disk untouched for the future flashnext
shape-set path.

### Decisions

- **KV cache: default (bf16), no flag.** Source-verified before launch:
  `zig/src/families/qwen4/native_host.zig:8` refuses fp8 on this family —
  `"Qwen4: --kv-cache fp8 is unsupported; the exact cache stores bf16"` — so the
  conditional "if `--kv-cache fp8` is accepted, use it" resolves to default. The
  boot line confirms bf16 exact cache.
- **`--chat-template`: added after the first launch refused chats.** The checkpoint
  ships no engine-loadable template at its root (`tokenizer_config.json` has no
  `chat_template` key, no root `chat_template.jinja`; `HfText.readTemplates`
  finds nothing), so the first boot printed `chat template: none: chat requests
  are refused, completion prompts are served` and every `/v1/chat/completions`
  returned the exact refusal:
  `{"error":{"message":"this checkpoint has no chat template: send a completion prompt instead","type":"invalid_request_error"}}`.
  Fixed by passing the compat Jinja the checkpoint DOES ship
  (`tokenizer-compat/chat_template.jinja`) via the engine's own `--chat-template`
  flag; second boot prints `chat template: the --chat-template file`.

## Pre-flight state

- NVML before launch: 648 MiB / 98,304 MiB used (~97.6 GiB free); **no tensorfold
  processes resident, so nothing had to be killed** (Bolt/8082 was already down;
  the NVFP4 pack is on disk only). Port 8083: nothing LISTENING.
- Box on AC (BatteryStatus 2, 80%). A SetThreadExecutionState keep-awake guard
  (ES_CONTINUOUS|ES_SYSTEM_REQUIRED) was held through load + bench against the
  0x19C Modern-Standby bugcheck risk; it self-releases after 2 h.

## Load

- Boot 1 (no chat template): engine load line `loaded in 25.9s`.
- Boot 2 (final, with `--chat-template`): `loaded in 23.2s` — far under the
  minutes budgeted for PLE-table streaming; wall from bat start (10:38:00) to
  first OK `/health` < 45 s. `/health` immediately: `status ok`,
  `policy "Qwen4 MoE, TFQ5 routed weights with bf16 activations"`, backend cuda,
  `max_batch_size 2`, context 262144.

## Verification (real requests, not just /health)

- `GET /health` → `{"status":"ok","model":"qwen4-35b-a3b",...}`.
- `GET /v1/models` → `qwen4-35b-a3b`, context_length/max_model_len 262144,
  input_types ["text"], vision:false, reasoning default_enabled.
- Greedy chat, thinking off (temp 0): *"The capital of Australia is Canberra, and
  17 times 3 is 51."* — both facts correct; `sampling: "greedy"`, `engine: "qwen4"`,
  `exact_mode: "exact"`.
- Greedy chat, thinking on (template default): content `"7"`,
  reasoning_content *"The cube root of 343 is 7, since 7³ = 343."* — correct,
  23 reasoning tokens, answer in content.
- **No engine refusal at serve time.** The only refusal seen is the chat-template
  one above, resolved by `--chat-template`; it is captured verbatim here.

## Bench (single stream, greedy, thinking off, unique nonce prompts so the prefix
cache cannot serve them; `bench/bench-qwen4-tfq.py`; raw JSON in
`bench/results/qwen4-tfq-20261204.json` (first pass, cold page cache) and
`bench/results/qwen4-tfq-20261204-warm.json`)

- **256-token decode ×3 reps:** 18.2 / 16.8 / 17.8 tok/s — **median 17.8 tok/s**
  (engine-reported and SSE-measured agree within 0.1). First-pass short decodes:
  18.0–18.6 tok/s.
- **TTFT, ~100-token prompt** (124–125 actual prompt tokens): **4.3 s / 9.4 s**
  warm; 5.0 / 5.1 s cold (145–148 tokens).
- **TTFT, ~4000-token prompt** (3,975–3,978 actual): **96.5 s / 97.3 s** warm;
  80.6 / 82.3 s cold (3,235 tokens).
- **Prefill: ~41–42 tok/s steady-state** (same cold and warm — this is the qwen4
  host path's rate here, not page-cache noise; the boot line's "prompt chunks of
  up to 16 tokens" matches a small-chunk prefill). **Caveat: a full 262k-token
  prompt would take ~1.7 h to prefill at this rate** — fine for short-prompt chat,
  unusable for giant-context agent turns until upstream prefill work lands.
- **Resident:** engine reports no memory on this family (`/health` and `/stats`
  `memory: {}`), so NVML is the source: **37,048–39,574 MiB** while serving
  (idle 37.0 GiB after load, 39.6 GiB after the bench filled the prompt cache;
  desktop baseline 648 MiB), of 98,304 MiB total — ~36.3–38.9 GiB attributable to
  the server, leaving ~58 GiB free. Serve process host working set ~5.24 GiB.
- **MTP/drafting: none.** Boot: `drafts: copies only`. Every request's
  `speculative` block shows `drafted 0, accepted 0/0` (rounds ≈ tokens,
  ~1.03 tokens/round) — no drafter is wired for this checkpoint/family, so decode
  is unaccelerated MTP-free generation.
- **Prompt/PLE cache counters** (`/stats`, `/metrics` after 16 bench requests):
  `prompt_cache states 32, bytes 2,867,385,540 / budget 4,294,967,296 (4 GiB),
  spare 0, hits 16, misses 16, evicted 0, refused 0, failed 0`;
  `prompt_cache_lookups_total{reason="too_short"} 32` — the bench's unique,
  short prompts never reach prefix reuse (all `cached=0` in the request log);
  `prompt_tokens_total 16067, cached_tokens_total 0, preemptions_total 0`.
  Request log lines carry `cached= prefill= ttft= tok/s= rounds= accepted=` per
  request (e.g. `prompt=3975 cached=0 tokens=32 ttft=96.5 tok/s=18.1
  rounds=31 accepted=0/0`).

## Rollback

- `serve-qwen38.bat` **unchanged** (Qwen3.8 Flash-Next, v127 engine, port 8083
  when used). Stop this server and run it to return to the previous qwen server.
- NVFP4 pack (`models/Qwen4-35B-A3B-NVFP4`) untouched on disk, still refused by
  the flashnext shape guard (issue #6281) — future flashnext shape-set path.

## Left running

- **Port 8083**, `tensorfold-native.exe` **PID 3024**, logs
  `logs/serve-qwen4-tfq-20261204.log` / `.err.log` (stderr clean), started 10:38
  via `serve-qwen4.bat`.
- **Stop:** `powershell -NoProfile -Command "Stop-Process -Id 3024 -Force"`
  (or by port: `Get-NetTCPConnection -LocalPort 8083` → owning PID), or the GUI
  UNLOAD button. Restart: `serve-qwen4.bat`. Expect ~10 s for GPU teardown.
