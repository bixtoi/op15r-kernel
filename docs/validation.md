# Validation

A build is **validated** when it has passed CI and has then been flashed, booted and exercised on a
OnePlus 15R running the target firmware. This page defines the procedure and records the results.

## Current state

| Variant | Inputs | CI | Device |
|---|---|---|---|
| ThinLTO, Rust kept | defaults | Build passes, image 44.69 MiB ([run 48785599965](https://github.com/bixtoi/op15r-kernel/actions/runs/48785599965)) | **Not yet flashed** |
| ThinLTO, Rust kept, shorter slice | `sched_slice` on | Not yet built | Not yet flashed |
| Full LTO, Rust dropped | `lto=full`, `rust_mode=drop`, `full_lto_inline=0` | Build passes, image 43.50 MiB ([run 48785615911](https://github.com/bixtoi/op15r-kernel/actions/runs/48785615911)) | **Boots** (2026-12-11). First checks pass. Functional checks and soak pending. |
| No LTO | `lto=none` | Not yet built | Not yet flashed |

Update this table with every result, including failures.

## What is already known

The predecessor of this project built the same base tree with the same LTO, Rust and vendor-module
handling, but with a different root solution. Its results on the device explain several decisions here.

| Build | Recipe | Result |
|---|---|---|
| H | No LTO | Booted. On-device check passed. |
| H2 | H, plus extra kernel-log filtering and lifting the unsigned-module symbol restriction | Hung at the first logo. |
| G | ThinLTO, Rust kept, plus the same two additions | Hung at the first logo. |
| T | ThinLTO, Rust kept, without the two additions | Booted. In daily use. |

Conclusions carried into this project:

- ThinLTO with Rust kept boots on this phone.
- One of the two additions in H2 prevents boot. Neither is included here.

What these results do **not** cover: KernelSU as the root solution, and the defaults that differ from build
T (two base tuning patches left out, power-efficient workqueues on).

## Procedure

### Before flashing

1. Confirm the firmware: **Settings > About device** must show `CPH2767_17.0.1.200`.
2. Back up the current `boot` image and copy it to a computer. See [flashing.md](flashing.md).
3. Check `SHA256SUMS.txt` against the files in the artifact.

### First boot

1. Flash and reboot. If the phone does not pass the boot logo within two minutes, restore the backup and
   record the failure.
2. Install the manager APK from the same artifact.
3. Run the on-device check as root and keep the output:

   ```sh
   su -c sh /sdcard/verify-device.sh
   ```

Expected output:

- `uname -r` and `/proc/version` report the stock release string.
- `root-related lines visible in /proc/config.gz: 0`. The file shows stock values by design, for example
  `CONFIG_LTO_NONE=y`.
- `/proc/sdp900ma` reports the SDP entry going from 2500 mW to 4500 mW (when `sdp_900ma` is on).
- About 684 loaded modules.
- No `Oops`, `CFI failure`, `Unknown symbol` or `disagrees about version` lines.
- `Protected symbol` lines for the six modules listed in [design.md](design.md) are expected.

### Functional checks

Exercise each of these at least once: Wi-Fi, mobile data, a phone call, Bluetooth audio, GPS, both cameras
with video recording, fingerprint unlock, NFC if you use it, wired and wireless charging, USB file
transfer, and suspend (leave the phone idle with the screen off for an hour, then read the suspend
statistics printed by `verify-device.sh`).

### Soak

Use the phone normally for 24 hours before calling a build validated. Run the on-device check again at the
end and compare.

### Recording a result

Add a row to **Results** below with the date, the workflow run, the variant, and the outcome. Attach the
`verify-device.sh` output to the pull request or issue that records it.

## Results

| Date | Run | Variant | Outcome |
|---|---|---|---|
| 2026-12-11 | [48785615911](https://github.com/bixtoi/op15r-kernel/actions/runs/48785615911) | Full LTO, Rust dropped | Boots; three boots so far. One of them came up on the `powersave` governor. See below. |

### First boot of the full-LTO build (2026-12-11)

Checked over ADB within three minutes of boot, with the complete boot log from 2 s onwards.

| Check | Result |
|---|---|
| Release string and build date | Equal to stock |
| Loaded modules | 684, the same number as before |
| Crashes, `Oops`, CFI failures, unknown symbols | None |
| KernelSU | Working, manager 3.3.1 (32730) accepted |
| `/dev/ashmem` (C driver) | Present |
| `/proc/config.gz` | Stock configuration, no root-related line |
| TCP, qdisc | `bbr3`, `fq_codel` |
| `workqueue.power_efficient` | `Y` |
| `pm_freeze_timeout` | 10 000 ms, as OnePlus sets it |
| 900 mA charging | `/proc/sdp900ma` reports the SDP entry at 4500 mW; on a laptop data port the USB input current limit reads 900 000 µA |
| Mobile network | Both SIMs registered |
| GPU and display | Adreno driver loaded, 90 Hz mode active |
| The six modules expected to be refused | Not loaded, as expected |

Findings that need follow-up:

- **Vendor modules load without BTF.** `/sys/kernel/btf` holds `vmlinux` and a handful of modules; the stock
  vendor modules are not among them, because their BTF was generated against the stock kernel's BTF. The
  OnePlus scheduler-extension module logs `missing module BTF, cannot register kfunc` twice at load. After
  boot `sched_ext` is `disabled` and `enable_seq` is 0. This is expected to be true of any rebuilt kernel,
  not only this one. What is not known is whether the stock kernel enables a BPF scheduler during games; if
  it does, a rebuilt kernel runs games without it. To be checked against the stock boot image.
- **225 modules report symbol CRC mismatches and load.** Expected: see [design.md](design.md).
- **Warnings from vendor modules.** Five `proc_register` warnings (`/proc/oplus_mem` and `/proc/task_info`
  registered twice by OnePlus modules), one in the touch driver, and one `WARN_ON_ONCE` in `mm/slub.c`
  (`new_slab`: a OnePlus scheduling-information module allocates with `__GFP_ZERO` from a cache that has a
  constructor). All are raised by vendor code running against unmodified kernel code, so the stock kernel
  is expected to show them too; that has not been checked.
- **One boot out of three came up on the `powersave` governor.** On the second boot both cpufreq policies
  were on `powersave` at 384 MHz and the phone was barely usable. The Qualcomm post-boot script
  (`init.kernel.post_boot-alor.sh`) sets that governor as a fallback when it does not recognise the CPU
  layout, and none of its normal settings had been applied. Running the same script again by hand
  restored `walt` immediately. On the third boot, watched every quarter second from 7 s, the script ran
  at boot-completed and set `walt` correctly. In the script's SELinux context every file it reads is
  readable, and no CPU went offline in the log. The trigger on the second boot is **not known**; it was
  the first boot after the manager app was replaced. `verify-device.sh` now prints the governor.
- **Leftovers of a previous root solution can load at the first boot.** On the test phone the previous
  solution's daemon was still installed during the first boot and loaded its own kernel module. See
  [flashing.md](flashing.md).

## Performance and battery measurements

See [tuning.md](tuning.md#how-to-evaluate-a-change) for the method. Record measurements here, including
those that show no difference.

| Date | Comparison | Workload | Result |
|---|---|---|---|
| | | | No measurements yet. |
