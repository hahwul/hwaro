"""Compare save-to-HTTP latency and check the entire response after every edit.

    python3 scripts/benchmark_serve.py --baseline /tmp/old --candidate /tmp/new
    python3 scripts/benchmark_serve.py --baseline /tmp/old --candidate /tmp/new --pages 3000 --layout list
    python3 scripts/benchmark_serve.py --baseline /tmp/old --candidate /tmp/new --pages 3000 --layout complex --live-reload --keep-alive
    python3 scripts/benchmark_serve.py --baseline /tmp/old --candidate /tmp/new --pages 3000 --layout navigation --live-reload --keep-alive

Use release binaries on the same machine. Both servers run on loopback with
the cache on. Pass --live-reload to include script injection and ignore
the random revision UUID in each response. By default each poll opens a new
connection. Pass --keep-alive to reuse one per server across edits. The
navigation layout checks each absolute permalink before comparing bodies
with the two ephemeral loopback ports normalized.
Linux reports peak RSS and the median resident and anonymous memory over
the last 40 edits.
"""

import argparse
from concurrent.futures import ThreadPoolExecutor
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


def write_site(root, pages, layout, live_reload):
    page = root / "content/post.md"
    page.parent.mkdir(parents=True)
    page.write_text("**Ready**\n", encoding="utf-8")
    for i in range(pages - 1):
        body = f'+++\ntitle = "Trial {i}"\n'
        if layout in ("complex", "navigation") and i % 4 == 0:
            body += 'tags = ["crystal", "build"]\n[extra]\nsubtitle = "Example"\n'
        body += f'+++\n## 제목 {i}\n\n'
        body += "*em* **strong** and `inline code`. See [this][a].\n\n> 한글\n\n- 1\n- 2\n\n" * 4
        body += "| Name | Age |\n|-|-|\n| `α` | 1 |\n\n[a]: https://example.org\n"
        (page.parent / f"p{i}.md").write_text(body, encoding="utf-8")
    (root / "config.toml").write_text('title = "Preview"\n', encoding="utf-8")
    (root / "templates").mkdir()
    if layout in ("complex", "navigation"):
        (root / "templates/base.html").write_text(
            '<!DOCTYPE html><html lang="ko"><head><title>{{ page.title }} | {{ site.title }}</title></head>'
            '<body>{% include "header.html" %}<main>{% block article %}{% endblock %}</main>'
            '<footer>{{ site.pages | length }} · {{ get_page(path="/p1").title }}</footer></body></html>',
            encoding="utf-8")
        (root / "templates/header.html").write_text(
            '{% set home = get_page(path="p0.md") %}<nav><a href="{{ home.url }}">{{ home.title }}</a>'
            '{% for tag in home.tags %}<span>{{ tag }}</span>{% endfor %}</nav>', encoding="utf-8")
        links = ""
        if layout == "navigation":
            links = ('<a href="{{ page.permalink }}">{{ page.title }}</a>'
                     '{% if page.lower %}{{ page.lower.title }}{% endif %}'
                     '{% if page.higher %}{{ page.higher.title }}{% endif %}')
        (root / "templates/page.html").write_text(
            '{% extends "base.html" %}{% block article %}<article data-url="{{ page.url }}">'
            '<h1>{{ page.title }}</h1>{% if page.extra.subtitle %}{{ page.extra.subtitle }}{% endif %}'
            '{% for tag in page.tags %}<a>{{ tag }}</a>{% endfor %}'
            '{{ page.word_count }} {{ page.reading_time }} {{ content | safe }}</article>'
            + links + '{% endblock %}',
            encoding="utf-8")
        return page
    header = {
        "local": "",
        "list": "{{ site.pages | length }}",
        "lookup": "{{ site.pages | length }} {{ get_page(path='p0.md').title }}",
        "dynamic": "{{ site.pages | length }} {{ get_page(path=page.path).title }}",
    }[layout]
    template = header + "<main>{{ content | safe }}</main>"
    if live_reload:
        template = f"<body>{template}</body>"
    (root / "templates/page.html").write_text(template + "\n", encoding="utf-8")
    return page


@contextmanager
def serve(binary, root, workers, live_reload=False, keep_alive=False, pages=1, layout="local"):
    page = write_site(root, pages, layout, live_reload)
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
        client = HTTPConnection("127.0.0.1", port, timeout=2) if keep_alive else None

        def fetch():
            html = read_page(port, client)
            if layout == "navigation":
                link = f'href="http://127.0.0.1:{port}/post/"'.encode()
                if html.count(link) != 1:
                    raise RuntimeError(f"Missing or duplicate permalink {link!r}")
                html = html.replace(link, b'href="http://127.0.0.1:PORT/post/"')
            return html

        try:
            deadline = monotonic() + 15
            while b"hwaro serve: ready" not in os.pread(log.fileno(), 65536, 0):
                if proc.poll() is not None or monotonic() > deadline:
                    raise RuntimeError(f"{binary} did not start: {os.pread(log.fileno(), 4096, 0)!r}")
                sleep(0.01)
            if b"<strong>Ready</strong>" not in fetch():
                raise RuntimeError(f"{binary} did not serve the initial page")
            yield page, fetch, proc.pid
        finally:
            if client:
                client.close()
            proc.terminate()
            try:
                proc.wait(timeout=5)
            except subprocess.TimeoutExpired:
                proc.kill()


def read_page(port, client=None):
    conn = client or HTTPConnection("127.0.0.1", port, timeout=2)
    try:
        conn.request("GET", "/post/")
        response = conn.getresponse()
        if response.status != 200:
            raise RuntimeError(f"Unexpected HTTP status {response.status} on port {port}")
        body = response.read()
        if client and response.will_close:
            raise RuntimeError(f"Server on port {port} closed a keep-alive connection")
        return body
    finally:
        if client is None:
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
    sizes = {}
    for line in lines:
        if line.startswith(("Rss:", "Anonymous:")):
            key, value, _ = line.split()
            sizes[key] = int(value) / 1024
    if "Rss:" in sizes and "Anonymous:" in sizes:
        return sizes["Rss:"], sizes["Anonymous:"]
    return None


def wait_for_edit(index, fetch, marker, start):
    while True:
        html = fetch()
        elapsed = monotonic() - start
        if marker in html:
            return html, elapsed * 1000
        if elapsed > 10:
            raise RuntimeError(f"Server {index} missed {marker!r}")
        sleep(0.01)


def benchmark(servers, edits, live_reload, pool):
    times = [[], []]
    memory = [[], []]
    for i in range(edits):
        # Vary the phase relative to a 500 ms poll. An immediate save after
        # each response would repeatedly hit the start of the next interval.
        sleep((7 * i % 10) * 0.05)
        marker = f"revision-{i}-end"
        paragraph = "**긴 본문** _emphasis_ `code` [link][a]\n\n"
        text = f"# Article\n\n{marker}\n\n" + paragraph * (500 if i % 2 else 1) + "[a]: /dest\n"
        pending = {}
        order = (0, 1) if i % 2 else (1, 0)
        for index in order:
            page, fetch, _ = servers[index]
            start = monotonic()
            if i % 4 < 2:
                page.write_text(text, encoding="utf-8")
            else:
                temp = page.parents[1] / "replacing.md"
                temp.write_text(text, encoding="utf-8")
                temp.replace(page)
            # A delayed TCP response on one server must not block polling
            # the other or inflate its save-to-response time.
            pending[index] = pool.submit(wait_for_edit, index, fetch, marker.encode(), start)
        left, left_ms = pending[0].result()
        right, right_ms = pending[1].result()
        times[0].append(left_ms)
        times[1].append(right_ms)
        if live_reload:
            left, right = comparable_body(left), comparable_body(right)
        if left != right:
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
        # VmHWM uses approximate counters. A smaps_rollup sample can be
        # higher, in which case we know the peak reached at least that RSS.
        peak = max((rss for rss, _ in usage), default=0)
        status = Path(f"/proc/{pid}/status")
        if status.is_file():
            for line in status.read_text().splitlines():
                if line.startswith("VmHWM:"):
                    peak = max(peak, int(line.split()[1]) / 1024)
        if peak:
            summary += f", peak RSS {peak:.2f} MiB"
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
    parser.add_argument("--pages", type=int, default=1, help="total pages, including the edited post")
    parser.add_argument("--layout", choices=("local", "list", "lookup", "dynamic", "complex", "navigation"),
                        default="local", help="post, page count, literal or dynamic get_page, inherited layout "
                        "with a partial, or that same layout with prev/next and permalink")
    parser.add_argument("--live-reload", action="store_true")
    parser.add_argument("--keep-alive", action="store_true")
    args = parser.parse_args()
    if min(args.edits, args.workers, args.pages) < 1:
        parser.error("edits, workers and pages must be positive")
    if args.layout == "lookup" and args.pages < 2:
        parser.error("lookup requires a second page (--pages 2 or more)")
    if args.layout in ("complex", "navigation") and args.pages < 3:
        parser.error(f"{args.layout} requires two lookup targets (--pages 3 or more)")
    if args.layout == "navigation":
        print("Checking absolute permalinks and normalizing the loopback ports")
    with tempfile.TemporaryDirectory() as directory, ThreadPoolExecutor(max_workers=2) as pool:
        root = Path(directory)
        options = (args.workers, args.live_reload, args.keep_alive, args.pages, args.layout)
        with serve(args.baseline, root / "before", *options) as before, \
                serve(args.candidate, root / "after", *options) as after:
            benchmark((before, after), args.edits, args.live_reload, pool)


if __name__ == "__main__":
    main()
