# port-138 task board (orchestrated from plan.md, this directory)

Superproject branch `port-138` (PR'd into `main` 2026-12-07). Engine submodule
lineages, both pushed to the fork (TheJeff/TensorFold) 2026-12-07:
`win-arm64/v1.3.8` @ `1cb9aa92d` (v1.3.8 tag `f4dd4e10b` re-port + TFQ-Ultra
admission from upstream PR #6286) and `win-arm64/v138-fitq` @ `68c3465fe`
(aktor-lab qwen4-fitq @ `0892d1ae` + MSVC-host fixes; **the pointer the
superproject records**).
Workers: pi-bolt `tensorfold/DeepSeek-V4.1-Flash-1017` (remote host — does not use this box's GPU).
Fallback (user, 2026-12-03): if a worker errors, stalls or its endpoint is down, re-dispatch the task to pi-bolt `deepseek/deepseek-flash` (hosted DeepSeek V4.1 Flash) with the same brief plus what the failed worker left behind.

| id | plan § | task | depends on | gate | status |
|---|---|---|---|---|---|
| T0 | A | submodule branch off tag v1.3.8, superproject branch `port-138` | — | — | done (both lineages pushed to TheJeff/TensorFold 2026-12-07) |
| T1 | B | stock build → `zig-out-v138-stock`, `scripts/build/build-138.bat`, host gates, receipt | T0 | go/no-go for the plan | **done — BUILD OK + gates 12/12, 17/17, compile OK; receipt `docs/receipts/build-138-stock.md`; 2 fix commits `fc0e5d182`, `9df667266`** |
| T2 | F (download) | Inkling-2-Mini + mtp.safetensors → `models/Inkling-2-Mini`, checksums | — | — | done — rev fcd43a42, 15 files / 20.19 GB, sha256 OK (receipt `docs/receipts/inkling-2-mini-download.md`; mtp hash re-checked by orchestrator) |
| T3 | D (analysis) | read-only port map: mia 0003 hunks → churned files, mia 0004 vs upstream qmmf diff, grammar step, multimedia pins | — | — | done — `docs/port-138/phase-d-map.md`: 0003 re-port (9/28 files hand-port), 0004 different+complementary, grammar 0001 already upstream (drop), pins unchanged (scripts: v126→v138 paths). Key claims re-checked by orchestrator |
| T4 | D | apply grammar + mia 0003 (+0004 per T3) → `zig-out-v138` | T1, T3 | builds + kv8 tests | done — commits e2ccd0c76 / 2db63bff8 / 474082582 / 143befa0f; `zig-out-v138` BUILD OK (1.3.8, 75,727,872 B); gates green, kv8 20/20, batch dtype 18/18, GPU kv8 + qmmf-prompt-mx PASS; 4 pack/cleanup failures pre-existing on clean 9df667266. Write path matches fork 1:1 (orchestrator diffed). OPEN for T6: fp8 + disk tier degrade-to-memory is reasoned, not exercised; `facts.draft_kv` over-reports under TF_FLASHNEXT_HEAD_KV=fp8. Receipt `docs/receipts/build-138-patched.md` |
| R1 | review | orchestrator review of T1+T4 (2026-12-03) | T4 | — | done — fp8 write path matches fork; found the new batch dtype test was never run (receipt cited the Metal step) + no disk-guard test. Fixed in `fd228088c`: step `test-flashnext-kv8-family-host` (under test-cuda-host) + cuda_disk fp8 test, mutation-checked; test-cuda-host 588/588; GPU kv8/qmmf-prompt-mx/attn PASS rerun |
| T5 | C | upstream Bolt on 74B-A9B-24GB, scratch port, no draft then `--drafter` | T1 | GPU use — user OK | gated |
| T6 | E | Flash-Next A/B v127 vs v138 (`scripts/port-138/ab-138.ps1`) | T4 | GPU use — user OK | gated |
| T7 | F (serve) | Inkling on :8087, bench vs llama.cpp :8086 | T1, T2 | GPU use — user OK | gated |
| T8 | G | models.json v138 row, soak, retire Bolt scaffolding, FORK/README | T5–T7 | human soak | human |

## Rules for every worker
- Never `git push`, never merge `origin/main` (upstream re-rooted main), never touch `gui/` or `gui/models.json`.
- Never start/stop model servers or use the GPU unless the task says so. Run only staged `zig-out-*` installs, never build-tree exes.
- Commit only on the submodule branch `win-arm64/v1.3.8`, locally. Do not commit in the superproject.
- Receipts → `docs/receipts/`; notes → `docs/port-138/`.
