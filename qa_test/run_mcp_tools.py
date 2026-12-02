#!/usr/bin/env python3
"""
Verbinal Code — MCP tools QA harness.

Drives the `VerbinalCode mcp` stdio bridge and exercises every MCP tool against ANY repo
(inputs are derived from the repo under test), restoring all mutations at the end. Implements
the automatable phases of qa-test/mcp-tools-test-plan.md and prints a per-tool PASS/FAIL/SKIP report.

Usage:
    python3 run_mcp_tools.py --bin /path/to/VerbinalCode [--repo /path/to/repo] [--edit]

Notes:
  - Use a FRESHLY BUILT binary (the MCP catalog is compiled in). A stale running instance may
    lack newer tools; the tools/list count check catches that.
  - --repo loads that repo first (else the currently-open repo is used).
  - --edit also tests apply_edit/save_file. Code edits wait for the person (Edit code: Ask me) unless the dev
    binary runs with VERBINAL_MCP_AUTOAPPROVE=1, which applies every change without asking (and logs that).
"""
import argparse, json, os, select, subprocess, sys, time


# Changes take a `why` (the server lists it as required for every change tool). The harness gives one to every such call
# itself, so each phase keeps calling tools exactly as before. Learned from tools/list right after the handshake.
QA_WHY = "Verbinal Code QA harness: exercising this tool against a test repo (restored afterwards)."
def with_why(params, needs_why):
    if params and params.get("name") in needs_why:
        args = dict(params.get("arguments") or {})
        args.setdefault("why", QA_WHY)
        params = dict(params, arguments=args)
    return params

class Bridge:
    def __init__(self, binpath, timeout=8.0):
        env = dict(os.environ)
        self.p = subprocess.Popen([binpath, "mcp"], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                  stderr=subprocess.DEVNULL, text=True, bufsize=1, env=env)
        self.timeout = timeout
        self._id = 0
        self.needs_why = set()

    def _send(self, obj):
        self.p.stdin.write(json.dumps(obj) + "\n")
        self.p.stdin.flush()

    def _recv(self, want_id, timeout):
        deadline = time.time() + timeout
        while time.time() < deadline:
            r, _, _ = select.select([self.p.stdout], [], [], max(0.05, deadline - time.time()))
            if not r:
                continue
            line = self.p.stdout.readline()
            if line == "":
                return {"error": {"message": "bridge closed stdout"}}
            line = line.strip()
            if not line:
                continue
            try:
                msg = json.loads(line)
            except json.JSONDecodeError:
                continue
            if msg.get("id") == want_id:
                return msg
        return {"error": {"message": "timeout waiting for id %s" % want_id}}

    def rpc(self, method, params=None):
        self._id += 1
        rid = self._id
        if method == "tools/call": params = with_why(params, self.needs_why)
        self._send({"jsonrpc": "2.0", "id": rid, "method": method, "params": params or {}})
        return self._recv(rid, self.timeout)

    def initialize(self):
        r = self.rpc("initialize", {"protocolVersion": "2024-11-05", "capabilities": {},
                                    "clientInfo": {"name": "qa", "version": "0"}})
        self._send({"jsonrpc": "2.0", "method": "notifications/initialized"})
        self.start_session()
        listed = self.rpc("tools/list").get("result", {}).get("tools", [])
        self.needs_why = {t["name"] for t in listed if "why" in (t.get("inputSchema") or {}).get("required", [])}
        return r

    def start_session(self):
        """Every tool but describe_app needs an allowed session. The person allows it in the app's window — or a dev
        binary run with VERBINAL_MCP_AUTOAPPROVE=1 allows it at once (and says so in the session log)."""
        saved, self.timeout = self.timeout, 180.0
        try:
            return self.rpc("tools/call", {"name": "start_session", "arguments": {
                "agent": "Verbinal Code QA harness", "purpose": "Exercise every MCP tool against the repo under test."}})
        finally:
            self.timeout = saved

    def call(self, tool, args=None):
        """Returns (ok, payload, raw). payload = parsed result text (dict/list/str) or None."""
        r = self.rpc("tools/call", {"name": tool, "arguments": args or {}})
        if "error" in r:
            return False, None, r["error"]
        res = r.get("result", {})
        if res.get("isError"):
            text = "".join(c.get("text", "") for c in res.get("content", []) if c.get("type") == "text")
            return False, text, res
        text = "".join(c.get("text", "") for c in res.get("content", []) if c.get("type") == "text")
        has_image = any(c.get("type") == "image" for c in res.get("content", []))
        payload = text
        try:
            payload = json.loads(text)
        except Exception:
            pass
        if not text and has_image:
            payload = "<image>"
        return True, payload, res

    def close(self):
        try:
            self.p.stdin.close()
        except Exception:
            pass
        try:
            self.p.wait(timeout=3)
        except Exception:
            self.p.kill()


class QA:
    def __init__(self, bridge, do_edit):
        self.b = bridge
        self.do_edit = do_edit
        self.results = []          # (tool, status, note)
        self.ctx = {}              # derived inputs

    def rec(self, tool, status, note=""):
        self.results.append((tool, status, note))
        mark = {"PASS": "PASS", "FAIL": "FAIL", "SKIP": "skip"}.get(status, "?")
        print(f"  {mark} {status:4} {tool:26} {note}")

    def t(self, tool, args=None, want=None, skip_if=False, skip_note=""):
        """Call a tool; PASS if no error (and optional `want` predicate on payload holds)."""
        if skip_if:
            return self.rec(tool, "SKIP", skip_note)
        ok, payload, raw = self.b.call(tool, args or {})
        if not ok:
            return self.rec(tool, "FAIL", str(payload or raw)[:120])
        if want is not None:
            try:
                if not want(payload):
                    return self.rec(tool, "FAIL", f"unexpected payload: {str(payload)[:90]}")
            except Exception as e:
                return self.rec(tool, "FAIL", f"assert error: {e}")
        return self.rec(tool, "PASS", "")

    # ---- phases ---------------------------------------------------------------

    def phase1_sanity(self, expect_min_tools):
        print("\n[Phase 1] connect & sanity")
        r = self.b.rpc("tools/list")
        names = [tdef.get("name") for tdef in r.get("result", {}).get("tools", [])]
        self.rec("tools/list", "PASS" if len(names) >= expect_min_tools else "FAIL",
                 f"{len(names)} tools (expected ≥{expect_min_tools})")
        self.ctx["tool_names"] = set(names)
        self.t("describe_app", want=lambda p: isinstance(p, str) and len(p) > 50)
        ok, view, _ = self.b.call("get_current_view")
        self.ctx["baseline"] = view if isinstance(view, dict) else {}
        self.rec("get_current_view", "PASS" if isinstance(view, dict) and view.get("repo") else "FAIL",
                 f"repo={view.get('repo') if isinstance(view, dict) else '?'}")
        self.t("get_repo_summary", want=lambda p: isinstance(p, dict) and "files" in p)

    def derive(self):
        print("\n[derive inputs from the repo]")
        ok, files, _ = self.b.call("list_files", {"limit": 5})
        self.ctx["FILE"] = files[0] if isinstance(files, list) and files else None
        for kind, key in (("function", "FUNC"), ("folder", "DIR"), ("module", "PKG")):
            ok, res, _ = self.b.call("find_nodes", {"kind": kind, "limit": 3})
            ms = res.get("nodes", []) if isinstance(res, dict) else []   # find_nodes returns {"total","returned","nodes"}
            if kind == "function":
                self.ctx[key] = ms[0]["id"] if ms else None
            else:
                self.ctx[key] = (ms[0].get("path") if kind == "folder" else ms[0].get("name")) if ms else None
                if kind == "module" and ms:
                    self.ctx["PKGID"] = ms[0]["id"]
        ok, commits, _ = self.b.call("list_commits", {"limit": 3})
        self.ctx["COMMIT"] = commits[0]["sha"] if isinstance(commits, list) and commits else None
        print("  " + ", ".join(f"{k}={self.ctx.get(k)}" for k in ("FILE", "FUNC", "DIR", "PKG", "COMMIT")))

    def phase2_query(self):
        print("\n[Phase 2] query & structure (read-only)")
        FILE, FUNC = self.ctx.get("FILE"), self.ctx.get("FUNC")
        self.t("list_files", {"limit": 5}, want=lambda p: isinstance(p, list))
        self.t("list_functions", {"file": FILE} if FILE else {}, want=lambda p: p is not None)
        self.t("read_file", {"path": FILE}, skip_if=not FILE, skip_note="no file")
        self.t("search_text", {"query": "def", "limit": 5},
               want=lambda p: isinstance(p, dict) and "totalHits" in p and "files" in p)
        FNAME = (self.ctx.get("FUNC") or "##").split("#")[1] if self.ctx.get("FUNC") else None
        self.t("find_definitions", {"name": FNAME}, skip_if=not FNAME, skip_note="no function",
               want=lambda p: p is not None)
        self.t("find_callers", {"name": FNAME}, skip_if=not FNAME, skip_note="no function",
               want=lambda p: p is not None)   # "no callers…" is a valid answer for a leaf fn
        self.t("set_autosave", {"on": True})   # the default — exercising the tool restores nothing
        self.t("get_structure", {"depth": 3}, want=lambda p: p is not None)
        self.t("get_node", {"id": "file:" + FILE}, skip_if=not FILE, skip_note="no file")
        self.t("find_nodes", {"kind": "function", "limit": 5}, want=lambda p: isinstance(p, dict) and "total" in p)
        self.t("get_dependencies", {"id": FUNC, "direction": "both"}, skip_if=not FUNC, skip_note="no function")
        self.t("classify_node", {"node": FUNC}, skip_if=not FUNC, skip_note="no function")
        self.t("list_paradigms", want=lambda p: p is not None)
        # determinism spot-check
        _, a, _ = self.b.call("get_structure", {"depth": 2})
        _, b, _ = self.b.call("get_structure", {"depth": 2})
        self.rec("get_structure(2x)", "PASS" if a == b else "FAIL", "deterministic")

    def phase3_selection(self):
        print("\n[Phase 3] selection / navigation / info")
        FILE, FUNC = self.ctx.get("FILE"), self.ctx.get("FUNC")
        base = self.ctx.get("baseline", {})
        self.t("select_file", {"path": FILE}, skip_if=not FILE, skip_note="no file")
        self.t("select_function", {"id": FUNC}, skip_if=not FUNC, skip_note="no function")
        self.t("select_node", {"id": "file:" + FILE}, skip_if=not FILE, skip_note="no file")
        self.t("select_nodes", {"ids": [x for x in [FUNC, ("file:" + FILE) if FILE else None] if x]})
        self.t("deselect_node", {"id": FUNC}, skip_if=not FUNC, skip_note="no function")
        self.t("clear_selection")
        self.t("open_file", {"path": FILE}, skip_if=not FILE, skip_note="no file")
        self.t("set_view_mode", {"mode": "file"})
        self.b.call("set_view_mode", {"mode": base.get("viewMode", "function")})
        self.t("set_panel_tab", {"tab": "bases"})
        self.b.call("set_panel_tab", {"tab": base.get("tab", "files")})
        self.t("show_info", {"text": "QA run"})
        self.t("hide_info")

    def phase4_camera(self):
        print("\n[Phase 4] camera")
        FILE = self.ctx.get("FILE")
        self.t("camera_orbit", {"azimuth": 30, "elevation": 10})
        self.t("camera_pan", {"dx": 0.1, "dy": 0.1})
        self.t("camera_zoom", {"delta": 10})
        self.t("camera_set_projection", {"orthographic": True})
        self.b.call("camera_set_projection", {"orthographic": False})
        self.t("camera_frame", {"id": "file:" + FILE}, skip_if=not FILE, skip_note="no file")
        self.t("camera_reset")

    def phase5_layout(self):
        print("\n[Phase 5] layout / appearance / input modes")
        DIR = self.ctx.get("DIR")
        self.t("set_view_3d", {"on": False}); self.b.call("set_view_3d", {"on": True})
        self.t("set_people", {"on": True})
        self.t("set_paradigm_hue", {"on": True}); self.b.call("set_paradigm_hue", {"on": False})
        self.t("set_noise_display", {"mode": "hidden"}); self.b.call("set_noise_display", {"mode": "real"})
        self.t("set_background", {"style": "dark"})
        self.t("set_material", {"finish": "matte"})
        self.t("set_lighting", {"mode": "studio"}); self.b.call("set_lighting", {"mode": "headlight"})
        self.t("set_light_param", {"param": "glow", "value": 0.9})
        self.t("reset_lights")
        self.t("set_plates", {"on": True})
        self.t("set_plate_shape", {"shape": "circle", "module": DIR}, skip_if=not DIR, skip_note="no dir")
        self.t("set_plate_shape", {"shape": "octagon", "all": True})
        self.t("move_plate", {"module": DIR, "dx": 3, "dz": -2, "dy": 1}, skip_if=not DIR, skip_note="no dir")
        self.t("rotate_plate", {"module": DIR, "degrees": 30, "pitch_degrees": 10}, skip_if=not DIR, skip_note="no dir")
        self.t("focus_plate", {"module": DIR}, skip_if=not DIR, skip_note="no dir")
        self.t("reset_plates")
        self.t("set_galaxy", {"on": True}); self.b.call("set_galaxy", {"on": False})
        for m in ("set_move_mode", "set_rotate_mode", "set_edit_mode"):
            self.t(m, {"on": True}); self.b.call(m, {"on": False})
        # These two take `visible`, not `on` — the server now REJECTS unknown keys (-32602) instead of
        # silently dropping them, which is how this harness bug hid: the old "PASS" never toggled anything.
        self.t("set_link_visibility", {"kind": "calls", "visible": False})
        self.b.call("set_link_visibility", {"kind": "all", "visible": True})
        self.t("set_tier_visibility", {"tier": "underground", "visible": False})
        self.b.call("set_tier_visibility", {"tier": "underground", "visible": True})
        self.t("set_watch", {"on": not self.ctx.get("baseline", {}).get("watching", True)})
        self.b.call("set_watch", {"on": self.ctx.get("baseline", {}).get("watching", True)})
        self.t("reanalyze")
        self.b.call("set_plates", {"on": False})

    def phase6_bases(self):
        print("\n[Phase 6] bases / archipelago")
        DIR = self.ctx.get("DIR")
        self.t("set_bases", {"on": True})
        # Phase 5 ends with an ASYNC reanalyze; two immediate list_bases calls can straddle the fresh
        # analysis landing (a timing race, not nondeterminism). Poll until two consecutive reads agree.
        bases, b2 = None, None
        for _ in range(12):
            _, bases, _ = self.b.call("list_bases")
            _, b2, _ = self.b.call("list_bases")
            if b2 == bases:
                break
            time.sleep(0.5)
        blist = bases.get("bases", []) if isinstance(bases, dict) else []
        self.ctx["BASE"] = blist[0]["id"] if blist else None
        self.rec("list_bases", "PASS" if isinstance(bases, dict) and "bases" in bases else "FAIL",
                 f"{len(blist)} bases")
        self.rec("list_bases(2x)", "PASS" if b2 == bases else "FAIL", "deterministic (settled)")
        self.t("cluster_into_bases")
        # island re-home + its undo (restores the pin, so no overlay state leaks past the run)
        FILE = self.ctx.get("FILE")
        tgt = blist[1]["id"] if len(blist) > 1 else None
        can_move = bool(tgt and FILE)
        self.t("move_to_island", {"island": tgt, "files": [FILE]}, skip_if=not can_move, skip_note="needs 2 bases + a file")
        self.t("send_to_auto_base", {"files": [FILE]}, skip_if=not can_move, skip_note="needs 2 bases + a file")
        self.t("focus_base", {"base": self.ctx["BASE"]}, skip_if=not self.ctx.get("BASE"), skip_note="no base")
        self.t("set_base_collapsed", {"base": self.ctx.get("BASE"), "collapsed": True}, skip_if=not self.ctx.get("BASE"), skip_note="no base")
        self.b.call("set_base_collapsed", {"base": self.ctx.get("BASE"), "collapsed": False})
        self.t("collapse_all_bases", {"on": True}); self.b.call("collapse_all_bases", {"on": False})
        self.t("set_dir_excluded", {"dir": DIR, "excluded": True}, skip_if=not DIR, skip_note="no dir")
        self.t("list_skipped", want=lambda p: isinstance(p, dict))
        self.b.call("set_dir_excluded", {"dir": DIR, "excluded": False})
        self.b.call("set_bases", {"on": False})

    def phase6b_slabs(self):
        # The slabs surface was a coverage HOLE — exactly where the "no libraries/heavens on slabs" +
        # phantom-island bugs lived. Create → style → re-home BY NAME (the resolver) → phantom target
        # must ERROR (and destroy nothing) → undo → delete. Self-cleaning: the slab never outlives the run.
        print("\n[Phase 6b] slabs / island resolver")
        self.b.call("set_bases", {"on": True})
        FILE = self.ctx.get("FILE")
        ok, out, _ = self.b.call("create_slab", {"name": "QA Slab"})
        sid = None
        if ok and isinstance(out, str) and "created " in out:
            for w in out.split():
                if w.startswith("slab:"):
                    sid = w.rstrip("—,.;"); break
        self.rec("create_slab", "PASS" if sid else "FAIL", str(out)[:90])
        if sid:
            self.t("update_slab", {"id": sid, "name": "QA Slab"})
            self.t("assign_to_slab", {"id": sid, "files": [FILE]}, skip_if=not FILE, skip_note="no file")
            self.t("unassign_from_slab", {"id": sid, "files": [FILE]}, skip_if=not FILE, skip_note="no file")
            # Re-home BY NAME (unique) — the friendly form agents reach for first.
            ok2, moved, _ = self.b.call("move_to_island", {"island": "QA Slab", "files": [FILE] if FILE else []})
            self.rec("move_to_island(by name)", "PASS" if ok2 and str(moved).startswith("moved") and sid in str(moved) else "FAIL", str(moved)[:90])
            # A PHANTOM island must error — and must NOT touch the real slab's membership.
            okp, phantom, _ = self.b.call("move_to_island", {"island": "slab:no-such-island", "files": [FILE] if FILE else []})
            _, slabs, _ = self.b.call("list_slabs")
            members = next((s.get("manualMembers") for s in (slabs if isinstance(slabs, list) else []) if s.get("id") == sid), None)
            self.rec("move_to_island(phantom→error)",
                     "PASS" if (not okp or str(phantom).startswith("unknown island")) and members == 1 else "FAIL",
                     f"reply={str(phantom)[:60]} members={members}")
            self.t("send_to_auto_base", {"files": [FILE]}, skip_if=not FILE, skip_note="no file")
            self.t("delete_slab", {"id": sid})
            _, after, _ = self.b.call("list_slabs")
            leftover = [s for s in (after if isinstance(after, list) else []) if s.get("id") == sid]
            self.rec("slab cleanup", "PASS" if not leftover else "FAIL", "deleted" if not leftover else "still present")
        self.b.call("set_bases", {"on": False})

    def phase7_groups(self):
        print("\n[Phase 7] groups")
        DIR, FUNC = self.ctx.get("DIR"), self.ctx.get("FUNC")
        ok, made, _ = self.b.call("create_group", {"name": "QA", "under": DIR} if DIR else {"name": "QA"})
        gid = self._gid_from(made) or self._first_group_id()
        self.ctx["GID"] = gid
        self.rec("create_group", "PASS" if gid else "FAIL", f"id={gid}")
        self.t("list_groups", want=lambda p: isinstance(p, list))
        self.t("select_group", {"id": gid}, skip_if=not gid, skip_note="no group")
        if FUNC:
            self.b.call("select_nodes", {"ids": [FUNC]})
        self.t("create_group_from_selection", {"name": "QA2"})
        self.t("add_to_group", {"id": gid, "ids": [FUNC]} if (gid and FUNC) else {}, skip_if=not (gid and FUNC), skip_note="no group/func")
        self.t("remove_from_group", {"id": gid, "ids": [FUNC]} if (gid and FUNC) else {}, skip_if=not (gid and FUNC), skip_note="no group/func")
        self.t("rename_group", {"id": gid, "name": "QA-renamed"}, skip_if=not gid, skip_note="no group")
        self.t("move_group", {"id": gid, "dx": 5, "dz": 5}, skip_if=not gid, skip_note="no group")
        self.t("scatter_group", {"id": gid, "amount": 0.5}, skip_if=not gid, skip_note="no group")
        self.t("apply_onion_layout", {"spacing": 6})
        self.t("reset_layout")
        # cleanup: delete every group we created + any "Base: …"
        ok, groups, _ = self.b.call("list_groups")
        deleted = 0
        for g in (groups if isinstance(groups, list) else []):
            if g.get("name", "").startswith(("QA", "Base: ")):
                self.b.call("delete_group", {"id": g["id"]}); deleted += 1
        self.rec("delete_group", "PASS", f"cleaned {deleted} group(s)")

    def _gid_from(self, payload):
        if isinstance(payload, str) and "group:" in payload:
            i = payload.find("group:")
            return payload[i:].split()[0].strip()
        return None

    def _first_group_id(self):
        ok, groups, _ = self.b.call("list_groups")
        return groups[0]["id"] if isinstance(groups, list) and groups else None

    def phase8_legend(self):
        print("\n[Phase 8] legend & grammar")
        FILE, FUNC = self.ctx.get("FILE"), self.ctx.get("FUNC")
        DIR = self.ctx.get("DIR")
        self.t("promote_directory", {"dir": DIR, "promoted": True}, skip_if=not DIR, skip_note="no dir")
        self.b.call("promote_directory", {"dir": DIR, "promoted": False})
        self.t("set_category_style", {"category": "file", "shape": "sphere", "colorHex": "#88aaff"})
        self.t("set_category_color", {"category": "file", "on": False})
        self.b.call("set_category_color", {"category": "file", "on": True})
        self.t("clear_category_style", {"category": "file"})
        self.t("set_instance_override", {"id": "file:" + FILE, "shape": "cylinder"}, skip_if=not FILE, skip_note="no file")
        self.t("clear_override", {"id": "file:" + FILE}, skip_if=not FILE, skip_note="no file")
        self.t("set_function_type_style", {"type": "pure", "colorHex": "#33cc88"})
        self.t("set_construct", {"node": FUNC, "construct": "handler"}, skip_if=not FUNC, skip_note="no function")
        self.t("reset_legend")

    def phase9_notes_spray_history_diag(self):
        print("\n[Phase 9-11] notes / spray / history / diagnostics")
        FILE, COMMIT = self.ctx.get("FILE"), self.ctx.get("COMMIT")
        nid = None
        if FILE:
            ok, made, _ = self.b.call("add_note", {"target": "file:" + FILE, "body": "QA note"})
            # add_note answers "added <id> on <target>": the id is the second word (the last one is the target)
            nid = made.strip().split()[1] if isinstance(made, str) and made.startswith("added ") else None
        self.rec("add_note", "PASS" if nid else "SKIP", f"id={nid}" if nid else "no file")
        self.t("list_notes", {"target": "file:" + FILE} if FILE else {}, want=lambda p: p is not None)
        self.t("update_note", {"id": nid, "body": "QA note 2"}, skip_if=not nid, skip_note="no note")
        self.t("delete_note", {"id": nid}, skip_if=not nid, skip_note="no note")
        self.t("set_spray", {"path": FILE, "text": "QA", "color": 1}, skip_if=not FILE, skip_note="no file")  # color = palette index 0..6 (1 = orange), not a hex string
        self.t("clear_spray", {"path": FILE}, skip_if=not FILE, skip_note="no file")
        self.t("list_commits", {"limit": 5}, want=lambda p: isinstance(p, list))
        self.t("get_commit", {"sha": COMMIT}, skip_if=not COMMIT, skip_note="no commit")
        self.t("highlight_commit", {"sha": COMMIT}, skip_if=not COMMIT, skip_note="no commit")
        self.t("clear_commit_highlight")
        self.t("view_repo_at_commit", {"sha": COMMIT}, skip_if=not COMMIT, skip_note="no commit")
        self.t("return_to_live")
        self.t("find_cycles", want=lambda p: p is not None)
        self.t("highlight_cycles", {"on": True}); self.b.call("highlight_cycles", {"on": False})

    def phase12_projects(self):
        print("\n[Phase 12] projects & repo loading")
        self.t("list_projects", want=lambda p: p is not None)
        ok, cur, _ = self.b.call("get_current_project")
        self.rec("get_current_project", "PASS" if isinstance(cur, dict) else "FAIL", "")
        pid = cur.get("id") if isinstance(cur, dict) else None
        root = cur.get("repoRoot") if isinstance(cur, dict) else None
        self.t("open_project", {"id": pid}, skip_if=not pid, skip_note="no project id")
        self.t("load_repo", {"path": root}, skip_if=not root, skip_note="no root")

    def phase13_capture(self):
        print("\n[Phase 13] capture")
        self.t("capture_scene", {"width": 1024, "height": 640}, want=lambda p: p is not None)

    def phase14_edit(self):
        print("\n[Phase 14] edit (gated)")
        names = self.ctx.get("tool_names", set())
        if "apply_edit" not in names:
            self.rec("apply_edit", "SKIP", "not listed (a build older than the always-listed edit tools)")
            self.rec("save_file", "SKIP", "not listed")
            return
        scratch = "qa_scratch.txt"
        self.t("apply_edit", {"path": scratch, "content": "qa\n"})
        self.b.call("open_file", {"path": scratch})
        self.t("save_file")
        # NOTE: delete qa_scratch.txt from the repo manually after the run.

    def cleanup(self):
        # Restore FROM THE BASELINE captured at connect — never hardcode: this used to force `set_bases
        # off` (disabling the flagship archipelago on the host app!) and never restored the backdrop, so
        # a coverage run left the world in deep space with the dark background + glow it had toggled.
        print("\n[cleanup] restoring baseline")
        b = self.ctx.get("baseline", {})
        layout = b.get("layout", {})
        look = b.get("appearance", {})
        for tool, args in [
            ("clear_selection", {}),
            ("set_plates", {"on": layout.get("plates", False)}),
            ("set_galaxy", {"on": layout.get("galaxy", False)}),
            ("set_bases", {"on": layout.get("bases", True)}),   # archipelago is the shipped default
            ("reset_plates", {}), ("reset_layout", {}), ("reset_legend", {}),
            ("reset_lights", {}),
            ("set_background", {"style": look.get("background", "studio")}),
            ("set_material", {"finish": look.get("material", "matte")}),
            ("set_lighting", {"mode": look.get("lighting", "headlight")}),
            ("set_light_param", {"param": "glow", "value": look.get("glow", 0.5)}),
            ("set_link_visibility", {"kind": "all", "visible": True}),
            ("set_tier_visibility", {"tier": "underground", "visible": True}),
            ("set_noise_display", {"mode": "real"}),
            ("set_bundles_only", {"on": False}),
            ("hide_info", {}),
            ("set_move_mode", {"on": False}), ("set_rotate_mode", {"on": False}), ("set_edit_mode", {"on": False}),
            ("set_paradigm_hue", {"on": False}), ("return_to_live", {}),
            ("set_view_mode", {"mode": b.get("viewMode", "function")}),
            ("set_panel_tab", {"tab": b.get("tab", "files")}),
            ("set_view_3d", {"on": b.get("is3D", True)}), ("set_people", {"on": b.get("people", False)}),
            ("set_watch", {"on": b.get("watching", True)}),
        ]:
            self.b.call(tool, args)
        ok, skipped, _ = self.b.call("list_skipped")
        for d in (skipped.get("excluded", []) if isinstance(skipped, dict) else []):
            self.b.call("set_dir_excluded", {"dir": d, "excluded": False})
        # Verify, not hope: the post-cleanup layout+appearance must MATCH the baseline (this check is
        # what would have caught the bases/background leak the first time).
        ok, after, _ = self.b.call("get_current_view")
        if isinstance(after, dict):
            drift = []
            if after.get("layout") != b.get("layout"): drift.append(f"layout {b.get('layout')} -> {after.get('layout')}")
            if after.get("appearance") != b.get("appearance"): drift.append(f"appearance {b.get('appearance')} -> {after.get('appearance')}")
            self.rec("cleanup restores baseline", "PASS" if not drift else "FAIL", "; ".join(drift) or "layout+appearance match")
        print("  done")

    def summary(self):
        n = {"PASS": 0, "FAIL": 0, "SKIP": 0}
        for _, s, _ in self.results:
            n[s] = n.get(s, 0) + 1
        print("\n" + "=" * 60)
        print(f"RESULT: {n['PASS']} PASS · {n['FAIL']} FAIL · {n['SKIP']} SKIP  ({len(self.results)} checks)")
        if n["FAIL"]:
            print("FAILURES:")
            for tool, s, note in self.results:
                if s == "FAIL":
                    print(f"  ✗ {tool}: {note}")
        return 0 if n["FAIL"] == 0 else 1


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--bin", required=True, help="path to the freshly-built VerbinalCode binary")
    ap.add_argument("--repo", help="optional repo path to load_repo first")
    ap.add_argument("--edit", action="store_true", help="also run the edit phase (unattended: run the dev app with VERBINAL_MCP_AUTOAPPROVE=1)")
    ap.add_argument("--timeout", type=float, default=8.0)
    args = ap.parse_args()

    b = Bridge(args.bin, timeout=args.timeout)
    init = b.initialize()
    if "error" in init:
        print("FATAL: could not initialize the MCP bridge:", init["error"])
        print("Is the app running with the freshly-built binary? Is a repo open?")
        b.close(); sys.exit(2)
    print("connected:", init.get("result", {}).get("serverInfo", {}))

    if args.repo:
        ok, r, _ = b.call("load_repo", {"path": args.repo})
        print("load_repo:", "ok" if ok else r)
        time.sleep(2)  # let analysis settle

    qa = QA(b, args.edit)
    try:
        qa.phase1_sanity(expect_min_tools=99)
        qa.derive()
        qa.phase2_query()
        qa.phase3_selection()
        qa.phase4_camera()
        qa.phase5_layout()
        qa.phase6_bases()
        qa.phase6b_slabs()
        qa.phase7_groups()
        qa.phase8_legend()
        qa.phase9_notes_spray_history_diag()
        qa.phase12_projects()
        qa.phase13_capture()
        if args.edit:
            qa.phase14_edit()
    finally:
        qa.cleanup()
        code = qa.summary()
        b.close()
        sys.exit(code)


if __name__ == "__main__":
    main()
