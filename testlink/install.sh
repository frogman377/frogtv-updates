#!/bin/sh
# Installs the FrogTV "Claude test link" add-on on this box and switches it on. Runs ON the box (CoreELEC):
#
#   sh install.sh             install or update, and switch on
#   sh install.sh off         switch off (stays installed; switch on again from Add-ons > Program add-ons)
#   sh install.sh status
#   sh install.sh uninstall   switch off and remove everything
#
# While it is on, Claude can test FrogTV apps on this box: look at the screen, press buttons, read logs and install
# test versions. Sound stays off while Claude tests, it stops as soon as someone uses the remote, and it does not
# drive the screen at night. For the owner's own box only: never on a gift box.
set -u
VERSION="0.1.4"
SHA256="fdf2b71487ef315202bbcf9ed84d537e75fb09e7e98716c0003ffaa80ca67467"
ZIP_URLS="https://raw.githubusercontent.com/frogman377/frogtv-updates/main/testlink/service.frogtv.testlink-0.1.4.zip https://raw.githubusercontent.com/frogman377/frogtv-updates/claude/project-thread-uqahud/testlink/service.frogtv.testlink-0.1.4.zip"
ID=service.frogtv.testlink
KODI_HOME="${KODI_HOME:-/storage/.kodi}"
ADDON_DIR="$KODI_HOME/addons"
ACTION="${1:-install}"

say() { echo "[test link] $*"; }
die() { echo "[test link] STOPPED: $*" >&2; exit 1; }

PY="$(command -v python3 2>/dev/null || command -v python 2>/dev/null || true)"
[ -n "$PY" ] || die "no Python on this box"
[ -d "$ADDON_DIR" ] || die "$ADDON_DIR not found. Is this a CoreELEC box?"

rpc() {
  "$PY" - "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"$1\"${2:+,\"params\":$2}}" <<'PYEOF' 2>/dev/null
import json, socket, sys
try:
    sock = socket.create_connection(("127.0.0.1", 9090), timeout=5)
    sock.sendall(sys.argv[1].encode())
    sock.settimeout(30)
    data, decoder = "", json.JSONDecoder()
    while True:
        chunk = sock.recv(65536)
        if not chunk:
            break
        data += chunk.decode("utf-8", "replace")
        pos = 0
        while pos < len(data):
            while pos < len(data) and data[pos].isspace():
                pos += 1
            try:
                obj, end = decoder.raw_decode(data, pos)
            except ValueError:
                break
            if isinstance(obj, dict) and obj.get("id") == 1:
                print(json.dumps(obj, separators=(",", ":")))
                sys.exit(0)
            pos = end
        data = data[pos:]
except OSError:
    pass
sys.exit(1)
PYEOF
}

player_up() { rpc JSONRPC.Ping | grep -q pong; }
known() { rpc Addons.GetAddonDetails "{\"addonid\":\"$ID\",\"properties\":[\"version\"]}" | grep -q "\"$VERSION\""; }
switch() { [ -f "$ADDON_DIR/$ID/resources/bin/testlink.sh" ] && sh "$ADDON_DIR/$ID/resources/bin/testlink.sh" "$1"; }

case "$ACTION" in
  off|status)
    switch "$ACTION" || die "the test link is not installed"
    exit 0 ;;
  uninstall)
    switch uninstall
    player_up && rpc Addons.SetAddonEnabled "{\"addonid\":\"$ID\",\"enabled\":false}" >/dev/null
    rm -rf "${ADDON_DIR:?}/$ID"
    command -v kodi-send >/dev/null 2>&1 && kodi-send --host=127.0.0.1 --action="UpdateLocalAddons" >/dev/null 2>&1
    say "removed"
    exit 0 ;;
  install|on) ;;
  *) die "unknown action: $ACTION (use install, off, status or uninstall)" ;;
esac

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
say "downloading the add-on ($VERSION)"
GOT=""
for url in $ZIP_URLS; do
  curl -fsSL "$url" -o "$TMP/addon.zip" 2>/dev/null || continue
  GOT="$(sha256sum "$TMP/addon.zip" | cut -d' ' -f1)"
  [ "$GOT" = "$SHA256" ] && break
done
[ "$GOT" = "$SHA256" ] || die "could not download the add-on (or the download was damaged)"
mkdir -p "$TMP/x"
if command -v unzip >/dev/null 2>&1; then unzip -oq "$TMP/addon.zip" -d "$TMP/x"; else "$PY" -m zipfile -e "$TMP/addon.zip" "$TMP/x"; fi
[ -f "$TMP/x/$ID/addon.xml" ] || die "the zip did not hold $ID"
rm -rf "${ADDON_DIR:?}/$ID"
mv "$TMP/x/$ID" "$ADDON_DIR/$ID"
say "files in place: $ADDON_DIR/$ID"

if player_up; then
  kodi-send --host=127.0.0.1 --action="UpdateLocalAddons" >/dev/null 2>&1
  i=0
  until known; do
    i=$((i + 1)); [ $i -gt 20 ] && break
    sleep 1
  done
  rpc Addons.SetAddonEnabled "{\"addonid\":\"$ID\",\"enabled\":true}" | grep -q '"OK"' \
    && say "added to the player (Add-ons > Program add-ons > Claude test link)" \
    || say "the player did not pick it up yet; it will after the next restart"
else
  say "the player is not running; it will pick up the add-on at its next start"
fi

switch on
say "done: Claude can now test apps on this box. To switch off: Add-ons > Program add-ons > Claude test link"
