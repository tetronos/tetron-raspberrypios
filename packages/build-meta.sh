#!/bin/sh
# Build tetronos-rpi-server (architecture all) from packages/tetronos-rpi-server/ into cache/debs/.
# Every file root-owned (dpkg-deb --root-owner-group). Usage: packages/build-meta.sh [VERSION]
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
ver=${1:-0.15.0-5}
src=$root/packages/tetronos-rpi-server
out=$root/cache/debs
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
mkdir -p "$out" "$stage/DEBIAN"
cp -a "$src/files/." "$stage/"
chmod -R u=rwX,go=rX "$stage"
sed "s/@VERSION@/$ver/" "$src/control.in" > "$stage/DEBIAN/control"
echo "Installed-Size: $(du -sk --exclude=DEBIAN "$stage" | cut -f1)" >> "$stage/DEBIAN/control"
install -m 755 "$src/postinst" "$stage/DEBIAN/postinst"
find "$stage/etc" -type f | sed "s|^$stage||" > "$stage/DEBIAN/conffiles"
deb=$out/tetronos-rpi-server_${ver}_all.deb
dpkg-deb --root-owner-group -Zxz --build "$stage" "$deb" >/dev/null
echo "-> $deb"
