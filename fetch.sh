#!/usr/bin/env bash
# fetch.sh — download all non-feed packages from public GitHub Releases,
# verify SHA256 against the GitHub API digest, and stage them for ImageBuilder.
#
# Outputs:
#   packages-local/*.apk          — apks for ImageBuilder's local package dir
#   files/usr/bin/oxidns          — OxiDNS binary (from official musl tarball)
#   files/usr/share/oxidns/webui  — OxiDNS WebUI static assets
#   files/usr/share/oxidns/targets.json
#
# Usage: ./fetch.sh [workdir]   (default: /data/openwrt-imagebuilder)
set -eu
WORK="${1:-$(cd "$(dirname "$0")" && pwd)}"
cd "$WORK"
mkdir -p packages-local files/usr/bin files/usr/share/oxidns .cache

# ---- pinned versions -------------------------------------------------------
SINGBOX_TAG="v1.14.10"
EASYTIER_TAG="v2.6.4"
OXIDNS_TAG="v1.7.1"
LUCI_OXIDNS_TAG="v0.1.5"

# ---- helpers ---------------------------------------------------------------
log() { printf '>>> %s\n' "$*"; }
die() { printf '!!! %s\n' "$*" >&2; exit 1; }

# gh_asset <repo> <tag> <name-regex> -> prints "url digest" for the first match
# Uses GITHUB_TOKEN when available (CI: authenticated, 5000 req/h; anonymous is 60/h
# and GitHub Actions runners share IPs, so anonymous calls regularly fail there).
gh_asset() {
  local auth=()
  [ -n "${GITHUB_TOKEN:-}" ] && auth=(-H "Authorization: Bearer $GITHUB_TOKEN")
  local json
  json=$(curl -fsSL --max-time 30 "${auth[@]}" "https://api.github.com/repos/$1/releases/tags/$2") \
    || { echo "gh_asset: API request failed for $1 $2" >&2; return 1; }
  printf '%s' "$json" | jq -r --arg p "$3" --arg n null \
    '[.assets[] | select(.name | test($p))][0] | "\(.browser_download_url) \(.digest // $n)"' 
}

# fetch_verify <url> <expected-sha256> <dest>
fetch_verify() {
  url=$1; exp=$2; dest=$3
  [ -f "$dest" ] && [ -f "$dest.sha256" ] && [ "$(cat "$dest.sha256")" = "$exp" ] && { log "cached: $(basename "$dest")"; return 0; }
  log "downloading: $(basename "$dest")"
  curl -fsSL --max-time 300 -o "$dest.tmp" "$url"
  got=$(sha256sum "$dest.tmp" | cut -d' ' -f1)
  [ "$got" = "$exp" ] || die "sha256 mismatch for $dest: got=$got expected=$exp"
  mv "$dest.tmp" "$dest"; echo "$exp" > "$dest.sha256"
}

# ---- 1. sing-box -----------------------------------------------------------
log "sing-box $SINGBOX_TAG"
read -r url digest <<<"$(gh_asset SagerNet/sing-box "$SINGBOX_TAG" '^sing-box_.*_openwrt_aarch64_generic\.apk$')"
[ -n "$url" ] && [ "$digest" != "null" ] && [ -n "$digest" ] || die "sing-box apk not found (url=${url:-none} digest=${digest:-none})"
fetch_verify "$url" "${digest#sha256:}" packages-local/sing-box-1.14.10-r0.apk

# ---- 2. easytier -----------------------------------------------------------
log "easytier $EASYTIER_TAG"
read -r url digest <<<"$(gh_asset EasyTier/luci-app-easytier "$EASYTIER_TAG" 'aarch64_generic-SNAPSHOT\.zip$')"
[ -n "$url" ] && [ "$digest" != "null" ] && [ -n "$digest" ] || die "easytier zip not found (url=${url:-none} digest=${digest:-none})"
fetch_verify "$url" "${digest#sha256:}" .cache/easytier.zip
# extract apks (zip has no internal manifest; integrity already verified on the zip itself)
docker run --rm -v "$WORK/.cache:/c" -v "$WORK/packages-local:/out" alpine:3.20 sh -c '
  cd /c && unzip -o -q easytier.zip -d easytier && mv easytier/*.apk /out/'
# NOTE: luci-i18n-easytier-zh-cn-26.136.03667~39d7eda.apk keeps its "~" — apk resolves
# the file by exact name-version.apk, and the embedded version has the "~".
[ -f packages-local/easytier-noweb-2.6.4.apk ] || die "easytier apks not extracted"

# ---- 3. luci-app-oxidns + i18n (apk v2 format → unpack into files/) ----------
# These two are gzip-tar "apk v2" packages. apk-tools 3.0.5 in the ImageBuilder
# segfaults on mkndx for v2, so they cannot go through packages-local/. The router's
# `apk add` handles v2 fine, but ImageBuilder needs them as plain files in FILES=.
log "luci-app-oxidns $LUCI_OXIDNS_TAG"
mkdir -p .cache/v2
for p in 'luci-app-oxidns_.*_all\.apk$' 'luci-i18n-oxidns-zh-cn_.*_all\.apk$'; do
  read -r url digest <<<"$(gh_asset svenshi/luci-app-oxidns "$LUCI_OXIDNS_TAG" "$p")"
  [ -n "$url" ] && [ "$digest" != "null" ] && [ -n "$digest" ] || die "luci-app-oxidns asset $p not found (url=${url:-none} digest=${digest:-none})"
  fetch_verify "$url" "${digest#sha256:}" ".cache/v2/$(basename "$url")"
done
# strip package metadata + install scripts; keep only the file tree
for f in .cache/v2/*.apk; do
  tar -xzf "$f" -C files/ --exclude='.PKGINFO' --exclude='.post-*' --exclude='.pre-*' 2>/dev/null || true
done
[ -f files/usr/libexec/rpcd/luci.oxidns ] || die "luci-app-oxidns files not unpacked"

# ---- 4. oxidns core (binary + webui) --------------------------------------
log "oxidns core $OXIDNS_TAG"
read -r url digest <<<"$(gh_asset svenshi/oxidns "$OXIDNS_TAG" '^oxidns-aarch64-unknown-linux-musl\.tar\.gz$')"
[ -n "$url" ] && [ "$digest" != "null" ] && [ -n "$digest" ] || die "oxidns tarball not found (url=${url:-none} digest=${digest:-none})"
fetch_verify "$url" "${digest#sha256:}" .cache/oxidns.tar.gz
rm -rf .cache/oxidns && mkdir -p .cache/oxidns
tar -xzf .cache/oxidns.tar.gz -C .cache/oxidns
OX=.cache/oxidns
[ -f "$OX/oxidns" ] || die "oxidns binary missing in tarball"
install -m 0755 "$OX/oxidns" files/usr/bin/oxidns
rm -rf files/usr/share/oxidns/webui
cp -r "$OX/webui" files/usr/share/oxidns/webui
[ -f "$OX/targets.json" ] && cp "$OX/targets.json" files/usr/share/oxidns/targets.json

# ---- summary ---------------------------------------------------------------
log "staged packages:"
ls -la packages-local/*.apk
log "oxidns: $(files/usr/bin/oxidns --version 2>/dev/null || echo '(cannot exec on build host)')"
log "done"
