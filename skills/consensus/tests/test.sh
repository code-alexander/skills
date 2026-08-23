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

if [ "${1-}" = "auth" ] && [ "${2-}" = "status" ]; then
  exit 0
fi

count_file="$MOCK_STATE/claude.count"
count=0
[ ! -f "$count_file" ] || count=$(cat "$count_file")
count=$((count + 1))
printf '%s\n' "$count" > "$count_file"
printf '%s\n' "$*" > "$MOCK_STATE/claude.args.$count"
reply="$MOCK_STATE/claude.$count.txt"
[ -f "$reply" ] || exit 1
jq -Rs --arg session "claude-session" '{session_id: $session, result: .}' < "$reply"
MOCK

cat > "$MOCK_BIN/codex" <<'MOCK'
#!/usr/bin/env bash
set -u

if [ "${1-}" = "login" ] && [ "${2-}" = "status" ]; then
  exit 0
fi

count_file="$MOCK_STATE/codex.count"
count=0
[ ! -f "$count_file" ] || count=$(cat "$count_file")
count=$((count + 1))
printf '%s\n' "$count" > "$count_file"
printf '%s\n' "$*" > "$MOCK_STATE/codex.args.$count"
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
CONFIDENTIAL-FRAME-A. Choose option A.

<verdict>
{"verdict":"propose","summary":"Choose A","next_action":"proceed","critical_claims":[{"claim":"The budget is fixed","status":"assumption","basis":"The brief states a fixed budget","if_false":"Option B may be preferable"}],"blockers":[],"optional_improvements":["Document the budget"],"invalidated_assumptions":[],"objections":[],"concessions":[],"cruxes":[],"consequences":["The team will use A"]}
</verdict>
REPLY
  cat > "$CASE_DIR/codex.1.txt" <<'REPLY'
Independently, choose option A.

<verdict>
{"verdict":"propose","summary":"Choose A","next_action":"proceed","critical_claims":[{"claim":"The budget is fixed","status":"assumption","basis":"The brief states a fixed budget","if_false":"Option B may be preferable"}],"blockers":[],"optional_improvements":[],"invalidated_assumptions":[],"objections":[],"concessions":[],"cruxes":[],"consequences":["The team will use A"]}
</verdict>
REPLY
  cat > "$CASE_DIR/claude.2.txt" <<'REPLY'
I accept the other position.

<verdict>
{"verdict":"agree","summary":"Choose A","next_action":"proceed","critical_claims":[{"claim":"The budget is fixed","status":"assumption","basis":"The brief states a fixed budget","if_false":"Option B may be preferable"}],"blockers":[],"optional_improvements":[],"invalidated_assumptions":[],"objections":[],"concessions":["The independent positions match"],"cruxes":[],"consequences":["The team will use A"]}
</verdict>
REPLY

  run_case
  assert_equal "$LAST_STATUS" 0 || return 1
  assert_contains "$RUN_DIR/DECISION.md" "| Decision | Choose A |" || return 1
  assert_contains "$RUN_DIR/DECISION.md" "The budget is fixed" || return 1
  if grep -Fq "CONFIDENTIAL-FRAME-A" "$RUN_DIR/cli-logs/T02-codex.prompt.md"; then
    echo "  second opening was anchored by the first" >&2
    return 1
  fi
  if grep -Fq "CONFIDENTIAL-FRAME-A" "$RUN_DIR/DECISION.md"; then
    echo "  decision copied the deliberation body" >&2
    return 1
  fi
  if grep -Fq "CONFIDENTIAL-FRAME-A" "$RUN_DIR/cli-logs/T03-claude.prompt.md"; then
    echo "  prose history was relayed to a later turn" >&2
    return 1
  fi
  assert_contains "$RUN_DIR/cli-logs/T03-claude.prompt.md" "Your latest position snapshot" || return 1
  if grep -Fq -- "--resume" "$CASE_DIR/claude.args.2"; then
    echo "  Claude session history was resumed" >&2
    return 1
  fi
  assert_exists "$RUN_DIR/cli-logs/T01-claude-attempt1.claude.json" || return 1
  assert_exists "$RUN_DIR/cli-logs/T02-codex-attempt1.codex.jsonl" || return 1
  assert_exists "$RUN_DIR/cli-logs/T03-claude-attempt1.claude.json" || return 1
}

defaults_to_temporary_output() {
  new_case
  cat > "$CASE_DIR/claude.1.txt" <<'REPLY'
Choose option A.

<verdict>
{"verdict":"propose","summary":"Choose A","next_action":"proceed","critical_claims":[],"blockers":[],"optional_improvements":[],"invalidated_assumptions":[],"objections":[],"concessions":[],"cruxes":[],"consequences":["Use A"]}
</verdict>
REPLY
  cat > "$CASE_DIR/codex.1.txt" <<'REPLY'
Choose A independently.

<verdict>
{"verdict":"propose","summary":"Choose A","next_action":"proceed","critical_claims":[],"blockers":[],"optional_improvements":[],"invalidated_assumptions":[],"objections":[],"concessions":[],"cruxes":[],"consequences":["Use A"]}
</verdict>
REPLY
  cat > "$CASE_DIR/claude.2.txt" <<'REPLY'
I agree.

<verdict>
{"verdict":"agree","summary":"Choose A","next_action":"proceed","critical_claims":[],"blockers":[],"optional_improvements":[],"invalidated_assumptions":[],"objections":[],"concessions":[],"cruxes":[],"consequences":["The team will use A"]}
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
{"verdict":"propose","summary":"Choose B","next_action":"proceed","critical_claims":[],"blockers":[],"optional_improvements":[],"invalidated_assumptions":[],"objections":[],"concessions":[],"cruxes":[],"consequences":["Use B"]}
</verdict>
REPLY
  cat > "$CASE_DIR/claude.1.txt" <<'REPLY'
Claude independently proposes option A.

<verdict>
{"verdict":"propose","summary":"Choose A","next_action":"targeted_revision","critical_claims":[{"claim":"The budget is fixed","status":"assumption","basis":"The brief","if_false":"B may win"}],"blockers":["B exceeds the budget"],"optional_improvements":[],"invalidated_assumptions":[],"objections":[],"concessions":[],"cruxes":[],"consequences":["Rework B"]}
</verdict>
REPLY

  run_case --first codex --max-turns 2
  assert_equal "$LAST_STATUS" 2 || return 1
  assert_contains "$RUN_DIR/DECISION.md" "| Claude | Choose A |" || return 1
  assert_contains "$RUN_DIR/DECISION.md" "| Codex | Choose B |" || return 1
  assert_contains "$RUN_DIR/DECISION.md" "The budget is fixed" || return 1
  assert_contains "$RUN_DIR/DECISION.md" "B exceeds the budget" || return 1
}

retries_changed_agreement() {
  new_case
  cat > "$CASE_DIR/claude.1.txt" <<'REPLY'
Choose A.

<verdict>
{"verdict":"propose","summary":"Choose A","next_action":"proceed","critical_claims":[],"blockers":[],"optional_improvements":[],"invalidated_assumptions":[],"objections":[],"concessions":[],"cruxes":[],"consequences":["Use A"]}
</verdict>
REPLY
  cat > "$CASE_DIR/codex.1.txt" <<'REPLY'
Choose B.

<verdict>
{"verdict":"propose","summary":"Choose B","next_action":"proceed","critical_claims":[],"blockers":[],"optional_improvements":[],"invalidated_assumptions":[],"objections":[],"concessions":[],"cruxes":[],"consequences":["Use B"]}
</verdict>
REPLY
  cat > "$CASE_DIR/claude.2.txt" <<'REPLY'
I agree, but choose C.

<verdict>
{"verdict":"agree","summary":"Choose C","next_action":"proceed","critical_claims":[],"blockers":[],"optional_improvements":[],"invalidated_assumptions":[],"objections":[],"concessions":[],"cruxes":[],"consequences":["Use C"]}
</verdict>
REPLY
  cat > "$CASE_DIR/claude.3.txt" <<'REPLY'
I agree with B unchanged.

<verdict>
{"verdict":"agree","summary":"Choose B","next_action":"proceed","critical_claims":[],"blockers":[],"optional_improvements":[],"invalidated_assumptions":[],"objections":[],"concessions":[],"cruxes":[],"consequences":["Use B"]}
</verdict>
REPLY

  run_case
  assert_equal "$LAST_STATUS" 0 || return 1
  assert_contains "$CASE_DIR/stderr" 'must preserve the other participant position unchanged' || return 1
  assert_exists "$RUN_DIR/cli-logs/T03-claude-attempt2.claude.json" || return 1
  assert_contains "$RUN_DIR/DECISION.md" "| Decision | Choose B |" || return 1
}

retries_early_impasse() {
  new_case
  cat > "$CASE_DIR/claude.1.txt" <<'REPLY'
Choose option A.

<verdict>
{"verdict":"propose","summary":"Choose A","next_action":"proceed","critical_claims":[],"blockers":[],"optional_improvements":[],"invalidated_assumptions":[],"objections":[],"concessions":[],"cruxes":[],"consequences":["Use A"]}
</verdict>
REPLY
  cat > "$CASE_DIR/codex.1.txt" <<'REPLY'
Choose option B.

<verdict>
{"verdict":"propose","summary":"Choose B","next_action":"targeted_revision","critical_claims":[],"blockers":["A is slower"],"optional_improvements":[],"invalidated_assumptions":[],"objections":[],"concessions":[],"cruxes":[],"consequences":["Revise A"]}
</verdict>
REPLY
  cat > "$CASE_DIR/claude.2.txt" <<'REPLY'
We are stuck.

<verdict>
{"verdict":"impasse","summary":"No agreement","next_action":"undecided","critical_claims":[],"blockers":["B costs more"],"optional_improvements":[],"invalidated_assumptions":[],"objections":["B costs more"],"concessions":[],"cruxes":["Speed versus cost"],"consequences":[]}
</verdict>
REPLY
  cat > "$CASE_DIR/claude.3.txt" <<'REPLY'
Choose option A.

<verdict>
{"verdict":"object","summary":"Choose A","next_action":"targeted_revision","critical_claims":[],"blockers":["B costs more"],"optional_improvements":[],"invalidated_assumptions":[],"objections":["B costs more"],"concessions":[],"cruxes":[],"consequences":["Revise B"]}
</verdict>
REPLY
  cat > "$CASE_DIR/codex.2.txt" <<'REPLY'
I agree.

<verdict>
{"verdict":"agree","summary":"Choose A","next_action":"targeted_revision","critical_claims":[],"blockers":["B costs more"],"optional_improvements":[],"invalidated_assumptions":[],"objections":[],"concessions":["Cost matters more"],"cruxes":[],"consequences":["The team will use A"]}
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
CONFIDENTIAL-JUDGE-A. Choose option A.

<verdict>
{"verdict":"propose","summary":"Choose A","next_action":"proceed","critical_claims":[{"claim":"Cost matters most","status":"assumption","basis":"Stakeholder preference","if_false":"B may win"}],"blockers":[],"optional_improvements":[],"invalidated_assumptions":[],"objections":[],"concessions":[],"cruxes":[],"consequences":["Use A"]}
</verdict>
REPLY
  cat > "$CASE_DIR/codex.1.txt" <<'REPLY'
Choose option B.

<verdict>
{"verdict":"propose","summary":"Choose B","next_action":"proceed","critical_claims":[{"claim":"Speed matters most","status":"assumption","basis":"Stakeholder preference","if_false":"A may win"}],"blockers":[],"optional_improvements":[],"invalidated_assumptions":[],"objections":[],"concessions":[],"cruxes":[],"consequences":["Use B"]}
</verdict>
REPLY
  cat > "$CASE_DIR/claude.2.txt" <<'REPLY'
Choose A because the budget is a hard constraint.

<verdict>
{"ruling":"A","summary":"Choose option A","next_action":"proceed","critical_claims":[{"claim":"The budget is fixed","status":"verified","basis":"The supplied brief","if_false":"B may be preferable"}],"blockers":[],"optional_improvements":["Measure speed after adoption"],"invalidated_assumptions":[],"consequences":["Use A"],"rationale":"A meets the fixed budget."}
</verdict>
REPLY

  run_case --max-turns 2 --judge
  assert_equal "$LAST_STATUS" 0 || return 1
  assert_contains "$RUN_DIR/DECISION.md" "ruling: A" || return 1
  assert_contains "$RUN_DIR/DECISION.md" "A meets the fixed budget." || return 1
  assert_contains "$RUN_DIR/DECISION.md" "| Decision | Choose option A |" || return 1
  assert_contains "$RUN_DIR/cli-logs/judge.prompt.md" "Cost matters most" || return 1
  if grep -Fq "CONFIDENTIAL-JUDGE-A" "$RUN_DIR/cli-logs/judge.prompt.md"; then
    echo "  judge received prose history" >&2
    return 1
  fi
}

hindsight_is_required_for_invalidated_assumptions() {
  new_case
  cat > "$CASE_DIR/claude.1.txt" <<'REPLY'
Reassess the approach.

<verdict>
{"verdict":"propose","summary":"Reassess before remediation","next_action":"reassess_approach","critical_claims":[{"claim":"The current approach scales","status":"verified","basis":"The supplied measurement falsifies it","if_false":"The approach should be reconsidered"}],"blockers":["The scaling premise failed"],"optional_improvements":[],"invalidated_assumptions":["The current approach scales"],"objections":[],"concessions":[],"cruxes":[],"consequences":["Pause remediation"]}
</verdict>
REPLY
  cat > "$CASE_DIR/codex.1.txt" <<'REPLY'
Independently, reassess the approach.

<verdict>
{"verdict":"propose","summary":"Reassess before remediation","next_action":"reassess_approach","critical_claims":[{"claim":"The current approach scales","status":"verified","basis":"The supplied measurement falsifies it","if_false":"The approach should be reconsidered"}],"blockers":["The scaling premise failed"],"optional_improvements":[],"invalidated_assumptions":["The current approach scales"],"objections":[],"concessions":[],"cruxes":[],"consequences":["Pause remediation"]}
</verdict>
REPLY
  cat > "$CASE_DIR/claude.2.txt" <<'REPLY'
I agree.

<verdict>
{"verdict":"agree","summary":"Reassess before remediation","next_action":"reassess_approach","critical_claims":[{"claim":"The current approach scales","status":"verified","basis":"The supplied measurement falsifies it","if_false":"The approach should be reconsidered"}],"blockers":["The scaling premise failed"],"optional_improvements":[],"invalidated_assumptions":["The current approach scales"],"objections":[],"concessions":[],"cruxes":[],"consequences":["Invoke hindsight"]}
</verdict>
REPLY

  run_case
  assert_equal "$LAST_STATUS" 0 || return 1
  assert_contains "$RUN_DIR/DECISION.md" "| Hindsight | required before remediation |" || return 1
  assert_contains "$RUN_DIR/DECISION.md" "The current approach scales" || return 1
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
run_test "rejects changed agreement" retries_changed_agreement
run_test "retries an early impasse" retries_early_impasse
run_test "writes a judged decision" judge_decides_turn_limit
run_test "marks invalidated assumptions for hindsight" hindsight_is_required_for_invalidated_assumptions

printf '\n%s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
