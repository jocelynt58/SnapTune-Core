#!/system/bin/sh
# SnapTune Core - Module Installer Script (Magisk / KernelSU / APatch)

ui_print "****************************************"
ui_print "  SnapTune Core v1.0.0"
ui_print "  Safe Snapdragon Runtime Optimizer"
ui_print "****************************************"

if [ "${BOOTMODE:-}" != "true" ] && [ "${KSU:-}" != "true" ] && [ "${APATCH:-}" != "true" ]; then
    abort "! Please install SnapTune Core via Magisk / KernelSU / APatch app (live boot mode)."
fi

if [ "${KSU:-}" = "true" ]; then
    ui_print "- Root Manager : KernelSU (${KSU_VER:-unknown})"
elif [ "${APATCH:-}" = "true" ]; then
    ui_print "- Root Manager : APatch (${APATCH_VER:-unknown})"
elif [ -n "${MAGISK_VER_CODE:-}" ]; then
    ui_print "- Root Manager : Magisk ($MAGISK_VER_CODE)"
    case "$MAGISK_VER_CODE" in
        ''|*[!0-9]*) ;;
        *)
            if [ "$MAGISK_VER_CODE" -lt 24000 ]; then
                ui_print "! Warning: Magisk v24+ is recommended."
            fi
            ;;
    esac
fi

if [ ! -f "$MODPATH/common/lib.sh" ]; then
    abort "! Integrity error: common/lib.sh missing."
fi
. "$MODPATH/common/lib.sh"

SDK_VER="$(getprop ro.build.version.sdk 2>/dev/null)"
case "$SDK_VER" in
    ''|*[!0-9]*) ui_print "- Android SDK  : unknown" ;;
    *)
        ui_print "- Android SDK  : $SDK_VER (Android $(getprop ro.build.version.release 2>/dev/null))"
        if [ "$SDK_VER" -lt 31 ]; then
            ui_print "! Warning: Optimized for Android 12+ (API 31+). Some nodes may be skipped."
        fi
        ;;
esac

SOC_MFG="$(getprop ro.soc.manufacturer 2>/dev/null)"
SOC_MODEL="$(getprop ro.soc.model 2>/dev/null)"
ui_print "- SoC Detected : ${SOC_MFG:-unknown} ${SOC_MODEL:-unknown}"

if ! detect_snapdragon; then
    if [ -f "/data/adb/.snaptune_force" ]; then
        ui_print "! Non-Snapdragon detected, continuing due to /data/adb/.snaptune_force"
    else
        abort "! Incompatible SoC: Qualcomm/Snapdragon not detected. Create /data/adb/.snaptune_force only for manual testing."
    fi
else
    ui_print "- Snapdragon check: PASSED"
fi

init_dirs || abort "! Failed to create $SNAPTUNE_DATA"
if [ ! -f "$SNAPTUNE_CONF" ] && [ ! -L "$SNAPTUNE_CONF" ]; then
    cp -f "$MODPATH/common/snaptune.conf.default" "$SNAPTUNE_CONF" 2>/dev/null || abort "! Failed to install default config."
    chmod 600 "$SNAPTUNE_CONF" 2>/dev/null || true
    ui_print "- Config       : Created default ($SNAPTUNE_CONF)"
else
    ui_print "- Config       : Preserved existing ($SNAPTUNE_CONF)"
fi

set_perm_recursive "$MODPATH" 0 0 0755 0644
set_perm "$MODPATH/post-fs-data.sh" 0 0 0755
set_perm "$MODPATH/service.sh" 0 0 0755
set_perm "$MODPATH/action.sh" 0 0 0755
set_perm "$MODPATH/uninstall.sh" 0 0 0755
set_perm "$MODPATH/common/lib.sh" 0 0 0755
set_perm "$MODPATH/common/engine.sh" 0 0 0755
if [ -f "$MODPATH/system/bin/snaptune" ]; then
    set_perm "$MODPATH/system/bin/snaptune" 0 0 0755
fi

ui_print "- Installation complete. Reboot to apply."
ui_print "- CLI usage after reboot: su -c snaptune status"
