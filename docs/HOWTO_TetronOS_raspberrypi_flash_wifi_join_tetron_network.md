# HOWTO: TetronOS on a Raspberry Pi, from download to your tetron network

Covers the Server image (`tetronos-rpi-server-*-arm64.img.xz`) on a Raspberry Pi 5 (also Pi 4/400/500, arm64). Steps run on a Linux machine with an SD card reader.

Needs: microSD card of 16 GB or more, Pi power supply, Ethernet or Wi-Fi, a tetron network you coordinate (for the invite).

## 1. Download and check

```
sha256sum -c tetronos-rpi-server-YYYYMMDD-arm64.img.xz.sha256
```

Must print `OK`.

## 2. Write the card

Find the card. Writing to the wrong device destroys it.

```
lsblk -o NAME,SIZE,TRAN,MOUNTPOINTS
```

Unmount its partitions if mounted, then write (replace `sdX`, often `mmcblk0`):

```
xzcat tetronos-rpi-server-YYYYMMDD-arm64.img.xz | sudo dd of=/dev/sdX bs=4M conv=fsync status=progress
sync
```

Raspberry Pi Imager also works: "Choose OS", "Use custom", pick the `.img.xz`. When Imager asks about OS customisation, answer **No**: its user settings replace the image's `tetronos` user. Set Wi-Fi with step 4 instead.

Remove and reinsert the card. Its boot partition mounts as `bootfs` (here `/media/$USER/bootfs`). The steps below edit files on it.

## 3. Invite (join on first boot)

On any machine already on the tetron network, as its coordinator:

```
tetron invite NETWORK create
```

Save the one-line invite key on the boot partition:

```
printf '%s\n' 'INVITE-KEY' > /media/$USER/bootfs/tetron-invite.txt
```

On first boot the key moves to `/etc/tetron/pending-invite` (root only), the file on the boot partition is deleted, and the Pi joins. Without this file the Pi boots fine and can join later (step 7).

## 4. Wi-Fi (optional, skip for Ethernet)

Edit `/media/$USER/bootfs/network-config`. It is netplan v2 YAML read by cloud-init. Spaces only, no tabs. Replace the file contents with:

```
network:
  version: 2
  ethernets:
    eth0:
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

- `regulatory-domain`: your two-letter country code. Without it Wi-Fi stays blocked (rfkill).
- Hidden network: add `hidden: true` under the SSID.
- Several networks: add more SSIDs under `access-points`.
- Applied on the first boot only. The password ends up in `/etc/netplan/` on the Pi (root only); it stays readable in `network-config` on the card, so delete it there after first boot if that matters.

Wi-Fi after first boot instead:

```
sudo nmcli device wifi connect "MySSID" password "MyPassword"
```

## 5. Unmount and boot

```
sync
udisksctl unmount -b /dev/sdX1
udisksctl unmount -b /dev/sdX2
```

Insert the card in the Pi, connect HDMI (port next to the power connector), keyboard, Ethernet if used, then power. First boot grows the root file system to the whole card and reboots once (about a minute). Then the VTium console shows the TetronOS login on tty1.

## 6. Log in

Console or ssh (hostname `tetron`, mDNS):

```
ssh tetronos@tetron.local
```

User `tetronos`, password `tetronos`. A new password is required on first login. ssh is on by default.

## 7. Check it joined

```
tetron status
journalctl -b -u tetronos-rpi-invite-import -u tetronos-firstboot
```

Expect `invite: taken from the boot partition` and `join: ok`. The Pi now has a mesh address on your tetron network and shows up for the other nodes.

`join: failed`: the pending invite is deleted either way. Check network (`nmcli device`, `ip addr`), then join by hand:

```
tetron join -
```

Paste the invite line and press Enter (keeps it out of shell history).

## Troubleshooting

- No network: `nmcli device`, `journalctl -b -u NetworkManager`, `cat /etc/netplan/*.yaml` (Wi-Fi config from cloud-init), `rfkill list` (soft-blocked means no `regulatory-domain`).
- `tetron.local` does not resolve: use the IP from the router, or `ip -4 addr` on the Pi console.
- Errors this boot: `journalctl -b -p err`, `systemctl --failed`.
- Image version: `cat /etc/tetronos-rpi-release`.
