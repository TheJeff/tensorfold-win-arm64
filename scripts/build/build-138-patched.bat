@echo off
setlocal
rem Upstream TensorFold v1.3.8 + the surviving mia patches (mia 0003 Flash-Next --kv-cache fp8)
rem for Windows ARM64 (sm_121). Same flags as build-138.bat, installing to zig-out-v138 so
rem zig-out-v138-stock, zig-out-v127 and zig-out-v126 stay intact for A/B and rollback.
rem Receipt: docs\receipts\build-138-patched.md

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
echo === nvcc ===
nvcc --version
echo === zig ===
%ZIG% version
echo === build ===
%ZIG% build native install -Dsm=121 -Dstrip=true -Dnvcc="%CUDA_PATH%\bin\nvcc.exe" --prefix zig-out-v138
if errorlevel 1 (
  echo BUILD FAILED
  exit /b 1
)
echo BUILD OK
dir zig-out-v138\native\bin\*.exe
if exist zig-out-v138\native\lib dir zig-out-v138\native\lib\*
exit /b 0
