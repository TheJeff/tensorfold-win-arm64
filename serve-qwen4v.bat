@echo off
setlocal
rem Serve Qwen4-35B-A3B with its NATIVE vision tower (RadixArk NVFP4 pack, 11
rem shards ~47.2 GB, vision processor configs in the pack) on this N1X.
rem Engine: zig-out-qwen4v = upstream PR stack b566fbeb4 (#6422 flashnext CUDA
rem second shape set + #6544 MTP drafter + #6590 vision) + Windows fixes
rem (branch win-arm64/pr6590-qwen4v, build scripts\build\build-qwen4v.bat).
rem The vision-capable serving since 2026-12-07 (the spliced-tower qwen3.8
rem vision model was deleted then; splice-vision-tower.py remains for the
rem plain FP4-Local pack if that route is ever needed again).
rem Receipted upstream on GB10: 68.9 tok/s decode with the pack's MTP head
rem (31.1 without), 128-token image replies 1.6-3.9 s, text replies identical
rem with --vision on/off. MTP drafts on by default (request "draft": false to
rem compare). No TF_FLASHNEXT_PLE_HOLD here: this base reads PLE tables
rem through the page cache like the 176B path, not aktor's host-register.
rem Plan: docs/plan-qwen4-vision-2026-12-07.md

if "%PARALLEL%"=="" set "PARALLEL=4"
if "%CONTEXT%"=="" set "CONTEXT=131072"
if "%PORT%"=="" set "PORT=8888"
rem 127.0.0.1 default; the GUI row sets bind_all, so match it with HOST=0.0.0.0
if "%HOST%"=="" set "HOST=127.0.0.1"

set "ROOT=C:\Projects\tensorfold-win-arm64"
set "TENSORFOLD_MEMORY_RESERVE_GIB=4"
set "TENSORFOLD_NO_UPDATE_CHECK=1"
rem the webp loader looks for the .so.3 name on Windows: point it at our DLL
set "TENSORFOLD_LIBWEBP=%ROOT%\tensorfold\zig-out-qwen4v\native\lib\libwebpdecoder.dll"

"%ROOT%\tensorfold\zig-out-qwen4v\native\bin\tensorfold-native.exe" serve ^
  "%ROOT%\models\Qwen4-35B-A3B-NVFP4" ^
  --backend cuda ^
  --vision ^
  --name qwen4-35b-a3b-nvfp4 --host %HOST% --port %PORT% ^
  --parallel %PARALLEL% --context %CONTEXT% ^
  --dashboard --metrics-open
