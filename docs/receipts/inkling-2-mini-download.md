# Receipt — Inkling 2 Mini checkpoint download (port-138 T2, plan §5 Phase F download)

Date: 2026-12-03. Worker: T2 (download only; no model load, no GPU, no serve).

## Source

- Repo: `thinkingmachines/Inkling-2-Mini` (public, non-gated, Apache-2.0)
- Revision sha: **`fcd43a4241eb71e9f56f5f4d4bb125438cc613d9`** (lastModified 2026-11-30T22:50:10Z)
- File listing: HF API `https://huggingface.co/api/models/thinkingmachines/Inkling-2-Mini/tree/main?recursive=true` (saved: `logs/tree.json`)
- Destination: `C:\Projects\tensorfold-win-arm64\models\Inkling-2-Mini` (C:, not D:)
- Disk free before: 240 GB on C: — repo total 20.19 GB, ample headroom.

## Method

`hf download thinkingmachines/Inkling-2-Mini --local-dir models\Inkling-2-Mini` (hf CLI 2.4.0,
`C:\Users\imkoa\.local\bin\hf.exe`), run detached, log `logs/inkling-dl.log`. The CLI's built-in
parallel transfer was already far above the 10 MiB/s switch-over threshold, so the
`par_dl.py`-style ranged-curl fallback (`C:\Projects\tools\par_dl.py`) was **not** needed.

- Throughput: ~20.19 GB transferred in ~3.5 min wall clock ≈ **~96 MiB/s** average
  (well above the 1.1 MiB/s single-stream baseline; no throttling observed).
- Total time: start 2026-12-03 ~11:22:0x EST, last file complete 11:25:32 EST → **~3.5 min**.
- No failures, no restarts, no resume needed. (HF `.cache/huggingface` lock-wait notices in the
  log are benign; the transfer completed.)

## Verification

Every file was checked against the Hub tree listing: on-disk byte size == repo size, and for each
LFS file the locally computed sha256 == the Hub-reported `lfs.oid`.

| file | size (bytes) | size match | sha256 (computed) | LFS sha256 match |
|---|---|---|---|---|
| model-00001-of-00001.safetensors | 19526019168 | yes | 65e60f51aa1284d4fb022584908c315270334d991828bb774af60584523539d1 | **yes** |
| mtp.safetensors | 635801416 | yes | 7c3b651317f01f73bcf4e1dceba66ef8b7e1a1eac6bc171e882e690a4b10a1d2 | **yes** |
| tokenizer.json | 26178678 | yes | 7f332727f9a3f093dd452a39cc978e6757627e5dad1b0673aa4e75174f236dd6 | **yes** |
| tiktoken/tokenizer.model | 3386494 | yes | f170372dd655728909228220d77cf6b8104a59f38a91262a7d2c4027906ec0d8 | **yes** |
| model.safetensors.index.json | 109300 | yes | (non-LFS, size only) | n/a |
| hf_quant_config.json | 67924 | yes | (non-LFS, size only) | n/a |
| README.md | 55148 | yes | (non-LFS, size only) | n/a |
| tokenizer_config.json | 13235 | yes | (non-LFS, size only) | n/a |
| chat_template.jinja | 6868 | yes | (non-LFS, size only) | n/a |
| config.json | 2722 | yes | (non-LFS, size only) | n/a |
| .eval_results/Inkling-2-Mini.yaml | 2293 | yes | (non-LFS, size only) | n/a |
| .gitattributes | 1570 | yes | (non-LFS, size only) | n/a |
| special_tokens_map.json | 529 | yes | (non-LFS, size only) | n/a |
| processor_config.json | 461 | yes | (non-LFS, size only) | n/a |
| generation_config.json | 98 | yes | (non-LFS, size only) | n/a |

**Result: 15/15 files present and size-verified; 4/4 LFS files sha256-verified. Zero mismatches,
zero missing files.** Total 20,191,645,904 bytes (20.19 GB) on disk. Machine-readable results:
`logs/inkling-sha.json`.

## Not done here (left to T7)

Model was not loaded or served; GPU untouched. Serving on :8087 and the llama.cpp :8086 bench are
T7's job. `models/Inkling-2-Mini` was added to C: only — no git commit made.
