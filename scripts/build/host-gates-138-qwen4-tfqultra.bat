@echo off
setlocal
rem Host gates for the qwen4 MoE TFQ5 (TFQ-Ultra, upstream PR #6286 cbab8b759) win-arm64/v1.3.8
rem build: the same three host gates as host-gates-138-qwen4moe.bat plus the PR's new contract
rem coverage that runs without a GPU: the CUDA bodies step that compiles
rem zig/tests/cuda/contract_qwen4_moe.zig (via qwen4_cuda_bodies.zig - contract_weight_only_suite)
rem for both Linux architectures, the tfq5 routed-staging host tests, the contract image routing
rem (42 Qwen4 launches incl. the two routed kernels), and the qwen4 config admission suite.
rem Run after build-138-patched.bat. Log: docs\receipts\host-gates-138-qwen4-tfqultra.log

call "C:\Program Files (x86)\Microsoft Visual Studio\2022\BuildTools\VC\Auxiliary\Build\vcvarsall.bat" arm64
if errorlevel 1 (
  echo VCVARSALL FAILED
  exit /b 1
)

set "CUDA_PATH=C:\Program Files\NVIDIA GPU Computing Toolkit\CUDA\v13.4"
set "PATH=%CUDA_PATH%\bin;%PATH%"
set "ROOT=C:\Projects\tensorfold-win-arm64"
set "ZIG=%ROOT%\tools\zig-aarch64-windows-0.17.0\zig.exe"
set "TENSORFOLD_NO_UPDATE_CHECK=1"

cd /d %ROOT%\tensorfold

echo === branch ===
git rev-parse --abbrev-ref HEAD
git log --oneline -1
echo === zig ===
%ZIG% version

echo === gate 1/7: test-codec-diagnostics-host ===
%ZIG% build test-codec-diagnostics-host --summary all
if errorlevel 1 (
  echo GATE 1 FAILED
  exit /b 1
)

echo === gate 2/7: test-qwen-vision-weights-host ===
%ZIG% build test-qwen-vision-weights-host --summary all
if errorlevel 1 (
  echo GATE 2 FAILED
  exit /b 1
)

echo === gate 3/7: check-native-cuda-host ===
%ZIG% build check-native-cuda-host -Dsm=121 -Dnvcc="%CUDA_PATH%\bin\nvcc.exe"
if errorlevel 1 (
  echo GATE 3 FAILED
  exit /b 1
)

echo === gate 4/7: test-qwen4-cuda-bodies (compiles contract_qwen4_moe.zig, aarch64+x86_64 linux) ===
%ZIG% build test-qwen4-cuda-bodies --summary all
if errorlevel 1 (
  echo GATE 4 FAILED
  exit /b 1
)

echo === gate 5/7: test-cuda-tfq5-host (routed staging capacity host tests) ===
%ZIG% build test-cuda-tfq5-host --summary all
if errorlevel 1 (
  echo GATE 5 FAILED
  exit /b 1
)

echo === gate 6/7: test-contract-images-host (42 Qwen4 launches incl. routed kernels) ===
%ZIG% build test-contract-images-host --summary all
if errorlevel 1 (
  echo GATE 6 FAILED
  exit /b 1
)

echo === gate 7/7: test-qwen4-host (packed admission config tests) ===
%ZIG% build test-qwen4-host --summary all
if errorlevel 1 (
  echo GATE 7 FAILED
  exit /b 1
)

echo GATES OK
exit /b 0
