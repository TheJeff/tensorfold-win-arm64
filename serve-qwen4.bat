@echo off
setlocal
rem Serve Qwen4-35B-A3B-TFQ-Ultra (TFQ5 experts + FP8 PLE + BF16 backbone, 43.81 GiB)
rem on this N1X. TensorFold 1.3.8 win-arm64 zig-out-v138 + upstream PR #6286
rem (port receipt docs/receipts/PORT-138-QWEN4-TFQULTRA.json): the TFQ-Ultra packed
rem checkpoint serves through the qwen4 family CUDA host (zig/src/families/qwen4/),
rem NOT the Flash Next packed layout that refused the NVFP4 pack (issue #6281 —
rem that pack stays on disk for the future flashnext shape-set path).
rem Text-only; --vision stays off. KV cache: DEFAULT (bf16) — the qwen4 native host
rem refuses fp8 at startup: "Qwen4: --kv-cache fp8 is unsupported; the exact cache
rem stores bf16" (families/qwen4/native_host.zig), so no --kv-cache flag is passed.
rem TF_FLASHNEXT_* envs dropped (flashnext-only readers). The checkpoint ships no
rem engine-loadable chat template at its root (tokenizer_config.json has no key,
rem readTemplates' chat_template.jinja path), so the compat Jinja the checkpoint
rem DOES ship is passed via --chat-template — without it the server refuses chats:
rem "this checkpoint has no chat template: send a completion prompt instead".
rem Port 8083 is the slot vacated by the Qwen3.8-Flash-Next server (serve-qwen38.bat
rem is unchanged and remains the rollback path).

if "%PARALLEL%"=="" set "PARALLEL=2"
if "%CONTEXT%"=="" set "CONTEXT=262144"
if "%PROMPT_CACHE_GIB%"=="" set "PROMPT_CACHE_GIB=4"
if "%PORT%"=="" set "PORT=8083"

set "ROOT=C:\Projects\tensorfold-win-arm64"
set "TENSORFOLD_MEMORY_RESERVE_GIB=4"
set "TENSORFOLD_NO_UPDATE_CHECK=1"

"%ROOT%\tensorfold\zig-out-v138\native\bin\tensorfold-native.exe" serve ^
  "%ROOT%\models\Qwen4-35B-A3B-TFQ-Ultra" ^
  --name qwen4-35b-a3b --host 127.0.0.1 --port %PORT% ^
  --parallel %PARALLEL% --context %CONTEXT% --prompt-cache-gib %PROMPT_CACHE_GIB% ^
  --chat-template "%ROOT%\models\Qwen4-35B-A3B-TFQ-Ultra\tokenizer-compat\chat_template.jinja" ^
  --dashboard --metrics-open
