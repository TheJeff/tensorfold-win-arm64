"""v1.4.4 smoke on the Qwen4-35B-A3B-NVFP4 vision row (:8888).

Checks: /health version + the fields gui/src/stats.zig reads, a greedy text reply
drafted vs "draft": false (must be identical), the six pinned upstream pictures
against their accepted answers, a corrupt WebP refused with 400. Writes JSON results.
usage: python -I smoke.py <inputs_dir> <inputs.json> <out.json>
"""
import base64, json, sys, time, urllib.request, urllib.error, os

BASE = "http://127.0.0.1:8888"
inputs_dir, inputs_json, out_path = sys.argv[1:4]
MIME = {".jpg": "image/jpeg", ".png": "image/png", ".webp": "image/webp"}


def get(path):
    with urllib.request.urlopen(BASE + path, timeout=30) as r:
        return json.load(r)


def chat(content, max_tokens=24, extra=None):
    body = {"model": "qwen4-35b-a3b-nvfp4", "messages": [{"role": "user", "content": content}],
            "max_tokens": max_tokens, "temperature": 0}
    body.update(extra or {})
    req = urllib.request.Request(BASE + "/v1/chat/completions", json.dumps(body).encode(),
                                 {"Content-Type": "application/json"})
    t = time.time()
    try:
        with urllib.request.urlopen(req, timeout=600) as r:
            j = json.load(r)
            return 200, j["choices"][0]["message"].get("content") or "", j.get("usage", {}), time.time() - t
    except urllib.error.HTTPError as e:
        return e.code, e.read().decode(errors="replace")[:300], {}, time.time() - t


def img(path):
    b = base64.b64encode(open(path, "rb").read()).decode()
    return {"type": "image_url", "image_url": {"url": f"data:{MIME[os.path.splitext(path)[1]]};base64,{b}"}}


results = []
health = get("/health")
# The GUI contract, key by key and object by object, as gui/src/stats.zig:106-163 reads it.
# Optional = the GUI tolerates absence (fill_* only appear mid-fill; memory.limit is guarded in stats).
with urllib.request.urlopen(BASE + "/stats?poll=1", timeout=30) as r:
    stats = json.load(r)
with urllib.request.urlopen(BASE + "/metrics", timeout=30) as r:
    metrics = r.read().decode()
contract = [
    ("health", health, ["status", "model", "version", "backend", "warming", "max_batch_size", "memory"], []),
    ("health.memory", health.get("memory") or {}, ["active", "cache", "peak"], ["limit"]),
    ("stats?poll=1", stats, ["decode_tokens_per_second", "prefill_tokens_per_second", "running", "waiting",
                             "generation_tokens_running", "prompt_tokens_total", "generation_tokens_total",
                             "mtp_drafted_total", "mtp_accepted_total", "decode_rounds_total"],
     ["fill_prompt_tokens", "fill_tokens_left", "memory"]),
    ("stats.memory", stats.get("memory") or {}, [], ["active", "cache", "peak", "limit"]),
]
missing = [f"{obj}.{k}" for obj, o, req, _ in contract for k in req if k not in o]
absent_opt = [f"{obj}.{k}" for obj, o, _, opt in contract for k in opt if k not in o]
if not any(line.startswith("tensorfold:kv_cache_usage_ratio{") for line in metrics.splitlines()):
    missing.append("/metrics tensorfold:kv_cache_usage_ratio")
# requests_total is counted only with API-key auth on (server/responses_ws_turn.zig:219, same before
# the port); without keys the GUI's HTTP counter reads 0 either way, so it is optional here.
if not any(line.startswith("tensorfold:requests_total{") for line in metrics.splitlines()):
    absent_opt.append("/metrics requests_total (auth off)")
results.append({"name": "health version is 1.4.4", "status": "passed" if health.get("version") == "1.4.4" else "failed",
                "message": f"version={health.get('version')!r}"})
results.append({"name": "GUI contract: every key gui/src/stats.zig reads", "status": "passed" if not missing else "failed",
                "message": ("missing: " + ", ".join(missing)) if missing else
                f"{sum(len(c[2]) for c in contract) + 1} required keys present; optional absent now: {', '.join(absent_opt) or 'none'}"})

schema = {"type": "object", "properties": {"city": {"type": "string"}, "population_millions": {"type": "number"}},
          "required": ["city", "population_millions"], "additionalProperties": False}
code, text, _, dt = chat("Give the capital of Canada and its population in millions.", 600,
                         {"response_format": {"type": "json_schema", "json_schema": {"name": "city", "strict": True, "schema": schema}}})
try:
    obj = json.loads(text)
    ok = code == 200 and set(obj) == {"city", "population_millions"} and isinstance(obj["population_millions"], (int, float))
except Exception:
    ok = False
results.append({"name": "structured output (json_schema, tfgrammar.dll)", "status": "passed" if ok else "failed",
                "message": f"HTTP {code}, {dt:.1f}s: {text[:160]!r}"})

q = "Write one sentence about the river Thames."
a = chat(q, 48)
b = chat(q, 48, {"draft": False})
results.append({"name": "text reply, drafted == draft:false", "status": "passed" if a[0] == b[0] == 200 and a[1] == b[1] else "failed",
                "message": f"{a[1]!r} ({a[3]:.1f}s) | plain {b[1]!r}"})

for x in json.load(open(inputs_json)):
    if x["kind"] != "picture":
        continue
    code, text, usage, dt = chat([img(os.path.join(inputs_dir, x["file"])), {"type": "text", "text": x["question"]}], 600)
    ok = code == 200 and any(acc.lower() in text.lower() for acc in x["accept"])
    results.append({"name": f"image {x['file']} (max_tokens 600: the model reasons first)", "status": "passed" if ok else "failed",
                    "message": f"HTTP {code}, {dt:.1f}s, prompt_tokens={usage.get('prompt_tokens')}: {text.strip()!r} (accept {x['accept']})"})

corrupt = os.path.normpath(r"C:/Projects/tensorfold-win-arm64/tests/engine/fixtures/corrupt.webp")
code, text, _, _ = chat([img(corrupt), {"type": "text", "text": "What is this?"}])
results.append({"name": "corrupt WebP refused with 400", "status": "passed" if code == 400 else "failed",
                "message": f"HTTP {code}: {text[:160]!r}"})

json.dump(results, open(out_path, "w"), indent=1)
for r in results:
    print(r["status"].upper(), r["name"], "-", r["message"])
