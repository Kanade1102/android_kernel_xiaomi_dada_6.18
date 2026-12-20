# HMBird II (`sched_ext`) for OnePlus 13 (Linux 6.18)

Open-source kernel driver, Linux 6.18 GKI patches, WALT / Oplus scheduler compatibility fixes, and kernel configuration required to bring up and stabilize **HMBird II (`sched_ext`)** on the **OnePlus 13 (`PJZ110` / `SM8750` / `sun`)** running **Linux 6.18** and ColorOS 17.

---

## What Is Included (Open-Source Only)

### 1. Kernel Driver — `vendor_ext/oplus_bsp_sched_ext/`
GPLv2 kernel module (`oplus_bsp_sched_ext.ko`):
- **`Kbuild` / `main.c`**: Module build rules and initialization entry point.
- **`hmbird_kfunc.c` / `hmbird_kfunc.h`**: BPF kfuncs exposed to `sched_ext` programs (`hb_bpf_is_ux`, `hb_bpf_cpuperf_set`, etc.), with remote-CPU frequency update support enabled.
- **`hmbird_op16_compat.c` / `trace_hmbird_op16.h`**: ColorOS 17 / OnePlus 16 compatibility layer providing 16 additional kfuncs, 9 `tp_btf` tracepoints, and the Linux 6.18 `find_user_dsq(sch, dsq_id)` ABI adaptation.
- **`hmbird_II/`**:
  - `hmbird_II.c` / `hmbird_II.h`: Core HMBird II scheduler integration and cluster topology management.
  - `hmbird_II_freqgov.c` / `hmbird_II_freqgov.h` / `hmbird_II_bpf.h`: `hmbird` cpufreq governor (`mul_tl` target-load scaling, frequency policy) with `HMBIRD_CPUFREQ_MAGIC_BIT` (`1U << 16`) isolating HMBird flags from `SCHED_CPUFREQ_IOWAIT == 1`.
  - `hmbird_II_sysctl.c`, `hmbird_II_critical_task_monitor.c`, `hmbird_II_shadow_tick.c`: Sysctl controls, critical task anti-starvation monitor, and shadow tick timer.
- **`hmbird_CameraScene/`**: Camera scene scheduling controls and tracepoints.
- **`hmbird_dfx.c` / `hmbird_minidump.c`**: Diagnostics, DFX counters, and minidump hooks.

### 2. GKI 6.18 Kernel Patches — `patches/hmbird-ii/`
- **`0001-bpf-verifier-rq-rcu-and-iter-widening.patch`**: Allows the Linux 6.18 BPF verifier to walk RCU pointers across `struct rq` anonymous unions (`donor`/`curr`) and widen iterator scalar bounds so all HMBird II BPF programs pass verification.
- **`0002-sched-fair-ignore-scx-in-vendor-newidle-retry.patch`**: Guards vendor `newidle` retry logic in `pick_next_task_fair()` so `ext_sched_class` tasks are never treated as CFS red-black tree entries during SCX teardown.

### 3. WALT & Oplus Out-of-Tree Driver Fixes — `scripts/`
- **`walt_fix.py`**: Prevents `sched-walt` from triggering `WALT_BUG("double dequeue detected")` during `SCX_ENABLING` / `SCX_DISABLING` transitions.
- **`oplus_fix.py`**: Updates `test_task_is_fair()` in `oplus_bsp_sched_assist` and `oplus_locking_strategy` to exclude `ext_sched_class` tasks (prevents `__rb_erase_color` NULL pointer dereference on detach).
- **`build_walt.sh`**: Builds WALT with `-DCONFIG_OPLUS_FEATURE_SCHED_EXT`.

### 4. Kernel Config Fragment — `perf/gki.conf`
Enables `CONFIG_DEBUG_INFO_BTF_MODULES`, `CONFIG_MODULE_ALLOW_BTF_MISMATCH`, and related options needed for `sched_ext` module BTF and kfuncs.

---

## Missing Components (Not Included in This Repository)

This repository provides **open-source kernel/driver components only**. The following items are **not included**:

1. **Base OnePlus 13 Linux 6.18 Kernel & Vendor Source Tree**
   - Full GKI 6.18 source tree, WALT / `sched_assist` / `frame_boost` headers, and their `Module.symvers` build outputs (`OP13_KERNEL_ROOT`).
2. **Proprietary Userspace BPF Loader & Scene Configurations**
   - `libhmbirdm.so` (proprietary userspace library containing the compiled HMBird II BPF objects).
   - `sys_hummingbird_scene_config.xml` (proprietary scene configuration XML).
3. **Userspace Scene Trigger & Runtime Governor Tuning**
   - Userspace service/daemon for scene attach/heartbeat/detach (`IOplusHmbirdService/default`) and runtime `hmbird/mul_tl` tuning.
4. **SELinux Policy Rules**
   - `sepolicy.rule` permissions required for userspace `hmbird` / `bpf` / `sched_ext` operations.

---

## License & Credits

- Kernel driver and patches are released under **GPL-2.0-only**.
- Author: **Shaosu** ([JlANBA/op13_kernel_6.18](https://github.com/JlANBA/op13_kernel_6.18))
- Special thanks and upstream repositories used:
  - **palazik**: [palazik/op13_kernel_6.18](https://github.com/palazik/op13_kernel_6.18) — OnePlus 13 Linux 6.18 GKI port & build framework
  - **walunt236**: [walunt236/op13_kernel_6.18](https://github.com/walunt236/op13_kernel_6.18) — OnePlus 13 6.18 performance & compatibility enhancements
  - **OnePlusOSS**: OnePlus open-source kernel / `oplus_bsp_sched_ext` base driver
