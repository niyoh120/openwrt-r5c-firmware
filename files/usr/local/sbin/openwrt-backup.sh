#!/bin/sh
# OpenWrt-R5C config backup: sysupgrade -b archive -> local p3 + WebDAV
#
# Firmware is rebuilt from the openwrt-r5c-firmware repo, so only
# configuration is backed up here. Restore: flash image, then
#   sysupgrade -r /mnt/data/backup/config/<latest>.tar.gz && reboot
#
# Usage:
#   openwrt-backup.sh          archive to /mnt/data + upload to WebDAV
#   openwrt-backup.sh local    archive to /mnt/data only
#   openwrt-backup.sh upload   re-upload newest local archive + packages list
#   openwrt-backup.sh verify   gzip -t every local archive, compare cloud listing

set -eu

DATA_DIR="/mnt/data"
BASE_DIR="${DATA_DIR}/backup"
CONF_DIR="${BASE_DIR}/config"
KEEP_LOCAL=30
KEEP_CLOUD=10
DATE="$(date +%Y%m%d-%H%M%S)"
HOST="$(uci -q get system.@system[0].hostname || hostname)"

# Site-specific values live in /etc/openwrt-backup.conf (kept out of the public repo):
#   WEBDAV_BASE=https://<your-webdav-host>/dav
#   WEBDAV_USER=<user>
#   CLOUD_ROOT=<WEBDAV_BASE>/backup/openwrt/config   (optional override)
#   PASS_FILE=/root/.secrets/<pass-file>               (optional override)
# Without WEBDAV_BASE the script runs local-only.
CONF_FILE="${CONF_FILE:-/etc/openwrt-backup.conf}"
# shellcheck disable=SC1090
[ -r "${CONF_FILE}" ] && . "${CONF_FILE}"
WEBDAV_BASE="${WEBDAV_BASE:-}"
CLOUD_ROOT="${CLOUD_ROOT:-${WEBDAV_BASE}/backup/openwrt/config}"
WEBDAV_USER="${WEBDAV_USER:-}"
PASS_FILE="${PASS_FILE:-/root/.secrets/openlist-webdav.pass}"

log() {
    logger -t openwrt-backup "$*"
    printf '%s %s\n' "$(date '+%F %T')" "$*"
}

check_mount() {
    if ! grep -q " ${DATA_DIR} " /proc/mounts; then
        log "ERROR: ${DATA_DIR} is not mounted, aborting."
        exit 1
    fi
    mkdir -p "${CONF_DIR}"
}

# curl with WebDAV basic auth from the password file
dav() {
    [ -r "${PASS_FILE}" ] || { log "ERROR: ${PASS_FILE} missing, cannot reach WebDAV"; return 2; }
    curl -sS --max-time 120 --user "${WEBDAV_USER}:$(cat "${PASS_FILE}")" "$@"
}

backup_config() {
    local out="${CONF_DIR}/${HOST}-config-${DATE}.tar.gz"
    local tmp="${out}.tmp"
    log "Archiving config -> ${out}"
    sysupgrade -b "${tmp}"
    mv "${tmp}" "${out}"
    sfdisk -d /dev/mmcblk0 > "${BASE_DIR}/partition-table.txt"
    apk list --installed > "${CONF_DIR}/installed-packages.txt"
    # Rotate local
    ls -1t "${CONF_DIR}/${HOST}-config-"*.tar.gz 2>/dev/null \
        | awk -v k="${KEEP_LOCAL}" 'NR>k' | while IFS= read -r old; do rm -f "${old}"; done
    log "Local archive done: $(ls -lh "${out}" | awk '{print $5}'), $(tar -tzf "${out}" | wc -l) files"
}

upload_one() {
    local f="$1" name; name="$(basename "$f")"
    local code
    code=$(dav -T "${f}" -o /dev/null -w '%{http_code}' --noproxy '*' "${CLOUD_ROOT}/${name}") || { log "ERROR: upload ${name} failed"; return 1; }
    [ "${code}" = "201" ] || [ "${code}" = "204" ] || { log "ERROR: upload ${name} -> HTTP ${code}"; return 1; }
    log "Uploaded ${name} ($(ls -lh "${f}" | awk '{print $5}') -> ${code})"
}

upload_config() {
    [ -n "${WEBDAV_BASE}" ] || { log "WebDAV not configured (${CONF_FILE}), skipping upload"; return 0; }
    local newest
    newest="$(ls -1t "${CONF_DIR}/${HOST}-config-"*.tar.gz 2>/dev/null | head -n 1)"
    [ -n "${newest}" ] || { log "ERROR: no local archive to upload"; return 1; }
    upload_one "${newest}"
    upload_one "${CONF_DIR}/installed-packages.txt"
    upload_one "${BASE_DIR}/partition-table.txt"
    rotate_cloud
}

# Some WebDAV servers (AList and OpenList) return an upper-case D: namespace; normalise before parsing.
rotate_cloud() {
    local names
    names="$(dav -X PROPFIND -H 'Depth: 1' "${CLOUD_ROOT}/" 2>/dev/null \
        | tr '<' '\n' | sed -n 's/^[Dd]:displayname>//p' | sed 's#</[Dd]:displayname>##' \
        | grep -E "^${HOST}-config-.*\.tar\.gz$" | sort -r)"
    [ -n "${names}" ] || return 0
    echo "${names}" | awk -v k="${KEEP_CLOUD}" 'NR>k' | while IFS= read -r old; do
        dav -X DELETE -o /dev/null -w '%{http_code}' --noproxy '*' "${CLOUD_ROOT}/${old}" >/dev/null \
            && log "Cloud rotated out: ${old}" || log "WARN: could not delete ${old}"
    done
}

verify_archives() {
    local f bad=0
    for f in "${CONF_DIR}/${HOST}-config-"*.tar.gz; do
        [ -f "$f" ] || continue
        gzip -t "$f" 2>/dev/null || { log "CORRUPT: $f"; bad=1; }
    done
    [ "${bad}" = 0 ] && log "All local archives pass gzip -t" || exit 1
    local newest; newest="$(ls -1t "${CONF_DIR}/${HOST}-config-"*.tar.gz | head -n 1)"
    log "Newest: $(basename "$newest") $(ls -l "$newest" | awk "{print \$5}") bytes"
    [ -n "${WEBDAV_BASE}" ] || return 0
    dav -X PROPFIND -H 'Depth: 1' "${CLOUD_ROOT}/" 2>/dev/null \
        | tr '<' '\n' | sed -n 's/^[Dd]:displayname>//p' | sed 's#</[Dd]:displayname>##' \
        | grep -E '\.tar\.gz$' | sort -r | head -n 3 | sed 's/^/  cloud: /'
}

case "${1:-all}" in
    all)    check_mount; backup_config; upload_config ;;
    local)  check_mount; backup_config ;;
    upload) check_mount; upload_config ;;
    verify) check_mount; verify_archives ;;
    *)      echo "Usage: $0 {all|local|upload|verify}" >&2; exit 2 ;;
esac
