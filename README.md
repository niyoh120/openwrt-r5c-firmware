# openwrt-r5c-firmware

Reproducible OpenWrt 25.12.6 firmware for NanoPi R5C, built with the official
`openwrt/imagebuilder` Docker image. Every package is pulled from a public feed or
GitHub Release at build time — no binaries live in this repo.

**Private config is deliberately excluded.** After flashing, restore it with
`sysupgrade -r <config-archive.tar.gz>` (produced by `openwrt-backup.sh config` on
the router).

## What's in the image

- 277 packages from the USTC mirror of OpenWrt 25.12.6 (`repositories`)
- Custom feeds: momo (`momomomo.pages.dev`), luci-theme-vantage (`anothadev.github.io`)
- GitHub Release packages, fetched + SHA256-verified by `fetch.sh`:
  - sing-box 1.14.10 (`SagerNet/sing-box`)
  - easytier 2.6.4 + luci-app-easytier (`EasyTier/luci-app-easytier`)
  - luci-app-oxidns 0.1.5 + zh-cn i18n (`svenshi/luci-app-oxidns`) — apk v2, unpacked into `files/`
  - OxiDNS core 1.7.1 full + WebUI (`svenshi/oxidns`)
- `files/usr/local/sbin/openwrt-backup.sh`, `/etc/init.d/oxidns`, `/etc/sysupgrade.conf`

Partition layout: kernel 16 MiB + rootfs 1024 MiB (squashfs). MBR disk-id `0x5452574f`.

## Build

```sh
./fetch.sh        # download + verify all release assets
./build.sh        # ~2 min with docker; output in bin/targets/rockchip/armv8/
```

Or push to `main` / trigger the workflow manually — the image lands as a workflow
artifact (90 days) and on GitHub Releases when a tag is pushed.

## Flash & restore

```sh
# 1. flash (from any Linux box)
gunzip -c openwrt-25.12.6-rockchip-armv8-friendlyarm_nanopi-r5c-squashfs-sysupgrade.img.gz \
  | dd of=/dev/sdX bs=4M conv=fsync

# 2. boot, then restore private config from the backup archive
sysupgrade -r /mnt/data/backup/config/<latest>.tar.gz
reboot
```

## Update a pinned version

Edit the `*_TAG` variables at the top of `fetch.sh`, commit, push.

## Layout

```
packages.txt       apk names from feeds (baseline)
repositories       apk feed URLs
keys-custom/       apk public keys for the custom feeds
files/             static files baked into the image (no secrets)
fetch.sh           downloads release assets, verifies SHA256, stages packages-local/ + files/
build.sh           runs imagebuilder
.github/workflows/build.yml
```
