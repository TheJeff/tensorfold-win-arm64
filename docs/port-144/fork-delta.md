# Qwen4 vision fork delta at TensorFold v1.4.4

`git diff --name-only 45aae07be 2769ca3b8` selected 2,211 paths. The restricted
`git diff --numstat --no-renames 2769ca3b8 v1.4.4 -- <paths>` differed on 775.
The first parent of the 22-commit fork stack is `1b6745f4b`. Its net diff to
`2769ca3b8` narrows the fork contribution to 205 of those paths.

The range diff of `1b6745f4b..b566fbeb4` against `d2eee40fe..d070132a3`
matched 18 of the 19 Qwen4 patches. The remaining carveout and fixture
adjustment in `b566fbeb4` has its counterpart in `996c872bd` and
`cb2418018`. The tag retains the shape selector and three shape-specific
CUDA images, the MTP head, and native image and video handling. The diff of
`docs/receipts/qwen4-35b-vision` was empty. The original FP8 predicate is now
`hasFp8Export`. The NVFP4 admission path remains as upstream adds formats.

Fork hunks absent verbatim from the tag:

- `.gitignore` lacked `zig-out-*/`. Carried as `1f5466a02`.
- `a360d7fed` skipped the `tf-muse` install in `zig/build/cuda.zig`.
  Upstream #6390 (`756cabeed`) moved the Windows install guard to
  `zig/build/muse.zig`. The same upstream commit guards the install of
  `tf-qwen3-asr` and its forced-alignment tool on Windows, superseding
  `53e11fcde`'s `Io.Clock` edits to the standalone ASR tool.
- The shape wrappers and callers for `cuda_zero_slice.zig` and
  `cuda_zero_slice_test.zig` are gone. Upstream `5501c248a` deleted the
  optimization and test after the prompt rewrite removed the memset they
  targeted.
- The rebases and later upstream edits changed some comments, imports,
  admission and cache-accounting expressions, the changelog wording, and
  source hashes in `zig/tests/fixtures/gradient-serving.tsv`. Examples
  include the media injection moving to `cuda_batch_input.zig` and the
  MTP row-best predicate accounting for token penalties.

The comparison found no additional fork-only behavior to carry. Device
behavior remains unverified by this source comparison.
