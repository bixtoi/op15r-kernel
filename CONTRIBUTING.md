# Contributing

Thank you for helping to improve this project. The rules below exist because a mistake here can leave a
phone unable to boot.

## Before you open a pull request

1. Run the workflow with `stage=dry-run` on your branch and link the run. A pull request without a passing
   dry run is not reviewed.
2. Keep each pull request to one change. A change that cannot be isolated cannot be evaluated on the
   device.
3. Update the documentation in the same pull request. If an input, a default or a pin changes, the pages
   under `docs/` and `CHANGELOG.md` change with it.

## Source changes

- Every scripted edit must assert its anchor: the text it replaces has to be found exactly once, and the
  build has to stop otherwise. Follow the existing pattern in `scripts/integrate.sh`.
- Every upstream is pinned to a full 40-character commit in `pins.env`. Do not track a branch.
- Do not change structure layouts, exported symbols or anything else the stock vendor modules depend on.
- New configuration options go into `config/required.txt`, or into `required_config()` in `scripts/lib.sh`
  when they depend on a workflow input, so that they are asserted against the final configuration.

## Tuning changes

- State what you measured, on which build, and how. Follow the method in
  [docs/tuning.md](docs/tuning.md#how-to-evaluate-a-change).
- Check the running system first. If the firmware overwrites a value at boot, a compile-time default for it
  does not belong here.
- A change without a measurement can be accepted as an input that is off by default. Say plainly in
  `docs/tuning.md` that it is unmeasured.

## Reporting results from a device

Results are as valuable as code. To report one, add a row to the tables in
[docs/validation.md](docs/validation.md) and attach the output of `verify-device.sh`. Report failures too:
a build that does not boot tells us as much as one that does.

## Commit messages

Use a short imperative subject line, then explain what changed and why. Mention the workflow run that
verified the change.
