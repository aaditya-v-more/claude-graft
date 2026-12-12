# Drives the Pi on this Mac, with pi-anthropic-auth and Graft's add-on, through
# a built graft-relay to a stand-in for the service: which account answered each
# of Pi's requests, the summaries pi-cold-compact asks for included, and where
# Pi's requests go once the relay is gone. Pi's own login, settings and sessions
# are left alone: Pi runs on a scratch folder with a made-up login, and anything
# bound for the real service stops at a stand-in proxy that refuses it.
import hashlib, http.server, json, os, queue, re, shutil, socket, socketserver, subprocess, sys, tempfile, threading, time
from pathlib import Path

RELAY = os.path.abspath(sys.argv[1])
ADD_ON = os.path.abspath(sys.argv[2])
PI_HOME = os.path.expanduser("~/.pi/agent")
failures = 0
checks = 0

def check(condition, what):
    global failures, checks
    checks += 1
    if not condition:
        failures += 1
        print("  FAIL", what)

def installed(name):
    """The folder Pi installed a package into, found from Pi's own list of them."""
    try:
        packages = json.load(open(os.path.join(PI_HOME, "settings.json"))).get("packages", [])
    except (OSError, ValueError):
        return None
    for entry in packages:
        source = entry if isinstance(entry, str) else (entry or {}).get("source", "")
        kind, _, rest = source.partition(":")
        if name not in rest:
            continue
        if kind == "npm":
            path = os.path.join(PI_HOME, "npm", "node_modules", re.sub(r"(?<=.)@[^/]*$", "", rest))
        elif kind == "git":
            path = os.path.join(PI_HOME, "git", re.sub(r"@[^/]*$", "", rest))
        else:
            path = source
        if os.path.isdir(path):
            return path
    return None

def package_version(folder):
    if folder:
        try:
            version = json.loads((Path(folder) / "package.json").read_text()).get("version", "")
            match = re.match(r"^(\d+)\.(\d+)\.(\d+)", version)
            if match:
                return tuple(map(int, match.groups()))
        except (OSError, ValueError):
            pass
    return ()

PI = shutil.which("pi") or os.path.join(PI_HOME, "bin", "pi")
SHAPER = installed("pi-anthropic-auth")
COLD = installed("pi-cold-compact")
# Both extensions would try to write the same summary from 0.4 onward.
cold_fallback = package_version(COLD) >= (0, 4, 0)
KEEPER = None if cold_fallback else installed("pi-cache-keeper")
keeper_fallback = KEEPER and package_version(KEEPER) < (0, 12, 0)
if not os.path.exists(PI) or not SHAPER:
    sys.exit("needs Pi with @gotgenes/pi-anthropic-auth installed")
version = subprocess.run([PI, "--version"], capture_output=True, text=True, check=True).stdout.strip()
release = re.fullmatch(r"v?(\d+)\.(\d+)\.(\d+)", version)
before_threads = release is not None and tuple(map(int, release.groups())) < (1, 5, 1)
print("Pi", version, "with", ", ".join(os.path.basename(p) for p in [SHAPER, COLD, KEEPER] if p))
if before_threads:
    print("  this Pi predates threads and sends the whole conversation on each turn")
if not COLD:
    print("  pi-cold-compact is not installed: its checks are skipped")

PI_LOGIN = "sk-ant-oat01-" + "made-up-for-the-check-" * 3
LENT = "lent-login"
SESSION_MODEL = "claude-opus-5-5"
SUMMARY_MODEL = "claude-haiku-5-5"

def digest(token):
    return hashlib.sha256(token.encode()).hexdigest()

def free_port():
    s = socket.socket(); s.bind(("127.0.0.1", 0)); port = s.getsockname()[1]; s.close(); return port

seen = []

def answer_stream(model):
    def event(name, data):
        return f"event: {name}\ndata: {json.dumps(data)}\n\n".encode()
    # Large enough that pi-cold-compact counts the conversation as worth compacting.
    usage = {"input_tokens": 3000, "output_tokens": 1}
    return b"".join([
        event("message_start", {"type": "message_start", "message": {
            "id": f"msg_{len(seen)}", "type": "message", "role": "assistant", "model": model, "content": [],
            "stop_reason": None, "stop_sequence": None, "usage": usage}}),
        event("content_block_start", {"type": "content_block_start", "index": 0,
                                      "content_block": {"type": "text", "text": ""}}),
        event("content_block_delta", {"type": "content_block_delta", "index": 0,
                                      "delta": {"type": "text_delta", "text": "Done."}}),
        event("content_block_stop", {"type": "content_block_stop", "index": 0}),
        event("message_delta", {"type": "message_delta", "delta": {"stop_reason": "end_turn", "stop_sequence": None},
                                "usage": {"output_tokens": 2}}),
        event("message_stop", {"type": "message_stop"}),
    ])

class Service(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    def log_message(self, *args): pass

    def do_POST(self):
        length = int(self.headers.get("Content-Length") or 0)
        body = self.rfile.read(length) if length else b""
        try:
            request = json.loads(body)
        except ValueError:
            request = {}
        text = body.decode("utf-8", "replace")
        entrypoint = re.search(r"cc_entrypoint=([^;\"\\\s]*)", text)
        messages = request.get("messages") or []
        seen.append({"path": self.path, "host": self.headers.get("Host"),
                     "token": (self.headers.get("Authorization") or "")[7:], "model": request.get("model"),
                     "shaped": "x-anthropic-billing-header:" in text,
                     "entrypoint": entrypoint.group(1) if entrypoint else None,
                     "thread": (request.get("thread") or {}).get("type"),
                     "messages": len(messages),
                     "previous_reply": any(m.get("role") == "assistant" and "Done." in str(m.get("content"))
                                           for m in messages)})
        payload = answer_stream(request.get("model") or "")
        self.send_response(200)
        for name, value in [("anthropic-ratelimit-unified-status", "allowed"),
                            ("anthropic-ratelimit-unified-5h-utilization", "0.1"),
                            ("anthropic-ratelimit-unified-7d-utilization", "0.1"),
                            ("anthropic-ratelimit-unified-5h-reset", str(int(time.time() + 3600))),
                            ("anthropic-ratelimit-unified-7d-reset", str(int(time.time() + 86400)))]:
            self.send_header(name, value)
        self.send_header("Content-Type", "text/event-stream")
        self.send_header("Content-Length", str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)

    do_GET = do_POST

service = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Service)
threading.Thread(target=service.serve_forever, daemon=True).start()

# Everything bound for the internet comes here, is written down and refused.
outside = []
class Outside(socketserver.StreamRequestHandler):
    def handle(self):
        outside.append(self.rfile.readline().decode("latin-1").strip())
        self.wfile.write(b"HTTP/1.1 403 Forbidden\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
proxy = socketserver.ThreadingTCPServer(("127.0.0.1", 0), Outside)
proxy.daemon_threads = True
threading.Thread(target=proxy.serve_forever, daemon=True).start()

work = tempfile.mkdtemp(prefix="pi-")
support = os.path.join(work, "support")
os.makedirs(support)
port = free_port()
relay_socket = os.path.join(work, "r.sock")
relay = subprocess.Popen([RELAY, "--support", support, "--port", str(port), "--socket", "r.sock",
                          "--upstream-loopback-port", str(service.server_address[1]),
                          "--projects", os.path.join(work, "projects"),
                          "--command-line-settings", os.path.join(work, "settings.json")],
                         cwd=work, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
for _ in range(100):
    if os.path.exists(relay_socket): break
    time.sleep(0.05)

def control(command):
    s = socket.socket(socket.AF_UNIX); s.settimeout(5)
    s.connect(relay_socket)
    s.sendall(json.dumps(command).encode() + b"\n")
    data = b""
    while not data.endswith(b"\n"):
        chunk = s.recv(65536)
        if not chunk: break
        data += chunk
    s.close()
    return json.loads(data)

control({"configure": {"enabled": True, "first": ["B"], "members": [
    {"id": "pi", "name": "Pi", "identify": [digest(PI_LOGIN)], "token": None, "borrowsFrom": ["B"]},
    {"id": "B", "name": "B", "identify": [digest(LENT)], "token": LENT,
     "limits": {"fiveHour": 0.1, "week": 0.1, "observed": time.time() + 20 - 978307200,
                "weekReset": time.time() + 86400 - 978307200}},
]}})

# The add-on as Graft places it, pointed at this relay instead of the real one.
source = open(ADD_ON).read()
copy = source.replace("const PORT = 47823;", f"const PORT = {port};")
copy = copy.replace('join(homedir(), "Library/Application Support/ClaudeGraft/pool/relay.sock")',
                    json.dumps(relay_socket))
check(copy.count(f"const PORT = {port};") == 1 and json.dumps(relay_socket) in copy,
      "the add-on's port and socket are where this check expects them")
add_on = os.path.join(work, "claude-graft.ts")
open(add_on, "w").write(copy)

agent = os.path.join(work, "agent")
os.makedirs(agent)
with open(os.path.join(agent, "auth.json"), "w") as f:
    json.dump({"anthropic": {"type": "oauth", "access": PI_LOGIN, "refresh": "sk-ant-ort01-made-up",
                             "expires": int((time.time() + 86400) * 1000)}}, f)
os.chmod(os.path.join(agent, "auth.json"), 0o600)
cold_settings = {"minTokens": 1000, "label": "claude-desktop"}
keeper_settings = {"modelData": False, "compactBeforeExpiry": False}
if cold_fallback:
    cold_settings["fallbackModel"] = "anthropic/" + SUMMARY_MODEL
elif keeper_fallback:
    keeper_settings["fallbackCompactionModel"] = "anthropic/" + SUMMARY_MODEL
with open(os.path.join(agent, "settings.json"), "w") as f:
    json.dump({"defaultProvider": "anthropic", "defaultModel": SESSION_MODEL,
               # Something to summarize after a single exchange.
               "compaction": {"keepRecentTokens": 1},
               "coldCompact": cold_settings, "cacheKeeper": keeper_settings}, f)
with open(os.path.join(agent, "models.json"), "w") as f:
    # A cache that lasts four seconds, so a conversation goes cold without the wait.
    json.dump({"providers": {"anthropic": {"modelOverrides": {
        model: {"promptCache": {"short": 4, "long": 4}} for model in (SESSION_MODEL, SUMMARY_MODEL)}}}}, f)
folder = os.path.join(work, "folder")
os.makedirs(folder)

refused = f"http://127.0.0.1:{proxy.server_address[1]}"
env = {key: value for key, value in os.environ.items()
       if not key.lower().endswith("_proxy") and key != "PI_CACHE_RETENTION"}
env.update(PI_CODING_AGENT_DIR=agent, PI_OFFLINE="1", PI_SKIP_VERSION_CHECK="1", PI_TELEMETRY="0",
           HTTPS_PROXY=refused, HTTP_PROXY=refused, https_proxy=refused, http_proxy=refused,
           NO_PROXY="127.0.0.1,localhost", no_proxy="127.0.0.1,localhost")
command = [PI, "--mode", "rpc", "-ne", "--no-mcp", "-ns", "-np", "-e", SHAPER]
for extension in [COLD, KEEPER]:
    if extension: command += ["-e", extension]
command += ["-e", add_on, "--session-dir", os.path.join(work, "sessions"), "--model", "anthropic/" + SESSION_MODEL]
log = open(os.path.join(work, "pi.log"), "w")
pi = subprocess.Popen(command, cwd=folder, env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                      stderr=log, text=True, bufsize=1)
lines = queue.Queue()
said = []
def read():
    for line in pi.stdout:
        try:
            lines.put(json.loads(line))
        except ValueError:
            pass
threading.Thread(target=read, daemon=True).start()

def send(message):
    pi.stdin.write(json.dumps(message) + "\n"); pi.stdin.flush()

def until(wanted, limit=60):
    end = time.time() + limit
    while time.time() < end:
        try:
            event = lines.get(timeout=0.5)
        except queue.Empty:
            continue
        if event.get("type") == "extension_ui_request" and event.get("method") == "notify":
            said.append(event.get("message") or "")
        if wanted(event):
            return event
    return None

def ask(text, limit=60):
    before = len(seen)
    send({"type": "prompt", "message": text})
    ended = until(lambda e: e.get("type") == "agent_end", limit)
    return ended, seen[before:]

def session_id():
    send({"id": "state", "type": "get_state"})
    state = until(lambda e: e.get("id") == "state")
    return ((state or {}).get("data") or {}).get("sessionId")

def sessions():
    return {s["id"]: s for s in control({}).get("sessions", [])}

def records(file):
    if file.is_file():
        with file.open() as rows:
            for row in rows:
                yield json.loads(row)

try:
    first = session_id()
    check(bool(first), "Pi starts and says which session it is in")
    ended, went = ask("Reply with the word ready.")
    # Straight after, while the cache is warm: pi-cold-compact leaves it alone.
    again, more = ask("Reply with the word again.")
    check(ended is not None and len(went) == 1, "a message from Pi is answered, in one request")
    check(again is not None and len(more) == 1, "and so is the next, sent while the cache is warm")
    one = went[0] if went else {}
    check(one.get("token") == LENT, "that request is answered by the account Pi draws on, not Pi's own")
    check(one.get("path") == "/v1/messages?beta=true" and one.get("host") == "api.anthropic.com",
          "and reaches the service at its own address, without the relay's door in the path")
    check(one.get("shaped") is True, "pi-anthropic-auth shaped it the way a subscription login is taken")
    follow = more[0] if more else {}
    if before_threads:
        check(one.get("thread") is None and follow.get("thread") is None and follow.get("previous_reply")
                and 0 < one.get("messages", 0) < follow.get("messages", 0),
              "Pi sends the earlier answer with the follow-up on versions before threads")
    else:
        # A turn can be more than one message, even when it carries only the new prompt.
        check(one.get("thread") == "create" and follow.get("thread") == "continue" and not follow.get("previous_reply")
                and 0 < follow.get("messages", 0) <= one.get("messages", 0),
              "Pi keeps the conversation on the service as a thread, the second time sending only the new turn")
    check(follow.get("token") == LENT and follow.get("shaped") is True,
          "and that follow-up is shaped and answered by the same account")
    if COLD:
        check(one.get("entrypoint") == "claude-desktop",
              f"pi-cold-compact's label went out with it ({one.get('entrypoint')})")
    recorded = sessions().get(first) or {}
    check(recorded.get("from") == "pi" and recorded.get("servedBy") == "B",
          "the relay records the conversation under Pi's own session id, as Pi's, answered by the lender")
    check(not any("api.anthropic.com" in line for line in outside),
          "nothing of Pi's went to the service directly while the relay took it")

    if COLD:
        time.sleep(5)
        ended, went = ask("Reply with the word back.", limit=90)
        if cold_fallback:
            # Recent versions leave the notice to Pi and record the chosen model on disk.
            check(any(r.get("session") == first and r.get("outcome") == "fallback"
                      and r.get("by") == "anthropic/" + SUMMARY_MODEL
                      for r in records(Path(agent) / "cold-compact.jsonl")),
                  "pi-cold-compact chose the fallback model in the original session")
        else:
            check(any("compacting" in line for line in said),
                  "coming back to a conversation gone cold, pi-cold-compact compacts it first")
            card = next((line for line in said if "Cold compact" in line), "")
            check(card != "" and "failed" not in card, f"and says it did ({card[:100]})")
        check(any(r.get("type") == "compaction" and r.get("summary")
                  for file in Path(work, "sessions").rglob("*.jsonl") for r in records(file)),
              "Pi saved a summary before answering the returning message")
        check(ended is not None and len(went) >= 2,
              f"the summary and the message both went out ({len(went)} requests)")
        check(all(w.get("token") == LENT and w.get("shaped") for w in went),
              "both were answered by the account Pi draws on, shaped as before")
        summary_model = SUMMARY_MODEL if cold_fallback or keeper_fallback else SESSION_MODEL
        check(len(went) >= 2 and all(w.get("model") == summary_model for w in went[:-1])
              and went[-1].get("model") == SESSION_MODEL,
              "the configured summary model answered first and the session model handled the message")
        recorded = sessions()
        check(set(recorded) == {first} and recorded[first].get("servedBy") == "B",
              "and all of it stayed in one conversation, on one account")

    send({"id": "new", "type": "new_session"})
    until(lambda e: e.get("id") == "new")
    second = session_id()
    ended, went = ask("Reply with the word new.")
    check(second and second != first and len(went) == 1 and went[0].get("token") == LENT,
          "a new session in the same Pi is answered by the lender too")
    recorded = sessions().get(second) or {}
    check(recorded.get("from") == "pi" and recorded.get("servedBy") == "B",
          "under its own session id")

    relay.terminate()
    relay.wait(timeout=10)
    before = len(seen)
    send({"type": "prompt", "message": "Reply with the word direct."})
    end = time.time() + 30
    while time.time() < end and not any("api.anthropic.com" in line for line in outside):
        time.sleep(0.2)
    send({"type": "abort"})
    check(any(line.startswith("CONNECT api.anthropic.com:443") for line in outside),
          "once the relay is gone, a session that started with it goes to the service directly")
    check(len(seen) == before, "and sends nothing to the relay's port")
finally:
    if failures:
        print("  the stand-in saw:", *[{k: v for k, v in w.items() if k != "token"} | {"lent": w["token"] == LENT}
                                       for w in seen], sep="\n    ")
        print("  Pi said:", *said, sep="\n    ")
    if pi.poll() is None:
        try:
            pi.stdin.close()
            pi.wait(timeout=10)
        except Exception:
            pi.kill()
    if relay.poll() is None:
        relay.terminate()
    service.shutdown()
    proxy.shutdown()
    log.close()
    if failures:
        print("  Pi's log ends:", *open(os.path.join(work, "pi.log")).read().splitlines()[-15:], sep="\n    ")
    shutil.rmtree(work, ignore_errors=True)

if failures:
    print(f"{failures} of {checks} checks failed")
    sys.exit(1)
print(f"all {checks} checks passed")
