#!/bin/sh
# OpenWrt-R5C local backup script (config archive + full bootable SD image)
# Usage:
#   openwrt-backup.sh config   - daily sysupgrade -b -k + partition table (keep 30)
#   openwrt-backup.sh img      - weekly bootable 1088 MiB .img.gz with p3 stripped (keep 4)
#   openwrt-backup.sh all      - run both

set -eu

DATA_DIR="/mnt/data"
CONF_DIR="${DATA_DIR}/backup/config"
IMG_DIR="${DATA_DIR}/backup/img"
KEEP_CONF=30
KEEP_IMG=4
DATE="$(date +%Y%m%d-%H%M%S)"
HOST="$(uci -q get system.@system[0].hostname || hostname)"

log() {
    logger -t openwrt-backup "$*"
    printf '%s %s\n' "$(date '+%F %T')" "$*"
}

check_mount() {
    if ! grep -q " ${DATA_DIR} " /proc/mounts; then
        log "ERROR: ${DATA_DIR} is not mounted, aborting."
        exit 1
    fi
    mkdir -p "${CONF_DIR}" "${IMG_DIR}"
}

backup_config() {
    local out="${CONF_DIR}/${HOST}-config-${DATE}.tar.gz"
    local tmp="${out}.tmp"
    log "Starting config backup -> ${out}"
    sysupgrade -b "${tmp}"
    mv "${tmp}" "${out}"
    sfdisk -d /dev/mmcblk0 > "${DATA_DIR}/backup/partition-table.txt"
    apk list --installed > "${CONF_DIR}/installed-packages.txt"
    # Rotate: keep newest KEEP_CONF archives
    ls -1t "${CONF_DIR}/${HOST}-config-"*.tar.gz 2>/dev/null | awk "NR>${KEEP_CONF}" | while IFS= read -r old; do
        rm -f "${old}"
    done
    log "Config backup done: $(ls -lh "${out}" | awk '{print $5}')"
}

backup_img() {
    # Capture sectors 0..2228223 (1088 MiB: MBR + bootloader + p1 + p2)
    # Strip p3 MBR entry from the image stream (offset 478..493, 16 zero bytes) so
    # flashing onto any smaller SD card (>=2GB) has a clean p1+p2 partition table.
    local out="${IMG_DIR}/${HOST}-sd-${DATE}.img.gz"
    local tmp="${out}.tmp"
    local hdr="/tmp/openwrt-backup-mbr.bin"
    log "Starting bootable image backup (1088 MiB) -> ${out}"
    sync
    # Prepare clean first 4 MiB with p3 MBR entry (bytes 478..493) zeroed
    dd if=/dev/mmcblk0 of="${hdr}" bs=4M count=1 2>/dev/null
    dd if=/dev/zero of="${hdr}" bs=1 seek=478 count=16 conv=notrunc 2>/dev/null
    {
        cat "${hdr}"
        dd if=/dev/mmcblk0 bs=4M skip=1 count=271 2>/dev/null
    } | gzip -1 > "${tmp}"
    rm -f "${hdr}"
    mv "${tmp}" "${out}"
    # Rotate: keep newest KEEP_IMG images
    ls -1t "${IMG_DIR}/${HOST}-sd-"*.img.gz 2>/dev/null | awk "NR>${KEEP_IMG}" | while IFS= read -r old; do
        rm -f "${old}"
    done
    log "Image backup done: $(ls -lh "${out}" | awk '{print $5}')"
}

check_mount
case "${1:-config}" in
    config) backup_config ;;
    img)    backup_img ;;
    all)    backup_config; backup_img ;;
    *)      echo "Usage: $0 {config|img|all}" >&2; exit 2 ;;
esac
