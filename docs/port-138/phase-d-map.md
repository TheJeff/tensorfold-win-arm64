# Phase D port map — re-applying the surviving fork patches onto upstream v1.3.8

**Author:** T3 (read-only analysis) · **Date:** 2026-12-03
**Engine repo:** `C:\Projects\tensorfold-win-arm64\tensorfold`
**Old fork:** `win-arm64/v1.2.7` @ `ffef98102` (base `93a2e93e` = v1.2.7 + mia 0001–0005)
**New base:** tag `v1.3.8` = `f4dd4e10b` (checked-out commit `fb00ac31e`, branch `win-arm64/v1.3.8`)
**Patch sources:** `C:\Projects\tensorfold-win-arm64\local-patches\mia-v1.2.7\` and `local-patches\0001-grammar-dll-windows.patch`

All `apply --check` / `apply --reject` runs were done in a **throwaway git worktree** at
`C:\Projects\tmp-t3-wt` (detached at `v1.3.8`), created with `git worktree add` and removed at the end.
The main working tree was never checked out, stashed or reset; every other fact came from
`git show <ref>:<path>`, `git diff`, `git grep` and `git log`.

**Line numbers below are v1.3.8 (`fb00ac31e`) unless stated otherwise.** The implementer must re-read the
anchor region before editing — the file is live (another agent is building in that tree).

> **Drift note (checked at hand-off):** while this map was being written, T1 landed 2 build commits on
> `win-arm64/v1.3.8` (`9df667266` tf-muse/Windows, `fc0e5d182` qwen3-asr clock). `git diff --numstat
> fb00ac31e HEAD -- zig/src/families/flashnext/ zig/build/` shows **only `zig/build/cuda.zig` (3/1)**
> moved. Every flashnext source anchor in this map is therefore still accurate; re-verify
> `zig/build/cuda.zig` only if a fatbin/`native` step edit is needed.

---

## 1. mia 0003 — Flash-Next `--kv-cache fp8`

### 1.0 Verdict up front

| question | answer |
|---|---|
| Does upstream v1.3.8 have fp8 KV for Flash-Next? | **No.** `git grep kv8 v1.3.8 -- zig/src/families/flashnext/` = **zero hits**. |
| Is `--kv-cache fp8` even reachable for Flash-Next today? | **No — it is refused by name.** `zig/src/native/cuda_refusal.zig:159` refuses `o.kv8` for any family whose `Options` lacks a `kv8` field, and Flash-Next's `Options` (`zig/src/families/flashnext/cuda_lanes.zig:63`) has none. |
| Is the CLI plumbing already there? | **Yes, fully.** `zig/src/server/cli.zig:106` (`--kv-cache` choices bf16/fp8), `cli.zig:434` (`o.kv8 = eql(args.kv_cache,"fp8")`), `zig/src/native/cuda_options.zig:57` (`if (@hasField(F.Options,"kv8")) opts.kv8 = o.kv8`), `zig/src/core/engine_api.zig:303` (`kv8: bool`). Only the family field + engine work is missing. |
| Does the kernel file still match? | **Yes.** `git diff --numstat 93a2e93e v1.3.8 -- zig/kernels/cuda/flashnext_attn.cu` is **empty** — `flashnext_attn.cu` is byte-identical. All 12 of its hunks (189 added lines) apply **clean**. |
| Whole-patch `apply --check` on v1.3.8 | **fails**, 9 files with rejected hunks (below). 19 of the 28 files apply clean (many with offsets). |

`e4m3`/`fp8` hits inside `families/flashnext/` are all *weight/quantisation* code
(`cuda_config.zig:528 kv_cache_quant_algo` is a **checkpoint-config validation**, not a cache format;
`cuda_fp8_experts_load.zig`, `cuda_ple_fp8.zig`, `cuda_batch_kernels.zig:83-84 Fp8Experts` are MTP-head
weights). None of them touch the KV cache layout.

### 1.1 File-by-file

Legend: **CLEAN** = `git apply --check` accepts it as-is in a v1.3.8 worktree.
**HAND** = rejected hunk; the v1.3.8 location to hand-port it into is given.
`patch hunk` = the hunk header inside `0003-kv-cache-fp8.patch` (old-base line numbers).

| file | patch size | status on v1.3.8 | notes |
|---|---|---|---|
| `zig/src/families/flashnext/cuda_kv.zig` | +414, **new file** | **CLEAN** (verbatim new file) | No upstream file of that name exists. Its deps are all still present: `cuda_prompt_wt.zig` (`head_dim` :26, `index_dim` :28, `half` :29, `kv_heads` :25), `Heads.kvRow` (`cuda_heads.zig:43`). Drop the file in unchanged. |
| `zig/kernels/cuda/flashnext_attn.cu` | +189 (12 hunks) | **CLEAN** (all 12) | File unchanged base→v1.3.8. Adds `fn_attn_prep_kv8`, `fn_attn_prep_media_kv8`, `fn_attn_chunks_kv8`, `fn_attn_fused_kv8`. Fatbin catalog entry already exists: `zig/build/cuda_kernels.zig:73` (`flashnext_attn`), so no build-graph change is needed for the kernels. |
| `zig/src/families/flashnext/cuda_glue.zig` | +51 (4 hunks) | **CLEAN** (all 4) | Adds the 4 `Fns` fields, their `g.attn.function(...)` loads, two `allowDynamicShared` calls and `attnPrepKv8`/`attnChunksKv8`/`attnFusedKv8`. v1.3.8 churn on this file is 3/3 only — the helpers it uses (`tile_head_dim` :9, `tile_heads` :10, `oneSmem()` :16, `wt.nch`/`wt.dense_nch`/`wt.index_idw`) are unchanged. |
| `zig/src/families/flashnext/cuda_launch.zig` | +25 (2 hunks) | **CLEAN** (both) | Hunk 1 adds `pub const kv_format`, `pub const snap`, `pub const lanes_load` exports → v1.3.8 `cuda_launch.zig:39-41` (v1.3.8 has no such exports; `flashnext.kv_format` / `flashnext.snap` / `flashnext.lanes_load` in the tests **depend on this**). Hunk 2 adds the three `Tri.*Kv8` wrappers after `attnMerge`/`fusedAttentionOwned` region (~`:329`). |
| `zig/src/families/flashnext/cuda_media.zig` | +14 (3 hunks) | **CLEAN** (all 3) | Adds `prep8` to `State`/`View` and `View.attnKv8`. v1.3.8 `cuda_media.zig:15-19` `State`, `:22-27` `View` — same shape. |
| `zig/src/families/flashnext/cuda_snap.zig` | +104 (11 hunks) | **CLEAN** (all 11, offsets +3) | Adds `Kv` import, `keyRow`/`valueRow`, `attnBytes(..,kv)`, `bytesKv`, `Snap.kv`/`head_kv`, `layout.tail(n,kv)`, `Order`/`orderKv`, `prepare(..,kv,head_kv)`, `save`/`restore` format checks. v1.3.8 churn on this file is 3/0 (only adds `pub const ladder = .{ .tokens = 8192, .most = 4 }` at `:18`) — that is why it still applies. **Its call sites do not all match** (see cuda_disk/cuda_lanes_snap below). |
| `zig/src/families/flashnext/cuda_seq_bytes.zig` | +21 (2 hunks) | **CLEAN** (both) | Adds `seqBytesFor` after `seqBytes` (v1.3.8 `:44`) plus a test. v1.3.8's `kvBytes` is at `:25`. |
| `zig/src/families/flashnext/cuda_seq_parts.zig` | +7 (1 hunk) | **CLEAN** | `newSeqIn` at v1.3.8 `:36`; the hunk adds `.kv = e.kv`, the `.fp8 and !heads.eql(.full)` refusal and the two fp8-sized `zeros` at `:67-68`. |
| `zig/src/families/flashnext/cuda_batch_state.zig` | +2 (1 hunk) | **CLEAN** | Adds `kv: @import("cuda_kv.zig").Kv = .bf16` to `SeqState` (v1.3.8 `SeqState` ends at `:538`, `pg` field `:537`). |
| `zig/src/families/flashnext/cuda_batch_lanes.zig` | +3 (1 hunk) | **CLEAN** | The lanes-ahead gate gets `or l.seq.kv != .bf16` (v1.3.8 gate body `:70-77`). |
| `zig/src/families/flashnext/cuda_batch_marks.zig` | +2 (1 hunk) | **CLEAN** | `snap_at.tail(m.at)` → `snap_at.tail(m.at, p.seq.kv)` (v1.3.8 `:23`). |
| `zig/src/families/flashnext/cuda_mtp.zig` | +1 (1 hunk) | **CLEAN** | Re-exports `headFormat` (v1.3.8 `:438` region — `Draft` re-export is `:437`). |
| `zig/src/families/flashnext/cuda_mtp_ops.zig` | +4 (2 hunks) | **CLEAN** (offsets +11/+42) | Adds `.kv = d.kv` to the two `batch.Lane` literals (v1.3.8 `:61` headLane, `:188` Ops.run). |
| `zig/src/families/flashnext/cuda_lanes_explain.zig` | +1 (1 hunk) | **CLEAN** | `error.Fp8KvUnsupported => "..."` (v1.3.8 `explain` switch `:26-33`). |
| `zig/src/families/flashnext/cuda_paging_batch_test.zig` | +10 (1 hunk) | **CLEAN** | Three fake `*Kv8` stubs returning `error.KvCachePaged` (v1.3.8 `Fake` stubs at `:48`, `:58`, `:65`). |
| `zig/src/families/flashnext/cuda_images.zig` | +6 (2 hunks) | **HAND (hunk 2)** | Hunk 1 (`prep8: ?cuda.Function = null` in `Vision`) **applies clean** at v1.3.8 `:26`. Hunk 2 (`state`/`receive` literals) fails: v1.3.8 `state` takes an extra `from: usize` arg (`cuda_images.zig:72`) and `receive` is at `:75`; the literal also needs `.prep8 = v.prep8`. Hand-add `, .prep8 = v.prep8` to both literals (`:73` and `:77`). |
| `zig/src/families/flashnext/cuda_lanes_load.zig` | +26 (5 hunks) | **HAND (hunk 2 only)** | Hunks 1, 3, 4, 5 apply clean: the `Fp8KvUnsupported` refusal lands at `:47` (v1.3.8's own guard line is `:46`), `if (o.kv8) own.vision.?.prep8 = ...` at `:89` (vision load `:85`), the `kv`/`seqBytesFor`/`Draft.bytesKv`/`visionStreamBytes` rewrite of the memory plan at `:125-135`, and the new `streamBytes`/`visionStreamBytes` helpers at EOF (`:172`). **Hunk 2 rejected:** `own.engine.kv = if (o.kv8) .fp8 else .bf16;` must go immediately after `own.engine.chunk = chunk;` at **`cuda_lanes_load.zig:75`**. Also note v1.3.8 added `facts.draft_kv = ...` at `:141` which the fork's patch does not touch — leave it (it stays bf16-labelled; a cosmetic inaccuracy only). |
| `zig/src/families/flashnext/cuda_lanes.zig` | +11 (2 hunks) | **HAND (both)** | Hunk 1 rejected: v1.3.8's `Options` line is at **`cuda_lanes.zig:63`** and is unchanged, but the *context* above it differs (`warm_quiet` at `:61` vs the fork's ordering) — add `kv8: bool = false` to that struct literal, and add the `headKv(self, cap)` helper (uses `self.context`, `mtp.max_rows` `cuda_mtp.zig:86`, `prompt.max_tokens` `cuda_prompt.zig:88`, `self.head.?.ids.len`, `self.engine.chunk`, `self.engine.heads`, `mtp.headFormat`). Hunk 2 rejected: the `mtp.Draft.initParts`/`init` calls are at **`cuda_lanes.zig:309-310`** (v1.3.8 added `l.seq.untaught`/`errdefer` lines around `:303-308`) — rewrite them as `initPartsKv(..., headKv(self, cap))` / `initKv(...)`. |
| `zig/src/families/flashnext/cuda_batch.zig` | +18 (2 hunks) | **HAND (both)** | This is the biggest relocation. In v1.3.8 the rope/KV-write/pool prep was **split out of `cuda_batch.zig`** into `zig/src/families/flashnext/cuda_batch_cache.zig` (`rows` at `:13`, `block` at `:22`) and is reached from `cuda_batch.zig:343 attnBlockCache` and `:387 attnRowsCache`. So: (a) the prep hunk belongs in **`cuda_batch_cache.zig:17-18`** — add `const fp8 = self.seq.kv == .fp8;` and branch to `m.attnKv8(...)` / `self.tri.attnPrepKv8(...)` there (the `pooled`/`qsaPool` line stays bf16); (b) the chunks/fused hunks belong in **`cuda_batch.zig:429-434`** (`attnChunks` at `:430`, `attnFused` at `:434`) and need the same `const fp8 = self.seq.kv == .fp8;` declared in `attnRows` (v1.3.8 `:391`) because `fp8` is no longer in scope where the fork assumed it. If the implementer applies the patch blind, `fp8` is undefined at `:430`/`:437` — the file compiles only after this. |
| `zig/src/families/flashnext/cuda_disk.zig` | +11 (3 hunks) | **HAND (all 3)** | Highest-risk file (upstream churn **56/139**). v1.3.8 replaced `Kept(F)` with `View(F)` (`:36`), `const Words` moved **into** the View struct (`:41`), `blank` is now `pub fn blank(c: *Target, at: u32) !*State` (`:88`), `whole` is `pub fn whole(c: *const Target, st: *const State) bool` (`:97`), and a new `policy_domain = "flash-cuda-policy-v1"` (`:107`) / `policy(target) [13]u64` (`:108`) exists. Hand-port: (1) `fn kvOf(...)` after `const words = 32;` at **`cuda_disk.zig:11-12`**; (2) `if (kvOf(c.engine) != .bf16) return error.KvFormat;` as the first line of `View.blank` at **`:89`**; (3) `and st.kv == .bf16` on the `return` of `View.whole` at **`:98`**. `snap.Snap` gains `kv`/`head_kv` from the cuda_snap hunk, so (3) type-checks. Also check `zig/src/native/cuda_disk.zig:62` (`kept.blank(...)`) tolerates `error.KvFormat` — in the fork it does (fp8 states simply stay in memory). |
| `zig/src/families/flashnext/cuda_mtp_draft.zig` | +68 (7 hunks) | **HAND (hunks 4–7)** | Hunks 1–3 apply clean (`kv_format` import `:11`, `headFormat` at `:48`, `Draft.kv` field `:83`). Hunks 4–7 rejected because v1.3.8 rewrote `Draft.bytes`/`init`/`initParts`: `bytes` at **`:142`** (`const l = Layout.of(h);` and `@max(rows, l.rows)` — not the fork's `max_rows`), `init` at **`:179`** (`const l: Layout = .of(h); ... .rows_cap = @max(rows, l.rows), .layout = l`), `initParts` at **`:227`**. Hand-rewrite those three into `bytesKv`/`initKv`/`initPartsKv` against the v1.3.8 bodies, and append the fp8-bytes test at EOF (`:439`). Do **not** restore the fork's `@max(rows, max_rows)`/`.spare` literal — keep v1.3.8's `l.rows`/`l` form. |
| `zig/src/families/flashnext/cuda_prompt.zig` | +18 (8 hunks) | **HAND (hunk 3)** | Hunks 1,2,4,5,6,7,8 apply clean (`kv_format` import `:12`, `seqBytesFor` `:93`, `e.kv = .bf16` in initRank, `.kv = e.kv` in `newSeqOn` `:331`, the fp8 alloc + `KvCacheFp8Unsupported` at `:339-341`, `Seq.kv` field `:516`-region, `.kv = s.kv` in `view` `:520`, `_ = kv_format`). **Hunk 3 rejected:** the `Engine.kv` field must be hand-added after `taught_rows: u64 = 0,` at **`cuda_prompt.zig:133`** (before `widths:` at `:135`). |
| `zig/src/native/cuda.zig` | +1 (1 hunk) | **HAND** | Add `_ = @import("cuda_flashnext_kv8_test.zig");` into the anonymous `test {` block at **`native/cuda.zig:559`** (v1.3.8 reordered it: `cuda_health_test`, `cuda_ceiling_test`, `cuda_vision_offer`, `cuda_ledger`, …). |
| `zig/src/native/cuda_flashnext_kv8_test.zig` | +93, **new file** | **CLEAN** (verbatim) | Deps all present: `flashnext.native` (`model_type` `cuda_lanes.zig:27`), `cuda_refusal.family`, `cuda_options.set` (`:6`, `:57`), `cuda_memory.admit` (`:196`), `engine_api.Open.kv8` (`:303`). It needs the `flashnext.kv_format` / `flashnext.snap` / `flashnext.lanes_load` exports from the cuda_launch hunk — so apply that first. |
| `zig/tests/cuda/flashnext_kv8_tests.zig` | +194, **new file** | **CLEAN** (verbatim) | Rig deps present in v1.3.8: `flashnext_rig.zig` (`Rig.dev` `:53`, `out` `:60`, `back` `:67`, `bfs` `:76`, `f32s` `:83`, `sameRows` `:104`, `bf16` `:6`) and `check.pass` (`check.zig:21`). |
| `zig/tests/cuda/main.zig` | +3 (3 hunks) | **HAND (hunks 2–3)** | Hunk 1 applies (import list near `:99`). Hunk 2 (the `usage` doc line) **rejected** — v1.3.8 moved the usage text to **`zig/tests/cuda/main_usage.zig`** (`main.zig:118` is `const usage = @import("main_usage.zig").usage;`). Add the `flashnext-kv8` line to `main_usage.zig` near `:39` (`flashnext-pages`). Hunk 3 (dispatch) rejected: v1.3.8's dispatch is `main.zig:244-247` with a `flashnext-readout-*` prefix chain — add `if (eql(cmd,"flashnext-kv8")) return flashnext_kv8_tests.run(gpu);` after `:246`. |
| `docs/recipes/flash-next-cuda.md` | +9 (1 hunk) | **CLEAN** (offset +18) | Recipe paragraph lands at ~`:97`. |
| `zig/src/families/flashnext/cuda_lanes_snap.zig` | +5 (2 hunks) | **CLEAN** (both) | `snap.prepare(..., heads, kv, draft_kv)` at `:29` and `snap.bytesKv(...)` at `:61` — both apply, because the patch rewrites the only two call sites. |

### 1.2 The fp8-KV + disk-snapshot caveat on v1.3.8 — status: **still needed, and the region churned hardest**

The fork's caveat is: *the disk tier stores bf16 rows only, so `--kv-cache fp8` states stay in memory*.
It was implemented in two places, and **neither survives on v1.3.8**:

1. `cuda_disk.zig` `blank()` → `error.KvFormat`, and `whole()` → `and st.kv == .bf16`.
   On v1.3.8 this file churned **56 added / 139 removed**: `Kept(F)` → `View(F)`, `Words` moved into the
   struct, `blank`/`whole` changed signature and `*anyopaque` → typed `*Target`/`*State`, and a new
   `policy_domain`/`policy()` key exists. All three hunks are rejected (see §1.1) — the guard has to be
   re-expressed against `View.blank` (`:88`) and `View.whole` (`:97`).
2. `cuda_snap.zig` `Snap.kv`/`head_kv` + `save`/`restore`'s `error.KvFormat` mismatch checks.
   That file churned only **3/0** upstream (it gained `pub const ladder = .{ .tokens = 8192, .most = 4 }`
   at `:18`), so the fork's 11 hunks apply clean and the `Snap` fields come back.

**Additional v1.3.8 complication the fork never had to face:** `snap.ladder` (`cuda_snap.zig:18`) means
kept states are now kept on an 8,192-token ladder with up to 4 per history mark. A memory-only fp8 engine
must therefore be refused (or silently skipped) on *every rung*, not just at an arbitrary mark. The
`blank()` → `error.KvFormat` gate is the right place, but it now fires on the ladder path in
`zig/src/native/cuda_disk.zig:62` and in `cuda_lanes_snap.zig`'s in-pass marks — **verify both paths on a
real fp8 serve** (Phase E) before trusting `--prompt-cache-gib` under fp8. Expect: fp8 + prompt cache
degrades to "no disk tier" rather than erroring out; confirm that is what the OOM plan P0#1 wants.

**Also re-verify (not carried by any patch):** `cuda_lanes_load.zig:141` sets
`facts.draft_kv = .{ .bytes = 2 * kvBytes(window,.full), .dtype = .bf16, ... }` — under fp8 the head cache
may be bf16 *by design* (`headFormat`), so this stays correct for the common case but over-reports when
`TF_FLASHNEXT_HEAD_KV=fp8`. Cosmetic; note it for the receipt.

---

## 2. mia 0004 — MXFP8 prompt rows on a relaxed 128×128 tile

### 2.1 Diff against upstream `9adc6e0c3` — verdict: **DIFFERENT, complementary, no overlap**

`9adc6e0c3` ("qmmf: opt-in half-column tiles for FP4, FP8 and FP8G on many-SM GPUs", ashhart, 2026-11-22)
is an ancestor of `v1.3.8` and changes: `docs/environment.md`, `zig/kernels/cuda/qmmf.cu` (+12),
`zig/src/cuda/qmmf.zig` (+13/−6), `zig/src/cuda/qmmf_half.zig` (+116 new), `zig/src/cuda/root.zig` (+2),
`zig/src/platform/environment.zig` (+1), `environment_test.zig` (+3).

| | upstream `9adc6e0c3` | fork mia 0004 |
|---|---|---|
| knob | `TF_QMMF_HALF_BN=1` (default **off**) | `TF_FLASHNEXT_PROMPT_MX128=N` (default **1024** → on for MXFP8 ≥1024 cols) |
| tile | the **32-column** half tile, n8 tiles 0–3 / 4–7, for FP4/FP8/FP8G, 16-row block | a **128×128** (and 64×64 short-call) MXFP8 **prompt** tile |
| arithmetic | same mma chain, columns split, scale order and cluster sum preserved | **different bits**: e4m3 code × UE8M0 scale formed in bf16, one fp32 chain over K, no K slices (`tf_common::fp8pair_unit`) |
| where | generic `qmmf_kernel` dispatch (`Lane.matmul`, `half_below` threshold, GB10 48 SMs → `96`) | `Kernels.nativeMatmulFor(prompt,…)` only, from `cuda_tiles.matmul(...,prompt)` / `cuda_zero_slice.lane(...,prompt)` |
| scope | decode + prompt | prompt passes only |

**The fork's patch contains none of upstream's work** — `git show win-arm64/v1.2.7:zig/kernels/cuda/qmmf.cu`
has **zero** `HALF_N` occurrences, and the fork's `qmmf.zig` has **zero** `half_n`/`qmmf_half` references
(the fork branched at `93a2e93e`, before `9adc6e0c3`). Conversely v1.3.8 has **no** `prompt_mx`/`TF_PROMPT_MX`
at all.

**So: not equivalent, not overlapping, not superseded. Re-port it, merged with what upstream now has.**

Recommendation: **re-port**, but treat it as *optional for parity* and gate it in Phase E:
- Ship with `TF_FLASHNEXT_PROMPT_MX128=0` for the first A/B run so the prompt path is upstream-exact; then
  enable and bench (`ab-138`) against the v127 receipt. The fork's own docs say the tile's bits differ
  from the exact kernels, so reply drift is *expected* and must be accepted or rejected on quality/perf,
  not byte equality.
- The two optimizations compose (different call sites): upstream's `TF_QMMF_HALF_BN` affects decode/16-row
  tiles, the fork's tile affects prompt MXFP8 ≥1024 columns. On GB10 (48 SMs) both are plausibly wins;
  measure them separately.

### 2.2 Apply status of 0004 on v1.3.8

| file | status | destination |
|---|---|---|
| `zig/kernels/cuda/qmmf.cu` | **CLEAN** | fork's `prompt_mx_body` + `TF_PROMPT_MX(...)` block goes after the BF16_K32/reduce section (v1.3.8 `:243-245`), i.e. *below* upstream's `HALF_N` macros at `:248-258`. Both coexist. |
| `zig/src/cuda/qmmf.zig` | **HAND (hunk 2 of 5)** | Hunks 1,3,4,5 apply (`prompt_mx_shared`/`prompt_mx64_shared`/`prompt_mx_small_rows` after `prompt_k32_shared` `:161`; `loadPromptMx` after `loadPrompt` `:242`; `takesPromptMx`/`matmulPromptMx`/`matmulPromptMxTile` before `matmulOut` `:296`; the shared-bytes test). **Hunk 2 rejected:** the `Lane` fields must be hand-added to the v1.3.8 `Lane` struct at **`qmmf.zig:197-199`** — v1.3.8 now has `half_n` (`:188`), `half_below` (`:189`), `pdl` (`:200`), so insert `prompt_mx`/`prompt_mx_min` after `prompt_sms: usize = 0` (`:197`) and keep `clusters`/`pdl`. |
| `zig/src/families/flashnext/cuda_batch_kernels.zig` | **HAND (all 4)** | v1.3.8 `Forms` gained `readout_fused: bool = true` (`:41`) and `resolve()` fills it (`:53`); `loadPrompt` is now gated by `TF_FLASHNEXT_PROMPT_BF16` at `:137-138`; `nativeMatmul` is at `:166`. Hand-add: `mx_min_n: usize = 1024` + `cuda_prompt_knobs.mx128MinN()` to `Forms`/`resolve()`, `try k.native_lane.loadPromptMx(k.forms.mx_min_n);` after `:138`, and `nativeMatmulFor` after `:167`. |
| `zig/src/families/flashnext/cuda_batch.zig` | **CLEAN** | `self.hooks.prompt` exists in v1.3.8 (`cuda_batch_state.zig:151`), so the `zs.lane(...,self.hooks.prompt)` / `tiles.matmul(...,self.hooks.prompt)` rewrite applies at `:129-133`. |
| `zig/src/families/flashnext/cuda_tiles.zig` | **CLEAN** | adds the `prompt` parameter + `nativeMatmulFor` (v1.3.8 `matmul` `:36`). |
| `zig/src/families/flashnext/cuda_zero_slice.zig` | **CLEAN** | adds `prompt` to `lane` (v1.3.8 `:14`). |
| `zig/src/families/flashnext/cuda_disk.zig` | **CLEAN** | `grids.update(&f.mx_min_n)` in `policyOf` — lands in v1.3.8's `policyOf` (churned file, but the anchor `grids.update(...prompt_sms)` survives). |
| `zig/src/families/flashnext/cuda_prompt_knobs.zig` | **CLEAN** (new file) | — |
| `zig/src/native/cuda_disk_policy_test.zig` | **HAND (all 3)** | v1.3.8's `Forms` literal now includes `.readout_fused` (`:234`); the env-name list is at `:221`. Hand-add `mx_min_n = 0` + the `TF_FLASHNEXT_PROMPT_MX128` name and `.mx_min_n = 0` to the `expectEqualDeep` literal. |
| `zig/tests/cuda/main.zig` | **HAND (both)** | usage line → `zig/tests/cuda/main_usage.zig` (add a `qmmf-prompt-mx` line near `:159`); dispatch → `main.zig:244-247` region. |
| `zig/tests/cuda/qmmf_prompt_mx_tests.zig` | **CLEAN** (new file) | — |

**Ordering warning:** 0003 and 0004 both touch `cuda_batch.zig`, `cuda_disk.zig`, `tests/cuda/main.zig`.
Apply 0003 first (it is the larger, and its `cuda_batch.zig` hunks are the ones that need relocating),
then 0004. Both must be re-anchored against the *current* file after the first lands.

---

## 3. Grammar — `zig build grammar` and `0001-grammar-dll-windows.patch`

### 3.1 v1.3.8 has the step, and it is better than the patch

`zig/build/grammar.zig` exists on v1.3.8 and is wired into `build.zig:15` + `:312`:

- `zig/build/grammar.zig:16` — `b.step("grammar", "libtfgrammar (structured output) from an xgrammar v0.2.8 checkout: -Dxgrammar=DIR")`.
- `:22` — fails with the clone hint when `-Dxgrammar` is absent.
- `:28` — refuses a checkout whose `git describe --tags --exact-match` is not `v0.2.8`.
- `:34` + `:61-62` — `installNative` installs the library to **`native/lib`** on the *native* target, for
  **every OS** (`.windows => "tfgrammar.dll"` in `overlay()` at `:130-135`).
- `:71-72` — `hostTests` proves the install lands beside the server on `.windows` too
  (`test-grammar-install-host`).
- `:5-8` — pin/clone come from `zig/src/platform/grammar_library.zig:2-3` = `v0.2.8` / the exact clone line.

**`0001-grammar-dll-windows.patch` is already upstream — twice over.**

| patch hunk | v1.3.8 state |
|---|---|
| `zig/src/core/lanes/grammar.zig:51` (`pub const library = if (.macos) … else "libtfgrammar.so"`) | **Already there**, in a better form: `grammar.zig:71-75` is a `switch (builtin.os.tag)` with `.windows => "tfgrammar.dll"`. |
| `zig/src/platform/optional_libraries.zig:34` (`item(.grammar, …)`) | **Already there**: `:42` is `if (mac) &.{"libtfgrammar.dylib"} else if (win) &.{"tfgrammar.dll"} else &.{"libtfgrammar.so"}`. |

Verified mechanically in the temp worktree:
`git apply --check 0001-grammar-dll-windows.patch` → **fails** ("patch does not apply" on both files),
and `git apply --check --reverse` → **also fails** — i.e. the patch is neither forward- nor
backward-applicable because the text it wants is *already* the upstream text, just rewritten.
`git diff --numstat 93a2e93e v1.3.8 -- zig/src/platform/optional_libraries.zig` = **empty**,
`-- zig/src/core/lanes/grammar.zig` = `20 10` (the switch rewrite).

**Verdict: DROP the patch.** Use `zig build grammar -Dxgrammar=DIR --prefix zig-out-v138`.

### 3.2 `scripts/build/build-grammar.bat` — needs one edit

The script is correct in substance (it clones `v0.2.8`, passes `-Dxgrammar`, and already documents why
`--prefix` is mandatory) but it targets the **old** install:

- `scripts/build/build-grammar.bat` hardcodes `--prefix zig-out-v126` and then lists
  `zig-out-v126\native\lib\*.dll`. Change both to `zig-out-v138` (and keep a `GRAMMAR_PREFIX` override).
- The superproject's `xgrammar` submodule is at `97787376` = tag `v0.2.8`, which satisfies
  `git describe --tags --exact-match` in `zig/build/grammar.zig:100`. No clone needed on this box.
- `xgrammar` pin (`v0.2.8`) is unchanged between v1.2.7 and v1.3.8 — no version work.
- Expect the built DLL to be **`native/lib/tfgrammar.dll`** (the overlay name at `:132`), which matches
  what `optional_libraries.zig:42` and `core/lanes/grammar.zig:73` now look for. The fork's
  `zig-out-v127\native\lib\tfgrammar.dll` is already the same artifact, so a straight copy also works as a
  stopgap.

Difficulty: **trivial** (one `--prefix` edit + run). No patch to carry.

---

## 4. Multimedia pins — libjpeg-turbo / libwebp / FFmpeg

| pin | v1.2.7 fork (and `93a2e93e`) | v1.3.8 | moved? |
|---|---|---|---|
| libjpeg-turbo | `3.1.4.1` — `zig/src/core/picture/jpeg.zig:11` `pub const pinned`; DLL name `turbojpeg.dll` at `:20` | `3.1.4.1` — same file, same lines (`jpeg.zig:11`, `:20`) | **No** |
| libwebp | `1.6.0` (`0x010600`) — `zig/src/core/picture/webp.zig:10`; **no Windows name**: `:20` is `if (.macos) "libwebpdecoder.3.dylib" else "libwebpdecoder.so.3"` | `1.6.0` — identical, including the missing Windows name at `:20` | **No** |
| FFmpeg | `9.0.2` — `zig/build/video.zig:6` `pub const pinned` | `9.0.2` — same (`video.zig:6`) | **No** |

The only diffs upstream in those files are 1-line env-lookup rewrites, not version changes:
`jpeg.zig:63-64` `std.c.getenv` → `(platform.environment.Process{}).get`, and `webp.zig:44-45`
`std.c.getenv` → `(@import("sys").environment.Process{}).get`. Neither changes the pin, the accepted
version string, or the searched file names.

**Do `build-jpeg.bat` / `build-webp.bat` need changes? — only the install target.**

- `scripts/build/build-jpeg.bat`: `TJ_VER=3.1.4.1` correct; its `findstr "libjpeg-turbo version %TJ_VER%"`
  gate is still exactly what `jpeg.zig` checks (`:115` `versionOf(bytes) != null and eql(...,pinned)`).
  The only needed edit is `LIBDIR`, which defaults to **`zig-out-v126\native\lib`** → point it at
  `zig-out-v138\native\lib`. No source change.
- `scripts/build/build-webp.bat`: `WEBP_VER=1.6.0` correct; the three-export check
  (`WebPGetDecoderVersion`/`WebPGetInfo`/`WebPDecodeRGBAInto`) still matches `webp.zig`'s `Fns`
  (unchanged, `webp.zig:21-25`). **The `TENSORFOLD_LIBWEBP` workaround is still required** — upstream
  *still* has no Windows name in `webp.zig:20`, so `models.json` must keep
  `"TENSORFOLD_LIBWEBP": "…\\zig-out-v138\\native\\lib\\libwebpdecoder.dll"` (+ `libsharpyuv.dll` beside it).
  Only `LIBDIR` needs the v138 change.
- FFmpeg: the live profiles use **no** video flag (`gui/models.json` has none; `0005` is deferred), so
  `zig build video -Dffmpeg=PREFIX` is not needed for Phase D/E. If it is ever run, v1.3.8 added
  `exportOnlyTfVideo` (`zig/build/video.zig:85`) and `test-video-memory-seek-host` (needs `zig/tests/mem_seek_test.c`)
  — host-only, does not affect `zig build native`.
- `docs/NEXT-STEPS.md:12-14` pins are all still accurate; **no update needed** for Phase D.

Difficulty: **trivial** (two `LIBDIR` defaults). Risk: none to the engine source.

---

## 5. Ordered apply checklist (for T4)

Work on `win-arm64/v1.3.8` in the main tree **only after T1's stock build gate is green**, and never
re-run a `git apply` of a whole patch file after a partial hand-port — re-anchor per file.

| # | step | how | difficulty | est. |
|---|---|---|---|---|
| 1 | **Grammar** | edit `scripts/build/build-grammar.bat` `--prefix` → `zig-out-v138`; run it. Do **not** apply `0001`. Verify `zig-out-v138/native/lib/tfgrammar.dll` exists and the server's structured-output request succeeds. | **trivial** | 10 min |
| 2 | **`cuda_kv.zig`** | extract the new file from `0003` verbatim (`git apply --include='*/cuda_kv.zig'` or copy from `win-arm64/v1.2.7`). Compiles only once steps 3–6 exist. | **trivial** | 5 min |
| 3 | **`flashnext_attn.cu`** | apply that file's hunks verbatim (all clean). Rebuild the `flashnext_attn` fatbin (`zig/build/cuda_kernels.zig:73` already lists it — no build-graph edit). | **trivial** | 10 min |
| 4 | **Clean-integration batch** | apply these files' hunks verbatim: `cuda_glue.zig`, `cuda_launch.zig` (**do this before the tests** — it adds the `kv_format`/`snap`/`lanes_load` exports), `cuda_media.zig`, `cuda_snap.zig`, `cuda_seq_bytes.zig`, `cuda_seq_parts.zig`, `cuda_batch_state.zig`, `cuda_batch_lanes.zig`, `cuda_batch_marks.zig`, `cuda_mtp.zig`, `cuda_mtp_ops.zig`, `cuda_lanes_explain.zig`, `cuda_paging_batch_test.zig`, `cuda_lanes_snap.zig`, `docs/recipes/flash-next-cuda.md`. | **easy** | 30 min |
| 5 | **`cuda_images.zig`** | hand-add `.prep8 = v.prep8` to the `state` (`:73`) and `receive` (`:77`) literals — v1.3.8's `state` has an extra `from: usize`. | **easy** | 10 min |
| 6 | **`cuda_lanes_load.zig`** | hand-add `own.engine.kv = if (o.kv8) .fp8 else .bf16;` after `:75`. Apply the other 4 hunks (refusal `:47`, `prep8` wiring `:89`, memory plan `:125-135`, `streamBytes`/`visionStreamBytes` at EOF). | **easy** | 20 min |
| 7 | **`cuda_prompt.zig`** | hand-add the `Engine.kv` field after `:133`; apply the other 7 hunks (`.kv` threading through `newSeqOn`, `Seq`, `view`). | **easy** | 20 min |
| 8 | **`cuda_mtp_draft.zig`** | rewrite `bytes`(`:142`)→`bytesKv`, `init`(`:179`)→`initKv`, `initParts`(`:227`)→`initPartsKv` **against the v1.3.8 bodies** (`Layout.of(h)` / `l.rows` / `.layout = l`), keeping `headFormat` (`:48`) and `Draft.kv` (`:83`) which applied clean. Add the fp8-bytes test at EOF (`:439`). | **hard** | 45 min |
| 9 | **`cuda_batch_cache.zig` + `cuda_batch.zig`** | move the prep branch into `cuda_batch_cache.zig:17-18` (with its own `const fp8`), and add the chunks/fused branches at `cuda_batch.zig:429-434` with a `const fp8 = self.seq.kv == .fp8;` inside `attnRows` (`:391`). This is the one place a blind apply produces undefined-identifier code. | **hard** | 45 min |
| 10 | **`cuda_lanes.zig`** | hand-add `kv8: bool = false` to `Options` (`:63`) + the `headKv` helper; rewrite the two `mtp.Draft.init*` calls at `:309-310`. | **moderate** | 25 min |
| 11 | **`cuda_disk.zig`** | hand-port `kvOf` after `:11`, the `error.KvFormat` gate into `View.blank` (`:89`), `and st.kv == .bf16` into `View.whole` (`:98`). Then re-check `zig/src/native/cuda_disk.zig:62` and the `snap.ladder` rung path (`cuda_snap.zig:18`) accept the refusal as "memory-only", not a hard error. | **hard** | 45 min |
| 12 | **Tests** | `cuda_flashnext_kv8_test.zig` verbatim; `_ = @import(...)` into `native/cuda.zig:559`; `flashnext_kv8_tests.zig` verbatim; `tests/cuda/main.zig` import near `:99`; usage line → `tests/cuda/main_usage.zig` near `:39`; dispatch at `:244-247`. | **moderate** | 30 min |
| 13 | **Build gate** | `zig build native install -Dsm=121 -Dstrip=true -Dnvcc=… --prefix zig-out-v138`; then the host kv8 tests (`zig build test-cuda-…-host` filters) and, when the GPU is free, `tf-cuda-test flashnext-kv8`. | **easy** | 20 min |
| 14 | **mia 0004 (optional)** | apply the clean files (`qmmf.cu`, `cuda_tiles.zig`, `cuda_zero_slice.zig`, `cuda_batch.zig`, `cuda_disk.zig`, `cuda_prompt_knobs.zig`, `qmmf_prompt_mx_tests.zig`); hand-port `qmmf.zig` Lane fields (`:197-199`, keeping upstream `half_n`/`pdl`), `cuda_batch_kernels.zig` `Forms`/`resolve`/`loadPromptMx`/`nativeMatmulFor` (`:41`, `:53`, `:137-138`, `:166`), `cuda_disk_policy_test.zig` (`:221`, `:234`), `tests/cuda/main.zig`+`main_usage.zig`. Ship **default-off** (`TF_FLASHNEXT_PROMPT_MX128=0`) for the first A/B. | **hard** | 90 min |
| 15 | **Phase E hand-off** | `--kv-cache fp8` serve with `--parallel 2 --context 131072`, verify the fp8 head-cache policy (`TF_FLASHNEXT_HEAD_KV`), the memory-only kept-state path, and per-token bytes via `/stats.prompt_cache.bytes ÷ at`. | **moderate** | Phase E |

**Total Phase D estimate: 3.5–5 h** for 0003 + grammar (steps 1–13), plus **1.5 h** if 0004 is taken.
Steps 8, 9 and 11 are the three that must be *written*, not patched; everything else is placement.

### Residual risks to flag in the receipt

1. `cuda_batch_cache.zig` is **new upstream** — the fork never saw it. A partial hand-port that misses it
   leaves `attnPrep` on bf16 while `attnChunks` runs on fp8: silently corrupt output, no crash. Test
   `flashnext-kv8` covers this (it compares the write and the reads byte-for-byte), so run it before serving.
2. `cuda_mtp_draft.zig`'s v1.3.8 `Layout`/`rows_cap` differ from the fork's. Copying the fork's
   `@max(rows, max_rows)` / `.spare` literal will compile and mis-size the head cache — use v1.3.8's.
3. The fp8 + disk-snapshot caveat now interacts with `snap.ladder` (`cuda_snap.zig:18`), which the fork
   predates. Re-verify on v1.3.8 that fp8 degrades to memory-only rather than failing the ladder.
4. Upstream's `TF_QMMF_HALF_BN` (0004's neighbour) defaults **off**; the fork's `TF_FLASHNEXT_PROMPT_MX128`
   defaults **on** at 1024 columns. Two different prompt/decode paths change bits under a default config —
   Phase E must pin both explicitly or the A/B is not attributable.
