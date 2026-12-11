#!/usr/bin/env python3
"""
Change compile-time defaults in the kernel image. No structure layout, exported symbol or CFI type changes,
so the stock vendor modules are unaffected.

    apply-tuning.py <kernel/common> [--memory] [--sched-slice]

  --memory       mm/compaction.c  sysctl_compaction_proactiveness  20    -> 0
                 mm/page_alloc.c  watermark_boost_factor           15000 -> 0
                 Both remain writable at run time (vm.compaction_proactiveness, vm.watermark_boost_factor).
                 Compaction on demand and kswapd are not changed.

  --sched-slice  kernel/sched/fair.c  sysctl_sched_base_slice  700000 ns -> 500000 ns
                 The kernel scales the value by 1 + ilog2(min(cpus, 8)), so eight cores go from 2.8 ms to
                 2.0 ms. Remains writable at run time (/sys/kernel/debug/sched/base_slice_ns).

Every anchor must match exactly once, otherwise the build stops. See docs/tuning.md for the rationale and
for what has and has not been measured on the device.
"""
import argparse
import pathlib
import sys


def edit_exact(path: pathlib.Path, pairs) -> None:
    text = path.read_text(encoding="utf-8")
    for old, new in pairs:
        count = text.count(old)
        if count != 1:
            sys.exit(f"ERROR: {path}: anchor expected once, found {count}:\n{old!r}")
        text = text.replace(old, new, 1)
    path.write_text(text, encoding="utf-8")
    print(f"tuning: patched {path} ({len(pairs)} change(s))")


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("root")
    ap.add_argument("--memory", action="store_true")
    ap.add_argument("--sched-slice", action="store_true")
    args = ap.parse_args()
    root = pathlib.Path(args.root)

    if args.memory:
        edit_exact(
            root / "mm/compaction.c",
            [(
                "static unsigned int __read_mostly sysctl_compaction_proactiveness = 20;\n",
                "static unsigned int __read_mostly sysctl_compaction_proactiveness = 0;\n",
            )],
        )
        edit_exact(
            root / "mm/page_alloc.c",
            [(
                "static int watermark_boost_factor __read_mostly = 15000;\n",
                "static int watermark_boost_factor __read_mostly = 0;\n",
            )],
        )

    if args.sched_slice:
        edit_exact(
            root / "kernel/sched/fair.c",
            [(
                "unsigned int sysctl_sched_base_slice\t\t\t= 700000ULL;\n"
                "EXPORT_SYMBOL_GPL(sysctl_sched_base_slice);\n"
                "static unsigned int normalized_sysctl_sched_base_slice\t= 700000ULL;\n",
                "unsigned int sysctl_sched_base_slice\t\t\t= 500000ULL;\n"
                "EXPORT_SYMBOL_GPL(sysctl_sched_base_slice);\n"
                "static unsigned int normalized_sysctl_sched_base_slice\t= 500000ULL;\n",
            )],
        )

    if not (args.memory or args.sched_slice):
        print("tuning: nothing selected")


if __name__ == "__main__":
    main()
