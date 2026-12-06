#!/bin/sh
# Smoke test of a built image without a Raspberry Pi: boots a copy in QEMU's arm64 "virt" machine
# (full system emulation, TCG) and checks TetronOS over ssh: the system comes up, tetron answers,
# firstboot made tetronos the operator, VTium runs on tty3 (on QEMU's virtio GPU) with the rescue
# login on tty1 and the screen on tty3, ssh listens,
# the user must change the password.
#
# The copy gets Debian's generic arm64 kernel (linux-image-arm64), since the Raspberry Pi kernel
# only boots on Pi hardware, and a test user "smoke" with an ssh key and password-less sudo
# (uid 60001, outside the 1000-59999 range firstboot picks the operator from). The image itself is not
# changed. Needs: qemu-system-arm, network (the kernel comes from deb.debian.org).
#
# The boot partition gets what a headless user leaves there: tetron-ssh-key.pub (the test key,
# for tetronos) and, with INVITE, tetron-invite.txt. With INVITE the test also checks the join and
# reaches the VM over the tetron network from this machine (which must be on that network).
#
# Usage: sudo image/smoke-qemu.sh out/tetronos-rpi-server-YYYYMMDD-HHMM-REV-arm64.img[.xz]
# Env: KEEP=1 leaves the VM running and its files in work/smoke-qemu/ (ssh: see the end).
#      INVITE=FILE a tetron invite key (one line) for a test network this machine is on.
#      USERCONF=NAME:PASSWORD goes to tetron-user.txt; the test logs in with it over ssh.
#      SETUP=FILE goes to tetron-setup.txt; its user/password/hostname/keyboard/timezone/locale/
#        wifi/ssh-password settings are checked (ssh-password=no: password login must fail).
#      WIZARD=NAME:PASSWORD: no user file; the test types into the setup screen on tty3 (QEMU
#        sendkey) with keyboard us, NAME and PASSWORD, and the INVITE; screenshots wiz-*.ppm.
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
chroot "$mnt" useradd -m -s /bin/bash -u 60001 smoke
mkdir -p "$mnt/home/smoke/.ssh"
cp "$work/key.pub" "$mnt/home/smoke/.ssh/authorized_keys"
chroot "$mnt" chown -R smoke:smoke /home/smoke/.ssh
echo 'smoke ALL=(ALL) NOPASSWD:ALL' > "$mnt/etc/sudoers.d/90-smoke"
chmod 440 "$mnt/etc/sudoers.d/90-smoke"
cp "$work/key.pub" "$mnt/boot/firmware/tetron-ssh-key.pub"
[ -n "${INVITE:-}" ] && [ -z "${WIZARD:-}" ] && cp "$INVITE" "$mnt/boot/firmware/tetron-invite.txt"
[ -n "${SETUP:-}" ] && cp "$SETUP" "$mnt/boot/firmware/tetron-setup.txt"
[ -n "${USERCONF:-}" ] && printf '%s\n' "$USERCONF" > "$mnt/boot/firmware/tetron-user.txt"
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
s 'sudo timeout 600 systemctl is-system-running --wait' || true
s 'sudo systemctl --failed --no-legend --plain' | sed 's/^/failed unit: /'
i=0
until s 'test -f /var/lib/tetronos/firstboot.done' || [ $i -ge 60 ]; do i=$((i + 1)); sleep 5; done

u=tetronos pw= host= sshpw=yes
setting() { sed -n "s/^$1=//p" "$SETUP" | tr -d '\r' | tail -1; }
if [ -n "${USERCONF:-}" ]; then u=${USERCONF%%:*} pw=${USERCONF#*:}
elif [ -n "${WIZARD:-}" ]; then u=${WIZARD%%:*} pw=${WIZARD#*:}
elif [ -n "${SETUP:-}" ]; then u=$(setting user) pw=$(setting password) host=$(setting hostname)
	[ "$(setting ssh-password)" = no ] && sshpw=no
fi
fail=0
if [ -n "${WIZARD:-}" ]; then
	# Type into the setup screen on tty3, as someone at the Pi would (the screen shows tty3).
	mon() { printf '%s\n' "$*" | socat - UNIX-CONNECT:"$work/monitor.sock" >/dev/null 2>&1; }
	# Slow and held, to be safe under emulation load.
	key() { mon "sendkey $1 150"; sleep 0.6; }
	typ() {
		printf %s "$1" | fold -w1 | while IFS= read -r c || [ -n "$c" ]; do
			case $c in
			[a-z0-9]) k=$c ;; [A-Z]) k=shift-$(printf %s "$c" | tr 'A-Z' 'a-z') ;;
			-) k=minus ;; _) k=shift-minus ;; .) k=dot ;; ' ') k=spc ;; /) k=slash ;;
			:) k=shift-semicolon ;; =) k=equal ;; +) k=shift-equal ;; @) k=shift-2 ;; ,) k=comma ;;
			*) echo "typ: no key for '$c'" >&2; continue ;;
			esac
			key "$k"
		done
	}
	# Wait for the setup screen's next dialog (its trace: "N STEP TYPE"), then a screenshot.
	last=0 n=0
	dlg() {
		want="$1 $2"; i=0
		while [ $i -lt 90 ]; do
			l=$(s 'tail -1 /run/tetronos-rpi-setup.trace 2>/dev/null')
			if [ -n "$l" ] && [ "${l#* }" = "$want" ] && [ "${l%% *}" -gt "$last" ]; then
				last=${l%% *}; n=$((n + 1)); sleep 2
				mon "screendump $work/wiz-$n-$1-$2.ppm"
				return 0
			fi
			i=$((i + 1)); sleep 2
		done
		echo "FAIL  setup screen: no '$want' dialog (last: ${l:-none})"; fail=1; return 1
	}
	i=0
	until s 'systemctl is-active -q tetronos-rpi-setup-screen' || [ $i -ge 30 ]; do i=$((i + 1)); sleep 5; done
	check() { what=$1; shift; if r=$(s "sudo sh -c '$*'" 2>&1); then printf 'ok    %s\n' "$what"
		else printf 'FAIL  %s: %s\n' "$what" "$(echo "$r" | tail -3 | tr '\n' ' ')"; fail=1; fi; }
	check "setup screen on tty3 and shown, VTium waits" 'systemctl is-active tetronos-rpi-setup-screen && ! systemctl is-active -q vtium@tty3.service && test "$(cat /sys/class/tty/tty0/active)" = tty3'
	dlg welcome yesno && key ret &&
	dlg keyboard menu && key ret &&
	dlg locale menu && key ret &&
	dlg user inputbox && typ "$u" && key ret &&
	dlg user passwordbox && typ "$pw" && key ret &&
	dlg user passwordbox && typ "$pw" && key ret &&
	dlg hostname inputbox && key ret &&
	dlg timezone menu && key ret &&
	dlg network menu && key ret &&
	dlg invite inputbox && { [ -z "${INVITE:-}" ] || typ "$(head -1 "$INVITE")"; } && key ret &&
	dlg apply msgbox && key ret
	s 'cat /run/tetronos-rpi-setup.trace' | sed 's/^/trace: /'
	i=0
	until s 'test -e /var/lib/tetronos/setup.done' || [ $i -ge 20 ]; do i=$((i + 1)); sleep 3; done
	sleep 10
fi
check() { # NAME COMMAND: run COMMAND (sh) in the VM as root
	what=$1; shift
	if r=$(s "sudo sh -c '$*'" 2>&1); then printf 'ok    %s\n' "$what"
	else printf 'FAIL  %s: %s\n' "$what" "$(echo "$r" | tail -3 | tr '\n' ' ')"; fail=1; fi
}
check "tetron daemon active" 'systemctl is-active tetron.service'
check "tetron answers" 'tetron status'
check "firstboot ran" 'test -f /var/lib/tetronos/firstboot.done'
# tetron keeps the operator by uid; the setup screen renames uid 1000 after firstboot ran.
check "operator is uid 1000 ($u)" 'grep -q "^operator_uid = 1000\$" /etc/tetron/settings.toml && journalctl -u tetronos-firstboot -o cat | grep -q "^operator: "'
check "ssh active" 'systemctl is-active ssh.service'
check "user $u, uid 1000, bash" "getent passwd $u | grep -q \"^$u:x:1000:1000:[^:]*:/home/$u:/bin/bash\\\$\""
check "$u in sudo group" "id -nG $u | grep -qw sudo"
if [ -n "${USERCONF:-}${SETUP:-}${WIZARD:-}" ]; then
	check "user set, setup done, no tetronos user" '! test -e /boot/firmware/tetron-user.txt && test -e /var/lib/tetronos/setup.done && ! getent passwd tetronos'
	check "no password change forced" "! chage -l $u | grep -q \"must be changed\""
else
	check "password must be changed" 'chage -l tetronos | grep -q "must be changed"'
fi
check "no pi user" '! getent passwd pi'
if [ -n "$host" ]; then
	check "hostname from the setup file" "test \"\$(hostname)\" = $host && grep -q \"^127.0.1.1.*$host\" /etc/hosts"
else
	check "unique hostname tetronos-XXXX" 'hostname | grep -qE "^tetronos-[0-9a-f]{4}\$" && grep -q "^127.0.1.1.*$(hostname)" /etc/hosts'
fi
check "ssh key from the boot partition for $u" "grep -q ssh-ed25519 /home/$u/.ssh/authorized_keys && ! test -e /boot/firmware/tetron-ssh-key.pub"
check "network-config applied (netplan, NetworkManager)" 'ls /etc/netplan/*.yaml && grep -q "e\*" /etc/netplan/*.yaml'
if [ -n "${USERCONF:-}${SETUP:-}${WIZARD:-}" ]; then
	check "VTium on tty3, setup screen gone" 'systemctl is-active vtium@tty3.service && ! systemctl is-active -q tetronos-rpi-setup-screen'
else
	check "setup screen on tty3 (no user set), VTium waits" 'systemctl is-active tetronos-rpi-setup-screen && ! systemctl is-active -q vtium@tty3.service'
fi
check "screen shows tty3" 'test "$(cat /sys/class/tty/tty0/active)" = tty3'
check "tty1 is the rescue login (getty), never VTium" 'systemctl is-active getty@tty1.service && ! systemctl is-active -q vtium@tty1.service'
check "F4 and F5 start VTium" 'test "$(readlink /etc/systemd/system/autovt@tty4.service)" = /usr/lib/systemd/system/vtium@.service && test "$(readlink /etc/systemd/system/autovt@tty5.service)" = /usr/lib/systemd/system/vtium@.service'
check "userconfig disabled" '! systemctl is-enabled -q userconfig.service'
check "no Raspberry Pi OS new-user ssh banner" '! test -e /etc/ssh/sshd_config.d/rename_user.conf'
check "tetron-wm runs" 'tetron-wm --version'
check "tetron-tui runs" 'tetron-tui --version'
check "kmscon present" 'kmscon --version'
check "systemd-networkd off (NetworkManager runs the network)" '! systemctl is-enabled -q systemd-networkd-wait-online.service'
check "no failed units but the Pi EEPROM check" 'test -z "$(systemctl --failed --no-legend --plain | grep -v rpi-eeprom-update)"'
check "ssh host keys made on boot" 'test -f /etc/ssh/ssh_host_ed25519_key'
if [ -n "${SETUP:-}" ]; then
	kb=$(setting keyboard); tz=$(setting timezone); lc=$(setting locale); cc=$(setting wifi-country); ssid=$(setting wifi-ssid)
	[ -n "$kb" ] && check "keyboard $kb" "grep -q \"^XKBLAYOUT=.${kb%% *}.\" /etc/default/keyboard"
	[ -n "$tz" ] && check "timezone $tz" "test \"\$(cat /etc/timezone)\" = $tz && test \"\$(readlink /etc/localtime)\" = /usr/share/zoneinfo/$tz"
	[ -n "$lc" ] && check "locale $lc" "grep -q \"^LANG=$lc\" /etc/default/locale && locale -a | grep -qi \"\$(echo $lc | sed s/UTF-8/utf8/)\""
	[ -n "$cc" ] && check "wifi country $cc" "grep -q \"cfg80211.ieee80211_regdom=$cc\" /boot/firmware/cmdline.txt"
	[ -n "$ssid" ] && check "wifi network saved" "grep -q \"^ssid=$ssid\" /etc/NetworkManager/system-connections/tetron-wifi.nmconnection && test \"\$(stat -c %a /etc/NetworkManager/system-connections/tetron-wifi.nmconnection)\" = 600"
	check "setup file deleted, report on the boot partition" '! test -e /boot/firmware/tetron-setup.txt && test -s /boot/firmware/tetron-setup-report.txt && grep -q "First boot result" /boot/firmware/tetron-setup-report.txt'
	secret=$(setting password)
	if s "sudo grep -rqF -- '$secret' /boot/firmware /var/log /etc/tetronos-rpi-release" 2>/dev/null; then echo "FAIL  password found in a file it should not be in"; fail=1
	else echo "ok    password not in the report or logs"; fi
	# Key login as that user (the setup file's ssh-key or tetron-ssh-key.pub).
	if [ "$(ssh -q -i "$work/key" -p "$port" -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o BatchMode=yes "$u@127.0.0.1" 'id -u' 2>/dev/null)" = 1000 ]
	then echo "ok    ssh key login as $u"; else echo "FAIL  ssh key login as $u"; fail=1; fi
fi
if [ -n "$pw" ]; then
	# Password login over ssh as that user, no change forced (an expired password fails here).
	printf '#!/bin/sh\necho %s\n' "$(printf %s "$pw" | sed "s/'/'\\\\''/g; s/^/'/; s/\$/'/")" > "$work/askpass"
	chmod 700 "$work/askpass"
	r=$(SSH_ASKPASS="$work/askpass" SSH_ASKPASS_REQUIRE=force setsid -w ssh -q -p "$port" \
		-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o PubkeyAuthentication=no \
		-o PreferredAuthentications=password,keyboard-interactive -o NumberOfPasswordPrompts=1 \
		-o ConnectTimeout=10 "$u@127.0.0.1" 'id -u' </dev/null 2>&1)
	if [ "$sshpw" = no ]; then
		[ "$r" != 1000 ] && echo "ok    ssh password login refused (ssh-password=no)" || { echo "FAIL  ssh password login works despite ssh-password=no"; fail=1; }
	elif [ "$r" = 1000 ]; then echo "ok    ssh password login as $u"
	else echo "FAIL  ssh password login as $u"; fail=1; fi
fi
# tetron-wm in an ssh terminal (no screen on the Pi): runs until stopped (timeout gives 124).
if s -tt 'TERM=xterm-256color timeout 5 tetron-wm >/dev/null 2>&1; test $? = 124' 2>/dev/null; then echo "ok    tetron-wm in an ssh terminal"
else echo "FAIL  tetron-wm in an ssh terminal"; fail=1; fi
if [ -n "${INVITE:-}" ]; then
	if [ -z "${WIZARD:-}" ]; then
		check "invite taken, file removed" 'journalctl -u tetronos-rpi-bootfs-setup -o cat | grep -q "invite: taken" && ! test -e /boot/firmware/tetron-invite.txt'
		check "joined the tetron network" 'journalctl -u tetronos-firstboot -o cat | grep -q "join: ok"'
	fi
	mip=$(s "ip -4 -o addr show | awk '/tun/ {split(\$4, a, \"/\"); print a[1]; exit}'")
	echo "mesh address: ${mip:-none}"
	i=0
	until [ -n "$mip" ] && ping -c1 -W3 "$mip" >/dev/null 2>&1 || [ $i -ge 30 ]; do i=$((i + 1)); sleep 5; done
	if [ -n "$mip" ] && ssh -q -i "$work/key" -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null \
		-o ConnectTimeout=20 -o BatchMode=yes "smoke@$mip" true; then echo "ok    ssh over the tetron network ($mip)"
	else echo "FAIL  ssh over the tetron network (${mip:-no mesh address})"; fail=1; fi
fi
# A screenshot of tty3 (VTium), for a look.
printf 'screendump %s\n' "$work/tty3.ppm" | socat - UNIX-CONNECT:"$work/monitor.sock" >/dev/null 2>&1 || true
[ -f "$work/tty3.ppm" ] && echo "screen: $work/tty3.ppm"
if [ "${KEEP:-}" = 1 ]; then
	echo "VM kept: ssh -i $work/key -p $port smoke@127.0.0.1 ; stop: kill \$(cat $work/qemu.pid)"
fi
[ "$fail" = 0 ] && echo "smoke test passed" || { echo "smoke test FAILED"; exit 1; }
