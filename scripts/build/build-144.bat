@echo off
setlocal
rem Windows ARM64 CUDA build of v1.4.4 for the Qwen4 MoE shape.
rem See tensorfold/docs/WINDOWS.md for the native install -Dsm form.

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
echo === nvcc ===
nvcc --version
echo === zig ===
"%ZIG%" version
echo === build ===
"%ZIG%" build native install -Doptimize=safe -Dsm=121 -Dnvcc="%CUDA_PATH%\bin\nvcc.exe" -Dflashnext-qwen4-moe=true --prefix zig-out-v144
if errorlevel 1 (
  echo BUILD FAILED
  exit /b 1
)
echo BUILD OK
dir zig-out-v144\native\bin\tensorfold-native.exe
exit /b 0
