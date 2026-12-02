#!/bin/sh
# Smoke test of a built image without a Raspberry Pi: boots a copy in QEMU's arm64 "virt" machine
# (full system emulation, TCG) and checks TetronOS over ssh: the system comes up, tetron answers,
# firstboot made tetronos the operator, VTium runs on tty1 (on QEMU's virtio GPU), ssh listens,
# the user must change the password.
#
# The copy gets Debian's generic arm64 kernel (linux-image-arm64), since the Raspberry Pi kernel
# only boots on Pi hardware, and a test user "smoke" with an ssh key and password-less sudo
# (uid 1001: tetronos stays the first user, the one firstboot picks). The image itself is not
# changed. Needs: qemu-system-arm, network (the kernel comes from deb.debian.org).
#
# Usage: sudo image/smoke-qemu.sh out/tetronos-rpi-server-YYYYMMDD-arm64.img[.xz]
# Env: KEEP=1 leaves the VM running and its files in work/smoke-qemu/ (ssh: see the end).
set -eu
[ "$(id -u)" = 0 ] || { echo "run as root: sudo $0 IMAGE" >&2; exit 1; }
src=${1:?usage: smoke-qemu.sh IMAGE}
root=$(cd "$(dirname "$0")/.." && pwd)
work=$root/work/smoke-qemu
port=${PORT:-2250}
rm -rf "$work"
mkdir -p "$work/mnt"
img=$work/test.img
echo "== copy"
case $src in
*.xz) xz -dc "$src" > "$img" ;;
*) cp --reflink=auto "$src" "$img" ;;
esac
# Room for the extra kernel (the Pi grows the root itself on its first boot; here too, later).
truncate -s +1G "$img"
echo ', +' | sfdisk -q -N 2 "$img"

loop=
mnt=$work/mnt
umount_all() {
	set +e
	for m in boot/firmware run sys proc dev/pts dev; do mountpoint -q "$mnt/$m" && umount -l "$mnt/$m"; done
	mountpoint -q "$mnt" && umount -l "$mnt"
	[ -n "$loop" ] && losetup -d "$loop"
	loop=
}
trap umount_all EXIT INT TERM
loop=$(losetup -fP --show "$img")
e2fsck -fy "${loop}p2" >/dev/null || [ $? -le 1 ]
resize2fs "${loop}p2" >/dev/null
mount "${loop}p2" "$mnt"
mount "${loop}p1" "$mnt/boot/firmware"
for m in dev dev/pts proc sys run; do mount --bind "/$m" "$mnt/$m"; done
cp "$mnt/etc/resolv.conf" "$work/resolv.conf"
cp -L /etc/resolv.conf "$mnt/etc/resolv.conf"
printf '#!/bin/sh\nexit 101\n' > "$mnt/usr/sbin/policy-rc.d"; chmod 755 "$mnt/usr/sbin/policy-rc.d"

echo "== generic arm64 kernel in the copy"
# Raspberry Pi OS builds its initramfs for the Pi; the virt machine's disk and GPU need these.
printf '%s\n' virtio_pci virtio_blk virtio_net virtio_gpu >> "$mnt/etc/initramfs-tools/modules"
chroot "$mnt" env DEBIAN_FRONTEND=noninteractive apt-get -q update >/dev/null
chroot "$mnt" env DEBIAN_FRONTEND=noninteractive apt-get -q -y --no-install-recommends install linux-image-arm64 >"$work/kernel-install.log" 2>&1 ||
	{ tail -20 "$work/kernel-install.log"; exit 1; }
k=$(ls "$mnt"/boot/vmlinuz-*-arm64 | sort -V | tail -1)
cp "$k" "$work/vmlinuz"
cp "$mnt/boot/initrd.img-${k##*/vmlinuz-}" "$work/initrd"

echo "== test user smoke"
ssh-keygen -q -t ed25519 -N '' -f "$work/key"
chroot "$mnt" useradd -m -s /bin/bash -u 1001 smoke
mkdir -p "$mnt/home/smoke/.ssh"
cp "$work/key.pub" "$mnt/home/smoke/.ssh/authorized_keys"
chroot "$mnt" chown -R smoke:smoke /home/smoke/.ssh
echo 'smoke ALL=(ALL) NOPASSWD:ALL' > "$mnt/etc/sudoers.d/90-smoke"
chmod 440 "$mnt/etc/sudoers.d/90-smoke"
partuuid=$(sed -n 's/.*root=PARTUUID=\([^ ]*\).*/\1/p' "$mnt/boot/firmware/cmdline.txt")
rm -f "$mnt/usr/sbin/policy-rc.d"
cp "$work/resolv.conf" "$mnt/etc/resolv.conf"
chown "${SUDO_UID:-0}:${SUDO_GID:-0}" "$work/key" "$work/key.pub"
umount_all
trap - EXIT INT TERM

echo "== boot (TCG, slow: several minutes)"
qemu-system-aarch64 -M virt -cpu max -smp 4 -m 3072 \
	-kernel "$work/vmlinuz" -initrd "$work/initrd" \
	-append "root=PARTUUID=$partuuid rootwait rw console=tty1 console=ttyAMA0" \
	-drive file="$img",if=virtio,format=raw \
	-netdev user,id=n0,hostfwd=tcp:127.0.0.1:$port-:22 -device virtio-net-pci,netdev=n0 \
	-device virtio-gpu-pci -device qemu-xhci -device usb-kbd -device usb-tablet \
	-display none -serial file:"$work/serial.log" -monitor unix:"$work/monitor.sock",server,nowait \
	-pidfile "$work/qemu.pid" -daemonize
stop_vm() { [ -f "$work/qemu.pid" ] && kill "$(cat "$work/qemu.pid")" 2>/dev/null; true; }
[ "${KEEP:-}" = 1 ] || trap stop_vm EXIT INT TERM

s() { ssh -q -i "$work/key" -p "$port" -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null \
	-o ConnectTimeout=10 -o BatchMode=yes smoke@127.0.0.1 "$@"; }
i=0
until s true 2>/dev/null; do
	i=$((i + 1)); [ "$i" -lt 120 ] || { echo "FAIL  no ssh after 20 minutes"; tail -40 "$work/serial.log"; exit 1; }
	sleep 10
done
echo "ssh up after about $((i * 10)) s"
s 'sudo systemctl is-system-running --wait' || true
s 'sudo systemctl --failed --no-legend --plain' | sed 's/^/failed unit: /'
i=0
until s 'test -f /var/lib/tetronos/firstboot.done' || [ $i -ge 60 ]; do i=$((i + 1)); sleep 5; done

fail=0
check() { # NAME COMMAND: run COMMAND (sh) in the VM as root
	what=$1; shift
	if r=$(s "sudo sh -c '$*'" 2>&1); then printf 'ok    %s\n' "$what"
	else printf 'FAIL  %s: %s\n' "$what" "$(echo "$r" | tail -3 | tr '\n' ' ')"; fail=1; fi
}
check "tetron daemon active" 'systemctl is-active tetron.service'
check "tetron answers" 'tetron status'
check "firstboot ran" 'test -f /var/lib/tetronos/firstboot.done'
check "firstboot set the operator" 'journalctl -u tetronos-firstboot -o cat | grep -q "operator: tetronos"'
check "ssh active" 'systemctl is-active ssh.service'
check "user tetronos, uid 1000, bash" 'getent passwd tetronos | grep -q "^tetronos:x:1000:1000:[^:]*:/home/tetronos:/bin/bash$"'
check "tetronos in sudo group" 'id -nG tetronos | grep -qw sudo'
check "password must be changed" 'chage -l tetronos | grep -q "must be changed"'
check "no pi user" '! getent passwd pi'
check "hostname tetron" 'test "$(hostname)" = tetron'
check "VTium on tty1" 'systemctl is-active vtium@tty1.service'
check "userconfig disabled" '! systemctl is-enabled -q userconfig.service'
check "no Raspberry Pi OS new-user ssh banner" '! test -e /etc/ssh/sshd_config.d/rename_user.conf'
check "tetron-wm runs" 'tetron-wm --version'
check "tetron-tui runs" 'tetron-tui --version'
check "kmscon present" 'kmscon --version'
check "systemd-networkd off (NetworkManager runs the network)" '! systemctl is-enabled -q systemd-networkd-wait-online.service'
check "no failed units but the Pi EEPROM check" 'test -z "$(systemctl --failed --no-legend --plain | grep -v rpi-eeprom-update)"'
check "ssh host keys made on boot" 'test -f /etc/ssh/ssh_host_ed25519_key'
# A screenshot of tty1 (VTium), for a look.
printf 'screendump %s\n' "$work/tty1.ppm" | socat - UNIX-CONNECT:"$work/monitor.sock" >/dev/null 2>&1 || true
[ -f "$work/tty1.ppm" ] && echo "screen: $work/tty1.ppm"
if [ "${KEEP:-}" = 1 ]; then
	echo "VM kept: ssh -i $work/key -p $port smoke@127.0.0.1 ; stop: kill \$(cat $work/qemu.pid)"
fi
[ "$fail" = 0 ] && echo "smoke test passed" || { echo "smoke test FAILED"; exit 1; }
