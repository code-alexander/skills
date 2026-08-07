#!/usr/bin/env bash

set -u

for cmd in jq mktemp; do
  command -v "$cmd" >/dev/null 2>&1 || {
    echo "test: '$cmd' is required on PATH" >&2
    exit 1
  }
done

TEST_DIR=$(cd "$(dirname "$0")" && pwd)
SCRIPT="$TEST_DIR/../scripts/consensus.sh"
TEST_ROOT=$(mktemp -d "${TMPDIR:-/tmp}/consensus-test.XXXXXX") || exit 1
MOCK_BIN="$TEST_ROOT/bin"
ORIGINAL_PATH=$PATH
PASS=0
FAIL=0
CASE_NUMBER=0

cleanup() { rm -rf "$TEST_ROOT"; }
trap cleanup EXIT HUP INT TERM

mkdir "$MOCK_BIN"

cat > "$MOCK_BIN/claude" <<'MOCK'
#!/usr/bin/env bash
set -u

count_file="$MOCK_STATE/claude.count"
count=0
[ ! -f "$count_file" ] || count=$(cat "$count_file")
count=$((count + 1))
printf '%s\n' "$count" > "$count_file"
reply="$MOCK_STATE/claude.$count.txt"
[ -f "$reply" ] || exit 1
jq -Rs --arg session "claude-session" '{session_id: $session, result: .}' < "$reply"
MOCK

cat > "$MOCK_BIN/codex" <<'MOCK'
#!/usr/bin/env bash
set -u

count_file="$MOCK_STATE/codex.count"
count=0
[ ! -f "$count_file" ] || count=$(cat "$count_file")
count=$((count + 1))
printf '%s\n' "$count" > "$count_file"
reply="$MOCK_STATE/codex.$count.txt"
[ -f "$reply" ] || exit 1

output=""
while [ $# -gt 0 ]; do
  if [ "$1" = "-o" ] || [ "$1" = "--output-last-message" ]; then
    output="$2"
    break
  fi
  shift
done
[ -n "$output" ] || exit 1
cp "$reply" "$output"
printf '%s\n' '{"type":"thread.started","thread_id":"codex-thread"}'
MOCK

chmod +x "$MOCK_BIN/claude" "$MOCK_BIN/codex"

new_case() {
  CASE_NUMBER=$((CASE_NUMBER + 1))
  CASE_DIR="$TEST_ROOT/case-$CASE_NUMBER"
  mkdir "$CASE_DIR"
  printf '# Brief\n\nChoose an option.\n' > "$CASE_DIR/brief.md"
}

run_case() {
  PATH="$MOCK_BIN:$ORIGINAL_PATH" MOCK_STATE="$CASE_DIR" \
    /bin/bash "$SCRIPT" --out "$CASE_DIR/out" "$@" "$CASE_DIR/brief.md" \
    > "$CASE_DIR/stdout" 2> "$CASE_DIR/stderr"
  LAST_STATUS=$?
  RUN_DIR=$(sed -n 's/^run dir: //p' "$CASE_DIR/stdout" | head -n1)
}

run_case_with_default_output() {
  mkdir "$CASE_DIR/tmp"
  PATH="$MOCK_BIN:$ORIGINAL_PATH" MOCK_STATE="$CASE_DIR" TMPDIR="$CASE_DIR/tmp" \
    /bin/bash "$SCRIPT" "$CASE_DIR/brief.md" \
    > "$CASE_DIR/stdout" 2> "$CASE_DIR/stderr"
  LAST_STATUS=$?
  RUN_DIR=$(sed -n 's/^run dir: //p' "$CASE_DIR/stdout" | head -n1)
}

assert_equal() {
  [ "$1" = "$2" ] && return 0
  echo "  expected '$2', got '$1'" >&2
  return 1
}

assert_contains() {
  grep -Fq "$2" "$1" && return 0
  echo "  expected '$1' to contain: $2" >&2
  return 1
}

assert_exists() {
  [ -e "$1" ] && return 0
  echo "  expected '$1' to exist" >&2
  return 1
}

valid_consensus() {
  new_case
  cat > "$CASE_DIR/claude.1.txt" <<'REPLY'
Choose option A.

<verdict>
{"verdict":"propose","summary":"Choose A","objections":[],"concessions":[],"assumptions":["The budget is fixed"],"cruxes":[],"consequences":[]}
</verdict>
REPLY
  cat > "$CASE_DIR/codex.1.txt" <<'REPLY'
I agree.

<verdict>
{"verdict":"agree","summary":"Choose A","objections":[],"concessions":["A meets the limit"],"assumptions":["The deadline is fixed"],"cruxes":[],"consequences":["The team will use A"]}
</verdict>
REPLY

  run_case
  assert_equal "$LAST_STATUS" 0 || return 1
  assert_contains "$RUN_DIR/DECISION.md" "Choose option A." || return 1
  assert_contains "$RUN_DIR/DECISION.md" "The budget is fixed" || return 1
  assert_contains "$RUN_DIR/DECISION.md" "The deadline is fixed" || return 1
  assert_exists "$RUN_DIR/cli-logs/T01-claude-attempt1.claude.json" || return 1
  assert_exists "$RUN_DIR/cli-logs/T02-codex-attempt1.codex.jsonl" || return 1
}

defaults_to_temporary_output() {
  new_case
  cat > "$CASE_DIR/claude.1.txt" <<'REPLY'
Choose option A.

<verdict>
{"verdict":"propose","summary":"Choose A","objections":[],"concessions":[],"assumptions":[],"cruxes":[],"consequences":[]}
</verdict>
REPLY
  cat > "$CASE_DIR/codex.1.txt" <<'REPLY'
I agree.

<verdict>
{"verdict":"agree","summary":"Choose A","objections":[],"concessions":[],"assumptions":[],"cruxes":[],"consequences":["The team will use A"]}
</verdict>
REPLY

  run_case_with_default_output
  [ "$LAST_STATUS" -eq 0 ] || cat "$CASE_DIR/stderr" >&2
  assert_equal "$LAST_STATUS" 0 || return 1
  case "$RUN_DIR" in
    "$CASE_DIR/tmp"/consensus.*/0001-brief) ;;
    *) echo "  expected temporary run directory, got '$RUN_DIR'" >&2; return 1 ;;
  esac
  assert_exists "$RUN_DIR/DECISION.md" || return 1
}

rejects_missing_fields() {
  new_case
  cat > "$CASE_DIR/claude.1.txt" <<'REPLY'
Choose option A.

<verdict>
{"verdict":"propose","summary":"Choose A"}
</verdict>
REPLY
  cp "$CASE_DIR/claude.1.txt" "$CASE_DIR/claude.2.txt"

  run_case
  assert_equal "$LAST_STATUS" 3 || return 1
  assert_contains "$CASE_DIR/stderr" "verdict fields are missing, empty, or mistyped" || return 1
  assert_contains "$CASE_DIR/stderr" "invalid reply twice" || return 1
}

codex_first_turn_limit() {
  new_case
  cat > "$CASE_DIR/codex.1.txt" <<'REPLY'
Codex proposes option B.

<verdict>
{"verdict":"propose","summary":"Choose B","objections":[],"concessions":[],"assumptions":[],"cruxes":[],"consequences":[]}
</verdict>
REPLY
  cat > "$CASE_DIR/claude.1.txt" <<'REPLY'
Claude rejects option B.

<verdict>
{"verdict":"object","summary":"Choose A","objections":["B exceeds the budget"],"concessions":[],"assumptions":["The budget is fixed"],"cruxes":[],"consequences":[]}
</verdict>
REPLY

  run_case --first codex --max-turns 2
  assert_equal "$LAST_STATUS" 2 || return 1
  assert_contains "$RUN_DIR/DECISION.md" "Claude rejects option B." || return 1
  assert_contains "$RUN_DIR/DECISION.md" "Codex proposes option B." || return 1
  assert_contains "$RUN_DIR/DECISION.md" "The budget is fixed" || return 1
}

retries_early_impasse() {
  new_case
  cat > "$CASE_DIR/claude.1.txt" <<'REPLY'
Choose option A.

<verdict>
{"verdict":"propose","summary":"Choose A","objections":[],"concessions":[],"assumptions":[],"cruxes":[],"consequences":[]}
</verdict>
REPLY
  cat > "$CASE_DIR/codex.1.txt" <<'REPLY'
Choose option B.

<verdict>
{"verdict":"object","summary":"Choose B","objections":["A is slower"],"concessions":[],"assumptions":[],"cruxes":[],"consequences":[]}
</verdict>
REPLY
  cat > "$CASE_DIR/claude.2.txt" <<'REPLY'
We are stuck.

<verdict>
{"verdict":"impasse","summary":"No agreement","objections":["B costs more"],"concessions":[],"assumptions":[],"cruxes":["Speed versus cost"],"consequences":[]}
</verdict>
REPLY
  cat > "$CASE_DIR/claude.3.txt" <<'REPLY'
Choose option A.

<verdict>
{"verdict":"object","summary":"Choose A","objections":["B costs more"],"concessions":[],"assumptions":[],"cruxes":[],"consequences":[]}
</verdict>
REPLY
  cat > "$CASE_DIR/codex.2.txt" <<'REPLY'
I agree.

<verdict>
{"verdict":"agree","summary":"Choose A","objections":[],"concessions":["Cost matters more"],"assumptions":[],"cruxes":[],"consequences":["The team will use A"]}
</verdict>
REPLY

  run_case --max-turns 4
  assert_equal "$LAST_STATUS" 0 || return 1
  assert_contains "$CASE_DIR/stderr" "not allowed before the side's third turn" || return 1
  assert_exists "$RUN_DIR/cli-logs/T03-claude-attempt1.claude.json" || return 1
  assert_exists "$RUN_DIR/cli-logs/T03-claude-attempt2.claude.json" || return 1
}

judge_decides_turn_limit() {
  new_case
  cat > "$CASE_DIR/claude.1.txt" <<'REPLY'
Choose option A.

<verdict>
{"verdict":"propose","summary":"Choose A","objections":[],"concessions":[],"assumptions":["Cost matters most"],"cruxes":[],"consequences":[]}
</verdict>
REPLY
  cat > "$CASE_DIR/codex.1.txt" <<'REPLY'
Choose option B.

<verdict>
{"verdict":"object","summary":"Choose B","objections":["A is slower"],"concessions":[],"assumptions":["Speed matters most"],"cruxes":[],"consequences":[]}
</verdict>
REPLY
  cat > "$CASE_DIR/claude.2.txt" <<'REPLY'
Choose A because the budget is a hard constraint.

<verdict>
{"ruling":"A","decision_markdown":"Choose option A.","rationale":"A meets the fixed budget."}
</verdict>
REPLY

  run_case --max-turns 2 --judge
  assert_equal "$LAST_STATUS" 0 || return 1
  assert_contains "$RUN_DIR/DECISION.md" "ruling: A" || return 1
  assert_contains "$RUN_DIR/DECISION.md" "A meets the fixed budget." || return 1
  assert_contains "$RUN_DIR/DECISION.md" "Cost matters most" || return 1
  assert_contains "$RUN_DIR/DECISION.md" "Speed matters most" || return 1
}

run_test() {
  name=$1
  function_name=$2
  if "$function_name"; then
    PASS=$((PASS + 1))
    echo "ok - $name"
  else
    FAIL=$((FAIL + 1))
    echo "not ok - $name"
  fi
}

run_test "writes a consensus decision" valid_consensus
run_test "defaults to temporary output" defaults_to_temporary_output
run_test "rejects incomplete verdicts" rejects_missing_fields
run_test "handles Codex-first turn limits" codex_first_turn_limit
run_test "retries an early impasse" retries_early_impasse
run_test "writes a judged decision" judge_decides_turn_limit

printf '\n%s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
