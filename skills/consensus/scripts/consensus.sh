#!/usr/bin/env bash

set -uo pipefail

SKILL_DIR=$(cd "$(dirname "$0")/.." && pwd)

usage() {
  cat <<'USAGE'
Usage: consensus.sh [options] <brief.md>

Options:
  --first claude|codex     First independent opener and first rebuttal (default: claude)
  --max-turns N            Total turn limit including two independent openings,
                           minimum 2 (default: 10)
  --out DIR                Parent output directory (default: temporary directory)
  --name SLUG              Run name (default: brief filename)
  --claude-model M         Claude model (default: CLI default)
  --codex-model M          Codex model (default: Codex config)
  --judge                  Ask a fresh Claude session to decide unresolved runs
  --judge-model M          Claude judge model (default: CLI default)

Exit codes:
  0  Consensus or judged decision
  2  Impasse or turn limit
  3  Usage, CLI, or protocol failure
USAGE
}

die() { echo "consensus: error: $*" >&2; exit 3; }
need_value() { [ "$2" -ge 2 ] || die "missing value for $1"; }

FIRST="claude"
MAX_TURNS=10
OUT_DIR=""
SLUG=""
CLAUDE_MODEL=""
CODEX_MODEL=""
JUDGE=0
JUDGE_MODEL=""
BRIEF=""

while [ $# -gt 0 ]; do
  case "$1" in
    --first)          need_value "$1" $#; FIRST="$2"; shift 2 ;;
    --max-turns)      need_value "$1" $#; MAX_TURNS="$2"; shift 2 ;;
    --out)            need_value "$1" $#; OUT_DIR="$2"; shift 2 ;;
    --name)           need_value "$1" $#; SLUG="$2"; shift 2 ;;
    --claude-model)   need_value "$1" $#; CLAUDE_MODEL="$2"; shift 2 ;;
    --codex-model)    need_value "$1" $#; CODEX_MODEL="$2"; shift 2 ;;
    --judge)          JUDGE=1; shift ;;
    --judge-model)    need_value "$1" $#; JUDGE_MODEL="$2"; shift 2 ;;
    -h|--help)        usage; exit 0 ;;
    -*)               die "unknown option: $1" ;;
    *)                [ -z "$BRIEF" ] || die "unexpected extra argument: $1"; BRIEF="$1"; shift ;;
  esac
done

[ -n "$BRIEF" ] || { usage >&2; die "brief file required"; }
[ -f "$BRIEF" ] || die "brief not found: $BRIEF"
case "$FIRST" in claude|codex) ;; *) die "--first must be claude or codex" ;; esac
case "$MAX_TURNS" in ''|*[!0-9]*) die "--max-turns must be a positive integer" ;; esac
MAX_TURNS=$((10#$MAX_TURNS))
[ "$MAX_TURNS" -ge 2 ] || die "--max-turns must be at least 2"

for cmd in jq claude codex mktemp; do
  command -v "$cmd" >/dev/null 2>&1 || die "'$cmd' is required on PATH.
  jq:     'brew install jq' or 'winget install jqlang.jq'
  claude: https://claude.com/claude-code
  codex:  https://developers.openai.com/codex/cli
  mktemp: provided by your operating system"
done

claude auth status >/dev/null 2>&1 || die "Claude CLI is not authenticated in this execution context"
codex login status >/dev/null 2>&1 || die "Codex CLI is not authenticated in this execution context"

slugify() {
  printf '%s' "$1" | tr '[:upper:]' '[:lower:]' | tr -cs 'a-z0-9' '-' | sed 's/^-*//;s/-*$//'
}

if [ -z "$SLUG" ]; then
  base=$(basename "$BRIEF")
  SLUG=$(slugify "${base%.*}")
else
  SLUG=$(slugify "$SLUG")
fi
[ -n "$SLUG" ] || SLUG="debate"

[ -n "$OUT_DIR" ] || OUT_DIR=$(mktemp -d "${TMPDIR:-/tmp}/consensus.XXXXXX") \
  || die "cannot create temporary output directory"
mkdir -p "$OUT_DIR" || die "cannot create $OUT_DIR"
last=0
for path in "$OUT_DIR"/[0-9]*-*; do
  [ -d "$path" ] || continue
  name=${path##*/}
  number=${name%%-*}
  case "$number" in ''|*[!0-9]*) continue ;; esac
  number=$((10#$number))
  [ "$number" -le "$last" ] || last=$number
done

while :; do
  candidate=$((last + 1))
  next=$(printf '%04d' "$candidate")
  reservation="$OUT_DIR/.$next.lock"
  RUN_DIR="$OUT_DIR/$next-$SLUG"
  if ! mkdir "$reservation" 2>/dev/null; then
    last=$candidate
    continue
  fi
  if mkdir "$RUN_DIR" 2>/dev/null; then
    rmdir "$reservation" || die "cannot remove $reservation"
    break
  fi
  rmdir "$reservation" || die "cannot remove $reservation"
  [ -e "$RUN_DIR" ] || die "cannot create $RUN_DIR"
  last=$candidate
done

mkdir "$RUN_DIR/turns" "$RUN_DIR/cli-logs" || die "cannot create run directories"
cp "$BRIEF" "$RUN_DIR/brief.md" || die "cannot copy brief into $RUN_DIR"
DATE=$(date +%Y-%m-%d)
echo "run dir: $RUN_DIR"

cp "$SKILL_DIR/references/protocol.md" "$RUN_DIR/protocol.md" \
  || die "cannot copy protocol into $RUN_DIR"

CLAUDE_SESSION=""
CODEX_THREAD=""
CLAUDE_TOOLS=(--allowedTools "Read" "Glob" "Grep" "Bash(git diff:*)" "Bash(git log:*)" "Bash(git show:*)" "Bash(git status:*)")
CODEX_SANDBOX=(-c 'sandbox_mode="read-only"')

run_claude() {
  local json="$RUN_DIR/cli-logs/$3.claude.json"
  local model_args=()
  [ -n "$CLAUDE_MODEL" ] && model_args=(--model "$CLAUDE_MODEL")
  claude -p --output-format json ${model_args[@]+"${model_args[@]}"} "${CLAUDE_TOOLS[@]}" \
    < "$1" > "$json" 2>>"$RUN_DIR/cli-logs/claude.stderr" || return 1
  CLAUDE_SESSION=$(jq -r '.session_id // empty' "$json") || return 1
  [ -n "$CLAUDE_SESSION" ] || return 1
  jq -r '.result // empty' "$json" > "$2" || return 1
}

run_codex() {
  local events="$RUN_DIR/cli-logs/$3.codex.jsonl"
  local model_args=()
  [ -n "$CODEX_MODEL" ] && model_args=(-m "$CODEX_MODEL")
  codex exec --skip-git-repo-check "${CODEX_SANDBOX[@]}" --json -o "$2" ${model_args[@]+"${model_args[@]}"} - \
    < "$1" > "$events" 2>>"$RUN_DIR/cli-logs/codex.stderr" || return 1
  CODEX_THREAD=$(jq -r 'select(.type == "thread.started") | .thread_id' "$events" | head -n1)
  [ -n "$CODEX_THREAD" ] || return 1
  [ -f "$2" ] || : > "$2"
}

run_side() {
  if [ "$1" = "claude" ]; then
    run_claude "$2" "$3" "$4"
  else
    run_codex "$2" "$3" "$4"
  fi
}

# Parse the final verdict block. Earlier markers remain part of the body.
split_reply() {
  awk -v bodyf="$2" -v vf="$3.raw" '
    { buf = buf $0 "\n" }
    END {
      ct = "</verdict>"; ot = "<verdict>"
      ci = 0; i = 1
      while ((j = index(substr(buf, i), ct)) > 0) { ci = i + j - 1; i = ci + length(ct) }
      if (ci == 0) exit 1
      tail = substr(buf, ci + length(ct))
      gsub(/[ \t\r\n]/, "", tail)
      if (tail != "") exit 1
      head = substr(buf, 1, ci - 1)
      oi = 0; i = 1
      while ((j = index(substr(head, i), ot)) > 0) { oi = i + j - 1; i = oi + length(ot) }
      if (oi == 0) exit 1
      printf "%s", substr(head, 1, oi - 1) > bodyf
      printf "%s", substr(head, oi + length(ot)) > vf
    }' "$1" || { rm -f "$3.raw"; return 1; }
  grep -v '^```' "$3.raw" | jq -c '.' > "$3" 2>/dev/null
  rm -f "$3.raw"
  [ -s "$3" ]
}

validate_verdict() {
  local verdict next_action
  jq -e 'type == "object"
         and (.verdict | type == "string")
         and (.summary | type == "string" and length > 0)
         and (.next_action | type == "string")
         and (.critical_claims | type == "array" and all(.[];
              type == "object"
              and (.claim | type == "string" and length > 0)
              and (.status == "verified" or .status == "assumption" or .status == "unknown")
              and (.basis | type == "string" and length > 0)
              and (.if_false | type == "string" and length > 0)))
         and ([.blockers, .optional_improvements, .invalidated_assumptions,
               .objections, .concessions, .cruxes, .consequences]
              | all(type == "array" and all(.[]; type == "string" and length > 0)))' \
     "$1" >/dev/null 2>&1 \
    || { echo "verdict fields are missing, empty, or mistyped"; return 0; }

  verdict=$(jq -r '.verdict' "$1")
  next_action=$(jq -r '.next_action' "$1")
  case "$next_action" in
    proceed|targeted_revision|reassess_approach|undecided) ;;
    *) echo 'missing or invalid next_action value' ;;
  esac
  if [ "$(jq -r '.invalidated_assumptions | length' "$1")" -gt 0 ] \
     && [ "$next_action" != "reassess_approach" ]; then
    echo 'accepted invalidated assumptions require next_action "reassess_approach"'
  fi
  if [ "$next_action" = "proceed" ] \
     && [ "$(jq -r '.blockers | length' "$1")" -gt 0 ]; then
    echo 'next_action "proceed" requires an empty blockers array'
  fi
  case "$verdict" in
    propose)
      [ "$3" -eq 1 ] || echo '"propose" is only valid for a participant opening' ;;
    object)
      if [ "$3" -le 1 ]; then
        echo 'a participant opening must use verdict "propose"'
      elif [ "$(jq -r '.objections | length' "$1")" -eq 0 ]; then
        echo '"object" requires at least one objection'
      fi ;;
    agree)
      if [ "$3" -le 1 ]; then
        echo 'a participant opening must use verdict "propose"'
      elif [ "$(jq -r '.objections | length' "$1")" -ne 0 ]; then
        echo '"agree" requires an empty objections array'
      elif [ "$(jq -r '.consequences | length' "$1")" -eq 0 ]; then
        echo '"agree" requires at least one consequence'
      elif [ "$next_action" = "undecided" ]; then
        echo '"agree" requires a decided next_action'
      fi ;;
    impasse)
      if [ "$3" -le 1 ]; then
        echo 'a participant opening must use verdict "propose"'
      elif [ "$3" -lt 3 ]; then
        echo "\"impasse\" is not allowed before the side's third turn"
      elif [ "$(jq -r '.cruxes | length' "$1")" -eq 0 ]; then
        echo '"impasse" requires at least one crux'
      elif [ "$next_action" != "undecided" ]; then
        echo '"impasse" requires next_action "undecided"'
      fi ;;
    *)
      echo 'missing or invalid verdict value' ;;
  esac
}

agree_matches_previous() {
  local accepted current
  accepted=$(jq -S -c '{summary, next_action,
    critical_claims: (.critical_claims | sort_by(.claim, .status, .basis, .if_false)),
    blockers: (.blockers | sort),
    optional_improvements: (.optional_improvements | sort),
    invalidated_assumptions: (.invalidated_assumptions | sort)}' "$1") || return 1
  current=$(jq -S -c '{summary, next_action,
    critical_claims: (.critical_claims | sort_by(.claim, .status, .basis, .if_false)),
    blockers: (.blockers | sort),
    optional_improvements: (.optional_improvements | sort),
    invalidated_assumptions: (.invalidated_assumptions | sort)}' "$2") || return 1
  [ "$accepted" = "$current" ]
}

append_log() {
  {
    printf '\n## Turn %s: %s (%s)\n\n' "$1" "$2" "$(jq -r '.verdict' "$3")"
    jq -r '"**Summary:** " + .summary' "$3"
    jq -r '"\n**Next action:** `" + .next_action + "`"' "$3"
    jq -r 'def section(name; items):
             if (items | length) > 0 then
               "\n**" + name + ":**\n" + (items | map("- " + .) | join("\n"))
             else empty end;
           if (.critical_claims | length) > 0 then
             "\n**Critical claims:**\n" +
             (.critical_claims | map("- [" + .status + "] " + .claim + " — " + .basis +
                                     " (if false: " + .if_false + ")") | join("\n"))
           else empty end,
           section("Blockers"; .blockers),
           section("Optional improvements"; .optional_improvements),
           section("Invalidated assumptions"; .invalidated_assumptions),
           section("Objections"; .objections),
           section("Concessions"; .concessions),
           section("Cruxes"; .cruxes)' "$3"
  } >> "$RUN_DIR/log.md"
}

write_list() {
  local heading=$1
  local expression=$2
  local verdict_file=$3
  printf '## %s\n\n' "$heading"
  jq -r "${expression} | if length == 0 then \"None.\" else map(\"- \" + .) | join(\"\\n\") end" \
    "$verdict_file"
  printf '\n\n'
}

write_claims() {
  local verdict_file=$1
  printf '## Critical claims and assumptions\n\n'
  if [ "$(jq -r '.critical_claims | length' "$verdict_file")" -eq 0 ]; then
    printf 'None identified.\n\n'
    return
  fi
  printf '| Status | Claim or assumption | Basis | If false |\n'
  printf '|---|---|---|---|\n'
  jq -r '.critical_claims[] |
         [.status, .claim, .basis, .if_false] |
         map(gsub("\\|"; "\\\\|")) |
         "| " + join(" | ") + " |"' "$verdict_file"
  printf '\n'
}

write_snapshot_row() {
  local participant=$1
  local verdict_file=$2
  jq -r --arg participant "$participant" '
    def cell: gsub("\\|"; "\\\\|") | gsub("[\\r\\n]+"; " ");
    def list(items): if (items | length) == 0 then "None" else (items | join("; ")) end;
    def claims: if (.critical_claims | length) == 0 then "None" else
      (.critical_claims | map("[" + .status + "] " + .claim + " — " + .basis + " (if false: " + .if_false + ")") | join("; ")) end;
    "| " + ($participant | cell) + " | " + (.summary | cell) + " | `" + .next_action + "` | " +
    (claims | cell) + " | " + (list(.blockers) | cell) + " | " + (list(.objections) | cell) + " |"' "$verdict_file"
}

hindsight_required() {
  [ "$(jq -r '.next_action' "$1")" = "reassess_approach" ] \
    || [ "$(jq -r '.invalidated_assumptions | length' "$1")" -gt 0 ]
}

printf '# Deliberation log: %s\n\nDate: %s | First: %s | Turn limit: %s\n' \
  "$SLUG" "$DATE" "$FIRST" "$MAX_TURNS" > "$RUN_DIR/log.md" || die "cannot write log.md"

SIDE="$FIRST"
[ "$FIRST" = "claude" ] && OTHER="codex" || OTHER="claude"
PREV_VERDICT=""
LAST_CLAUDE_VERDICT=""
LAST_CODEX_VERDICT=""
OUTCOME="cap"
FINAL_VERDICT=""
DECISION_VERDICT=""
turn=1

while [ "$turn" -le "$MAX_TURNS" ]; do
  tag=$(printf 'T%02d-%s' "$turn" "$SIDE")
  prompt="$RUN_DIR/cli-logs/$tag.prompt.md"
  reply="$RUN_DIR/cli-logs/$tag.reply.md"
  side_turn=$(((turn + 1) / 2))

  {
    cat "$RUN_DIR/protocol.md"
    printf '\n---\n\n# Brief\n\n'
    cat "$RUN_DIR/brief.md"
    printf '\n---\n\n'
    if [ "$side_turn" -eq 1 ]; then
      printf 'Give your independent opening position. You have not seen the other participant. Use verdict "propose".\n'
    else
      if [ "$SIDE" = "claude" ]; then
        own_verdict="$LAST_CLAUDE_VERDICT"
      else
        own_verdict="$LAST_CODEX_VERDICT"
      fi
      printf '# Your latest position snapshot\n\n'
      jq -c '.' "$own_verdict"
      printf '\n\n# Other participant latest position snapshot\n\n'
      jq -c '.' "$PREV_VERDICT"
      printf '\n\nUpdate your position, address each objection, and end with a complete current snapshot. Do not reconstruct prior discussion.\n'
    fi
  } > "$prompt"
  cp "$prompt" "$prompt.orig" || die "cannot copy turn prompt"

  verdict_json="$RUN_DIR/turns/$tag.verdict.json"
  body="$RUN_DIR/turns/$tag.md"
  ok=0
  attempt=1
  while [ "$attempt" -le 2 ]; do
    run_side "$SIDE" "$prompt" "$reply" "$tag-attempt$attempt" \
      || die "$SIDE CLI failed on turn $turn (see $RUN_DIR/cli-logs/)"
    if ! grep -q '[^[:space:]]' "$reply" 2>/dev/null; then
      error="reply was empty"
    elif split_reply "$reply" "$body" "$verdict_json"; then
      error=$(validate_verdict "$verdict_json" "$turn" "$side_turn")
      if [ -z "$error" ] && [ "$(jq -r '.verdict' "$verdict_json")" = "agree" ] \
         && ! agree_matches_previous "$verdict_json" "$PREV_VERDICT"; then
        error='"agree" must preserve the other participant position unchanged'
      fi
    else
      error="reply did not end with a verdict JSON block"
    fi
    if [ -z "$error" ]; then
      ok=1
      break
    fi
    echo "turn $turn ($SIDE): invalid reply ($error); retrying" >&2
    {
      printf 'Your last reply was invalid: %s. Send a corrected reply.\n\n' "$error"
      cat "$prompt.orig"
    } > "$prompt"
    attempt=$((attempt + 1))
  done
  [ "$ok" -eq 1 ] || die "$SIDE produced an invalid reply twice on turn $turn"

  grep -q '[^[:space:]]' "$body" 2>/dev/null || jq -r '.summary' "$verdict_json" > "$body"
  append_log "$turn" "$SIDE" "$verdict_json"
  if [ "$SIDE" = "claude" ]; then
    LAST_CLAUDE_VERDICT="$verdict_json"
  else
    LAST_CODEX_VERDICT="$verdict_json"
  fi

  verdict=$(jq -r '.verdict' "$verdict_json")
  echo "turn $turn ($SIDE): $verdict"
  if [ "$verdict" = "agree" ]; then
    OUTCOME="consensus"
    FINAL_VERDICT="$verdict_json"
    DECISION_VERDICT="$PREV_VERDICT"
    break
  fi
  if [ "$verdict" = "impasse" ]; then
    OUTCOME="impasse"
    FINAL_VERDICT="$verdict_json"
    break
  fi

  PREV_VERDICT="$verdict_json"
  previous_side="$SIDE"
  SIDE="$OTHER"
  OTHER="$previous_side"
  turn=$((turn + 1))
done

jq -n --arg claude "$CLAUDE_SESSION" --arg codex "$CODEX_THREAD" \
  '{claude_session: $claude, codex_thread: $codex}' > "$RUN_DIR/sessions.json"

participants="claude (${CLAUDE_MODEL:-default}) vs codex (${CODEX_MODEL:-config default}), $((turn > MAX_TURNS ? MAX_TURNS : turn)) turns, first: $FIRST"

write_header() {
  {
    printf '# %s: %s\n\n' "$next" "$SLUG"
    printf -- '- Status: %s\n- Date: %s\n- Participants: %s\n- Method: structured CLI discussion (consensus skill)\n\n' "$1" "$DATE" "$participants"
    printf -- '- Brief: brief.md\n- Diagnostic deliberation: log.md and turns/\n\n'
  } > "$RUN_DIR/DECISION.md" || die "cannot write DECISION.md"
}

write_decision_table() {
  local verdict_file=$1
  local hindsight="not required"
  hindsight_required "$verdict_file" && hindsight="required before remediation"
  printf '## Decision\n\n'
  printf '| Field | Result |\n|---|---|\n'
  jq -r --arg hindsight "$hindsight" '
    def cell: gsub("\\|"; "\\\\|") | gsub("[\\r\\n]+"; " ");
    "| Decision | " + (.summary | cell) + " |\n" +
    "| Next action | `" + .next_action + "` |\n" +
    "| Hindsight | " + $hindsight + " |"' "$verdict_file"
  printf '\n\n'
}

case "$OUTCOME" in
  consensus)
    write_header "Accepted (consensus)"
    {
      write_decision_table "$DECISION_VERDICT"
      write_claims "$DECISION_VERDICT"
      write_list "Blockers" '.blockers' "$DECISION_VERDICT"
      write_list "Optional improvements" '.optional_improvements' "$DECISION_VERDICT"
      write_list "Invalidated assumptions" '.invalidated_assumptions' "$DECISION_VERDICT"
      printf '## Consequences\n\n'
      jq -rs '[.[].consequences[]] | unique |
              if length == 0 then "None."
              else map("- " + .) | join("\n") end' "$DECISION_VERDICT" "$FINAL_VERDICT"
      printf '\n\n## Deliberation\n\nTemporary diagnostic record only; see log.md and turns/.\n'
    } >> "$RUN_DIR/DECISION.md" || die "cannot write DECISION.md"
    [ -s "$RUN_DIR/DECISION.md" ] || die "DECISION.md was not written"
    echo "consensus reached: $RUN_DIR/DECISION.md"
    exit 0
    ;;

  impasse|cap)
    if [ "$OUTCOME" = "impasse" ]; then
      status="Impasse"
    else
      status="No consensus (turn limit reached)"
    fi
    write_header "$status; decision required"
    {
      printf '## Decision\n\n'
      printf '| Field | Result |\n|---|---|\n'
      printf '| Decision | No agreement |\n| Next action | undecided |\n| Hindsight | not automatically triggered |\n\n'
      if [ -n "$FINAL_VERDICT" ] && [ "$OUTCOME" = "impasse" ]; then
        printf '## Unresolved points\n\n'
        jq -r '.cruxes | map("- " + .) | join("\n")' "$FINAL_VERDICT"
        printf '\n\n'
      fi
      printf '## Final position snapshots\n\n'
      printf '| Participant | Recommendation | Next action | Critical claims | Blockers | Objections |\n'
      printf '|---|---|---|---|---|---|\n'
      write_snapshot_row "Claude" "$LAST_CLAUDE_VERDICT"
      write_snapshot_row "Codex" "$LAST_CODEX_VERDICT"
      printf '\n## Deliberation\n\nTemporary diagnostic record only; see log.md and turns/.\n'
    } >> "$RUN_DIR/DECISION.md" || die "cannot write DECISION.md"

    if [ "$JUDGE" -ne 1 ]; then
      echo "$status; user decision required ($RUN_DIR/DECISION.md)"
      exit 2
    fi

    judge_prompt="$RUN_DIR/cli-logs/judge.prompt.md"
    judge_reply="$RUN_DIR/cli-logs/judge.reply.md"
    judge_json="$RUN_DIR/cli-logs/judge.json"
    {
      printf 'Decide an unresolved discussion between two anonymous participants.\n\n'
      printf 'Classify critical claims by evidence status, separate blockers from optional improvements, and choose a next action. If you accept that a critical assumption was invalidated, use reassess_approach. End with this block and nothing after it:\n\n'
      cat <<'JUDGE_SCHEMA'
<verdict>
{
  "ruling":"A | B | synthesis",
  "summary":"concise decision",
  "next_action":"proceed | targeted_revision | reassess_approach",
  "critical_claims":[{"claim":"...","status":"verified | assumption | unknown","basis":"...","if_false":"..."}],
  "blockers":[],
  "optional_improvements":[],
  "invalidated_assumptions":[],
  "consequences":[],
  "rationale":"reason"
}
</verdict>

Use raw JSON without code fences.

---

# Brief

JUDGE_SCHEMA
      cat "$RUN_DIR/brief.md"
      if [ -n "$FINAL_VERDICT" ] && [ "$OUTCOME" = "impasse" ]; then
        printf '\n# Unresolved points\n\n'
        jq -r '.cruxes | map("- " + .) | join("\n")' "$FINAL_VERDICT"
      fi
      printf '\n\n# Position A\n\n'
      jq -c '.' "$LAST_CLAUDE_VERDICT"
      printf '\n\n# Position B\n\n'
      jq -c '.' "$LAST_CODEX_VERDICT"
    } > "$judge_prompt" || die "cannot write judge prompt"
    cp "$judge_prompt" "$judge_prompt.orig" || die "cannot copy judge prompt"

    judge_args=()
    [ -n "$JUDGE_MODEL" ] && judge_args=(--model "$JUDGE_MODEL")
    ok=0
    attempt=1
    while [ "$attempt" -le 2 ]; do
      claude -p --output-format json ${judge_args[@]+"${judge_args[@]}"} "${CLAUDE_TOOLS[@]}" \
        < "$judge_prompt" > "$judge_json" 2>>"$RUN_DIR/cli-logs/judge.stderr" || die "judge CLI failed"
      jq -r '.result // empty' "$judge_json" > "$judge_reply"
      if split_reply "$judge_reply" "$RUN_DIR/cli-logs/judge.body.md" "$RUN_DIR/turns/judge.verdict.json" \
         && jq -e '(.ruling == "A" or .ruling == "B" or .ruling == "synthesis")
                   and (.summary | type == "string" and length > 0)
                   and (.next_action == "proceed" or .next_action == "targeted_revision" or .next_action == "reassess_approach")
                   and (.critical_claims | type == "array" and all(.[];
                        type == "object"
                        and (.claim | type == "string" and length > 0)
                        and (.status == "verified" or .status == "assumption" or .status == "unknown")
                        and (.basis | type == "string" and length > 0)
                        and (.if_false | type == "string" and length > 0)))
                   and ([.blockers, .optional_improvements, .invalidated_assumptions, .consequences]
                        | all(type == "array" and all(.[]; type == "string" and length > 0)))
                   and ((.invalidated_assumptions | length) == 0 or .next_action == "reassess_approach")
                   and (.next_action != "proceed" or (.blockers | length) == 0)
                   and (.rationale | type == "string" and length > 0)' \
              "$RUN_DIR/turns/judge.verdict.json" >/dev/null 2>&1; then
        ok=1
        break
      fi
      {
        printf 'Your reply was invalid. Return the complete ruling with a valid verdict block.\n\n'
        cat "$judge_prompt.orig"
      } > "$judge_prompt"
      attempt=$((attempt + 1))
    done
    [ "$ok" -eq 1 ] || die "judge produced an invalid ruling twice"

    ruling=$(jq -r '.ruling' "$RUN_DIR/turns/judge.verdict.json")
    write_header "Accepted (judged after $status; ruling: $ruling)"
    {
      write_decision_table "$RUN_DIR/turns/judge.verdict.json"
      write_claims "$RUN_DIR/turns/judge.verdict.json"
      write_list "Blockers" '.blockers' "$RUN_DIR/turns/judge.verdict.json"
      write_list "Optional improvements" '.optional_improvements' "$RUN_DIR/turns/judge.verdict.json"
      write_list "Invalidated assumptions" '.invalidated_assumptions' "$RUN_DIR/turns/judge.verdict.json"
      printf '\n## Rationale\n\n'
      jq -r '.rationale' "$RUN_DIR/turns/judge.verdict.json"
      printf '\n\n## Consequences\n\n'
      jq -r '.consequences | if length == 0 then "None." else map("- " + .) | join("\n") end' \
        "$RUN_DIR/turns/judge.verdict.json"
      printf '\n\n## Dissent\n\nTemporary diagnostic record only; both final positions remain in turns/ and log.md.\n'
    } >> "$RUN_DIR/DECISION.md" || die "cannot write DECISION.md"
    [ -s "$RUN_DIR/DECISION.md" ] || die "DECISION.md was not written"
    echo "decision written: $RUN_DIR/DECISION.md"
    exit 0
    ;;
esac
