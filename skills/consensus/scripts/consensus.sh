#!/usr/bin/env bash

set -uo pipefail

SKILL_DIR=$(cd "$(dirname "$0")/.." && pwd)

usage() {
  cat <<'USAGE'
Usage: consensus.sh [options] <brief.md>

Options:
  --first claude|codex     Opening side (default: claude)
  --max-turns N            Total turn limit, minimum 2 (default: 10)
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
  if [ -z "$CLAUDE_SESSION" ]; then
    claude -p --output-format json ${model_args[@]+"${model_args[@]}"} "${CLAUDE_TOOLS[@]}" \
      < "$1" > "$json" 2>>"$RUN_DIR/cli-logs/claude.stderr" || return 1
  else
    claude -p --output-format json --resume "$CLAUDE_SESSION" ${model_args[@]+"${model_args[@]}"} "${CLAUDE_TOOLS[@]}" \
      < "$1" > "$json" 2>>"$RUN_DIR/cli-logs/claude.stderr" || return 1
  fi
  CLAUDE_SESSION=$(jq -r '.session_id // empty' "$json") || return 1
  [ -n "$CLAUDE_SESSION" ] || return 1
  jq -r '.result // empty' "$json" > "$2" || return 1
}

run_codex() {
  local events="$RUN_DIR/cli-logs/$3.codex.jsonl"
  local model_args=()
  [ -n "$CODEX_MODEL" ] && model_args=(-m "$CODEX_MODEL")
  if [ -z "$CODEX_THREAD" ]; then
    codex exec --skip-git-repo-check "${CODEX_SANDBOX[@]}" --json -o "$2" ${model_args[@]+"${model_args[@]}"} - \
      < "$1" > "$events" 2>>"$RUN_DIR/cli-logs/codex.stderr" || return 1
    CODEX_THREAD=$(jq -r 'select(.type == "thread.started") | .thread_id' "$events" | head -n1)
    [ -n "$CODEX_THREAD" ] || return 1
  else
    codex exec resume "$CODEX_THREAD" --skip-git-repo-check "${CODEX_SANDBOX[@]}" --json -o "$2" ${model_args[@]+"${model_args[@]}"} - \
      < "$1" > "$events" 2>>"$RUN_DIR/cli-logs/codex.stderr" || return 1
  fi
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
  local verdict
  jq -e 'type == "object"
         and (.verdict | type == "string")
         and (.summary | type == "string" and length > 0)
         and ([.objections, .concessions, .assumptions, .cruxes, .consequences]
              | all(type == "array" and all(.[]; type == "string" and length > 0)))' \
     "$1" >/dev/null 2>&1 \
    || { echo "verdict fields are missing, empty, or mistyped"; return 0; }

  verdict=$(jq -r '.verdict' "$1")
  case "$verdict" in
    propose)
      [ "$2" -eq 1 ] || echo '"propose" is only valid for the opening turn' ;;
    object)
      if [ "$2" -le 1 ]; then
        echo 'the opening turn must use verdict "propose"'
      elif [ "$(jq -r '.objections | length' "$1")" -eq 0 ]; then
        echo '"object" requires at least one objection'
      fi ;;
    agree)
      if [ "$2" -le 1 ]; then
        echo 'the opening turn must use verdict "propose"'
      elif [ "$(jq -r '.objections | length' "$1")" -ne 0 ]; then
        echo '"agree" requires an empty objections array'
      elif [ "$(jq -r '.consequences | length' "$1")" -eq 0 ]; then
        echo '"agree" requires at least one consequence'
      fi ;;
    impasse)
      if [ "$2" -le 1 ]; then
        echo 'the opening turn must use verdict "propose"'
      elif [ "$3" -lt 3 ]; then
        echo "\"impasse\" is not allowed before the side's third turn"
      elif [ "$(jq -r '.cruxes | length' "$1")" -eq 0 ]; then
        echo '"impasse" requires at least one crux'
      fi ;;
    *)
      echo 'missing or invalid verdict value' ;;
  esac
}

append_log() {
  {
    printf '\n## Turn %s: %s (%s)\n\n' "$1" "$2" "$(jq -r '.verdict' "$3")"
    jq -r '"**Summary:** " + .summary' "$3"
    jq -r 'def section(name; items):
             if (items | length) > 0 then
               "\n**" + name + ":**\n" + (items | map("- " + .) | join("\n"))
             else empty end;
           section("Objections"; .objections),
           section("Concessions"; .concessions),
           section("Assumptions"; .assumptions),
           section("Cruxes"; .cruxes)' "$3"
  } >> "$RUN_DIR/log.md"
}

write_assumptions() {
  printf '## Assumptions\n\n'
  jq -rs '[.[].assumptions[]] | unique |
          if length == 0 then "None stated."
          else map("- " + .) | join("\n") end' "$@"
  printf '\n\n'
}

printf '# Deliberation log: %s\n\nDate: %s | First: %s | Turn limit: %s\n' \
  "$SLUG" "$DATE" "$FIRST" "$MAX_TURNS" > "$RUN_DIR/log.md" || die "cannot write log.md"

SIDE="$FIRST"
[ "$FIRST" = "claude" ] && OTHER="codex" || OTHER="claude"
PREV_REPLY=""
PREV_POSITION=""
PREV_VERDICT=""
LAST_CLAUDE=""
LAST_CLAUDE_VERDICT=""
LAST_CODEX=""
LAST_CODEX_VERDICT=""
OUTCOME="cap"
FINAL_VERDICT=""
FINAL_POSITION=""
ACCEPTING_SIDE=""
turn=1

while [ "$turn" -le "$MAX_TURNS" ]; do
  tag=$(printf 'T%02d-%s' "$turn" "$SIDE")
  prompt="$RUN_DIR/cli-logs/$tag.prompt.md"
  reply="$RUN_DIR/cli-logs/$tag.reply.md"
  side_turn=$(((turn + 1) / 2))

  {
    if [ "$turn" -le 2 ]; then
      cat "$RUN_DIR/protocol.md"
      printf '\n---\n\n# Brief\n\n'
      cat "$RUN_DIR/brief.md"
      printf '\n---\n\n'
    fi
    if [ "$turn" -eq 1 ]; then
      printf 'Give a concrete opening position. Use verdict "propose".\n'
    else
      printf 'The other participant replied:\n\n---\n\n'
      cat "$PREV_REPLY"
      printf '\n---\n\nAddress each objection and end with a valid verdict block.\n'
    fi
  } > "$prompt"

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
    else
      error="reply did not end with a verdict JSON block"
    fi
    if [ -z "$error" ]; then
      ok=1
      break
    fi
    echo "turn $turn ($SIDE): invalid reply ($error); retrying" >&2
    printf 'Your last reply was invalid: %s. Send the full reply again, ending with a valid verdict block.\n' "$error" > "$prompt"
    attempt=$((attempt + 1))
  done
  [ "$ok" -eq 1 ] || die "$SIDE produced an invalid reply twice on turn $turn"

  grep -q '[^[:space:]]' "$body" 2>/dev/null || jq -r '.summary' "$verdict_json" > "$body"
  append_log "$turn" "$SIDE" "$verdict_json"
  if [ "$SIDE" = "claude" ]; then
    LAST_CLAUDE="$body"
    LAST_CLAUDE_VERDICT="$verdict_json"
  else
    LAST_CODEX="$body"
    LAST_CODEX_VERDICT="$verdict_json"
  fi

  verdict=$(jq -r '.verdict' "$verdict_json")
  echo "turn $turn ($SIDE): $verdict"
  if [ "$verdict" = "agree" ]; then
    OUTCOME="consensus"
    FINAL_VERDICT="$verdict_json"
    FINAL_POSITION="$PREV_POSITION"
    ACCEPTING_SIDE="$SIDE"
    break
  fi
  if [ "$verdict" = "impasse" ]; then
    OUTCOME="impasse"
    FINAL_VERDICT="$verdict_json"
    break
  fi

  PREV_REPLY="$reply"
  PREV_POSITION="$body"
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
    printf '## Context\n\n'
    cat "$RUN_DIR/brief.md"
    printf '\n'
  } > "$RUN_DIR/DECISION.md" || die "cannot write DECISION.md"
}

case "$OUTCOME" in
  consensus)
    write_header "Accepted (consensus)"
    {
      printf '## Decision\n\n'
      cat "$FINAL_POSITION"
      printf '\n'
      write_assumptions "$PREV_VERDICT" "$FINAL_VERDICT"
      printf '## Consequences stated by %s\n\n' "$ACCEPTING_SIDE"
      jq -r '.consequences | map("- " + .) | join("\n")' "$FINAL_VERDICT"
      printf '\n\n## Deliberation\n\nSee log.md and turns/ for the full record.\n'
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
      if [ -n "$FINAL_VERDICT" ] && [ "$OUTCOME" = "impasse" ]; then
        printf '## Unresolved points\n\n'
        jq -r '.cruxes | map("- " + .) | join("\n")' "$FINAL_VERDICT"
        printf '\n\n'
      fi
      printf '## Position A\n\n'
      [ -n "$LAST_CLAUDE" ] && cat "$LAST_CLAUDE"
      printf '\n## Position B\n\n'
      [ -n "$LAST_CODEX" ] && cat "$LAST_CODEX"
      printf '\n'
      write_assumptions "$LAST_CLAUDE_VERDICT" "$LAST_CODEX_VERDICT"
      printf '## Deliberation\n\nSee log.md and turns/ for the full record.\n'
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
      printf 'Explain the ruling, then end with this block and nothing after it:\n\n<verdict>\n{"ruling":"A | B | synthesis","decision_markdown":"full decision as Markdown","rationale":"reason"}\n</verdict>\n\nUse raw JSON without code fences.\n\n---\n\n# Brief\n\n'
      cat "$RUN_DIR/brief.md"
      if [ -n "$FINAL_VERDICT" ] && [ "$OUTCOME" = "impasse" ]; then
        printf '\n# Unresolved points\n\n'
        jq -r '.cruxes | map("- " + .) | join("\n")' "$FINAL_VERDICT"
      fi
      printf '\n\n# Position A\n\n'
      [ -n "$LAST_CLAUDE" ] && cat "$LAST_CLAUDE"
      printf '\n\n# Position B\n\n'
      [ -n "$LAST_CODEX" ] && cat "$LAST_CODEX"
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
                   and (.decision_markdown | type == "string" and length > 0)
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
      printf '## Decision\n\n'
      jq -r '.decision_markdown' "$RUN_DIR/turns/judge.verdict.json"
      printf '\n## Rationale\n\n'
      jq -r '.rationale' "$RUN_DIR/turns/judge.verdict.json"
      printf '\n'
      write_assumptions "$LAST_CLAUDE_VERDICT" "$LAST_CODEX_VERDICT"
      printf '## Dissent\n\nBoth final positions remain in turns/ and log.md.\n'
    } >> "$RUN_DIR/DECISION.md" || die "cannot write DECISION.md"
    [ -s "$RUN_DIR/DECISION.md" ] || die "DECISION.md was not written"
    echo "decision written: $RUN_DIR/DECISION.md"
    exit 0
    ;;
esac
