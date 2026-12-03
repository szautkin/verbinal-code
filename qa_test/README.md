# qa_test — MCP tools QA

Test that **every MCP tool** works, on **any repo** — and that it stays fast, safe, and unhangable.

**Two layers:** *coverage* (every tool once, restore) and *hardness* (budgets, bad input, concurrency, no hangs).

- **[`mcp-tools-test-plan.md`](mcp-tools-test-plan.md)** — the COVERAGE plan: all 99 always-on tools (+2 edit-gated), grouped into phases, each with invocation, expected result, and how the mutation is restored. The manual/guided checklist + spec.
- **[`run_mcp_tools.py`](run_mcp_tools.py)** — runnable coverage harness: opens one `VerbinalCode mcp` bridge, derives inputs from the repo under test, exercises each tool, restores state, prints PASS/FAIL/SKIP.
- **[`mcp-tools-hard-test-plan.md`](mcp-tools-hard-test-plan.md)** — the HARD plan: latency budgets (cold vs warm), a liveness-cross-checked hang protocol (20 s ceiling, not a 4-minute guess), an adversarial input matrix, determinism, cross-tool consistency, concurrency/the render-decoupling invariant, full-state restoration diff, capture integrity, and regression guards.
- **[`run_mcp_hard.py`](run_mcp_hard.py)** — runnable hard harness (two bridges, for liveness + concurrency). Verdicts: PASS / FAIL (app defect) / HBUG (the test is wrong) / SKIP.
- **[`run_pointer_onscreen.py`](run_pointer_onscreen.py)** — the pointing tools on the person's screen, end to end: launches its own app (auto-approved) on a throwaway repo, drives list_ui_targets / point_at_ui / show_ui_hints / open_ui·close_ui (popovers too) / Settings / select_ui under a followed hint / list_events through a real bridge. Any call that does not answer is a FAIL, and the app's threads are sampled. Needs an unlocked screen (exit 3 otherwise); `--runs N` repeats with a fresh app.
- **[`FINDINGS-2026-06-25.md`](FINDINGS-2026-06-25.md)** — resolution of the "5-tool hang" report (didn't reproduce; the real fixes shipped: classification cache, capture clamp, two harness bugs).

## Prerequisites

1. **Build the app from the current code** (the tool catalog is compiled in — a stale build lacks newer tools; the harness's `tools/list` check flags this):
   - SwiftPM: `swift build --package-path native` → binary at `native/.build/debug/VerbinalCode`, **or** rebuild + relaunch the Xcode app.
2. **Run the app** and **enable the MCP server**: Settings → **"Allow external AI agents"** (it's opt-in; once on, the app advertises the App-Group socket sidecar the bridge needs). Open a repo (or pass `--repo`).
   The harness starts an assistant **session** first (`start_session`), which the app asks you to allow in its
   "An assistant wants to start a session" window. For unattended runs, launch the **dev binary** with
   `VERBINAL_MCP_AUTOAPPROVE=1` (e.g. `VERBINAL_MCP=1 VERBINAL_MCP_AUTOAPPROVE=1 VERBINAL_TERMS_ACCEPTED=1 native/.build/debug/VerbinalCode`;
   the last takes the Terms of Use as accepted, so the gate does not cover the window — dev build only):
   it allows sessions without asking and says so in their log. The packaged app never does.
3. **(Optional) editing:** pass `--edit` to also test `apply_edit`/`save_file` (on a throwaway file). Code edits are always listed now, but they wait for the person ("Edit code: Ask me") — for an unattended run use the dev binary with `VERBINAL_MCP_AUTOAPPROVE=1`, which applies every change without asking and logs that it did. Changes take a `why`; the harnesses supply one.

## Run

```bash
# coverage (debug is fine)
python3 qa_test/run_mcp_tools.py --bin native/.build/debug/VerbinalCode            # uses the open repo
python3 qa_test/run_mcp_tools.py --bin native/.build/debug/VerbinalCode --repo ~/some/repo
python3 qa_test/run_mcp_tools.py --bin native/.build/debug/VerbinalCode --edit     # + edit tools

# hardness (use a RELEASE build for representative latency budgets)
python3 qa_test/run_mcp_hard.py  --bin native/.build/release/VerbinalCode
python3 qa_test/run_mcp_hard.py  --bin native/.build/release/VerbinalCode --scale 2.0   # relax budgets for a large repo
```

Exit code `0` = GREEN (coverage: all PASS/explained-SKIP; hard: no FAIL/HBUG, baseline restored); `1` = a FAIL (listed at the end); `2` = couldn't connect (app not running / MCP not enabled / sidecar absent). The hard harness needs a release build for the latency budgets to be meaningful.

> The `--bin` is the bridge: `VerbinalCode mcp` splices stdio to the *running* app's socket. So the binary you pass and the app you're driving should be the **same build** (so the catalog matches).

## Manual run

No Python? Follow `mcp-tools-test-plan.md` phase by phase — §1 has the copy-pasteable JSON-RPC handshake, and the Appendix-A checklist tracks every tool. Same coverage, by hand.
