# Flashing

Read this page to the end before you start.

## Requirements

- OnePlus 15R (`CPH2767`) on firmware **`CPH2767_17.0.1.200`**. Check **Settings > About device**. A kernel
  built for one firmware release must not be flashed on another.
- An unlocked bootloader.
- A computer with `adb` and `fastboot`, and a USB cable. You need them to recover if the phone does not
  boot.
- The `op15r-kernel-6.12.69-<variant>` artifact from a workflow run. It contains:

  | File | Purpose |
  |---|---|
  | `*-AnyKernel3.zip` | Flashable package. Writes the `boot` partition of the active slot only. |
  | The manager APK (`*.apk`) | The KernelSU manager that matches this kernel |
  | `verify-device.sh` | Read-only check to run after flashing |
  | `SHA256SUMS.txt` | Checksums of the above |

## 1. Back up the current boot image

On the phone, as root:

```sh
su -c 'dd if=/dev/block/by-name/boot$(getprop ro.boot.slot_suffix) of=/sdcard/boot-backup.img'
```

Copy `boot-backup.img` to the computer and confirm that it arrived:

```sh
adb pull /sdcard/boot-backup.img
```

Do not continue without the backup on the computer.

## 2. If you are moving from another root solution

The kernel decides which manager app it accepts. After flashing, the manager of the previous root solution
no longer controls root, and the KernelSU manager from the artifact takes over.

Before flashing:

- **Zygisk.** KernelSU does not include a Zygisk implementation. If you use Zygisk modules and your current
  root solution provides Zygisk itself, those modules stop working until you install a standalone Zygisk
  implementation as a module.
- **Kernel patch modules (KPM).** KernelSU has no KPM support. Anything that depends on it stops working.
- **Modules.** Modules live in `/data/adb/modules` and stay on the device, but we have not tested carrying
  them from one root solution to another. Note which modules you have, and be prepared to reinstall them.
  If the phone does not finish booting after the switch, a module is the first thing to suspect: boot with
  the backup restored, disable modules, and try again.
- **Root grants.** Expect to grant root to your apps again in the KernelSU manager. We have not tested
  whether grants carry over.
- **The old daemon runs once more.** Until the KernelSU manager from the artifact has been installed and
  opened, the previous solution's daemon is still in `/data/adb` and runs at the first boot. On the test
  phone it loaded its own kernel module (a kernel patch module loader) during that boot. Install the new
  manager, let it replace the daemon, and reboot once more. Then check that no such module is listed:
  `verify-device.sh` prints "kernel modules not from the firmware". Remove what the old solution left in
  `/data/adb` if you do not want it.

## 3. Flash

1. Copy `*-AnyKernel3.zip` to the phone.
2. Flash it with a kernel flasher app. The package checks the device name and refuses any other device.
3. Reboot.

If the phone does not pass the boot logo within two minutes, go to [Rollback](#rollback).

## 4. After the first boot

1. Install the manager APK from the same artifact. A manager from another build of this project works as
   long as the repository signing key has not changed. A manager downloaded from elsewhere is not accepted
   by this kernel.
2. Open the manager and confirm that it reports KernelSU as working.
3. Copy `verify-device.sh` to the phone and run it:

   ```sh
   su -c sh /sdcard/verify-device.sh
   ```

   [validation.md](validation.md) lists the expected output.
4. Work through the functional checks in [validation.md](validation.md#functional-checks).

## Rollback

Put the phone into fastboot mode with its hardware keys (see the OnePlus instructions for this model),
connect it to the computer, and restore the backup:

```sh
fastboot flash boot boot-backup.img
fastboot reboot
```

This restores exactly what was running before, including the previous root solution.

## Firmware updates

Before installing an OTA update, restore the stock `boot` image of your current firmware (from the full
firmware package, or from a backup taken while the phone was still on the stock kernel), or the update may
fail to apply. After the update, the kernel on the phone is stock again. Do not flash an older build of
this kernel on the new firmware: re-pin and rebuild first, as described in
[building.md](building.md#re-pinning-after-a-firmware-update).

## Known limitations

- Six GKI modules are refused at boot (`usbserial`, `ftdi_sio`, `cdc-acm`, `9pnet_fd`, `rfcomm`,
  `rust_binder`). Kernel USB-serial adapters do not work. Nothing else is affected in normal use.
- With `hide_adb` on, Android Studio cannot attach a debugger to apps on the phone. `adb shell`, file
  transfer and `logcat` work.
- With `ksu_quiet` on, KernelSU writes nothing to the kernel log.
- `/proc/config.gz` reports a stock configuration, not this build's. The real one is `final.config` in the
  artifact.
- With `sdp_900ma` on, the phone asks a USB data port for 900 mA. Use a port that can supply it (USB 3.0 or
  better).
