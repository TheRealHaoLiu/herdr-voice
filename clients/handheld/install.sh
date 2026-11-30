#!/bin/sh
# Install or update the app on the handheld. Run on the device as root, from this folder:
#   sudo sh install.sh
# It adds one package (the QR reader) when it is missing, checks that everything else the app needs is there, and copies
# the app to /opt/herdr-voice-handheld. When the device has a launcher that takes .desktop tiles (LAUNCHER, default
# /usr/share/APPLaunch, with applications/, bin/ and share/images/ in it), it adds a tile there too.
set -eu
[ "$(id -u)" = 0 ] || { echo "run as root: sudo sh install.sh" >&2; exit 1; }
HERE=$(cd "$(dirname "$0")" && pwd)
APP=/opt/herdr-voice-handheld
LAUNCHER=${LAUNCHER:-/usr/share/APPLaunch}

python3 -c 'import zbar' 2>/dev/null || { apt-get update -q && apt-get install -y -q python3-zbar; }

missing=""
for m in numpy PIL cryptography.fernet zbar; do
    python3 -c "import $m" 2>/dev/null || missing="$missing python3:$m"
done
for p in pw-record pw-play rpicam-still; do
    command -v "$p" >/dev/null 2>&1 || missing="$missing $p"
done
[ -z "$missing" ] || { echo "not installed on this device:$missing. Install what is missing, then run this again." >&2; exit 1; }

install -d -m 755 "$APP/hvc"
install -m 644 "$HERE"/hvc/*.py "$APP/hvc/"
python3 -m compileall -q "$APP/hvc"
if [ -d "$LAUNCHER/applications" ]; then
    install -d -m 755 "$LAUNCHER/bin" "$LAUNCHER/share/images"
    install -m 755 "$HERE/packaging/herdr-voice" "$LAUNCHER/bin/herdr-voice"
    python3 "$HERE/packaging/make_icon.py" "$LAUNCHER/share/images/herdr-voice.png"
    sed "s|@LAUNCHER@|$LAUNCHER|" "$HERE/packaging/herdr-voice.desktop" > "$LAUNCHER/applications/herdr-voice.desktop"
    chmod 644 "$LAUNCHER/applications/herdr-voice.desktop"
    echo "installed. The Voice tile appears in the launcher (restart the launcher if it does not)."
else
    echo "installed in $APP. No launcher at $LAUNCHER: start it with $HERE/packaging/herdr-voice, or set LAUNCHER."
fi
