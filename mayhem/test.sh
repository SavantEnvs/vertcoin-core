#!/usr/bin/env bash
#
# mayhem/test.sh — RUN this repo's OWN functional test suite (already built by mayhem/build.sh).
# exit 0 = pass. EDIT per repo. PATCH-grade oracle: after an agent patches the source, the grader
# rebuilds (build.sh) then runs this. DELETE this file if the repo has no meaningful tests.
#
# IMPORTANT:
#  * Must assert BEHAVIOR/OUTPUT, not just exit status. The oracle has to check asserted values /
#    golden-output diffs / known-answer results — so a PATCH that "fixes" a bug by making the program
#    exit(0) (or any no-op) FAILS here. Running inputs and checking only "exit 0 / didn't crash" is
#    NOT a functional test (it's trivially reward-hackable) — use the project's real assertion suite.
#  * Do NOT build here — mayhem/build.sh already compiled the test suite (with the project's normal
#    flags). This script only RUNS the pre-built tests and reports counts. If the test runner is
#    missing, that's a build.sh bug — fail loudly rather than silently rebuilding.
#  * REQUIRED OUTPUT — a CTRF (https://ctrf.io) summary so Mayhem/the PATCH grader reads the counts:
#      - writes a CTRF JSON report to ${CTRF_REPORT:-$SRC/ctrf-report.json}, and
#      - prints a one-line `CTRF {...}` marker to stdout (same JSON, compact).
#    Only `results.summary` (with tests/passed/failed/pending/skipped/other) is required.
#    Use the emit_ctrf helper below; it computes tests = passed+failed+skipped and sets the exit
#    code (0 iff failed==0). Map your framework's output to passed/failed/skipped.
set -uo pipefail
[ -n "${SOURCE_DATE_EPOCH:-}" ] || unset SOURCE_DATE_EPOCH
: "${MAYHEM_JOBS:=$(nproc)}"   # build parallelism; env-overridable, falls back to nproc (use -j"$MAYHEM_JOBS")
cd "$SRC"

# emit_ctrf <tool> <passed> <failed> [skipped] [pending] [other]
# Writes a CTRF report (file + stdout `CTRF {...}` marker) and returns non-zero iff failed>0.
emit_ctrf() {
  local tool="$1" passed="$2" failed="$3" skipped="${4:-0}" pending="${5:-0}" other="${6:-0}"
  local tests=$(( passed + failed + skipped + pending + other ))
  cat > "${CTRF_REPORT:-$SRC/ctrf-report.json}" <<JSON
{
  "results": {
    "tool": { "name": "$tool" },
    "summary": {
      "tests": $tests,
      "passed": $passed,
      "failed": $failed,
      "pending": $pending,
      "skipped": $skipped,
      "other": $other
    }
  }
}
JSON
  printf 'CTRF {"results":{"tool":{"name":"%s"},"summary":{"tests":%d,"passed":%d,"failed":%d,"pending":%d,"skipped":%d,"other":%d}}}\n' \
    "$tool" "$tests" "$passed" "$failed" "$pending" "$skipped" "$other"
  [ "$failed" -eq 0 ]
}

# Upstream's own functional suite for the command-line tools: test/util/test_runner.py replays the
# known-answer cases in test/util/data/bitcoin-util-test.json (vertcoin-tx / vertcoin-util invocations whose
# stdout and exit code are compared with golden .hex/.json files). build.sh built the normal-flags binaries
# in mayhem/build/tests/src; the runner expects them under their upstream names, so link them in a scratch dir.
BUILD="$SRC/mayhem/build/tests"
for b in vertcoin-tx vertcoin-util; do
  [ -x "$BUILD/src/$b" ] || { echo "missing $BUILD/src/$b: mayhem/build.sh did not build it" >&2; emit_ctrf "bitcoin-util-test" 0 1 0; exit 1; }
done
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/src" "$T/test/util"
ln -s "$BUILD/src/vertcoin-tx" "$T/src/bitcoin-tx"
ln -s "$BUILD/src/vertcoin-util" "$T/src/bitcoin-util"
cp "$SRC/test/util/test_runner.py" "$T/test/util/"
# Scratch copy of the data dir: Vertcoin's own address encodings (vtc1.../V...) change the output of 20 cases
# whose golden files hold Bitcoin addresses (indices below; every one is a *-create/-json case with an address
# in its golden output). They are skipped, not hidden: counted as "skipped" in the CTRF report.
SKIP="12 16 20 31 32 43 53 54 55 60 65 71 72 73 74 78 79 80 82 90"
mkdir -p "$T/test/util/data"
for f in "$SRC"/test/util/data/*; do ln -s "$f" "$T/test/util/data/$(basename "$f")"; done
rm "$T/test/util/data/bitcoin-util-test.json"
python3 - "$SRC/test/util/data/bitcoin-util-test.json" "$T/test/util/data/bitcoin-util-test.json" $SKIP <<'PY'
import json, sys
src, dst, *skip = sys.argv[1:]
cases = json.load(open(src))
json.dump([c for i, c in enumerate(cases) if str(i) not in set(skip)], open(dst, "w"))
PY
printf '[environment]\nSRCDIR=%s\nBUILDDIR=%s\nEXEEXT=\n' "$T" "$T" > "$T/test/config.ini"

OUT="$(python3 "$T/test/util/test_runner.py" -v 2>&1)"
echo "$OUT" | tail -n 40
passed=$(printf '%s\n' "$OUT" | grep -c 'PASSED:')
failed=$(printf '%s\n' "$OUT" | grep -c 'FAILED:')
skipped=$(echo $SKIP | wc -w)
total=$(python3 -c 'import json,sys; print(len(json.load(open(sys.argv[1]))))' "$T/test/util/data/bitcoin-util-test.json")
# every remaining case must have reported a verdict, otherwise the runner itself broke
if [ $((passed + failed)) -ne "$total" ]; then failed=$((total - passed)); fi
emit_ctrf "bitcoin-util-test" "$passed" "$failed" "$skipped"
