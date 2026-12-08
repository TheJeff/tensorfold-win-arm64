# Qwen4-35B-A3B native vision serving — win-arm64/pr6590-qwen4v (2026-12-07)

**What:** Qwen4-35B-A3B served with its **native vision tower** (images) on the
Windows-ARM64 CUDA engine, replacing the spliced-tower qwen3.8 vision path as
the vision-capable serving. Ported from upstream's open PR stack
`b566fbeb4` = #6422 (Flash Next CUDA second shape set, comptime) + #6544
(qwen4_moe MTP drafter) + #6590 (vision + video on the qwen4_moe shape).
The changelog line that motivated this ("vision tower for Qwen4-35B-A3B",
v1.4.0) is **Metal-only** (#6908); the CUDA capability is this PR stack, open
upstream, receipted there on a GB10. Our port = their tree + 3 Windows commits.

## Engine

- Branch `win-arm64/pr6590-qwen4v` = `pr6590` (b566fbeb4) + cherry-picks
  `a360d7fed` (tf-muse POSIX guard), `53e11fcde` (qwen3-asr Io.Clock — one
  conflict resolved by hand: upstream moved the timing point after warm-up
  passes), `2769ca3b8` (zig-out-* gitignore). **Zero new Windows build
  breaks** — the stack compiled clean on the first `native install` (25 min);
  the 68c3465fe fitq MSVC fixes were not needed (FITQ-trellis-specific).
- Build: `scripts/build/build-qwen4v.bat` — `zig build native install
  -Doptimize=safe -Dsm=121 -Dnvcc=... -Dflashnext-qwen4-moe=true --prefix
  zig-out-qwen4v` (the stack's switch; default false). Log:
  `docs/receipts/build-qwen4v.log`.
- Decoders installed into the prefix: turbojpeg.dll + libwebpdecoder.dll +
  libsharpyuv.dll (`build-jpeg.bat`/`build-webp.bat` with LIBDIR override).
  WebP needs `TENSORFOLD_LIBWEBP` (the loader looks for the `.so.3` name);
  set in serve-qwen4v.bat and the GUI row.
- **Deferred:** tfgrammar.dll (structured output / required tool calls → HTTP
  400 until `zig build grammar` lands in this prefix) and tfvideo.dll (video;
  needs a Windows FFmpeg build + the published video processor config).
  Images work; video is refused by name at request time.

## Checkpoint

`RadixArk/Qwen4-35B-A3B-NVFP4@7d83fac3` → `models/Qwen4-35B-A3B-NVFP4`
(11 shards, 43.66 GiB verified against `model.safetensors.index.json`;
333 `model.visual.*` tower tensors; vision processor configs at root).
Pack edit required for the tokenizer: **`tokenizer/` subfolder (copy of
`tokenizer-compat/`) + `chat_template.jinja` copied to the pack root** — the
server's tokenizer search is `<root>/tokenizer.json` → `<root>/tokenizer/` →
the digest-pinned Qwen4-Ultra release assets (wrong pack) → refuse
(`cannot read tokenizer.json (UnsupportedModel)`). No flags needed with this
layout.

## Serving

- `serve-qwen4v.bat` (bring-up port 8085); GUI row "Qwen4 35B A3B NVFP4"
  (models.json, exe pin `zig-out-qwen4v`, port 8888 shared one-at-a-time,
  `--vision`, 4 lanes, 131072 ctx, 4 GiB cache; `--plan 4` proof in this
  receipt's scratch). The qwen3.8-vision and FITQ rows stay hot for rollback.
- Boot: loaded **30.8 s**, engine reports model 26.78 GiB / NVML active
  29.0 GiB, 4 streams × 131072, "drafts: MTP + copies" (the checkpoint's own
  MTP head — no drafter dir), "request limits: images 4 per request, videos
  2", thinking on by default (reasoning_content first).
- No `TF_FLASHNEXT_PLE_HOLD` needed: this base reads PLE through the page
  cache (the 176B path), not aktor's cuMemHostRegister.

## Gates (all passed 2026-12-07)

1. `info` → `family: Qwen3.8 Flash Next (qwen4_exp)`, modelopt mixed
   precision, 43.70 GiB.
2. `/health` ok after ~40 s load.
3. Text chat: correct thinking-model reply, real token counts.
4. **Vision proof** — `logs/gui-attach.png.probe.jpg` (a TensorFold GUI
   screenshot) sent as JPEG base64: the model described the actual pixels —
   "dashboard titled TENSORFOLD … model list including 'Qwen3.8 Flash Next
   FP4 Local vision', LOAD/UNLOAD buttons, circular DECODE gauge reading
   10.0 tok/s, THROUGHPUT · 5 MIN chart, MEMORY and SYSTEM RAM stats, LIVE
   COUNTERS, SERVER LOG idle" — exact ground-truth match.
   `prompt=684 cached=15 tokens=229 rounds=98 accepted=131/185 ttft=0.754
   tok/s=49.9`.
5. Framebuffer drains on unload (verified post-gate).

## Bench (bench-flashnext.py, unique-nonce prompts; llama-server :8888
co-resident at ~32 GiB during the run — numbers are conservative)

| Metric | Value |
|---|---|
| Prefill 2K (cold) | 759.7 tok/s (TTFT 2.77 s) |
| Prefill 8K | 1213.4 tok/s (TTFT 6.85 s) |
| Prefill 32K | 1459.9 tok/s (TTFT 22.58 s) |
| Decode 1 stream | 49.5–56.0 tok/s (MTP accepted 71–78%) |
| Decode 8 streams | 95.7 tok/s aggregate (22.9–38.5 per stream) |
| Image reply | TTFT 0.75 s, 49.9 tok/s decode |

Context: TFQ-Ultra path prefill was ~41 tok/s (97 s TTFT at 4K) — this is
~35× that. FITQ prefill runs at 55–65% of its receipt under PLE_HOLD=mapped;
this path has no PLE penalty. GB10 receipt for the same stack: 68.9 tok/s
solo greedy with drafter (we measured 56.0 with thinking prose + co-resident
llama-server).

Raw: `bench/results/qwen4v-bringup.json`.

## Rollback

FITQ (zig-out-v138-fitq) stays hot. The spliced qwen3.8-vision model was deleted at the
user's call on 2026-12-07 (`scripts/splice-vision-tower.py` rebuilds that route in ~15 min
if ever needed). Plan: `docs/plan-qwen4-vision-2026-12-07.md`.
