# TetronOS for the Raspberry Pi

A bootable TetronOS Server image for the Raspberry Pi 5 (and other 64-bit Pis Raspberry Pi OS supports): Raspberry Pi OS Lite arm64 (Debian 13 trixie) with the TetronOS Server edition installed on top. You get the VTium console on the screen, tetron-wm, the tetron mesh daemon, tetron-tui and ssh. Status: first version, not yet tested on hardware.

The x86 TetronOS (live ISO and installer) is built in [tetron-os](https://github.com/tetronos/tetron-os). This repository makes the Pi image from the same packages, which come from the [tetronos apt repository](https://tetronos.github.io/apt/) (arm64 builds of tetron, tetron-wm, tetron-tui and the TetronOS configuration packages), plus three packages built here: VTium and kmscon for arm64, and `tetronos-rpi-server`.

## What is different from the x86 Server edition

| | x86 TetronOS Server | Raspberry Pi image |
|---|---|---|
| Base | Debian 13, live ISO | Raspberry Pi OS Lite arm64 (Debian 13 based), Raspberry Pi kernel and firmware |
| Install | boot the ISO, run the installer | flash the image to a card, boot |
| First user | made by the installer | `tetronos`, password `tetronos`, which must be changed at the first login (the x86 live user's name; `tetron` is the daemon's group) |
| ssh | on | on (log in as `tetronos` with the password, then change it) |
| Meta package | `tetronos-server` | `tetronos-rpi-server`: the same set without `tetronos-install` and the x86 Wi-Fi firmware; it provides `tetronos-core` and `tetronos-server`, so packages that depend on them install |
| Join a mesh at first boot | invite given to the installer | save the invite key as `tetron-invite.txt` on the boot partition before the first boot |

Raspberry Pi OS's own pieces stay: its kernel, firmware and boot loader, `raspi-config`, cloud-init (Raspberry Pi Imager's OS customisation for Wi-Fi, keyboard, ssh keys and an extra user works), and the root file system grows to the whole card on the first boot.

## Use the image

Full steps, Wi-Fi and joining a tetron network: [docs/HOWTO_TetronOS_raspberrypi_flash_wifi_join_tetron_network.md](docs/HOWTO_TetronOS_raspberrypi_flash_wifi_join_tetron_network.md).

1. Write `tetronos-rpi-server-YYYYMMDD-HHMM-REV-arm64.img.xz` to a microSD card (16 GB or more) with Raspberry Pi Imager ("Use custom"), or with `xzcat IMAGE.img.xz | sudo dd of=/dev/sdX bs=4M conv=fsync status=progress` on Linux (check `/dev/sdX` with `lsblk` first: dd overwrites the whole device).
2. Optional, before the first boot, on the card's boot partition (FAT, readable from any computer): `tetron-invite.txt` with a tetron invite key, to join that mesh on the first boot; `tetron-user.txt` with `NAME:PASSWORD` for your own user; Wi-Fi in `network-config` (remove the `#`s, fill in country, SSID, password); `tetron-hostname.txt` with a name (default `tetron-XXXX` from the serial number); `tetron-ssh-key.pub` with ssh public keys for that user. Each is applied at boot and deleted from the card (network-config stays). No screen needed: sign on over the tetron network and run `ssh -t NAME@MESH-IP tetron-wm`.
3. Put the card in the Pi, connect Ethernet and/or Wi-Fi (skip Raspberry Pi Imager's OS customisation: its user settings replace `tetronos`), a screen and a keyboard if you want the console, and power it on. The first boot resizes the file system and reboots once.
4. Log in with your user, or `tetronos` / `tetronos` (a new password is then required), on the screen or over ssh: `tetron status` on another node shows the Pi's name and mesh address.

## Build the image

On an x86_64 Debian or Ubuntu machine with Docker and sudo:

```sh
sudo apt install qemu-user-static binfmt-support parted xz-utils dosfstools e2fsprogs
git clone https://github.com/tetronos/tetron-os ../tetron-os   # the VTium and kmscon build scripts
packages/build-source-arm64.sh kmscon      # about 30 minutes under emulation
packages/build-source-arm64.sh vtium       # an hour or more under emulation
packages/build-meta.sh
sudo image/build-image.sh                  # about 15 minutes, needs network
sudo image/smoke-qemu.sh out/tetronos-rpi-server-*-arm64.img.xz   # boots a copy in QEMU, 10 to 20 minutes
```

The arm64 programs run through QEMU user emulation, so no arm64 machine is needed. The VTium and kmscon builds need `packaging/*/build-in-container.sh` from tetron-os with architecture support (branch `feat/arm64-console-packages` until it is merged). Results are cached in `cache/` and the image goes to `out/`, both ignored by git. The base image is pinned in `image/base.conf`.

`image/smoke-qemu.sh` boots a copy of the image in QEMU's arm64 virtual machine (with Debian's generic arm64 kernel, as the Pi kernel needs Pi hardware) and checks over ssh what does not need Pi hardware: tetron answers, the first boot made `tetronos` the operator, ssh runs, the password must be changed, the programs start.

## Layout

- `image/base.conf`: the Raspberry Pi OS Lite image, URL and SHA-256.
- `image/build-image.sh`: unpacks the base, installs TetronOS in a chroot, sets the user, host name and services, compresses.
- `image/smoke-qemu.sh`: full-system boot test in QEMU.
- `packages/build-source-arm64.sh`: VTium and kmscon for arm64, from tetron-os's build scripts.
- `packages/tetronos-rpi-server/`, `packages/build-meta.sh`: the Pi meta and configuration package.

## Licence

MIT, as tetron-os. Raspberry Pi OS and its packages keep their own licences. Raspberry Pi is a trademark of Raspberry Pi Ltd; this project is not affiliated with it.
