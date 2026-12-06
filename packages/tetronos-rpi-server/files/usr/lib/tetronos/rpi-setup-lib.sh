# TetronOS Raspberry Pi setup: the settings both the boot partition files (rpi-bootfs-setup) and
# the setup screen on tty3 (rpi-setup-screen) apply. POSIX sh, sourced; run as root.
# Each set_* returns non-zero and says why when a value is not usable, and changes nothing then.
# say() prints one line; callers may redefine it (the boot setup also writes a report).
# Secrets (passwords, invite, Wi-Fi password) are never printed.

setup_done=/var/lib/tetronos/setup.done
cmdline=/boot/firmware/cmdline.txt

say() { printf '%s\n' "$*"; }

first_user() { getent passwd 1000 | cut -d: -f1; }

valid_user() { printf %s "$1" | grep -qE '^[a-z_][a-z0-9_-]{0,31}$'; }

# set_user NAME PASSWORD [hash]: rename uid 1000 (group, home) to NAME and set its password
# (a crypt hash with "hash"). No password change is forced afterwards.
set_user() {
	cur=$(first_user)
	[ -n "$cur" ] || { say "user: no user with uid 1000"; return 1; }
	valid_user "$1" || { say "user: '$1' is not a valid name (lowercase letter first, then a-z 0-9 _ -), kept $cur"; return 1; }
	case $1 in root | tetron | daemon | nobody) say "user: '$1' is reserved, kept $cur"; return 1 ;; esac
	[ -n "$2" ] || { say "user: empty password, kept $cur"; return 1; }
	if [ "$1" != "$cur" ]; then
		if { getent passwd "$1" || getent group "$1"; } >/dev/null; then
			say "user: a user or group '$1' exists, kept $cur"; return 1
		fi
		usermod -l "$1" -d "/home/$1" -m "$cur" || { say "user: renaming $cur failed (logged in?)"; return 1; }
		groupmod -n "$1" "$cur" 2>/dev/null
		sed -i "s/^$cur:/$1:/" /etc/subuid /etc/subgid
		say "user: $cur renamed to $1"
	fi
	if [ "${3:-}" = hash ]; then
		printf '%s:%s\n' "$1" "$2" | chpasswd -e
	else
		printf '%s:%s\n' "$1" "$2" | chpasswd
	fi || { say "user: setting the password failed"; return 1; }
	chage -d "$(date +%Y-%m-%d)" "$1"
	say "user: password set for $1"
}

# set_hostname NAME: tetron's rules (lowercase letters, digits, hyphens, at most 63).
clean_hostname() { printf %s "$1" | tr 'A-Z' 'a-z' | tr -c 'a-z0-9' '-' | sed 's/^-*//;s/-*$//' | cut -c1-63; }
default_hostname() {
	s=
	[ -r /proc/device-tree/serial-number ] && s=$(tr -d '\0' < /proc/device-tree/serial-number)
	[ -n "$s" ] || s=$(cat /etc/machine-id 2>/dev/null)
	[ -n "$s" ] || s=$(od -An -N2 -tx1 /dev/urandom)
	echo "tetronos-$(printf %s "$s" | tr -dc '0-9a-fA-F' | tail -c 4 | tr 'A-F' 'a-f')"
}
set_hostname() {
	n=$(clean_hostname "$1")
	[ -n "$n" ] || { say "hostname: '$1' has no usable characters, kept $(hostname)"; return 1; }
	old=$(cat /etc/hostname 2>/dev/null)
	echo "$n" > /etc/hostname
	{ echo "$n" > /proc/sys/kernel/hostname; } 2>/dev/null || hostname "$n" 2>/dev/null
	if grep -q '^127\.0\.1\.1' /etc/hosts; then
		sed -i "s/^127\.0\.1\.1.*/127.0.1.1\t$n/" /etc/hosts
	else
		printf '127.0.1.1\t%s\n' "$n" >> /etc/hosts
	fi
	systemctl -q is-active avahi-daemon 2>/dev/null && systemctl try-restart avahi-daemon
	say "hostname: $n (was ${old:-unset})"
}

# set_keyboard LAYOUT [VARIANT]: /etc/default/keyboard, read by VTium and the console.
set_keyboard() {
	sym=/usr/share/X11/xkb/symbols/$1
	printf %s "$1${2:-}" | grep -qE '^[a-z0-9_-]+$' && [ -f "$sym" ] ||
		{ say "keyboard: unknown layout '$1', kept $(keyboard_now)"; return 1; }
	if [ -n "${2:-}" ] && ! grep -q "xkb_symbols \"$2\"" "$sym"; then
		say "keyboard: layout $1 has no variant '$2', kept $(keyboard_now)"; return 1
	fi
	f=/etc/default/keyboard
	grep -q '^XKBLAYOUT=' "$f" || echo 'XKBLAYOUT=""' >> "$f"
	grep -q '^XKBVARIANT=' "$f" || echo 'XKBVARIANT=""' >> "$f"
	sed -i -e "s/^XKBLAYOUT=.*/XKBLAYOUT=\"$1\"/" -e "s/^XKBVARIANT=.*/XKBVARIANT=\"${2:-}\"/" "$f"
	say "keyboard: $1${2:+ $2}"
}
keyboard_now() { . /etc/default/keyboard 2>/dev/null; echo "${XKBLAYOUT:-?}${XKBVARIANT:+ $XKBVARIANT}"; }

# set_timezone ZONE, such as UTC or America/New_York.
set_timezone() {
	z=/usr/share/zoneinfo/$1
	case $1 in *..* | /* | '') z= ;; esac
	printf %s "$1" | grep -qE '^[A-Za-z0-9_+/-]+$' && [ -n "$z" ] && [ -f "$z" ] ||
		{ say "timezone: unknown zone '$1', kept $(cat /etc/timezone 2>/dev/null)"; return 1; }
	ln -sf "$z" /etc/localtime
	echo "$1" > /etc/timezone
	say "timezone: $1"
}

# set_locale NAME, such as en_US.UTF-8: generated if needed, then the system default (LANG).
set_locale() {
	grep -q "^$1 UTF-8\$" /usr/share/i18n/SUPPORTED 2>/dev/null ||
		{ say "locale: '$1' is not a supported UTF-8 locale, kept $(locale_now)"; return 1; }
	if ! locale -a 2>/dev/null | grep -qix "$(echo "$1" | sed 's/UTF-8/utf8/')"; then
		if grep -q "^# *$1 UTF-8" /etc/locale.gen; then
			sed -i "s/^# *\($1 UTF-8\)/\1/" /etc/locale.gen
		else
			echo "$1 UTF-8" >> /etc/locale.gen
		fi
		locale-gen >/dev/null 2>&1 || { say "locale: generating $1 failed"; return 1; }
	fi
	update-locale "LANG=$1"
	say "locale: $1"
}
locale_now() { sed -n 's/^LANG=//p' /etc/default/locale 2>/dev/null; }

# set_wifi_country CC: the regulatory domain; Raspberry Pi OS keeps Wi-Fi blocked without it.
# What raspi-config's do_wifi_country does.
set_wifi_country() {
	cc=$(printf %s "$1" | tr 'a-z' 'A-Z')
	grep -q "^$cc	" /usr/share/zoneinfo/iso3166.tab 2>/dev/null ||
		{ say "wifi: '$1' is not a two-letter country code"; return 1; }
	sed -i -e 's/[[:space:]]*cfg80211.ieee80211_regdom=[^[:space:]]*//' -e "s/\$/ cfg80211.ieee80211_regdom=$cc/" "$cmdline"
	iw reg set "$cc" 2>/dev/null
	rfkill unblock wifi 2>/dev/null
	for f in /var/lib/systemd/rfkill/*:wlan; do [ -e "$f" ] && echo 0 > "$f"; done
	[ -f /var/lib/NetworkManager/NetworkManager.state ] &&
		sed -i 's/^WirelessEnabled=.*/WirelessEnabled=true/' /var/lib/NetworkManager/NetworkManager.state
	systemctl -q is-active NetworkManager 2>/dev/null && nmcli radio wifi on
	say "wifi: country $cc"
}

# keyfile_str TEXT: a GKeyFile string value (NetworkManager keyfile).
keyfile_str() { printf %s "$1" | sed -e 's/\\/\\\\/g' -e 's/^ /\\s/' -e 's/ $/\\s/'; }

# add_wifi SSID [PASSWORD]: a NetworkManager connection that starts by itself (WPA2/WPA3
# personal; open without a password). Brought up now when NetworkManager runs.
wifi_conn=/etc/NetworkManager/system-connections/tetron-wifi.nmconnection
add_wifi() {
	[ -n "$1" ] || { say "wifi: empty network name"; return 1; }
	if [ -n "${2:-}" ] && { [ ${#2} -lt 8 ] || [ ${#2} -gt 63 ]; }; then
		say "wifi: the password must be 8 to 63 characters"; return 1
	fi
	mkdir -p "${wifi_conn%/*}"
	(
		umask 077
		printf '[connection]\nid=tetron-wifi\ntype=wifi\nautoconnect=true\n\n'
		printf '[wifi]\nmode=infrastructure\nssid=%s\n' "$(keyfile_str "$1")"
		[ "${3:-}" = hidden ] && printf 'hidden=true\n'
		[ -n "${2:-}" ] && printf '\n[wifi-security]\nkey-mgmt=wpa-psk\npsk=%s\n' "$(keyfile_str "$2")"
		printf '\n[ipv4]\nmethod=auto\n\n[ipv6]\nmethod=auto\n'
	) > "$wifi_conn"
	chmod 600 "$wifi_conn"
	say "wifi: network '$1' saved"
	if systemctl -q is-active NetworkManager 2>/dev/null; then
		nmcli connection reload
		nmcli --wait 40 connection up id tetron-wifi >/dev/null 2>&1 ||
			{ say "wifi: could not connect to '$1' now"; return 1; }
		say "wifi: connected to '$1'"
	fi
}

# add_ssh_keys TEXT: the public key lines in TEXT, added for the first user.
add_ssh_keys() {
	u=$(first_user); home=$(getent passwd "$u" | cut -d: -f6)
	keys=$(printf '%s\n' "$1" | tr -d '\r' | grep -E '^(ssh-|ecdsa-|sk-)')
	[ -n "$keys" ] || { say "ssh: no public key found"; return 1; }
	install -d -m 700 -o "$u" -g "$u" "$home/.ssh"
	(umask 077; printf '%s\n' "$keys" >> "$home/.ssh/authorized_keys")
	chown "$u:$u" "$home/.ssh/authorized_keys"
	say "ssh: $(printf '%s\n' "$keys" | wc -l) key(s) added for $u"
}

# ssh_password_logins yes|no: "no" only when the first user has a key, so nobody is locked out.
ssh_pw_conf=/etc/ssh/sshd_config.d/50-tetronos-no-password.conf
ssh_password_logins() {
	case $1 in
	no | false | off | 0)
		u=$(first_user); home=$(getent passwd "$u" | cut -d: -f6)
		grep -qE '^(ssh-|ecdsa-|sk-)' "$home/.ssh/authorized_keys" 2>/dev/null ||
			{ say "ssh: password logins kept: $u has no ssh key"; return 1; }
		printf 'PasswordAuthentication no\nKbdInteractiveAuthentication no\n' > "$ssh_pw_conf"
		systemctl -q is-active ssh 2>/dev/null && systemctl reload ssh
		say "ssh: password logins off (keys only)" ;;
	yes | true | on | 1)
		rm -f "$ssh_pw_conf"
		say "ssh: password logins on" ;;
	*) say "ssh: ssh-password must be yes or no"; return 1 ;;
	esac
}

# take_invite KEY: tetronos-firstboot joins with it.
take_invite() {
	[ -n "$1" ] || return 1
	mkdir -p /etc/tetron
	(umask 077; printf '%s\n' "$1" > /etc/tetron/pending-invite)
	say "invite: taken"
}

# mesh_addresses: this node's tetron addresses (one per network).
mesh_addresses() { ip -4 -o addr show 2>/dev/null | awk '$2 ~ /^tun/ { split($4, a, "/"); print a[1] }'; }
