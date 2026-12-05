#!/bin/sh
set -eu

repo_root="$(git rev-parse --show-toplevel 2>/dev/null || pwd)"
cd "$repo_root"

usage() {
  cat >&2 <<'EOF'
Usage:
  scripts/docs-active.sh

Prints the documentation that is still open, read from the working copy's
frontmatter, so no second register has to be kept by hand:

  proposed ADRs          docs/adr       status: proposed
  unfinished plans       docs/plans     scripts/check-plan-status.sh --list
  open follow-ups        docs/followups status: open
  open ideas             docs/ideas     status: source_intake, draft, or proposed

An idea's summary and conflicts lines are printed when its frontmatter has
them. Numbered documents in those directories that carry no frontmatter status
are listed separately instead of being skipped. This is an overview for people
and agents; nothing gates on it (docs/agent-policy/tooling.md).
EOF
}

if [ "$#" -ne 0 ]; then
  usage
  exit 2
fi

frontmatter_field() {
  awk -v key="$2" '
    NR == 1 && /^---[[:space:]]*$/ { inside = 1; next }
    inside && /^---[[:space:]]*$/ { exit }
    inside && index($0, key ":") == 1 {
      value = substr($0, length(key) + 2)
      gsub(/^[[:space:]]+|[[:space:]]+$/, "", value)
      gsub(/^"|"$/, "", value)
      print value
      exit
    }' "$1"
}

missing_lines=""

# list_with_status <dir> <heading> <status>...
list_with_status() {
  dir="$1"
  heading="$2"
  shift 2
  lines=""
  for f in "$dir"/[0-9][0-9][0-9]_*.md; do
    [ -f "$f" ] || continue
    status="$(frontmatter_field "$f" status)"
    if [ -z "$status" ]; then
      missing_lines="${missing_lines}  $f
"
      continue
    fi
    for wanted in "$@"; do
      if [ "$status" = "$wanted" ]; then
        number="$(basename "$f" | cut -c1-3)"
        title="$(frontmatter_field "$f" title)"
        lines="${lines}  $number  $status  ${title:-$(basename "$f")}
       $f
"
        summary="$(frontmatter_field "$f" summary)"
        if [ -n "$summary" ]; then
          lines="${lines}       summary:   $summary
"
        fi
        conflicts="$(frontmatter_field "$f" conflicts)"
        if [ -n "$conflicts" ]; then
          lines="${lines}       conflicts: $conflicts
"
        fi
        break
      fi
    done
  done
  if [ -n "$lines" ]; then
    printf '%s:\n%s' "$heading" "$lines"
  else
    printf '%s: none\n' "$heading"
  fi
}

list_with_status docs/adr "Proposed ADRs" proposed
./scripts/check-plan-status.sh --list
list_with_status docs/followups "Open follow-ups" open
list_with_status docs/ideas "Open ideas" source_intake draft proposed

# Plans are read by check-plan-status.sh; only report their missing status here.
for f in docs/plans/[0-9][0-9][0-9]_*.md; do
  [ -f "$f" ] || continue
  if [ -z "$(frontmatter_field "$f" status)" ]; then
    missing_lines="${missing_lines}  $f
"
  fi
done

if [ -n "$missing_lines" ]; then
  printf 'Numbered documents without a frontmatter status:\n%s' "$missing_lines"
else
  echo "Numbered documents without a frontmatter status: none"
fi
