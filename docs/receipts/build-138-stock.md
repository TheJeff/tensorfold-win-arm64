# Stock upstream TensorFold 1.3.8 — Windows ARM64 build receipt (the plan's go/no-go gate)

Checked 2026-12-03 on the reference box. Everything below is **measured on this machine**, not estimated.

| | |
| --- | --- |
| Target | tag `v1.3.8` → commit **`fb00ac31e`** (annotated tag object `v1.3.8` = `f4dd4e10b`), branch `win-arm64/v1.3.8` |
| Base | upstream `ashhart/TensorFold` `v1.3.8`, **stock** — no fork Bolt layer, no MiaAI patches, no `bolt.dll` |
| Build tree | `tensorfold/` submodule, `zig-out-v138-stock` (a new prefix; `zig-out-v127` and `zig-out-v126` untouched) |
| Toolchain | Zig **0.17.0** aarch64-windows, CUDA **13.4** (V13.4.59, build `cuda_13.4.r13.4/compiler.38657139_0`), MSVC 2022 BuildTools `vcvarsall.bat arm64` |
| Scripts | `scripts\build\build-138.bat`, `scripts\build\host-gates-138.bat` |
| Logs | `docs\receipts\build-138-stock.log`, `docs\receipts\host-gates-138-stock.log` |

## Verdict in one line

**Stock v1.3.8 builds and gates on Windows ARM64.** The server artifact and every install step
succeed after **two** local win-arm64 fixes, both confined to *auxiliary* tools — the engine server
itself needed no source change. That clears plan.md §6 gate 1 and unblocks Phases C–G.

## Build options verified before building (plan §4e / Phase B)

The three options and the `native` step all still exist in v1.3.8 — **no renames**:

| item | v1.3.8 status | where |
| --- | --- | --- |
| `-Dsm` | present (default `121`; help lists 80/86/89/120/121) | `zig/build/options.zig` `cuda()` |
| `-Dstrip` | present (default false) | `zig/build/options.zig` `cuda()` |
| `-Dnvcc` | present (path to nvcc or a wrapper) | `zig/build/options.zig` `cuda()` |
| `native` step | present — "tensorfold-native with the CUDA engines into zig-out/native/bin" | `zig/build/cuda.zig:256` `nativeServer()` |
| `install` step | present (default) | `zig build --help` |

Confirmed twice: by reading the source, and by `zig build --help` from the v1.3.8 tree (the help output
lists `-Dnvcc`, `-Dfatbins`, `-Dsm`, `-Dstrip`, `-Dnative-fp-decode` and the `native` step).

## Commands run

```bat
call "C:\Program Files (x86)\Microsoft Visual Studio\2022\BuildTools\VC\Auxiliary\Build\vcvarsall.bat" arm64
set "CUDA_PATH=C:\Program Files\NVIDIA GPU Computing Toolkit\CUDA\v13.4"
set "PATH=%CUDA_PATH%\bin;%PATH%"
cd /d C:\Projects\tensorfold-win-arm64\tensorfold
git rev-parse --abbrev-ref HEAD      :: win-arm64/v1.3.8
git log --oneline -1                 :: fb00ac31e (pre-fix tip)
nvcc --version                       :: V13.4.59
C:\Projects\tensorfold-win-arm64\tools\zig-aarch64-windows-0.17.0\zig.exe version   :: 0.17.0
C:\Projects\tensorfold-win-arm64\tools\zig-aarch64-windows-0.17.0\zig.exe build native install ^
  -Dsm=121 -Dstrip=true -Dnvcc="%CUDA_PATH%\bin\nvcc.exe" --prefix zig-out-v138-stock
```

`scripts\build\build-138.bat` runs exactly the above and logs to `docs\receipts\build-138-stock.log`.

## Build result

| attempt | outcome |
| --- | --- |
| 1 — stock `fb00ac31e`, no fixes | **264/269 steps succeeded, 2 failed.** `install` transitive failure: `tf-muse` (11 errors) and `tf-qwen3-asr` (1 error). The `tensorfold-native.exe` artifact itself **already linked** (75,475,456 bytes). |
| 2 — after the two fixes below | **BUILD OK, exit 0.** All install steps succeed; 17 binaries (+3 `.pdb`) under `zig-out-v138-stock/bin/`, the server at `zig-out-v138-stock/native/bin/tensorfold-native.exe`. |

The first failure text, verbatim (the two failing steps only):

```
install
+- install tf-qwen3-asr
   +- compile exe tf-qwen3-asr fast native 1 errors
...\lib\std\c.zig:11986:33: error: parameter of type 'void' not allowed in function with calling convention 'aarch64_aapcs_win'
    extern "c" fn clock_gettime(clk_id: clockid_t, tp: *timespec) c_int;
    referenced by: main: zig\tests\qwen3_asr_cuda.zig:111:26
error: 1 compilation errors

install
+- install tf-muse
   +- compile exe tf-muse fast native 11 errors
...\lib\std\c.zig:4535:23: error: root source file struct 'os.windows.ws2_32' has no member named 'pollfd'
zig\src\fabric\tp\bootstrap.zig:24:38: error: expected type '*anyopaque', found 'comptime_int'
zig\src\fabric\tp\fate.zig:46:27: error: expected type '*anyopaque', found 'comptime_int'
zig\src\fabric\tp\mailbox.zig:84:30: error: expected type '*anyopaque', found 'comptime_int'
zig\src\fabric\tp\sock.zig:116:72: error: struct 'os.windows.ws2_32.MSG' has no member named 'NOSIGNAL'
zig\src\fabric\verbs_abi.zig:63:22: error: root source file struct 'win_c' has no member named 'pthread_mutex_t'
error: 11 compilation errors
```

## Fix commits (local only on `win-arm64/v1.3.8`; not pushed)

| sha | one line |
| --- | --- |
| `fc0e5d182` | qwen3-asr: `tf-qwen3-asr` takes its timings from `Io.Clock`, not `std.c.clock_gettime` — `std.c.clockid_t` is `void` on Windows, so the extern fails `aarch64_aapcs_win` |
| `9df667266` | build: `tf-muse` is not installed on Windows — its TP fabric (`fabric/tp`, `verbs_abi`) is POSIX-only (`std.c` sockets, `std.posix`, `pthread_*`); the tool is gated like `h3_host.zig`'s targets, and `muse_spark` stays in the engine registry so the server still serves it |

Both are minimal and localised: **2 files, +16/−15**. `zig fmt --check` is clean on both files.
Nothing in the server, the CUDA kernels, the engine modules or `build.zig` needed changing.

Why this is a port fix and not a design problem: upstream's own Windows CI (`zig-windows` job in
`.github/workflows/no-gpu.yml`) runs `test`, `test-golden`, `fuzz-cortheon`, `test-pull-security` and
`compile-native-cuda-windows` — none of which install `tf-muse` or `tf-qwen3-asr`. `compile-native-cuda-windows`
type-checks the server only (empty kernel images, nothing emitted), and its own comment says
"POSIX-only code fails here". So stock v1.3.8 was never built with `zig build native install` on Windows;
these two tools are the gap that a full Windows install exposes, not a regression in the engine.

## Gate results

`scripts\build\host-gates-138.bat` — log `docs\receipts\host-gates-138-stock.log`:

| gate | step | result |
| --- | --- | --- |
| 1/3 | `zig build test-codec-diagnostics-host --summary all` | **12/12 tests passed**, 16/16 steps succeeded (v127 precedent was 12/12) |
| 2/3 | `zig build test-qwen-vision-weights-host --summary all` | **17 passed; 0 skipped; 0 failed** (upstream v1.3.8 now carries the ModelOpt quant tests that were Mia's patch 0001 on v1.2.7) |
| 3/3 | `zig build check-native-cuda-host -Dsm=121 -Dnvcc=...` | **OK** — the real native CUDA server type-checks |

`GATES OK`, exit 0.

## Artifact

| | |
| --- | --- |
| Path | `tensorfold\zig-out-v138-stock\native\bin\tensorfold-native.exe` |
| Size | **75,475,456 bytes (71.98 MiB)** |
| SHA-256 | `32303d997dbc1847e4af8dc7137743a49da93f991c86dbf0a1602d0c4bdf1358` |
| Version banner | `tensorfold-native 1.3.8` |
| Install tree | 330 MiB total; 17 binaries plus 3 `.pdb` files in `zig-out-v138-stock/bin/` (v127 had 11 — v1.3.8 adds `tf-idol`, `tf-idol-decode`, `tf-moss-image-{decoder,encoder,lora}`, `tf-qwen3-asr`, `tf-qwen3-asr-forced`) |
| `native\lib` | **absent in a stock build.** `tfgrammar.dll`, `turbojpeg.dll`, `libwebpdecoder.dll` and `pdfium.dll` come from their own steps (`zig build grammar`, `scripts\build\build-jpeg.bat`, `build-webp.bat`) — Phase D work, not part of this gate |

Rollback state intact: `zig-out-v127` (240 MiB) and `zig-out-v126` (232 MiB) untouched.

## Notes for the next phases

- The `-Dfixed-cpu` flag upstream's Windows CI uses was **not** passed here (it only matters for a shared
  build cache and is a no-op on aarch64 — `zig/build/fixed_cpu.zig` returns early unless the host is x86_64).
- `tf-muse` being skipped on Windows means the Muse Spark rank-1/follow dev tool has no Windows binary in
  this install. That is upstream's own boundary, not a port regression; the server still registers
  `muse_spark` (`zig/build/cuda_engines.zig:100`).
- Phase D still owes: `zig build grammar` (tfgrammar.dll), jpeg/webp decoder rebuilds against v1.3.8's pins,
  and the mia 0003 fp8-KV re-port. None of those were touched here.
- The build was run without a GPU and without starting any model server; only compiling happened.
