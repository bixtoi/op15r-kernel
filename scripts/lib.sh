#!/usr/bin/env bash
# Shared build helpers. Source this file; do not execute it.

say()  { printf '\n==> %s\n' "$*"; }
die()  { printf '::error::%s\n' "$*" >&2; exit 1; }

retry() {  # retry <cmd...>: five attempts with linear backoff
  local n=0
  until "$@"; do
    n=$((n + 1))
    [ "$n" -ge 5 ] && return 1
    echo "retry $n/5: $*" >&2
    sleep $((n * 6))
  done
}

# clone_at <url> <dir> <full-40-char-sha> [full]
# Checks out exactly <sha> into <dir> and aborts if HEAD does not match it.
clone_at() {
  local url="$1" dir="$2" sha="$3" mode="${4:-shallow}"
  [[ "$sha" =~ ^[0-9a-f]{40}$ ]] || die "pin for $url is not a full 40-char sha: '$sha'"
  rm -rf "$dir"
  if [ "$mode" = full ]; then
    retry git clone -q "$url" "$dir"
    git -C "$dir" checkout -q --detach "$sha"
  else
    git init -q "$dir"
    git -C "$dir" remote add origin "$url"
    if ! retry git -C "$dir" fetch -q --depth=1 origin "$sha"; then
      echo "shallow fetch of $sha refused by $url, falling back to a full clone" >&2
      rm -rf "$dir"
      retry git clone -q "$url" "$dir"
      git -C "$dir" checkout -q --detach "$sha"
    else
      git -C "$dir" checkout -q --detach FETCH_HEAD
    fi
  fi
  [ "$(git -C "$dir" rev-parse HEAD)" = "$sha" ] || die "$url: checked out $(git -C "$dir" rev-parse HEAD), wanted $sha"
  echo "pinned $(basename "$dir") @ ${sha:0:12} ($(git -C "$dir" log -1 --format=%cs))"
}

# apply_patch <patch-file> [extra patch(1) args]: strict, any reject or .orig file is fatal
apply_patch() {
  local p="$1"; shift
  [ -f "$p" ] || die "missing patch $p"
  if ! patch -p1 --batch --no-backup-if-mismatch "$@" < "$p"; then
    echo "---- rejects for $(basename "$p") ----" >&2
    find . -name '*.rej' -print -exec cat {} \; >&2 || true
    die "patch failed: $(basename "$p")"
  fi
  if find . -name '*.rej' -o -name '*.orig' | grep -q .; then
    find . \( -name '*.rej' -o -name '*.orig' \) -print >&2
    die "patch left rejects/orig files: $(basename "$p")"
  fi
}

# need_symbol <SYMBOL-without-CONFIG_> [dir]: assert that a Kconfig symbol exists in the tree
need_symbol() {
  grep -RqsE "^[[:space:]]*(menu)?config[[:space:]]+${1}\$" --include='Kconfig*' "${2:-.}" || die "Kconfig symbol $1 does not exist in this tree"
}

# The KernelSU commit to build, from pins.env.
ksu_pin() {
  local p="${KSU_PIN:?KSU_PIN missing from pins.env}"
  [[ "$p" =~ ^[0-9a-f]{40}$ ]] || die "KSU_PIN must be a full 40-char sha, got '$p'"
  printf '%s' "$p"
}

# True when the build keeps Rust: always with LTO=none (the stock arrangement), and with LTO when
# RUST_MODE=keep (Rust objects stay native code; see docs/design.md).
rust_kept() {
  [ "${LTO:-thin}" = none ] || [ "${RUST_MODE:-keep}" = keep ]
}

# required_config <out-file>: config/required.txt plus the lines that depend on workflow inputs.
# configure.sh writes exactly this file into gki_defconfig and verify.sh asserts exactly this file.
required_config() {
  local out="$1" here; here=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
  {
    cat "$here/config/required.txt"
    echo
    echo "# ---- added by required_config() in scripts/lib.sh from the workflow inputs ----"
    if [ "${WITH_NTSYNC:-false}" = true ]; then echo "CONFIG_NTSYNC=y"; fi
    if [ "${WITH_SDP_900MA:-true}" = true ]; then echo "CONFIG_OPLUS_SDP_900MA=y"; fi
    # Stock leaves this off. It only changes the default of workqueue.power_efficient: work queued on
    # WQ_POWER_EFFICIENT workqueues may run on any CPU that is already awake.
    if [ "${WITH_WQ_POWER_EFFICIENT:-true}" = true ]; then
      echo "CONFIG_WQ_POWER_EFFICIENT_DEFAULT=y"
    else
      echo "CONFIG_WQ_POWER_EFFICIENT_DEFAULT=n"
    fi
    if rust_kept; then
      echo "CONFIG_RUST=y"
      echo "CONFIG_ANDROID_BINDER_IPC_RUST=m"
    fi
  } > "$out"
}
