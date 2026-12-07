@echo off
setlocal
rem P1 host gates for stock upstream v1.3.8 on win-arm64 (no GPU): the codec diagnostics gate
rem (12/12 baseline on v1.2.7), the vision-weights host tests (both checkpoint names and byte
rem layouts, no device), and the compile gate for the real native CUDA server.
rem Mirrors scripts\build\host-gates-127.bat; the 1.3.8 build tree has the same three steps.
rem Run after build-138.bat. Log: docs\receipts\host-gates-138-stock.log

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

echo === gate 1/3: test-codec-diagnostics-host ===
%ZIG% build test-codec-diagnostics-host --summary all
if errorlevel 1 (
  echo GATE 1 FAILED
  exit /b 1
)

echo === gate 2/3: test-qwen-vision-weights-host ===
%ZIG% build test-qwen-vision-weights-host --summary all
if errorlevel 1 (
  echo GATE 2 FAILED
  exit /b 1
)

echo === gate 3/3: check-native-cuda-host ===
%ZIG% build check-native-cuda-host -Dsm=121 -Dnvcc="%CUDA_PATH%\bin\nvcc.exe"
if errorlevel 1 (
  echo GATE 3 FAILED
  exit /b 1
)

echo GATES OK
exit /b 0
