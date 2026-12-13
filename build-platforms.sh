#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$SCRIPT_DIR"
LIBS="$ROOT_DIR/.cache/node/libs"

FILTER="all"
FORCE=false

for arg in "$@"; do
    case "$arg" in
        --force|-f)
            FORCE=true
            ;;
        --clean)
            echo "🧹 Removing built platform binaries..."
            rm -f "$ROOT_DIR"/packages/neostaged-*/neostaged-*.node
            exit 0
            ;;
        all|linux|darwin|windows|neostaged-*)
            FILTER="$arg"
            ;;
        *)
            echo "❌ Unknown argument: $arg"
            echo "   Usage: $0 [all|linux|darwin|windows|<triple>] [--force|-f] [--clean]"
            exit 1
            ;;
    esac
done

MATRIX="
neostaged-linux-x64-gnu|x86_64-linux-gnu|
neostaged-linux-x64-musl|x86_64-linux-musl|
neostaged-linux-arm64-gnu|aarch64-linux-gnu|
neostaged-linux-arm64-musl|aarch64-linux-musl|
neostaged-linux-arm-gnueabihf|arm-linux-gnueabihf|
neostaged-linux-ppc64-gnu|powerpc64le-linux-gnu|
neostaged-linux-s390x-gnu|s390x-linux-gnu|
neostaged-darwin-x64|x86_64-macos|
neostaged-darwin-arm64|aarch64-macos|
neostaged-win32-x64-msvc|x86_64-windows-gnu|$LIBS/win-x64
neostaged-win32-arm64-msvc|aarch64-windows-gnu|$LIBS/win-arm64
neostaged-win32-ia32-msvc|x86-windows-gnu|$LIBS/win-x86
"

match_filter() {
    case "$FILTER" in
        all) return 0 ;;
        linux) [[ "$1" == neostaged-linux-* ]] && return 0 || return 1 ;;
        darwin) [[ "$1" == neostaged-darwin-* ]] && return 0 || return 1 ;;
        windows) [[ "$1" == neostaged-win32-* ]] && return 0 || return 1 ;;
        *) [[ "$1" == "$FILTER" ]] && return 0 || return 1 ;;
    esac
}

built=0
skipped=0
failed=0

while IFS='|' read -r triple ztarget libdir; do
    [ -z "$triple" ] && continue
    match_filter "$triple" || continue

    pkgdir="$ROOT_DIR/packages/$triple"
    out="$pkgdir/$triple.node"
    if [ "$FORCE" = false ] && [ -s "$out" ]; then
        echo "⚡ $triple already built. Use --force to rebuild."
        skipped=$((skipped + 1))
        continue
    fi

    if [ -n "$libdir" ] && [ ! -f "$libdir/node.lib" ]; then
        echo "❌ $triple needs $libdir/node.lib — run ./fetch-node-libs.sh first."
        failed=$((failed + 1))
        continue
    fi

    echo "🔨 $triple ($ztarget)..."
    args=(--release=small "-Dtarget=$ztarget" "-Dtarget_name=${triple#neostaged-}" --prefix "$pkgdir")
    if [ -n "$libdir" ]; then
        args+=("-Dnode_lib=$libdir/node.lib")
    fi
    if (cd "$ROOT_DIR" && zig build "${args[@]}" </dev/null); then
        if [ -s "$out" ]; then
            echo "✅ $triple -> $out"
            built=$((built + 1))
        else
            echo "❌ $triple: output missing after build."
            failed=$((failed + 1))
        fi
    else
        echo "❌ $triple: zig build failed."
        failed=$((failed + 1))
    fi
done <<< "$MATRIX"

echo ""
echo "🎉 Platforms done: $built built, $skipped skipped, $failed failed."
[ "$failed" -gt 0 ] && exit 1
exit 0
