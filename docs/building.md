# Building

All builds run in GitHub Actions through the **Build kernel** workflow
(`.github/workflows/build.yml`). There is no supported local build: the workflow is the reference
environment, and its logs are the record of what went into an artifact.

## Stages

| Stage | What it does | Typical duration |
|---|---|---|
| `dry-run` | Syncs the source, applies every change, resolves the configuration and asserts it. Nothing is compiled. | About 12 minutes |
| `build` | Everything in `dry-run`, then the full compile, the verification gate and packaging. Produces workflow artifacts. | About 30 minutes with ThinLTO |
| `release` | Everything in `build`, then publishes a GitHub pre-release tagged to the commit. | As `build` |

Run `dry-run` after any change to `pins.env`, `config/required.txt` or the scripts. Use `release` only for
a configuration that has been validated on the device (see [validation.md](validation.md)).

## Inputs

### Build variant

| Input | Default | Description |
|---|---|---|
| `lto` | `thin` | Link-time optimisation mode: `thin`, `full` or `none`. |
| `rust_mode` | `keep` | How Rust is handled when LTO is on. `keep` leaves Rust enabled and compiles Rust objects to native code. `drop` turns Rust off and installs the C ashmem driver. Ignored with `lto=none`, where Rust is always on. |
| `full_lto_inline` | `0` | `lto=full` only. Link-time inline threshold. `0` gives the smallest image. `default` uses LLVM's own threshold and produces a much larger image; see the note on image size in [design.md](design.md). |

### Tuning

| Input | Default | Description |
|---|---|---|
| `tuning` | on | Applies the base tuning set. |
| `tuning_skip` | `reduce_freeze_timeout increase_ext4_default_commit_age` | Base tuning patches to leave out, separated by spaces. An empty value applies all 18. An unknown name fails the build. |
| `sched_slice` | off | Shortens the EEVDF base slice. Not yet validated on the device. |
| `wq_power_efficient` | on | Sets `CONFIG_WQ_POWER_EFFICIENT_DEFAULT=y`. |

Each item is described in [tuning.md](tuning.md).

### Components

| Input | Default | Description |
|---|---|---|
| `bbrv3` | on | Applies the BBRv3 patch and makes it the default congestion control. If the patch no longer applies, the build continues with stock BBR and prints a warning. |
| `ntsync` | off | Builds NTSync (`/dev/ntsync`), used by Winlator and GameHub. |
| `sdp_900ma` | on | Requests 900 mA instead of 500 mA on a standard USB data port. The port has to be able to supply it (USB 3.0 or better). Boot with `oplus_sdp_900ma=0` to turn it off without rebuilding. |
| `hide_adb` | on | Hides the `adbd` and JDWP control sockets from app UIDs. Android Studio cannot attach a debugger to apps on the phone while this is on. `adb shell` is unaffected. |
| `ksu_quiet` | on | KernelSU prints nothing to the kernel log. Turn it off for a build that is meant to diagnose a root problem. |
| `unicode` | on | Applies the WildKernels Unicode bypass fix. |

## Variants

| `lto` | `rust_mode` | Notes |
|---|---|---|
| `thin` | `keep` | **Default.** The recipe that has run on the device in the predecessor project. |
| `thin` | `drop` | Rust off, C ashmem driver, `rust_binder.ko` not built. |
| `full` | `drop` | Full LTO. Start with `full_lto_inline=0`. Build this only after the ThinLTO build is validated. |
| `full` | `keep` | Builds, but has not been booted on the device. |
| `none` | (ignored) | Google's own recipe: no LTO, Rust on, gendwarfksyms. Closest to stock. |

The validation state of each variant is tracked in [validation.md](validation.md).

## Artifacts

A `build` run uploads three artifacts:

| Artifact | Contents |
|---|---|
| `op15r-kernel-6.12.69-<variant>` | `*-AnyKernel3.zip`, the manager APK, `Image`, `final.config` (the configuration the kernel was really built with), `verify.log`, `size-report.txt`, `verify-device.sh`, `SHA256SUMS.txt` |
| `integration-report-<variant>` | The list of changed files and the configuration check log |
| `bazel-log-<variant>` | The complete compiler log |

`<variant>` encodes the LTO mode, the Rust mode and the KernelSU commit, for example
`lto-thin-rust-keep-ksu-64833c00`.

## Recommended order of builds

Change one thing at a time, so that a problem on the device can be traced to a single change.

1. The default build: ThinLTO, Rust kept, `sched_slice` off.
2. The same with `sched_slice` on, once build 1 is validated.
3. Full LTO (`lto=full`, `rust_mode=drop`, `full_lto_inline=0`), once the ThinLTO builds are validated.

## Re-pinning after a firmware update

A kernel built for one firmware release must not be flashed on another. After an OTA update:

1. On the phone, on the **stock** kernel, read the release string:

   ```sh
   uname -r
   ```

   It has the form `6.12.<n>-android16-<k>-g<sha>-ab<build>-4k`.
2. Find the tag in
   [kernel/common](https://android.googlesource.com/kernel/common/) whose commit starts with `<sha>`.
3. Update `pins.env`:
   - `COMMON_MANIFEST_BRANCH`, `COMMON_TAG`, `COMMON_COMMIT_PREFIX`
   - `STOCK_RELEASE` (the full string from step 1) and `STOCK_SCMVERSION` (the `-g<sha>-ab<build>` part)
   - `STOCK_UTS_TIMESTAMP` (the committer time of that commit, in the format already used in the file)
4. Run the workflow with `stage=dry-run`. Every patch anchor is asserted, so a change in the new tree that
   breaks a patch stops the run with a message naming the file.
5. Run `stage=build`, then validate on the device before daily use.

If the sublevel changes (for example 6.12.69 to 6.12.80), also update the version shown in
`anykernel/anykernel.sh` and in the workflow's artifact names.

## Changing a pin

Every upstream in `pins.env` is a full 40-character commit, and the build verifies the checkout against it.
To move a pin, change the value, run `stage=dry-run`, and review the integration report before building.
