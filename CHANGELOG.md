# Changelog

Notable changes to this project. Dates are UTC.

## Unreleased

### Added

- Build pipeline for the OnePlus 15R on firmware `CPH2767_17.0.1.200`: Google GKI
  `android16-6.12-2026-03_r70` (Linux 6.12.69) with KernelSU built in, SUSFS, NoMount and Baseband Guard.
- Workflow stages `dry-run`, `build` and `release`, with a verification gate before any artifact is
  produced.
- KernelSU manager built from the same commit as the kernel driver and signed with a fixed project key.
- ThinLTO with Rust kept as the default variant; full LTO and no LTO selectable.
- `tuning_skip` input. `reduce_freeze_timeout` and `increase_ext4_default_commit_age` are left out by
  default.
- `wq_power_efficient` input (on by default) and `sched_slice` input (off by default).
- Documentation: building, flashing, design, tuning, validation and security.
- Device observations from a OnePlus 15R on the target firmware (2026-12-11), recorded in
  `docs/tuning.md`.

### Decided against

- Compile-time defaults for proactive compaction and watermark boosting: the firmware already sets both to
  0 at boot.
- The two additions that prevented boot in the predecessor project (extra kernel-log filtering, lifting
  the unsigned-module symbol restriction).

### Validation

- No build from this repository has been booted on the device yet. See `docs/validation.md`.
