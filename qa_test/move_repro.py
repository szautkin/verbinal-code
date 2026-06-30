#!/usr/bin/env python3
"""Reproduce the base-move snap-back via MCP: capture BEFORE, move a base by its real id, capture AFTER,
then restore. Drives the running GUI through the `VerbinalCode mcp` stdio↔socket bridge."""
import json, subprocess, select, time, sys, base64

BIN = sys.argv[1] if len(sys.argv) > 1 else \
    "/Users/szautkin/Library/Developer/Xcode/DerivedData/native-dzgjnxjouorzbygqblbnswyonuau/Build/Products/Debug/VerbinalCode"

class Bridge:
    def __init__(self, binpath, timeout=15.0):
        self.p = subprocess.Popen([binpath, "mcp"], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                  stderr=subprocess.DEVNULL, text=True, bufsize=1)
        self.timeout = timeout; self._id = 0
    def _send(self, o): self.p.stdin.write(json.dumps(o) + "\n"); self.p.stdin.flush()
    def _recv(self, want, timeout):
        deadline = time.time() + timeout
        while time.time() < deadline:
            r, _, _ = select.select([self.p.stdout], [], [], max(0.05, deadline - time.time()))
            if not r: continue
            line = self.p.stdout.readline()
            if line == "": return {"error": "bridge closed stdout"}
            line = line.strip()
            if not line: continue
            try: msg = json.loads(line)
            except Exception: continue
            if msg.get("id") == want: return msg
        return {"error": "timeout id %s" % want}
    def rpc(self, method, params=None):
        self._id += 1; rid = self._id
        self._send({"jsonrpc": "2.0", "id": rid, "method": method, "params": params or {}})
        return self._recv(rid, self.timeout)
    def initialize(self):
        r = self.rpc("initialize", {"protocolVersion": "2024-11-05", "capabilities": {},
                                    "clientInfo": {"name": "repro", "version": "0"}})
        self._send({"jsonrpc": "2.0", "method": "notifications/initialized"})
        return r
    def call(self, tool, args=None):
        return self.rpc("tools/call", {"name": tool, "arguments": args or {}}).get("result", {})
    def close(self):
        try: self.p.stdin.close(); self.p.wait(timeout=3)
        except Exception: self.p.kill()

def text_of(res): return "".join(c.get("text", "") for c in res.get("content", []) if c.get("type") == "text")
def save_image(res, path):
    for c in res.get("content", []):
        if c.get("type") == "image":
            open(path, "wb").write(base64.b64decode(c["data"])); return True
    return False

b = Bridge(BIN)
init = b.initialize()
print("init:", "ok" if "result" in init else init)

b.call("set_bases", {"on": True}); time.sleep(1.5)
res = b.call("list_bases")
try:
    parsed = json.loads(text_of(res))
    bases = parsed.get("bases", parsed) if isinstance(parsed, dict) else parsed
except Exception: bases = []
print("bases:", [(x.get("id"), x.get("name"), x.get("files")) for x in bases][:14])
if not bases:
    print("NO BASES — is the app running with a repo + bases mode? bailing."); b.close(); sys.exit(1)

target = next((x for x in bases if (x.get("files") or 0) > 0), bases[0])
bid = target["id"]
print("MOVING base:", bid, target.get("name"), "files", target.get("files"))

res = b.call("capture_scene", {"width": 1000, "height": 760})
print("before:", "saved /tmp/vc_before.png" if save_image(res, "/tmp/vc_before.png") else ("TEXT: " + text_of(res)[:200]))

print("move_plate dx=40:", text_of(b.call("move_plate", {"module": bid, "dx": 40, "dz": 0})))
time.sleep(2.2)  # rebuild settles off-main

res = b.call("capture_scene", {"width": 1000, "height": 760})
print("after:", "saved /tmp/vc_after.png" if save_image(res, "/tmp/vc_after.png") else ("TEXT: " + text_of(res)[:200]))

print("restore dx=-40:", text_of(b.call("move_plate", {"module": bid, "dx": -40, "dz": 0})))
time.sleep(1.0)
b.close()
print("DONE")
