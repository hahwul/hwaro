"""Plan and run the same Crystal spec shards locally and in CI (Python 3.9+)."""

import argparse
import hashlib
import json
import math
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import time
import xml.etree.ElementTree as ET

# Source size is a proxy for compiler work, not a hard memory limit. Leave
# headroom above today's largest group (~4 MiB). Split only the group that
# outgrows its budget, keeping nearby specs together and other caches stable.
MAX_BYTES = 5 * 1024 * 1024

# Use the same checked-in estimates on the planner, workers and local
# checkouts. Live runner noise must not change shard membership or cache keys.
TIMINGS = Path(__file__).with_name("spec_timings.json")
MAX_SECONDS = 240
BYTES_PER_SECOND = 64 * 1024


def profile(reports):
    """Aggregate one complete run (one JUnit report per process)."""
    seconds = {}
    for report in reports:
        for example in ET.parse(report).iter("testcase"):
            path = example.get("file", "").replace("\\", "/")
            # Crystal emits absolute paths, including Windows drive letters.
            _, sep, suffix = ("/" + path).rpartition("/spec/")
            if sep and suffix.endswith("_spec.cr"):
                name = "spec/" + suffix
                seconds[name] = seconds.get(name, 0) + float(example.get("time", 0))
    if not seconds:
        raise ValueError("no spec timings in JUnit reports")
    # Keep the profile small. Round up the slow files to whole seconds.
    return {name: math.ceil(t) for name, t in seconds.items() if t >= 1}


def split(name, files, budget, seconds):
    # Bisect on whichever budget is under more pressure. Recheck both
    # limits in each half, retaining file order and never splitting a file.
    size = sum(item[1] for item in files)
    duration = sum(item[2] for item in files)
    if (size <= budget and duration <= seconds) or len(files) == 1:
        yield name, [path for path, _, _ in files]
        return

    by_time = duration * budget > size * seconds
    total = duration if by_time else size
    accumulated = 0
    best, cut = total + 1, 1
    for i, (_, size, duration) in enumerate(files[:-1], 1):
        accumulated += duration if by_time else size
        difference = abs(total - 2 * accumulated)
        if difference < best:
            best = difference
            cut = i
    yield from split(name + "-0", files[:cut], budget, seconds)
    yield from split(name + "-1", files[cut:], budget, seconds)


def plan(budget=MAX_BYTES, seconds=MAX_SECONDS, timings=None):
    if timings is None:
        timings = json.loads(TIMINGS.read_text(encoding="utf-8"))
    # Put the CLI build and subprocess specs opposite the expensive resource
    # regressions. Services balance the two groups by compile + execution time.
    groups = {"cli": [], "library": []}
    for path in sorted(Path("spec").rglob("*_spec.cr"), key=Path.as_posix):
        name = path.as_posix()
        cli = name.startswith(("spec/functional/", "spec/unit/cli/", "spec/unit/services/"))
        if not cli and b"hwaro_binary" in path.read_bytes():
            cli = True
        size = path.stat().st_size
        duration = timings.get(name, size / BYTES_PER_SECOND)
        if size > budget or duration > seconds:
            print(f"::warning::{name} exceeds the shard budget. Split this spec file.", file=sys.stderr)
        groups["cli" if cli else "library"].append((name, size, duration))

    shards = {}
    for name, files in groups.items():
        if files:
            shards.update(split(name, files, budget, seconds))
    if not shards:
        raise SystemExit("No *_spec.cr files under spec/")
    return shards


def matrix(shards):
    # Include paths as well as contents. Editing a spec should not invalidate
    # the compiler cache in every other job.
    jobs = []
    for name, paths in shards.items():
        digest = hashlib.sha256()
        for path in paths:
            digest.update(path.encode() + b"\0")
            digest.update(hashlib.sha256(Path(path).read_bytes()).digest())
        jobs.append({"name": name, "key": digest.hexdigest()})
    return jobs


def run_binary(binary):
    # The Boehm collector otherwise starts marker threads based on host CPU
    # count. Coordination can dominate short measurements on shared runners.
    # Honour an explicit override and leave the compiler environment alone.
    env = {"GC_MARKERS": "1", **os.environ}
    # Scaling checks compare CPU times. Give them a fresh heap and no
    # leftover worker fibers. Both passes reuse the same compiled binary.
    tags = subprocess.check_output([binary, "--list-tags"], text=True)
    present = {line.partition(":")[0].strip() for line in tags.splitlines()}
    remaining = [binary]
    if "scaling" in present:
        subprocess.run([binary, "--tag", "scaling"], check=True, env=env)
        remaining += ["--tag", "~scaling"]
    if "resource" in present and os.environ.get("HWARO_SPEC_JOBS") == "2":
        # Only the isolated resource regressions overlap the rest. Spool
        # their output so a failure cannot get lost in another spec's dots.
        with tempfile.TemporaryFile() as log:
            command = remaining + ["--tag", "resource"]
            with subprocess.Popen(command, env=env, stdout=log, stderr=subprocess.STDOUT) as child:
                rest = subprocess.run(remaining + ["--tag", "~resource"], env=env)
                status = child.wait()
            log.seek(0)
            shutil.copyfileobj(log, sys.stdout.buffer)
            sys.stdout.flush()
            rest.check_returncode()
            if status:
                raise subprocess.CalledProcessError(status, command)
    else:
        subprocess.run(remaining, check=True, env=env)


def compile_spec(entry, binary, paths):
    # Keep a stable entry point per shard for the compiler cache. Passing
    # hundreds of paths on the command line eventually overflows Windows argv.
    entry.parent.mkdir(exist_ok=True)
    with entry.open("w", encoding="utf-8", newline="\n") as out:
        for path in paths:
            print("require", json.dumps("../" + path, ensure_ascii=False), file=out)
    # Two codegen workers on Linux CI. Keep LLVM serial for large
    # shards, where even one additional context costs hundreds of MiB.
    parallel = sys.platform.startswith("linux") and os.environ.get("HWARO_SPEC_JOBS") == "2"
    small = sum(Path(path).stat().st_size for path in paths) <= MAX_BYTES * 2 // 3
    flags = ["--no-debug", "--threads", "2" if parallel and small else "1"]
    if sys.platform.startswith("linux"):
        flags.append("--link-flags=-Wl,--no-export-dynamic")
    subprocess.run(["crystal", "build", *flags, "-o", binary, entry], check=True)


def run(name, paths, *, prebuilt=False):
    cli = Path("bin/hwaro.exe" if os.name == "nt" else "bin/hwaro")
    if name.startswith("cli") and not cli.is_file():
        raise SystemExit(f"Missing {cli}. Run shards build before testing this shard.")
    entry = Path(f"bin/hwaro-spec-{name}.cr")
    binary = entry.with_suffix(".exe" if os.name == "nt" else "")
    print(f"{name}: {len(paths)} spec files", flush=True)
    start = time.monotonic()
    if prebuilt:
        if not binary.is_file():
            raise SystemExit(f"Missing cached binary {binary}")
    else:
        compile_spec(entry, binary, paths)
    compiled = time.monotonic()
    run_binary(binary)
    build = "cached binary" if prebuilt else f"compile {compiled - start:.1f}s"
    summary = (f"{name}: {len(paths)} files, {build}, "
               f"run {time.monotonic() - compiled:.1f}s")
    if sys.platform.startswith("linux"):
        import resource
        peak = resource.getrusage(resource.RUSAGE_CHILDREN).ru_maxrss // 1024
        summary += f", peak child RSS so far {peak} MiB"
    print(summary, flush=True)
    if "GITHUB_STEP_SUMMARY" in os.environ:
        with open(os.environ["GITHUB_STEP_SUMMARY"], "a", encoding="utf-8") as out:
            print(summary, file=out)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--prebuilt", action="store_true", help="CI only: use an exact binary cache hit")
    parser.add_argument("--matrix", action="store_true", help="print the CI matrix as JSON")
    parser.add_argument("shard", nargs="?", help="run just this shard (default: all, sequentially)")
    parser.add_argument("--timings", nargs="+", metavar="XML", help="summarize JUnit files as JSON")
    args = parser.parse_args()
    if args.timings:
        if args.shard or args.matrix or args.prebuilt:
            parser.error("--timings cannot be combined with a shard or run options")
        print(json.dumps(profile(args.timings), indent=2, sort_keys=True))
        return
    if args.prebuilt and (not args.shard or args.matrix):
        parser.error("--prebuilt requires a single shard")
    shards = plan()
    if args.matrix:
        print(json.dumps(matrix(shards)))
        return
    if args.shard is not None and args.shard not in shards:
        parser.error(f"unknown shard {args.shard!r}, expected one of {', '.join(shards)}")
    for name, paths in shards.items():
        if args.shard is None or name == args.shard:
            run(name, paths, prebuilt=args.prebuilt)


if __name__ == "__main__":
    try:
        main()
    except subprocess.CalledProcessError as error:
        sys.exit(f"{error.cmd[0]} failed with status {error.returncode}")
