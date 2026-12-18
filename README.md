# SnapTune Core

**SnapTune Core** is a lightweight, transparent, and safety-first runtime optimizer module for **Qualcomm Snapdragon** devices running modern Android (**Android 12–17+**), compatible with **Magisk (v24+)**, **KernelSU**, and **APatch**.

> **Design Philosophy:** Zero placebo `build.prop` spam, zero `persist.*` pollution, zero forced thermal disabling, zero arbitrary overclocking/undervolting, and zero `source`/`eval` config injection risks.

---

## Features

- **Dynamic CPU Scheduler Tuning (`walt` / `schedutil` / `uag`)** — Probes `/sys/devices/system/cpu/cpufreq/policy*` dynamically (any core topology) and tunes governor rate limits without forcibly replacing Qualcomm's OEM governor. RT `uclamp` is preserved in `balanced`/`powersave` and only nudged conservatively up to `512` in `performance`.
- **Adreno KGSL Safe Tuning** — Adjusts `idle_timer` per profile, keeps standby power-saving flags safe (`force_clk_on=0`, `force_rail_on=0`, `force_no_nap=0`), preserves `msm-adreno-tz`, caps `adrenoboost` at `1` if exposed, and never disables thermal throttling.
- **RAM-Scaled & ZRAM-Aware VM Tuning** — Detects physical RAM and active ZRAM swap; keeps Android-friendly swappiness (`80`–`100` on ZRAM, `page-cluster=0`), guards against `dirty_bytes`/`dirty_ratio` mutual exclusion on GKI kernels, and scales `watermark_scale_factor`.
- **Hardware-Safe Block I/O Tuning** — Tunes only real storage devices (`sd*`, `mmcblk*`, `nvme*`), skips virtual devices (`loop`, `ram`, `zram`, `dm`), preserves `none` when active on UFS hardware queuing, and picks schedulers strictly from kernel-reported options.
- **Conservative TCP Tuning** — Uses `bbr` only when compiled into the kernel (falls back to `cubic`), disables idle slow-start, and leaves `tcp_ecn` untouched for mobile carrier stability.
- **Per-Boot Backup & Instant Restore** — Records original stock values once per `boot_id` and restores them instantly via `snaptune restore` (or simply uninstall + reboot for 100% stock state).
- **Action Button Support** — Tap **Action** inside Magisk v28+, KernelSU, or APatch to cycle profiles (`balanced` → `performance` → `powersave`).

---

## Installation

1. Download the latest flashable ZIP from **Releases** (ensure `module.prop` sits at the ZIP root—do not double-wrap in a folder).
2. Flash in **Magisk**, **KernelSU**, or **APatch**.
3. Reboot your device.
4. *(Optional)* Verify via Termux / ADB:
   ```sh
   su -c snaptune status
   ```

> **Non-Snapdragon check:** The installer aborts on non-Qualcomm SoCs. Advanced testers may explicitly override by creating `/data/adb/.snaptune_force` before flashing.

---

## CLI Usage

```sh
su -c snaptune status                        # Show SoC, profile, governors, RAM/ZRAM, backup count
su -c snaptune dry-run                       # Preview changes without modifying any node
su -c snaptune profile <powersave|balanced|performance>
su -c snaptune apply                         # Re-apply current /data/adb/snaptune/snaptune.conf
su -c snaptune restore                       # Revert backed-up stock sysfs/procfs values live
su -c snaptune diag                          # Safe diagnostic output for GitHub Issues
su -c snaptune log 50                        # View last 50 log lines
```

## Configuration

Edit `/data/adb/snaptune/snaptune.conf` (strict `KEY=VALUE` format, preserved across updates):

```ini
PROFILE=balanced
ENABLE_SCHED_TUNE=1
ENABLE_ADRENO_TUNE=1
ENABLE_VM_TUNE=1
ENABLE_IO_TUNE=1
ENABLE_NET_TUNE=1
LOG_ENABLED=1
```

## Safety & Limitations

- Does **not** bypass or disable thermal throttling, OEM battery protections, or SELinux enforcement.
- Does **not** modify `persist.*` properties or force `skiagl` (preserves native Vulkan / `skiavk` on modern Android).
- Does **not** use `source`/`eval` when reading config files; ignores unknown keys and locks production sysfs/procfs paths.
- Actual performance and battery impact vary by OEM kernel, SoC, cooling design, and workload. Absent or read-only sysfs nodes are skipped gracefully and logged.

## License

MIT License — see [LICENSE](LICENSE).
