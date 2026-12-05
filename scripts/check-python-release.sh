#!/bin/sh
set -eu

# Report the CPython pin. Only --latest queries python.org.
case "$#:${1:-}" in
    0:|1:--latest) ;;
    *) echo "usage: $0 [--latest]" >&2; exit 1 ;;
esac

repo_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)
python_src="$repo_root/src/frontends/python.zig"

pinned=$(sed -n 's/^pub const pinned_python_version = "\([^"]*\)";$/\1/p' "$python_src")
if [ -z "$pinned" ]; then
    echo "error: could not read pinned_python_version from $python_src" >&2
    exit 1
fi
echo "Pinned CPython: $pinned"

# `python3` is often another minor version, so the pinned one is shown as well.
for name in python3 "python${pinned%.*}"; do
    if command -v "$name" >/dev/null 2>&1; then
        local_ver=$("$name" -V 2>&1 | sed -n 's/^Python \([^ ]*\).*/\1/p' | head -n 1)
        if [ -n "$local_ver" ]; then
            echo "Local $name on PATH: $local_ver"
        fi
    fi
done

if [ "${1:-}" = "--latest" ]; then
    if ! command -v curl >/dev/null 2>&1; then
        echo "error: curl is required for --latest" >&2
        exit 1
    fi
    if ! releases=$(curl -fsSL --max-time 20 'https://www.python.org/api/v2/downloads/release/?is_published=true&pre_release=false&version=3'); then
        echo "error: could not fetch the CPython releases from python.org" >&2
        exit 1
    fi
    # Maintenance releases of older versions can be newer by date, so the highest
    # version number counts.
    latest_ver=$(printf '%s\n' "$releases" | tr '{' '\n' | grep '"pre_release":[[:space:]]*false' \
        | sed -n 's/.*"name":[[:space:]]*"Python \(3\.[0-9][0-9]*\.[0-9][0-9]*\)".*/\1/p' \
        | sort -t. -k1,1n -k2,2n -k3,3n | tail -n 1)
    if [ -z "$latest_ver" ]; then
        echo "error: could not parse a stable CPython release from python.org" >&2
        exit 1
    fi
    echo "Latest upstream CPython release: $latest_ver (https://www.python.org/downloads/release/python-$(printf '%s' "$latest_ver" | tr -d .)/)"
    if [ "$pinned" != "$latest_ver" ]; then
        echo "Notice: pinned CPython ($pinned) differs from latest upstream release ($latest_ver)." >&2
        exit 2
    fi
    echo "Pinned CPython matches latest upstream release ($latest_ver)."
fi
