#!/system/bin/sh
# SnapTune Core - Late Start Service

case "$0" in
    */*) MODDIR="${0%/*}" ;;
    *)   MODDIR="." ;;
esac
[ -f "$MODDIR/common/lib.sh" ] || exit 1
[ -f "$MODDIR/common/engine.sh" ] || exit 1

. "$MODDIR/common/lib.sh"
SNAPTUNE_LIB_LOADED=1
. "$MODDIR/common/engine.sh"

# Bounded wait for Android boot completion (max 180s)
WAITED=0
MAX_WAIT=180
while [ "$(getprop sys.boot_completed 2>/dev/null)" != "1" ]; do
    if [ "$WAITED" -ge "$MAX_WAIT" ]; then
        init_dirs && log_msg "WARN" "Timed out waiting for sys.boot_completed after ${MAX_WAIT}s; aborting auto-apply."
        exit 0
    fi
    sleep 3
    WAITED=$((WAITED + 3))
done

# Allow OEM init.qcom.post_boot / thermal & power HALs to finish initializing
sleep 15

if ! detect_snapdragon && [ ! -f "/data/adb/.snaptune_force" ]; then
    init_dirs && log_msg "WARN" "Non-Snapdragon hardware detected at runtime; skipping apply."
    exit 0
fi

init_dirs || exit 1
apply_all
exit $?
