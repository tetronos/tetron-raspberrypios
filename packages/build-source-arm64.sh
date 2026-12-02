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
faces=
if [ "$name" = vtium ]; then
	# VTium's Cullet Mono font: FontForge under arm64 writes different bytes than vtium pins,
	# and a font file is the same on every architecture, so take the faces from the amd64
	# package (tetron-os's build cache, else the tetronos apt repository). The build checks
	# them against vtium's pins.
	amd=$tos/packaging/cache/source/${name}_${ver}_amd64.deb
	if [ ! -f "$amd" ]; then
		amd=$tmp/amd64.deb
		file=$(curl -fsS https://tetronos.github.io/apt/dists/stable/main/binary-amd64/Packages |
			awk -v v="$ver" '/^Package: vtium$/{f=1} f&&/^Version:/{ok=($2==v)} f&&ok&&/^Filename:/{print $2; exit} /^$/{f=0}')
		[ -n "$file" ] || { echo "no amd64 vtium $ver to take the font faces from" >&2; exit 1; }
		curl -fsSL -o "$amd" "https://tetronos.github.io/apt/$file"
	fi
	mkdir -p "$tmp/x" "$tmp/faces"
	dpkg-deb -x "$amd" "$tmp/x"
	cp "$tmp/x/usr/share/vtium/fonts/CulletMono-Regular.ttf" "$tmp/x/usr/share/vtium/fonts/CulletMono-Bold.ttf" "$tmp/faces/"
	faces=$tmp/faces
fi
echo "building $deb in an arm64 debian:trixie container (QEMU emulation)"
docker run --rm --platform linux/arm64 -v "$(dirname "$script"):/src:ro" -v "$tmp:/out" \
	${faces:+-v "$faces:/faces:ro"} -e "VERSION=$ver" debian:trixie sh /src/build-in-container.sh
[ -f "$tmp/$deb" ] || { echo "the build made no $deb:" >&2; ls -l "$tmp" >&2; exit 1; }
[ "$(dpkg-deb -f "$tmp/$deb" Architecture)" = arm64 ] || { echo "$deb is not arm64" >&2; exit 1; }
mv "$tmp/$deb" "$out/"
echo "-> $out/$deb"
