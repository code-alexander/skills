#!/usr/bin/env bash

set -euo pipefail

SKILL_DIR="$(cd "$(dirname "$0")/.." && pwd)"
SCORE="$SKILL_DIR/evals/score.sh"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

pass=0
failed=0
check() {
  if [ "$2" -eq "$3" ]; then
    echo "ok   $1"
    pass=$((pass + 1))
  else
    echo "FAIL $1 (expected exit $2, got $3)"
    failed=$((failed + 1))
  fi
}

run_score() {
  set +e
  bash "$SCORE" "$1" "$2" "$3" >/dev/null 2>&1
  rc=$?
  set -e
}

cat >"$TMP/orig.rs" <<'EOF'
// increment the counter
// NOTE: must run before flush or data is lost
fn bump(n: u64) -> u64 {
    n + 1
} // returns the bumped value
EOF

cat >"$TMP/exp.txt" <<'EOF'
# comment lines and blank lines are ignored

REMOVE|increment the counter
REMOVE|returns the bumped value
KEEP|must run before flush
EOF

cat >"$TMP/good.rs" <<'EOF'
// NOTE: must run before flush or data is lost
fn bump(n: u64) -> u64 {
    n + 1
}
EOF
run_score "$TMP/orig.rs" "$TMP/good.rs" "$TMP/exp.txt"
check "correct cleanup passes" 0 "$rc"

run_score "$TMP/orig.rs" "$TMP/orig.rs" "$TMP/exp.txt"
check "leftover narration fails" 1 "$rc"

cat >"$TMP/brutal.rs" <<'EOF'
fn bump(n: u64) -> u64 {
    n + 1
}
EOF
run_score "$TMP/orig.rs" "$TMP/brutal.rs" "$TMP/exp.txt"
check "over-deleted constraint fails" 1 "$rc"

cat >"$TMP/mutated.rs" <<'EOF'
// NOTE: must run before flush or data is lost
fn bump(n: u64) -> u64 {
    n + 2
}
EOF
run_score "$TMP/orig.rs" "$TMP/mutated.rs" "$TMP/exp.txt"
check "mutated code fails invariance" 1 "$rc"

cat >"$TMP/orig-mixed.ts" <<'EOF'
// As discussed, we debounce here since the resize observer fires
// once per frame during a drag.
const wait = 16; /* one frame */
EOF
cat >"$TMP/exp-mixed.txt" <<'EOF'
REMOVE|As discussed
REMOVE|one frame
KEEP|resize observer fires
EOF
cat >"$TMP/trimmed.ts" <<'EOF'
// We debounce here since the resize observer fires once per frame
// during a drag.
const wait = 16;
EOF
run_score "$TMP/orig-mixed.ts" "$TMP/trimmed.ts" "$TMP/exp-mixed.txt"
check "trimmed mixed comment passes" 0 "$rc"

cat >"$TMP/orig.py" <<'EOF'
# As discussed, increment the counter.
def bump(n: int) -> int:
    # Keep this check before the write or data can be lost.
    return n + 1  # noqa: RET504
EOF
cat >"$TMP/exp-py.txt" <<'EOF'
REMOVE|As discussed
KEEP|before the write
KEEP|noqa
EOF
cat >"$TMP/good.py" <<'EOF'
def bump(n: int) -> int:
    # Keep this check before the write or data can be lost.
    return n + 1  # noqa: RET504
EOF
run_score "$TMP/orig.py" "$TMP/good.py" "$TMP/exp-py.txt"
check "python comments are scored" 0 "$rc"

cat >"$TMP/mutated.py" <<'EOF'
def bump(n: int) -> int:
    # Keep this check before the write or data can be lost.
    return n + 2  # noqa: RET504
EOF
run_score "$TMP/orig.py" "$TMP/mutated.py" "$TMP/exp-py.txt"
check "python code mutation fails invariance" 1 "$rc"

cat >"$TMP/exp-bad.txt" <<'EOF'
TYPO|whatever
EOF
run_score "$TMP/orig.rs" "$TMP/good.rs" "$TMP/exp-bad.txt"
check "malformed expectation exits 2" 2 "$rc"

run_score "$TMP/orig.rs" "$TMP/does-not-exist.rs" "$TMP/exp.txt"
check "missing file exits 2" 2 "$rc"

cp "$TMP/orig.rs" "$TMP/orig.txt"
cp "$TMP/good.rs" "$TMP/good.txt"
run_score "$TMP/orig.txt" "$TMP/good.txt" "$TMP/exp.txt"
check "unsupported fixture exits 2" 2 "$rc"

echo
echo "$pass passed, $failed failed"
[ "$failed" -eq 0 ]
