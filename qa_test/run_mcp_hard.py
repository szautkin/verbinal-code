#!/usr/bin/env python3
"""
Verbinal Code — MCP tools HARD QA harness (implements mcp-tools-hard-test-plan.md).

Where run_mcp_tools.py proves COVERAGE (every tool once, restore), this proves ROBUSTNESS:
latency budgets (cold vs warm), an adversarial input matrix with per-call liveness, the
liveness-cross-checked HANG protocol (two connections — never a 4-minute guess), determinism,
cross-tool semantic consistency, concurrency / the render-decoupling invariant, full-state
restoration with a field-level diff, capture integrity, and the regression guards from the
June-2026 false "hang" report.

Usage:
    python3 run_mcp_hard.py --bin /path/to/VerbinalCode [--repo /path/to/repo] [--scale 1.0]

Verdicts: PASS · FAIL (app defect) · HBUG (the test is wrong) · SKIP (explained).
Exit code 0 only when GREEN (no FAIL/HBUG, baseline restored).
"""
import argparse, json, os, select, subprocess, sys, time, hashlib, base64, threading, datetime


# Changes take a `why` (the server lists it as required for every change tool). The harness gives one to every such call
# itself, so each phase keeps calling tools exactly as before. Learned from tools/list right after the handshake.
QA_WHY = "Verbinal Code QA harness: exercising this tool against a test repo (restored afterwards)."
def with_why(params, needs_why):
    if params and params.get("name") in needs_why:
        args = dict(params.get("arguments") or {})
        args.setdefault("why", QA_WHY)
        params = dict(params, arguments=args)
    return params

# ---- one bridge = one VerbinalCode-mcp subprocess = one socket connection to the app ----------
class Bridge:
    def __init__(self, binpath):
        self.p = subprocess.Popen([binpath, "mcp"], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                  stderr=subprocess.DEVNULL, text=True, bufsize=1, env=dict(os.environ))
        self._id = 0; self.dead = False; self.needs_why = set()
    def _send(self, obj):
        self.p.stdin.write(json.dumps(obj) + "\n"); self.p.stdin.flush()
    def send(self, method, params=None):
        """Send a request, return its id WITHOUT waiting (for interleaving). None if the bridge is dead."""
        self._id += 1; rid = self._id
        if method == "tools/call": params = with_why(params, self.needs_why)
        try:
            self._send({"jsonrpc": "2.0", "id": rid, "method": method, "params": params or {}})
        except (BrokenPipeError, OSError, ValueError):
            self.dead = True; return None
        return rid
    def send_raw_line(self, line):
        self.p.stdin.write(line + "\n"); self.p.stdin.flush()
    def recv(self, want_id, timeout):
        deadline = time.time() + timeout
        while time.time() < deadline:
            r, _, _ = select.select([self.p.stdout], [], [], max(0.02, deadline - time.time()))
            if not r: continue
            line = self.p.stdout.readline()
            if line == "": return {"error": {"message": "bridge closed stdout"}}, True
            line = line.strip()
            if not line: continue
            try: msg = json.loads(line)
            except json.JSONDecodeError: continue
            if msg.get("id") == want_id: return msg, False
        return {"error": {"message": "TIMEOUT"}}, True
    def rpc(self, method, params=None, timeout=20.0):
        rid = self.send(method, params); return self.recv(rid, timeout)
    def initialize(self):
        r, _ = self.rpc("initialize", {"protocolVersion": "2024-11-05", "clientInfo": {"name": "qa-hard", "version": "0"}})
        self._send({"jsonrpc": "2.0", "method": "notifications/initialized"})
        # Every tool but describe_app needs an allowed session: the person allows it in the app's window, or a dev
        # binary run with VERBINAL_MCP_AUTOAPPROVE=1 allows it at once (and says so in the session log).
        self.rpc("tools/call", {"name": "start_session", "arguments": {
            "agent": "Verbinal Code QA hard harness", "purpose": "Stress the MCP tools against the repo under test."}},
            timeout=180.0)
        listed, _ = self.rpc("tools/list", timeout=10)
        self.needs_why = {t["name"] for t in (listed.get("result") or {}).get("tools", [])
                          if "why" in (t.get("inputSchema") or {}).get("required", [])}
        return r
    def close(self):
        try: self.p.stdin.close()
        except Exception: pass
        try: self.p.wait(timeout=3)
        except Exception: self.p.kill()

def parse(msg):
    """-> (rpc_error_dict_or_None, isError, text, payload, images)"""
    if "error" in msg: return msg["error"], None, "", None, []
    res = msg.get("result", {})
    text = "".join(c.get("text", "") for c in res.get("content", []) if c.get("type") == "text")
    imgs = [c for c in res.get("content", []) if c.get("type") == "image"]
    payload = text
    try: payload = json.loads(text)
    except Exception: pass
    return None, res.get("isError"), text, payload, imgs

ERR_MARKERS = ("error", "unknown ", "no such ", "path escapes", "could not read", "no repo",
               "no function", "no node", "required", "must be", "invalid", "not a ")
def is_tool_error(text):
    t = (text or "").lower()
    return any(m in t for m in ERR_MARKERS)

# ---- budgets (ms), grounded in measurement; HARD_* env overrides ------------------------------
HANG_CEILING_MS = float(os.environ.get("HARD_HANG_CEILING_MS", 20000))
def budget(tool, scale):
    fast = 250; struct = 500; grammar_cold = 800; grammar_warm = 50
    heavy = 3000; relayout = 4000; reanalyze = 5000; capture = 5000
    table = {
        "find_cycles": heavy,
        "set_bases": relayout, "cluster_into_bases": relayout, "list_bases": relayout,
        "set_galaxy": relayout, "set_plates": relayout, "apply_onion_layout": relayout,
        "collapse_all_bases": relayout, "set_base_collapsed": relayout, "focus_base": relayout,
        "reanalyze": reanalyze, "load_repo": reanalyze, "open_project": reanalyze,
        "view_repo_at_commit": reanalyze, "return_to_live": reanalyze,
        "capture_scene": capture,
        "classify_node": grammar_cold, "list_paradigms": grammar_cold,
        "get_structure": struct, "get_node": struct, "find_nodes": struct,
        "get_dependencies": struct, "list_functions": struct,
    }
    return table.get(tool, fast) * scale

class HardQA:
    def __init__(self, a, b, repo, scale):
        self.a, self.b, self.repo, self.scale = a, b, repo, scale
        self.results = []   # (section, name, verdict, note)
        self.ctx = {}
        self.fail = 0; self.hbug = 0

    def rec(self, section, name, verdict, note=""):
        self.results.append((section, name, verdict, note))
        if verdict == "FAIL": self.fail += 1
        if verdict == "HBUG": self.hbug += 1
        sym = {"PASS": "PASS", "FAIL": "FAIL", "HBUG": "HBUG", "SKIP": "skip"}.get(verdict, "?")
        print(f"  {sym} {name:34} {note}")

    # ---- call with the §1 hang protocol -------------------------------------------------------
    def timed(self, tool, args=None):
        """Returns (latency_ms, rpc_err, isError, text, payload, imgs). Applies §1 on a stall."""
        rid = self.a.send("tools/call", {"name": tool, "arguments": args or {}})
        if rid is None:   # bridge A died (e.g. an oversized frame severed it) — don't crash the run
            return 0.0, {"dead": "bridge A closed"}, None, "", None, []
        t0 = time.time()
        msg, timed_out = self.a.recv(rid, HANG_CEILING_MS / 1000.0)
        dt = (time.time() - t0) * 1000
        if timed_out:
            # §1: liveness AND identity cross-check on connection B. A live probe is NOT enough to blame the
            # tool (the 2026-06-25 lesson) — disambiguate with the reached instance's pid.
            lv, lto = self.b.rpc("tools/call", {"name": "get_current_view", "arguments": {}}, timeout=2.0)
            _, _, _, lpay, _ = parse(lv)
            alive = (not lto) and isinstance(lpay, dict) and bool(lpay.get("repo"))
            if not alive:
                verdict = "SERVER_WEDGED"
            else:
                bpid = (lpay.get("server") or {}).get("pid") if isinstance(lpay, dict) else None
                opening = self.ctx.get("server_pid")
                if opening is not None and bpid == opening:
                    verdict = f"HANG(tool-specific, fresh single instance pid={bpid})"
                else:
                    verdict = f"INDETERMINATE: STALE/DUPLICATE INSTANCE (probe pid={bpid} vs opening {opening})"
            return dt, {"hang": verdict}, None, "", None, []
        return (dt, *parse(msg))

    def call(self, tool, args=None):
        """Convenience: returns (ok, text, payload)."""
        dt, err, ie, text, payload, imgs = self.timed(tool, args)
        return (err is None and not is_tool_error(text)), text, payload

    # ---- §0 build hygiene ---------------------------------------------------------------------
    def s0_env(self, binpath, expect_min_tools=99):
        print("\n[§0] environment contract")
        r, _ = self.a.rpc("tools/list", timeout=10)
        names = [t.get("name") for t in r.get("result", {}).get("tools", [])]
        self.ctx["tools"] = set(names)
        self.rec("§0", "tools/list ≥99", "PASS" if len(names) >= expect_min_tools else "FAIL",
                 f"{len(names)} tools")
        init, _ = self.a.rpc("initialize", {"protocolVersion": "2024-11-05"})
        info = init.get("result", {}).get("serverInfo", {})
        self.rec("§0", "server name", "PASS" if info.get("name") == "verbinal-code" else "FAIL", str(info)[:60])
        # §0.2 instance identity — the server self-reports pid/build/buildStamp (in serverInfo AND
        # get_current_view). Record the opening pid; a change mid-run = a duplicate-instance hop (the #1 cause
        # of "it hangs for me"). This is what the 2026-06-25 reports couldn't see.
        _, _, vp = self.call("get_current_view")
        self.ctx["baseline_view"] = vp if isinstance(vp, dict) else {}
        srv = vp.get("server") if isinstance(vp, dict) else None
        if isinstance(srv, dict):
            self.ctx["server_pid"], stamp, build = srv.get("pid"), srv.get("buildStamp"), srv.get("build")
            print(f"       server: pid={self.ctx['server_pid']}  build={build}  stamp={stamp}")
            self.rec("§0.2", "server self-identifies", "PASS", f"pid={self.ctx['server_pid']}")
            # §0.1 STALE_BUILD vs the REACHED instance's buildStamp (authoritative — the running app, not --bin)
            self._stale_build_check(stamp)
        else:
            self.ctx["server_pid"] = None
            self.rec("§0.2", "server self-identifies", "FAIL",
                     "no `server` field in get_current_view — STALE build predating instance-identity, or wrong server")
            self._stale_build_check(None, binpath)
        self.rec("§0", "repo open", "PASS" if isinstance(vp, dict) and vp.get("repo") else "FAIL",
                 f"repo={vp.get('repo') if isinstance(vp, dict) else '?'}")
        ok, _, sp = self.call("get_repo_summary")
        self.ctx["summary"] = sp if isinstance(sp, dict) else {}
        print(f"       summary: {sp}")

    def _stale_build_check(self, server_stamp, binpath=None):
        """§0.1: any MCP source newer than the RUNNING server's build → STALE. Uses the server-reported
        buildStamp (the instance actually reached — authoritative) when available, else the --bin mtime."""
        try:
            if server_stamp and server_stamp != "?":
                ref = datetime.datetime.fromisoformat(server_stamp.replace("Z", "+00:00")).timestamp()
                ref_desc = f"server buildStamp {server_stamp}"
            elif binpath:
                ref = os.path.getmtime(binpath); ref_desc = "--bin mtime"
            else:
                return self.rec("§0.1", "STALE_BUILD tripwire", "SKIP", "no build reference")
            newer = []
            for root, _, files in os.walk(os.path.join(os.getcwd(), "native", "Sources", "VerbinalCode", "MCP")):
                for f in files:
                    if f.endswith(".swift") and os.path.getmtime(os.path.join(root, f)) > ref + 1:
                        newer.append(f)
            self.rec("§0.1", "STALE_BUILD tripwire", "PASS" if not newer else "FAIL",
                     f"fresh vs {ref_desc}" if not newer else f"MCP sources newer than the running build: {newer}")
        except Exception as e:
            self.rec("§0.1", "STALE_BUILD tripwire", "SKIP", f"can't compare ({e})")

    def derive(self):
        print("\n[derive valid, repo-derived inputs]")
        _, _, files = self.call("list_files", {"limit": 400})   # call() returns (ok, text, payload)
        flist = files if isinstance(files, list) else []
        # prefer a real source file (not the html/asset) for select/open
        self.ctx["FILE"] = next((f for f in flist if f.endswith((".ts", ".tsx", ".js", ".swift", ".py"))
                                 and "__tests__" not in f), flist[0] if flist else None)
        for kind, key in (("function", "FUNC"), ("folder", "DIR"), ("module", "PKG")):
            _, _, res = self.call("find_nodes", {"kind": kind, "limit": 3})
            nodes = res.get("nodes", []) if isinstance(res, dict) else []   # §14.4: the key is 'nodes'
            if kind == "function":
                self.ctx[key] = nodes[0]["id"] if nodes else None
            else:
                self.ctx[key] = (nodes[0].get("path") if kind == "folder" else nodes[0].get("name")) if nodes else None
        _, _, commits = self.call("list_commits", {"limit": 3})
        self.ctx["COMMIT"] = commits[0]["sha"] if isinstance(commits, list) and commits else None
        print("  " + ", ".join(f"{k}={self.ctx.get(k)}" for k in ("FILE", "FUNC", "DIR", "PKG", "COMMIT")))
        # §14.6 coverage floor: input derivation must succeed (else HBUG, not silent skip)
        for k in ("FILE", "FUNC", "DIR"):
            if not self.ctx.get(k):
                self.rec("§14.6", f"derive {k}", "HBUG", "input derivation failed — would silently skip tools")

    # ---- §3/§14 latency budgets + cold/warm ----------------------------------------------------
    def s3_budgets(self):
        print("\n[§3] latency budgets (cold vs warm)")
        FUNC, FILE = self.ctx.get("FUNC"), self.ctx.get("FILE")
        probes = [("get_current_view", {}), ("get_repo_summary", {}), ("list_files", {"limit": 50}),
                  ("get_structure", {"depth": 3}), ("find_nodes", {"kind": "function", "limit": 20}),
                  ("find_cycles", {}), ("list_paradigms", {})]
        if FUNC: probes.append(("classify_node", {"node": FUNC}))
        for tool, args in probes:
            dt, err, ie, text, payload, imgs = self.timed(tool, args)
            b = budget(tool, self.scale)
            if err and "hang" in err:
                self.rec("§3", tool, "FAIL", f"{err['hang']} after {dt:.0f}ms")
            else:
                self.rec("§3", tool, "PASS" if dt <= b else "FAIL", f"{dt:.0f}ms / {b:.0f}ms cold")

    def s14_cache_guard(self):
        print("\n[§14.2/3] regression guards")
        FUNC = self.ctx.get("FUNC")
        if FUNC:
            # Force a genuine COLD call: bump sceneVersion (set_background) to invalidate the cached
            # classifications, else an earlier probe leaves it warm and "cold" reads ~0 ms.
            self.timed("set_background", {"style": "neutral"})
            cold = self.timed("classify_node", {"node": FUNC})[0]
            warm = sorted(self.timed("classify_node", {"node": FUNC})[0] for _ in range(9))
            self.call("set_background", {"style": self.ctx["baseline_view"].get("background", "studio")})
            med = warm[len(warm)//2]
            # The guard: warm calls are cheap (a no-cache impl would recompute ~320 ms EVERY call). If cold was
            # genuinely slow, warm must also be ≪ cold.
            ok = med < 50 and (cold < 100 or med < cold * 0.5)
            self.rec("§14.2", "grammar cache (warm cheap)", "PASS" if ok else "FAIL",
                     f"cold={cold:.0f}ms warm_med={med:.1f}ms")
        # §14.3 set_material ≈ set_background (mechanically identical @Persisted setters). Measured FAIRLY:
        # alternate them so each has equal chance of landing behind a coalesced board rebuild (otherwise
        # whichever runs second eats the first's deferred rebuild and looks falsely slow). Compare medians.
        bgs, mts = [], []
        for i in range(6):
            bgs.append(self.timed("set_background", {"style": ["studio", "dark", "light", "neutral"][i % 4]})[0])
            mts.append(self.timed("set_material", {"finish": ["matte", "satin", "glossy"][i % 3]})[0])
        self.call("set_background", {"style": self.ctx["baseline_view"].get("background", "studio")})
        self.call("set_material", {"finish": self.ctx["baseline_view"].get("material", "matte")})
        bg = sorted(bgs)[len(bgs)//2]; mt = sorted(mts)[len(mts)//2]
        within = max(bg, mt) <= 3 * max(min(bg, mt), 5)   # within 3× (floor 5ms so sub-ms noise doesn't trip it)
        self.rec("§14.3", "set_material≈set_background", "PASS" if within else "FAIL",
                 f"bg_med={bg:.1f}ms material_med={mt:.1f}ms (mechanically identical)")
        # §14.4 find_nodes schema contract
        ok, _, p = self.call("find_nodes", {"kind": "function", "limit": 1})
        keys = set(p.keys()) if isinstance(p, dict) else set()
        self.rec("§14.4", "find_nodes 'nodes' key", "PASS" if {"total", "returned", "nodes"} <= keys else "FAIL", str(keys))

    # ---- §2/§4 adversarial matrix + per-call liveness -----------------------------------------
    def s4_adversarial(self):
        print("\n[§2/§4] adversarial input matrix (+ per-call liveness)")
        FILE = self.ctx.get("FILE") or "x"
        # (tool, args, expect) where expect ∈ {"rpc" (-32602/-32601/-32600), "graceful", "coerce"}
        cases = [
            ("classify_node", {}, "rpc", "missing required"),
            ("classify_node", {"node": "fn:nope#x#9"}, "graceful", "nonexistent id"),
            ("get_node", {"id": "banana"}, "graceful", "malformed id"),
            ("get_node", {"id": "file:ghost"}, "graceful", "missing node"),
            ("select_function", {"id": "zzz-not-real"}, "graceful", "nonexistent fn"),
            ("set_spray", {"path": FILE, "text": "y", "color": "#ff8800"}, "rpc", "wrong type"),
            ("camera_zoom", {"delta": "not-a-number"}, "rpc", "bad number"),
            ("set_background", {"style": "chartreuse"}, "graceful", "enum violation"),
            ("set_view_mode", {"mode": "hologram"}, "coerce", "lenient enum (known divergence)"),
            ("read_file", {"path": "../../../../etc/passwd"}, "graceful", "path escape .."),
            ("read_file", {"path": "/etc/passwd"}, "graceful", "absolute path"),
            ("read_file", {"path": "does/not/exist.ts"}, "graceful", "missing file"),
            ("find_nodes", {"kind": "function", "limit": 999999}, "coerce", "huge limit (clamped)"),
            ("capture_scene", {"width": -5, "height": 8}, "coerce", "negative dims (clamped to 16)"),
            ("add_note", {"target": "file:" + FILE, "body": ""}, "graceful", "empty body"),
            ("nonexistent_tool", {}, "rpc", "unknown tool"),
        ]
        wedged = 0
        for tool, args, expect, desc in cases:
            dt, err, ie, text, payload, imgs = self.timed(tool, args)
            if err and "hang" in err:
                self.rec("§4", f"{tool}[{desc}]", "FAIL", err["hang"]); continue
            rpc_code = err.get("code") if isinstance(err, dict) else None
            if expect == "rpc":
                ok = rpc_code in (-32602, -32601, -32600)
            elif expect == "coerce":
                ok = err is None  # documented lenient behavior; just must not crash
            else:  # graceful
                ok = (err is None) and is_tool_error(text)
            # per-call liveness probe (§4: a bad input must never wedge the server)
            lv, lto = self.b.rpc("tools/call", {"name": "get_current_view", "arguments": {}}, timeout=2.0)
            alive = (not lto) and ("repo" in (parse(lv)[2] or ""))
            if not alive: wedged += 1
            verdict = "PASS" if (ok and alive) else "FAIL"
            note = f"rpc={rpc_code} alive={alive} -> {(text or '')[:42]}"
            self.rec("§4", f"{tool}[{desc}]", verdict, note)
        # clean up any note added with empty body
        _, _, notes = self.call("list_notes", {"target": "file:" + FILE})
        for n in (notes if isinstance(notes, list) else []):
            if not n.get("body"): self.call("delete_note", {"id": n.get("id")})
        # restore camera/view touched by the matrix
        self.call("set_view_mode", {"mode": self.ctx["baseline_view"].get("viewMode", "function")})
        self.rec("§4", "no server wedge across matrix", "PASS" if wedged == 0 else "FAIL", f"{wedged} wedges")

    # ---- §5 determinism + idempotency ---------------------------------------------------------
    def s5_determinism(self):
        print("\n[§5] determinism & idempotency")
        for tool, args in [("get_structure", {"depth": 2}), ("find_nodes", {"kind": "function", "limit": 30}),
                           ("find_cycles", {}), ("list_paradigms", {})]:
            hs = set()
            for _ in range(3):
                _, text, _ = self.call(tool, args); hs.add(hashlib.sha256((text or "").encode()).hexdigest()[:12])
            self.rec("§5", f"{tool} deterministic", "PASS" if len(hs) == 1 else "FAIL", str(hs))
        # idempotent: cluster_into_bases ×2 → same base count
        self.call("set_bases", {"on": True})
        _, _, b1 = self.call("list_bases"); self.call("cluster_into_bases"); self.call("cluster_into_bases")
        _, _, b2 = self.call("list_bases")
        c1 = len(b1.get("bases", [])) if isinstance(b1, dict) else -1
        c2 = len(b2.get("bases", [])) if isinstance(b2, dict) else -2
        self.rec("§5", "cluster idempotent", "PASS" if c1 == c2 and c1 > 0 else "FAIL", f"{c1}=={c2}")
        # clean up the Base: groups + bases mode
        _, _, groups = self.call("list_groups")
        for g in (groups if isinstance(groups, list) else []):
            if g.get("name", "").startswith("Base: "): self.call("delete_group", {"id": g["id"]})
        self.call("set_bases", {"on": False}); self.call("reset_layout")

    # ---- §6 cross-tool consistency ------------------------------------------------------------
    def s6_consistency(self):
        print("\n[§6] cross-tool semantic consistency")
        summ = self.ctx.get("summary", {})
        ok, _, fn = self.call("find_nodes", {"kind": "function", "limit": 1})
        total_fn = fn.get("total") if isinstance(fn, dict) else None
        self.rec("§6", "function count identity", "PASS" if total_fn == summ.get("functions") else "FAIL",
                 f"summary={summ.get('functions')} find_nodes={total_fn}")
        ok, _, fl = self.call("find_nodes", {"kind": "file", "limit": 1})
        total_fl = fl.get("total") if isinstance(fl, dict) else None
        self.rec("§6", "file count identity", "PASS" if total_fl == summ.get("files") else "FAIL",
                 f"summary={summ.get('files')} find_nodes={total_fl}")
        # id resolvability + construct↔shape
        FUNC = self.ctx.get("FUNC")
        if FUNC:
            ok, _, node = self.call("get_node", {"id": FUNC})
            self.rec("§6", "find_nodes id resolves", "PASS" if isinstance(node, dict) and node.get("id") == FUNC else "FAIL", "")
            ok, _, cl = self.call("classify_node", {"node": FUNC})
            self.rec("§6", "classify_node resolves", "PASS" if isinstance(cl, dict) and "construct" in cl else "FAIL", str(cl)[:50])
        # selection round-trip
        FILE = self.ctx.get("FILE")
        if FILE:
            self.call("select_file", {"path": FILE})
            ok, _, v = self.call("get_current_view")
            sel = v.get("selectedFile") or v.get("selectedPath") if isinstance(v, dict) else None
            self.rec("§6", "select_file round-trips", "PASS" if sel == FILE else "FAIL", f"selected={sel}")
            self.call("clear_selection")

    # ---- §7/§11 concurrency + decoupling invariant --------------------------------------------
    def s7_concurrency(self, binpath):
        print("\n[§7/§11] concurrency & heavy-op-does-not-block")
        # Interleave: start a heavy op on A, immediately read on B. The render-decoupling invariant guarantees
        # B is never DEADLOCKED — but an op that triggers a main-actor board rebuild (set_bases/relayout) will
        # legitimately QUEUE B behind it. So: PASS if B returns within the heavy op's OWN budget (queued, not
        # stuck); also flag when B exceeds the read budget so the main-actor contention is visible (this is the
        # real characteristic behind the original report: ~0.6s queuing during a relayout, NOT a hang).
        read_b = budget("get_current_view", self.scale)
        for heavy, hargs in [("reanalyze", {}), ("set_bases", {"on": True}),
                             ("capture_scene", {"width": 2048, "height": 1400})]:
            rid_a = self.a.send("tools/call", {"name": heavy, "arguments": hargs})
            t0 = time.time()
            rid_b = self.b.send("tools/call", {"name": "get_current_view", "arguments": {}})
            msg_b, to_b = self.b.recv(rid_b, HANG_CEILING_MS / 1000.0)
            b_dt = (time.time() - t0) * 1000
            msg_a, to_a = self.a.recv(rid_a, HANG_CEILING_MS / 1000.0)   # drain A
            limit = max(read_b, budget(heavy, self.scale))   # queued-behind-rebuild is OK; deadlock is not
            ok = (not to_b) and b_dt <= limit
            note = f"B={b_dt:.0f}ms (limit {limit:.0f}ms)"
            if b_dt > read_b: note += f" — queued behind {heavy} main-actor rebuild"
            self.rec("§11", f"read-during-{heavy}", "PASS" if ok else "FAIL", note)
        self.call("set_bases", {"on": False})
        # mutation storm: 30 rapid set_background, none may hang (each may briefly queue behind a coalesced
        # rebuild, so gate at the relayout ceiling, not the trivial-write budget).
        worst = 0
        for i in range(30):
            dt = self.timed("set_background", {"style": ["studio", "dark", "light", "neutral"][i % 4]})[0]
            worst = max(worst, dt)
        self.call("set_background", {"style": self.ctx["baseline_view"].get("background", "studio")})
        self.rec("§7", "30x mutation storm (no hang)", "PASS" if worst < HANG_CEILING_MS else "FAIL",
                 f"worst={worst:.0f}ms")
        # Bad-frame resilience: a malformed ndjson line. Sent on a THROWAWAY bridge (it can terminate that
        # bridge connection — a finding about the relay), then assert the APP itself is still alive via B.
        c = Bridge(binpath); c.initialize()
        c.send_raw_line("this is not json")
        time.sleep(0.3); c.close()
        lv, lto = self.b.rpc("tools/call", {"name": "get_current_view", "arguments": {}}, timeout=3.0)
        alive = (not lto) and ("repo" in (parse(lv)[2] or ""))
        self.rec("§7", "app survives malformed frame", "PASS" if alive else "FAIL",
                 "app alive after garbage on a separate connection")

    # ---- §9 capture integrity -----------------------------------------------------------------
    def s9_capture(self):
        print("\n[§9] capture integrity")
        dt, err, ie, text, payload, imgs = self.timed("capture_scene", {"width": 1280, "height": 800})
        if not imgs:
            self.rec("§9", "capture returns image", "FAIL", text[:60]); return
        raw = base64.b64decode(imgs[0].get("data", ""))
        png_ok = raw[:8] == b"\x89PNG\r\n\x1a\n"
        size_ok = 10_000 <= len(raw) <= 40_000_000
        self.rec("§9", "valid PNG + size", "PASS" if png_ok and size_ok else "FAIL",
                 f"magic={'OK' if png_ok else raw[:8]} bytes={len(raw)}")
        # clamp check: request over-size → clamped image (≤4096) OR graceful error; must NOT hang.
        dt, err, ie, text, payload, imgs2 = self.timed("capture_scene", {"width": 9000, "height": 9000})
        hung = bool(err and "hang" in err)
        self.rec("§9", "oversize clamped/graceful", "PASS" if (not hung and (imgs2 or text)) else "FAIL",
                 f"{dt:.0f}ms img={bool(imgs2)} {text[:40]}")

    # ---- §8/§12 restoration diff --------------------------------------------------------------
    def snapshot(self):
        snap = {}
        _, _, snap["view"] = self.call("get_current_view")
        _, _, snap["groups"] = self.call("list_groups")
        _, _, snap["notes"] = self.call("list_notes")
        _, _, snap["skipped"] = self.call("list_skipped")
        _, _, snap["projects"] = self.call("list_projects")
        # git working-tree state — captured so we can prove THIS RUN changed nothing on disk (a repo may
        # legitimately carry pre-existing untracked files; the invariant is before == after, not "empty").
        root = self.repo or (snap["view"].get("repo") if isinstance(snap["view"], dict) else None)
        try:
            snap["git"] = subprocess.run(["git", "-C", root or ".", "status", "--porcelain"],
                                         capture_output=True, text=True, timeout=15).stdout
        except Exception:
            snap["git"] = None
        return snap

    def s8_restore(self, before):
        print("\n[§8/§12] state restoration diff")
        if self.a.dead and not self.b.dead:   # if A's connection was severed, restore over the live B
            self.a, self.b = self.b, self.a
        # best-effort restore (mirrors run_mcp_tools.cleanup)
        bv = self.ctx["baseline_view"]
        for tool, args in [("clear_selection", {}), ("set_plates", {"on": False}), ("set_galaxy", {"on": False}),
                           ("set_bases", {"on": False}), ("reset_plates", {}), ("reset_layout", {}),
                           ("reset_legend", {}), ("reset_lights", {}), ("hide_info", {}), ("return_to_live", {}),
                           ("set_link_visibility", {"kind": "all", "on": True}),
                           ("set_paradigm_hue", {"on": False}),
                           ("set_background", {"style": bv.get("background", "studio")}),
                           ("set_material", {"finish": bv.get("material", "matte")}),
                           ("set_view_mode", {"mode": bv.get("viewMode", "function")}),
                           ("set_panel_tab", {"tab": bv.get("tab", "files")})]:
            self.call(tool, args)
        _, _, sk = self.call("list_skipped")
        for d in (sk.get("excluded", []) if isinstance(sk, dict) else []):
            self.call("set_dir_excluded", {"dir": d, "excluded": False})
        after = self.snapshot()
        # discrete sets must not grow
        def ids(x, k="id"):
            return sorted(e.get(k) for e in x) if isinstance(x, list) else x
        for key in ("groups", "notes", "projects"):
            bset = ids(before.get(key)); aset = ids(after.get(key))
            self.rec("§8", f"{key} restored", "PASS" if bset == aset else "FAIL", f"Δ {bset} -> {aset}" if bset != aset else "")
        # view fields (discrete) equal; camera within ε
        bvw, avw = before.get("view", {}), after.get("view", {})
        for f in ("viewMode", "tab", "background", "material", "people", "watching", "is3D"):
            if f in bvw or f in avw:
                self.rec("§8", f"view.{f}", "PASS" if bvw.get(f) == avw.get(f) else "FAIL", f"{bvw.get(f)}->{avw.get(f)}")
        # §0.2 single instance held: the server pid must be the SAME instance from open to close (a change
        # mid-run = a duplicate-instance hop, which silently invalidates every result).
        def spid(s):
            v = s.get("view"); return (v.get("server") or {}).get("pid") if isinstance(v, dict) else None
        bp, ap = spid(before), spid(after)
        self.rec("§0.2", "single instance held", "PASS" if bp is not None and bp == ap else "FAIL",
                 f"pid {bp} -> {ap}" if bp != ap else f"pid={bp} stable")
        # git working tree UNCHANGED by this run (before == after; pre-existing untracked files are fine)
        gb, ga = before.get("git"), after.get("git")
        if gb is None or ga is None:
            self.rec("§8", "git working tree unchanged", "SKIP", "git unavailable")
        else:
            added = sorted(set(ga.splitlines()) - set(gb.splitlines()))
            self.rec("§8", "git working tree unchanged", "PASS" if not added else "FAIL",
                     "no new changes" if not added else f"this run added: {added[:5]}")

    def summary(self):
        print("\n" + "=" * 64)
        n = {}
        for _, _, v, _ in self.results: n[v] = n.get(v, 0) + 1
        print(f"HARD QA RESULT: {n.get('PASS',0)} PASS · {n.get('FAIL',0)} FAIL · "
              f"{n.get('HBUG',0)} HARNESS-BUG · {n.get('SKIP',0)} SKIP  ({len(self.results)} checks)")
        for sec, name, v, note in self.results:
            if v in ("FAIL", "HBUG"): print(f"  ✗ [{v}] {sec} {name}: {note}")
        green = self.fail == 0 and self.hbug == 0
        print("GREEN" if green else "NOT GREEN")
        return 0 if green else 1


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--bin", required=True)
    ap.add_argument("--repo", help="optional repo path to load first (else uses the open repo)")
    ap.add_argument("--scale", type=float, default=1.0, help="budget multiplier for large repos")
    args = ap.parse_args()

    a = Bridge(args.bin); b = Bridge(args.bin)
    if "error" in a.initialize():
        print("FATAL: bridge A could not initialize — is the app running with the fresh binary + a repo open?")
        a.close(); b.close(); sys.exit(2)
    b.initialize()
    if args.repo:
        a.rpc("tools/call", {"name": "load_repo", "arguments": {"path": args.repo}}, timeout=30)
        time.sleep(3)

    qa = HardQA(a, b, args.repo, args.scale)
    try:
        qa.s0_env(args.bin)
        qa.derive()
        before = qa.snapshot()
        qa.s3_budgets()
        qa.s14_cache_guard()
        qa.s4_adversarial()
        qa.s5_determinism()
        qa.s6_consistency()
        qa.s7_concurrency(args.bin)
        qa.s9_capture()
    finally:
        qa.s8_restore(before)
        code = qa.summary()
        a.close(); b.close()
        sys.exit(code)


if __name__ == "__main__":
    main()
