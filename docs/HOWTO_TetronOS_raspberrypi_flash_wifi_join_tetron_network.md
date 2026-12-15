# HOWTO: TetronOS on a Raspberry Pi, from download to your tetron network

Covers the Server image (`tetronos-rpi-server-*-arm64.img.xz`) on a Raspberry Pi 5 (also Pi 4/400/500, arm64). Steps run on a Linux machine with an SD card reader.

Two ways to set it up, both on the same image:

- Without a screen: fill in `tetron-setup.txt` on the card, plug the Pi in, it joins your tetron network; sign on over tetron and run tetron-wm remotely.
- With a screen and keyboard: just boot; a setup screen asks for everything. A mouse is optional.

Needs: microSD card of 16 GB or more, Pi power supply, Ethernet or Wi-Fi, a tetron network you coordinate (for the invite).

## 1. Download and check

```
sha256sum -c tetronos-rpi-server-YYYYMMDD-HHMM-REV-arm64.img.xz.sha256
```

Must print `OK`.

## 2. Write the card

Find the card. Writing to the wrong device destroys it.

```
lsblk -o NAME,SIZE,TRAN,MOUNTPOINTS
```

Unmount its partitions if mounted, then write (replace `sdX`, often `mmcblk0`):

```
xzcat tetronos-rpi-server-YYYYMMDD-HHMM-REV-arm64.img.xz | sudo dd of=/dev/sdX bs=4M conv=fsync status=progress
sync
```

Raspberry Pi Imager also works: "Choose OS", "Use custom", pick the `.img.xz`. When Imager asks about OS customisation, answer **No**: its settings replace the image's own. Use step 3 instead.

Remove and reinsert the card. Its boot partition mounts as `bootfs` (here `/media/$USER/bootfs`).

## 3. Settings: `tetron-setup.txt` (no screen needed)

Skip this step to use the setup screen instead (step 4).

Edit `/media/$USER/bootfs/tetron-setup.txt`. Every setting is there, commented out: remove the `#` and fill in. One `KEY=VALUE` per line; the value runs to the end of the line, so spaces and `=` in a password are fine.

```
user=alice
password=MyPassword
hostname=kitchen-pi
keyboard=us
timezone=America/Los_Angeles
locale=en_US.UTF-8
wifi-country=US
wifi-ssid=MyNetwork
wifi-password=MyWifiPassword
invite=INVITE-KEY
ssh-key=ssh-ed25519 AAAA... me@laptop
ssh-password=no
```

| Setting | Meaning | Default |
|---|---|---|
| `user`, `password` | Your user: sudo, tetron operator. `password-hash=` instead of `password=` keeps the plain password off the card: `openssl passwd -6` | `tetronos` / `tetronos`, new password required at first login |
| `hostname` | Name on the network and in `tetron status` | `tetronos-XXXX` (from the serial number) |
| `keyboard` | Layout and optional variant: `de`, `fr`, `us dvorak` | `us` |
| `timezone` | Such as `Europe/Berlin` | `UTC` |
| `locale` | Language and formats, such as `de_DE.UTF-8` | `en_US.UTF-8` |
| `wifi-country` | Two letters; Wi-Fi stays off without it | none |
| `wifi-ssid`, `wifi-password` | WPA2/WPA3 personal; no password for an open network; `wifi-hidden=yes` for a hidden one | none (Ethernet) |
| `invite` | From `tetron invite NETWORK create` on a coordinator; single use | none |
| `ssh-key` | Public key for your user; repeat the line for more | none |
| `ssh-password` | `no`: ssh with keys only (needs a key) | `yes` |

On the first boot the file is applied and deleted, so no password stays on the card. What happened, without secrets, is written to `tetron-setup-report.txt` on the boot partition: put the card in a computer to read it if the Pi does not show up.

Separate files work too and win over the same setting in `tetron-setup.txt`: `tetron-user.txt` (`NAME:PASSWORD`), `tetron-hostname.txt`, `tetron-keyboard.txt`, `tetron-timezone.txt`, `tetron-invite.txt`, `tetron-ssh-key.pub` (handy: `cp ~/.ssh/id_ed25519.pub`).

Unusual networks (several Wi-Fi networks, enterprise Wi-Fi, a fixed address): `network-config` on the card, netplan YAML read by cloud-init on the first boot; it has an example and stays on the card.

## 4. Unmount and boot

```
sync
udisksctl unmount -b /dev/sdX1
udisksctl unmount -b /dev/sdX2
```

Insert the card, plug in Ethernet unless Wi-Fi is set, then power. The first boot grows the root file system to the whole card and reboots once.

- With `tetron-setup.txt` setting a user: about two minutes later the Pi is on your tetron network. A screen, if connected, shows the TetronOS login (VTium).
- Without a user setting, with a screen and keyboard: the setup screen asks for keyboard, language, user and password, name, time zone, Wi-Fi (from a scan) and the tetron invite, joins, shows the Pi's tetron address, then the login. Arrow keys, Tab, Enter; Esc goes back.
- Without a user setting and without a screen: log in over ssh as `tetronos`, password `tetronos` (a new password is required). The setup screen waits on tty3 until a screen is connected. On a screen, Ctrl+Alt+F3 is the tetron console (the setup screen, then the VTium login), Ctrl+Alt+F1 a plain login for rescue, and Ctrl+Alt+F4 and F5 more VTium logins, as on TetronOS for PCs.

## 5. Find it and sign on over tetron

On any node of the same tetron network:

```
tetron status
```

The Pi shows as `member` with its name and address (for example `kitchen-pi  10.77.0.42  direct`). Then:

```
ssh alice@10.77.0.42
```

On the same LAN, `ssh alice@kitchen-pi.local` works too.

## 6. Run tetron-wm remotely

```
ssh -t alice@10.77.0.42 tetron-wm
```

tetron-wm runs in the ssh terminal. Images and video need a local terminal with Kitty graphics (kitty, Ghostty, WezTerm, tetron-wm itself); otherwise text cells are used. With a screen on the Pi: log in on the tetron console (Ctrl+Alt+F3, shown at boot) and run `tetron-wm` there; the mouse works.

## Later changes

- Wi-Fi: `sudo nmcli device wifi connect "MySSID" password "MyPassword"`
- Join another network: `tetron join -`, paste the invite, Enter.
- Keyboard, time zone, locale: `sudo dpkg-reconfigure keyboard-configuration`, `sudo timedatectl set-timezone ZONE`, `sudo update-locale LANG=...`
- A `tetron-setup.txt` put on the boot partition later is applied at the next boot too.

## Troubleshooting

- Pi not in `tetron status`: read `tetron-setup-report.txt` on the card. On the same LAN try `ping HOSTNAME.local` or the router's DHCP list.
- `join: failed` in the report: the invite was used, expired or mistyped, or there was no network. Join by hand: `tetron join -`.
- No network: `nmcli device`, `journalctl -b -u NetworkManager`, `rfkill list` (soft-blocked: no `wifi-country`).
- Setup log: `journalctl -u tetronos-rpi-bootfs-setup`, `/var/log/tetronos-rpi-setup.log` (setup screen).
- Errors this boot: `journalctl -b -p err`, `systemctl --failed`. Image version: `cat /etc/tetronos-rpi-release`.
