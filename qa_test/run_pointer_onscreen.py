#!/usr/bin/env python3
"""
Verbinal Code — the pointing tools ON SCREEN (plan D, verified live 2026-12-02).

The unit tests read windows the test process makes; this drives the REAL app through a REAL bridge, as an assistant
does: list_ui_targets, the toolbar's hand tags, point_at_ui (a tag, words, an area), show_ui_hints, open_ui/close_ui
on popovers ("Lights", the robot's "AI Agent"), Settings, select_ui, the Inspector, clear_ui_hints, list_events.
It launches its own app (VERBINAL_MCP=1, VERBINAL_MCP_AUTOAPPROVE=1, VERBINAL_TERMS_ACCEPTED=1 — the dev build only)
on a throwaway repo unless --repo is given. Its projects stay in its own scratch folder (VERBINAL_PROJECTS_DIR), so the
folders a run opens never join your recent projects, and its settings in the same folder (VERBINAL_DEFAULTS_SUITE), so
it never changes yours; the scratch folder goes when the run ends, unless it holds a hang sample.

Needs the person's screen: unlocked, with this app allowed to show windows. macOS's accessibility service does not
answer while the screen is locked — the harness says so and exits 3.

Usage:
    python3 qa_test/run_pointer_onscreen.py --bin native/.build/debug/VerbinalCode [--repo DIR] [--runs 5]

A call that does not answer in time is a FAIL, never a pass: the harness samples the app's threads once (macOS
`sample`) and names the file — the 2026-12-02 hang (select_ui inside a followed hint) was found that way.
Exit code: 0 GREEN · 1 a FAIL · 2 could not connect · 3 the screen cannot be read (locked).
"""
import argparse, json, os, shutil, signal, subprocess, sys, tempfile, threading, time

TOOLBAR_TAGS = {"toolbar.agent", "toolbar.settings", "toolbar.about", "toolbar.project", "toolbar.back", "toolbar.frame",
                "toolbar.arrange", "toolbar.snapshot", "toolbar.lights", "toolbar.edit", "toolbar.view",
                "toolbar.inspector", "toolbar.help", "toolbar.tool.select", "toolbar.tool.moveFiles", "toolbar.tool.move",
                "toolbar.tool.rotate", "toolbar.tool.resize"}
ICON_WORDS = ("Light Bulb", "Question Mark", "Split View", "Cursor Arrow", "Grid Below", "Depth Effect", "Camera —")


class Run:
    def __init__(self, binary, repo, scratch):
        self.scratch, self.results, self.sampled, self.next_id = scratch, [], None, 100
        env = {**os.environ, "VERBINAL_MCP": "1", "VERBINAL_MCP_AUTOAPPROVE": "1", "VERBINAL_TERMS_ACCEPTED": "1",
               # the folders this run opens are the harness's, not the person's recent projects…
               "VERBINAL_PROJECTS_DIR": os.path.join(scratch, "projects"),
               # …and the settings it changes are its own (a path: the plist stays in the scratch folder)
               "VERBINAL_DEFAULTS_SUITE": os.path.join(scratch, "settings"),
               # …and its MCP socket is its own: the person's assistants keep reaching the person's app (QA pass 4)
               "VERBINAL_MCP_DIR": os.path.join(scratch, "mcp")}
        os.makedirs(env["VERBINAL_MCP_DIR"], exist_ok=True)
        self.env = env
        self.app = subprocess.Popen([binary, "--repo", repo], env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        self.inbox, self.lock = [], threading.Lock()
        self.bridge = None
        self.binary = binary

    def connect(self, wait=40):
        end = time.time() + wait
        while time.time() < end:
            time.sleep(2)
            self.bridge = subprocess.Popen([self.binary, "mcp"], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                           stderr=subprocess.DEVNULL, env=self.env)
            threading.Thread(target=self._read, args=(self.bridge,), daemon=True).start()
            self._send({"jsonrpc": "2.0", "id": 1, "method": "initialize",
                        "params": {"protocolVersion": "2025-06-18", "clientInfo": {"name": "pointer-onscreen", "version": "1"}}})
            if self._wait(1, 6) is not None:
                ok, _ = self.call("start_session", {"agent": "Pointer on-screen check"})
                if ok:
                    time.sleep(1.5)   # the repo's first board settles
                    return True
            self.bridge.kill()
        return False

    def _read(self, bridge):
        for line in bridge.stdout:
            try:
                with self.lock:
                    self.inbox.append(json.loads(line))
            except ValueError:
                pass

    def _send(self, frame):
        self.bridge.stdin.write((json.dumps(frame) + "\n").encode())
        self.bridge.stdin.flush()

    def _wait(self, i, seconds):
        end = time.time() + seconds
        while time.time() < end:
            with self.lock:
                for m in self.inbox:
                    if m.get("id") == i:
                        self.inbox.remove(m)
                        return m
            time.sleep(0.05)
        return None

    def call(self, name, args=None, seconds=25):
        """(ok, text): ok is False for an error AND for no answer — a timeout never passes."""
        self.next_id += 1
        i = self.next_id
        self._send({"jsonrpc": "2.0", "id": i, "method": "tools/call", "params": {"name": name, "arguments": args or {}}})
        m = self._wait(i, seconds)
        if m is None:
            self._sample(name)
            return False, f"TIMEOUT after {seconds}s"
        r = m.get("result") or {}
        text = (r.get("content") or [{}])[0].get("text", "") if r else json.dumps(m.get("error"))
        return not r.get("isError") and "result" in m, text

    def _sample(self, during):
        if self.sampled or self.app.poll() is not None:
            return
        self.sampled = os.path.join(self.scratch, f"pointer-hang-{int(time.time())}.sample.txt")
        subprocess.run(["/usr/bin/sample", str(self.app.pid), "3", "-file", self.sampled],
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        print(f"  !! {during} did not answer: the app's threads are in {self.sampled}")

    def check(self, name, ok, detail=""):
        self.results.append(bool(ok))
        print(("PASS " if ok else "FAIL ") + name + (("  — " + detail[:160]) if detail and not ok else ""))

    def close(self):
        try:
            if self.bridge:
                self.bridge.stdin.close()
        except OSError:
            pass
        time.sleep(0.5)
        self.app.send_signal(signal.SIGTERM)
        try:
            self.app.wait(10)
        except subprocess.TimeoutExpired:
            self.app.kill()


def parsed(text):
    try:
        return json.loads(text[text.index("{"):]) if "{" in text else {}
    except ValueError:
        return {}


def compact(text):
    return text.replace(" ", "")


def exercise(r):
    """One pass over the pointing tools. Returns 3 when the screen cannot be read."""
    ok, txt = r.call("list_ui_targets")
    j = parsed(txt)
    if j.get("problem") and not j.get("targets"):
        print("SKIP the screen cannot be read now: " + j["problem"])
        check_menu(r)   # the menu is read in process: it needs no accessibility
        return 3
    ids = {t["id"] for t in j.get("targets", [])}
    r.check("list_ui_targets reads the main window", ok and j.get("count", 0) > 10 and (j.get("window") or {}).get("kind") == "main", txt)
    r.check("every toolbar control by its hand tag", TOOLBAR_TAGS <= ids, "missing " + str(sorted(TOOLBAR_TAGS - ids)))
    icons = sorted(i for i in ids if any(w in i for w in ICON_WORDS))
    r.check("no control is named by its icon", not icons, str(icons))

    ok, txt = r.call("list_ui_targets", {"kind": "all", "contains": "panel.tabs"})
    r.check("panel.tabs is an area (kind: all)", ok and '"id":"panel.tabs"' in compact(txt) and '"kind":"area"' in compact(txt), txt)
    ok, txt = r.call("point_at_ui", {"target": "panel.tabs", "message": "The right panel's tabs."})
    r.check("point_at_ui rings an area", ok and parsed(txt).get("pointed") is True, txt)

    for popover in ("Lights", "AI Agent"):
        ok, txt = r.call("open_ui", {"target": popover})
        r.check(f"open_ui opens the {popover} popover from its control", ok and parsed(txt).get("id") == f"presented:{popover}", txt)
        ok, txt = r.call("list_ui_targets", {"limit": 1})
        shown = [p.get("name") for p in parsed(txt).get("presented", [])]
        r.check(f"…{popover} is listed as presented", ok and popover in shown, str(shown))
        ok, txt = r.call("close_ui", {"target": popover})
        r.check(f"close_ui closes {popover}", ok and parsed(txt).get("done") is True, txt)
        time.sleep(0.5)

    ok, txt = r.call("point_at_ui", {"target": "toolbar.settings", "message": "Settings live here."})
    p = parsed(txt)
    r.check("point_at_ui rings the gear with a bubble", ok and p.get("pointed") is True and p.get("as") in ("bubble", "list"), txt)
    r.call("open_settings", {"section": "agent"})
    time.sleep(1.5)
    ok, txt = r.call("list_ui_targets", {"screen": "settings.agent"})
    s = parsed(txt)
    r.check("Settings ▸ AI Agent is the window in front (a tooltip never is)",
            ok and (s.get("window") or {}).get("kind") == "settings", str(s.get("window")))
    r.check("…its switch by its hand tag", "settings.agent.allow" in {t["id"] for t in s.get("targets", [])}, f"{s.get('count')} targets")
    ok, txt = r.call("point_at_ui", {"target": "Allow external AI agents", "message": "Turn this on to let assistants in.", "seconds": 4})
    r.check("point_at_ui finds a control by its words", ok and parsed(txt).get("pointed") is True, txt)
    ok, txt = r.call("show_ui_hints", {"all": {"kind": "interactive"}, "numbered": True, "seconds": 3})
    r.check("show_ui_hints rings every control", len(parsed(txt).get("shown", [])) > 5, txt)
    ok, txt = r.call("close_settings")
    r.check("close_settings", ok, txt)
    time.sleep(1)

    # A segment pressed while hints are followed: the 2026-12-02 hang (a read from inside the app's own press).
    ok, txt = r.call("point_at_ui", {"target": "panel.tabs", "message": "Followed while the tab changes.", "seconds": 6})
    r.check("a hint is up and followed", ok and parsed(txt).get("pointed") is True, txt)
    for tab in ("Legend", "Files", "Legend"):
        ok, txt = r.call("select_ui", {"target": tab}, seconds=15)
        r.check(f"select_ui picks the {tab} tab while a hint is followed", ok and parsed(txt).get("selected") is True, txt)
    ok, txt = r.call("get_current_view")
    r.check("…and the right panel shows Legend", ok and parsed(txt).get("tab") == "legend", txt)

    ok, txt = r.call("close_ui", {"target": "Inspector"})
    r.check("close_ui hides the Inspector", ok and parsed(txt).get("done") is True, txt)
    ok, txt = r.call("open_ui", {"target": "Inspector"})
    r.check("open_ui shows it again", ok and parsed(txt).get("done") is True, txt)
    ok, txt = r.call("clear_ui_hints")
    r.check("clear_ui_hints takes them down", ok and parsed(txt).get("left") == 0, txt)
    ok, txt = r.call("list_events")
    kinds = [e.get("kind") for e in parsed(txt).get("events", [])]
    r.check("list_events tells hints dismissed", ok and "hintsDismissed" in kinds, str(kinds[-6:]))
    exercise_pass2(r)
    exercise_pass3(r)
    exercise_pass4(r)
    return 0


def ids_with(r, needle):
    ok, txt = r.call("list_ui_targets", {"kind": "all", "contains": needle})
    return ok, {t["id"] for t in parsed(txt).get("targets", [])}, {t.get("name") for t in parsed(txt).get("targets", [])}


def exercise_pass2(r):
    """QA pass 2 (2026-12-03): the new controls are on screen, named, and pointable — as the person sees them.
    (The menu items and keys — Edit ▸ Undo/Redo/Delete, Go ▸ Zoom — are checked in-process against the real menu and
    board view: the pointer reads windows, not the menu bar, and a synthesized ⌘Z could land in another app.)"""
    why = "pointer harness: QA pass 2 controls"
    r.call("set_bases", {"on": True})
    ok, txt = r.call("create_slab", {"name": "Pointer slab", "under": "Sources", "why": why})
    r.check("create_slab", ok and "created slab" in txt, txt)
    slab = next((w for w in txt.split() if w.startswith("slab:")), "")
    ok, txt = r.call("set_dependency_rules", {"rules": [{"from": "kind:slab", "to": "*", "allow": False}], "why": why})
    r.check("set_dependency_rules", ok, txt)
    r.call("set_panel_tab", {"tab": "slabs"})
    time.sleep(1.5)
    ok, ids, _ = ids_with(r, "slabs.")
    r.check("Slabs ▸ Show slabs only, by its hand tag", "slabs.slabsOnly" in ids, str(sorted(ids)))
    r.check("Slabs ▸ the rule breaks, by its hand tag", "slabs.ruleBreaks" in ids, str(sorted(ids)))
    ok, txt = r.call("point_at_ui", {"target": "slabs.slabsOnly", "message": "Only the slabs on the board."})
    r.check("point_at_ui rings Show slabs only", ok and parsed(txt).get("pointed") is True, txt)
    ok, txt = r.call("set_slabs_only", {"on": True, "why": why})
    r.check("set_slabs_only on", ok and "slabs only" in txt, txt)
    time.sleep(1.5)
    ok, ids, _ = ids_with(r, "board.hiddenIslands")
    r.check("the board's “islands hidden — Show all” pill, by its hand tag", "board.hiddenIslands" in ids, str(sorted(ids)))
    ok, txt = r.call("point_at_ui", {"target": "board.hiddenIslands", "message": "One click shows them again."})
    r.check("point_at_ui rings the hidden-islands pill", ok and parsed(txt).get("pointed") is True, txt)
    r.call("set_slabs_only", {"on": False, "why": why})
    # The island in focus shows its place as numbers in its Slabs row (x / y / z / turn).
    r.call("focus_base", {"base": slab})
    time.sleep(1.5)
    ok, _, names = ids_with(r, "of Pointer slab")
    r.check("the focused slab's x / y / z / turn fields are on screen, named",
            {"x of Pointer slab", "y of Pointer slab", "z of Pointer slab", "turn of Pointer slab"} <= names, str(sorted(n for n in names if n)))
    ok, txt = r.call("set_island", {"id": slab, "y": 6, "why": why})
    r.check("set_island raises it", ok and "placed" in txt, txt)
    ok, txt = r.call("list_islands")
    row = next((i for i in parsed(txt).get("islands", []) if i.get("id") == slab), {})
    r.check("…list_islands says y 6", row.get("y") == 6, str(row))
    check_menu(r)
    r.call("clear_ui_hints")


def exercise_pass3(r):
    """QA pass 3 (2026-12-04): an island's name pill, the selection pill that opens its list, the git pill, the board's
    key, the walk-through bar's full title and its "Use this view" button — on screen, named and pointable."""
    why = "pointer harness: QA pass 3 controls"
    ok, txt = r.call("list_islands")
    slab = next((i["id"] for i in parsed(txt).get("islands", []) if i.get("name") == "Pointer slab"), "")
    r.call("camera_reset")
    time.sleep(2)
    ok, ids, names = ids_with(r, "island.")
    r.check("the slab's name pill, by its hand tag", f"island.{slab}" in ids, str(sorted(ids)))
    r.check("…saying its name and numbers", any(n and n.startswith("Pointer slab, ") and " file" in n for n in names),
            str(sorted(n for n in names if n)))
    ok, txt = r.call("point_at_ui", {"target": f"island.{slab}", "message": "Every island says its name and size."})
    r.check("point_at_ui rings the name pill", ok and parsed(txt).get("pointed") is True, txt)
    ok, txt = r.call("select_file", {"path": "Sources/main.swift"})
    time.sleep(1)
    ok, ids, _ = ids_with(r, "board.")
    r.check("the “1 selected” pill opens its list, by its hand tag", "board.selection" in ids, str(sorted(ids)))
    r.check("the board's key, by its hand tag", "board.key" in ids, str(sorted(ids)))
    if "board.git" in ids:
        r.check("the git pill opens its files, by its hand tag", True)
    else:
        print("  (no git pill: the working tree had no changes to show)")
    title = "Pointer — a walk-through whose title is long enough to have been cut short on the old 600-point bar"
    flow = {"title": title, "steps": [{"title": "1. The `main` file", "focus": "file:Sources/main.swift",
                                       "caption": "It calls `greet()`."}]}
    ok, txt = r.call("present_code_flow", flow, seconds=60)
    r.check("present_code_flow", ok, txt)
    time.sleep(2)
    ok, ids, names = ids_with(r, "codeflow.")
    r.check("the bar's “Use this view for this step”, by its hand tag", "codeflow.useView" in ids, str(sorted(ids)))
    ok, _, names = ids_with(r, "Pointer — a walk-through")
    r.check("the bar names its whole title", title in names, str(sorted(n for n in names if n)))
    ok, txt = r.call("code_flow_step", {"use_current_view": True})
    r.check("code_flow_step(use_current_view) keeps the camera for the step", ok and "seen from azimuth" in txt, txt)
    r.call("end_code_flow", {"keep": False})
    r.call("clear_selection")
    r.call("clear_ui_hints")


def exercise_pass4(r):
    """QA pass 4 (2026-12-04): the board's Center & Fit button and the fit itself; an island's card and the selection's
    list opened and closed through open_ui / close_ui, as the person's click does."""
    ok, ids, _ = ids_with(r, "board.fit")
    r.check("the board's Center & Fit button, by its hand tag", "board.fit" in ids, str(sorted(ids)))
    ok, txt = r.call("point_at_ui", {"target": "board.fit", "message": "One click: everything back in view."})
    r.check("point_at_ui rings Center & Fit", ok and parsed(txt).get("pointed") is True, txt)
    r.call("camera_orbit", {"azimuth": 170, "elevation": 40})
    r.call("camera_zoom", {"delta": 85})   # far in: the islands leave the view
    time.sleep(1)
    ok, txt = r.call("camera_reset")
    r.check("camera_reset is Center & Fit", ok and "fitted to what is shown" in txt, txt)
    time.sleep(1.5)
    ok, ids, _ = ids_with(r, "island.")
    r.check("…and every island's pill is back in view", any(i.startswith("island.") for i in ids), str(sorted(ids)))
    pill = next((i for i in sorted(ids) if i.startswith("island.")), None)
    if pill:
        ok, txt = r.call("open_ui", {"target": pill})
        time.sleep(2)
        ok2, card, _ = ids_with(r, "board.islandCard")
        r.check("open_ui on an island's pill pins its card", ok and "board.islandCard" in card, txt)
        ok, txt = r.call("close_ui", {"target": "Island Card"})
        time.sleep(1)
        ok2, card, _ = ids_with(r, "board.islandCard")
        r.check("close_ui “Island Card” unpins it", ok and "board.islandCard" not in card, txt)
    r.call("select_file", {"path": "Sources/main.swift"})
    time.sleep(2.5)   # the island card's camera glide and the selection pill settle first
    ok, txt = r.call("open_ui", {"target": "board.selection"})
    r.check("open_ui on the “N selected” pill opens the selection's list", ok and "presented:Selection" in txt, txt)
    ok, txt = r.call("close_ui", {"target": "Selection"})
    r.check("close_ui “Selection” closes it", ok and "Selection" in txt, txt)
    r.call("clear_selection")
    r.call("clear_ui_hints")


def check_menu(r):
    """The menu bar of the RUNNING app — read in process, so it needs no accessibility and presses nothing: pass 2's
    items with their keys (Edit ▸ Undo / Redo / Select All / Copy / Delete, Go ▸ Zoom In / Out)."""
    ok, txt = r.call("list_ui_targets", {"kind": "menu"})
    menu = {t["id"]: t for t in parsed(txt).get("targets", [])}
    want = {"menu.Edit.Undo": "⌘Z", "menu.Edit.Redo": "⇧⌘Z", "menu.Edit.Select All": "⌘A", "menu.Edit.Copy": "⌘C",
            "menu.Go.Zoom In": "⌘+", "menu.Go.Zoom Out": "⌘-", "menu.Go.Center & Fit": "⌘0"}
    for mid, key in want.items():
        r.check(f"the menu bar has {mid[5:].replace('.', ' ▸ ')} on {key}", menu.get(mid, {}).get("key") == key, str(menu.get(mid)))
    r.check("the menu bar has Edit ▸ Delete (the ⌫ key)", "menu.Edit.Delete" in menu, str(sorted(menu)[:8]))


def throwaway_repo(scratch):
    repo = os.path.join(scratch, "pointer-repo")
    os.makedirs(os.path.join(repo, "Sources"), exist_ok=True)
    with open(os.path.join(repo, "Sources", "main.swift"), "w") as f:
        f.write("func greet() { print(\"hello\") }\ngreet()\n")
    with open(os.path.join(repo, "notes.txt"), "w") as f:
        f.write("pointer on-screen check\n")
    # A git repository with one file left new, so the board's git pill has something to show (QA pass 3).
    subprocess.run(["git", "init", "--quiet", repo], check=False)
    return repo


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--bin", required=True, help="the VerbinalCode binary (app and bridge)")
    ap.add_argument("--repo", help="the repository to open (default: a throwaway one)")
    ap.add_argument("--runs", type=int, default=1, help="passes, each with a fresh app (the hang was intermittent)")
    a = ap.parse_args()
    scratch = tempfile.mkdtemp(prefix="verbinal-pointer-")
    repo = a.repo or throwaway_repo(scratch)
    failed, sampled = 0, False
    try:
        for n in range(1, a.runs + 1):
            print(f"— run {n} of {a.runs}")
            r = Run(os.path.abspath(a.bin), repo, scratch)
            try:
                if not r.connect():
                    print("could not connect: is the binary current, and may it show windows here?")
                    return 2
                code = exercise(r)
                if code:
                    return code
            finally:
                r.close()
                sampled = sampled or bool(r.sampled)
            bad = len(r.results) - sum(r.results)
            failed += bad
            print(f"RESULT run {n}: {sum(r.results)} PASS · {bad} FAIL")
            time.sleep(2)
        print("GREEN" if failed == 0 else f"{failed} FAIL")
        return 0 if failed == 0 else 1
    finally:
        if not sampled:   # a hang sample is evidence: keep the folder it is in
            shutil.rmtree(scratch, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
