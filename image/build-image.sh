#!/bin/sh
# Build the TetronOS Raspberry Pi image: Raspberry Pi OS Lite arm64 (image/base.conf) with the
# TetronOS Server edition installed in a chroot. The arm64 programs in the chroot run through QEMU
# user emulation (binfmt with the F flag, package qemu-user-static), so this runs on an x86 host.
#
# Run as root (sudo), from anywhere: sudo image/build-image.sh
# Needs, from packages/: cache/debs/ with the arm64 kmscon and vtium debs
# (packages/build-source-arm64.sh) and tetronos-rpi-server (packages/build-meta.sh). Everything
# else comes from Raspberry Pi OS's and the tetronos apt repositories (network needed).
#
# Output: out/tetronos-rpi-server-YYYYMMDD-HHMM-GITREV-arm64.img.xz and .sha256 (never replaced), owned by the calling user.
# Env: GROW_MB (default 1536) extra MB for the root file system before installing (the Pi grows
# it to the whole card on its first boot anyway), KEEP_IMG=1 also keeps the uncompressed .img.
set -eu
[ "$(id -u)" = 0 ] || { echo "run as root: sudo $0" >&2; exit 1; }
root=$(cd "$(dirname "$0")/.." && pwd)
. "$root/image/base.conf"
grow=${GROW_MB:-1536}
debs=$root/cache/debs
work=$root/work
out=$root/out
# Every build its own name (date, time, git commit); an existing image is never replaced.
date=$(date +%Y%m%d-%H%M)
rev=$(git -C "$root" rev-parse --short HEAD 2>/dev/null || echo nogit)
git -C "$root" diff --quiet HEAD 2>/dev/null || rev=$rev-dirty
name=tetronos-rpi-server-$date-$rev-arm64
img=$work/$name.img
[ ! -e "$out/$name.img.xz" ] || { echo "build-image: $out/$name.img.xz exists; not replacing it" >&2; exit 1; }
mnt=$work/root
owner=${SUDO_UID:-0}:${SUDO_GID:-0}

say() { printf '== %s\n' "$*"; }
die() { printf 'build-image: %s\n' "$*" >&2; exit 1; }

# The local debs this image needs.
need() { set -- "$(ls -v "$debs"/$1 2>/dev/null | tail -1)"; [ -f "$1" ] || die "missing $debs/$1 (see packages/)"; echo "$1"; }
local_debs="$(need 'kmscon_*_arm64.deb') $(need 'vtium_*_arm64.deb') $(need 'tetronos-rpi-server_*_all.deb')"
[ -e /proc/sys/fs/binfmt_misc/qemu-aarch64 ] || die "no qemu-aarch64 binfmt (apt install qemu-user-static)"

base=$root/cache/base/$(basename "$BASE_URL")
if [ ! -f "$base" ]; then
	say "download $(basename "$BASE_URL")"
	mkdir -p "${base%/*}"
	curl -fsSL -o "$base.part" "$BASE_URL"
	mv "$base.part" "$base"
fi
echo "$BASE_SHA256  $base" | sha256sum -c --quiet - || die "base image checksum mismatch"

loop=
cleanup() {
	set +e
	for m in boot/firmware run sys/firmware/efi/efivars sys proc dev/pts dev; do
		mountpoint -q "$mnt/$m" && umount -l "$mnt/$m"
	done
	mountpoint -q "$mnt" && umount -l "$mnt"
	[ -n "$loop" ] && losetup -d "$loop"
}
trap cleanup EXIT INT TERM

say "unpack base"
mkdir -p "$work" "$out"
rm -f "$img"
xz -dc "$base" > "$img"

say "grow root by $grow MB"
truncate -s +"${grow}M" "$img"
# Partition 2 (root) is last: extend it to the end of the image.
echo ', +' | sfdisk -q -N 2 "$img"
loop=$(losetup -fP --show "$img")
e2fsck -fy "${loop}p2" >/dev/null || [ $? -le 1 ] || die "fsck of the root file system failed"
resize2fs "${loop}p2" >/dev/null

say "mount"
mkdir -p "$mnt"
mount "${loop}p2" "$mnt"
mount "${loop}p1" "$mnt/boot/firmware"
for m in dev dev/pts proc sys run; do mount --bind "/$m" "$mnt/$m"; done
chr() { chroot "$mnt" "$@"; }
# No service starts inside the chroot; DNS from the host while building.
printf '#!/bin/sh\nexit 101\n' > "$mnt/usr/sbin/policy-rc.d"
chmod 755 "$mnt/usr/sbin/policy-rc.d"
cp "$mnt/etc/resolv.conf" "$work/resolv.conf.base"
cp -L /etc/resolv.conf "$mnt/etc/resolv.conf"

say "trixie-backports for kmscon's libtsm4 (as the x86 image)"
cat > "$mnt/etc/apt/sources.list.d/debian-backports.sources" <<'EOF'
Types: deb
URIs: http://deb.debian.org/debian/
Suites: trixie-backports
Components: main contrib non-free non-free-firmware
Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg
EOF
cat > "$mnt/etc/apt/preferences.d/tetronos-kmscon-backports.pref" <<'EOF'
# kmscon 10 and libtsm4 4.8 are only in trixie-backports. Raise just those
# two; every other backports package stays at the default 100.
Package: kmscon libtsm4
Pin: release n=trixie-backports
Pin-Priority: 600

Package: *
Pin: release n=trixie-backports
Pin-Priority: 100
EOF

say "tetronos apt repository"
curl -fsSL -o "$mnt/usr/share/keyrings/tetronos-archive-keyring.gpg" https://tetronos.github.io/apt/tetronos-archive-keyring.gpg
curl -fsSL -o "$mnt/etc/apt/sources.list.d/tetronos.sources" https://tetronos.github.io/apt/tetronos.sources
grep -q 'tetronos-archive-keyring.gpg' "$mnt/etc/apt/sources.list.d/tetronos.sources" || die "unexpected tetronos.sources"

say "install TetronOS Server"
# APT::Cache-Start: apt grows its package cache with mremap, 1 MiB at a time; under qemu-user (8.2) the
# mremap that has to move the mapping faults ("QEMU internal SIGSEGV", seen once the cache passed about 70 MB), so the
# cache is made big enough at the start and never grows.
mkdir -p "$mnt/tmp/tetronos-debs"
for d in $local_debs; do cp "$d" "$mnt/tmp/tetronos-debs/"; done
chr env DEBIAN_FRONTEND=noninteractive apt-get -q update
# tetronos-apt-source installs the same two files apt was just given; dpkg takes them over
# (--force-confnew for the sources file, a conffile of that package).
chr sh -c 'cd /tmp/tetronos-debs && DEBIAN_FRONTEND=noninteractive apt-get -q -y --no-install-recommends \
	-o APT::Cache-Start=268435456 -o Dpkg::Options::=--force-confnew install ./*.deb tetronos-apt-source tetron-catalog-data'
rm -rf "$mnt/tmp/tetronos-debs"
chr dpkg -s tetronos-apt-source >/dev/null || die "tetronos-apt-source not installed"

say "services"
# As the x86 image's hook: packages do not enable their units, the image does.
chr systemctl enable tetron.service tetronos-firstboot.service tetronos-rpi-bootfs-setup.service \
	tetronos-rpi-setup-screen.service tetronos-rpi-report.service ssh.service
# The user is set below, so Raspberry Pi OS's first-boot user dialog is not needed.
chr systemctl disable userconfig.service
chr systemctl is-enabled vtium@tty3.service >/dev/null || die "vtium@tty3 not enabled by tetronos-console"
chr systemctl is-enabled getty@tty1.service tetron-console-switch-to-tty3.service >/dev/null || die "tetronos-console did not set up the rescue login (tty1) and the switch to tty3"

say "user tetronos (password tetronos, to be changed at the first login)"
# The name of the x86 live system's user. Not "tetron": the tetron package owns a system group of
# that name (access to the daemon), so a user tetron could not have its own group.
first=$(chr getent passwd 1000 | cut -d: -f1)
[ "$first" = pi ] || die "uid 1000 is '$first', expected pi"
chr usermod -l tetronos pi
chr usermod -m -d /home/tetronos tetronos
chr groupmod -n tetronos pi
sed -i 's/^pi:/tetronos:/' "$mnt/etc/subuid" "$mnt/etc/subgid"
chr usermod -s /bin/bash tetronos
echo 'tetronos:tetronos' | chr chpasswd
chr chage -d 0 tetronos
chr passwd -l root >/dev/null
# What Raspberry Pi OS's cancel-rename does once a user is set, minus its getty@tty1 (tetronos-console
# enables that, the rescue login): drop the ssh banner that says no user is set up yet, and userconf-pi's state.
rm -f "$mnt/etc/ssh/sshd_config.d/rename_user.conf"
rm -rf "$mnt/var/lib/userconf-pi"

say "hostname tetronos (first boot renames it tetronos-XXXX, see rpi-bootfs-setup)"
echo tetronos > "$mnt/etc/hostname"
sed -i 's/\braspberrypi\b/tetronos/g' "$mnt/etc/hosts"
grep -q '127.0.1.1' "$mnt/etc/hosts" || echo '127.0.1.1	tetronos' >> "$mnt/etc/hosts"

say "defaults: keyboard us, time zone UTC, locale en_US.UTF-8 (Raspberry Pi OS: gb, Europe/London, en_GB)"
sed -i -e 's/^XKBLAYOUT=.*/XKBLAYOUT="us"/' -e 's/^XKBVARIANT=.*/XKBVARIANT=""/' "$mnt/etc/default/keyboard"
ln -sf /usr/share/zoneinfo/UTC "$mnt/etc/localtime"
echo UTC > "$mnt/etc/timezone"
sed -i 's/^# *\(en_US.UTF-8 UTF-8\)/\1/' "$mnt/etc/locale.gen"
chr locale-gen >/dev/null
chr update-locale LANG=en_US.UTF-8

say "boot partition: tetron-setup.txt template, network-config, TETRONOS-README.txt"
cat > "$mnt/boot/firmware/tetron-setup.txt" <<'SETUP'
# TetronOS first boot settings. Remove the "#" in front of a setting and fill it in.
# Read on the first boot, then this file is deleted (passwords do not stay on the card).
# Everything is optional: with no user here, a setup screen asks on the screen
# (tty3, the tetron console); without a screen, log in over ssh as tetronos, password tetronos.
# What happened is written to tetron-setup-report.txt on this partition.

# Your user (gets sudo, runs tetron). Password, or password-hash= from: openssl passwd -6
#user=alice
#password=

# Name of this Pi on the network and in tetron (default tetronos-XXXX)
#hostname=kitchen-pi

# Keyboard layout [variant] (default us), time zone (default UTC), language (default en_US.UTF-8)
#keyboard=us
#timezone=America/Los_Angeles
#locale=en_US.UTF-8

# Wi-Fi (Ethernet needs nothing). Country: two letters, needed for Wi-Fi to work.
#wifi-country=US
#wifi-ssid=MyNetwork
#wifi-password=
#wifi-hidden=yes

# tetron invite key, from: tetron invite NETWORK create. The Pi joins that network.
#invite=

# ssh public keys for your user (one per line, repeat ssh-key=). ssh-password=no: keys only.
#ssh-key=ssh-ed25519 AAAA... me@laptop
#ssh-password=no
SETUP
# cloud-init applies network-config on the first boot (netplan, rendered for NetworkManager by
# Raspberry Pi OS's 00-network-manager-all.yaml). For unusual networks only; Wi-Fi is simpler
# in tetron-setup.txt.
cat > "$mnt/boot/firmware/network-config" <<'NETCFG'
# TetronOS: network for the first boot (cloud-init, netplan v2; spaces only, no tabs).
# Ethernet works as is. A plain Wi-Fi network is simpler in tetron-setup.txt; use this
# file for more: several networks, enterprise Wi-Fi, a fixed address. Example below:
# remove the "#" at the start of each line below "wifis" and fill in. Read on the first
# boot only, and this file stays on the card.
network:
  version: 2
  ethernets:
    wired:
      match:
        name: "e*"
      dhcp4: true
      optional: true
#  wifis:
#    wlan0:
#      dhcp4: true
#      optional: true
#      regulatory-domain: US
#      access-points:
#        "YOUR-SSID":
#          password: "YOUR-PASSWORD"
NETCFG
cat > "$mnt/boot/firmware/TETRONOS-README.txt" <<'BOOTREADME'
TetronOS for Raspberry Pi. A screen, keyboard and mouse are optional.

Without a screen: fill in tetron-setup.txt on this partition before the first boot
(user and password, Wi-Fi, tetron invite, ...). The Pi joins your tetron network; on
another node of it, tetron status shows the Pi's name and address. Then:
  ssh USER@ADDRESS        and run tetron-wm
Result of the first boot: tetron-setup-report.txt (here, after the first boot).

With a screen and keyboard: just boot. If tetron-setup.txt sets no user, a setup
screen asks for everything on the first boot.

Separate files work too, instead of the same lines in tetron-setup.txt (they win):
  tetron-user.txt (NAME:PASSWORD), tetron-hostname.txt, tetron-keyboard.txt,
  tetron-timezone.txt, tetron-invite.txt, tetron-ssh-key.pub
network-config: unusual networks only (see the comments in it).
BOOTREADME

say "first boot work done now"
chr ldconfig
chr journalctl --update-catalog >/dev/null 2>&1 || true

say "clean up"
chr apt-get -q clean
rm -rf "$mnt"/var/lib/apt/lists/*_Packages* "$mnt"/var/lib/apt/lists/*_Sources* "$mnt"/var/lib/apt/lists/*_Translation*
rm -f "$mnt/usr/sbin/policy-rc.d"
cp "$work/resolv.conf.base" "$mnt/etc/resolv.conf"
rm -f "$mnt"/etc/ssh/ssh_host_* "$mnt/etc/tetron/secret_key"
[ "$(cat "$mnt/etc/machine-id")" = uninitialized ] || echo uninitialized > "$mnt/etc/machine-id"
find "$mnt/var/log" -type f -exec truncate -s 0 {} +
# Version stamp for support questions.
{ echo "TetronOS Raspberry Pi image $name"; echo "base: $(basename "$BASE_URL")"; } > "$mnt/etc/tetronos-rpi-release"
cleanup
loop=
trap - EXIT INT TERM

say "compress"
xz -T0 -6 -k "$img"
(cd "$work" && sha256sum "$name.img.xz") > "$out/$name.img.xz.sha256"
mv "$img.xz" "$out/"
if [ "${KEEP_IMG:-}" = 1 ]; then mv "$img" "$out/"; else rm -f "$img"; fi
chown "$owner" "$out" "$out"/"$name".*
ls -l "$out"/"$name".*
