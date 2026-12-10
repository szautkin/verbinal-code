"""The brutal interaction pass (the user, 2026-12-09: "you do not run tests with show all files… explode, drag, move,
pan and zoom; repeat; be brutal"). Show all, then for each island: focus → dissect → explode → zoom in/out → pan → orbit → move → un-explode → zoom
→ step out; repeated. Every step: drawn count, worst main-thread ping during it, a capture. Flags a step whose drawn count
while dissected exceeds the stage's own count by far (the world leaking back), or a stall over 250 ms.
Usage: python3 qa_test/brutal_interaction.py native/.build/release/VerbinalCode ~/projects/chromium /tmp/out optimized|detailed
Calls run concurrently, so the pinger measures the app's main thread; captures are not counted as stalls. A drawn count
past the stage's flags a capture to look at (the stage's own files landing late, or the world leaking back)."""
import json, os, sys, time, tempfile, threading
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from run_pointer_onscreen import Run
from run_qa_scene import image_of
BIN, REPO, OUT, MODE = sys.argv[1], os.path.expanduser(sys.argv[2]), sys.argv[3], sys.argv[4]
os.makedirs(OUT, exist_ok=True)
r = Run(BIN, REPO, tempfile.mkdtemp(prefix="brutal-"))
# Calls run CONCURRENTLY (replies are matched by id): only the write to the bridge is serialised, so the pinger measures
# the app's main thread, not a queue behind another call.
send_lock, id_lock = threading.Lock(), threading.Lock()
_send = r._send
def locked_send(frame):
    with send_lock: _send(frame)
r._send = locked_send
_call = r.call
def call(n, a=None, s=300):
    t = time.time(); ok, x = _call(n, a or {}, seconds=s); return x, time.time() - t
paused = threading.Event()
def settle(extra=1.5):
    for i in range(900):
        x, _ = call("list_activity")
        try:
            if json.loads(x).get("running", 1) == 0 and i > 0: break
        except Exception: pass
        time.sleep(0.5)
    time.sleep(extra)
stalls = []
stop = threading.Event()
def pinger():
    while not stop.is_set():
        if paused.is_set(): time.sleep(0.05); continue
        _, dt = call("get_current_view")
        if not paused.is_set(): stalls.append(dt * 1000)
        time.sleep(0.25)
log = open(os.path.join(OUT, "log.txt"), "w")
problems = []
n = [0]
def step(label, tool=None, args=None, world=None, stageMax=None, shot=True):
    stalls.clear()
    res = ""
    if tool:
        x, dt = call(tool, args or {}); res = x[:110].replace("\n", " ")
    settle()
    raw = call("get_current_view")[0]
    try:
        v = json.loads(raw)
    except ValueError:   # say what came back, and go on: one odd reply must not end the pass
        problems.append(f"step {n[0] + 1} {label}: get_current_view answered {raw[:200]!r}"); print("  !! odd reply:", raw[:200], flush=True)
        v = {}
    f = v.get("frame", {})
    focus = " › ".join(s.get("name", "?") + ("✂" if s.get("dissected") else "") for s in v.get("focus", []))
    worst = max(stalls) if stalls else 0
    n[0] += 1
    name = f"{n[0]:02d}-{label}.png"
    if shot:   # a capture renders on the main thread: not counted as the step's stall
        paused.set(); time.sleep(0.4)
        png = image_of(r, "capture_view", {"maxWidth": 1100}, seconds=300)
        if png: open(os.path.join(OUT, name), "wb").write(png)
        time.sleep(0.3); stalls.clear(); paused.clear()
    line = f"{name:34s} drawn {f.get('drawn')!s:>7} gpu {f.get('gpuMs')!s:>5} stall {worst:5.0f} ms | {focus or 'World'} | {res}"
    print(line, flush=True); log.write(line + "\n"); log.flush()
    if stageMax and (f.get("drawn") or 0) > stageMax:
        problems.append(f"{name}: drawn {f.get('drawn')} > {stageMax} — check the capture: the stage's own files landing, or the world leaking back")
    if worst > 250: problems.append(f"{name}: main thread stalled {worst:.0f} ms")
    return f.get("drawn") or 0
try:
    r.connect(wait=300); settle(3)
    call("set_blueprint_detail", {"layer": "code"})
    call("set_file_limit", {"all": True, "why": "brutal QA on the whole repository"}); settle(6)
    call("set_render_detail", {"mode": MODE, "why": "brutal QA"}); settle(6)
    threading.Thread(target=pinger, daemon=True).start()
    isl = json.loads(call("list_islands")[0]); isl = isl.get("islands", isl) if isinstance(isl, dict) else isl
    ids = [i["id"] for i in isl]
    targets = [t for t in ["base:printing", "base:third_party", "base:chrome", "base:url"] if t in ids]
    world = step("world", "camera_reset")
    for rnd, t in enumerate(targets + targets[:1]):
        short = t.split(":")[-1]
        step(f"{short}-focus", "focus_base", {"base": t})
        stage = step(f"{short}-dissect", "dissect_island", {"island": t})
        lim = max(stage * 3, stage + 2000)
        step(f"{short}-zoomout", "camera_zoom", {"delta": -300}, stageMax=lim)
        step(f"{short}-zoomin", "camera_zoom", {"delta": 80}, stageMax=lim)
        step(f"{short}-pan", "camera_pan", {"dx": 40, "dy": -30}, stageMax=lim, shot=False)
        step(f"{short}-orbit", "camera_orbit", {"azimuth": 120, "elevation": -10}, stageMax=lim, shot=False)
        ex = step(f"{short}-explode", "dissect_island", {"island": t, "explode": True})
        lim2 = max(ex * 3, ex + 2000)
        step(f"{short}-zoomout2", "camera_zoom", {"delta": -400}, stageMax=lim2)
        step(f"{short}-move", "move_plate", {"module": t, "dx": 30, "dz": 20, "why": "brutal QA: move the stage"}, stageMax=lim2)
        step(f"{short}-pan2", "camera_pan", {"dx": -80, "dy": 60}, stageMax=lim2, shot=False)
        step(f"{short}-zoomin2", "camera_zoom", {"delta": 70}, stageMax=lim2)
        step(f"{short}-moveback", "move_plate", {"module": t, "dx": -30, "dz": -20, "why": "brutal QA: put it back"}, stageMax=lim2, shot=False)
        step(f"{short}-unexplode", "dissect_island", {"island": t, "explode": False}, stageMax=lim2)
        step(f"{short}-stepout", "step_out")
        step(f"{short}-stepout2", "step_out")
        back = step(f"{short}-world", "step_out")
        if world and back < world * 0.5: problems.append(f"{short}: back at the world only {back} drawn (was {world})")
    print("PROBLEMS:" if problems else "no problems", flush=True)
    for p in problems: print("  " + p, flush=True)
    log.write("\n".join(["PROBLEMS:"] + problems) + "\n")
finally:
    stop.set(); log.close(); r.close()
