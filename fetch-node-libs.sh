#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CACHE_DIR="$ROOT_DIR/.cache"
HEADERS_ROOT="$CACHE_DIR/node/headers"
LIBS_DIR="$CACHE_DIR/node/libs"

DIST_URL="${NODE_DIST_URL:-https://nodejs.org/dist}"
DIST_URL="${DIST_URL%/}"

DEFAULT_NODE_VERSION="26.15.0"
NODE_VERSION="${NODE_VERSION:-$DEFAULT_NODE_VERSION}"
NODE_VERSION="${NODE_VERSION#v}"

WIN_X86_NODE_VERSION="${WIN_X86_NODE_VERSION:-22.24.0}"
WIN_X86_NODE_VERSION="v${WIN_X86_NODE_VERSION#v}"

FORCE="${FORCE:-0}"
MODE="all"

die() {
    echo "❌ $*" >&2
    exit 1
}

usage() {
    echo "Usage: $0 [all|headers|libs] [--force|-f]"
}

for arg in "$@"; do
    case "$arg" in
        --force|-f) FORCE=1 ;;
        --help|-h) usage; exit 0 ;;
        all|headers|libs) MODE="$arg" ;;
        *) usage >&2; die "unknown argument: $arg" ;;
    esac
done

if command -v curl >/dev/null 2>&1; then
    DL_TOOL="curl"
elif command -v wget >/dev/null 2>&1; then
    DL_TOOL="wget"
else
    die "need curl or wget"
fi

if command -v sha256sum >/dev/null 2>&1; then
    SHA_CMD=(sha256sum)
elif command -v shasum >/dev/null 2>&1; then
    SHA_CMD=(shasum -a 256)
else
    die "need sha256sum or shasum"
fi

command -v tar >/dev/null 2>&1 || die "need tar"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

download() {
    local url="$1" dest="$2"
    if [ "$DL_TOOL" = "curl" ]; then
        curl -fsSL --retry 3 --retry-delay 1 --connect-timeout 15 -o "$dest" "$url" || die "failed to download $url"
    else
        wget -q --tries=3 --timeout=15 -O "$dest" "$url" || die "failed to download $url"
    fi
    [ -s "$dest" ] || die "empty download: $url"
}

resolve_version() {
    case "$NODE_VERSION" in
        26|26.x)
            local sums="$TMP/latest.txt"
            download "$DIST_URL/latest-v26.x/SHASUMS256.txt" "$sums"
            NODE_VERSION="$(sed -n 's/.*node-v\(26\.[0-9]*\.[0-9]*\)-headers\.tar\.gz.*/\1/p' "$sums")"
            [ -n "$NODE_VERSION" ] || die "could not resolve the latest Node.js 26.x version"
            ;;
    esac
    [[ "$NODE_VERSION" =~ ^26\.[0-9]+\.[0-9]+$ ]] || die "NODE_VERSION must be 26, 26.x or 26.y.z, got: $NODE_VERSION"
}

fetch_verified() {
    local version="$1" file="$2" dest="$3"
    local sums="$TMP/SHASUMS256-$version.txt"
    [ -f "$sums" ] || download "$DIST_URL/$version/SHASUMS256.txt" "$sums"

    local expected actual
    expected="$(awk -v f="$file" '$2 == f { print $1 }' "$sums")"
    [ -n "$expected" ] || die "$file is not listed in SHASUMS256.txt for $version"

    download "$DIST_URL/$version/$file" "$dest"
    actual="$("${SHA_CMD[@]}" < "$dest" | awk '{ print $1 }')"
    [ "$actual" = "$expected" ] || die "checksum mismatch for $file ($version)"
}

is_cached() {
    local file="$1" stamp="$2" version="$3"
    [ "$FORCE" != "1" ] && [ -f "$file" ] && [ -f "$stamp" ] && [ "$(cat "$stamp")" = "$version" ]
}

fetch_headers() {
    local version="v$NODE_VERSION"
    local check="$HEADERS_ROOT/include/node/node_api.h"
    local stamp="$HEADERS_ROOT/.version"

    if is_cached "$check" "$stamp" "$version"; then
        echo "✅ headers $version already present"
        return
    fi

    echo "⬇️  headers $version"
    local tarball="$TMP/headers.tar.gz"
    fetch_verified "$version" "node-$version-headers.tar.gz" "$tarball"
    tar -xzf "$tarball" -C "$TMP"

    local src="$TMP/node-$version/include"
    [ -f "$src/node/node_api.h" ] || die "headers tarball has no include/node/node_api.h"

    rm -rf "$HEADERS_ROOT/include" "$stamp"
    mkdir -p "$HEADERS_ROOT"
    cp -R "$src" "$HEADERS_ROOT/include"
    echo "$version" > "$stamp"
}

fetch_lib() {
    local arch="$1" version="$2"
    local dest="$LIBS_DIR/$arch/node.lib"
    local stamp="$dest.version"

    if is_cached "$dest" "$stamp" "$version"; then
        echo "✅ $arch/node.lib $version already present"
        return
    fi

    echo "⬇️  $arch/node.lib $version"
    local part="$TMP/$arch-node.lib"
    fetch_verified "$version" "$arch/node.lib" "$part"

    mkdir -p "$LIBS_DIR/$arch"
    rm -f "$stamp"
    mv -f "$part" "$dest"
    echo "$version" > "$stamp"
}

fetch_libs() {
    fetch_lib win-x64 "v$NODE_VERSION"
    fetch_lib win-arm64 "v$NODE_VERSION"
    fetch_lib win-x86 "$WIN_X86_NODE_VERSION"
}

resolve_version
echo "Node.js v$NODE_VERSION -> $CACHE_DIR"

case "$MODE" in
    all) fetch_headers; fetch_libs ;;
    headers) fetch_headers ;;
    libs) fetch_libs ;;
esac

echo "🎉 Done. build-platforms.sh can now run."
