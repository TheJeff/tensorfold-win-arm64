@echo off
setlocal
rem Build the aktor-lab qwen4-fitq engine (branch win-arm64/v138-fitq = aktor qwen4-fitq
rem @0892d1ae + Windows fixes 2411e88aa tf-muse guard, 45499cdbb Io.Clock) for sm_121.
rem Recipe matches the aktor-lab receipts: zig build native -Doptimize=safe -Dsm=121,
rem only the toolkit paths are this box's (CUDA 13.4 win-arm64, vcvarsall arm64).
rem Installs to zig-out-v138-fitq so v127/v138 stay intact for A/B and rollback.
rem Receipt: docs/receipts/BUILD-138-FITQ.md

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
%ZIG% build native install -Doptimize=safe -Dsm=121 -Dnvcc="%CUDA_PATH%\bin\nvcc.exe" --prefix zig-out-v138-fitq
if errorlevel 1 (
  echo BUILD FAILED
  exit /b 1
)
echo BUILD OK
dir zig-out-v138-fitq\native\bin\*.exe
rem Native lib (tfgrammar.dll etc.) is built separately: zig build grammar needs the
rem xgrammar checkout; first bring-up is text-only chat, so it is deferred.
exit /b 0
