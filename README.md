# op15r-kernel

A reproducible kernel build for the **OnePlus 15R** (`CPH2767`, Snapdragon SM8845) on firmware
`CPH2767_17.0.1.200`.

The project builds the same Google GKI source tree that the stock kernel is built from, adds
[KernelSU](https://github.com/tiann/KernelSU) and a small, documented set of changes, and keeps every stock
OnePlus and Qualcomm vendor module loadable. Every build runs in GitHub Actions and must pass a verification
gate before an artifact is produced.

## Status

| Area | State |
|---|---|
| Kernel base | Google GKI `android16-6.12-2026-03_r70` (commit `5fd39602326e`, Linux 6.12.69) |
| Target firmware | `CPH2767_17.0.1.200` only |
| Default build | ThinLTO, Rust kept, KernelSU built in |
| CI | Dry run and full build with verification gate |
| On-device validation | **Pending.** No build from this repository has been booted on the device yet. See [docs/validation.md](docs/validation.md). |

The ThinLTO recipe itself (same base tree, same LTO and Rust handling, same vendor module handling) has
booted and run on the device in the predecessor of this project, which used a different root solution.
What is new here, and therefore unvalidated, is KernelSU as the root solution and the changes listed in
[docs/tuning.md](docs/tuning.md).

## What this kernel changes

| Area | Stock | This project |
|---|---|---|
| Source tree | `android16-6.12-2026-03_r70` | Same commit, patched |
| Vendor modules (about 680) | Stock | Stock, unchanged |
| Link-time optimisation | None | ThinLTO (full LTO and none are selectable) |
| Root | None | KernelSU, built in, with a manager built from the same commit |
| Root concealment | None | SUSFS, NoMount, `/proc/config.gz` reports a stock configuration, adbd and JDWP sockets hidden from apps |
| Partition protection | None | Baseband Guard LSM |
| TCP | CUBIC by default, BBRv1 available | BBRv3 by default, `fq_codel` default qdisc |
| Image-level defaults | Stock | A base tuning set and power-efficient workqueues, each switchable |
| USB data-port charging | 500 mA | 900 mA requested (switchable) |

## What this kernel does not change

- **The vendor modules.** The GPU driver, thermal management, the vendor scheduler extensions, the touch
  and display drivers and zram are the stock modules. Sustained frame rate, heat and touch latency are
  governed there, not in the kernel image, so they should be expected to match stock.
- **The stock hardening baseline.** AutoFDO, kCFI, shadow call stack, pointer authentication, MTE, BTF and
  `sched_ext` stay on. CI asserts each of them against the final configuration.
- **Partitions other than `boot`.** The flashable package writes the `boot` partition of the active slot
  and nothing else.

## Quick start

1. Open **Actions**, select **Build kernel**, and choose **Run workflow**. The defaults produce the
   recommended build. See [docs/building.md](docs/building.md) for every input.
2. When the run finishes, download the `op15r-kernel-6.12.69-<variant>` artifact. It contains the
   AnyKernel3 package, the manager APK, the raw `Image`, checksums and `verify-device.sh`.
3. Follow [docs/flashing.md](docs/flashing.md). Back up the current `boot` image first.

## Documentation

| Document | Contents |
|---|---|
| [docs/building.md](docs/building.md) | Workflow stages and inputs, build variants, re-pinning after a firmware update |
| [docs/flashing.md](docs/flashing.md) | Prerequisites, installation, moving from another root solution, rollback |
| [docs/design.md](docs/design.md) | How the build works and why it is built this way |
| [docs/tuning.md](docs/tuning.md) | Every tuning change, its rationale and what has been measured |
| [docs/validation.md](docs/validation.md) | CI gates, on-device validation procedure and results |
| [docs/security.md](docs/security.md) | Trust model, what is weakened relative to stock, signing key handling |
| [CHANGELOG.md](CHANGELOG.md) | Notable changes |
| [CONTRIBUTING.md](CONTRIBUTING.md) | How to propose a change |

## Repository layout

| Path | Purpose |
|---|---|
| `pins.env` | Every upstream and the commit it is pinned to |
| `config/required.txt` | Options written into `gki_defconfig` and asserted against the final `.config` |
| `scripts/sync-source.sh` | Fetches the Google kernel tree at the pinned commit |
| `scripts/integrate.sh` | Applies every source change |
| `scripts/configure.sh` | Applies the configuration and the build-system changes |
| `scripts/verify.sh` | Build gate: configuration, image contents, exports, BTF |
| `scripts/verify-device.sh` | Read-only check to run on the phone after flashing |
| `scripts/apply-tuning.py` | Image-level defaults behind workflow inputs |
| `scripts/ashmem-c/` | Google's C ashmem driver, used when Rust is turned off |
| `anykernel/` | AnyKernel3 packaging script |
| `.github/workflows/build.yml` | The build workflow |

## Important notes

- **Root has consequences.** Apps and online games that prohibit rooted devices may refuse to run or may
  restrict accounts, whether or not the concealment components are present. Using this kernel with them is
  your own decision and your own risk.
- **Firmware updates.** The kernel must match the firmware it was built for. After an OTA update, restore
  the stock `boot` image or rebuild with updated pins before flashing. See
  [docs/building.md](docs/building.md#re-pinning-after-a-firmware-update).
- **No warranty.** Flashing a kernel can leave a device unbootable until the backup is restored. Keep the
  backup and a computer with `fastboot` within reach.

## Upstream projects

This project integrates the work of others and pins each of them to an exact commit in `pins.env`:
the Android Common Kernel (Google), KernelSU (tiann), susfs4ksu (simonpunk), NoMount (maxsteeel),
Baseband Guard (vc-teahouse), the WildKernels patch collection and GKI build scripts, and AnyKernel3.

## License

The Linux kernel and the vendored ashmem driver in `scripts/ashmem-c/` are licensed under GPL-2.0. Each
upstream project is governed by its own license.
