# Security

This page describes what this kernel changes about the security of the device, what the build trusts, and
how the manager signing key is handled.

## Summary

Installing this kernel means running with an unlocked bootloader and with a root solution built into the
kernel. Both are deliberate, and both reduce the protection the stock device offers. The build keeps the
stock kernel hardening features on and asserts them in CI, but it also relaxes three module-integrity
mechanisms that stock GKI enforces.

## What is kept

Asserted against the final configuration on every build:

| Feature | Option |
|---|---|
| Kernel control-flow integrity | `CONFIG_CFI_CLANG=y`, `CONFIG_CFI_PERMISSIVE` off, integer normalisation on |
| Shadow call stack | `CONFIG_SHADOW_CALL_STACK=y` |
| Pointer authentication | `CONFIG_ARM64_PTR_AUTH_KERNEL=y` |
| Memory tagging | `CONFIG_ARM64_MTE=y` |
| Module versioning | `CONFIG_MODVERSIONS=y` (see below for how mismatches are handled) |

SELinux is not modified by the kernel build.

## What is weakened relative to stock

| Change | Consequence |
|---|---|
| Root (KernelSU) | Any app the user grants root to has full control of the device. Grant it sparingly. |
| A symbol CRC mismatch no longer refuses a module | A module built against a different kernel loads instead of being rejected. With matching firmware this is harmless. After a firmware update it can turn a clean refusal into a crash. **Always re-pin and rebuild after an OTA.** |
| Protected-exports lists removed | The kernel no longer reserves a set of symbols for Google-signed modules. |
| `MODULE_SIG_PROTECT` off | Required for the stock `system_dlkm` modules to load on a kernel that cannot verify Google's signature. |
| `adbd` and JDWP sockets hidden from apps (`hide_adb`) | Android Studio cannot attach a debugger to apps on the phone. |
| KernelSU log output off (`ksu_quiet`) | Root-related problems leave no trace in the kernel log. Build with it off to diagnose them. |
| `/proc/config.gz` reports a stock configuration | Tools and people reading it see stock values, not this build's. Use `final.config` from the artifact. |
| 900 mA on USB data ports (`sdp_900ma`) | A USB 2.0 port is specified for 500 mA. Use a port that can supply 900 mA, or turn the input off. |

## What is added

- **Baseband Guard**, an LSM that blocks writes to the modem and bootloader partitions. It reduces the risk
  of a root process damaging partitions that cannot be restored with `fastboot`.
- **A single trusted manager certificate.** The kernel accepts one manager signing certificate: the
  project's own.

## Root concealment and its limits

The build includes SUSFS, NoMount, a stock configuration in place of the real one in `/proc/config.gz`,
and the socket filter described above.
They reduce how visible root is to ordinary apps. They are not a guarantee. Apps and online games that
prohibit rooted devices may detect the modification by other means and may refuse to run or restrict
accounts. This project makes no claim about any specific app, and using it with such apps is the user's
own decision and risk.

## Supply chain

### Pinned

Every source that is patched into the kernel is pinned to a full commit in `pins.env`, and the build
verifies each checkout against its pin: the kernel tree, KernelSU, susfs4ksu, NoMount, Baseband Guard, the
WildKernels patch collection and build scripts, and AnyKernel3. The NoMount and Baseband Guard setup
scripts are fetched from the pinned commit.

### Not pinned

| Input | Why | Mitigation |
|---|---|---|
| Google build tooling (Kleaf, clang, rustc) | `repo` syncs it from the manifest branch next to the kernel. | It is Google's own toolchain for this branch. The compiler version is printed in the build banner and recorded in `verify.log`. |
| `ksud` binary in the manager APK | Taken from the upstream CI run for the pinned KernelSU commit. If that artifact has expired, the latest upstream release is used and the run prints a warning. | The source is the upstream project's own CI. The workflow log states which one was used. |
| GitHub Actions used by the workflow | Referenced by major version tag. | Maintained by GitHub and Gradle. |

Review the integration report artifact of a run to see exactly which files were changed.

## Manager signing key

The KernelSU manager is rebuilt in every run and signed with the project's key. The kernel is built to
trust the certificate of that key and no other.

- The key is stored as GitHub Actions secrets: `KSU_KEYSTORE_B64` (a PKCS#12 keystore, base64-encoded),
  `KSU_KEYSTORE_PASSWORD`, `KSU_KEY_ALIAS` and `KSU_KEY_PASSWORD`.
- Secrets cannot be read back from GitHub. There is no other copy of the private key unless you keep one.
- Because the key is the same in every run, a newer manager APK installs over an older one, and a newer
  kernel accepts the manager that is already installed.

### Forks and missing secrets

A fork does not inherit secrets. Without them the workflow generates a one-off key for the run and prints a
warning. That build works, but its manager only matches its own kernel, and the next build needs its
manager reinstalled. Set the four secrets to avoid this.

### Rotating or replacing the key

Generate a new keystore and store it:

```sh
PW="$(openssl rand -hex 24)"
openssl req -x509 -newkey rsa:2048 -nodes -keyout key.pem -out cert.pem -days 10000 -subj "/CN=op15r-kernel manager"
openssl pkcs12 -export -inkey key.pem -in cert.pem -name op15r-kernel -out manager.p12 -passout "pass:$PW"

base64 -w0 manager.p12 | gh secret set KSU_KEYSTORE_B64
printf %s "$PW"          | gh secret set KSU_KEYSTORE_PASSWORD
printf %s "$PW"          | gh secret set KSU_KEY_PASSWORD
printf %s "op15r-kernel" | gh secret set KSU_KEY_ALIAS
```

Keep `manager.p12` and its password somewhere safe if you want a backup, and delete `key.pem`. After a
rotation, the next kernel only accepts a manager signed with the new key: uninstall the old manager and
install the new one. Root grants are stored on the device, not in the manager app; check them after the
switch.

## Reporting a problem

Open an issue in this repository. For a problem that should not be public, contact the repository owner
through GitHub instead of filing an issue.
