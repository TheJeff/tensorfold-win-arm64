# qwen4_moe admission — win-arm64/v1.3.8 build + gates receipt (upstream 54c7d03af)

Checked 2026-12-04 on the reference box. Everything below is **measured on this machine**.

| | |
| --- | --- |
| Target | `win-arm64/v1.3.8` = the patched 138 tree at `fd228088c` + the 2 cherry-picks below |
| Build tree | `tensorfold/` submodule, `zig-out-v138` (rebuilt; `-stock`, `-v127`, `-v126` untouched) |
| Toolchain | Zig 0.17.0 aarch64-windows, CUDA 13.4 (V13.4.59), MSVC 2022 BuildTools `vcvarsall.bat arm64`, sm_121 |
| Scripts | `scripts\build\build-138-patched.bat` (unchanged, `--prefix zig-out-v138`), `scripts\build\host-gates-138-qwen4moe.bat` (new, copies host-gates-138.bat) |
| Logs | `docs\receipts\build-138-qwen4moe.log`, `docs\receipts\host-gates-138-qwen4moe.log` |

## Verdict in one line

**The official qwen4_moe model type is served as Flash Next.** `tensorfold-native info` on
`models/Qwen4-35B-A3B-NVFP4` (model_type `qwen4_moe`) now answers:

```
family: Qwen3.8 Flash Next (qwen4_exp)
format: modelopt mixed precision (FP8, MXFP8, NVFP4)
weights: 42.54 GiB (45681339297 bytes)
memory floor: 44.54 GiB (weights plus a 2.00 GiB runtime margin)
```

while `zig-out-v138-stock` and the live `zig-out-v127` still refuse it
(`no registered Zig family serves model_type qwen4_moe`), proving the delta is these commits.
42.54 GiB fits the 96 GiB N1X framebuffer with room for KV.

## Commits (local only on `win-arm64/v1.3.8`; not pushed)

| sha | upstream | one line |
| --- | --- | --- |
| `bac4f57f4` | `54c7d03af` | `port(138) qwen4_moe: serve the official qwen4_moe model type as Flash Next` — cherry-pick applied clean (only server/main.zig auto-merged; 8 files, +96/−7; no overlap with the mia 0003/0004 files) |
| `d4c7499ce` | `325c591d8` | `port(138) qwen4 dense: admit the released Qwen4 dense schema` — optional follow-up, applied clean (families/qwen4/* only, disjoint from the qwen4_moe pick) |

## Verification

- Host gates (3/3, `host-gates-138-qwen4moe.bat`, GATES OK): `test-codec-diagnostics-host`,
  `test-qwen-vision-weights-host` (17 passed, 0 skipped, 0 failed), `check-native-cuda-host`.
- `zig build test-checkpoint-config` — 2/2, incl. the new canonicalModelType mapping test.
- `zig build test-tfq3-host` — 37/39 pass, 1 skip, 1 fail: `KR135.15 staging rejects nested and
  symlinked source/output containment` is **environmental, pre-existing**: it fails identically
  at `fd228088c` in this tree (Windows realpath resolves `links/link/..` to `links` here, and
  symlink creation succeeds in this directory), while the same commits skip/pass in a fresh
  worktree. Not one of the three gates; unrelated to qwen4_moe.
- `zig build test-qwen4-host` — 14/14 steps (dense-schema admission).
- mia 0005 video wiring (`fcedfdeca`, v1.2.7) **deferred**: `git apply` fails on
  `families/flashnext/cuda_images.zig` and `vision/qwen_cuda_media.zig` (v1.2.7 contexts vs
  the churned v1.3.8 files); 3-way apply also conflicts. Vision wiring does not block
  qwen4_moe serving (the model's `qwen4_moe_vision` tensors stay unread, as on main).
- Build: `BUILD OK`, exe 75,730,944 bytes at 2026-12-04 09:47 (previous: 75,727,872 at Dec 3
  17:39, stale — pre-review-commit). `native/lib` DLLs (tfgrammar, turbojpeg, libwebpdecoder,
  libsharpyuv) preserved from the Dec 3 builds.
