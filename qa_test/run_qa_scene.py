#!/usr/bin/env python3
"""
Verbinal Code — the QA 2026-12-02 scene, rebuilt in one command (dev_info/qa-2026-12-02-dev-plan.md, phase 0).

The QA session that produced dev_info/qa_reports/ took ~30 MCP calls to set up: this repository in Functions view,
seven custom slabs, five role colours. Every fix in the plan is judged against that scene, so this builds it, then
captures the board and the window — before/after evidence for each change.

It opens a throwaway CLONE of this repository (committed state), never your working copy, so the slabs and colours
land in that clone's project, not yours — and that project in the run's own list (VERBINAL_PROJECTS_DIR), not your
recent projects. It launches its own app with the dev-only flags (VERBINAL_MCP=1, VERBINAL_MCP_AUTOAPPROVE=1,
VERBINAL_TERMS_ACCEPTED=1), like run_pointer_onscreen.py, whose runner it reuses.

Usage:
    python3 run_qa_scene.py --bin native/.build/debug/VerbinalCode [--out qa_test/out] [--label before]
    python3 run_qa_scene.py --bin … --flow qa_test/fixtures/mvc-architecture-view.json [--label after]

With --flow (QA pass 2) it plays that saved walk-through over the same scene and captures every step
(<label>-step<N>-window.png), then Exit, checking that the scene's 7 slabs come back exactly as they were.

Writes <out>/<label>-scene.png (capture_scene) and <out>/<label>-window.png (capture_view). Exit 0 when the scene
was built and both captures were saved.
"""
import argparse, base64, json, os, shutil, subprocess, sys, tempfile, time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from run_pointer_onscreen import Run  # noqa: E402  (the same launch + call path as the pointer harness)

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(HERE)

# The seven slabs of the report (qa_report_and_codeflow_spec.md, QA-03), with the colours and shapes in its captures.
SLABS = [
    ("App State",   "native/Sources/VerbinalCode/App",      "#F59E0B", "octagon"),
    ("Analysis",    "native/Sources/VerbinalCode/Analysis", "#10B981", "circle"),
    ("Scene",       "native/Sources/VerbinalCode/Scene",    "#06B6D4", "rect"),
    ("Render",      "native/Sources/VerbinalCode/Render",   "#3B82F6", "rect"),
    ("Shell UI",    "native/Sources/VerbinalCode/Shell",    "#8B5CF6", "octagon"),
    ("MCP & Agent", "native/Sources/VerbinalCode/MCP",      "#EC4899", "circle"),
    ("Core",        "native/Sources/VerbinalCode/Core",     "#64748B", "octagon"),
]
# The five role colours of QA-05.
ROLES = [("construct:entryPoint", "#FDE047", "cone"), ("pure", "#10B981", "sphere"),
         ("construct:handler", "#EC4899", "octahedron"), ("construct:godObject", "#EF4444", "spiked"),
         ("kind:component", "#8B5CF6", "panel")]


def clone(scratch):
    dest = os.path.join(scratch, "verbinal-code")
    subprocess.run(["git", "clone", "--quiet", "--no-hardlinks", REPO, dest], check=True)
    return dest


def image_of(r, name, args, seconds=60):
    """capture_* returns the PNG inline: the image part of the reply, decoded."""
    r.next_id += 1
    i = r.next_id
    r._send({"jsonrpc": "2.0", "id": i, "method": "tools/call", "params": {"name": name, "arguments": args}})
    m = r._wait(i, seconds)
    for part in ((m or {}).get("result") or {}).get("content") or []:
        if part.get("type") == "image":
            return base64.b64decode(part["data"])
    return None


def build(r):
    steps = [("set_view_mode", {"mode": "function"})]
    for name, under, color, shape in SLABS:
        steps.append(("create_slab", {"name": name, "under": under, "color": color, "shape": shape}))
    for type_, color, shape in ROLES:
        steps.append(("set_function_type_style", {"type": type_, "colorHex": color, "shape": shape}))
    for name, args in steps:
        if name != "set_view_mode":   # a change says why (the server requires it); the log keeps it
            args = dict(args, why="QA scene (run_qa_scene.py): rebuild the 2026-12-02 QA layout in a throwaway clone.")
        ok, text = r.call(name, args, seconds=60)
        r.check(f"{name} {args.get('name') or args.get('type') or args.get('mode')}", ok, text)
    time.sleep(4)   # the off-main rebuild settles (capture_scene's own advice)
    ok, text = r.call("camera_reset", {})
    r.check("camera_reset", ok, text)
    time.sleep(1.5)


def slab_rows(r):
    """list_slabs, parsed: [{name, enabled, files…}] (empty on an error)."""
    ok, text = r.call("list_slabs", {})
    try:
        data = json.loads(text) if ok else {}
    except ValueError:
        return []
    return data.get("slabs", data) if isinstance(data, dict) else data


def whole_layout(r):
    """Every island as list_islands describes it, keyed by id, plus slabs-only and the dependency rules."""
    ok, text = r.call("list_islands")
    out = {}
    try:
        data = json.loads(text) if ok else {}
        for i in data.get("islands", []):
            out[i["id"]] = json.dumps(i, sort_keys=True)
        out["slabsOnly"] = str(data.get("slabsOnly"))
    except ValueError:
        out["unreadable"] = text
    ok, text = r.call("list_dependency_rules")
    out["rules"] = text if ok else ""
    return out


def current_view(r):
    ok, text = r.call("get_current_view")
    try:
        return json.loads(text) if ok else {}
    except ValueError:
        return {}


def step_view(r):
    """What the step on screen is about, as the camera sees it now (QA3-05): (visible 0…1, blocked-by names, pose)."""
    v = current_view(r)
    seen = (v.get("codeFlow") or {}).get("view") or {}
    cam = v.get("camera") or {}
    pose = tuple(round(float(x), 1) for x in (cam.get("azimuthDeg", 0), cam.get("elevationDeg", 0), cam.get("distance", 0),
                                               *(cam.get("target") or {}).values()))
    return seen.get("visible"), seen.get("blockedBy") or [], pose


def stacked_pairs(r):
    """Islands whose footprints overlap with less than a package's depth (6) plus a building between them (X-1)."""
    ok, text = r.call("list_islands")
    try:
        isl = [i for i in json.loads(text).get("islands", []) if i.get("shown") == "shown" and i.get("bounds")] if ok else []
    except ValueError:
        return []
    out = []
    for a in range(len(isl)):
        for b in range(a + 1, len(isl)):
            p, q = isl[a], isl[b]
            pb, qb = p["bounds"], q["bounds"]
            overlap = pb["minX"] < qb["maxX"] and qb["minX"] < pb["maxX"] and pb["minZ"] < qb["maxZ"] and qb["minZ"] < pb["maxZ"]
            if overlap and 0 < abs(p["y"] - q["y"]) < 16:
                out.append(f"{p['name']}@{p['y']:g} / {q['name']}@{q['y']:g}")
    return out


def ui_targets(r, contains):
    ok, text = r.call("list_ui_targets", {"kind": "all", "contains": contains})
    try:
        return json.loads(text).get("targets", []) if ok else []
    except ValueError:
        return []


def box(t):
    x, y, w, h = t["at"]
    return (x, y, x + w, y + h)


def overlap(a, b):
    return min(a[2], b[2]) > max(a[0], b[0]) and min(a[3], b[3]) > max(a[1], b[1])


def check_cards(r, where, shot=None):
    """QA4-04: each island's card, pinned as the person pins it (open_ui on its name pill), lands whole, on screen,
    clear of the board's chrome, and near its island. Returns (cards checked, problems)."""
    ok, text = r.call("list_islands")
    try:
        islands = [i for i in json.loads(text).get("islands", []) if i.get("shown") == "shown"] if ok else []
    except ValueError:
        islands = []
    chrome = {}
    for tid in ("activity.bar", "codeflow.bar", "board.key", "board.selection", "board.git", "board.hiddenIslands"):
        t = next((t for t in ui_targets(r, tid) if t.get("id") == tid), None)
        if t:
            chrome[tid] = box(t)
    checked, problems, far = 0, [], []
    for isl in islands:
        pill_id = "island." + isl["id"]
        pill = next((t for t in ui_targets(r, pill_id) if t.get("id") == pill_id), None)
        if not pill:
            continue   # its pill isn't on screen (out of view, or its island covered)
        ok, text = r.call("open_ui", {"target": pill_id})
        if not ok:   # its pill slid away while the camera settled from the last pin: not this check's subject
            print(f"    ({isl['name']}: pill gone when pressed — skipped)")
            continue
        card = None
        for _ in range(8):   # pinning focuses the island (the camera glides to it); the card lands with it
            time.sleep(0.5)
            card = next((t for t in ui_targets(r, "board.islandCard") if t.get("id") == "board.islandCard"), None)
            if card:
                time.sleep(0.6)
                card = next((t for t in ui_targets(r, "board.islandCard") if t.get("id") == "board.islandCard"), card)
                break
        pill = next((t for t in ui_targets(r, pill_id) if t.get("id") == pill_id), pill)   # where its island is NOW
        if shot and card:   # the first card of the check, as the person sees it
            png = image_of(r, "capture_view", {"maxWidth": 1600})
            if png:
                with open(shot, "wb") as f:
                    f.write(png)
            shot = None
        r.call("close_ui", {"target": "Island Card"})
        time.sleep(1.2)   # the camera's glide to that island settles before the next pill is read
        if not card:
            problems.append(f"{isl['name']}: no card")
            continue
        checked += 1
        c = box(card)
        if os.environ.get("QA_CARD_DEBUG"):
            print(f"    {isl['name']}: card at {card['at']} clipped={card.get('clipped')} pill at {pill['at']} chrome {chrome}")
        if card.get("clipped"):
            problems.append(f"{isl['name']}: card cut off by the window ({card['at']})")
        for tid, ch in chrome.items():
            if overlap(c, ch):
                problems.append(f"{isl['name']}: card under {tid}")
        p = box(pill)
        px, py = (p[0] + p[2]) / 2, (p[1] + p[3]) / 2
        dx = max(c[0] - px, 0, px - c[2]); dy = max(c[1] - py, 0, py - c[3])
        far.append(round((dx * dx + dy * dy) ** 0.5))
    print(f"  {where}: {checked} card(s); distance card↔pill {sorted(far)}; problems: {problems or 'none'}")
    if checked == 0 and not problems:   # no island's pill in sight from this camera (covered, or out of view): nothing to pin
        print(f"  {where}: no island pill in sight — no card to check (the pointer harness checks the pills themselves)")
        return checked, problems
    r.check(f"{where}: every island's card lands whole, on screen and clear of the chrome (QA4-04)", not problems,
            "; ".join(problems[:6]))
    return checked, problems


def check_breaks(r):
    """check_dependencies, when the view declares rules: every file pair listed once (QA3-03)."""
    ok, text = r.call("check_dependencies")
    if not ok:
        return
    try:
        breaks = json.loads(text).get("breaks", [])
    except ValueError:
        return
    rows = [f for b in breaks for f in (b.get("files") or [])]
    keys = [json.dumps(f, sort_keys=True) for f in rows]
    print(f"  check_dependencies: {len(breaks)} break(s), {len(rows)} file rows, {len(set(keys))} distinct")
    r.check("check_dependencies lists each file pair once (QA3-03)", len(keys) == len(set(keys)),
            f"{len(keys) - len(set(keys))} repeated rows")


def play_flow(r, path, out, label):
    """Present a saved walk-through, capture each step, then Exit and compare the slabs with before."""
    with open(path, encoding="utf-8") as f:
        spec = json.load(f)
    before = slab_rows(r)
    whole_before = whole_layout(r)
    selected_before = any(t.get("id") == "board.selection" for t in ui_targets(r, "board.selection"))
    ok, text = r.call("present_code_flow", spec, seconds=60)   # a temporary view changes nothing saved: no `why`
    r.check(f"present_code_flow “{spec.get('title')}”", ok, text)
    if not ok:
        return
    poses = {}
    for n in range(1, len(spec["steps"]) + 1):
        if n > 1:
            ok, text = r.call("code_flow_step", {"step": "next"})
            r.check(f"code_flow_step → {n}", ok, text)
        time.sleep(2.5)   # the camera lands and the beads run
        visible, blocked, pose = step_view(r)
        poses[n] = pose
        print(f"  step {n} view: visible {visible}" + (f", blocked by {', '.join(blocked)}" if blocked else ""))
        r.check(f"step {n}: the camera sees what the step is about (QA3-05)", visible is not None and visible >= 0.95,
                f"visible {visible}, blocked by {blocked}")
        if n == 1:
            stacked = stacked_pairs(r)
            if stacked:
                print(f"  stacked within a package's reach (X-1): {'; '.join(stacked[:8])}" + (" …" if len(stacked) > 8 else ""))
            check_breaks(r)
        during = slab_rows(r)
        shown = ", ".join(f"{s.get('name')}={s.get('claimedFiles', s.get('files', '?'))}{'' if s.get('enabled', True) else ' (set aside)'}"
                          for s in during)
        print(f"  step {n} slabs: {shown}")
        png = image_of(r, "capture_view", {"maxWidth": 1600})
        dest = os.path.join(out, f"{label}-step{n}-window.png")
        if png:
            with open(dest, "wb") as f:
                f.write(png)
        r.check(f"step {n} capture → {dest}", png is not None)
        if n == 1 or n == len(spec["steps"]):   # after the capture: pinning a card focuses its island (the camera glides)
            check_cards(r, f"step {n}", shot=os.path.join(out, f"{label}-step{n}-card.png"))
    if len(spec["steps"]) >= 6:   # QA3-05's route: 1 → 6 → 1 must show step 1 as it was the first time
        for n in (6, 1):
            ok, text = r.call("code_flow_step", {"step": str(n)})
            r.check(f"code_flow_step → {n} (revisit)", ok, text)
            time.sleep(2.5)
        visible, blocked, pose = step_view(r)
        print(f"  step 1 after 6: visible {visible}" + (f", blocked by {', '.join(blocked)}" if blocked else "") + f"; pose {pose} (first time {poses.get(1)})")
        r.check("step 1 after step 6: the same view as the first time (QA3-05)", pose == poses.get(1), f"{pose} vs {poses.get(1)}")
        r.check("step 1 after step 6: the camera sees it (QA3-05)", visible is not None and visible >= 0.95,
                f"visible {visible}, blocked by {blocked}")
        png = image_of(r, "capture_view", {"maxWidth": 1600})
        if png:
            with open(os.path.join(out, f"{label}-step1-after6-window.png"), "wb") as f:
                f.write(png)
    ok, text = r.call("end_code_flow", {"keep": False})
    r.check("end_code_flow (Exit)", ok, text)
    time.sleep(1.5)
    after = slab_rows(r)
    r.check("Exit puts the scene's slabs back exactly", after == before,
            f"before {len(before)} slabs, after {len(after)}")
    selected_after = any(t.get("id") == "board.selection" for t in ui_targets(r, "board.selection"))
    r.check("…and the selection as it was before the walk-through (QA4-01)", selected_after == selected_before,
            f"selected before: {selected_before}, after Exit: {selected_after}")
    whole_after = whole_layout(r)
    diff = [k for k in whole_before if whole_before[k] != whole_after.get(k)]
    r.check("…and the whole layout: every island's place, height, turn, tags, shown, colour — and the rules", not diff,
            f"differs: {diff[:6]}")


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--bin", required=True, help="the VerbinalCode binary (app and bridge)")
    ap.add_argument("--out", default=os.path.join(HERE, "out"), help="where the captures go")
    ap.add_argument("--label", default=time.strftime("%Y%m%d-%H%M%S"), help="file name prefix, e.g. before/after")
    ap.add_argument("--flow", help="a saved walk-through (JSON) to play over the scene, capturing every step")
    ap.add_argument("--frame", help="a node id to frame before capturing, e.g. file:native/Sources/VerbinalCode/MCP/MCPServer.swift")
    a = ap.parse_args()
    scratch = tempfile.mkdtemp(prefix="verbinal-qa-scene-")
    os.makedirs(a.out, exist_ok=True)
    r = Run(os.path.abspath(a.bin), clone(scratch), scratch)
    try:
        if not r.connect(wait=90):
            print("could not connect: is the binary current, and may it show windows here?")
            return 2
        build(r)
        if a.flow:
            play_flow(r, a.flow, a.out, a.label)
        elif a.frame:
            ok, text = r.call("camera_frame", {"id": a.frame})
            r.check(f"camera_frame {a.frame}", ok, text)
            time.sleep(1.5)   # the eased flight lands
        for name, args, suffix in [] if a.flow else [("capture_scene", {"width": 1600}, "scene"),
                                                     ("capture_view", {"maxWidth": 1600}, "window")]:
            png = image_of(r, name, args)
            path = os.path.join(a.out, f"{a.label}-{suffix}.png")
            if png:
                with open(path, "wb") as f:
                    f.write(png)
            r.check(f"{name} → {path}", png is not None)
    finally:
        r.close()
        shutil.rmtree(scratch, ignore_errors=True)
    bad = len(r.results) - sum(r.results)
    print(f"RESULT: {sum(r.results)} PASS · {bad} FAIL")
    return 0 if bad == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
