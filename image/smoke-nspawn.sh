#!/bin/sh
# Smoke test of a built image without a Raspberry Pi: boots its root file system with systemd in a
# container (systemd-nspawn; the arm64 programs run through QEMU user emulation) and checks the
# TetronOS parts that do not need Pi hardware: the system comes up, tetron answers, firstboot made
# tetron the operator, ssh listens, the user must change the password. VTium needs a DRM display
# and is not checked here. Works on a copy; the image is not changed.
#
# Usage: sudo image/smoke-nspawn.sh out/tetronos-rpi-server-YYYYMMDD-arm64.img[.xz]
set -eu
[ "$(id -u)" = 0 ] || { echo "run as root: sudo $0 IMAGE" >&2; exit 1; }
src=${1:?usage: smoke-nspawn.sh IMAGE}
root=$(cd "$(dirname "$0")/.." && pwd)
work=$root/work/smoke
machine=tetronos-rpi-smoke
mkdir -p "$work"
img=$work/test.img
case $src in
*.xz) xz -dc "$src" > "$img" ;;
*) cp --reflink=auto "$src" "$img" ;;
esac

loop=
cleanup() {
	set +e
	machinectl terminate "$machine" >/dev/null 2>&1
	sleep 2
	mountpoint -q "$work/root/boot/firmware" && umount "$work/root/boot/firmware"
	mountpoint -q "$work/root" && umount "$work/root"
	[ -n "$loop" ] && losetup -d "$loop"
	rm -f "$img"
}
trap cleanup EXIT INT TERM
loop=$(losetup -fP --show "$img")
mkdir -p "$work/root"
mount "${loop}p2" "$work/root"
mount "${loop}p1" "$work/root/boot/firmware"

systemd-nspawn -q -D "$work/root" -M "$machine" -b --console=passive >/dev/null 2>&1 &
fail=0
check() { # NAME COMMAND...: run COMMAND in the container
	what=$1; shift
	if r=$(systemd-run -q -M "$machine" --wait --pipe -- "$@" 2>&1); then
		printf 'ok    %s\n' "$what"
	else
		printf 'FAIL  %s: %s\n' "$what" "$(echo "$r" | tail -3 | tr '\n' ' ')"; fail=1
	fi
}
i=0
until systemctl -M "$machine" is-system-running >/dev/null 2>&1 || [ "$(systemctl -M "$machine" is-system-running 2>/dev/null)" = degraded ]; do
	i=$((i + 1)); [ "$i" -lt 300 ] || { echo "FAIL  system did not finish starting in 300 s"; fail=1; break; }
	sleep 1
done
echo "system: $(systemctl -M "$machine" is-system-running 2>/dev/null)"
systemctl -M "$machine" --failed --no-legend --plain 2>/dev/null | sed 's/^/failed unit: /'
check "tetron daemon active" systemctl is-active tetron.service
check "tetron answers" tetron status
i=0
until systemd-run -q -M "$machine" --wait --pipe -- test -f /var/lib/tetronos/firstboot.done 2>/dev/null || [ $i -ge 120 ]; do i=$((i + 1)); sleep 1; done
check "firstboot ran" test -f /var/lib/tetronos/firstboot.done
check "firstboot set the operator" sh -c 'journalctl -u tetronos-firstboot -o cat | grep -q "operator: tetron"'
check "ssh active" systemctl is-active ssh.service
check "user tetron, uid 1000, bash" sh -c 'getent passwd tetron | grep -q "^tetron:x:1000:1000::/home/tetron:/bin/bash$"'
check "tetron in sudo group" sh -c 'id -nG tetron | grep -qw sudo'
check "password must be changed" sh -c 'chage -l tetron | grep -q "must be changed"'
check "no pi user" sh -c '! getent passwd pi'
check "hostname tetron" sh -c 'test "$(cat /etc/hostname)" = tetron'
check "vtium@tty1 enabled" systemctl is-enabled vtium@tty1.service
check "userconfig disabled" sh -c '! systemctl is-enabled -q userconfig.service'
check "tetron-wm runs" tetron-wm --version
check "tetron-tui runs" tetron-tui --version
check "vtium runs" vtium --version
check "kmscon runs" kmscon --version
check "ssh host keys made on boot" sh -c 'ls /etc/ssh/ssh_host_ed25519_key'
[ "$fail" = 0 ] && echo "smoke test passed" || { echo "smoke test FAILED"; exit 1; }
