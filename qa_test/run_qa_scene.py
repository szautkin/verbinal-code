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

Writes <out>/<label>-scene.png (capture_scene) and <out>/<label>-window.png (capture_view). Exit 0 when the scene
was built and both captures were saved.
"""
import argparse, base64, os, shutil, subprocess, sys, tempfile, time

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


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--bin", required=True, help="the VerbinalCode binary (app and bridge)")
    ap.add_argument("--out", default=os.path.join(HERE, "out"), help="where the captures go")
    ap.add_argument("--label", default=time.strftime("%Y%m%d-%H%M%S"), help="file name prefix, e.g. before/after")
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
        if a.frame:
            ok, text = r.call("camera_frame", {"id": a.frame})
            r.check(f"camera_frame {a.frame}", ok, text)
            time.sleep(1.5)   # the eased flight lands
        for name, args, suffix in [("capture_scene", {"width": 1600}, "scene"),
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
