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

echo "=== ERRORS IN DMESG ==="
dmesg | grep -iE 'Oops|BUG:|WARNING:|CFI failure|Kernel panic|disagrees about version|Unknown symbol|failed to load|BTF.*(fail|invalid|error)|ashmem.*err' | tail -n 25 || true
