@echo off
setlocal
rem Serve Qwen4-35B-A3B FITQ 4.00bpw (aktor-lab trellis pack, 40.01 GB file / 17.05 GiB
rem card-resident, KL 0.037 vs BF16) + FITQ-6 DFlash2 drafter on this N1X, port 8083.
rem Engine: zig-out-v138-fitq = aktor-lab qwen4-fitq @0892d1ae + Windows fixes
rem (branch win-arm64/v138-fitq, build script scripts\build\build-fitq.bat).
rem Recipe mirrors the aktor-lab GB10 receipt: DFlash2 on, drafts auto-off at 8 streams,
rem fp8 KV (this branch's default), tokenizer + chat template ship in the pack root.
rem Port 8083 = the qwen4 slot (old serve-qwen4.bat pointed at the TFQ-Ultra pack,
rem since removed; llama.cpp :8888 stays the daily-driver rollback).

if "%PARALLEL%"=="" set "PARALLEL=1"
if "%CONTEXT%"=="" set "CONTEXT=132096"
if "%PORT%"=="" set "PORT=8083"

set "ROOT=C:\Projects\tensorfold-win-arm64"
set "TENSORFOLD_MEMORY_RESERVE_GIB=4"
set "TENSORFOLD_NO_UPDATE_CHECK=1"
rem drafter: FITQ t6 quant of RadixArk DFlash2 (455.7 MB, config.json beside it)
set "TF_FLASHNEXT_DFLASH2_PLAIN_STREAMS=8"
rem REQUIRED here: the 20.8 GB PLE n-gram table cannot be cuMemHostRegister'd on this
rem box (WDDM refuses to pin 20.8 GB of the 32 GiB CPU partition; the DGX Spark's 121 GiB
rem unified Linux host registers it fine - aktor-lab receipts assume that path). `mapped`
rem keeps the table in the model file's page cache and gathers rows on the host; the load
refuses anon otherwise. Cost measured: prose decode 42-46 vs receipt 62.7, prefill ~55-65%
of receipt; code decode is unaffected (79.3 vs 76.5 tok/s).
set "TF_FLASHNEXT_PLE_HOLD=mapped"

"%ROOT%\tensorfold\zig-out-v138-fitq\native\bin\tensorfold-native.exe" serve ^
  "%ROOT%\models\Qwen4-35B-A3B-FITQ-4.00bpw" ^
  --backend cuda ^
  --drafter "%ROOT%\models\Qwen4-35B-A3B-DFlash2-FITQ-6.00bpw" ^
  --name qwen4-35b-a3b-fitq --host 127.0.0.1 --port %PORT% ^
  --parallel %PARALLEL% --context %CONTEXT% ^
  --dashboard --metrics-open
