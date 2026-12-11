# Tuning

This page lists every change that affects performance or power, why it is there, and what we know about its
effect.

## Principles

1. **Measure on the device before claiming a benefit.** Where no measurement exists, this page says so.
2. **Do not duplicate what the vendor already does.** A compile-time default that the firmware overwrites
   at boot is noise. We check the running system first.
3. **One change per build.** A change that cannot be isolated cannot be evaluated or blamed.
4. **Prefer stock behaviour when in doubt.** Defaults are chosen on risk, not on expected gain.

## Where performance is decided on this phone

The kernel image is one part of the system. On the OnePlus 15R the components that set frame rate, heat and
input latency are stock vendor modules, which this project loads unchanged:

- CPU frequency selection and task placement: Qualcomm WALT (`sched_walt`) and the OnePlus scheduling
  modules (`oplus_bsp_sched_assist`, `oplus_bsp_frame_boost`, `oplus_bsp_game_opt` and others).
- GPU: the Adreno driver (`msm_kgsl`).
- Thermal limits: the Qualcomm and OnePlus thermal modules.
- Memory compression: the OnePlus zram modules.

A kernel image can change the code those modules call into, and the defaults they do not override. It
cannot raise a thermal limit or change a governor decision. Expect sustained frame rate and temperature to
match stock.

## Observations on the device

Read from a OnePlus 15R on `CPH2767_17.0.1.200` on 2026-12-11. The phone was running the predecessor kernel
(same base tree, ThinLTO, all 18 base tuning patches). These values decide what is worth changing.

| Observation | Value | Consequence |
|---|---|---|
| cpufreq governor | `walt` on both policies (CPUs 0-5 and 6-7) | Frequency selection is vendor code. |
| `sched_ext` state | `disabled` while idle | No BPF scheduler is active in normal use. |
| EEVDF base slice | 2 800 000 ns | Stock value. Nothing overrides it, so `sched_slice` takes effect. |
| Scheduler migration cost | 500 000 ns | Stock value. |
| `vm.compaction_proactiveness` | 0 | Set by the vendor boot scripts. A kernel default would change nothing. |
| `vm.watermark_boost_factor` | 0 | Set by `init.rc` and a vendor script. A kernel default would change nothing. |
| MGLRU (`lru_gen/enabled`) | `0x0000` | Turned off at run time by the OnePlus memory daemon, although the kernel enables it at boot. |
| `pm_freeze_timeout` | OnePlus init writes 10 000 ms | With `reduce_freeze_timeout` applied the value stays at 1 000 ms and the write is ignored. |
| `workqueue.power_efficient` | `N`, not set on the kernel command line | `wq_power_efficient` changes it. |
| TCP congestion control, qdisc | `bbr3`, `fq_codel` | The kernel defaults are in effect; the firmware does not override them. |
| `net.core.rmem_max`, `wmem_max` | 16 MiB, 8 MiB | Set by the firmware. The socket memory patch only changes the default buffer size. |
| `/data`, `/metadata` | f2fs | The f2fs patches apply to user data. |
| `/mnt/vendor/persist` | ext4 | The only mounted filesystem the ext4 commit patch reaches. |
| Swap | 12 GiB zram, `vm.swappiness` 100, `vm.page-cluster` 0 | Managed by the vendor. Not touched. |
| I/O scheduler | `mq-deadline`, read-ahead 512 KiB | Set by the firmware. |

Suspend statistics after six hours of use on the predecessor kernel: 99 successful suspends and 259 failed
attempts, 240 of them at the freeze step. In the part of the kernel log that was still available, every
freeze failure was an abort on a pending wakeup, which is normal; none was a timeout. The 1-second freeze
timeout therefore did not cause a failure we could observe.

## Base tuning set

Eighteen patches from the WildKernels collection, applied when `tuning` is on. `tuning_skip` names the ones
to leave out. No frame-rate or battery effect has been measured for any of them.

| Patch | Change | Default | Notes |
|---|---|---|---|
| `reduce_freeze_timeout` | Freezer gives up after 1 s instead of 20 s and ignores writes to `/sys/power/pm_freeze_timeout` | **Left out** | OnePlus sets 10 s at boot on purpose; the patch overrides that. No timeout was observed with it, and no benefit was measured. |
| `increase_ext4_default_commit_age` | ext4 journal commit every 30 s instead of 5 s | **Left out** | Reaches only `/mnt/vendor/persist` on this phone. Nothing to gain, and up to 30 s of updates to lose on a crash. |
| `reduce_cache_pressure` | `vfs_cache_pressure` default 100 to 50 | Applied | In effect on the device (reads 50). |
| `disable_cache_hot_buddy` | Scheduler feature `CACHE_HOT_BUDDY` off | Applied | In effect on the device. Affects load balancing of one task per run queue, not wakeup placement. |
| `reduce_gc_thread_sleep_time` | f2fs urgent GC sleep 500 ms to 50 ms | Applied | Only while f2fs is in urgent GC mode. |
| `f2fs_reduce_congestion` | f2fs congestion wait 20 ms to 6 ms | Applied | |
| `f2fs_enlarge_min_fsync_blocks` | f2fs in-place-update fsync threshold 8 to 20 blocks | Applied | Changes which write path small fsyncs take. |
| `minimise_wakeup_time` | Alarm timer holds a wakeup source only as long as needed | Applied | |
| `avoid_extra_s2idle_wake_attempts` | One s2idle wake per suspend abort | Applied | |
| `reduce_pci_pme_wakeups` | PCI PME poll every 4 s instead of 1 s | Applied | |
| `increase_sk_mem_packets` | Socket memory quantum 256 to 1024 packets | Applied | The firmware sets the maximum buffer sizes itself; only the default changes. |
| `mem_opt_prefetch` | Prefetch in the arm64 user-copy template | Applied | Affects `copy_to_user` and `copy_from_user` only. |
| `clear_page_16bytes_align` | Aligns `clear_page()` to 16 bytes | Applied | |
| `optimized_mem_operations` | Changes to generic `lib/string.c` routines | Applied | Largely inactive on arm64, which provides its own `memcpy` and `memset`. |
| `int_sqrt` | Faster integer square root | Applied | |
| `file_struct_8bytes_align` | `struct file` alignment attribute 4 to 8 | Applied | No layout change on arm64. |
| `silence_irq_cpu_logspam` | IRQ affinity warning becomes a debug message | Applied | |
| `silence_system_logspam` | Drops kernel-log lines written by `healthd`, `logd` and `dashd` | Applied | Makes charging problems harder to debug. |

## Other defaults

| Input | Change | State |
|---|---|---|
| `wq_power_efficient` (on) | `CONFIG_WQ_POWER_EFFICIENT_DEFAULT=y`: work queued on power-efficient workqueues may run on a CPU that is already awake | Changes a value the firmware leaves at `N`. Effect on battery not measured. |
| `bbrv3` (on) | BBRv3 as default congestion control, `fq_codel` as default qdisc | In effect on the device. BBR governs TCP sent from the phone; real-time game traffic is UDP and is not affected by it. |
| `sched_slice` (off) | EEVDF base slice 2.8 ms to 2.0 ms on eight cores | Takes effect (see observations). Not yet run on the device. Evaluate it as a separate build. |
| `sdp_900ma` (on) | 900 mA instead of 500 mA on a standard USB data port | The phone's device tree has the property the driver edits (`oplus_spec,input-power-mw`, SDP entry 2500 mW). Charging current not yet measured on the device. |

## Evaluated and not included

| Proposal | Reason |
|---|---|
| Proactive compaction off, watermark boosting off | The firmware already sets both to 0 at boot. |
| Scheduler migration cost 500 µs to 50 µs | Makes idle CPUs run new-idle balancing far more often. More scheduler work and power, no measurement supporting it. |
| `TCP_NODELAY` by default for every socket | Applications that need it already set it. For everything else it means more small packets. Game traffic is UDP. |
| Raising the ThinLTO import limit | Larger image, unmeasured benefit, and a different binary from the recipe that has run on the device. |
| Removing "desktop" filesystems to save space | None of them is enabled in the stock configuration, so there is nothing to remove. |
| Forcing MGLRU on | The vendor turns it off on purpose and tunes its own reclaim. |
| Lifting the unsigned-module symbol restriction | Part of a combination that did not boot. See [validation.md](validation.md). |
| Filtering more kernel-log lines | Part of the same combination. |

## How to evaluate a change

1. Build two kernels that differ in exactly one input.
2. Flash the first. Let the phone cool to the same starting temperature before each session.
3. Run the same workload for at least 20 minutes: same game, same map or scene, same graphics settings,
   same network, same brightness, charger disconnected.
4. Record frame times and temperature with the same tool in both sessions.
5. Repeat for the second kernel, then repeat both once more. A difference smaller than the difference
   between two runs of the same kernel is not a result.
6. For battery changes, compare overnight idle drain with the same apps installed and the same radios on,
   and read `/sys/power/suspend_stats` (printed by `verify-device.sh`).

Record the outcome in [validation.md](validation.md), including results that show no difference.
