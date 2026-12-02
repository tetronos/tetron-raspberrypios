# HOWTO: TetronOS on a Raspberry Pi, from download to your tetron network

Covers the Server image (`tetronos-rpi-server-*-arm64.img.xz`) on a Raspberry Pi 5 (also Pi 4/400/500, arm64). Steps run on a Linux machine with an SD card reader. No screen or keyboard is needed on the Pi: plug it in, it joins your tetron network, you sign on over it and run tetron-wm remotely.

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

Raspberry Pi Imager also works: "Choose OS", "Use custom", pick the `.img.xz`. When Imager asks about OS customisation, answer **No**: its user settings replace the image's `tetronos` user. Use step 3 instead.

Remove and reinsert the card. Its boot partition mounts as `bootfs` (here `/media/$USER/bootfs`). The steps below edit files on it.

## 3. Settings on the boot partition

All optional. Each file is applied on the first boot and deleted from the card, except `network-config`. `TETRONOS-README.txt` on the card lists them too.

```
B=/media/$USER/bootfs
```

### Wi-Fi: `network-config`

Ethernet needs nothing. For Wi-Fi, edit `$B/network-config`: remove the `#` at the start of each line below `wifis`, then fill in the country code, SSID and password. Spaces only, no tabs. Result:

```
network:
  version: 2
  ethernets:
    wired:
      match:
        name: "e*"
      dhcp4: true
      optional: true
  wifis:
    wlan0:
      dhcp4: true
      optional: true
      regulatory-domain: US
      access-points:
        "MySSID":
          password: "MyPassword"
```

- `regulatory-domain`: two-letter country code. Without it Wi-Fi stays blocked (rfkill).
- Hidden network: `hidden: true` under the SSID. More networks: more entries under `access-points`.
- Read on the first boot only (cloud-init, rendered for NetworkManager). Ethernet and Wi-Fi can both be connected.
- The Wi-Fi password stays readable in `network-config` on the card; remove it there after the first boot if that matters.
- Later changes: `sudo nmcli device wifi connect "MySSID" password "MyPassword"`.

### tetron invite: `tetron-invite.txt`

On a node of the tetron network, as its coordinator:

```
tetron invite NETWORK create
printf '%s\n' 'INVITE-KEY' > $B/tetron-invite.txt
```

The Pi joins that network on the first boot. The key is single use.

### Username and password: `tetron-user.txt`

```
printf '%s\n' 'alice:MyPassword' > $B/tetron-user.txt
```

One line `NAME:PASSWORD`. NAME: lowercase letter first, then `a-z 0-9 _ -`. To keep the plain password off the card, give a hash instead: `echo "alice:$(openssl passwd -6)"`. The user has sudo and becomes the tetron operator. Without this file: user `tetronos`, password `tetronos`, a new password required at the first login.

### Name and ssh key: `tetron-hostname.txt`, `tetron-ssh-key.pub`

```
echo kitchen-pi > $B/tetron-hostname.txt
cp ~/.ssh/id_ed25519.pub $B/tetron-ssh-key.pub
```

Without a name the Pi calls itself `tetron-XXXX` (last 4 hex digits of its serial number), so several Pis do not clash. The name is what `tetron status` shows on other nodes and what mDNS announces (`kitchen-pi.local`). The keys are added for the user above.

## 4. Unmount and boot

```
sync
udisksctl unmount -b /dev/sdX1
udisksctl unmount -b /dev/sdX2
```

Insert the card in the Pi, plug in Ethernet and/or rely on the Wi-Fi from step 3, then power. A screen, keyboard and mouse are optional. First boot grows the root file system to the whole card and reboots once. About two minutes later the Pi is on your tetron network. With a screen: TetronOS login on tty1 (VTium, mouse works); log in and run `tetron-wm` there.

## 5. Find it and sign on over tetron

On any node of the same tetron network:

```
tetron status
```

The Pi shows as `member` with its hostname and mesh IP (for example `tetron-3f2a  10.77.0.113  direct`). Then:

```
ssh alice@10.77.0.113
```

With the user from `tetron-user.txt`. Default `tetronos`/`tetronos`: the first login requires a new password (also with an ssh key). On the same LAN, `ssh alice@HOSTNAME.local` works too.

On the Pi, check the join:

```
tetron status
journalctl -b -u tetronos-rpi-bootfs-setup -u tetronos-firstboot
```

Expect `invite: taken from the boot partition` and `join: ok`. On `join: failed` (the pending invite is deleted either way): fix the network (`nmcli device`), then join by hand, pasting the invite line and pressing Enter:

```
tetron join -
```

## 6. Run tetron-wm remotely

```
ssh -t alice@10.77.0.113 tetron-wm
```

tetron-wm runs in the ssh terminal. Images and video need a local terminal with Kitty graphics (kitty, Ghostty, WezTerm, tetron-wm itself); otherwise text cells are used. Quit tetron-wm and the session ends. To keep it running after disconnect, start it inside `tmux` or `screen` if installed.

## Troubleshooting

- Pi not in `tetron status`: no network or no invite. On the same LAN find it with `ping tetron-XXXX.local` or in the router's DHCP list, then ssh to that address. With a screen: log in on tty1.
- No network: `nmcli device`, `journalctl -b -u NetworkManager`, `cat /etc/netplan/*.yaml` (Wi-Fi config from cloud-init), `rfkill list` (soft-blocked means no `regulatory-domain`).
- User, hostname, keys, invite: `journalctl -u tetronos-rpi-bootfs-setup` (needs a login; with a screen log in on tty1).
- Errors this boot: `journalctl -b -p err`, `systemctl --failed`.
- Image version: `cat /etc/tetronos-rpi-release`.
