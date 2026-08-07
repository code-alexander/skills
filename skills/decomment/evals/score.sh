#!/usr/bin/env bash

set -euo pipefail

if [ $# -ne 3 ]; then
  echo "usage: score.sh <original> <cleaned> <expectations>" >&2
  exit 2
fi

ORIG="$1"
CLEANED="$2"
EXP="$3"

for path in "$ORIG" "$CLEANED" "$EXP"; do
  if [ ! -f "$path" ]; then
    echo "no such file: $path" >&2
    exit 2
  fi
done

comment_style() {
  case "$1" in
    *.py) echo "hash" ;;
    *.rs | *.ts) echo "slash" ;;
    *) return 1 ;;
  esac
}

ORIG_STYLE=$(comment_style "$ORIG") || {
  echo "unsupported fixture type: $ORIG" >&2
  exit 2
}
CLEANED_STYLE=$(comment_style "$CLEANED") || {
  echo "unsupported fixture type: $CLEANED" >&2
  exit 2
}
if [ "$ORIG_STYLE" != "$CLEANED_STYLE" ]; then
  echo "fixture types do not match" >&2
  exit 2
fi

strip_code() {
  if [ "$ORIG_STYLE" = "hash" ]; then
    sed -e 's/#.*$//' "$1"
  else
    sed -e 's|/\*.*\*/||g' -e 's|//.*$||' "$1"
  fi | sed -e 's/[[:space:]]*$//' -e '/^$/d'
}

failures=0
fail() {
  echo "  FAIL $1"
  failures=$((failures + 1))
}

if ! diff <(strip_code "$ORIG") <(strip_code "$CLEANED") >/dev/null; then
  fail "code-invariance: non-comment content changed"
  diff <(strip_code "$ORIG") <(strip_code "$CLEANED") | sed 's/^/    /' || true
fi

while IFS= read -r line; do
  case "$line" in
    '' | '#'*) continue ;;
  esac
  kind="${line%%|*}"
  text="${line#*|}"
  case "$kind" in
    REMOVE)
      if grep -Fiq -- "$text" "$CLEANED"; then
        fail "still present: $text"
      fi
      ;;
    KEEP)
      if ! grep -Fiq -- "$text" "$CLEANED"; then
        fail "deleted or rewritten: $text"
      fi
      ;;
    *)
      echo "bad expectation line: $line" >&2
      exit 2
      ;;
  esac
done <"$EXP"

if [ "$failures" -gt 0 ]; then
  echo "  $failures failure(s)"
  exit 1
fi
exit 0
