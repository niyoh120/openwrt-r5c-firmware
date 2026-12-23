#!/usr/bin/env bash
# build.sh — build a flashable OpenWrt image for NanoPi R5C via ImageBuilder.
#
# Public mode only: everything comes from this repo + public GitHub Releases.
# Private config (/etc/config/*, secrets) is NOT embedded; restore it after
# flashing with `sysupgrade -r <config-archive>`.
#
# Prereq: ./fetch.sh must have populated packages-local/ and files/usr/{bin,share}/oxidns
# Env overrides: IMAGE (imagebuilder tag), ROOTFS_PARTSIZE, PROFILE
set -eu
cd "$(dirname "$0")"
PROFILE="${PROFILE:-friendlyarm_nanopi-r5c}"
IMAGE="${IMAGE:-openwrt/imagebuilder:rockchip-armv8-25.12.6}"
ROOTFS_PARTSIZE="${ROOTFS_PARTSIZE:-1024}"

# ---- package list: repo baseline + apks from packages-local/ -----------------
PKGS=$(grep -vE '^\s*(#|$)' packages.txt)
for p in sing-box easytier-noweb luci-app-easytier luci-i18n-easytier-zh-cn; do
  echo "$PKGS" | grep -qx "$p" || PKGS="$PKGS
$p"
done
PACKAGES=$(echo "$PKGS" | tr '\n' ' ')

[ -n "$(ls keys-custom/*.pem 2>/dev/null)" ] || { echo "!!! keys-custom/*.pem missing"; exit 1; }
[ -n "$(ls packages-local/*.apk 2>/dev/null)" ] || { echo "!!! packages-local/*.apk missing — run ./fetch.sh first"; exit 1; }
[ -f files/usr/bin/oxidns ] || { echo "!!! files/usr/bin/oxidns missing — run ./fetch.sh first"; exit 1; }

echo ">>> building: $(date) — $(echo "$PACKAGES" | wc -w) packages, profile=$PROFILE, rootfs=${ROOTFS_PARTSIZE}MiB"
docker run --rm --user 0:0 \
  -v "$PWD/bin:/builder/bin" \
  -v "$PWD/dl:/builder/dl" \
  -v "$PWD/files:/builder/files" \
  -v "$PWD/keys-custom:/builder/keys-custom" \
  -v "$PWD/repositories:/builder/repositories" \
  -v "$PWD/packages-local:/builder/packages" \
  "$IMAGE" \
  sh -c "./setup.sh >/dev/null 2>&1; cp /builder/keys-custom/*.pem keys/; rm -f /builder/packages/packages.adb; make image PROFILE=$PROFILE PACKAGES='$PACKAGES' FILES=files/ ROOTFS_PARTSIZE=$ROOTFS_PARTSIZE" \
  > build.log 2>&1 || { grep -E 'ERROR|error:|unable to select|\*\*\*' build.log | head -n 20; echo "!!! build failed, see build.log"; exit 1; }

echo ">>> done: $(date)"
ls -la bin/targets/rockchip/armv8/*squashfs-sysupgrade.img.gz
