#!/usr/bin/env python3
"""Calibrate capture_scene: does it reflect ANY manipulation? Capture, then apply changes of decreasing
magnitude (layout toggle → camera frame → plate move), capturing + hashing after each."""
import json, subprocess, select, time, sys, base64, hashlib

BIN = "/Users/szautkin/Library/Developer/Xcode/DerivedData/native-dzgjnxjouorzbygqblbnswyonuau/Build/Products/Debug/VerbinalCode"

class Bridge:
    def __init__(s, b, t=15.0):
        s.p = subprocess.Popen([b, "mcp"], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                               stderr=subprocess.DEVNULL, text=True, bufsize=1); s.t = t; s.i = 0
    def _send(s, o): s.p.stdin.write(json.dumps(o) + "\n"); s.p.stdin.flush()
    def rpc(s, m, par=None):
        s.i += 1; rid = s.i
        s._send({"jsonrpc": "2.0", "id": rid, "method": m, "params": par or {}})
        dl = time.time() + s.t
        while time.time() < dl:
            r, _, _ = select.select([s.p.stdout], [], [], 0.2)
            if not r: continue
            ln = s.p.stdout.readline().strip()
            if not ln: continue
            try: msg = json.loads(ln)
            except: continue
            if msg.get("id") == rid: return msg
        return {"error": "timeout"}
    def init(s):
        r = s.rpc("initialize", {"protocolVersion": "2024-11-05", "capabilities": {}, "clientInfo": {"name": "c", "version": "0"}})
        s._send({"jsonrpc": "2.0", "method": "notifications/initialized"}); return r
    def call(s, tool, args=None): return s.rpc("tools/call", {"name": tool, "arguments": args or {}}).get("result", {})

def text_of(res): return "".join(c.get("text", "") for c in res.get("content", []) if c.get("type") == "text")
def cap_hash(res):
    for c in res.get("content", []):
        if c.get("type") == "image": return hashlib.md5(base64.b64decode(c["data"])).hexdigest()[:12]
    return "NO-IMAGE:" + text_of(res)[:60]

b = Bridge(BIN); print("init:", "ok" if "result" in b.init() else "FAIL")
def cap(label):
    h = cap_hash(b.call("capture_scene", {"width": 800, "height": 600}))
    print(f"  capture[{label}] = {h}"); return h

b.call("set_bases", {"on": True}); time.sleep(1.5)
bases = json.loads(text_of(b.call("list_bases"))).get("bases", [])
bid = next((x["id"] for x in bases if (x.get("files") or 0) > 4), bases[0]["id"])
print("base under test:", bid)

print("[A] baseline"); h0 = cap("baseline")
print("[B] set_bases OFF (huge layout change)"); b.call("set_bases", {"on": False}); time.sleep(2.5); hB = cap("bases-off")
print("[C] set_bases ON again"); b.call("set_bases", {"on": True}); time.sleep(2.5); hC = cap("bases-on")
print("[D] focus_base (camera frames it)"); b.call("focus_base", {"base": bid}); time.sleep(1.8); hD = cap("focus")
print("[E] move_plate dx=60"); print("   ", text_of(b.call("move_plate", {"module": bid, "dx": 60, "dz": 0}))); time.sleep(2.5); hE = cap("moved")
print("   restore:", text_of(b.call("move_plate", {"module": bid, "dx": -60, "dz": 0}))); time.sleep(1.0)

print("\nVERDICT:")
print("  bases OFF changed capture:", hB != h0, "(if False → capture is FROZEN, useless for diffs)")
print("  focus_base changed capture:", hD != hC, "(camera move reflected?)")
print("  move_plate changed capture:", hE != hD, "(THE move — if False while others True → move is a no-op = the bug)")
