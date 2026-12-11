# Design

This page explains how the build works and why it is built this way.

## Goals

1. Boot the stock firmware with every stock vendor module loaded.
2. Add KernelSU without weakening the stock performance and hardening baseline.
3. Make every build reproducible from pinned inputs and fail loudly when an input drifts.
4. Keep the set of changes small enough that each one can be explained and evaluated.

## Non-goals

- Replacing or modifying vendor modules.
- Supporting devices or firmware releases other than the one named in `pins.env`.
- Local builds. The workflow is the reference environment.

## Build pipeline

```
sync-source.sh   Google kernel/common at the pinned tag, with Google's own toolchain (Kleaf, clang)
      |
stock config     the unmodified tree's configuration is resolved and kept for /proc/config.gz
      |
integrate.sh     source changes: KernelSU, SUSFS, NoMount, Baseband Guard, BBRv3, Rust/LTO handling, tuning
      |
configure.sh     required options into gki_defconfig, vendor-module compatibility, stock release string
      |
verify.sh        (CONFIG_ONLY) every required option asserted against the resolved .config
      |
bazel build      //common:kernel_aarch64/Image
      |
verify.sh        image contents, manager certificate, exports, BTF
      |
package          AnyKernel3 zip, manager APK, checksums
```

A `dry-run` stops after the first `verify.sh`.

## Base tree and stock identity

On a GKI device the vendor does not ship its own kernel image. The stock OnePlus 15R boots Google's GKI
image and loads about 680 OnePlus and Qualcomm modules from `vendor_dlkm` and `system_dlkm`. Those modules
were compiled against one exact kernel commit.

We build that same commit: `android16-6.12-2026-03_r70`, read from the `vermagic` string of the stock
modules. `sync-source.sh` checks out the tag and verifies the commit prefix.

The build also reports the stock release string and build timestamp. An unmodified Kleaf build would
report `6.12.69-android16-6-maybe-dirty-4k`. This is not required for module loading: for modules that
carry symbol CRCs, as the stock modules do, the kernel ignores the release part of `vermagic`
(`same_magic()` in `kernel/module/version.c`). We set the stock values so that the kernel identifies itself
exactly as the stock kernel does to apps and tools that read `uname`. `verify.sh` checks that the built
image reports exactly `STOCK_RELEASE`.

## Vendor module compatibility

Stock GKI protects its module interface in three ways. An LTO build cannot satisfy them, for the reasons
below, so the build relaxes them. [security.md](security.md) discusses what that costs.

| Mechanism | Why it cannot be kept | What the build does |
|---|---|---|
| Symbol CRCs (`MODVERSIONS`) | Stock CRCs come from gendwarfksyms, which needs ELF objects. LTO objects are bitcode, so the build falls back to genksyms and the CRCs differ. | A CRC mismatch is reported but no longer refuses the module (`kernel/module/version.c`). |
| Protected exports | The lists reserve symbols and module names for Google-signed GKI modules. This kernel cannot verify that signature, so stock modules would be refused. | The protected-exports and protected-module lists are removed from the Kleaf build. |
| `MODULE_SIG_PROTECT` | Would refuse the stock `system_dlkm` modules, which are signed with a Google key this kernel does not have. | Turned off. |

One stock restriction stays in force: unsigned modules may only import symbols on the KMI list. Because
this kernel cannot verify Google's signature, six GKI modules count as unsigned and are refused:
`usbserial`, `ftdi_sio`, `cdc-acm`, `9pnet_fd`, `rfcomm` and `rust_binder`. None of them is needed for
normal operation. Android's Bluetooth stack implements RFCOMM in user space, and the phone uses the
built-in C binder. The visible effect is that kernel USB-serial adapters do not work.

CFI integer normalisation stays on (`CONFIG_CFI_ICALL_NORMALIZE_INTEGERS`), so indirect calls between the
kernel and the stock modules keep matching.

## LTO and Rust

Stock GKI 6.12 ships with no LTO and with Rust enabled. The tree's Kconfig forbids Rust together with LTO
for two reasons:

1. `RUST` requires `GENDWARFKSYMS` when `MODVERSIONS` is on, and gendwarfksyms needs ELF objects.
2. `RUST` with `DEBUG_INFO_BTF` requires `!LTO`. Android compiles Rust objects to LTO bitcode, Rust debug
   information then lands in C compile units, pahole can no longer filter it out, and the kernel refuses
   to parse its own BTF.

The build offers two ways around this.

### `rust_mode=keep` (default)

Rust stays enabled. Rust objects are compiled to native code, exactly as in the non-LTO stock build, so
they never mix with C in the LTO link. Symbol versions fall back to genksyms. Rust is built without debug
information, because pahole merges all compile units of an LTO kernel and could otherwise not keep Rust
types out of BTF. Function merging is disabled for Rust, because two identical Rust functions of different
types would otherwise share one body and one CFI type hash.

`verify.sh` reads the `.BTF` section of `vmlinux` and fails the build if any Rust type name is in it.

### `rust_mode=drop`

Rust is turned off, as Kconfig intends. The tree at this tag only has the Rust ashmem driver, and the
phone uses `/dev/ashmem` heavily, so the build installs Google's C ashmem driver from an earlier tag of the
same branch (`scripts/ashmem-c/`, checksums verified) and adds the exports the stock modules import.
`rust_binder.ko` is not built.

### Full LTO and image size

Earlier builds for this phone did not boot when the `image_size` field of the arm64 `Image` header was
above about 47 MiB. The build does not enforce that figure. It prints the size of every image and raises a
warning above 47 MiB, and the decision to flash is left to the person holding the phone. With full LTO,
LLVM's default link-time inlining goes well beyond that size, so `full_lto_inline` caps the link-time
inline thresholds; `0` is the value that has fitted before.

## The configuration reported by the kernel

`/proc/config.gz` normally shows the configuration a kernel was built with. This kernel embeds a stock
configuration there instead, in the way the WildKernels GKI builds do: the `config_data` rule in
`kernel/Makefile` is pointed at `arch/arm64/configs/stock_defconfig`.

The stock configuration comes from the workflow itself. Before anything is patched, it resolves the
configuration of the unmodified tree at the pinned commit with Google's recipe (no LTO) and keeps it. A
committed `config/stock_defconfig` takes precedence, for example one captured from a phone running the
stock kernel. We have not compared the generated file byte for byte with the configuration inside the stock
image.

The consequence is that `/proc/config.gz` does not describe this build. Anything that needs the real
configuration must use `final.config` from the build artifact.

## USB data-port charging

With `sdp_900ma` on, the build adds the WildKernels `oplus_sdp_900ma` driver. It is built into the image
and runs once at early boot, before the stock charger module is loaded. It edits the live device tree so
that the charger's own, unmodified code requests 900 mA instead of 500 mA on a standard USB data port. On
this phone that is entry 1 of `oplus_spec,input-power-mw` in the `oplus,wired` node, which goes from
2500 mW to 4500 mW. The vendor's limits (temperature, cool-down, calls) still apply after it. The driver
reports what it did in `/proc/sdp900ma`.

## KernelSU

KernelSU is built into the kernel at the commit in `pins.env`.

- **Version.** KernelSU derives its version from git history, which the Kleaf sandbox does not have.
  `integrate.sh` computes it from the checkout and writes it into the Kbuild file.
- **Manager.** The manager app is built in the same workflow run from the same commit, signed with the
  project's key, and the kernel is told to trust exactly that certificate. The kernel and the manager
  therefore always match, and no other manager build is accepted. See [security.md](security.md).
- **SUSFS.** The kernel-side SUSFS patch for this branch is applied, together with the KernelSU-side patch
  that connects the two. `integrate.sh` checks that every hook SUSFS calls exists in KernelSU.
- **Manager notice.** The manager shows a notice card when KernelSU is built in instead of loaded as a
  module. This project always builds it in, so the workflow does not show that card. No other change is
  made to the manager.

## Verification gates

A build produces an artifact only if all of these pass.

| Gate | Checks |
|---|---|
| Pins | Every upstream checkout equals its pinned commit. |
| Anchors | Every scripted source edit finds its anchor exactly once. A patch reject stops the build. |
| Configuration | Every line of `config/required.txt`, plus the options derived from the inputs, is present in the final `.config`. |
| LTO and Rust | The LTO mode and the Rust state match the inputs. |
| LSM | Baseband Guard and the BPF LSM are both in `CONFIG_LSM`, and the static LSM slot count includes Baseband Guard. |
| Release string | The image reports the stock release string and build timestamp. |
| Components | SUSFS, NoMount, Baseband Guard, the KernelSU manager package and the trusted certificate are present in the image. |
| Embedded configuration | The configuration served as `/proc/config.gz` is byte-identical to the stock configuration and has no root-related line. |
| ashmem exports | The four symbols the stock modules import are exported. |
| BTF | `.BTF` contains no Rust type names. |

CI can prove that a kernel was built as specified. It cannot prove that it boots. That is the job of
[on-device validation](validation.md).
