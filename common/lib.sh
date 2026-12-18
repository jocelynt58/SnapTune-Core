#!/system/bin/sh
# SnapTune Core - Shared POSIX sh library
# Compatible with Android mksh, BusyBox ash, dash, and Toybox utilities.

SNAPTUNE_ID="snaptune_core"

# Lock system paths in production; allow overrides only when SNAPTUNE_TEST_MODE=1
if [ "${SNAPTUNE_TEST_MODE:-0}" = "1" ]; then
    SNAPTUNE_DATA="${SNAPTUNE_DATA:-/data/adb/snaptune}"
    SNAPTUNE_SYS="${SNAPTUNE_SYS:-/sys}"
    SNAPTUNE_PROC="${SNAPTUNE_PROC:-/proc}"
    SNAPTUNE_RUN="${SNAPTUNE_RUN:-/dev/snaptune}"
else
    SNAPTUNE_DATA="/data/adb/snaptune"
    SNAPTUNE_SYS="/sys"
    SNAPTUNE_PROC="/proc"
    SNAPTUNE_RUN="/dev/snaptune"
fi

SNAPTUNE_CONF="$SNAPTUNE_DATA/snaptune.conf"
SNAPTUNE_LOG="$SNAPTUNE_DATA/snaptune.log"
SNAPTUNE_BACKUP="$SNAPTUNE_DATA/backup.tsv"
SNAPTUNE_BOOTID_FILE="$SNAPTUNE_DATA/backup.boot_id"
SNAPTUNE_LOCK="$SNAPTUNE_RUN.lock"
SNAPTUNE_MAX_LOG_BYTES=262144

# Runtime counters (global, updated without piped subshells)
COUNT_APPLIED=0
COUNT_UNCHANGED=0
COUNT_SKIPPED=0
COUNT_FAILED=0

# Defaults (always reset before config load)
PROFILE="balanced"
ENABLE_SCHED_TUNE=1
ENABLE_ADRENO_TUNE=1
ENABLE_VM_TUNE=1
ENABLE_IO_TUNE=1
ENABLE_NET_TUNE=1
LOG_ENABLED=1
DRY_RUN=0

# Ensure base state directory exists safely (refuse symlinks)
init_dirs() {
    if [ -L "$SNAPTUNE_DATA" ]; then
        return 1
    fi
    mkdir -p "$SNAPTUNE_DATA" 2>/dev/null || return 1
    chmod 700 "$SNAPTUNE_DATA" 2>/dev/null || true

    if [ -L "$SNAPTUNE_RUN" ]; then
        return 1
    fi
    mkdir -p "$SNAPTUNE_RUN" 2>/dev/null || true
    chmod 700 "$SNAPTUNE_RUN" 2>/dev/null || true
    return 0
}

# Rotate log safely when > 256 KB
rotate_log_if_needed() {
    [ -f "$SNAPTUNE_LOG" ] || return 0
    [ -L "$SNAPTUNE_LOG" ] && return 0
    local sz
    sz="$(wc -c < "$SNAPTUNE_LOG" 2>/dev/null | tr -d ' \t\r\n')"
    case "$sz" in
        ''|*[!0-9]*) return 0 ;;
    esac
    if [ "$sz" -gt "$SNAPTUNE_MAX_LOG_BYTES" ]; then
        mv -f "$SNAPTUNE_LOG" "$SNAPTUNE_LOG.old" 2>/dev/null || true
    fi
}

log_msg() {
    local level="$1"
    shift
    local msg="$*"
    if [ "${DRY_RUN:-0}" = "1" ]; then
        printf '[%s] %s\n' "$level" "$msg"
        return 0
    fi
    [ "${LOG_ENABLED:-1}" = "1" ] || return 0
    [ -L "$SNAPTUNE_LOG" ] && return 0
    [ -d "$SNAPTUNE_DATA" ] || return 0
    rotate_log_if_needed
    local ts
    ts="$(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null || printf 'unknown-time')"
    printf '%s [%s] %s\n' "$ts" "$level" "$msg" >> "$SNAPTUNE_LOG" 2>/dev/null || true
    chmod 600 "$SNAPTUNE_LOG" 2>/dev/null || true
}

# Atomic POSIX directory lock with symlink protection & stale-PID recovery
acquire_lock() {
    [ -L "$SNAPTUNE_LOCK" ] && return 1
    local tries=0
    local max_tries=10
    local old_pid=""
    while [ "$tries" -lt "$max_tries" ]; do
        if mkdir "$SNAPTUNE_LOCK" 2>/dev/null; then
            printf '%s\n' "$$" > "$SNAPTUNE_LOCK/pid" 2>/dev/null || true
            return 0
        fi
        [ -L "$SNAPTUNE_LOCK" ] && return 1
        if [ -f "$SNAPTUNE_LOCK/pid" ] && [ ! -L "$SNAPTUNE_LOCK/pid" ]; then
            old_pid="$(cat "$SNAPTUNE_LOCK/pid" 2>/dev/null | tr -d ' \t\r\n')"
            case "$old_pid" in
                ''|*[!0-9]*)
                    rm -rf "$SNAPTUNE_LOCK" 2>/dev/null || true
                    ;;
                *)
                    if ! kill -0 "$old_pid" 2>/dev/null; then
                        rm -rf "$SNAPTUNE_LOCK" 2>/dev/null || true
                    fi
                    ;;
            esac
        fi
        tries=$((tries + 1))
        sleep 1
    done
    return 1
}

# Release lock only if owned by current PID
release_lock() {
    [ -L "$SNAPTUNE_LOCK" ] && return 0
    if [ -f "$SNAPTUNE_LOCK/pid" ] && [ ! -L "$SNAPTUNE_LOCK/pid" ]; then
        local owner
        owner="$(cat "$SNAPTUNE_LOCK/pid" 2>/dev/null | tr -d ' \t\r\n')"
        if [ "$owner" = "$$" ]; then
            rm -rf "$SNAPTUNE_LOCK" 2>/dev/null || true
        fi
    fi
}

# Strict non-negative integer check
is_uint() {
    case "$1" in
        ''|*[!0-9]*) return 1 ;;
        *) return 0 ;;
    esac
}

# Strip CR and leading/trailing spaces/tabs
trim() {
    local v="$1"
    v="$(printf '%s' "$v" | tr -d '\r')"
    v="${v#"${v%%[! 	]*}"}"
    v="${v%"${v##*[! 	]}"}"
    printf '%s' "$v"
}

# Safe config loader: strict allowlist parser (never eval / source)
load_config() {
    PROFILE="balanced"
    ENABLE_SCHED_TUNE=1
    ENABLE_ADRENO_TUNE=1
    ENABLE_VM_TUNE=1
    ENABLE_IO_TUNE=1
    ENABLE_NET_TUNE=1
    LOG_ENABLED=1

    [ -f "$SNAPTUNE_CONF" ] || return 0
    [ -L "$SNAPTUNE_CONF" ] && return 0

    local line key val
    while IFS= read -r line || [ -n "$line" ]; do
        line="$(trim "$line")"
        case "$line" in
            ''|'#'*) continue ;;
            *'='*) ;;
            *) continue ;;
        esac
        key="$(trim "${line%%=*}")"
        val="$(trim "${line#*=}")"
        case "$key" in
            PROFILE)
                case "$val" in
                    powersave|balanced|performance) PROFILE="$val" ;;
                    *) log_msg "WARN" "Invalid PROFILE in config ('$val'), using balanced" ;;
                esac
                ;;
            ENABLE_SCHED_TUNE)
                case "$val" in 0|1) ENABLE_SCHED_TUNE="$val" ;; esac
                ;;
            ENABLE_ADRENO_TUNE)
                case "$val" in 0|1) ENABLE_ADRENO_TUNE="$val" ;; esac
                ;;
            ENABLE_VM_TUNE)
                case "$val" in 0|1) ENABLE_VM_TUNE="$val" ;; esac
                ;;
            ENABLE_IO_TUNE)
                case "$val" in 0|1) ENABLE_IO_TUNE="$val" ;; esac
                ;;
            ENABLE_NET_TUNE)
                case "$val" in 0|1) ENABLE_NET_TUNE="$val" ;; esac
                ;;
            LOG_ENABLED)
                case "$val" in 0|1) LOG_ENABLED="$val" ;; esac
                ;;
            *)
                # Unknown keys ignored safely
                ;;
        esac
    done < "$SNAPTUNE_CONF"
}

# Safely update a single key in snaptune.conf atomically
set_config_key() {
    local target_key="$1"
    local target_val="$2"

    case "$target_key" in
        PROFILE)
            case "$target_val" in
                powersave|balanced|performance) ;;
                *) return 1 ;;
            esac
            ;;
        ENABLE_SCHED_TUNE|ENABLE_ADRENO_TUNE|ENABLE_VM_TUNE|ENABLE_IO_TUNE|ENABLE_NET_TUNE|LOG_ENABLED)
            case "$target_val" in
                0|1) ;;
                *) return 1 ;;
            esac
            ;;
        *) return 1 ;;
    esac

    init_dirs || return 1
    [ -L "$SNAPTUNE_CONF" ] && return 1

    local tmp_conf="$SNAPTUNE_DATA/.snaptune.conf.tmp.$$"
    [ -L "$tmp_conf" ] && return 1
    rm -f "$tmp_conf" 2>/dev/null || true

    local found=0 raw key
    if [ -f "$SNAPTUNE_CONF" ]; then
        while IFS= read -r raw || [ -n "$raw" ]; do
            raw="$(printf '%s' "$raw" | tr -d '\r')"
            case "$raw" in
                ''|'#'*)
                    printf '%s\n' "$raw" >> "$tmp_conf" || { rm -f "$tmp_conf" 2>/dev/null; return 1; }
                    ;;
                *'='*)
                    key="$(trim "${raw%%=*}")"
                    if [ "$key" = "$target_key" ]; then
                        printf '%s=%s\n' "$target_key" "$target_val" >> "$tmp_conf" || { rm -f "$tmp_conf" 2>/dev/null; return 1; }
                        found=1
                    else
                        printf '%s\n' "$raw" >> "$tmp_conf" || { rm -f "$tmp_conf" 2>/dev/null; return 1; }
                    fi
                    ;;
                *)
                    printf '%s\n' "$raw" >> "$tmp_conf" || { rm -f "$tmp_conf" 2>/dev/null; return 1; }
                    ;;
            esac
        done < "$SNAPTUNE_CONF"
    fi

    if [ "$found" -eq 0 ]; then
        printf '%s=%s\n' "$target_key" "$target_val" >> "$tmp_conf" || { rm -f "$tmp_conf" 2>/dev/null; return 1; }
    fi

    chmod 600 "$tmp_conf" 2>/dev/null || true
    mv -f "$tmp_conf" "$SNAPTUNE_CONF" 2>/dev/null || {
        rm -f "$tmp_conf" 2>/dev/null || true
        return 1
    }
    return 0
}

# Read active value from sysfs/procfs; trims whitespace and extracts "[selected]" token
read_active_val() {
    local path="$1"
    [ -r "$path" ] || return 1
    local raw selected
    raw="$(cat "$path" 2>/dev/null | head -n 1)"
    raw="$(trim "$raw")"
    [ -n "$raw" ] || return 1
    case "$raw" in
        *'['*']'*)
            selected="$(printf '%s' "$raw" | sed -n 's/.*\[\([^][]*\)\].*/\1/p')"
            selected="$(trim "$selected")"
            if [ -n "$selected" ]; then
                printf '%s' "$selected"
                return 0
            fi
            ;;
    esac
    printf '%s' "$raw"
    return 0
}

# Reset backup if boot_id changed (e.g., after reboot or OTA update)
sync_backup_boot_id() {
    [ "${DRY_RUN:-0}" = "1" ] && return 0
    [ -L "$SNAPTUNE_BACKUP" ] && return 1
    [ -L "$SNAPTUNE_BOOTID_FILE" ] && return 1

    local cur_boot="" saved_boot=""
    if [ -r "$SNAPTUNE_PROC/sys/kernel/random/boot_id" ]; then
        cur_boot="$(cat "$SNAPTUNE_PROC/sys/kernel/random/boot_id" 2>/dev/null | tr -d ' \t\r\n')"
    fi
    if [ -r "$SNAPTUNE_BOOTID_FILE" ]; then
        saved_boot="$(cat "$SNAPTUNE_BOOTID_FILE" 2>/dev/null | tr -d ' \t\r\n')"
    fi

    if [ -n "$cur_boot" ] && [ "$cur_boot" != "$saved_boot" ]; then
        rm -f "$SNAPTUNE_BACKUP" 2>/dev/null || true
        printf '%s\n' "$cur_boot" > "$SNAPTUNE_BOOTID_FILE" 2>/dev/null || true
        chmod 600 "$SNAPTUNE_BOOTID_FILE" 2>/dev/null || true
        log_msg "INFO" "New boot_id detected; initialized fresh stock backup state."
    fi
    return 0
}

# Record original sysfs/procfs value ONCE per boot before first modification
backup_once() {
    local path="$1"
    [ "${DRY_RUN:-0}" = "1" ] && return 0
    [ -L "$SNAPTUNE_BACKUP" ] && return 0

    local tab existing_path orig
    tab="$(printf '\t')"

    if [ -f "$SNAPTUNE_BACKUP" ]; then
        while IFS="$tab" read -r existing_path _ || [ -n "$existing_path" ]; do
            if [ "$existing_path" = "$path" ]; then
                return 0
            fi
        done < "$SNAPTUNE_BACKUP"
    fi

    orig="$(read_active_val "$path")" || return 0
    case "$orig" in
        ''|*"$tab"*) return 0 ;;
    esac
    printf '%s\t%s\n' "$path" "$orig" >> "$SNAPTUNE_BACKUP" 2>/dev/null || true
    chmod 600 "$SNAPTUNE_BACKUP" 2>/dev/null || true
}

# Validate write/restore target belongs strictly under sysfs or proc/sys
is_allowed_node() {
    local path="$1"
    case "$path" in
        *'..'*|'') return 1 ;;
        "$SNAPTUNE_SYS"/*|"$SNAPTUNE_PROC"/sys/*) return 0 ;;
        *) return 1 ;;
    esac
}

# Safe write helper: allowlist, symlink guard, backup, write & readback check
safe_write() {
    local path="$1"
    local val="$2"
    local label="${3:-$path}"

    if ! is_allowed_node "$path"; then
        COUNT_SKIPPED=$((COUNT_SKIPPED + 1))
        log_msg "WARN" "Rejected non-sys/proc path: $path"
        return 1
    fi

    if [ ! -e "$path" ] || [ -L "$path" ]; then
        COUNT_SKIPPED=$((COUNT_SKIPPED + 1))
        return 1
    fi

    if [ -z "$val" ]; then
        COUNT_SKIPPED=$((COUNT_SKIPPED + 1))
        return 1
    fi

    local cur="" after=""
    cur="$(read_active_val "$path" 2>/dev/null || true)"
    if [ -n "$cur" ] && [ "$cur" = "$val" ]; then
        COUNT_UNCHANGED=$((COUNT_UNCHANGED + 1))
        log_msg "SKIP" "$label already '$val'"
        return 0
    fi

    if [ "${DRY_RUN:-0}" = "1" ]; then
        COUNT_APPLIED=$((COUNT_APPLIED + 1))
        log_msg "DRY" "$label: '${cur:-?}' -> '$val' ($path)"
        return 0
    fi

    backup_once "$path"

    if printf '%s\n' "$val" > "$path" 2>/dev/null; then
        after="$(read_active_val "$path" 2>/dev/null || true)"
        if [ -n "$after" ] && [ "$after" != "$val" ]; then
            COUNT_APPLIED=$((COUNT_APPLIED + 1))
            log_msg "WARN" "$label: requested '$val', kernel kept/clamped '$after'"
        else
            COUNT_APPLIED=$((COUNT_APPLIED + 1))
            log_msg "OK" "$label: '${cur:-?}' -> '$val'"
        fi
        return 0
    else
        COUNT_FAILED=$((COUNT_FAILED + 1))
        log_msg "WARN" "Failed writing '$val' to $label ($path)"
        return 1
    fi
}

# Restore every backed-up node strictly matching allowlist
restore_backups() {
    COUNT_APPLIED=0
    COUNT_UNCHANGED=0
    COUNT_SKIPPED=0
    COUNT_FAILED=0

    if [ ! -f "$SNAPTUNE_BACKUP" ] || [ -L "$SNAPTUNE_BACKUP" ]; then
        log_msg "INFO" "No backup file found to restore."
        return 0
    fi

    local tab path orig cur
    tab="$(printf '\t')"

    while IFS="$tab" read -r path orig || [ -n "$path" ]; do
        [ -n "$path" ] && [ -n "$orig" ] || continue
        if ! is_allowed_node "$path"; then
            COUNT_SKIPPED=$((COUNT_SKIPPED + 1))
            log_msg "WARN" "Skipping invalid backup path: $path"
            continue
        fi
        if [ ! -e "$path" ] || [ -L "$path" ]; then
            COUNT_SKIPPED=$((COUNT_SKIPPED + 1))
            continue
        fi
        cur="$(read_active_val "$path" 2>/dev/null || true)"
        if [ -n "$cur" ] && [ "$cur" = "$orig" ]; then
            COUNT_UNCHANGED=$((COUNT_UNCHANGED + 1))
            continue
        fi
        if printf '%s\n' "$orig" > "$path" 2>/dev/null; then
            COUNT_APPLIED=$((COUNT_APPLIED + 1))
            log_msg "RESTORE" "$path -> '$orig'"
        else
            COUNT_FAILED=$((COUNT_FAILED + 1))
            log_msg "WARN" "Failed restoring $path -> '$orig'"
        fi
    done < "$SNAPTUNE_BACKUP"
    return 0
}

# Check whether a token exists in a space-delimited sysfs list file (strips [])
list_has_option() {
    local file="$1"
    local target="$2"
    [ -r "$file" ] || return 1
    local content tok
    content="$(cat "$file" 2>/dev/null | tr -d '[]\r\n')"
    for tok in $content; do
        if [ "$tok" = "$target" ]; then
            return 0
        fi
    done
    return 1
}

# Detect Qualcomm / Snapdragon SoC accurately (avoids false positives like "samsung" or "sunxi")
detect_snapdragon() {
    local mfg model chipname board prod_board hw boot_hw soc_vendor soc_family cpu_hw
    mfg="$(getprop ro.soc.manufacturer 2>/dev/null | tr '[:upper:]' '[:lower:]')"
    model="$(getprop ro.soc.model 2>/dev/null | tr '[:upper:]' '[:lower:]')"
    chipname="$(getprop ro.hardware.chipname 2>/dev/null | tr '[:upper:]' '[:lower:]')"
    board="$(getprop ro.board.platform 2>/dev/null | tr '[:upper:]' '[:lower:]')"
    prod_board="$(getprop ro.product.board 2>/dev/null | tr '[:upper:]' '[:lower:]')"
    hw="$(getprop ro.hardware 2>/dev/null | tr '[:upper:]' '[:lower:]')"
    boot_hw="$(getprop ro.boot.hardware 2>/dev/null | tr '[:upper:]' '[:lower:]')"

    soc_vendor=""
    soc_family=""
    if [ -r "$SNAPTUNE_SYS/devices/soc0/vendor" ]; then
        soc_vendor="$(cat "$SNAPTUNE_SYS/devices/soc0/vendor" 2>/dev/null | tr '[:upper:]' '[:lower:]')"
    fi
    if [ -r "$SNAPTUNE_SYS/devices/soc0/family" ]; then
        soc_family="$(cat "$SNAPTUNE_SYS/devices/soc0/family" 2>/dev/null | tr '[:upper:]' '[:lower:]')"
    fi
    cpu_hw=""
    if [ -r "$SNAPTUNE_PROC/cpuinfo" ]; then
        cpu_hw="$(grep -i '^Hardware' "$SNAPTUNE_PROC/cpuinfo" 2>/dev/null | head -n 1 | tr '[:upper:]' '[:lower:]' || true)"
    fi

    case "$mfg" in
        *qualcomm*|*qti*|*snapdragon*) return 0 ;;
    esac
    case "$soc_vendor" in
        *qualcomm*|*qti*) return 0 ;;
    esac
    case "$soc_family" in
        *snapdragon*|*qualcomm*) return 0 ;;
    esac
    case "$hw" in
        qcom|qcom_*|qcom-*|*qualcomm*) return 0 ;;
    esac
    case "$boot_hw" in
        qcom|qcom_*|qcom-*|*qualcomm*) return 0 ;;
    esac
    case "$board" in
        msm[0-9]*|sdm[0-9]*|sm[0-9]*|apq[0-9]*|qcm[0-9]*|qcs[0-9]*|kona|lahaina|taro|kalama|pineapple|sun|canoe|parrot|crow|cliffs|bengal|holi|blair|volcano|milos|lito|atoll|trinket)
            return 0
            ;;
    esac
    case "$prod_board" in
        msm[0-9]*|sdm[0-9]*|sm[0-9]*|apq[0-9]*|qcm[0-9]*|qcs[0-9]*|kona|lahaina|taro|kalama|pineapple|sun|canoe|parrot|crow|cliffs|bengal|holi|blair|volcano|milos|lito|atoll|trinket)
            return 0
            ;;
    esac
    case "$model" in
        sm[0-9]*|sdm[0-9]*|msm[0-9]*|apq[0-9]*|qcm[0-9]*|qcs[0-9]*|qualcomm*|qti*|snapdragon*)
            return 0
            ;;
    esac
    case "$chipname" in
        sm[0-9]*|sdm[0-9]*|msm[0-9]*|apq[0-9]*|qcm[0-9]*|qcs[0-9]*|qualcomm*|qti*|snapdragon*)
            return 0
            ;;
    esac
    case "$cpu_hw" in
        *qualcomm*|*qti*|*snapdragon*|*" sm"[0-9]*|*" msm"[0-9]*|*" sdm"[0-9]*)
            return 0
            ;;
    esac
    return 1
}

# Read total RAM in MB (no leaked variables)
get_ram_mb() {
    local line="" k="" v="" kb=""
    if [ -r "$SNAPTUNE_PROC/meminfo" ]; then
        while IFS= read -r line || [ -n "$line" ]; do
            case "$line" in
                MemTotal:*)
                    read -r k v _ <<EOF
$line
EOF
                    kb="$v"
                    break
                    ;;
            esac
        done < "$SNAPTUNE_PROC/meminfo"
    fi
    if is_uint "$kb" && [ "$kb" -gt 0 ]; then
        printf '%s' "$((kb / 1024))"
    else
        printf '0'
    fi
}

# Detect root manager name
detect_root_mgr() {
    if [ "${KSU:-}" = "true" ] || [ -x /data/adb/ksud ]; then
        printf 'KernelSU'
    elif [ "${APATCH:-}" = "true" ] || [ -x /data/adb/apd ]; then
        printf 'APatch'
    elif [ -n "${MAGISK_VER_CODE:-}" ] || [ -x /data/adb/magisk/magisk ]; then
        printf 'Magisk'
    else
        printf 'Unknown'
    fi
}

# Check if ZRAM swap is currently active
is_zram_active() {
    [ -r "$SNAPTUNE_PROC/swaps" ] || return 1
    if grep -q 'zram' "$SNAPTUNE_PROC/swaps" 2>/dev/null; then
        return 0
    fi
    return 1
}
