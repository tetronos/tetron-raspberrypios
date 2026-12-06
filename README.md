# TetronOS for the Raspberry Pi

A bootable TetronOS Server image for the Raspberry Pi 5 (and other 64-bit Pis Raspberry Pi OS supports): Raspberry Pi OS Lite arm64 (Debian 13 trixie) with the TetronOS Server edition installed on top. You get the VTium console on the screen, tetron-wm, the tetron mesh daemon, tetron-tui and ssh. Write your user, Wi-Fi and a tetron invite into `tetron-setup.txt` on the card and the Pi joins your mesh with no screen attached; with a screen, a setup screen asks instead.

Web page: <https://tetronos.github.io/tetron-raspberrypios/>. Download: [releases](https://github.com/tetronos/tetron-raspberrypios/releases/latest).

Status: beta. Tested on a Raspberry Pi 5 (headless, over Wi-Fi: set up from `tetron-setup.txt`, joined a tetron network, ssh and tetron-wm over the mesh) and in QEMU's arm64 machine (all setup paths). Other 64-bit Pis are untested.

The x86 TetronOS (live ISO and installer) is built in [tetron-os](https://github.com/tetronos/tetron-os). This repository makes the Pi image from the same packages, which come from the [tetronos apt repository](https://tetronos.github.io/apt/) (arm64 builds of tetron, tetron-wm, tetron-tui and the TetronOS configuration packages), plus three packages built here: VTium and kmscon for arm64, and `tetronos-rpi-server`.

## What is different from the x86 Server edition

| | x86 TetronOS Server | Raspberry Pi image |
|---|---|---|
| Base | Debian 13, live ISO | Raspberry Pi OS Lite arm64 (Debian 13 based), Raspberry Pi kernel and firmware |
| Install | boot the ISO, run the installer | flash the image to a card, boot |
| First user | made by the installer | from `tetron-setup.txt` on the boot partition or the setup screen on tty3; otherwise `tetronos` / `tetronos`, changed at the first login (`tetron` is the daemon's group) |
| ssh | on | on; `ssh-password=no` in `tetron-setup.txt` for keys only |
| Meta package | `tetronos-server` | `tetronos-rpi-server`: the same set without `tetronos-install` and the x86 Wi-Fi firmware; it provides `tetronos-core` and `tetronos-server`, so packages that depend on them install |
| Join a mesh at first boot | invite given to the installer | `invite=` in `tetron-setup.txt`, or typed into the setup screen |

Raspberry Pi OS's own pieces stay: its kernel, firmware and boot loader, `raspi-config`, cloud-init (`network-config` on the boot partition for unusual networks; Raspberry Pi Imager's OS customisation is not supported: it replaces the first user), and the root file system grows to the whole card on the first boot.

## Use the image

Full steps: [docs/HOWTO_TetronOS_raspberrypi_flash_wifi_join_tetron_network.md](docs/HOWTO_TetronOS_raspberrypi_flash_wifi_join_tetron_network.md).

1. Write `tetronos-rpi-server-YYYYMMDD-HHMM-REV-arm64.img.xz` to a microSD card (16 GB or more) with `xzcat IMAGE.img.xz | sudo dd of=/dev/sdX bs=4M conv=fsync status=progress` (check `/dev/sdX` with `lsblk` first), or Raspberry Pi Imager ("Use custom", no OS customisation).
2. Without a screen: fill in `tetron-setup.txt` on the card's boot partition (user and password, hostname, keyboard, time zone, locale, Wi-Fi, tetron invite, ssh keys). Applied on the first boot, then deleted; the result is in `tetron-setup-report.txt` there.
3. With a screen and keyboard: just boot; when no user was set, a setup screen on tty3 (the screen shows it; Ctrl+Alt+F1 is a plain login for rescue) asks for the same and joins.
4. Boot. Defaults: keyboard `us`, time zone `UTC`, locale `en_US.UTF-8`, hostname `tetronos-XXXX`, ssh on, user `tetronos` / `tetronos` (new password at first login) when none was set.
5. On another node: `tetron status` shows the Pi; `ssh -t USER@ADDRESS tetron-wm`.

## Default logins

Every TetronOS flavor starts with the same login: user `tetronos`, password `tetronos`. Change it on any machine others can reach.

| Flavor | User | Password | Host name | Note |
|---|---|---|---|---|
| TetronOS live ISO (Debian: Server and Desktop) | `tetronos` | `tetronos` | `tetronos` | ssh takes passwords only after the default password is changed |
| TetronOS installed (Debian) | the user you make in the installer | the one you set | `tetronos-XXXX` (four random hex digits), or the one you set | no default user or password |
| TetronOS NixOS live ISO | `tetronos` | `tetronos` | `tetronos` | ssh takes passwords only after the default password is changed |
| TetronOS NixOS installed | `user.name` in install.json | `user.hashedPassword` in install.json | `hostname` in install.json | no default user or password |
| TetronOS for Raspberry Pi | `tetronos`, unless `tetron-setup.txt` or the setup screen set another | `tetronos`, a new one is required at the first login | `tetronos-XXXX`, from the serial number | ssh is on (the only way in without a screen) |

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

`image/smoke-qemu.sh` boots a copy of the image in QEMU's arm64 virtual machine (with Debian's generic arm64 kernel, as the Pi kernel needs Pi hardware) and checks over ssh what does not need Pi hardware: the services, the user and operator, ssh, the programs, and with its options the `tetron-user.txt`, `tetron-setup.txt` and setup screen paths (the setup screen is typed into through QEMU's monitor). With `INVITE=FILE` for a test network the build machine is on, it also checks the join and ssh over the mesh. See the comments at the top of the script.

## Layout

- `image/base.conf`: the Raspberry Pi OS Lite image, URL and SHA-256.
- `image/build-image.sh`: unpacks the base, installs TetronOS in a chroot, sets the user, host name and services, compresses.
- `image/smoke-qemu.sh`: full-system boot test in QEMU: default, `tetron-user.txt`, `tetron-setup.txt` and setup screen (typed through QEMU) paths, join and ssh over tetron.
- `packages/tetronos-rpi-server/files/usr/lib/tetronos/rpi-setup-lib.sh`: the settings code shared by the boot partition setup and the setup screen.
- `packages/build-source-arm64.sh`: VTium and kmscon for arm64, from tetron-os's build scripts.
- `packages/tetronos-rpi-server/`, `packages/build-meta.sh`: the Pi meta and configuration package.
- `docs/index.html`: the web page; `docs/HOWTO_*.md`: the full walkthrough.

## Licence

MIT, as tetron-os. Raspberry Pi OS and its packages keep their own licences. Raspberry Pi is a trademark of Raspberry Pi Ltd; this project is not affiliated with it.
