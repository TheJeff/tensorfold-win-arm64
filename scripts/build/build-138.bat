@echo off
setlocal
rem Stock upstream TensorFold v1.3.8 (tag v1.3.8, branch win-arm64/v1.3.8) for Windows ARM64
rem (sm_121). No fork patches, no mia patches, no bolt.dll: this is the go/no-go stock build
rem from plan.md Phase B. Installs to zig-out-v138-stock so the working v127 install
rem (zig-out-v127) and zig-out-v126 stay intact for A/B and rollback.
rem Receipt: docs/receipts/build-138-stock.md
rem Verified against v1.3.8 source: -Dsm, -Dstrip, -Dnvcc and the `native` step all exist
rem (zig/build/options.zig cuda(), zig/build/cuda.zig nativeServer()).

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
%ZIG% build native install -Dsm=121 -Dstrip=true -Dnvcc="%CUDA_PATH%\bin\nvcc.exe" --prefix zig-out-v138-stock
if errorlevel 1 (
  echo BUILD FAILED
  exit /b 1
)
echo BUILD OK
dir zig-out-v138-stock\native\bin\*.exe
rem A stock build installs no native\lib: tfgrammar.dll, turbojpeg.dll, libwebpdecoder.dll and pdfium.dll
rem arrive from their own steps (zig build grammar, scripts\build\build-jpeg.bat, build-webp.bat).
if exist zig-out-v138-stock\native\lib dir zig-out-v138-stock\native\lib\*
exit /b 0
