#!/bin/sh
set -eu

# Report the Kotlin compiler pin. Only --latest queries GitHub Releases.
case "$#:${1:-}" in
    0:|1:--latest) ;;
    *) echo "usage: $0 [--latest]" >&2; exit 1 ;;
esac

repo_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)
kotlin_src="$repo_root/src/frontends/kotlin.zig"

pinned=$(sed -n 's/^pub const pinned_kotlin_version = "\([^"]*\)";$/\1/p' "$kotlin_src")
if [ -z "$pinned" ]; then
    echo "error: could not read pinned_kotlin_version from $kotlin_src" >&2
    exit 1
fi
echo "Pinned Kotlin compiler: $pinned"

if command -v kotlinc >/dev/null 2>&1; then
    local_ver=$(kotlinc -version 2>&1 | sed -n 's/^info: kotlinc-jvm \([^ ]*\).*/\1/p' | head -n 1)
    if [ -n "$local_ver" ]; then
        echo "Local Kotlin compiler on PATH: $local_ver"
    fi
fi

if [ "${1:-}" = "--latest" ]; then
    if ! command -v curl >/dev/null 2>&1; then
        echo "error: curl is required for --latest" >&2
        exit 1
    fi
    if ! release=$(curl -fsSL --max-time 20 https://api.github.com/repos/JetBrains/kotlin/releases/latest); then
        echo "error: could not fetch the latest Kotlin release from GitHub" >&2
        exit 1
    fi
    latest_tag=$(printf '%s\n' "$release" | sed -n 's/.*"tag_name"[[:space:]]*:[[:space:]]*"\(v[0-9][0-9]*\.[0-9][0-9]*\.[0-9][0-9]*\)".*/\1/p' | head -n 1)
    if [ -z "$latest_tag" ]; then
        echo "error: could not parse a stable Kotlin release tag from GitHub" >&2
        exit 1
    fi
    latest_ver=${latest_tag#v}
    echo "Latest upstream Kotlin release: $latest_ver (https://github.com/JetBrains/kotlin/releases/tag/$latest_tag)"
    if [ "$pinned" != "$latest_ver" ]; then
        echo "Notice: pinned Kotlin compiler ($pinned) differs from latest upstream release ($latest_ver)." >&2
        exit 2
    fi
    echo "Pinned Kotlin compiler matches latest upstream release ($latest_ver)."
fi
