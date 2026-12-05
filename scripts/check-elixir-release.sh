#!/bin/sh
set -eu

# Reports the Elixir version pinned by `src/frontends/elixir.zig` and, when
# invoked with `--latest`, queries GitHub Releases for the latest official
# Elixir release (`https://github.com/elixir-lang/elixir/releases`).
#
# Never wired into `zig build`, indexing, or git hooks: builds and indexing stay
# strictly local and network-free.

repo_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)
elixir_src="$repo_root/src/frontends/elixir.zig"

pinned=$(sed -n 's/^pub const pinned_elixir_version = "\([^"]*\)";$/\1/p' "$elixir_src")
if [ -z "$pinned" ]; then
    echo "error: could not read pinned_elixir_version from $elixir_src" >&2
    exit 1
fi

echo "Pinned Elixir target: $pinned"

if command -v elixir >/dev/null 2>&1; then
    local_ver=$(elixir --version 2>/dev/null | sed -n 's/^Elixir \([^ ]*\).*/\1/p' | head -n 1)
    if [ -n "$local_ver" ]; then
        echo "Local Elixir on PATH: $local_ver"
    fi
fi

if [ "${1:-}" = "--latest" ]; then
    if ! command -v curl >/dev/null 2>&1; then
        echo "error: curl is required for --latest" >&2
        exit 1
    fi
    latest_tag=$(curl -fsSL https://api.github.com/repos/elixir-lang/elixir/releases/latest \
        | sed -n 's/.*"tag_name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' \
        | head -n 1)
    if [ -z "$latest_tag" ]; then
        echo "error: could not parse latest Elixir release tag from GitHub" >&2
        exit 1
    fi
    latest_ver=${latest_tag#v}
    echo "Latest upstream Elixir release: $latest_ver (https://github.com/elixir-lang/elixir/releases/tag/$latest_tag)"
    if [ "$pinned" != "$latest_ver" ]; then
        echo "Notice: pinned Elixir target ($pinned) differs from latest upstream release ($latest_ver)." >&2
        exit 2
    fi
    echo "Pinned Elixir target matches latest upstream release ($latest_ver)."
fi
