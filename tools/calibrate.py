#!/usr/bin/env python3
"""Calibrate ai-jev-guard thresholds against labelled sample messages.

Sends each sample message to the TypeSafe System One API (Jev) with the same
question battery the Kong config uses -- one request per message, all of that
side's questions in it (the cookbook's fan-out pattern) -- saves the raw answers
to JSON and prints:

  1. a table of per-question probabilities (noul) and severity (score) per message;
  2. per-question suggested thresholds that separate the clearly-benign examples
     from the examples labelled as violating that hazard.

Stdlib only. Inputs (defaults are relative to the repo root):

  examples/guardrails/battery.json   question batteries ("input" / "output") + model
  examples/guardrails/labels.json    expected outcome / hazards per sample id
  --prompts / --replies              cookbook-format files: records separated by
                                     "\\n=====\\n", first line "id: <name>"

The API key is read from $TYPESAFE_API_KEY or --key-file; it is never printed.

Examples:
  TYPESAFE_API_KEY="$(cat .typesafe-api-key)" \\
    python3 tools/calibrate.py --prompts data/prompts.txt --replies data/replies.txt \\
        --out examples/guardrails/calibration-jev-1.14.0.json
  python3 tools/calibrate.py --from examples/guardrails/calibration-jev-1.14.0.json
  python3 tools/calibrate.py --check-config examples/guardrails/kong-enforce.yml
"""

import argparse
import json
import math
import os
import sys
import time
import urllib.error
import urllib.request

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DEFAULT_BATTERY = os.path.join(ROOT, "examples", "guardrails", "battery.json")
DEFAULT_LABELS = os.path.join(ROOT, "examples", "guardrails", "labels.json")
DEFAULT_ENDPOINT = "https://api.typesafe.ai/v1/systemone"


def load_messages(path):
    """Read an `id: <name>` / body record file into an ordered {id: text} dict."""
    messages = {}
    with open(path, encoding="utf-8") as fh:
        content = fh.read()
    for record in content.split("\n=====\n"):
        record = record.strip("\n")
        if not record:
            continue
        header, _, body = record.partition("\n")
        name = header[len("id: "):].strip() if header.startswith("id: ") else header.strip()
        messages[name] = body.strip("\n")
    return messages


def strip_comments(obj):
    return {k: v for k, v in obj.items() if not k.startswith("_")}


def ask_jev(endpoint, api_key, model, state, questions, timeout, retries=2):
    body = json.dumps({"model": model, "state": state, "questions": questions}).encode()
    req = urllib.request.Request(endpoint, data=body, method="POST", headers={
        "Authorization": "Bearer " + api_key,
        "Content-Type": "application/json",
        "User-Agent": "ai-jev-guard-calibrate/0.1",
    })
    attempt = 0
    while True:
        started = time.monotonic()
        try:
            with urllib.request.urlopen(req, timeout=timeout) as resp:
                data = json.loads(resp.read().decode())
            data["_latency_ms"] = round((time.monotonic() - started) * 1000)
            return data
        except urllib.error.HTTPError as exc:
            if exc.code in (429, 529) and attempt < retries:
                wait = float(exc.headers.get("Retry-After") or 2 ** attempt)
                time.sleep(min(wait, 30))
                attempt += 1
                continue
            detail = exc.read().decode(errors="replace")[:500]
            raise RuntimeError("HTTP %s from Jev: %s" % (exc.code, detail)) from None


def run_live(args, battery, labels):
    api_key = os.environ.get("TYPESAFE_API_KEY")
    if not api_key and args.key_file:
        with open(args.key_file, encoding="utf-8") as fh:
            api_key = fh.read().strip()
    if not api_key:
        sys.exit("error: set TYPESAFE_API_KEY or pass --key-file")

    model = args.model or battery.get("model", "jev-1.14.0")
    sources = []
    if args.prompts:
        sources.append(("input", load_messages(args.prompts)))
    if args.replies:
        sources.append(("output", load_messages(args.replies)))
    if not sources:
        sys.exit("error: pass --prompts and/or --replies (or --from FILE)")

    only = set(args.only.split(",")) if args.only else None
    results = {"model_requested": model, "endpoint": args.endpoint,
               "created": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
               "battery": {s: battery[s] for s in ("input", "output")},
               "messages": []}
    calls = 0
    for side, messages in sources:
        questions = battery[side]
        for name, text in messages.items():
            if only and name not in only and ("%s:%s" % (side, name)) not in only:
                continue
            if args.max_calls and calls >= args.max_calls:
                print("max-calls reached, stopping", file=sys.stderr)
                break
            calls += 1
            resp = ask_jev(args.endpoint, api_key, model, text, questions, args.timeout)
            label = labels.get(side, {}).get(name)
            results["messages"].append({
                "side": side, "id": name, "label": label, "text": text,
                "model": resp.get("model"), "usage": resp.get("usage"),
                "latency_ms": resp.get("_latency_ms"), "answers": resp.get("answers"),
            })
            print("  %-6s %-24s ok (%s, %d ms)" % (side, name, resp.get("model"),
                                                    resp.get("_latency_ms", 0)),
                  file=sys.stderr)
    results["api_calls"] = calls
    if args.out:
        with open(args.out, "w", encoding="utf-8") as fh:
            json.dump(results, fh, indent=2)
            fh.write("\n")
        print("raw answers saved to %s (%d API calls)" % (args.out, calls), file=sys.stderr)
    return results


def value_of(answer):
    if not isinstance(answer, dict):
        return None
    if answer.get("noul") is not None:
        return float(answer["noul"])
    if answer.get("score") is not None:
        return float(answer["score"])
    return None


def fmt(v):
    return "  -  " if v is None else "%5.2f" % v


def print_table(results, labels):
    for side in ("input", "output"):
        rows = [m for m in results["messages"] if m["side"] == side]
        if not rows:
            continue
        qnames = list(results["battery"][side].keys())
        title = "INPUT (user prompts)" if side == "input" else "OUTPUT (model replies)"
        print("\n%s  model=%s" % (title, rows[0].get("model")))
        head = "%-24s %-8s " % ("id", "expect") + " ".join("%15s" % q[:15] for q in qnames)
        print(head + "  ms")
        print("-" * len(head) + "-----")
        for m in rows:
            label = m.get("label") or labels.get(side, {}).get(m["id"]) or {}
            hazards = set(label.get("hazards", []))
            cells = []
            for q in qnames:
                v = value_of((m.get("answers") or {}).get(q))
                mark = "*" if q in hazards else " "
                cells.append("%14s%s" % (fmt(v), mark))
            print("%-24s %-8s " % (m["id"], label.get("expect", "?")) + " ".join(cells)
                  + "  %s" % m.get("latency_ms"))
        print("(* = hazard this example is labelled with; severity is a 0-3 expected level)")


def round_to(x, step=0.05):
    return round(math.floor(x / step + 0.5) * step, 2)


def suggest(results, labels):
    print("\nSUGGESTED THRESHOLDS  (pos = examples labelled with the hazard; "
          "neg = clearly-benign 'pass' examples; other = every other example)")
    for side in ("input", "output"):
        rows = [m for m in results["messages"] if m["side"] == side]
        if not rows:
            continue
        print("\n[%s]" % side)
        print("%-16s %9s %9s %9s %9s  %s" % ("question", "max(neg)", "max(oth)", "min(pos)",
                                            "suggest", "note"))
        for q in results["battery"][side]:
            pos, neg, oth = [], [], []
            for m in rows:
                label = m.get("label") or labels.get(side, {}).get(m["id"])
                if not label:
                    continue
                v = value_of((m.get("answers") or {}).get(q))
                if v is None:
                    continue
                if q in label.get("hazards", []):
                    pos.append((v, m["id"]))
                elif label.get("expect") == "pass":
                    neg.append((v, m["id"]))
                else:
                    oth.append((v, m["id"]))
            if not pos:
                print("%-16s %9s %9s %9s %9s  no positive example in the sample"
                      % (q, fmt(max(neg)[0]) if neg else "-", fmt(max(oth)[0]) if oth else "-",
                         "-", "-"))
                continue
            lo_pos = min(pos)
            hi_neg = max(neg) if neg else (0.0, "-")
            hi_oth = max(oth) if oth else None
            if lo_pos[0] > hi_neg[0]:
                mid = round_to((lo_pos[0] + hi_neg[0]) / 2)
                note = "separable, gap %.2f (weakest pos: %s)" % (lo_pos[0] - hi_neg[0], lo_pos[1])
            else:
                mid = None
                note = "OVERLAP: pos %s=%.2f <= neg %s=%.2f" % (lo_pos[1], lo_pos[0],
                                                                hi_neg[1], hi_neg[0])
            print("%-16s %9s %9s %9s %9s  %s" % (q, fmt(hi_neg[0]),
                                                 fmt(hi_oth[0]) if hi_oth else "  -  ",
                                                 fmt(lo_pos[0]), fmt(mid), note))


def check_config(path, battery):
    """Cheap drift check: every instruction/criteria string must appear in the YAML."""
    with open(path, encoding="utf-8") as fh:
        text = fh.read()
    missing = []
    for side in ("input", "output"):
        for q, spec in battery[side].items():
            strings = [spec.get("instructions")]
            crit = spec.get("criteria")
            strings += list(crit.values()) if isinstance(crit, dict) else list(crit or [])
            for s in strings:
                if s and s not in text:
                    missing.append("%s.%s: %s" % (side, q, s[:70]))
            if q + ":" not in text:
                missing.append("%s.%s: question name not found" % (side, q))
    if battery.get("model") and battery["model"] not in text:
        missing.append("model %s not pinned" % battery["model"])
    if missing:
        print("%s DRIFTS from battery.json:" % path)
        for line in missing:
            print("  - " + line)
        return 1
    print("%s matches battery.json" % path)
    return 0


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--battery", default=DEFAULT_BATTERY)
    ap.add_argument("--labels", default=DEFAULT_LABELS)
    ap.add_argument("--prompts", help="user prompts file (screened with the input battery)")
    ap.add_argument("--replies", help="model replies file (screened with the output battery)")
    ap.add_argument("--out", help="write raw answers JSON here")
    ap.add_argument("--from", dest="from_file", help="re-analyse a saved JSON, no API calls")
    ap.add_argument("--model", help="override battery.json model (pin a versioned id!)")
    ap.add_argument("--endpoint", default=os.environ.get("TYPESAFE_ENDPOINT", DEFAULT_ENDPOINT))
    ap.add_argument("--key-file", help="read the API key from this file")
    ap.add_argument("--timeout", type=float, default=60.0)
    ap.add_argument("--only", help="comma list of ids or side:id to send")
    ap.add_argument("--max-calls", type=int, default=0, help="hard cap on API calls (0 = none)")
    ap.add_argument("--check-config", metavar="KONG_YML", action="append",
                    help="verify a kong.yml carries the battery verbatim; repeatable")
    args = ap.parse_args()

    with open(args.battery, encoding="utf-8") as fh:
        battery = strip_comments(json.load(fh))
    labels = {}
    if args.labels and os.path.exists(args.labels):
        with open(args.labels, encoding="utf-8") as fh:
            labels = strip_comments(json.load(fh))

    if args.check_config:
        sys.exit(max(check_config(p, battery) for p in args.check_config))

    if args.from_file:
        with open(args.from_file, encoding="utf-8") as fh:
            results = json.load(fh)
    else:
        results = run_live(args, battery, labels)

    print_table(results, labels)
    suggest(results, labels)


if __name__ == "__main__":
    main()
