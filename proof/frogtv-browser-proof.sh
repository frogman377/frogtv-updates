#!/bin/sh
# FrogTV web browser, proof kit (not the finished app).
#
#   sh frogtv-browser-proof.sh facts          print how this box's screen is set up (changes nothing)
#   sh frogtv-browser-proof.sh install        fetch a small ARM system and Firefox into $BASE (about 1 GB)
#   sh frogtv-browser-proof.sh show [secs]    stop FrogTV, show Firefox for secs (default 60), bring FrogTV back
#   sh frogtv-browser-proof.sh log            print the log of the last install/show
#   sh frogtv-browser-proof.sh remove         delete everything this kit put on the box
#
# Everything lives under $BASE. Nothing outside /storage is changed. No sound is ever played.

BASE="${FROGTV_BROWSER_BASE:-/storage/.frogtv/browser}"
ROOT="$BASE/root"
LOG="$BASE/proof.log"
SELF="$BASE/frogtv-browser-proof.sh"
UNIT="frogtv-browser-proof"

UBUNTU_URL="https://cdimage.ubuntu.com/ubuntu-base/releases/24.04/release/ubuntu-base-24.04.5-base-arm64.tar.gz"
UBUNTU_SHA="a91d5a93010193712d346d761372b7c9db6dfcf093893161c64ca107f05914f2"
FIREFOX_URL="https://archive.mozilla.org/pub/firefox/releases/153.9.0esr/linux-aarch64/en-US/firefox-153.9.0esr.tar.xz"
FIREFOX_SHA="87a3d06b0737258f1722ec0453897a5a375ecd69f76aa0cee119e49b400dfdc4"
PACKAGES="xserver-xorg-core xserver-xorg-video-fbdev xserver-xorg-input-libinput xinit x11-xserver-utils
 matchbox-window-manager xdotool fonts-dejavu-core fonts-liberation2 fonts-noto-color-emoji libgtk-3-0t64
 libdbus-glib-1-2 libasound2t64 libx11-xcb1 libxtst6 libpci3 ca-certificates xz-utils bzip2 dbus-x11"

say() { echo "$*"; [ -d "$BASE" ] && echo "$(date '+%H:%M:%S') $*" >> "$LOG"; return 0; }
die() { say "STOPPED: $*"; exit 1; }

check_sha() { # file expected
    got=$(sha256sum "$1" | cut -d' ' -f1)
    [ "$got" = "$2" ] || die "checksum of $(basename "$1") is wrong ($got)"
}

fetch() { # url file
    curl -fsSL --retry 3 -o "$2" "$1" || die "could not download $1"
}

binds_on() {
    mkdir -p "$ROOT/proc" "$ROOT/sys" "$ROOT/dev" "$ROOT/run/udev" "$ROOT/tmp"
    grep -q " $ROOT/proc " /proc/mounts || mount -t proc proc "$ROOT/proc"
    grep -q " $ROOT/sys " /proc/mounts || mount --bind /sys "$ROOT/sys"
    grep -q " $ROOT/dev " /proc/mounts || mount --bind /dev "$ROOT/dev"
    if [ -d /dev/pts ]; then
        grep -q " $ROOT/dev/pts " /proc/mounts || mount --bind /dev/pts "$ROOT/dev/pts" 2>/dev/null
    fi
    if [ -d /dev/shm ]; then
        grep -q " $ROOT/dev/shm " /proc/mounts || mount --bind /dev/shm "$ROOT/dev/shm" 2>/dev/null
    fi
    if [ -d /run/udev ]; then
        grep -q " $ROOT/run/udev " /proc/mounts || mount --bind /run/udev "$ROOT/run/udev"
    fi
    cat /etc/resolv.conf > "$ROOT/etc/resolv.conf" 2>/dev/null
}

binds_off() {
    for m in run/udev dev/shm dev/pts dev sys proc; do
        grep -q " $ROOT/$m " /proc/mounts && umount "$ROOT/$m" 2>/dev/null
    done
    return 0
}

in_root() { # command line, run inside the small system
    chroot "$ROOT" /usr/bin/env -i HOME=/root TERM=linux LANG=C.UTF-8 \
        PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
        DEBIAN_FRONTEND=noninteractive /bin/sh -c "$1"
}

do_facts() {
    echo "== box"; uname -mr; cat /etc/os-release 2>/dev/null | grep -E '^(NAME|VERSION)='
    echo "== devices"; ls -l /dev/fb* /dev/tty0 /dev/tty1 2>&1
    for fb in /sys/class/graphics/fb0 /sys/class/graphics/fb1; do
        [ -d "$fb" ] || continue
        echo "== $fb"; ls "$fb" | tr '\n' ' '; echo
        for f in virtual_size bits_per_pixel blank free_scale free_scale_axis window_axis scale_axis \
                 osd_display_debug color_key enable_key order osd_reverse; do
            [ -r "$fb/$f" ] && echo "$f: $(cat "$fb/$f" 2>&1 | tr '\n' ' ')"
        done
    done
    echo "== fbset"; fbset -fb /dev/fb0 2>&1; fbset -fb /dev/fb1 2>&1
    echo "== display"; cat /sys/class/display/mode 2>&1
    echo "== space and memory"; df -h /storage | tail -1; free -m | head -2
    echo "== remote"; ls /run/lirc 2>&1; cat /storage/.config/frogtv-remote/ir-mode 2>/dev/null
    echo "== input"; grep -E '^N: ' /proc/bus/input/devices
    echo "== kit"; [ -x "$ROOT/opt/firefox/firefox" ] && echo "installed" || echo "not installed"
}

do_install() {
    mkdir -p "$BASE" || die "cannot make $BASE"
    : > "$LOG"
    [ "$(uname -m)" = "aarch64" ] || [ -n "$FROGTV_BROWSER_ANYARCH" ] || die "this box's kernel is $(uname -m), need aarch64"
    free_kb=$(df -k "$BASE" | tail -1 | awk '{print $4}')
    [ "$free_kb" -gt 2500000 ] || die "need 2.5 GB free on /storage, have $((free_kb / 1024)) MB"
    cp "$0" "$SELF" 2>/dev/null; chmod +x "$SELF" 2>/dev/null

    if [ ! -f "$BASE/.base-done" ]; then
        say "1/4 downloading the small ARM system (30 MB)"
        fetch "$UBUNTU_URL" "$BASE/base.tar.gz"
        check_sha "$BASE/base.tar.gz" "$UBUNTU_SHA"
        binds_off; rm -rf "$ROOT"; mkdir -p "$ROOT"
        tar -xzf "$BASE/base.tar.gz" -C "$ROOT" || die "could not unpack the small system"
        rm -f "$BASE/base.tar.gz"
        touch "$BASE/.base-done"
    fi
    binds_on
    in_root 'true' || die "this box cannot run the small system's programs"

    if [ ! -f "$BASE/.packages-done" ]; then
        say "2/4 adding the display server, fonts and libraries (about 150 MB to download, several minutes)"
        echo 'APT::Sandbox::User "root";' > "$ROOT/etc/apt/apt.conf.d/90frogtv"
        echo 'APT::Install-Recommends "false";' >> "$ROOT/etc/apt/apt.conf.d/90frogtv"
        in_root "apt-get update -q" >> "$LOG" 2>&1 || die "package list download failed (see log)"
        in_root "apt-get install -y -q $(echo $PACKAGES)" >> "$LOG" 2>&1 || die "package install failed (see log)"
        in_root "apt-get clean; rm -rf /var/lib/apt/lists/*"
        touch "$BASE/.packages-done"
    fi

    if [ ! -f "$BASE/.firefox-done" ]; then
        say "3/4 downloading Firefox from Mozilla (70 MB)"
        fetch "$FIREFOX_URL" "$ROOT/tmp/firefox.tar.xz"
        check_sha "$ROOT/tmp/firefox.tar.xz" "$FIREFOX_SHA"
        rm -rf "$ROOT/opt/firefox"; mkdir -p "$ROOT/opt"
        in_root "tar -xJf /tmp/firefox.tar.xz -C /opt" || die "could not unpack Firefox"
        rm -f "$ROOT/tmp/firefox.tar.xz"
        touch "$BASE/.firefox-done"
    fi

    say "4/4 writing settings"
    write_settings
    binds_off
    say "INSTALLED. $(du -sh "$ROOT" 2>/dev/null | cut -f1) used. Next: sh $SELF show"
}

write_settings() {
    mkdir -p "$ROOT/opt/firefox/distribution" "$ROOT/opt/frogtv" "$ROOT/etc/X11"
    cat > "$ROOT/opt/firefox/distribution/policies.json" <<'EOF'
{
  "policies": {
    "DisableTelemetry": true,
    "DisableFirefoxStudies": true,
    "DisablePocket": true,
    "DisableAppUpdate": true,
    "DontCheckDefaultBrowser": true,
    "NoDefaultBookmarks": true,
    "SkipTermsOfUse": true,
    "OverrideFirstRunPage": "",
    "OverridePostUpdatePage": "",
    "UserMessaging": {"ExtensionRecommendations": false, "FeatureRecommendations": false, "UrlbarInterventions": false, "SkipOnboarding": true, "MoreFromMozilla": false},
    "FirefoxHome": {"SponsoredTopSites": false, "SponsoredPocket": false, "Pocket": false, "Snippets": false},
    "SearchEngines": {"Default": "DuckDuckGo"},
    "EnableTrackingProtection": {"Value": true, "Cryptomining": true, "Fingerprinting": true},
    "ExtensionSettings": {
      "uBlock0@raymondhill.net": {
        "installation_mode": "force_installed",
        "install_url": "https://addons.mozilla.org/firefox/downloads/latest/ublock-origin/latest.xpi"
      }
    }
  }
}
EOF
    cat > "$ROOT/etc/X11/xorg.conf" <<'EOF'
Section "Device"
    Identifier "FrogTV screen"
    Driver "fbdev"
    Option "fbdev" "/dev/fb0"
EndSection
Section "Screen"
    Identifier "Screen"
    Device "FrogTV screen"
    DefaultDepth 24
EndSection
Section "ServerFlags"
    Option "BlankTime" "0"
    Option "StandbyTime" "0"
    Option "SuspendTime" "0"
    Option "OffTime" "0"
EndSection
EOF
    cat > "$ROOT/opt/frogtv/test.html" <<'EOF'
<html><body style="margin:0;font:44px sans-serif;background:#0f3d17;color:#fff;text-align:center">
<h1 style="padding-top:12vh">FrogTV browser test</h1>
<p>If you can read this on the TV, Firefox reaches the screen.</p>
<p id="c" style="font-size:120px;margin:0"></p>
<p style="font-size:28px">This page goes away by itself and FrogTV comes back.</p>
<script>var n=0;setInterval(function(){document.getElementById('c').textContent=++n},1000)</script>
</body></html>
EOF
    # The part that runs inside the small system.
    cat > "$ROOT/opt/frogtv/session.sh" <<'EOF'
#!/bin/sh
# usage: session.sh seconds
SECS="${1:-60}"
export HOME=/root DISPLAY=:0 LANG=C.UTF-8
rm -f /tmp/.X0-lock
Xorg :0 -noreset -nolisten tcp -novtswitch -logfile /var/log/Xorg.0.log vt1 >/var/log/xorg.out 2>&1 &
XPID=$!
i=0
while [ $i -lt 20 ] && [ ! -S /tmp/.X11-unix/X0 ]; do sleep 0.5; i=$((i + 1)); done
if [ ! -S /tmp/.X11-unix/X0 ]; then echo "RESULT xorg-did-not-start"; kill $XPID 2>/dev/null; exit 3; fi
echo "xorg up: $(xdpyinfo 2>/dev/null | grep -E 'dimensions|depth of root' | tr -s ' ' | tr '\n' ';')"
xsetroot -solid '#0f3d17'
xset s off -dpms 2>/dev/null
matchbox-window-manager -use_titlebar no -use_cursor yes &
start_firefox() { /opt/firefox/firefox --new-instance --kiosk file:///opt/frogtv/test.html >/var/log/firefox.out 2>&1 & FPID=$!; }
start_firefox
sleep 15
if ! kill -0 $FPID 2>/dev/null; then
    echo "firefox left early, trying again without its content sandbox"
    export MOZ_DISABLE_CONTENT_SANDBOX=1 MOZ_DISABLE_GMP_SANDBOX=1
    start_firefox
    sleep 15
fi
if kill -0 $FPID 2>/dev/null; then
    echo "RESULT firefox-running sandbox-off=${MOZ_DISABLE_CONTENT_SANDBOX:-0} windows=$(xdotool search --onlyvisible --class firefox 2>/dev/null | wc -l)"
else
    echo "RESULT firefox-did-not-stay"
fi
t=30
while [ $t -lt "$SECS" ] && kill -0 $FPID 2>/dev/null; do sleep 2; t=$((t + 2)); done
kill $FPID 2>/dev/null; sleep 2; kill -9 $FPID 2>/dev/null
kill $XPID 2>/dev/null; sleep 1; kill -9 $XPID 2>/dev/null
exit 0
EOF
    chmod +x "$ROOT/opt/frogtv/session.sh"
}

pixels() { # label: a few bytes from the middle of the screen memory, to see what was drawn
    echo "pixels $1: $(dd if=/dev/fb0 bs=4096 skip=1000 count=1 2>/dev/null | hexdump -C | sed -n '1,2p' | tr '\n' ' ')"
}

# Runs as its own systemd unit, so it finishes even if the ssh window closes.
do_session() {
    SECS="${1:-60}"
    trap 'binds_off; systemctl start kodi' EXIT
    {
        echo "---- show, $SECS s, $(date)"
        pixels "before"
        systemctl stop kodi
        sleep 2
        echo "fb0 after FrogTV stopped: $(cat /sys/class/graphics/fb0/virtual_size 2>&1) bpp $(cat /sys/class/graphics/fb0/bits_per_pixel 2>&1) blank $(cat /sys/class/graphics/fb0/blank 2>&1)"
        binds_on
        ( sleep 40; pixels "during" ) &
        in_root "/opt/frogtv/session.sh $SECS"
        echo "session ended with $?"
        echo "-- Xorg log (errors and screen lines)"
        grep -E '\(EE\)|\(WW\)|FBDEV|fbdev|Virtual size|Depth|input device|Fatal|tty|VT' "$ROOT/var/log/Xorg.0.log" 2>/dev/null | tail -40
        echo "-- xorg output"; tail -8 "$ROOT/var/log/xorg.out" 2>/dev/null
        echo "-- firefox output"; tail -12 "$ROOT/var/log/firefox.out" 2>/dev/null
        echo "---- end"
    } >> "$LOG" 2>&1
}

do_show() {
    SECS="${1:-60}"
    case "$SECS" in ''|*[!0-9]*) die "seconds must be a number" ;; esac
    [ "$SECS" -ge 30 ] && [ "$SECS" -le 600 ] || die "seconds must be between 30 and 600"
    [ -f "$BASE/.firefox-done" ] || die "not installed yet: sh $0 install"
    [ -x "$SELF" ] || { cp "$0" "$SELF"; chmod +x "$SELF"; }
    write_settings
    systemctl reset-failed "$UNIT" 2>/dev/null
    systemctl stop "$UNIT" 2>/dev/null
    # RuntimeMaxSec and ExecStopPost bring FrogTV back even if the test hangs.
    systemd-run --unit="$UNIT" -p RuntimeMaxSec=$((SECS + 90)) -p "ExecStopPost=/bin/systemctl start kodi" \
        /bin/sh "$SELF" session "$SECS" || die "could not start the test"
    echo "The TV shows the test for $SECS seconds, then FrogTV comes back by itself."
    echo "Afterwards: sh $SELF log"
}

do_remove() {
    systemctl stop "$UNIT" 2>/dev/null
    binds_off
    if grep -q " $ROOT/" /proc/mounts; then die "something is still mounted under $ROOT, restart the box and run remove again"; fi
    rm -rf "$BASE"
    echo "Removed $BASE"
}

case "$1" in
    facts) do_facts ;;
    install) do_install ;;
    show) do_show "$2" ;;
    session) do_session "$2" ;;
    log) cat "$LOG" 2>/dev/null || echo "no log yet" ;;
    remove) do_remove ;;
    *) sed -n '2,11p' "$0" ;;
esac
