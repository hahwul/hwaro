"""Compare two release builds of benchmark_markdown.cr on the same inputs.

The binaries must use the same profile and the uninstrumented benchmark.
See .github/NATIVE_MARKDOWN.md for the pinned baseline and build commands.
"""

import argparse
import json
import os
import subprocess
from math import ceil, isfinite
from pathlib import Path
from statistics import median


def measure(binary, roots, profile):
    command = [binary, *(["--bare"] if profile == "bare" else []), *roots]
    output = subprocess.check_output(command, env=dict(os.environ, CRYSTAL_WORKERS="1"))
    rows = {root: [] for root in roots}
    for line in output.splitlines():
        row = json.loads(line)
        root = row["root"]
        if row["profile"] != profile or len(row["samples"]) != 1:
            raise ValueError(f"{binary}: expected uninstrumented {profile} results")
        if row["run"] != len(rows[root]) + 1:
            raise ValueError(f"{binary}: unexpected run number for {root}")
        sample = row["samples"][0]
        if sample["stage"] != "markdown" or sample["calls"] != 1:
            raise ValueError(f"{binary}: missing render total for {root}")
        if not row.get("sha256"):
            raise ValueError(f"{binary}: rebuild with the current benchmark_markdown.cr")
        corpus = (row["pages"], row["input_bytes"], row["output_bytes"], row["sha256"])
        rows[root].append((corpus, sample["ns"] / 1e6, sample["allocated_bytes"] / 2**20))
    for root, passes in rows.items():
        if len(passes) != 7:
            raise ValueError(f"{binary}: expected seven measured passes for {root}")
    return rows


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--baseline", required=True, type=Path)
    parser.add_argument("--candidate", required=True, type=Path)
    parser.add_argument("--profile", choices=("bare", "page"), default="bare")
    parser.add_argument("--pairs", type=int, default=6)
    parser.add_argument("--min-time-saving", type=float, default=0, help="percent")
    parser.add_argument("--min-allocation-saving", type=float, default=0, help="percent")
    parser.add_argument("roots", nargs="+", help="Markdown content directories")
    args = parser.parse_args()
    if args.pairs < 2 or args.pairs % 2:
        parser.error("--pairs must be positive and even to balance run order")
    if len(set(args.roots)) != len(args.roots):
        parser.error("pass each directory once")
    limits = (args.min_time_saving, args.min_allocation_saving)
    if not all(isfinite(limit) and limit <= 100 for limit in limits):
        parser.error("minimum savings must be finite and at most 100%")

    binaries = [args.baseline.resolve(), args.candidate.resolve()]
    samples = {root: [[], []] for root in args.roots}
    for pair in range(args.pairs):
        for index in ((0, 1) if pair % 2 == 0 else (1, 0)):
            for root, passes in measure(binaries[index], args.roots, args.profile).items():
                samples[root][index].extend(passes)

    passed = True
    for root, (before, after) in samples.items():
        corpora = {corpus for corpus, _, _ in before + after}
        if len(corpora) != 1:
            raise ValueError(f"{root}: Markdown inputs or rendered HTML differ")
        pages, _, _, _ = corpora.pop()
        print(f"{args.profile} {root}  {pages} files  {len(before)} samples per binary")
        for column, (unit, limit) in enumerate(zip(("ms", "MiB allocated"), limits), 1):
            first, second = (sorted(row[column] for row in run) for run in (before, after))
            old, new = median(first), median(second)
            if old <= 0:
                raise ValueError(f"{root}: no baseline measurement for {unit}")
            saving = 100 * (1 - new / old)
            ok = saving >= limit
            passed &= ok
            print(f"  {old:.2f} -> {new:.2f} {unit}  {saving:+.1f}% saved"
                  f"  (minimum {limit:g}%)  {'PASS' if ok else 'FAIL'}")
            if unit == "ms":
                index = ceil(0.95 * len(first)) - 1
                print(f"  p95 {first[index]:.2f} -> {second[index]:.2f} ms")
    return 0 if passed else 1


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except (OSError, subprocess.CalledProcessError, ValueError) as error:
        raise SystemExit(str(error)) from error
