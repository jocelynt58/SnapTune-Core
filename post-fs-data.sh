#!/system/bin/sh
# SnapTune Core - Early Boot Stub (minimal & non-blocking)

case "$0" in
    */*) MODDIR="${0%/*}" ;;
    *)   MODDIR="." ;;
esac
[ -L "$MODDIR" ] && exit 0
if [ ! -L /dev/snaptune ]; then
    mkdir -p /dev/snaptune 2>/dev/null || true
    chmod 700 /dev/snaptune 2>/dev/null || true
fi
exit 0
