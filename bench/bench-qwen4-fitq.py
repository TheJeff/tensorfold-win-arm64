#!/usr/bin/env python3
"""Single-stream bench for the Qwen4-35B-A3B FITQ 4.00bpw + DFlash2 serve (zig-out-v138-fitq).

  python bench/bench-qwen4-fitq.py --port 8083 --out bench/results/qwen4-fitq.json

Receipt metrics:
  - 256-token decode x3 reps, single stream, greedy (temperature 0; the pack's
    generation_config.json defaults to temperature 1.0), thinking off
  - TTFT at ~100-token, ~4k-token and ~32k-token unique prompts (cold prefill:
    random nonce + shuffled filler, so the prefix cache can never serve it)
  - engine-reported prefill_seconds / time_to_first_token / tokens_per_second
    plus the speculative (DFlash2) block, and NVML framebuffer samples.
  - aktor-lab GB10 receipt targets: 4.00bpw DFlash2 c=1 76.5 tok/s code / 62.7
    prose, plain 53.6; 128K prefill 2,806-2,821 tok/s; DFlash2 acceptance ~50%.

Modeled on bench/bench-qwen4-tfq.py (proven SSE parsing); stdlib only.
"""

import argparse
import json
import random
import subprocess
import threading
import time
import urllib.request
from pathlib import Path

WORDS = (
    "engine kernel tensor lane prompt cache decode prefill stream rank fabric memory"
    " shard expert router attention latent window slot budget reserve quant tile warp"
    " block row column vector matrix gradient token model server client request reply"
).split()


def filler(rng, words):
    return " ".join(rng.choice(WORDS) for _ in range(words))


def make_prompt(rng, words, nonce, ask="In one sentence: what are these notes about?"):
    return (
        f"[{nonce}] Read the following operator notes and answer.\n\n"
        + filler(rng, words)
        + f"\n\n{ask}"
    )


def stream_chat(base, model, prompt, max_tokens, timeout=1800):
    """One streaming chat completion, thinking off. Returns the measurement dict."""
    body = {
        "model": model,
        "messages": [{"role": "user", "content": prompt}],
        "max_tokens": max_tokens,
        "temperature": 0.0,
        "seed": 42,
        "stream": True,
        "stream_options": {"include_usage": True},
        "chat_template_kwargs": {"enable_thinking": False},
    }
    req = urllib.request.Request(
        base + "/chat/completions",
        data=json.dumps(body).encode(),
        headers={"Content-Type": "application/json"},
    )
    t0 = time.perf_counter()
    ttft = None
    first_delta = None
    last_delta = None
    deltas = 0
    text = []
    usage = None
    engine = None
    speculative = None
    finish = None
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        for raw in resp:
            line = raw.decode("utf-8", "replace").strip()
            if not line.startswith("data:"):
                continue
            payload = line[5:].strip()
            if payload == "[DONE]":
                break
            try:
                ev = json.loads(payload)
            except json.JSONDecodeError:
                continue
            if ev.get("usage"):
                usage = ev["usage"]
            if ev.get("tensorfold"):
                engine = ev["tensorfold"]
            if ev.get("speculative"):
                speculative = ev["speculative"]
            for choice in ev.get("choices") or []:
                if choice.get("finish_reason"):
                    finish = choice["finish_reason"]
                delta = choice.get("delta") or {}
                content = delta.get("content") or ""
                reasoning = delta.get("reasoning_content") or ""
                if content or reasoning:
                    now = time.perf_counter()
                    if first_delta is None:
                        first_delta = now
                        ttft = now - t0
                    last_delta = now
                    deltas += 1
                    text.append(content or reasoning)
    wall = time.perf_counter() - t0
    prompt_tokens = (usage or {}).get("prompt_tokens")
    completion_tokens = (usage or {}).get("completion_tokens")
    measured_decode = None
    if first_delta is not None and last_delta is not None and completion_tokens and completion_tokens > 1:
        measured_decode = (completion_tokens - 1) / (last_delta - first_delta)
    return {
        "ttft_s": ttft,
        "wall_s": wall,
        "prompt_tokens": prompt_tokens,
        "completion_tokens": completion_tokens,
        "delta_chunks": deltas,
        "finish_reason": finish,
        "measured_decode_tok_s": measured_decode,
        "engine_tok_s": (engine or {}).get("tokens_per_second"),
        "engine_ttft_s": (engine or {}).get("time_to_first_token"),
        "engine_prefill_s": (engine or {}).get("prefill_seconds"),
        "engine_seconds": (engine or {}).get("seconds"),
        "speculative": speculative,
        "reply_head": "".join(text)[:160],
    }


def gpu_sampler(stop, samples):
    while not stop.is_set():
        try:
            out = subprocess.run(
                ["nvidia-smi", "--query-gpu=memory.used", "--format=csv,noheader,nounits"],
                capture_output=True, text=True, timeout=10,
            ).stdout.strip()
            samples.append(int(out.splitlines()[0]))
        except Exception:
            pass
        stop.wait(2.0)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--base-url", default="http://127.0.0.1:8083/v1")
    ap.add_argument("--model", default="qwen4-35b-a3b-fitq")
    ap.add_argument("--out", default="bench/results/qwen4-fitq.json")
    args = ap.parse_args()

    rng = random.Random(20261206)
    stop = threading.Event()
    gpu = []
    threading.Thread(target=gpu_sampler, args=(stop, gpu), daemon=True).start()

    result = {"started": time.strftime("%Y-%m-%d %H:%M:%S"), "decode_256": [], "ttft": []}

    # 256-token decode x3, single stream, long-form ask so the reply actually
    # reaches the 256-token budget (short asks stop early and measure the same
    # decode rate over fewer tokens)
    for rep in range(3):
        prompt = make_prompt(
            rng, 40, f"decode-rep{rep}-{rng.randrange(1 << 40):010x}",
            ask="Write a vivid story of roughly 250 words about a lighthouse keeper who"
                " finds a strange brass map in the tide. Do not stop early.",
        )
        r = stream_chat(args.base_url, args.model, prompt, 256)
        r["rep"] = rep
        result["decode_256"].append(r)
        print(f"decode rep{rep}: engine {r['engine_tok_s']:.1f} tok/s, measured "
              f"{r['measured_decode_tok_s']:.1f} tok/s, {r['completion_tokens']} tokens, "
              f"ttft {r['ttft_s']:.3f}s, finish {r['finish_reason']}, spec {r['speculative']}")

    # TTFT at ~100-token, ~4k-token and ~32k-token prompts (unique, cold prefill).
    # ~60 words lands ~100-150 tokens, ~3800 words ~4000, ~30000 words ~32k.
    for band, words in ((100, 60), (4000, 3800), (32000, 30000)):
        for rep in range(2):
            prompt = make_prompt(rng, words, f"ttft-{band}-{rep}-{rng.randrange(1 << 40):010x}")
            r = stream_chat(args.base_url, args.model, prompt, 32)
            r["band"] = band
            r["rep"] = rep
            if r["prompt_tokens"] and r["engine_prefill_s"]:
                r["prefill_tok_s"] = r["prompt_tokens"] / r["engine_prefill_s"]
            result["ttft"].append(r)
            print(f"ttft band~{band} rep{rep}: {r['prompt_tokens']} prompt tokens, ttft "
                  f"{r['ttft_s']:.3f}s (engine {r['engine_ttft_s']:.3f}s), prefill "
                  f"{r.get('prefill_tok_s', 0):.0f} tok/s")

    stop.set()
    time.sleep(0.2)
    result["gpu_used_mib_samples"] = gpu
    result["gpu_used_mib_max"] = max(gpu) if gpu else None
    result["gpu_used_mib_min"] = min(gpu) if gpu else None
    result["finished"] = time.strftime("%Y-%m-%d %H:%M:%S")

    out = Path(args.out)
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text(json.dumps(result, indent=2))
    print(f"wrote {out}")


if __name__ == "__main__":
    main()
