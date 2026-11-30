#!/bin/sh
set -eu

repo_root="$(git rev-parse --show-toplevel 2>/dev/null || pwd)"
cd "$repo_root"

zero_sha="0000000000000000000000000000000000000000"

usage() {
  cat >&2 <<'EOF'
Usage:
  scripts/check-register-status.sh [--check [<rev>]]
  scripts/check-register-status.sh --pre-push <local-sha> <remote-sha>

Checks that the hand-kept registers agree with the frontmatter of the documents
they index (docs/agent-policy/documentation.md):

  docs/adr/README.md        every record appears once, with its status;
  docs/followups/README.md  every follow-up appears once, with its status, under
                            "Open Follow-ups" when open and under "Completed
                            Follow-ups" otherwise.

--check (default) reads the working copy or <rev> and exits 1 on drift.
EOF
}

# Reads from the working copy when rev is empty, otherwise from that revision.
rev=""

list_docs() {
  dir="$1"
  if [ -z "$rev" ]; then
    for f in "$dir"/[0-9][0-9][0-9]_*.md; do
      [ -f "$f" ] && printf '%s\n' "$f"
    done
  else
    git ls-tree --name-only "$rev" "$dir/" |
      grep -E "^$dir/[0-9]{3}_[^/]*\.md$" || true
  fi
}

doc_exists() {
  if [ -z "$rev" ]; then
    [ -f "$1" ]
  else
    git cat-file -e "$rev:$1" 2>/dev/null
  fi
}

doc_text() {
  if [ -z "$rev" ]; then
    cat "$1"
  else
    git show "$rev:$1"
  fi
}

frontmatter_status() {
  doc_text "$1" | awk '
    NR == 1 && /^---[[:space:]]*$/ { inside = 1; next }
    inside && /^---[[:space:]]*$/ { exit }
    inside && index($0, "status:") == 1 {
      value = substr($0, 8)
      gsub(/^[[:space:]]+|[[:space:]]+$/, "", value)
      gsub(/^"|"$/, "", value)
      print value
      exit
    }'
}

# Prints "<section> <linked file> <status>" for every register table row whose
# first cell links a numbered document, where <section> is the nearest "## "
# heading with spaces replaced by underscores.
register_rows() {
  doc_text "$1" | awk '
    /^## / { section = substr($0, 4); gsub(/[[:space:]]+/, "_", section); next }
    /^\| *\[[0-9][0-9][0-9]\]\([^)]*\) *\|/ {
      line = $0
      sub(/^\| *\[[0-9][0-9][0-9]\]\(/, "", line)
      target = line
      sub(/\).*/, "", target)
      sub(/#.*/, "", target)
      sub(/^[^|]*\| */, "", line)
      status = line
      sub(/ *\|.*/, "", status)
      print section, target, status
    }'
}

drift_found=0
drift_lines=""

add_drift() {
  drift_found=1
  drift_lines="${drift_lines}  $1: $2
"
}

# check_register <dir> <kind> <open section> <closed section>
# Section names are empty when the register has no open/closed split.
check_register() {
  dir="$1"
  kind="$2"
  open_section="$3"
  closed_section="$4"
  register="$dir/README.md"

  if ! doc_exists "$register"; then
    add_drift "$register" "register is missing"
    return
  fi
  rows="$(register_rows "$register")"

  # Every row must name a document that exists.
  for target in $(printf '%s\n' "$rows" | awk '{ print $2 }' | sort -u); do
    if ! doc_exists "$dir/$target"; then
      add_drift "$register" "row links $target, which does not exist"
    fi
  done

  for doc in $(list_docs "$dir"); do
    name="$(basename "$doc")"
    status="$(frontmatter_status "$doc")"
    matches="$(printf '%s\n' "$rows" | awk -v t="$name" '$2 == t')"
    count="$(printf '%s' "$matches" | grep -c . || true)"

    if [ "$count" -eq 0 ]; then
      add_drift "$register" "$kind $name ($status) has no row"
      continue
    fi
    if [ "$count" -gt 1 ]; then
      add_drift "$register" "$kind $name has $count rows"
      continue
    fi

    row_section="$(printf '%s\n' "$matches" | awk '{ print $1 }')"
    row_status="$(printf '%s\n' "$matches" | awk '{ print $3 }')"
    if [ "$row_status" != "$status" ]; then
      add_drift "$register" "$kind $name is '$status' but its row says '$row_status'"
    fi
    if [ -n "$open_section" ]; then
      if [ "$status" = "open" ]; then
        expected="$open_section"
      else
        expected="$closed_section"
      fi
      if [ "$row_section" != "$expected" ]; then
        add_drift "$register" "$kind $name is '$status' but is listed under '$(printf '%s' "$row_section" | tr '_' ' ')'"
      fi
    fi
  done
}

scan() {
  check_register docs/adr "ADR" "" ""
  check_register docs/followups "follow-up" "Open_Follow-ups" "Completed_Follow-ups"
}

check_failed() {
  cat >&2 <<EOF
Register status check failed${rev:+ at $rev}.

A register row must carry the status in the frontmatter of the document it
links; update both in the same commit (docs/agent-policy/documentation.md).

Register drift:
$drift_lines
EOF
  exit 1
}

case "${1:---check}" in
  --check)
    if [ "$#" -gt 2 ]; then
      usage
      exit 2
    fi
    rev="${2:-}"
    scan
    [ "$drift_found" -eq 0 ] || check_failed
    echo "Register drift: none"
    ;;
  --pre-push)
    if [ "$#" -ne 3 ]; then
      usage
      exit 2
    fi
    if [ "$2" = "$zero_sha" ]; then
      exit 0
    fi
    rev="$2"
    scan
    [ "$drift_found" -eq 0 ] || check_failed
    ;;
  *)
    usage
    exit 2
    ;;
esac
