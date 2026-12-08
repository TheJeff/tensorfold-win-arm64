@echo off
setlocal
rem Build the Qwen4-35B-A3B vision engine (branch win-arm64/pr6590-qwen4v =
rem upstream PR stack b566fbeb4: #6422 shape set + #6544 MTP drafter + #6590
rem vision, on Flash Next CUDA) + Windows fixes (tf-muse, qwen3-asr Io.Clock).
rem Switch: -Dflashnext-qwen4-moe (serves the qwen4_moe shape).
rem Receipted upstream on a GB10 with RadixArk/Qwen4-35B-A3B-NVFP4@7d83fac3.
rem Installs to zig-out-qwen4v so v127 / v138 / v138-fitq stay intact.
rem Plan: docs/plan-qwen4-vision-2026-12-07.md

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
%ZIG% build native install -Doptimize=safe -Dsm=121 -Dnvcc="%CUDA_PATH%\bin\nvcc.exe" -Dflashnext-qwen4-moe=true --prefix zig-out-qwen4v
if errorlevel 1 (
  echo BUILD FAILED
  exit /b 1
)
echo BUILD OK
dir zig-out-qwen4v\native\bin\*.exe
rem tfgrammar.dll / turbojpeg / webp are built separately into this prefix
rem after a green native build (see port-138's build-grammar/jpeg/webp logs).
exit /b 0
