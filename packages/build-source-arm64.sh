#!/bin/sh
# Build one of TetronOS's source packages (VTium, kmscon) for arm64.
#
# The build scripts live in tetron-os (packaging/<name>/build-in-container.sh) and run in a
# debian:trixie container; here the container is arm64, run by QEMU user emulation (binfmt,
# package qemu-user-static), so the deb is a native arm64 build. Slow: VTium (Rust) takes an
# hour or more under emulation. The result is cached in cache/debs/ by name and version.
#
# Usage: packages/build-source-arm64.sh NAME
# Env: TETRON_OS (default ../tetron-os), the checkout that holds the build scripts and the
# manifest (packaging/manifest.toml gives version and revision).
set -eu
name=${1:?usage: build-source-arm64.sh NAME}
root=$(cd "$(dirname "$0")/.." && pwd)
tos=${TETRON_OS:-$root/../tetron-os}
manifest=$tos/packaging/manifest.toml
ver=$(python3 - "$manifest" "$name" <<'PY'
import sys, tomllib
m = tomllib.load(open(sys.argv[1], 'rb'))
p = next(p for p in m['package'] if p['name'] == sys.argv[2])
print(f"{p['version']}-{p['revision']}")
PY
)
deb=${name}_${ver}_arm64.deb
out=$root/cache/debs
mkdir -p "$out"
if [ -f "$out/$deb" ]; then echo "$deb (cached)"; exit 0; fi
script=$tos/packaging/$name/build-in-container.sh
[ -f "$script" ] || { echo "no build script: $script" >&2; exit 1; }
tmp=$(mktemp -d "$root/cache/build-$name.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
echo "building $deb in an arm64 debian:trixie container (QEMU emulation)"
docker run --rm --platform linux/arm64 -v "$(dirname "$script"):/src:ro" -v "$tmp:/out" \
	-e "VERSION=$ver" debian:trixie sh /src/build-in-container.sh
[ -f "$tmp/$deb" ] || { echo "the build made no $deb:" >&2; ls -l "$tmp" >&2; exit 1; }
[ "$(dpkg-deb -f "$tmp/$deb" Architecture)" = arm64 ] || { echo "$deb is not arm64" >&2; exit 1; }
mv "$tmp/$deb" "$out/"
echo "-> $out/$deb"
