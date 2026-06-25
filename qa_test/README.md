# qa_test — MCP tools QA

Test that **every MCP tool** works, on **any repo**.

- **[`mcp-tools-test-plan.md`](mcp-tools-test-plan.md)** — the authoritative plan: all 99 always-on tools (+2 edit-gated), grouped into phases, each with invocation, expected result, and how the mutation is restored. Use it as the manual/guided checklist and the spec.
- **[`run_mcp_tools.py`](run_mcp_tools.py)** — a runnable harness that automates the plan: opens one `VerbinalCode mcp` bridge, derives its inputs from the repo under test (first file / function / dir / base / commit), exercises each tool, restores all state, and prints a per-tool PASS/FAIL/SKIP report.

## Prerequisites

1. **Build the app from the current code** (the tool catalog is compiled in — a stale build lacks newer tools; the harness's `tools/list` check flags this):
   - SwiftPM: `swift build --package-path native` → binary at `native/.build/debug/VerbinalCode`, **or** rebuild + relaunch the Xcode app.
2. **Run the app** and **enable the MCP server**: Settings → **"Allow external AI agents"** (it's opt-in; once on, the app advertises the App-Group socket sidecar the bridge needs). Open a repo (or pass `--repo`).
3. **(Optional) editing:** launch the app with `VERBINAL_MCP_ALLOW_EDIT=1` and pass `--edit` to also test `apply_edit`/`save_file` (on a throwaway file).

## Run

```bash
python3 qa_test/run_mcp_tools.py --bin native/.build/debug/VerbinalCode            # uses the open repo
python3 qa_test/run_mcp_tools.py --bin native/.build/debug/VerbinalCode --repo ~/some/repo
python3 qa_test/run_mcp_tools.py --bin native/.build/debug/VerbinalCode --edit     # + edit tools
```

Exit code `0` = all tools PASS or explained SKIP; `1` = at least one FAIL (listed at the end); `2` = couldn't connect (app not running / MCP not enabled / sidecar absent).

> The `--bin` is the bridge: `VerbinalCode mcp` splices stdio to the *running* app's socket. So the binary you pass and the app you're driving should be the **same build** (so the catalog matches).

## Manual run

No Python? Follow `mcp-tools-test-plan.md` phase by phase — §1 has the copy-pasteable JSON-RPC handshake, and the Appendix-A checklist tracks every tool. Same coverage, by hand.
