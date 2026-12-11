#!/usr/bin/env bash
# Verification gate. Exits non-zero if any required option, LSM slot, manager certificate, ashmem export,
# /proc/config.gz guarantee or root component is missing from the built kernel.
#   CONFIG_ONLY=1  only the checks that need the resolved .config (run before the long compile)
set -uo pipefail
HERE=$(cd "$(dirname "$0")/.." && pwd)
source "$HERE/pins.env"
source "$HERE/scripts/lib.sh"
: "${KROOT:?}" "${OUT:?OUT = directory to copy reports into}" "${WORK:?}" "${LTO:=thin}"
RUST_MODE="${RUST_MODE:-keep}"
cd "$KROOT"
mkdir -p "$OUT"
fail=0
bad() { echo "FAIL: $*"; fail=1; }

CFG=$(find bazel-bin/common -name .config -path '*kernel_aarch64*' 2>/dev/null | head -1)
IMG=bazel-bin/common/kernel_aarch64/Image
SYMVERS=$(find bazel-bin/common -name Module.symvers 2>/dev/null | head -1)
[ -f "$CFG" ] || { echo "FAIL: final .config not found"; exit 1; }
[ -f "$IMG" ] || [ "${CONFIG_ONLY:-0}" = 1 ] || { echo "FAIL: Image not found"; exit 1; }
cp "$CFG" "$OUT/final.config"
[ -n "$SYMVERS" ] && cp "$SYMVERS" "$OUT/Module.symvers"
echo "final config: $CFG"
REQ="$WORK/required.effective.txt"
required_config "$REQ"

say "1. every required option (config/required.txt + workflow inputs)"
n=0
while IFS= read -r line; do
  line="${line%%#*}"; line="$(echo "$line" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')"; [ -z "$line" ] && continue
  key="${line%%=*}"; val="${line#*=}"; n=$((n + 1))
  case "$val" in
    y) grep -qx "${key}=y" "$CFG" || bad "$key=y not in final config ($(grep -E "^(# )?${key}[= ]" "$CFG" || echo absent))" ;;
    n) grep -qE "^(# ${key} is not set|${key}=n)$" "$CFG" || ! grep -q "^${key}=" "$CFG" || bad "$key should be off but is $(grep "^${key}=" "$CFG")" ;;
    *) grep -qx "${key}=${val}" "$CFG" || bad "$key=$val not in final config ($(grep -E "^${key}=" "$CFG" || echo absent))" ;;
  esac
done < "$REQ"
echo "$n options checked"

say "2. LTO mode, Rust & TCP congestion control"
want="CONFIG_LTO_CLANG_$(echo "$LTO" | tr a-z A-Z)=y"
[ "$LTO" = none ] && want="CONFIG_LTO_NONE=y"
grep -qx "$want" "$CFG" && echo "ok: $want" || bad "$want not in final config ($(grep -E '^CONFIG_LTO' "$CFG" | tr '\n' ' '))"
if rust_kept; then
  grep -qx 'CONFIG_RUST=y' "$CFG" && echo "ok: CONFIG_RUST=y (Rust kept, LTO=$LTO)" || bad "Rust was supposed to be kept but CONFIG_RUST is off"
  grep -qx 'CONFIG_ASHMEM=y' "$CFG" || bad "ashmem off"
else
  grep -qx 'CONFIG_RUST=y' "$CFG" && bad "CONFIG_RUST=y although the C ashmem swap was applied" || echo "ok: Rust off (C ashmem driver, built-in C binder)"
fi
grep -E '^CONFIG_(GENDWARFKSYMS|GENKSYMS|MODVERSIONS|EXTENDED_MODVERSIONS|DEBUG_INFO_BTF|PAHOLE_HAS_LANG_EXCLUDE|RUST_INLINE_HELPERS|ANDROID_BINDER_IPC_RUST)=' "$CFG" || true
grep -E '^CONFIG_(TCP_CONG_BBR|DEFAULT_BBR|DEFAULT_TCP_CONG|DEFAULT_NET_SCH)' "$CFG" || true
if grep -qx 'CONFIG_TCP_CONG_BBR3=y' "$CFG"; then
  grep -qx 'CONFIG_DEFAULT_TCP_CONG="bbr3"' "$CFG" && echo 'ok: DEFAULT_TCP_CONG="bbr3"' || bad 'BBRv3 enabled but CONFIG_DEFAULT_TCP_CONG is not "bbr3"'
fi

say "3. LSM order and static slots"
lsm=$(sed -n 's/^CONFIG_LSM="\(.*\)"/\1/p' "$CFG")
echo "CONFIG_LSM=$lsm"
case ",$lsm," in *,baseband_guard,*) ;; *) bad "baseband_guard missing from CONFIG_LSM" ;; esac
case ",$lsm," in *,bpf,*) ;; *) bad "bpf missing from CONFIG_LSM" ;; esac
grep -q 'BBG_ENABLED' include/linux/lsm_count.h 2>/dev/null || grep -q 'BBG_ENABLED' common/include/linux/lsm_count.h || bad "BBG not counted in MAX_LSM_COUNT"

say "3b. configuration to embed for /proc/config.gz (stock, not this build's own)"
STOCK_EMB="$WORK/stock.embedded.config"
if [ ! -s "$STOCK_EMB" ]; then
  bad "no stock configuration was installed by integrate.sh ($STOCK_EMB)"
else
  cp "$STOCK_EMB" "$OUT/proc-config.expected.txt"
  if grep -nE 'CONFIG_KSU|CONFIG_KPM|NOMOUNT|CONFIG_BBG|SUSFS|KernelSU|SukiSU|baseband' "$STOCK_EMB"; then
    bad "the stock configuration contains root-related lines"
  else
    echo "ok: stock configuration, $(wc -l < "$STOCK_EMB") lines, no root-related line (this build's own: $(wc -l < "$CFG") lines)"
  fi
  head -n 3 "$STOCK_EMB" | grep -E 'Kernel Configuration' || bad "stock configuration has no kernel-configuration header"
fi

if [ "${CONFIG_ONLY:-0}" = 1 ]; then
  [ "$fail" = 0 ] && echo "CONFIG CHECKS PASSED" || { echo "CONFIG CHECKS FAILED"; exit 1; }
  exit 0
fi

say "4. Image contents: release string, KernelSU manager identity, embedded /proc/config.gz"
WANT_NTSYNC=0; [ "${WITH_NTSYNC:-false}" = true ] && WANT_NTSYNC=1
WANT_HIDE_ADB=0; [ "${WITH_HIDE_ADB:-true}" = true ] && WANT_HIDE_ADB=1
WANT_SDP=0; [ "${WITH_SDP_900MA:-true}" = true ] && WANT_SDP=1
# The certificate the kernel trusts is whatever integrate.sh left in KernelSU's Kbuild.
WANT_CERT=$(sed -n 's/^KSU_EXPECTED_HASH[[:space:]]*?=[[:space:]]*//p' "$KROOT/KernelSU/kernel/Kbuild" | head -1)
[ -n "$WANT_CERT" ] || bad "KSU_EXPECTED_HASH not found in KernelSU Kbuild"
python3 -I - "$IMG" "$STOCK_RELEASE" "$WANT_CERT" "$WANT_NTSYNC" "$OUT/proc-config.embedded.txt" "$OUT/proc-config.expected.txt" "$STOCK_UTS_TIMESTAMP" "$WANT_HIDE_ADB" "$WANT_SDP" <<'PY' || fail=1
import gzip, re, sys
img = open(sys.argv[1], "rb").read()
stock, cert, want_ntsync, emb_out, expected, stock_ts, want_hide_adb, want_sdp = sys.argv[2:10]
ok = True
m = re.search(rb"Linux version (6\.\S+)", img)
rel = m.group(1).decode() if m else None
print("built release :", rel)
print("stock release :", stock)
if rel != stock:
    print("FAIL: built release string is not the stock release string"); ok = False
else:
    print("release string == stock        ok")
b = re.search(rb"Linux version 6\.[ -~]*", img)
banner = b.group(0).decode() if b else ""
print("banner        :", banner)
want_v = "#1 SMP PREEMPT " + stock_ts
if want_v.encode() in img:
    print("uname -v (stock-derived)       ok (" + want_v + ")")
else:
    print("FAIL: Image does not carry '" + want_v + "'"); ok = False
if "1970" in banner:
    print("FAIL: build banner still shows the 1970 placeholder date"); ok = False

needles = [
    (b"susfs", "SUSFS"),
    (b"nomount", "NoMount"),
    (b"baseband_guard", "Baseband Guard"),
    (b"me.weishu.kernelsu", "KernelSU manager package"),
    (cert.encode(), "KernelSU manager certificate"),
]
if want_ntsync == "1":
    needles.append((b"ntsync", "NTSync"))
if want_hide_adb == "1":
    needles.append((b"jdwp-control", "ADB/JDWP socket filter"))
if want_sdp == "1":
    needles.append((b"oplus_sdp_900ma", "900 mA USB data-port charging"))
for needle, why in needles:
    c = img.count(needle)
    print(f"{why:30s} {'ok' if c else 'MISSING'} ({c} hits)")
    ok &= bool(c)

# Informational: only one manager package is expected in a KernelSU image.
for other in (b"com.sukisu.nova", b"com.sukisu.ultra", b"com.rifsxd.ksunext", b"me.bmax.apatch"):
    if other in img:
        print("NOTE: another manager package name is present in the Image:", other.decode())

# The config the phone serves as /proc/config.gz sits between IKCFG_ST and IKCFG_ED.
i = img.find(b"IKCFG_ST"); j = img.find(b"IKCFG_ED", i + 8) if i >= 0 else -1
if i < 0 or j < 0:
    print("FAIL: embedded config (IKCFG) not found in Image"); ok = False
else:
    cfg = gzip.decompress(img[i + 8:j]).decode()
    open(emb_out, "w").write(cfg)
    leaks = [l for l in cfg.splitlines()
             if re.search(r"CONFIG_KSU|CONFIG_KPM|NOMOUNT|CONFIG_BBG|SUSFS|KernelSU|SukiSU|baseband", l)]
    if leaks:
        print(f"FAIL: embedded /proc/config.gz still shows {len(leaks)} root-related line(s):")
        for l in leaks[:10]:
            print("   ", l)
        ok = False
    else:
        print(f"embedded /proc/config.gz        ok ({len(cfg.splitlines())} lines, no root-related line)")
    exp = open(expected).read()
    if cfg == exp:
        print("embedded config == stock configuration (byte-identical)")
    else:
        a, b = set(cfg.splitlines()), set(exp.splitlines())
        print(f"FAIL: embedded config differs from the stock configuration in {len(a ^ b)} line(s)"); ok = False
sys.exit(0 if ok else 1)
PY

say "4b. OnePlus vendor ashmem exports"
if [ -n "$SYMVERS" ]; then
  for sym in is_ashmem_file ashmem_area_name ashmem_area_size ashmem_area_vmfile; do
    grep -qE "[[:space:]]${sym}[[:space:]]" "$SYMVERS" && echo "ok: $sym exported" || bad "$sym not exported"
  done
else
  bad "no Module.symvers to verify ashmem exports"
fi

say "5. vmlinux BTF must not contain Rust type names (the kernel refuses to parse such BTF)"
VMLINUX=$(find -L bazel-bin/common/kernel_aarch64 -maxdepth 1 -name vmlinux 2>/dev/null | head -1)
BTF_FATAL=0; if rust_kept && [ "$LTO" != none ]; then BTF_FATAL=1; fi
if [ -n "$VMLINUX" ]; then
  python3 -I - "$VMLINUX" "$BTF_FATAL" <<'PY' || fail=1
import struct, sys
f = open(sys.argv[1], "rb")
eh = f.read(64)
if eh[:4] != b"\x7fELF" or eh[4] != 2:
    sys.exit("FAIL: vmlinux is not a 64-bit ELF")
shoff = struct.unpack_from("<Q", eh, 0x28)[0]
shentsize, shnum, shstrndx = struct.unpack_from("<HHH", eh, 0x3A)
f.seek(shoff); sh = f.read(shentsize * shnum)
def sec(i):
    name, _typ, _flags, _addr, off, size = struct.unpack_from("<IIQQQQ", sh, i * shentsize)
    return name, off, size
_, so, ss = sec(shstrndx)
f.seek(so); names = f.read(ss)
btf = None
for i in range(shnum):
    n, off, size = sec(i)
    if names[n:names.index(b"\0", n)] == b".BTF":
        f.seek(off); btf = f.read(size)
if btf is None:
    sys.exit("FAIL: vmlinux has no .BTF section")
magic, _ver, _flags, hdr_len, _toff, tlen, stroff, strlen = struct.unpack_from("<HBBIIIII", btf, 0)
if magic != 0xEB9F:
    sys.exit(f"FAIL: bad BTF magic {magic:#x}")
strs = btf[hdr_len + stroff: hdr_len + stroff + strlen].split(b"\0")
rusty = [s for s in strs if b"::" in s or b"<" in s or b"&" in s or s.startswith((b"*const ", b"*mut ", b"_RNv", b"_RIN"))]
print(f".BTF {len(btf)} bytes, types {tlen} bytes, {len(strs)} strings, Rust-looking names: {len(rusty)}")
if rusty:
    for s in rusty[:15]:
        print("   ", s[:100].decode(errors="replace"))
    if sys.argv[2] == "1":
        sys.exit("FAIL: Rust debug info leaked into BTF")
    print("NOTE: names above look unusual, but this build has no Rust + LTO mix (informational)")
    sys.exit(0)
print("ok: BTF is free of Rust names")
PY
else
  rust_kept && [ "$LTO" != none ] && bad "vmlinux not found, cannot prove BTF is clean for the Rust + LTO build" \
    || echo "vmlinux not in bazel-bin, BTF check skipped (not a Rust + LTO build)"
fi

[ "$fail" = 0 ] && echo "ALL CHECKS PASSED" || { echo "SOME CHECKS FAILED"; exit 1; }
