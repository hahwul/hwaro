"""Compare save-to-HTTP latency and check the entire response after every edit.

    python3 scripts/benchmark_serve.py --baseline /tmp/old --candidate /tmp/new

Use release binaries on the same machine. Both servers run on loopback with
the cache on. Pass --live-reload to include script injection and ignore only
the random revision UUID in each response. Linux reports peak RSS and the
median resident and anonymous memory over the last 40 edits.
"""

import argparse
from contextlib import contextmanager
from http.client import HTTPConnection
from math import ceil
import os
from pathlib import Path
import re
import socket
from statistics import median
import subprocess
import tempfile
from time import monotonic, sleep


@contextmanager
def serve(binary, root, workers, live_reload):
    page = root / "content/post.md"
    page.parent.mkdir(parents=True)
    page.write_text("**Ready**\n", encoding="utf-8")
    (root / "config.toml").write_text('title = "Preview"\n', encoding="utf-8")
    (root / "templates").mkdir()
    template = "<main>{{ content | safe }}</main>"
    if live_reload:
        template = f"<body>{template}</body>"
    (root / "templates/page.html").write_text(template + "\n", encoding="utf-8")
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        port = sock.getsockname()[1]
    command = [binary.resolve(), "serve", "--bind", "127.0.0.1", "--port", str(port),
               "--cache", "--no-open"]
    if not live_reload:
        command.append("--no-live-reload")
    env = dict(os.environ, CRYSTAL_WORKERS=str(workers), NO_COLOR="1")
    with tempfile.TemporaryFile() as log, subprocess.Popen(
        command, cwd=root, env=env, stdout=log, stderr=log
    ) as proc:
        try:
            deadline = monotonic() + 15
            while b"hwaro serve: ready" not in os.pread(log.fileno(), 65536, 0):
                if proc.poll() is not None or monotonic() > deadline:
                    raise RuntimeError(f"{binary} did not start: {os.pread(log.fileno(), 4096, 0)!r}")
                sleep(0.01)
            if b"<strong>Ready</strong>" not in read_page(port):
                raise RuntimeError(f"{binary} did not serve the initial page")
            yield page, port, proc.pid
        finally:
            proc.terminate()
            try:
                proc.wait(timeout=5)
            except subprocess.TimeoutExpired:
                proc.kill()


def read_page(port):
    conn = HTTPConnection("127.0.0.1", port, timeout=2)
    try:
        conn.request("GET", "/post/")
        response = conn.getresponse()
        if response.status != 200:
            raise RuntimeError(f"Unexpected HTTP status {response.status} on port {port}")
        return response.read()
    finally:
        conn.close()


def comparable_body(html):
    revision = rb'<script data-hwaro-revision="[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}"'
    body, count = re.subn(revision, b'<script data-hwaro-revision=""', html)
    if count != 1 or b"__hwaro_livereload" not in body:
        raise RuntimeError("Expected one live reload script with a revision UUID")
    return body


def memory_sample(pid):
    path = Path(f"/proc/{pid}/smaps_rollup")
    try:
        lines = path.read_text().splitlines()
    except OSError:
        return None
    sizes = {line.split()[0]: int(line.split()[1]) / 1024 for line in lines
             if line.startswith(("Rss:", "Anonymous:"))}
    return sizes["Rss:"], sizes["Anonymous:"]


def benchmark(servers, edits, live_reload):
    times = [[], []]
    memory = [[], []]
    for i in range(edits):
        # Vary the phase relative to a 500 ms poll. An immediate save after
        # each response would repeatedly hit the start of the next interval.
        sleep((7 * i % 10) * 0.05)
        marker = f"revision-{i}-end"
        paragraph = "**긴 본문** _emphasis_ `code` [link][a]\n\n"
        text = f"# Article\n\n{marker}\n\n" + paragraph * (500 if i % 2 else 1) + "[a]: /dest\n"
        starts = {}
        pages = {}
        order = (0, 1) if i % 2 else (1, 0)
        for index in order:
            page = servers[index][0]
            starts[index] = monotonic()
            if i % 4 < 2:
                page.write_text(text, encoding="utf-8")
            else:
                temp = page.parents[1] / "replacing.md"
                temp.write_text(text, encoding="utf-8")
                temp.replace(page)
        while len(pages) < 2:
            for index in order:
                if index in pages:
                    continue
                html = read_page(servers[index][1])
                elapsed = monotonic() - starts[index]
                if marker.encode() in html:
                    pages[index] = html
                    times[index].append(elapsed * 1000)
                elif elapsed > 10:
                    raise RuntimeError(f"Server {index} missed edit {i}")
            if len(pages) < 2:
                sleep(0.01)
        if live_reload:
            pages = [comparable_body(pages[index]) for index in (0, 1)]
        if pages[0] != pages[1]:
            raise RuntimeError(f"Response bytes differ for edit {i}")
        if i >= edits - 40:
            for index, (_, _, pid) in enumerate(servers):
                sample = memory_sample(pid)
                if sample:
                    memory[index].append(sample)

    suffix = " (excluding revision UUIDs)" if live_reload else ""
    print(f"{edits} edits, all HTTP bodies matched{suffix}")
    for label, (_, _, pid), samples, usage in zip(("baseline", "candidate"), servers, times, memory):
        p95 = sorted(samples)[ceil(0.95 * edits) - 1]
        summary = f"{label}: median {median(samples):.2f} ms, p95 {p95:.2f} ms"
        status = Path(f"/proc/{pid}/status")
        if status.is_file():
            for line in status.read_text().splitlines():
                if line.startswith("VmHWM:"):
                    summary += f", peak RSS {int(line.split()[1]) / 1024:.2f} MiB"
        if usage:
            rss, anon = zip(*usage)
            summary += (f", last {len(usage)} median RSS {median(rss):.2f} MiB"
                        f" (anonymous {median(anon):.2f} MiB)")
        print(summary)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--baseline", required=True, type=Path)
    parser.add_argument("--candidate", required=True, type=Path)
    parser.add_argument("--edits", type=int, default=60)
    parser.add_argument("--workers", type=int, default=4)
    parser.add_argument("--live-reload", action="store_true")
    args = parser.parse_args()
    if args.edits < 1 or args.workers < 1:
        parser.error("edits and workers must be positive")
    with tempfile.TemporaryDirectory() as directory:
        root = Path(directory)
        with serve(args.baseline, root / "before", args.workers, args.live_reload) as before, \
                serve(args.candidate, root / "after", args.workers, args.live_reload) as after:
            benchmark((before, after), args.edits, args.live_reload)


if __name__ == "__main__":
    main()
