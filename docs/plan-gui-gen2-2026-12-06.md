# Plan — TensorFold desktop GUI, generation 2 ("fleet console")

2026-12-06. Drafted after porting qwen4-FITQ (zig-out-v138-fitq), which made the
one-engine-per-GUI assumption obsolete. Status of prerequisites at draft time:

- Per-model `exe` in `gui/models.json` — DONE today (models.zig / serve.zig / app.zig):
  each entry can pin its own engine install; the card's ENGINE row shows it.
- `tfgrammar.dll` for the fitq engine — DONE today (`scripts/build/build-grammar-fitq.bat`),
  so the FITQ entry supports structured output and forced tool calls.
- FITQ model sits in the middle models.json slot (8083); vision qwen3.8 and Bolt keep v127.

## Problem

The GUI is a single-engine, single-family console bolted onto a box that no longer is one:

1. Three TensorFold engine installs now coexist (v127, v138, v138-fitq) with different
   model support; the exe was a global until today's patch.
2. The box's serving fleet is multi-engine: TensorFold (8082/8083), llama.cpp (8888 daily
   driver, 8084 hy4, 8086 inkling2), WSL EXL3 (8081). The GUI can only *attach* to
   non-TensorFold ports — it cannot launch or stop them.
3. Serve configuration lives in bat files beside the GUI's JSON (serve-fitq.bat vs
   gui/models.json duplicate the same argv/env knowledge in two formats).

## Design

**Everything the GUI launches is data, not code.** Generalize the existing
serve-command-as-data design (models.json + serve.json) to an engine-aware registry:

```
gui/engines.json    — one entry per engine install:
                      { name, exe, argv_template (serve.json style), env defaults,
                        probe: { health: "/health", metrics: "tensorfold" | "llamacpp" } }
gui/models.json     — per model: engine (by name), dir, port, parallel, context,
                      cache_gib, drafter, env, extra_args   (shape unchanged +
                      "engine" replaces the per-entry raw exe path)
```

A llama.cpp entry is then just an engine whose argv template is
`llama-server -m {dir} --port {port} ...` — the same placeholder machinery, no new code
paths per backend. WSL engines (EXL3 on :8081) get a template that shells into WSL; the
GUI already spawns processes with hidden windows, so the pattern carries.

**Fleet view (new main screen).** A grid of tiles, one per model, each showing:
status dot (down / loading / serving), endpoint, engine name, live decode tok/s, VRAM
(NVML per-process where available), speculative acceptance where the backend reports it
(the health/metrics plumbing already exists — the FITQ `/health` block carries the
speculative stats today and the GUI already graphs MTP acceptance). Click a tile → the
current per-model control surface (plan/launch/stop/log), unchanged.

**Model→engine validation.** The GUI knows each engine's version; a model whose dir
needs a branch (FITQ packs refuse on v127 with a clear engine error) should show
"engine mismatch" *before* launch: run the engine's own `--version` + a dry
`serve --help`-style probe at scan time (already half-built: `serve.engineVersion`).

**Small chat pane.** Extend the existing probe (it already streams one completion) into
a one-request test pane: prompt box, streaming reply, tokens/s readout, greedy toggle.
Not a chat client — a stethoscope. Hermes remains the real client.

**Theme.** Keep the single-binary Zig/Win32 stack and the violet orb mark; deepen the
ultraviolet identity the codebase already has (theme.zig palette: violet/magenta/cyan
on near-black): subtle glow on the serving-status dot, a UV-magenta accent for
speculative-acceptance bars. No webview, no Electron — that constraint is a feature.

## Milestones

| # | Deliverable | Verification |
|---|---|---|
| M0 | per-model exe, tfgrammar, FITQ entry (done today) | FITQ launches from the GUI card; tool-call request returns 200 |
| M1 | engines.json + engine name in models.json; launch goes through it | Bolt + FITQ + vision all launch from GUI with their own engines |
| M2 | llama.cpp engine template + a second model on it (hy4-flash :8084) | GUI starts/stops llama-server; tile shows tok/s from its /health |
| M3 | fleet view grid with status polling of every configured model | all tiles flip states live when servers start/stop |
| M4 | chat pane + acceptance tiles | visible streaming reply; DFlash2 acceptance % in the FITQ tile |
| M5 | theme pass (UV glow, acceptance bars) | screenshot vs. current GUI |

M1–M2 are the substance; M3–M5 are polish that can land in any order.

## Non-goals

Not a bench runner (stream-throughput-harness owns that), not a model downloader
(par_dl.sh owns that; at most show a .part progress row), not a chat client, not a
config editor for the JSON files (hand-edited, same as today).
