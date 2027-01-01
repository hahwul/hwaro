"""Compare two Hwaro release binaries on deterministic, isolated sites.

    ruto verify-perf -- --baseline /tmp/main --candidate /tmp/new --workers 1 2 4
    ruto verify-perf -- --baseline /tmp/main --candidate /tmp/new --count 100 --body-copies 20

Requires Python 3.9+ on Linux or macOS and Crystal for corpus generation.
Build both binaries with the same compiler and flags. Run on an idle host.
Time and memory cover only the CLI process. Check every output tree after
timing, including the cold seeds for warm runs. No default timing threshold.
Generated sources have stable timestamps unless --source-stamps racy is set.
The CSV splits process CPU time into user and system time for I/O comparisons.
"""

import argparse
import csv
import hashlib
import json
import math
import os
from pathlib import Path
import shutil
from statistics import median
import subprocess
import sys
import tempfile
import time


MODES = ("plain", "cold", "warm", "minify")
METRICS = ("wall_ms", "cpu_ms", "rss_mib")


def positive(value):
    number = int(value)
    if number <= 0:
        raise argparse.ArgumentTypeError("expected a positive integer")
    return number


def manifest(site):
    output = site / "public"
    files = {
        str(p.relative_to(output)): hashlib.sha256(p.read_bytes()).digest()
        for p in output.rglob("*") if p.is_file()
    }
    if not files:
        raise RuntimeError(f"empty output in {site}")
    return files


def measure(binary, site, mode, workers, pages, args):
    command = [binary, "build", "--json"]
    if args.jobs:
        command.extend(["--jobs", str(args.jobs)])
    if args.stream:
        command.append("--stream")
    if mode in ("cold", "warm"):
        command.append("--cache")
    if mode == "minify":
        command.append("--minify")
    if mode != "warm":
        # Only remove files in this benchmark's private temporary site.
        (site / ".hwaro_cache.json").unlink(missing_ok=True)
        if (site / "public").exists():
            shutil.rmtree(site / "public")

    env = dict(os.environ, CRYSTAL_WORKERS=str(workers))
    with tempfile.TemporaryFile() as stdout:
        start = time.perf_counter()
        with subprocess.Popen(command, cwd=site, env=env, stdout=stdout) as proc:
            _, status, usage = os.wait4(proc.pid, 0)
            elapsed = time.perf_counter() - start
            proc.returncode = os.waitstatus_to_exitcode(status)
        stdout.seek(0)
        result = stdout.read()
    if proc.returncode:
        raise RuntimeError(f"{command} exited {proc.returncode}: {result!r}")
    receipt = json.loads(result)
    hits = pages if mode == "warm" else 0
    if (receipt["status"] != "ok" or receipt["pages_not_published"] != 0
            or receipt["cache_hits"] != hits or receipt["pages_generated"] != pages - hits):
        raise RuntimeError(f"unexpected {mode} receipt from {binary}: {receipt}")
    cpu = usage.ru_utime + usage.ru_stime
    rss = usage.ru_maxrss / (1024**2 if sys.platform == "darwin" else 1024)
    return elapsed * 1000, cpu * 1000, rss, usage.ru_utime * 1000, usage.ru_stime * 1000


def compare(args, root, writer):
    source = root / "source"
    generator = Path(__file__).with_name("benchmark_run.cr")
    subprocess.run(["crystal", "run", generator, "--", "--generate-only",
                    "--dir", source, "--shape", args.shape, "--count", str(args.count)],
                   check=True)
    # A just-generated corpus crosses Cache's two-second racy window
    # mid-comparison. Keep both binaries on the same path for every round.
    # A future stamp forces revalidation even when a run takes minutes.
    stamp = int(time.time()) + (86400 if args.source_stamps == "racy" else -60)
    pages = 0
    for path in (source / "content").rglob("*.md"):
        if args.body_copies > 1 and path.name != "_index.md":
            # Increase Markdown work without changing page count, metadata,
            # links between files or the number of output files.
            head, end, body = path.read_bytes().partition(b"\n+++\n")
            if not end or not body:
                raise ValueError(f"missing generated front matter or body in {path}")
            path.write_bytes(head + end + b"\n\n".join([body] * args.body_copies))
        os.utime(path, (stamp, stamp))
        pages += 1
    if not pages:
        raise RuntimeError("corpus has no pages")
    binaries = {"baseline": args.baseline.resolve(), "candidate": args.candidate.resolve()}
    expected = {}
    passed = True
    for workers in args.workers:
        for mode in args.modes:
            label = f"{args.shape} {pages} pages  workers={workers}  {mode}"
            if args.body_copies > 1:
                label += f"  body copies={args.body_copies}"
            if args.source_stamps == "racy":
                label += " (racy stamps)"
            if args.jobs:
                label += f" --jobs {args.jobs}"
            if args.stream:
                label += " --stream"
            samples, count = run_case(args, source, binaries, pages, workers, mode, label,
                                      expected, writer)
            if not report(label, count, samples, args.max_regression):
                passed = False
    return passed


def run_case(args, source, binaries, pages, workers, mode, label, expected, writer):
    samples = {key: [] for key in binaries}
    with tempfile.TemporaryDirectory(dir=source.parent) as work:
        # Warm hits need each binary's own seed. Every other mode removes
        # both output and cache before timing, so keep the path identical:
        # assigning a different directory to each binary confounds I/O costs.
        if mode == "warm":
            sites = {key: shutil.copytree(source, Path(work) / key) for key in binaries}
        else:
            sites = dict.fromkeys(binaries, shutil.copytree(source, Path(work) / mode))
        # Round zero primes both binaries and seeds separate warm caches.
        for run in range(args.runs + 1):
            order = reversed(binaries) if run and run % 2 == 0 else binaries
            for key in order:
                site = sites[key]
                actual = "cold" if run == 0 and mode == "warm" else mode
                stats = measure(binaries[key], site, actual, workers, pages, args)
                files = manifest(site)
                # Plain, cold and warm must agree across worker counts too.
                ref = expected.setdefault(mode == "minify", files)
                if files != ref:
                    diff = sorted(p for p in files.keys() | ref.keys()
                                  if files.get(p) != ref.get(p))
                    raise RuntimeError(f"{label} {key} run {run} differs: {diff[:5]}")
                if run:
                    samples[key].append(stats)
                    if writer:
                        shape = args.shape if args.body_copies == 1 else f"{args.shape}-x{args.body_copies}"
                        writer.writerow([shape, pages, workers, args.jobs or "auto",
                                         mode, args.stream, run, key,
                                         len(files), *(round(x, 3) for x in stats), args.source_stamps])
    return samples, len(files)


def report(label, count, samples, limit):
    passed = True
    print(f"{label}  {count} files matched")
    for name, before, after in zip(METRICS, zip(*samples["baseline"]),
                                  zip(*samples["candidate"])):
        a, b = median(before), median(after)
        delta = 100 * (b / a - 1) if a else (math.inf if b else 0)
        print(f"  {name:8} {a:9.2f} -> {b:9.2f} ({delta:+6.1f}%)"
              f"  ranges [{min(before):.1f}, {max(before):.1f}]"
              f" [{min(after):.1f}, {max(after):.1f}]", flush=True)
        if limit is not None and delta > limit:
            passed = False
    return passed


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--baseline", type=Path, required=True)
    parser.add_argument("--candidate", type=Path, required=True)
    parser.add_argument("--shape", choices=("public", "harsh"), default="public")
    parser.add_argument("--count", type=positive, default=1000)
    parser.add_argument("--body-copies", type=positive, default=1,
                        help="repeat each generated article body without duplicating front matter")
    parser.add_argument("--runs", type=positive, default=5)
    parser.add_argument("--workers", nargs="+", type=positive, default=[1, 4],
                        help="CRYSTAL_WORKERS values for the runtime")
    parser.add_argument("--source-stamps", choices=("stable", "racy"), default="stable",
                        help="keep source mtimes outside the cache race window or force revalidation")
    parser.add_argument("--jobs", type=positive, help="override automatic render concurrency")
    parser.add_argument("--stream", action="store_true", help="build in streaming mode")
    parser.add_argument("--modes", nargs="+", choices=MODES, default=MODES)
    parser.add_argument("--csv", type=Path, help="new file for individual samples")
    parser.add_argument("--max-regression", type=float, metavar="PERCENT",
                        help="fail if any median increases by more than this percentage")
    args = parser.parse_args()
    if args.max_regression is not None and not (0 <= args.max_regression < math.inf):
        parser.error("--max-regression must be finite and nonnegative")
    if sys.platform not in ("linux", "darwin"):
        parser.error("peak RSS measurement requires Linux or macOS")
    with tempfile.TemporaryDirectory(prefix="hwaro-perf-") as tmp:
        if args.csv:
            with args.csv.open("x", newline="") as handle:
                writer = csv.writer(handle)
                writer.writerow(["shape", "pages", "workers", "jobs", "mode", "stream", "run", "binary",
                                 "files", *METRICS, "user_ms", "system_ms", "source_stamps"])
                passed = compare(args, Path(tmp), writer)
        else:
            passed = compare(args, Path(tmp), None)
    if not passed:
        sys.exit("median regression exceeded the configured limit")


if __name__ == "__main__":
    try:
        main()
    except (OSError, RuntimeError, ValueError) as error:
        sys.exit(str(error))
