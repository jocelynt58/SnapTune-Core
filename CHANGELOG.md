# Changelog

## v1.0.0 (2026-12-18)
- Initial public release.
- Safe Qualcomm Snapdragon SoC detection (checks `ro.soc.manufacturer`, `ro.soc.model`, `ro.hardware.chipname`, `ro.board.platform`, `ro.product.board`, `ro.hardware`, `ro.boot.hardware`, `/sys/devices/soc0/*`, and `/proc/cpuinfo` with anchored model matching to prevent false positives such as Samsung/Exynos or Allwinner/sunxi).
- Dynamic CPU policy tuning supporting Qualcomm `walt`, `schedutil`, and `uag` without forcibly replacing OEM governors; preserves OEM RT `sched_util_clamp_min_rt_default` in `balanced`/`powersave` and raises conservatively in `performance` (never forces 1024).
- Adreno KGSL safe tuning (`idle_timer`, safe nap/clock defaults, optional conservative `adrenoboost` capped at level 1) with thermal throttling strictly preserved.
- RAM-scaled and ZRAM-aware VM tuning (`page-cluster=0` for ZRAM, safe swappiness `80`–`100`, `dirty_bytes` mutual-exclusion guard, `compaction_proactiveness` support for GKI 5.9+ kernels).
- Physical block I/O tuning (`sd*`, `mmcblk*`, `nvme*`) excluding `loop`/`ram`/`zram`/`dm`, preserving `none` on UFS MCQ hardware queuing when not in `powersave`, and choosing schedulers strictly from kernel-exposed options.
- Conservative TCP congestion tuning (uses `bbr` only when compiled into kernel, falls back to `cubic`; leaves `tcp_ecn` untouched for mobile carrier stability).
- Hardened config parser (strict `KEY=VALUE` allowlist, never runs `source`/`eval`, strips CRLF, atomic writes).
- Environment-variable path lockdown in production (`SNAPTUNE_TEST_MODE=1` required for path overrides).
- Per-boot `boot_id`-aware backup & instant `restore` with bracket stripping (`[mq-deadline] kyber none` -> `mq-deadline`) and post-write readback clamping detection.
- PID-owned atomic lock directory with symlink protection and stale-PID recovery, log rotation (256 KB cap), Magisk v28+/KernelSU/APatch `action.sh` profile cycler, and `snaptune` CLI utility.
