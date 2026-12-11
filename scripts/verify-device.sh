#!/system/bin/sh
# On-device check for the OnePlus 15R after flashing. Run as root:  su -c sh verify-device.sh
# Read-only: it changes nothing on the phone. Attach the output when reporting a result (docs/validation.md).
set -u

echo "=== KERNEL ==="
cat /proc/version
echo "uname -r: $(uname -r)   uname -v: $(uname -v)"
echo "(both must equal the first line above; if not, a module is rewriting uname at run time)"

echo "=== DEVICE ==="
echo "Model: $(getprop ro.product.model) | Build: $(getprop ro.build.display.id) | Slot: $(getprop ro.boot.slot_suffix)"

echo "=== ROOT ==="
KSUD=/data/adb/ksud; [ -x "$KSUD" ] || KSUD=ksud
"$KSUD" -V 2>/dev/null || echo "ksud not installed yet (install the KernelSU manager APK shipped with this build)"
pm list packages 2>/dev/null | grep -E 'me.weishu.kernelsu' || echo "KernelSU manager package not installed"

echo "=== /proc/config.gz ==="
# By design this is a stock configuration, not this build's own (which is final.config in the build
# artifact). The lines below therefore show stock values, for example CONFIG_LTO_NONE=y.
CFG=$(zcat /proc/config.gz 2>/dev/null)
echo "$CFG" | grep -E '^CONFIG_(LTO_CLANG_(FULL|THIN)|LTO_NONE|RUST|AUTOFDO_CLANG|NTSYNC|ASHMEM|PREEMPT|HZ|DEFAULT_TCP_CONG|DEFAULT_NET_SCH|WQ_POWER_EFFICIENT_DEFAULT|MODULE_SIG_PROTECT)='
LEAKS=$(echo "$CFG" | grep -cE 'CONFIG_KSU|CONFIG_KPM|NOMOUNT|CONFIG_BBG|SUSFS|KernelSU|SukiSU|baseband')
echo "root-related lines visible in /proc/config.gz: $LEAKS (must be 0)"

echo "=== DEFAULTS ==="
# Vendor init scripts may overwrite any of these after boot; the values here are what is in effect now.
sysctl net.ipv4.tcp_congestion_control net.core.default_qdisc vm.vfs_cache_pressure \
       vm.compaction_proactiveness vm.watermark_boost_factor 2>&1
# debugfs is not mounted on this phone after boot; the line is printed only if it has been mounted by hand.
[ -r /sys/kernel/debug/sched/base_slice_ns ] && echo "sched base_slice_ns: $(cat /sys/kernel/debug/sched/base_slice_ns) (stock 2800000)"
[ -r /sys/module/workqueue/parameters/power_efficient ] && echo "workqueue.power_efficient: $(cat /sys/module/workqueue/parameters/power_efficient)"
[ -r /sys/power/pm_freeze_timeout ] && echo "pm_freeze_timeout: $(cat /sys/power/pm_freeze_timeout) ms (OnePlus init sets 10000)"
[ -r /sys/kernel/mm/lru_gen/enabled ] && echo "lru_gen enabled: $(cat /sys/kernel/mm/lru_gen/enabled) (the OnePlus memory daemon sets 0x0000)"

echo "=== CHARGING ==="
[ -r /proc/sdp900ma ] && { echo "/proc/sdp900ma:"; cat /proc/sdp900ma; } || echo "/proc/sdp900ma not present (900 mA data-port charging is off in this build)"

echo "=== SUSPEND ==="
for f in success fail failed_freeze failed_suspend last_failed_step; do
  [ -r /sys/power/suspend_stats/$f ] && echo "$f: $(cat /sys/power/suspend_stats/$f)"
done
echo "freeze timeouts in the kernel log: $(dmesg | grep -cE 'Freezing .* failed after') (aborts on a pending wakeup are normal and not counted)"

echo "=== RUNTIME ==="
echo "LSM: $(cat /sys/kernel/security/lsm)"
echo "SELinux: $(getenforce)"
echo "Loaded modules: $(lsmod | wc -l) (stock build on this phone: about 684)"
echo "BTF: $(ls -la /sys/kernel/btf/vmlinux 2>&1)"
ls -la /dev/ashmem* /dev/ntsync 2>&1
lsmod | grep -E '^(rust_binder|zram) ' || true

echo "=== CPU FREQUENCY ==="
# The vendor post-boot script sets "walt". "powersave" means that script took its fallback path and the
# phone is pinned to its lowest frequency: reboot, or run  sh /vendor/bin/init.kernel.post_boot.sh  as root.
for p in /sys/devices/system/cpu/cpufreq/policy*; do
  echo "$(basename $p): governor=$(cat $p/scaling_governor) cur=$(cat $p/scaling_cur_freq) max=$(cat $p/scaling_max_freq)"
done
echo "core_ctl enabled: $(cat /sys/devices/system/cpu/cpu0/core_ctl/enable 2>/dev/null) (1 after the post-boot script has run)"

echo "=== SCHEDULER AND BTF ==="
echo "sched_ext: state=$(cat /sys/kernel/sched_ext/state 2>/dev/null) enable_seq=$(cat /sys/kernel/sched_ext/enable_seq 2>/dev/null) (enable_seq counts how often a BPF scheduler was enabled since boot)"
echo "BTF objects in /sys/kernel/btf: $(ls /sys/kernel/btf 2>/dev/null | wc -l) (vmlinux plus the modules whose BTF matched this kernel)"
echo "kfunc registrations refused for missing module BTF: $(dmesg | grep -c 'missing module BTF, cannot register kfunc')"

echo "=== KERNEL LOG ==="
# The kernel log is a ring buffer: run this within a minute or two of boot to see boot-time messages.
echo "log window: $(dmesg | head -n 1 | cut -c1-15) .. $(dmesg | tail -n 1 | cut -c1-15)"
echo "modules loaded despite a symbol CRC mismatch (expected, see docs/design.md): $(dmesg | grep 'disagrees about version' | sed -E 's/^\[[ 0-9.]+\] //' | cut -d: -f1 | sort -u | wc -l)"
echo "modules refused for a protected symbol (six are expected): $(dmesg | grep 'Protected symbol' | sed -E 's/^\[[ 0-9.]+\] //' | cut -d: -f1 | sort -u | tr '\n' ' ')"
echo "kernel modules not from the firmware: $(lsmod | grep -E '^(KernelPatchModule|kpm)' | cut -d' ' -f1 | tr '\n' ' ')"
echo "--- serious messages (case-sensitive; an empty list is the expected result) ---"
dmesg | grep -E 'Internal error: Oops|Unable to handle kernel|Kernel panic|CFI failure|Unknown symbol|(^|[^A-Za-z_])BUG: |BTF.*(invalid|failed to validate)|ashmem.*(error|fail)' | tail -n 20 || true
echo "--- WARNING traces, by location ---"
dmesg | grep -E 'WARNING: CPU' | sed -E 's/^\[[ 0-9.]+\] WARNING: CPU: [0-9]+ PID: [0-9]+ at //' | sort | uniq -c | sort -rn | head -n 10 || true
