@echo off
setlocal
rem Host-only codec and vision tests, the CUDA server compile gate (it targets
rem aarch64-linux-gnu, so it adds no Windows evidence beyond the native build),
rem and the qwen4_moe config admission the NVFP4 pack depends on.

call "C:\Program Files (x86)\Microsoft Visual Studio\2022\BuildTools\VC\Auxiliary\Build\vcvarsall.bat" arm64
if errorlevel 1 (
  echo VCVARSALL FAILED
  exit /b 1
)

set "CUDA_PATH=C:\Program Files\NVIDIA GPU Computing Toolkit\CUDA\v13.4"
set "PATH=%CUDA_PATH%\bin;%PATH%"
set "ROOT=%~dp0..\.."
set "ZIG=%ROOT%\tools\zig-aarch64-windows-0.17.0\zig.exe"
set "TENSORFOLD_NO_UPDATE_CHECK=1"
if not defined ZIG_GLOBAL_CACHE_DIR set "ZIG_GLOBAL_CACHE_DIR=%ROOT%\tensorfold\.zig-cache\win-arm64-v144"

cd /d "%ROOT%\tensorfold" || exit /b 1

echo === branch ===
git rev-parse --abbrev-ref HEAD
git log --oneline -1
echo === zig ===
"%ZIG%" version
set "GATE_FAILED=0"

echo === gate 1/4: test-codec-diagnostics-host ===
"%ZIG%" build test-codec-diagnostics-host --summary all
if errorlevel 1 (
  echo GATE 1 FAILED
  set "GATE_FAILED=1"
) else (
  echo GATE 1 OK
)

echo === gate 2/4: test-qwen-vision-weights-host ===
"%ZIG%" build test-qwen-vision-weights-host --summary all
if errorlevel 1 (
  echo GATE 2 FAILED
  set "GATE_FAILED=1"
) else (
  echo GATE 2 OK
)

echo === gate 3/4: check-native-cuda-host ===
"%ZIG%" build check-native-cuda-host -Dsm=121 -Dnvcc="%CUDA_PATH%\bin\nvcc.exe" -Dflashnext-qwen4-moe=true --summary all
if errorlevel 1 (
  echo GATE 3 FAILED
  set "GATE_FAILED=1"
) else (
  echo GATE 3 OK
)

echo === gate 4/4: test-flashnext-qwen4-fp8-config-host (qwen4_moe admission + DFlash2 contract) ===
"%ZIG%" build test-flashnext-qwen4-fp8-config-host -Dflashnext-qwen4-moe=true --summary all
if errorlevel 1 (
  echo GATE 4 FAILED
  set "GATE_FAILED=1"
) else (
  echo GATE 4 OK
)

if "%GATE_FAILED%"=="0" echo GATES OK
exit /b %GATE_FAILED%
