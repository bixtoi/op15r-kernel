# Validation

A build is **validated** when it has passed CI and has then been flashed, booted and exercised on a
OnePlus 15R running the target firmware. This page defines the procedure and records the results.

## Current state

| Variant | Inputs | CI | Device |
|---|---|---|---|
| ThinLTO, Rust kept | defaults | Build passes, image 44.69 MiB ([run 48785599965](https://github.com/bixtoi/op15r-kernel/actions/runs/48785599965)) | **Not yet flashed** |
| ThinLTO, Rust kept, shorter slice | `sched_slice` on | Not yet built | Not yet flashed |
| Full LTO, Rust dropped | `lto=full`, `rust_mode=drop`, `full_lto_inline=0` | Build passes, image 43.50 MiB ([run 48785615911](https://github.com/bixtoi/op15r-kernel/actions/runs/48785615911)) | **Not yet flashed** |
| No LTO | `lto=none` | Not yet built | Not yet flashed |

No build from this repository has been booted on the device. Update this table with every result,
including failures.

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
| | | | No results yet. |

## Performance and battery measurements

See [tuning.md](tuning.md#how-to-evaluate-a-change) for the method. Record measurements here, including
those that show no difference.

| Date | Comparison | Workload | Result |
|---|---|---|---|
| | | | No measurements yet. |
