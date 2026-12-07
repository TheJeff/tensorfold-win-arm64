@echo off
setlocal
rem Build tfgrammar.dll (structured output / required tool calls) for the FITQ engine
rem install (zig-out-v138-fitq, branch win-arm64/v138-fitq). Same xgrammar v0.2.8 pin as
rem build-grammar.bat; only --prefix differs -- without it the DLL lands in another
rem engine's tree and the fitq server keeps refusing tool calls (HTTP 400).
rem Receipt: docs/receipts/QWEN4-35B-A3B-FITQ-V138FITQ-SERVE.md.

call "C:\Program Files (x86)\Microsoft Visual Studio\2022\BuildTools\VC\Auxiliary\Build\vcvarsall.bat" arm64
if errorlevel 1 (
  echo VCVARSALL FAILED
  exit /b 1
)

set "ROOT=C:\Projects\tensorfold-win-arm64"
cd /d %ROOT%
if not exist "%ROOT%\xgrammar\.git" (
  git clone --branch v0.2.8 --recurse-submodules https://github.com/mlc-ai/xgrammar.git "%ROOT%\xgrammar"
  if errorlevel 1 (
    echo XGRAMMAR CLONE FAILED
    exit /b 1
  )
)

cd /d "%ROOT%\tensorfold"
"%ROOT%\tools\zig-aarch64-windows-0.17.0\zig.exe" build grammar -Dxgrammar="%ROOT%\xgrammar" --prefix zig-out-v138-fitq
if errorlevel 1 (
  echo GRAMMAR BUILD FAILED
  exit /b 1
)
echo GRAMMAR BUILD OK
dir "%ROOT%\tensorfold\zig-out-v138-fitq\native\lib\*.dll"
