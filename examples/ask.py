#!/usr/bin/env python3
"""Zero-dependency example client for the local Qwen4 server."""

import json
import sys
import urllib.request

URL = "http://127.0.0.1:8080/v1/chat/completions"
prompt = " ".join(sys.argv[1:]) or "Explain Mixture-of-Experts in two short sentences."

payload = json.dumps({
    "model": "qwen4-35b-a3b-UD-IQ2_XXS",
    "messages": [{"role": "user", "content": prompt}],
    "max_tokens": 512,
}).encode("utf-8")

req = urllib.request.Request(
    URL,
    data=payload,
    headers={"Content-Type": "application/json"},
)

with urllib.request.urlopen(req, timeout=180) as resp:
    data = json.loads(resp.read().decode("utf-8"))

msg = data["choices"][0]["message"]
if msg.get("reasoning_content"):
    print("[Thinking]\n" + msg["reasoning_content"].strip() + "\n")
print("[Answer]\n" + (msg.get("content") or "").strip())

timings = data.get("timings")
if timings:
    print(
        f"\n[Speed] prompt: {timings.get('prompt_per_second', 0):.1f} t/s | "
        f"gen: {timings.get('predicted_per_second', 0):.1f} t/s"
    )
