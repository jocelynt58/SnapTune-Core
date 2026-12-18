#!/system/bin/sh
# SnapTune Core - Runtime Optimization Engine

if [ -z "${SNAPTUNE_LIB_LOADED:-}" ]; then
    case "$0" in
        */*) ENGINE_DIR="${0%/*}" ;;
        *)   ENGINE_DIR="." ;;
    esac
    if [ -f "$ENGINE_DIR/lib.sh" ]; then
        . "$ENGINE_DIR/lib.sh"
        SNAPTUNE_LIB_LOADED=1
    else
        printf 'ERROR: common/lib.sh not found\n' >&2
        exit 1
    fi
fi

# 1. CPU & Scheduler Tuning (auto-detects policy* and WALT vs schedutil vs uag)
tune_sched() {
    [ "${ENABLE_SCHED_TUNE:-1}" = "1" ] || {
        log_msg "INFO" "Scheduler tuning disabled in config"
        return 0
    }

    local up_us down_us hi_load uclamp_rt
    case "$PROFILE" in
        powersave)
            up_us=4000
            down_us=10000
            hi_load=92
            uclamp_rt=""
            ;;
        performance)
            up_us=500
            down_us=25000
            hi_load=80
            uclamp_rt=512
            ;;
        *)
            # balanced: leave RT uclamp default untouched to preserve OEM UI pacing
            up_us=1500
            down_us=15000
            hi_load=88
            uclamp_rt=""
            ;;
    esac

    local policy pname gov gdir
    for policy in "$SNAPTUNE_SYS"/devices/system/cpu/cpufreq/policy*; do
        [ -d "$policy" ] || continue
        pname="${policy##*/}"
        gov="$(read_active_val "$policy/scaling_governor" 2>/dev/null || true)"
        [ -n "$gov" ] || continue

        # Respect existing kernel governor (never forcibly replace WALT with schedutil)
        case "$gov" in
            walt|schedutil|uag)
                gdir="$policy/$gov"
                if [ -d "$gdir" ]; then
                    if [ -e "$gdir/up_rate_limit_us" ]; then
                        safe_write "$gdir/up_rate_limit_us" "$up_us" "$pname.$gov.up_rate_limit_us"
                    fi
                    if [ -e "$gdir/down_rate_limit_us" ]; then
                        safe_write "$gdir/down_rate_limit_us" "$down_us" "$pname.$gov.down_rate_limit_us"
                    fi
                    if [ -e "$gdir/hispeed_load" ]; then
                        safe_write "$gdir/hispeed_load" "$hi_load" "$pname.$gov.hispeed_load"
                    fi
                    if [ -e "$gdir/rate_limit_us" ]; then
                        safe_write "$gdir/rate_limit_us" "$up_us" "$pname.$gov.rate_limit_us"
                    fi
                fi
                ;;
            *)
                log_msg "SKIP" "$pname uses governor '$gov' (kept unchanged)"
                ;;
        esac
    done

    # Only adjust RT uclamp floor in performance mode and never lower an OEM-higher value
    if [ -n "$uclamp_rt" ] && [ -e "$SNAPTUNE_PROC/sys/kernel/sched_util_clamp_min_rt_default" ]; then
        local cur_rt
        cur_rt="$(read_active_val "$SNAPTUNE_PROC/sys/kernel/sched_util_clamp_min_rt_default" 2>/dev/null || true)"
        if is_uint "$cur_rt" && [ "$cur_rt" -lt "$uclamp_rt" ]; then
            safe_write "$SNAPTUNE_PROC/sys/kernel/sched_util_clamp_min_rt_default" "$uclamp_rt" "kernel.sched_util_clamp_min_rt_default"
        else
            log_msg "SKIP" "kernel.sched_util_clamp_min_rt_default kept at OEM value '${cur_rt:-?}'"
        fi
    fi
}

# 2. Qualcomm Adreno KGSL Tuning (thermal throttling strictly preserved!)
tune_adreno() {
    [ "${ENABLE_ADRENO_TUNE:-1}" = "1" ] || {
        log_msg "INFO" "Adreno tuning disabled in config"
        return 0
    }

    local kgsl="$SNAPTUNE_SYS/class/kgsl/kgsl-3d0"
    if [ ! -d "$kgsl" ]; then
        log_msg "SKIP" "Adreno KGSL path not present"
        return 0
    fi

    local idle_ms boost_lvl
    case "$PROFILE" in
        powersave)
            idle_ms=64
            boost_lvl=0
            ;;
        performance)
            idle_ms=96
            boost_lvl=1
            ;;
        *)
            idle_ms=80
            boost_lvl=0
            ;;
    esac

    # Ensure power-saving naps/clocks remain safe (do not drain standby battery)
    if [ -e "$kgsl/force_clk_on" ]; then
        safe_write "$kgsl/force_clk_on" "0" "adreno.force_clk_on"
    fi
    if [ -e "$kgsl/force_rail_on" ]; then
        safe_write "$kgsl/force_rail_on" "0" "adreno.force_rail_on"
    fi
    if [ -e "$kgsl/force_no_nap" ]; then
        safe_write "$kgsl/force_no_nap" "0" "adreno.force_no_nap"
    fi
    if [ -e "$kgsl/idle_timer" ]; then
        safe_write "$kgsl/idle_timer" "$idle_ms" "adreno.idle_timer"
    fi

    # Keep msm-adreno-tz if available (safe Qualcomm thermal-aware governor)
    if [ -e "$kgsl/devfreq/governor" ] && list_has_option "$kgsl/devfreq/available_governors" "msm-adreno-tz"; then
        safe_write "$kgsl/devfreq/governor" "msm-adreno-tz" "adreno.devfreq.governor"
    fi

    # Only adjust adrenoboost conservatively if kernel supports it (max level 1)
    if [ -e "$kgsl/devfreq/adrenoboost" ]; then
        safe_write "$kgsl/devfreq/adrenoboost" "$boost_lvl" "adreno.devfreq.adrenoboost"
    fi
}

# 3. VM & ZRAM-aware Memory Tuning (scales with detected RAM)
tune_vm() {
    [ "${ENABLE_VM_TUNE:-1}" = "1" ] || {
        log_msg "INFO" "VM tuning disabled in config"
        return 0
    }

    local vm="$SNAPTUNE_PROC/sys/vm"
    [ -d "$vm" ] || return 0

    local ram_mb zram_on swappiness vfs_pressure dirty_bg dirty_ratio wmark_scale stat_int proact
    ram_mb="$(get_ram_mb)"
    zram_on=0
    if is_zram_active; then
        zram_on=1
    fi

    # Android ZRAM benefits from moderate-high swappiness (avoid desktop myth swappiness=10)
    if [ "$zram_on" -eq 1 ]; then
        case "$PROFILE" in
            powersave)   swappiness=100 ;;
            performance) swappiness=80 ;;
            *)           swappiness=90 ;;
        esac
        if [ -e "$vm/page-cluster" ]; then
            safe_write "$vm/page-cluster" "0" "vm.page-cluster"
        fi
    else
        swappiness=60
    fi

    case "$PROFILE" in
        powersave)
            vfs_pressure=120
            dirty_bg=5
            dirty_ratio=15
            stat_int=15
            proact=10
            ;;
        performance)
            vfs_pressure=80
            dirty_bg=10
            dirty_ratio=20
            stat_int=10
            proact=0
            ;;
        *)
            vfs_pressure=100
            dirty_bg=5
            dirty_ratio=20
            stat_int=10
            proact=10
            ;;
    esac

    # Scale watermark_scale_factor safely based on physical RAM
    if [ "$ram_mb" -ge 10000 ]; then
        wmark_scale=125
    elif [ "$ram_mb" -ge 6000 ]; then
        wmark_scale=100
    else
        wmark_scale=80
    fi

    safe_write "$vm/swappiness" "$swappiness" "vm.swappiness"
    safe_write "$vm/vfs_cache_pressure" "$vfs_pressure" "vm.vfs_cache_pressure"

    # Guard against dirty_bytes mutual exclusion on modern GKI kernels
    local cur_dirty_bytes cur_dirty_bg_bytes
    cur_dirty_bytes="$(read_active_val "$vm/dirty_bytes" 2>/dev/null || printf '0')"
    cur_dirty_bg_bytes="$(read_active_val "$vm/dirty_background_bytes" 2>/dev/null || printf '0')"
    if [ "$cur_dirty_bytes" = "0" ] && [ "$cur_dirty_bg_bytes" = "0" ]; then
        safe_write "$vm/dirty_background_ratio" "$dirty_bg" "vm.dirty_background_ratio"
        safe_write "$vm/dirty_ratio" "$dirty_ratio" "vm.dirty_ratio"
    else
        log_msg "SKIP" "vm.dirty_ratio skipped (OEM uses dirty_bytes=$cur_dirty_bytes / dirty_background_bytes=$cur_dirty_bg_bytes)"
    fi

    if [ -e "$vm/watermark_scale_factor" ]; then
        safe_write "$vm/watermark_scale_factor" "$wmark_scale" "vm.watermark_scale_factor"
    fi
    if [ -e "$vm/stat_interval" ]; then
        safe_write "$vm/stat_interval" "$stat_int" "vm.stat_interval"
    fi
    if [ -e "$vm/compaction_proactiveness" ]; then
        safe_write "$vm/compaction_proactiveness" "$proact" "vm.compaction_proactiveness"
    fi
}

# 4. Physical Block I/O Tuning (skips loop, ram, zram, dm, boot/rpmb partitions)
tune_io() {
    [ "${ENABLE_IO_TUNE:-1}" = "1" ] || {
        log_msg "INFO" "I/O tuning disabled in config"
        return 0
    }

    local ra_kb
    case "$PROFILE" in
        powersave)   ra_kb=128 ;;
        performance) ra_kb=512 ;;
        *)           ra_kb=256 ;;
    esac

    local dev dname qdir rot sched_file chosen_sched cand
    for dev in "$SNAPTUNE_SYS"/block/*; do
        [ -d "$dev" ] || continue
        dname="${dev##*/}"
        case "$dname" in
            sd[a-z]|sd[a-z][a-z]|mmcblk[0-9]|nvme[0-9]*n[0-9]*) ;;
            *) continue ;;
        esac

        qdir="$dev/queue"
        [ -d "$qdir" ] || continue

        if [ -r "$qdir/rotational" ]; then
            rot="$(cat "$qdir/rotational" 2>/dev/null | tr -d ' \t\r\n')"
            [ "$rot" = "0" ] || continue
        fi

        # Select scheduler strictly from options exposed by kernel (prefer mq-deadline/kyber; preserve 'none' if active on UFS MCQ)
        sched_file="$qdir/scheduler"
        chosen_sched=""
        if [ -r "$sched_file" ]; then
            local cur_sched
            cur_sched="$(read_active_val "$sched_file" 2>/dev/null || true)"
            if [ "$cur_sched" = "none" ] && [ "$PROFILE" != "powersave" ]; then
                log_msg "SKIP" "io.$dname.scheduler uses 'none' (kept for hardware queuing)"
            else
                for cand in mq-deadline kyber bfq none; do
                    if list_has_option "$sched_file" "$cand"; then
                        chosen_sched="$cand"
                        break
                    fi
                done
                if [ -n "$chosen_sched" ]; then
                    safe_write "$sched_file" "$chosen_sched" "io.$dname.scheduler"
                fi
            fi
        fi

        if [ -e "$qdir/read_ahead_kb" ]; then
            safe_write "$qdir/read_ahead_kb" "$ra_kb" "io.$dname.read_ahead_kb"
        fi
        if [ -e "$qdir/add_random" ]; then
            safe_write "$qdir/add_random" "0" "io.$dname.add_random"
        fi
        if [ -e "$qdir/iostats" ]; then
            safe_write "$qdir/iostats" "0" "io.$dname.iostats"
        fi
    done
}

# 5. Safe TCP Network Tuning (no forced ECN to avoid carrier middlebox drops)
tune_net() {
    [ "${ENABLE_NET_TUNE:-1}" = "1" ] || {
        log_msg "INFO" "Network tuning disabled in config"
        return 0
    }

    local ipv4="$SNAPTUNE_PROC/sys/net/ipv4"
    [ -d "$ipv4" ] || return 0

    if [ -e "$ipv4/tcp_congestion_control" ] && [ -r "$ipv4/tcp_available_congestion_control" ]; then
        if list_has_option "$ipv4/tcp_available_congestion_control" "bbr"; then
            safe_write "$ipv4/tcp_congestion_control" "bbr" "net.tcp_congestion_control"
        elif list_has_option "$ipv4/tcp_available_congestion_control" "cubic"; then
            safe_write "$ipv4/tcp_congestion_control" "cubic" "net.tcp_congestion_control"
        fi
    fi

    if [ -e "$ipv4/tcp_slow_start_after_idle" ]; then
        safe_write "$ipv4/tcp_slow_start_after_idle" "0" "net.tcp_slow_start_after_idle"
    fi
}

# Internal runner (caller holds lock when DRY_RUN != 1)
apply_all_locked() {
    COUNT_APPLIED=0
    COUNT_UNCHANGED=0
    COUNT_SKIPPED=0
    COUNT_FAILED=0

    load_config
    sync_backup_boot_id

    log_msg "INFO" "=== SnapTune apply start (profile=$PROFILE, dry_run=$DRY_RUN) ==="
    tune_sched
    tune_adreno
    tune_vm
    tune_io
    tune_net
    log_msg "INFO" "=== SnapTune apply done: applied=$COUNT_APPLIED unchanged=$COUNT_UNCHANGED skipped=$COUNT_SKIPPED failed=$COUNT_FAILED ==="
    return 0
}

# Apply all enabled subsystems with locking
apply_all() {
    if [ "$DRY_RUN" != "1" ]; then
        if ! acquire_lock; then
            log_msg "ERROR" "Could not acquire lock (another SnapTune instance active)"
            return 2
        fi
        trap 'release_lock' EXIT INT TERM
    fi

    apply_all_locked
    local rc=$?

    if [ "$DRY_RUN" != "1" ]; then
        release_lock
        trap - EXIT INT TERM
    fi
    return $rc
}

# Atomically set profile and apply (no lock race)
set_and_apply_profile() {
    local target="$1"
    case "$target" in
        powersave|balanced|performance) ;;
        *) return 1 ;;
    esac

    init_dirs || return 1
    if ! acquire_lock; then
        log_msg "ERROR" "Could not acquire lock while switching profile"
        return 2
    fi
    trap 'release_lock' EXIT INT TERM

    set_config_key "PROFILE" "$target" || {
        release_lock
        trap - EXIT INT TERM
        return 1
    }
    apply_all_locked
    local rc=$?

    release_lock
    trap - EXIT INT TERM
    return $rc
}

# Cycle profile cleanly (used by action.sh)
cycle_profile() {
    init_dirs || return 1
    if ! acquire_lock; then
        printf 'ERROR: Another SnapTune instance is running.\n' >&2
        return 2
    fi
    trap 'release_lock' EXIT INT TERM

    load_config
    local next_profile
    case "$PROFILE" in
        balanced)    next_profile="performance" ;;
        performance) next_profile="powersave" ;;
        *)           next_profile="balanced" ;;
    esac

    set_config_key "PROFILE" "$next_profile" || {
        release_lock
        trap - EXIT INT TERM
        printf 'ERROR: Failed updating profile\n' >&2
        return 1
    }
    printf 'SnapTune: switching profile -> %s\n' "$next_profile"
    apply_all_locked
    local rc=$?

    release_lock
    trap - EXIT INT TERM
    printf 'Applied=%s Unchanged=%s Skipped=%s Failed=%s\n' \
        "$COUNT_APPLIED" "$COUNT_UNCHANGED" "$COUNT_SKIPPED" "$COUNT_FAILED"
    return $rc
}

# Read-only status summary
show_status() {
    load_config
    local soc_mfg soc_model android_ver sdk_ver kver ram_mb zram_state tcp_cc gpu_gov
    soc_mfg="$(getprop ro.soc.manufacturer 2>/dev/null || printf 'unknown')"
    soc_model="$(getprop ro.soc.model 2>/dev/null || printf 'unknown')"
    android_ver="$(getprop ro.build.version.release 2>/dev/null || printf 'unknown')"
    sdk_ver="$(getprop ro.build.version.sdk 2>/dev/null || printf 'unknown')"
    kver="$(uname -r 2>/dev/null || printf 'unknown')"
    ram_mb="$(get_ram_mb)"
    zram_state="inactive"
    is_zram_active && zram_state="active"
    tcp_cc="$(read_active_val "$SNAPTUNE_PROC/sys/net/ipv4/tcp_congestion_control" 2>/dev/null || printf 'n/a')"
    gpu_gov="$(read_active_val "$SNAPTUNE_SYS/class/kgsl/kgsl-3d0/devfreq/governor" 2>/dev/null || printf 'n/a')"

    printf 'SnapTune Core v1.0.0\n'
    printf '--------------------\n'
    printf 'Root Manager : %s\n' "$(detect_root_mgr)"
    printf 'SoC          : %s %s\n' "${soc_mfg:-unknown}" "${soc_model:-unknown}"
    printf 'Android      : %s (SDK %s)\n' "${android_ver:-unknown}" "${sdk_ver:-unknown}"
    printf 'Kernel       : %s\n' "$kver"
    printf 'RAM / ZRAM   : %s MB / %s\n' "$ram_mb" "$zram_state"
    printf 'Profile      : %s\n' "$PROFILE"
    printf 'Toggles      : sched=%s adreno=%s vm=%s io=%s net=%s log=%s\n' \
        "$ENABLE_SCHED_TUNE" "$ENABLE_ADRENO_TUNE" "$ENABLE_VM_TUNE" \
        "$ENABLE_IO_TUNE" "$ENABLE_NET_TUNE" "$LOG_ENABLED"
    printf 'Adreno Gov   : %s\n' "$gpu_gov"
    printf 'TCP CC       : %s\n' "$tcp_cc"
    printf 'CPU Policies :\n'
    local p pn pg
    for p in "$SNAPTUNE_SYS"/devices/system/cpu/cpufreq/policy*; do
        [ -d "$p" ] || continue
        pn="${p##*/}"
        pg="$(read_active_val "$p/scaling_governor" 2>/dev/null || printf 'n/a')"
        printf '  - %s: %s\n' "$pn" "$pg"
    done
    if [ -f "$SNAPTUNE_BACKUP" ]; then
        local bcnt
        bcnt="$(wc -l < "$SNAPTUNE_BACKUP" 2>/dev/null | tr -d ' \t\r\n')"
        printf 'Backup Nodes : %s\n' "${bcnt:-0}"
    else
        printf 'Backup Nodes : 0\n'
    fi
}

# Safe diagnostic export for GitHub Issues (no IMEI / serial / personal identifiers)
show_diag() {
    show_status
    printf '\nAvailable Adreno Govs : %s\n' \
        "$(cat "$SNAPTUNE_SYS/class/kgsl/kgsl-3d0/devfreq/available_governors" 2>/dev/null || printf 'n/a')"
    printf 'Available TCP CC      : %s\n' \
        "$(cat "$SNAPTUNE_PROC/sys/net/ipv4/tcp_available_congestion_control" 2>/dev/null || printf 'n/a')"
    printf 'Block Devices         :\n'
    local d dn sc ra
    for d in "$SNAPTUNE_SYS"/block/*; do
        [ -d "$d" ] || continue
        dn="${d##*/}"
        case "$dn" in
            sd[a-z]|sd[a-z][a-z]|mmcblk[0-9]|nvme[0-9]*n[0-9]*)
                sc="$(read_active_val "$d/queue/scheduler" 2>/dev/null || printf 'n/a')"
                ra="$(read_active_val "$d/queue/read_ahead_kb" 2>/dev/null || printf 'n/a')"
                printf '  - %s: sched=%s read_ahead_kb=%s\n' "$dn" "$sc" "$ra"
                ;;
        esac
    done
    if [ -f "$SNAPTUNE_LOG" ]; then
        printf '\nRecent Log (last 20 lines):\n'
        tail -n 20 "$SNAPTUNE_LOG" 2>/dev/null || true
    fi
}
