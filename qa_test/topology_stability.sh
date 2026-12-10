#!/bin/sh
# The topology is set in stone: fingerprint a repo's map in several separate processes (each with its own hash seed)
# and compare. Any difference names the lines that moved. Usage: qa_test/topology_stability.sh <repo> [6000|all] [runs]
REPO="$1"; CAP="${2:-6000}"; RUNS="${3:-3}"
OUT=$(mktemp -d)
cd "$(dirname "$0")/../native" || exit 1
for i in $(seq 1 "$RUNS"); do
  VERBINAL_SCALE_REPO="$REPO" VERBINAL_SCALE_CAP="$CAP" VERBINAL_TOPOLOGY_OUT="$OUT/run$i.txt" \
    swift test --skip-build --filter TopologyFingerprintProbeTests 2>&1 | grep "\[topology\]"
done
for i in $(seq 2 "$RUNS"); do
  if ! cmp -s "$OUT/run1.txt" "$OUT/run$i.txt"; then
    echo "DIFFERS: run1 vs run$i"; diff "$OUT/run1.txt" "$OUT/run$i.txt" | head -20; exit 1
  fi
done
echo "STABLE across $RUNS processes"
