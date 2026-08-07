#!/usr/bin/env bash

set -euo pipefail

usage() {
  cat <<'USAGE'
Usage: run.sh --agent '<command prefix>' [--fixture NAME] [--keep]

Options:
  --agent COMMAND  Agent CLI command prefix
  --fixture NAME   Run one fixture
  --keep           Preserve the temporary workspace
  -h, --help       Show this help
USAGE
}

AGENT=""
ONLY=""
KEEP=0
while [ $# -gt 0 ]; do
  case "$1" in
    --agent)
      AGENT="$2"
      shift 2
      ;;
    --fixture)
      ONLY="$2"
      shift 2
      ;;
    --keep)
      KEEP=1
      shift
      ;;
    -h | --help)
      usage
      exit 0
      ;;
    *)
      echo "unknown option: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

if [ -z "$AGENT" ]; then
  usage >&2
  exit 2
fi

FIRST_WORD="${AGENT%% *}"
if ! command -v "$FIRST_WORD" >/dev/null 2>&1; then
  echo "agent command not found: $FIRST_WORD" >&2
  exit 2
fi

SKILL_DIR="$(cd "$(dirname "$0")/.." && pwd)"

FIXTURES="batch.py retry.ts lru.rs"
if [ -n "$ONLY" ]; then
  if [ ! -f "$SKILL_DIR/evals/files/$ONLY" ]; then
    echo "unknown fixture: $ONLY" >&2
    exit 2
  fi
  FIXTURES="$ONLY"
fi

WORK="$(mktemp -d)"
FAILED=0

for f in $FIXTURES; do
  dir="$WORK/$f.workspace"
  mkdir -p "$dir/src"
  cp "$SKILL_DIR/SKILL.md" "$dir/SKILL.md"
  cp "$SKILL_DIR/evals/files/$f" "$dir/src/$f"

  # shellcheck disable=SC2034
  PROMPT="Read SKILL.md in this directory and follow it to remove low-value comments from src/$f. Edit that file in place. Do not modify any other file. Reply DONE when finished."

  echo "== $f =="
  if ! (cd "$dir" && eval "$AGENT \"\$PROMPT\""); then
    echo "  agent exited nonzero for $f" >&2
    FAILED=1
  fi

  if bash "$SKILL_DIR/evals/score.sh" \
    "$SKILL_DIR/evals/files/$f" "$dir/src/$f" \
    "$SKILL_DIR/evals/expected/$f.txt"; then
    echo "PASS $f"
  else
    echo "FAIL $f"
    FAILED=1
  fi
done

if [ "$FAILED" -eq 0 ] && [ "$KEEP" -eq 0 ]; then
  rm -rf "$WORK"
else
  echo "workspace kept at $WORK"
fi
exit "$FAILED"
