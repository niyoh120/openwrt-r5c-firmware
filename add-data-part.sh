#!/usr/bin/env bash
# add-data-part.sh — append an empty exFAT backup partition (label BACKUP) to the
# ImageBuilder's sysupgrade image and register it in the MBR as p3.
#
# Why: the stock image has p1 (kernel) + p2 (rootfs) only. p3 is where
# 99-restore-from-data looks for config.tar.gz on first boot, and where
# /mnt/data lives afterwards. Baking it in means a freshly flashed card is
# complete — no partitioning step on the PC.
#
# p3 starts at sector 4194304 (2 GiB), leaving ~1 GiB of headroom after p2 so
# a future release with a larger rootfs still fits without moving p3.
# Size is DATA_SIZE_MIB (default 256); grow it later with sfdisk + tune.exfat.
#
# Usage: ./add-data-part.sh <in.img.gz> <out.img.gz> [DATA_SIZE_MIB]
set -eu

IN="${1:?input image}"
OUT="${2:?output image}"
DATA_MIB="${3:-256}"

P3_START=4194304                       # sectors, 2 GiB
P3_SECTORS=$(( DATA_MIB * 1024 * 1024 / 512 ))
WORK="$(mktemp -d /tmp/addp3.XXXXXX)"
trap 'rm -rf "$WORK"' EXIT

log() { printf '>>> %s\n' "$*"; }

log "unpacking $(basename "$IN")"
# ImageBuilder's .img.gz carries trailing padding; gunzip warns (exit 2) but the
# output is complete. Validate by size instead of exit code.
gunzip -c "$IN" > "$WORK/base.img" 2>/dev/null || true
BASE_BYTES=$(stat -c %s "$WORK/base.img")
[ "$BASE_BYTES" -gt 0 ] || { echo "!!! gunzip produced nothing"; exit 1; }
BASE_SECTORS=$(( BASE_BYTES / 512 ))
[ $(( BASE_BYTES % 512 )) -eq 0 ] || { echo "!!! image not sector-aligned"; exit 1; }
[ "$BASE_SECTORS" -le "$P3_START" ] || { echo "!!! base image ($BASE_SECTORS sectors) overlaps p3 start ($P3_START)"; exit 1; }
log "base: $BASE_SECTORS sectors ($(( BASE_SECTORS / 2048 )) MiB)"

log "building ${DATA_MIB} MiB exFAT image (label BACKUP)"
docker run --rm -v "$WORK:/w" alpine:3.20 sh -c '
  apk add -q exfatprogs >/dev/null
  dd if=/dev/zero of=/w/p3.img bs=1M count='"$DATA_MIB"' status=none
  mkfs.exfat -L BACKUP /w/p3.img >/dev/null
'
P3_BYTES=$(stat -c %s "$WORK/p3.img")
[ "$P3_BYTES" -eq $(( P3_SECTORS * 512 )) ] || { echo "!!! p3 image size mismatch"; exit 1; }

log "assembling: base + zero gap + p3"
: > "$WORK/full.img"
cat "$WORK/base.img" >> "$WORK/full.img"
# zero-fill from end of base to p3 start
dd if=/dev/zero bs=512 seek="$BASE_SECTORS" count=$(( P3_START - BASE_SECTORS )) of="$WORK/full.img" status=none
cat "$WORK/p3.img" >> "$WORK/full.img"
TOTAL=$(( P3_START + P3_SECTORS ))
ACTUAL=$(stat -c %s "$WORK/full.img")
[ "$ACTUAL" -eq $(( TOTAL * 512 )) ] || { echo "!!! assembled size $ACTUAL != $(( TOTAL * 512 ))"; exit 1; }

log "writing p3 into MBR (start=$P3_START size=$P3_SECTORS type=7)"
sfdisk --force --no-reread "$WORK/full.img" <<EOF >/dev/null
label: dos
label-id: 0x5452574f
unit: sectors
${WORK}/full.img1 : start=      65536, size=      32768, type=83, bootable
${WORK}/full.img2 : start=     131072, size=    2097152, type=83
${WORK}/full.img3 : start=    $P3_START, size=$P3_SECTORS, type=7
EOF

log "verifying"
sfdisk -d "$WORK/full.img" | grep -E 'label-id|p[123] :' | sed 's/^/    /'
# p3 boot sector must carry the EXFAT signature
dd if="$WORK/full.img" bs=8 skip=$(( P3_START * 512 / 8 + 0 )) count=1 2>/dev/null | head -c 8 | grep -q EXFAT \
  || { echo "!!! p3 EXFAT signature missing"; exit 1; }
# kernel cmdline must still reference the original PARTUUID
grep -a -o 'PARTUUID=5452574f-02' "$WORK/full.img" | head -n 1 | sed 's/^/    cmdline ok: /'

mkdir -p "$(dirname "$OUT")"
log "compressing -> $OUT"
gzip -6 -c "$WORK/full.img" > "$OUT"
ls -lh "$OUT"
