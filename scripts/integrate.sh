#!/usr/bin/env bash
# Apply every source-level change to $KROOT/common.
# Strict by design: every upstream is verified against its pinned commit, every anchor is asserted, and any
# patch reject stops the build.
#
#   KROOT  workspace holding the repo-synced kernel tree ($KROOT/common is kernel/common)
#   WORK   scratch directory for the pinned upstream clones
#
# Inputs (all set by the workflow):
#   LTO                thin | full | none
#   RUST_MODE          keep  Rust stays on under LTO: Rust objects are compiled to native code, C code is LTO'd
#                      drop  Rust is turned off under LTO and the C ashmem driver replaces the Rust one
#   FULL_LTO_INLINE    link-time inline threshold for LTO=full, or "default" for LLVM's own threshold
#   KSU_CUSTOM_SIZE / KSU_CUSTOM_HASH   size and SHA-256 of the manager signing certificate the kernel trusts
#   WITH_KSU_QUIET     true | false   KernelSU prints nothing to the kernel log
#   WITH_HIDE_ADB      true | false   /dev/socket/adbd and @jdwp-control are not visible to app UIDs
#   WITH_SDP_900MA     true | false   900 mA instead of 500 mA on USB data ports
#   STOCK_CONFIG       path of the stock configuration to embed for /proc/config.gz
#   WITH_NTSYNC / WITH_BBRV3 / WITH_UNICODE   true | false
#   WITH_TUNING        true | false   base tuning set
#   TUNING_SKIP        base tuning patches to leave out, space-separated
#   WITH_SCHED_SLICE   true | false   shorter EEVDF base slice
#
# Order matters: KernelSU and SUSFS first (they modify fs/ and include/linux/), then NoMount, Baseband
# Guard and the rest.
set -euo pipefail
HERE=$(cd "$(dirname "$0")/.." && pwd)
source "$HERE/pins.env"
source "$HERE/scripts/lib.sh"
: "${KROOT:?}" "${WORK:?}"
K="$KROOT/common"
[ -d "$K/fs" ] || die "no kernel tree at $K"
mkdir -p "$WORK"
cd "$K"
LTO="${LTO:-thin}"
RUST_MODE="${RUST_MODE:-keep}"
KSU_PIN="$(ksu_pin)"
rust_kept && RUST_KEPT=true || RUST_KEPT=false
echo "LTO=$LTO  RUST_MODE=$RUST_MODE  rust kept: $RUST_KEPT  KernelSU @ ${KSU_PIN:0:12}"

# --------------------------------------------------------------------------------------------------------
say "1/14 fetch pinned upstreams"
clone_at "$KSU_REPO"           "$KROOT/KernelSU"        "$KSU_PIN" full
clone_at "$SUSFS_REPO"         "$WORK/susfs4ksu"        "$SUSFS_PIN"
clone_at "$WILD_PATCHES_REPO"  "$WORK/wild-patches"     "$WILD_PATCHES_PIN"
clone_at "$WILD_GKI_REPO"      "$WORK/wild-gki"         "$WILD_GKI_PIN"
WILD_SCRIPTS="$WORK/wild-gki/.github/scripts"
WP="$WORK/wild-patches/common"

# --------------------------------------------------------------------------------------------------------
say "2/14 KernelSU (tiann/KernelSU @ ${KSU_PIN:0:8}), built in"
KSU="$KROOT/KernelSU"
[ -f "$KSU/kernel/Kbuild" ] || die "KernelSU checkout missing kernel/Kbuild"

# The Kleaf sandbox has no git history, so KernelSU cannot derive its version there. Compute it here.
KSU_BASE="$(git -C "$KSU" merge-base HEAD origin/main 2>/dev/null || git -C "$KSU" rev-parse HEAD)"
KSU_COUNT="$(git -C "$KSU" rev-list --count "$KSU_BASE")"
KSU_VER=$((30000 + KSU_COUNT))
echo "$KSU_VER" > "$WORK/ksu-version.txt"
echo "KernelSU version: $KSU_VER (commit ${KSU_PIN:0:8}, base count $KSU_COUNT)"

python3 - "$KSU/kernel/Kbuild" "$KSU_VER" <<'PY'
import re, sys
p, ver = sys.argv[1], sys.argv[2]
s = open(p, encoding="utf-8").read()
s, n = re.subn(
    r'ifdef KSU_GIT_VERSION_VALID.*?endif',
    f'KSU_VERSION := {ver}\n$(info -- KernelSU version (pinned): $(KSU_VERSION))\nccflags-y += -DKSU_VERSION=$(KSU_VERSION)',
    s, count=1, flags=re.S
)
if n != 1:
    sys.exit(f"KernelSU Kbuild KSU_VERSION anchor moved (matches={n})")
open(p, "w", encoding="utf-8").write(s)
print(f"KernelSU Kbuild pinned to KSU_VERSION={ver}")
PY

if [ -n "${KSU_CUSTOM_SIZE:-}" ] && [ -n "${KSU_CUSTOM_HASH:-}" ]; then
  python3 - "$KSU/kernel/Kbuild" "$KSU_CUSTOM_SIZE" "$KSU_CUSTOM_HASH" <<'PY'
import re, sys
p, sz, h = sys.argv[1:4]
s = open(p, encoding="utf-8").read()
s, n1 = re.subn(r'^KSU_EXPECTED_SIZE\s*\?=\s*.*$', f'KSU_EXPECTED_SIZE ?= {sz}', s, count=1, flags=re.M)
s, n2 = re.subn(r'^KSU_EXPECTED_HASH\s*\?=\s*.*$', f'KSU_EXPECTED_HASH ?= {h}', s, count=1, flags=re.M)
if (n1, n2) != (1, 1):
    sys.exit(f"KernelSU Kbuild cert anchors moved: size={n1} hash={n2}")
open(p, "w", encoding="utf-8").write(s)
print(f"KernelSU Kbuild patched to custom manager cert: size={sz} hash={h}")
PY
fi

grep -E '^KSU_PACKAGE_NAME|^KSU_EXPECTED_(SIZE|HASH)' "$KSU/kernel/Kbuild"

[ -e drivers/kernelsu ] && die "drivers/kernelsu already exists"
ln -s "$(realpath --relative-to=drivers "$KSU/kernel")" drivers/kernelsu
printf '\nobj-$(CONFIG_KSU) += kernelsu/\n' >> drivers/Makefile
[ "$(grep -c '^endmenu' drivers/Kconfig)" = 1 ] || die "drivers/Kconfig does not have exactly one endmenu"
sed -i '/^endmenu/i source "drivers/kernelsu/Kconfig"' drivers/Kconfig
grep -q 'drivers/kernelsu/Kconfig' drivers/Kconfig || die "Kconfig hook not inserted"

# --------------------------------------------------------------------------------------------------------
say "3/14 SUSFS (gki-android16-6.12 @ ${SUSFS_PIN:0:8})"
UPSTREAM_KSU_PATCH="$WORK/susfs4ksu/kernel_patches/KernelSU/10_enable_susfs_for_ksu.patch"
VENDORED_KSU_PATCH="$WORK/wild-gki/.github/patches/susfs-ksu/10_enable_susfs_for_ksu.patch"
KSU_SUSFS_PATCH="$UPSTREAM_KSU_PATCH"
[ -f "$UPSTREAM_KSU_PATCH" ] || die "missing $UPSTREAM_KSU_PATCH"
if [ -f "$VENDORED_KSU_PATCH" ] && (cd "$KSU" && patch -p1 --dry-run --forward < "$VENDORED_KSU_PATCH" >/dev/null 2>&1); then
  KSU_SUSFS_PATCH="$VENDORED_KSU_PATCH"
  echo "[*] using WildKernels vendored 10_enable_susfs_for_ksu.patch"
else
  echo "[*] using upstream susfs4ksu 10_enable_susfs_for_ksu.patch"
fi
(cd "$KSU" && apply_patch "$KSU_SUSFS_PATCH")

# Fix selinux_hide.c -Wpointer-bool-conversion / static linkage on 6.6+ after 10_enable_susfs_for_ksu.patch
while IFS= read -r -d '' f; do
  if grep -q "extern void security_dump_masked_av_fn" "$f"; then
    echo "[*] patching $f (extern-function form)"
    sed -i 's/if (security_dump_masked_av_fn)/if (\&security_dump_masked_av_fn)/g' "$f"
    sed -i 's/if (security_dump_masked_av_fn != NULL)/if (\&security_dump_masked_av_fn != NULL)/g' "$f"
    sed -i 's/if (context_struct_compute_av_fn)/if (\&context_struct_compute_av_fn)/g' "$f"
    sed -i 's/if (context_struct_compute_av_fn != NULL)/if (\&context_struct_compute_av_fn != NULL)/g' "$f"
  elif grep -q "if (security_dump_masked_av_fn)" "$f"; then
    echo "[*] patching $f (pointer form)"
    sed -i 's/if (security_dump_masked_av_fn)/if (security_dump_masked_av_fn != NULL)/g' "$f"
    sed -i 's/if (context_struct_compute_av_fn)/if (context_struct_compute_av_fn != NULL)/g' "$f"
  fi
  if grep -q "^static int security_context_to_sid_with_policy" "$f"; then
    sed -i 's/^static int security_context_to_sid_with_policy/int security_context_to_sid_with_policy/g' "$f"
    sed -i 's/^static int security_sid_to_context_with_policy/int security_sid_to_context_with_policy/g' "$f"
    sed -i 's/^static void security_compute_av_user_with_policy/void security_compute_av_user_with_policy/g' "$f"
    sed -i 's/^static void __nocfi security_compute_av_user_with_policy/void __nocfi security_compute_av_user_with_policy/g' "$f"
  fi
done < <(find "$KSU" -name selinux_hide.c -not -path '*/.git/*' -print0)

# Optional: KernelSU prints nothing to the kernel log. Applied after 10_enable_susfs_for_ksu.patch so that
# the patch context stays untouched.
if [ "${WITH_KSU_QUIET:-true}" = true ]; then
  KLOG_H="$KSU/kernel/include/klog.h"
  [ -f "$KLOG_H" ] || die "missing $KLOG_H"
  cat > "$KLOG_H" <<'EOF'
#ifndef __KSU_H_KLOG
#define __KSU_H_KLOG

#include <linux/printk.h>

#ifdef pr_fmt
#undef pr_fmt
#define pr_fmt(fmt) fmt
#endif

#undef pr_info
#undef pr_notice
#undef pr_warn
#undef pr_err
#undef pr_alert
#undef pr_debug
#define pr_info(fmt, ...)   no_printk(KERN_INFO fmt, ##__VA_ARGS__)
#define pr_notice(fmt, ...) no_printk(KERN_NOTICE fmt, ##__VA_ARGS__)
#define pr_warn(fmt, ...)   no_printk(KERN_WARNING fmt, ##__VA_ARGS__)
#define pr_err(fmt, ...)    no_printk(KERN_ERR fmt, ##__VA_ARGS__)
#define pr_alert(fmt, ...)  no_printk(KERN_ALERT fmt, ##__VA_ARGS__)
#define pr_debug(fmt, ...)  no_printk(KERN_DEBUG fmt, ##__VA_ARGS__)

#endif
EOF
  echo "KernelSU klog.h silenced (WITH_KSU_QUIET=true)"
fi

# Core kernel SUSFS files and 50_add_susfs_in_gki-android16-6.12.patch
PATCH=50_add_susfs_in_gki-android16-6.12.patch
cp "$WORK/susfs4ksu/kernel_patches/fs/"*             fs/
cp "$WORK/susfs4ksu/kernel_patches/include/linux/"*  include/linux/
cp "$WORK/susfs4ksu/kernel_patches/$PATCH" .
python3 - fs/susfs.c <<'PYEOF'
import sys
p = sys.argv[1]; s = open(p, encoding='utf-8').read()
if 'SUSFS_LOGI_RL' in s and '#ifndef SUSFS_LOGI_RL' not in s:
    stub = """#ifndef SUSFS_LOGI_RL
#define SUSFS_LOGI_RL(fmt, ...)
#endif
#ifndef SUSFS_LOGE_RL
#define SUSFS_LOGE_RL(fmt, ...)
#endif

"""
    i = s.find('/* selinux hide */')
    if i < 0: i = s.find('static DEFINE_MUTEX(')
    if i < 0: sys.exit('fs/susfs.c: no anchor for SUSFS_LOG*_RL stubs')
    open(p, 'w', encoding='utf-8').write(s[:i] + stub + s[i:])
    print('added SUSFS_LOGI_RL/LOGE_RL stubs')
PYEOF
python3 "$WILD_SCRIPTS/susfs_guard_priority_helpers.py" fs/susfs.c
python3 "$WILD_SCRIPTS/susfs_restore_context.py" "$PATCH" "$PWD"
python3 "$WILD_SCRIPTS/apply_susfs_compat.py" "$PWD" "$PATCH"
python3 "$WILD_SCRIPTS/susfs_fdinfo_fanotify_arity.py" "$PWD"
if find . -name '*.rej' -not -path './.git/*' | grep -q .; then
  find . -name '*.rej' -not -path './.git/*' -exec cat {} +
  die "SUSFS patch left rejects"
fi
find . -name '*.orig' -not -path './.git/*' -delete
if grep -q 'VMA_PAD_START(' fs/proc/task_mmu.c && ! grep -qE 'pgsize_migration|define VMA_PAD_START' fs/proc/task_mmu.c; then
  sed -i '1a #ifndef VMA_PAD_START\n#define VMA_PAD_START(vma) ((vma)->vm_end)\n#endif' fs/proc/task_mmu.c
  echo "added VMA_PAD_START fallback"
fi
rm -f "$PATCH"
missing=0
for sym in $(grep -rhoE '\bksu_[a-z0-9_]+\(' fs kernel include/linux drivers/input 2>/dev/null | tr -d '(' | sort -u); do
  grep -rqE "\b${sym}\b" "$KSU/kernel" || { echo "UNRESOLVED: $sym called by SUSFS hooks but missing from KernelSU"; missing=1; }
done
[ "$missing" = 0 ] || die "KernelSU does not provide every hook SUSFS calls"

# --------------------------------------------------------------------------------------------------------
say "4/14 ADB / JDWP socket visibility for app UIDs (needs the SUSFS helpers just installed)"
# Compiled in and always active for UIDs >= 10000: no module, no boot script, no runtime switch.
# Preferred: the WildKernels patch, as their OnePlus builds apply it. It was written against their tree, so
# it is tested first; scripts/apply-hide-adb-jdwp.py makes the same change by anchors if it does not apply.
if [ "${WITH_HIDE_ADB:-true}" = true ]; then
  ADB_PATCH="$WP/hide_adb_jdwp_sockets.patch"
  [ -f "$ADB_PATCH" ] || die "missing $ADB_PATCH"
  if patch -p1 --dry-run --batch -F3 < "$ADB_PATCH" >/dev/null 2>&1; then
    apply_patch "$ADB_PATCH" -F3
    echo "hide_adb_jdwp: applied WildKernels hide_adb_jdwp_sockets.patch"
  else
    echo "::warning::WildKernels hide_adb_jdwp_sockets.patch does not apply to this tree; using scripts/apply-hide-adb-jdwp.py instead"
    python3 "$HERE/scripts/apply-hide-adb-jdwp.py" "$PWD"
  fi
  grep -q 'susfs_is_hidden_adb_jdwp_addr' net/unix/af_unix.c || die "ADB/JDWP hiding not present in af_unix.c"
else
  echo "skipped (WITH_HIDE_ADB=false)"
fi

# --------------------------------------------------------------------------------------------------------
say "5/14 NoMount (v2.3.1 @ ${NOMOUNT_PIN:0:8})"
[ ! -e fs/nomount ] || die "fs/nomount already exists"
retry git clone -q --no-checkout "$NOMOUNT_REPO" NoMount
git -C NoMount fetch -q --depth=1 origin "$NOMOUNT_PIN"
git -C NoMount checkout -q --detach "$NOMOUNT_PIN"
curl -fsSL --retry 5 --retry-all-errors -o "$WORK/nomount-setup.sh" \
  "https://raw.githubusercontent.com/maxsteeel/nomount/$NOMOUNT_PIN/kernel/setup.sh"
sh "$WORK/nomount-setup.sh" "$NOMOUNT_PIN"
[ -L fs/nomount ] || die "NoMount setup did not create fs/nomount symlink"
[ "$(git -C NoMount rev-parse HEAD)" = "$NOMOUNT_PIN" ] || die "NoMount moved off its pin"
grep -q 'nomount' fs/Makefile && grep -q 'nomount' fs/Kconfig || die "NoMount not wired into fs/Makefile and fs/Kconfig"

# --------------------------------------------------------------------------------------------------------
say "6/14 Baseband Guard (@ ${BBG_PIN:0:8})"
clone_at "$BBG_REPO" "$KROOT/Baseband-guard" "$BBG_PIN"
( cd "$KROOT"
  curl -fsSL --retry 5 --retry-all-errors -o "$WORK/bbg-setup.sh" \
    "https://raw.githubusercontent.com/vc-teahouse/Baseband-guard/$BBG_PIN/setup.sh"
  sh "$WORK/bbg-setup.sh" "$BBG_PIN" )
[ "$(git -C "$KROOT/Baseband-guard" rev-parse HEAD)" = "$BBG_PIN" ] || die "Baseband Guard moved off its pin"
sed -i '/^config LSM$/,/^help$/{ /^[[:space:]]*default/ { /baseband_guard/! s/selinux/selinux,baseband_guard/ } }' security/Kconfig
grep -q 'baseband_guard' security/Kconfig || die "baseband_guard missing from default CONFIG_LSM"
# Static LSM slot allocation so the bpf LSM is not dropped at boot (6 LSMs in total)
python3 - include/linux/lsm_count.h <<'PY'
import sys
p = sys.argv[1]
s = open(p).read()
if "BBG_ENABLED" in s:
    sys.exit(0)
block = ("#if IS_ENABLED(CONFIG_BBG)\n#define BBG_ENABLED 1,\n#else\n#define BBG_ENABLED\n#endif\n\n")
anchor = "/*\n *  There is a trailing comma"
if s.count(anchor) != 1 or s.count("\t\tCAPABILITIES_ENABLED\t\\\n") != 1:
    sys.exit("lsm_count.h anchors moved")
s = s.replace(anchor, block + anchor, 1)
s = s.replace("\t\tCAPABILITIES_ENABLED\t\\\n", "\t\tCAPABILITIES_ENABLED\t\\\n\t\tBBG_ENABLED\t\t\\\n", 1)
open(p, "w").write(s)
PY
grep -q 'BBG_ENABLED		\\' include/linux/lsm_count.h || die "lsm_count.h not patched"

# --------------------------------------------------------------------------------------------------------
say "7/14 NTSync (optional)"
if [ "${WITH_NTSYNC:-false}" = true ]; then
  rm -f include/uapi/linux/ntsync.h drivers/misc/ntsync.c
  apply_patch "$WP/ntsync/ntsync_compat_android16-6.12.patch"
  apply_patch "$WP/ntsync/ntsync_base.patch"
  if grep -qE '^\s*depends on BROKEN' drivers/misc/Kconfig; then
    python3 - drivers/misc/Kconfig <<'PY'
import re, sys
p = sys.argv[1]; s = open(p).read()
m = re.search(r'(config NTSYNC\n(?:\t.*\n|\n(?=\t))*)', s)
if not m: sys.exit("config NTSYNC block not found")
blk = m.group(1); new = blk.replace("\tdepends on BROKEN\n", "")
if blk == new: sys.exit("NTSYNC block has no 'depends on BROKEN'")
open(p, "w").write(s.replace(blk, new, 1))
PY
  fi
  need_symbol NTSYNC
else
  echo "NTSync skipped (WITH_NTSYNC=false)"
fi

# --------------------------------------------------------------------------------------------------------
say "8/14 Unicode bypass fix (WildKernels)"
if [ "${WITH_UNICODE:-true}" = true ]; then
  apply_patch "$WP/unicode_bypass_fix_6.1+.patch"
else
  echo "unicode fix skipped (WITH_UNICODE=false)"
fi

# --------------------------------------------------------------------------------------------------------
say "9/14 /proc/config.gz reports the stock configuration"
# The configuration embedded in the image (and served as /proc/config.gz) is a stock configuration instead of
# this build's own, in the way the WildKernels GKI builds do it. Source, in order: a committed
# config/stock_defconfig, else the configuration the workflow resolved from the unmodified tree at the
# pinned commit ($STOCK_CONFIG). The build's real configuration is shipped as final.config in the artifact.
STOCK_SRC="$HERE/config/stock_defconfig"
[ -f "$STOCK_SRC" ] || STOCK_SRC="${STOCK_CONFIG:-$WORK/stock.config}"
[ -s "$STOCK_SRC" ] || die "no stock configuration to embed ($STOCK_SRC)"
head -n 5 "$STOCK_SRC" | grep -q "Kernel Configuration" || die "$STOCK_SRC does not look like a kernel configuration"
if grep -qE 'CONFIG_KSU|CONFIG_KPM|NOMOUNT|CONFIG_BBG|SUSFS' "$STOCK_SRC"; then
  die "$STOCK_SRC is not a stock configuration (it contains root-related options)"
fi
cp "$STOCK_SRC" arch/arm64/configs/stock_defconfig
cp "$STOCK_SRC" "$WORK/stock.embedded.config"
grep -qF '$(obj)/config_data: $(KCONFIG_CONFIG) FORCE' kernel/Makefile || die "kernel/Makefile: config_data rule anchor moved"
sed -i 's|$(obj)/config_data: $(KCONFIG_CONFIG) FORCE|$(obj)/config_data: arch/arm64/configs/stock_defconfig FORCE|' kernel/Makefile
grep -qF 'config_data: arch/arm64/configs/stock_defconfig FORCE' kernel/Makefile || die "kernel/Makefile: config_data rule was not switched"
echo "embedded configuration: $(wc -l < "$STOCK_SRC") lines from $STOCK_SRC"

# --------------------------------------------------------------------------------------------------------
say "10/14 BBRv3 (android16-6.12)"
if [ "${WITH_BBRV3:-true}" = true ]; then
  BBR3_PATCH="$WP/bbrv3/0001-net-tcp-backport-BBRv3-to-android16-6.12.patch"
  if [ -f "$BBR3_PATCH" ] && patch -p1 --dry-run --batch -F3 < "$BBR3_PATCH" >/dev/null 2>&1; then
    apply_patch "$BBR3_PATCH" -F3
    # Upstream typo in the patch: `default "bbr3" if DEFAULT_BBR` -> DEFAULT_BBR3
    sed -i 's/default "bbr3" if DEFAULT_BBR$/default "bbr3" if DEFAULT_BBR3/' net/ipv4/Kconfig
    grep -q 'default "bbr3" if DEFAULT_BBR3' net/ipv4/Kconfig || die "BBRv3 Kconfig default line not fixed"
    echo "BBRv3 patch applied cleanly (DEFAULT_BBR3 Kconfig typo fixed)"
  else
    echo "::warning::BBRv3 android16-6.12 patch did not apply cleanly to 6.12.69; falling back to stock BBR"
  fi
else
  echo "BBRv3 skipped (WITH_BBRV3=false)"
fi

# --------------------------------------------------------------------------------------------------------
say "11/14 Full-LTO link-time inline budget"
if [ "$LTO" = full ]; then
  INLINE="${FULL_LTO_INLINE:-0}"
  if [ "$INLINE" = default ]; then
    echo "full LTO: LLVM default link-time inline threshold (largest Image; check the reported size before flashing)"
  else
    [[ "$INLINE" =~ ^[0-9]+$ ]] || die "FULL_LTO_INLINE must be a number or 'default', got '$INLINE'"
    grep -q '^KBUILD_LDFLAGS += -mllvm -import-instr-limit=5$' Makefile || die "Makefile: import-instr-limit line not found"
    sed -i "/^KBUILD_LDFLAGS += -mllvm -import-instr-limit=5\$/a ifdef CONFIG_LTO_CLANG_FULL\\nKBUILD_LDFLAGS += -mllvm -inline-threshold=${INLINE} -mllvm -inlinehint-threshold=${INLINE} -mllvm -hot-callsite-threshold=${INLINE}\\nendif" Makefile
    grep -q "inline-threshold=${INLINE}" Makefile || die "full-LTO inline cap not applied"
    echo "full LTO: link-time inline threshold capped at ${INLINE}"
  fi
else
  echo "not a full-LTO build, nothing to do"
fi

# --------------------------------------------------------------------------------------------------------
say "12/14 Rust and LTO"
if [ "$LTO" = none ]; then
  echo "LTO=none: stock arrangement, Rust ashmem + rust_binder.ko kept, nothing to patch"
elif [ "$RUST_KEPT" = true ]; then
  echo "RUST_MODE=keep: Rust stays on with LTO=$LTO (native Rust objects)"
  # The tree forbids RUST with LTO twice:
  #   a) RUST needs GENDWARFKSYMS when MODVERSIONS is on, and GENDWARFKSYMS needs ELF objects (!LTO)
  #   b) RUST + DEBUG_INFO_BTF needs !LTO, because Android turns Rust objects into LTO bitcode
  #      (RUST_INLINE_HELPERS runs them through clang with KBUILD_CFLAGS), so Rust debug info ends up in C
  #      compile units and pahole's --lang_exclude=rust can no longer keep it out of BTF.
  # Fix for (b): compile the Rust objects to native code exactly like the non-LTO stock build does. They are
  # then linked as ordinary objects (like assembly), never merged with C, and BTF stays clean.
  # Fix for (a): fall back to genksyms; Rust exports get their CRC from rust/exports.c (`extern int sym`).
  # Vendor modules already load through the CRC bypass in configure.sh, as with every LTO build.
  # Also turn off rustc's function merging: with kCFI, two identical Rust functions of different types would
  # be folded into one body carrying a single CFI type hash, and an indirect call to the other one traps.
  # Later Android common kernels carry this as "kbuild: rust: disable function merging unconditionally";
  # this tag does not have it yet.
  # And emit no debug info for Rust: for an LTO-built vmlinux pahole merges all compile units, so its
  # --lang_exclude=rust cannot keep Rust types out of BTF even when the Rust objects are native. The first
  # build of this mode put 5265 Rust names into .BTF (+3.8 MiB, and a BTF the kernel refuses to parse).
  python3 - init/Kconfig scripts/Makefile.build rust/Makefile Makefile scripts/Makefile.debug <<'PY'
import sys
kconfig, mkbuild, rustmk, topmk, dbgmk = sys.argv[1:6]

def edit(path, pairs):
    s = open(path, encoding="utf-8").read()
    for old, new in pairs:
        if s.count(old) != 1:
            sys.exit(f"{path}: anchor not found exactly once: {old!r} ({s.count(old)})")
        s = s.replace(old, new, 1)
    open(path, "w", encoding="utf-8").write(s)
    print(f"patched {path} ({len(pairs)} edit(s))")

edit(kconfig, [
    ("\tdepends on !MODVERSIONS || GENDWARFKSYMS\n\tdepends on !GCC_PLUGIN_RANDSTRUCT\n",
     "\tdepends on !GCC_PLUGIN_RANDSTRUCT\n"),
    ("\tdepends on !DEBUG_INFO_BTF || (PAHOLE_HAS_LANG_EXCLUDE && !LTO)\n",
     "\tdepends on !DEBUG_INFO_BTF || PAHOLE_HAS_LANG_EXCLUDE\n"),
])
native = "$(CC) $(CLANG_FLAGS) $(filter-out $(CC_FLAGS_LTO),$(KBUILD_CFLAGS)) -Wno-override-module -c"
lto = "$(CC) $(CLANG_FLAGS) $(KBUILD_CFLAGS) -Wno-override-module -c"
edit(mkbuild, [(lto, native)])
edit(rustmk, [
    (lto, native),
    ("$(CC) $(filter-out $(CFLAGS_REMOVE_helpers/helpers.o), $(c_flags))",
     "$(CC) $(filter-out $(CC_FLAGS_LTO) $(CFLAGS_REMOVE_helpers/helpers.o), $(c_flags))"),
    ("ifdef CONFIG_MODVERSIONS\ncmd_gendwarfksyms = ", "ifdef CONFIG_GENDWARFKSYMS\ncmd_gendwarfksyms = "),
])
if "merge-functions" in open(topmk, encoding="utf-8").read():
    print("Makefile already sets -Zmerge-functions, left alone")
else:
    edit(topmk, [("KBUILD_RUSTFLAGS += $(KBUILD_RUSTFLAGS-y)\n",
                  "KBUILD_RUSTFLAGS += $(KBUILD_RUSTFLAGS-y)\nKBUILD_RUSTFLAGS += -Zmerge-functions=disabled\n")])
edit(dbgmk, [("DEBUG_RUSTFLAGS\t+= -Cdebuginfo=1\n", "DEBUG_RUSTFLAGS\t+= -Cdebuginfo=0\n"),
             ("DEBUG_RUSTFLAGS\t+= -Cdebuginfo=2\n", "DEBUG_RUSTFLAGS\t+= -Cdebuginfo=0\n")])
PY
else
  echo "LTO=$LTO: Kconfig turns Rust off, dropping rust_binder.ko and swapping in the verified C ashmem driver"
  python3 "$WILD_SCRIPTS/cifs_modules_fix.py" "$PWD" drivers/android/binder/rust_binder.ko

  PIXEL=gki/aarch64/symbols/pixel
  [ -f "$PIXEL" ] || die "$PIXEL not found"
  sed -i -E '/^[[:space:]]*(RUST_BINDER_LAYOUT|__(traceiter|tracepoint)_android_vh_rust_binder_[a-z_]+)[[:space:]]*$/d' "$PIXEL"
  ! grep -qE 'rust_binder|RUST_BINDER' "$PIXEL" || die "Rust binder symbols still in $PIXEL"

  ASH=drivers/staging/android
  AC="$HERE/scripts/ashmem-c"
  for f in ashmem.rs ashmem_range.rs ashmem_shrinker.rs ashmem_toggle.rs shmem.rs ashmem_exports.c; do
    [ -f "$ASH/$f" ] || die "$ASH/$f missing: unexpected ashmem layout"
  done
  [ "$(sha256sum < "$AC/ashmem.c" | cut -d' ' -f1)" = 63bd518d3e739ae6a190b4fc8ebf9359c8745d5e579c6cdf562a8c8776f56089 ] || die "ashmem.c checksum mismatch"
  [ "$(sha256sum < "$AC/ashmem.h" | cut -d' ' -f1)" = 94fef78c005a36c16a298a293b28f2a999cce016ce8399818f60b9ed9ea3a4f1 ] || die "ashmem.h checksum mismatch"
  [ "$(sha256sum < "$ASH/uapi/ashmem.h" | cut -d' ' -f1)" = 32e4a2b6f0430e6607e36a1331c1d73661a1cd5e74262928bcbb4005ba571516 ] || die "uapi/ashmem.h mismatch"
  rm -f "$ASH/ashmem.rs" "$ASH/ashmem_range.rs" "$ASH/ashmem_shrinker.rs" "$ASH/ashmem_toggle.rs" "$ASH/shmem.rs" "$ASH/ashmem_exports.c"
  cp "$AC/ashmem.c" "$AC/ashmem.h" "$ASH/"
  cat "$AC/ashmem_exports.inc" >> "$ASH/ashmem.c"
  grep -q '^	depends on SHMEM && RUST$' "$ASH/Kconfig" || die "$ASH/Kconfig: ASHMEM dependency line not found"
  sed -i 's/^	depends on SHMEM && RUST$/	depends on SHMEM/' "$ASH/Kconfig"
  printf '%s\n' '# SPDX-License-Identifier: GPL-2.0' 'ccflags-y += -I$(src)			# needed for trace events' '' 'obj-$(CONFIG_ASHMEM)		+= ashmem.o' > "$ASH/Makefile"
  echo "ashmem: C driver (android16-6.12-2025-12_r63) + exports installed"
fi

# --------------------------------------------------------------------------------------------------------
say "13/14 Base tuning set (WildKernels, 18 patches minus TUNING_SKIP)"
# TUNING_SKIP: space-separated patch names to leave out. The default drops the two patches that change what
# happens when something goes wrong rather than how fast the normal path is:
#   reduce_freeze_timeout             freezer gives up after 1 s instead of 20 s and ignores writes to
#                                     /sys/power/pm_freeze_timeout, so a slow freeze under load aborts suspend
#   increase_ext4_default_commit_age  ext4 journal commit every 30 s instead of 5 s (reaches ext4 only; those
#                                     partitions gain nothing and can lose up to 30 s of updates on a crash)
# Pass an empty TUNING_SKIP to apply all 18.
TUNING_ALL="optimized_mem_operations file_struct_8bytes_align reduce_cache_pressure mem_opt_prefetch \
minimise_wakeup_time int_sqrt reduce_gc_thread_sleep_time f2fs_reduce_congestion reduce_freeze_timeout \
disable_cache_hot_buddy f2fs_enlarge_min_fsync_blocks increase_ext4_default_commit_age \
increase_sk_mem_packets reduce_pci_pme_wakeups silence_irq_cpu_logspam silence_system_logspam \
clear_page_16bytes_align avoid_extra_s2idle_wake_attempts"
TUNING_SKIP="${TUNING_SKIP-reduce_freeze_timeout increase_ext4_default_commit_age}"
tuning_skipped() { case " $TUNING_SKIP " in *" $1 "*) return 0 ;; *) return 1 ;; esac; }
if [ "${WITH_TUNING:-true}" != true ]; then
  echo "skipped (WITH_TUNING=false)"
else
  for s in $TUNING_SKIP; do
    case " $TUNING_ALL " in *" $s "*) ;; *) die "TUNING_SKIP names an unknown tuning patch: '$s'" ;; esac
  done
  applied=0
  for p in $TUNING_ALL; do
    if tuning_skipped "$p"; then echo "-- $p: left out (TUNING_SKIP)"; continue; fi
    echo "-- $p"
    case "$p" in
      clear_page_16bytes_align)
        sed 's/SYM_FUNC_START_PI(clear_page)/SYM_FUNC_START_PI(__pi_clear_page)/' "$WP/clear_page_16bytes_align.patch" > "$WORK/clear_page.patch"
        grep -q '__pi_clear_page' arch/arm64/lib/clear_page.S || die "arch/arm64/lib/clear_page.S missing __pi_clear_page"
        apply_patch "$WORK/clear_page.patch" -F3 ;;
      avoid_extra_s2idle_wake_attempts)
        if sed -n '/^void pm_system_wakeup(void)/,/^}/p' drivers/base/power/wakeup.c | grep -q 'suspend_abort_fs_sync();'; then
          sed -i '/^void pm_system_wakeup(void)/,/^}/{/suspend_abort_fs_sync();/d}' drivers/base/power/wakeup.c
        fi
        apply_patch "$WP/avoid_extra_s2idle_wake_attempts.patch" -F3 ;;
      *)
        apply_patch "$WP/$p.patch" -F3 ;;
    esac
    applied=$((applied + 1))
  done
  echo "tuning: $applied patch(es) applied, left out: ${TUNING_SKIP:-none}"
fi

# --------------------------------------------------------------------------------------------------------
say "13b/14 USB data-port charging at 900 mA (WildKernels oplus_sdp_900ma)"
# Adds a small built-in driver that edits the live device tree at early boot, so that the stock OnePlus
# charger module requests 900 mA instead of 500 mA on a standard USB data port. The charger module itself
# is not touched. Boot with oplus_sdp_900ma=0 to leave the device tree alone.
if [ "${WITH_SDP_900MA:-true}" = true ]; then
  apply_patch "$WORK/wild-patches/oneplus/0001-misc-oplus-sdp-900ma.patch" -F3
  need_symbol OPLUS_SDP_900MA
else
  echo "skipped (WITH_SDP_900MA=false)"
fi

# --------------------------------------------------------------------------------------------------------
say "14/14 Scheduler base slice (scripts/apply-tuning.py)"
if [ "${WITH_SCHED_SLICE:-false}" = true ]; then
  python3 "$HERE/scripts/apply-tuning.py" "$PWD" --sched-slice
else
  echo "skipped (WITH_SCHED_SLICE=false)"
fi

say "integration finished cleanly"
git -C "$K" status --short | head -60 || true
