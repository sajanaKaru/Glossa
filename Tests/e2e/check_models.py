#!/usr/bin/env python3
"""Live check: every model the app offers answers and ends with finish_reason=stop and [DONE].

usage: GROQ_KEY_FILE=... GEMINI_KEY_FILE=... OPENAI_KEY_FILE=... python3 -I Tests/e2e/check_models.py AIProvider.swift
LIVE test with real keys: ask the owner for permission every time before running it.
Providers without a key file are skipped. Sends one made-up sentence per model. Never prints a key.
"""
import json, os, re, sys, urllib.error, urllib.request

PROVIDERS = {"groq": "GROQ_KEY_FILE", "openAI": "OPENAI_KEY_FILE", "gemini": "GEMINI_KEY_FILE"}

source = open(sys.argv[1]).read()
def block(start, end):
    return source.split(start, 1)[1].split(end, 1)[0]
models = {n: re.findall(r'"([^"]+)"', body) for n, body in
          re.findall(r"case \.(\w+):\s*return \[([^\]]*)\]", block("public var models", "public var consoleUrl"))}
urls = dict(re.findall(r'case \.(\w+):\s*return URL\(string: "([^"]+)"', block("public var chatEndpoint", "public var validationEndpoint")))

failed = 0
for provider, env in PROVIDERS.items():
    if not os.environ.get(env):
        print(f"SKIP {provider}: {env} not set")
        continue
    key = open(os.environ[env]).read().strip()
    for model in models[provider]:
        thinking_gemini = provider == "gemini" and model in ("gemini-3.6-flash", "gemini-3.8-flash")
        body = {"model": model, "stream": True, "max_tokens": 4096 if thinking_gemini else 1024, "temperature": 0.2,
                "messages": [{"role": "user", "content": "Correct this sentence, output only the result: the demo are tommorow"}]}
        if provider == "groq" and model.startswith("openai/gpt-oss"):
            body["reasoning_effort"] = "low"
            body["include_reasoning"] = False
        elif thinking_gemini:
            body["reasoning_effort"] = "low"
        request = urllib.request.Request(urls[provider], json.dumps(body).encode(),
                                         {"Authorization": "Bearer " + key, "Content-Type": "application/json", "User-Agent": "qa-probe/1.0"})
        try:
            lines = [l.decode().strip() for l in urllib.request.urlopen(request, timeout=60)]
            done = "data: [DONE]" in lines
            reasons = [c.get("finish_reason") for l in lines if l.startswith("data: {")
                       for c in json.loads(l[6:]).get("choices", []) if c.get("finish_reason")]
            ok, detail = done and reasons == ["stop"], f"finish_reason={reasons} done={done}"
        except urllib.error.HTTPError as error:
            ok, detail = False, f"HTTP {error.code}"
        except Exception as error:
            ok, detail = False, type(error).__name__
        failed += not ok
        print(f"{'PASS' if ok else 'FAIL'} {provider} {model}: {detail}")
sys.exit(1 if failed else 0)
