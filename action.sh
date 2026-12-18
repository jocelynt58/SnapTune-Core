#!/system/bin/sh
# SnapTune Core - Root Manager Action Button (cycles profile)

case "$0" in
    */*) MODDIR="${0%/*}" ;;
    *)   MODDIR="." ;;
esac
if [ ! -f "$MODDIR/common/lib.sh" ] || [ ! -f "$MODDIR/common/engine.sh" ]; then
    printf 'ERROR: SnapTune module files missing.\n' >&2
    exit 1
fi

. "$MODDIR/common/lib.sh"
SNAPTUNE_LIB_LOADED=1
. "$MODDIR/common/engine.sh"

cycle_profile
exit $?
