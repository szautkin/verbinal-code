"""Where the UI thread goes (optimization plan, dev_info/optimization-plan-2026-12.md §3.3), scenario by scenario, on a live app. For each scenario: an 8 s window in which a pinger
measures the main thread's worst stall (MCP round trip of a main-actor read), `ps` samples process CPU, and
/usr/bin/sample records the main thread; then the top frames are aggregated.
args: BIN REPO OUT [showall]"""
import json, os, sys, time, subprocess, threading, tempfile, re
sys.path.insert(0, "/Users/szautkin/projects/verbinal-code/qa_test")
from run_pointer_onscreen import Run
BIN, REPO, OUT = sys.argv[1], os.path.expanduser(sys.argv[2]), sys.argv[3]
SHOWALL = len(sys.argv) > 4 and sys.argv[4] == "showall"
os.makedirs(OUT, exist_ok=True)
r = Run(BIN, REPO, tempfile.mkdtemp(prefix="uip-"))
lock = threading.Lock()
def call(n, a=None, s=300):
    with lock:
        t = time.time(); ok, x = r.call(n, a or {}, seconds=s); return x, time.time() - t
def settle(extra=2):
    for i in range(1200):
        x, _ = call("list_activity")
        try:
            if json.loads(x).get("running", 1) == 0 and i > 1: break
        except Exception: pass
        time.sleep(1)
    time.sleep(extra)
def cpu():
    out = subprocess.run(["ps", "-o", "%cpu=", "-p", str(r.app.pid)], capture_output=True, text=True).stdout.strip()
    try: return float(out)
    except Exception: return -1
def scenario(name, action=None, secs=8):
    stalls, cpus, stop = [], [], threading.Event()
    def ping():
        while not stop.is_set():
            _, dt = call("get_current_view"); stalls.append(dt * 1000); time.sleep(0.2)
    smp = subprocess.Popen(["/usr/bin/sample", str(r.app.pid), str(secs), "1", "-mayDie", "-file", os.path.join(OUT, name + ".sample.txt")],
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    th = threading.Thread(target=ping); th.start()
    t0 = time.time()
    while time.time() - t0 < secs:
        if action: action()
        cpus.append(cpu()); time.sleep(0.5)
    stop.set(); th.join(); smp.wait()
    v, _ = call("get_current_view"); f = json.loads(v).get("frame", {})
    s = sorted(stalls)
    line = (f"{name:34s} main-thread round trip: median {s[len(s)//2]:5.0f} ms, worst {s[-1]:6.0f} ms | process CPU avg "
            f"{sum(cpus)/len(cpus):5.0f}% | GPU {f.get('gpuMs')} ms, drawn {f.get('drawn')}")
    print(line, flush=True); open(os.path.join(OUT, "summary.txt"), "a").write(line + "\n")
try:
    r.connect(wait=300); settle(4)
    call("set_blueprint_detail", {"layer": "code"})
    if SHOWALL:
        call("set_file_limit", {"all": True, "why": "profile the UI on the whole repository"}); settle(6)
    call("camera_reset"); time.sleep(3)
    ONLY = os.environ.get("UIPROF_ONLY", "")
    if not ONLY: scenario("idle, nothing open")
    isl = json.loads(call("list_islands")[0]); isl = isl.get("islands", isl) if isinstance(isl, dict) else isl
    big = max(isl, key=lambda i: i.get("files", 0))["id"]
    call("focus_base", {"base": big}); time.sleep(3)
    if not ONLY: scenario("idle, island card pinned")
    k = [0]
    def orbit(): call("camera_orbit", {"azimuth": 6, "elevation": 0})
    if not ONLY: scenario("orbiting, island card pinned", orbit)
    found = json.loads(call("find_nodes", {"kind": "file", "limit": 5})[0])
    files = [n.get("path") or n.get("id", "").removeprefix("file:") for n in found.get("nodes", found.get("matches", []))]
    if files:
        call("select_file", {"path": files[0]}); time.sleep(2)
        if not ONLY: scenario("idle, file card pinned")
    call("clear_selection"); call("step_out"); time.sleep(2)
    def toggle():
        k[0] += 1; call("set_view_mode", {"mode": "file" if k[0] % 2 else "function"}); time.sleep(1.5)
    scenario("toggling Files - Functions", toggle, secs=10)
    def dissect():
        k[0] += 1
        if k[0] % 2: call("dissect_island", {"island": big})
        else: call("step_out"); call("step_out")
        time.sleep(2.5)
    scenario("dissect - step out", dissect, secs=12)
finally:
    r.close()
