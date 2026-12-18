#!/system/bin/sh
# SnapTune Core - Clean Uninstall Handler

[ -L /data/adb/snaptune ] || rm -rf /data/adb/snaptune 2>/dev/null || true
[ -L /dev/snaptune ] || rm -rf /dev/snaptune 2>/dev/null || true
[ -L /dev/snaptune.lock ] || rm -rf /dev/snaptune.lock 2>/dev/null || true
exit 0
