"""Local fake of the three providers' chat endpoint. The scenario is the URL path. All data is made up."""
import json, socket, sys, threading, time

USER_MARKER = "PRIVATE-USER-TEXT salary review for Nimal"

def gem(content=None, finish=None):
    # Shape of Gemini's OpenAI-compatible chunks
    delta = {"role": "assistant"}
    if content is not None: delta["content"] = content
    c = {"delta": delta, "index": 0}
    if finish: c["finish_reason"] = finish
    return "data: " + json.dumps({"choices": [c], "created": 1796000000, "id": "g1", "model": "gemini-3.5-flash-lite", "object": "chat.completion.chunk"}, ensure_ascii=False)

def oai(content=None, finish=None, role=False):
    delta = {}
    if role: delta["role"] = "assistant"
    if content is not None: delta["content"] = content
    return "data: " + json.dumps({"id": "chatcmpl-1", "object": "chat.completion.chunk", "model": "gpt-4o-mini",
                                  "choices": [{"index": 0, "delta": delta, "logprobs": None, "finish_reason": finish}]}, ensure_ascii=False)

def sse(lines, nl="\n"):
    return "".join(l + nl + nl for l in lines).encode()

A, B = "Please review ", "the PR today."
DONE = "data: [DONE]"
SCEN = {
    "clean_openai":   sse([oai("", None, True), oai(A), oai(B), oai(None, "stop"), DONE]),
    "clean_gemini":   sse([gem(A), gem(B, "stop"), DONE]),
    "clean_gemini_crlf": sse([gem(A), gem(B, "stop"), DONE], "\r\n"),
    "clean_groq":     sse([oai("", None, True), oai(A), oai(B), 'data: ' + json.dumps({"choices": [{"index": 0, "delta": {}, "finish_reason": "stop"}], "x_groq": {"id": "r1"}}), DONE]),
    "clean_usage_chunk": sse([oai(A), oai(B), oai(None, "stop"), 'data: {"choices":[],"usage":{"total_tokens":12}}', DONE]),
    "clean_unicode":  sse([gem("කරුණාකර අද PR එක "), gem("ක්‍රියාත්මක කරන්න 👩‍💻.", "stop"), DONE]),
    "clean_no_trailing_newline": sse([gem(A), gem(B, "stop")]) + DONE.encode(),
    "cut_close":      sse([gem(A)]),
    "cut_mid_json":   sse([gem(A)]) + gem(B, "stop").encode()[:40],
    "stop_no_done":   sse([gem(A), gem(B, "stop")]),
    "done_no_stop":   sse([gem(A), gem(B), DONE]),
    "finish_length":  sse([gem(A), gem(None, "length"), DONE]),
    "finish_filter":  sse([gem(A), gem(None, "content_filter"), DONE]),
    "damaged_line":   sse([gem(A), 'data: {"choices":[{"del', gem(B, "stop"), DONE]),
    "bad_utf8":       sse([gem(A)]) + b'data: \xff\xfe\n\n' + sse([gem(B, "stop"), DONE]),
    "instream_error": sse([gem(A), 'data: ' + json.dumps({"error": {"message": "Echo: " + USER_MARKER, "code": "server_error"}})]),
    "instream_quota": sse([gem(A), 'data: {"error":{"message":"You exceeded your current quota","code":"insufficient_quota"}}']),
    "empty_stop":     sse([gem(None, "stop"), DONE]),
    "fence_only":     sse([gem("```\n```", "stop"), DONE]),
    "control_chars":  sse([gem("ls\x1b[2J\x08 done\nNext\tline", "stop"), DONE]),
    # Gemini's array-wrapped error inside a stream, and a chunk with two elements in one array
    "instream_gemini_array_error": sse([gem(A), 'data: [{"error":{"code":429,"message":"You exceeded your current quota","status":"RESOURCE_EXHAUSTED"}}]']),
    "multi_element_chunk": sse(["data: [" + gem("Please review ")[6:] + "," + gem("every line of ")[6:] + "]", gem("the PR today.", "stop"), DONE]),
}
ERRORS = {
    "http503_gemini_array": (503, [{"error": {"code": 503, "message": "The model is overloaded. " + USER_MARKER, "status": "UNAVAILABLE"}}]),
    "http429_prose_status": (429, [{"error": {"code": 429, "message": "You exceeded your current quota", "status": USER_MARKER + " wxyz"}}]),
    "http400": (400, {"error": {"message": "Invalid value in request: " + USER_MARKER, "code": "invalid_request"}}),
    "http400_gemini_array": (400, [{"error": {"code": 400, "message": "API key not valid. " + USER_MARKER, "status": "INVALID_ARGUMENT"}}]),
    "http401": (401, {"error": {"message": "Incorrect API key provided: sk-proj-ab12****wxyz", "code": "invalid_api_key"}}),
    "http429_quota": (429, {"error": {"message": "You exceeded your current quota", "code": "insufficient_quota"}}),
    "http429_gemini_array": (429, [{"error": {"code": 429, "message": "You exceeded your current quota", "status": "RESOURCE_EXHAUSTED"}}]),
    "http500": (500, {"error": {"message": "internal"}}),
    "http404_model": (404, {"error": {"message": "The model does not exist. " + USER_MARKER, "type": "invalid_request_error", "code": "model_not_found"}}),
    "http404_gemini_array": (404, [{"error": {"code": 404, "message": "This model is no longer available. " + USER_MARKER, "status": "NOT_FOUND"}}]),
    "http400_model": (400, {"error": {"message": "decommissioned " + USER_MARKER, "code": "model_decommissioned"}}),
    "http403_model": (403, {"error": {"message": "blocked " + USER_MARKER, "code": "model_permission_blocked_org"}}),
    "json_ok": (200, {"choices": [{"index": 0, "message": {"role": "assistant", "content": ""}, "finish_reason": "length"}]}),
    "json_nochoices": (200, {"choices": []}),
}
HITS = []

def handle(conn):
    try:
        data = b""
        while b"\r\n\r\n" not in data:
            data += conn.recv(65536)
        head, body = data.split(b"\r\n\r\n", 1)
        n = 0
        for h in head.split(b"\r\n"):
            if h.lower().startswith(b"content-length:"): n = int(h.split(b":")[1])
        while len(body) < n: body += conn.recv(65536)
        path = head.split(b" ")[1].decode().strip("/")
        name, _, opt = path.partition("/")
        print("HIT", path, "bytes=%d" % len(body), flush=True)
        try: print("BODY", body.decode()[:3000].replace("\n", " "), flush=True)
        except Exception: pass
        hdr = lambda s, ct, extra="": ("HTTP/1.1 %s\r\nContent-Type: %s\r\n%sConnection: close\r\n\r\n" % (s, ct, extra)).encode()
        if name in ERRORS:
            code, obj = ERRORS[name]
            b = json.dumps(obj).encode()
            conn.sendall(hdr("%d X" % code, "application/json", "Content-Length: %d\r\n" % len(b)) + b)
        elif name == "not_stream":
            b = b'{"choices":[{"message":{"content":"x"}}]}'
            conn.sendall(hdr("200 OK", "application/json", "Content-Length: %d\r\n" % len(b)) + b)
        elif name == "redirect_cross":
            conn.sendall(hdr("307 Temporary Redirect", "text/plain", "Location: http://127.0.0.1:%s/clean_openai\r\nContent-Length: 0\r\n" % opt))
        elif name == "chunked_reset":
            conn.sendall(hdr("200 OK", "text/event-stream", "Transfer-Encoding: chunked\r\n"))
            p = sse([gem(A)]); conn.sendall(b"%x\r\n" % len(p) + p + b"\r\n"); time.sleep(0.3)
        elif name == "stall":
            conn.sendall(hdr("200 OK", "text/event-stream")); conn.sendall(sse([gem(A)])); time.sleep(30)
        elif name == "slow":
            # a clean reply that arrives after `opt` seconds, for focus-change tests
            time.sleep(float(opt or 3)); conn.sendall(hdr("200 OK", "text/event-stream") + sse([gem("POLISHED RESULT.", "stop"), DONE]))
        elif name == "echo":
            conn.sendall(hdr("200 OK", "text/event-stream") + sse([gem("POLISHED RESULT.", "stop"), DONE]))
        elif name in SCEN:
            conn.sendall(hdr("200 OK", "text/event-stream"))
            p = SCEN[name]
            step = 7 if name == "clean_unicode" else len(p)  # split multibyte characters across packets
            for i in range(0, len(p), step):
                conn.sendall(p[i:i + step]); time.sleep(0.002 if step == 7 else 0)
        else:
            conn.sendall(hdr("404 Not Found", "text/plain"))
    except Exception as e:
        print("ERR", e, flush=True)
    finally:
        conn.close()

s = socket.socket(); s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
s.bind(("127.0.0.1", int(sys.argv[1]))); s.listen(50)
print("listening", flush=True)
while True:
    c, _ = s.accept(); threading.Thread(target=handle, args=(c,), daemon=True).start()
