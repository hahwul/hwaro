#!/usr/bin/env python3
"""Record Hwaro's real CLI output and build the two release-film page states."""
import argparse
import json
import os
from pathlib import Path
import subprocess
import tempfile

SCHEDULE = "2030-06-15T09:00:00Z"
BASELINE = "2030-06-14T09:00:00Z"

CONFIG = """title = "Field Notes"
base_url = "https://notes.example.test"
[build]
highlight = false

[[deployment.targets]]
name = "github"
type = "github-pages"
remote = "github"
branch = "gh-pages"
build = true

[[deployment.targets]]
name = "codeberg"
type = "codeberg-pages"
remote = "codeberg"
branch = "pages"
build = true
"""

TEMPLATE = """<!doctype html>
<html lang="en">
<meta charset="utf-8">
<title>{{ page.title }}</title>
<link rel="stylesheet" href="./field.css">
<header><b>FIELD NOTES</b><span>A small journal about the outdoors</span></header>
<main>{{ content }}</main>
<footer>FIELD NOTES / SUMMER ISSUE</footer>
</html>
"""

CSS = """*{box-sizing:border-box}
html{background:#f6eee1;color:#30252b}
body{font:24px/1.4 Georgia,serif;margin:0}
header, main, footer{padding-inline:48px}
header{height:79px;border-bottom:1px solid #c5a99b;display:flex;align-items:center;justify-content:space-between}
header b, footer{font:700 17px/1 ui-monospace,monospace;letter-spacing:.13em;color:#78382c}
header span{font:16px/1 system-ui,sans-serif;color:#604b4c}
main{padding-top:39px;padding-bottom:29px;min-height:324px}
h1{font-size:59px;font-weight:normal;letter-spacing:-.055em;line-height:1;margin:.14em 0 .3em}
p{margin:0 0 21px}
a{color:#873728;text-underline-offset:5px}
strong{color:#773b31}
footer{border-top:1px solid #c5a99b;padding-top:22px}
"""

LANDING = """+++
title = "Field Notes"
+++

# Summer field notes

Observations from the trail, posted one at a time.
"""

SCHEDULED_ENTRY = """{{ content }}
{% set edition = get_page(path="summer/first-light.md") %}
{% if edition %}
<p><strong>LATEST ENTRY</strong> · <a href="{{ edition.url }}">{{ edition.title }}</a></p>
{% else %}
<p><strong>NEXT ENTRY</strong> · June 15, 09:00 UTC</p>
{% endif %}
"""


def write(root, name, data):
    path = root / name
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(data, encoding="utf-8")


def capture(binary, out):
    env = dict(os.environ, NO_COLOR="1", CLICOLOR="0")
    out.mkdir(parents=True, exist_ok=True)
    records = {}

    with tempfile.TemporaryDirectory(prefix="hwaro-film-site-") as work:
        site = Path(work)

        def run(args, expected=0):
            result = subprocess.run(args, cwd=site, env=env, text=True, capture_output=True)
            if result.returncode != expected:
                raise RuntimeError(f"{args} exited {result.returncode}\n{result.stdout}{result.stderr}")
            return result.stdout + result.stderr

        def record(key, args, expected=0):
            output = run([binary, *args], expected)
            records[key] = {
                "command": "hwaro " + " ".join(args),
                "output": output.rstrip().replace(str(site.resolve()), "."),
                "exit": expected,
            }
            return output

        write(site, "config.toml", CONFIG)
        write(site, "templates/page.html", TEMPLATE)
        homepage = TEMPLATE.replace("{{ content }}", SCHEDULED_ENTRY)
        write(site, "templates/home.html", homepage)
        write(site, "templates/index.html", homepage)
        write(site, "static/field.css", CSS)
        write(site, "content/_index.md", LANDING)
        write(site, "content/summer/first-light.md", f'''+++
title = "First Light"
date = "{SCHEDULE}"
+++

# First Light

The first sun reached the ridge at 05:42.
''')
        for key, when in [("before", BASELINE), ("after", SCHEDULE)]:
            run([binary, "build", "--at", when, "-o", out / key, "--quiet"])
        before = (out / "before/index.html").read_text()
        after = (out / "after/index.html").read_text()
        if "NEXT ENTRY" not in before or "/summer/first-light/" not in after:
            raise RuntimeError("The homepage does not show both publication states")

        redirect = '''+++
title = "Trail access moved"
redirect_to = "/summer/old-trail/"
+++
'''
        write(site, "content/trail.md", redirect)
        missing = record("redirectMissing", ["tool", "urls", "--check-redirects"], 1)
        if "/summer/old-trail/" not in missing:
            raise RuntimeError("The redirect report did not show the invalid destination")

        write(site, "content/trail.md", redirect.replace("/summer/old-trail/", "/summer/trail-guide/"))
        write(site, "content/summer/trail-guide.md", '+++\ntitle = "Trail guide"\n+++\nBring a map.\n')
        record("redirectFixed", ["tool", "urls", "--check-redirects"])

        run(["git", "init", "-q"])
        for provider, url in [
            ("github", "https://github.com/demo/field-notes.git"),
            ("codeberg", "https://codeberg.org/demo/field-notes.git"),
        ]:
            run(["git", "remote", "add", provider, url])
            output = record(provider, ["deploy", provider, "--dry-run"])
            if "Build site" not in output or "commit and push if changed" not in output:
                raise RuntimeError(f"The {provider} dry run did not show both steps\n{output}")

    write(out, "terminal.json", json.dumps(records, indent=2) + "\n")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("binary", type=Path)
    parser.add_argument("out", type=Path)
    options = parser.parse_args()
    capture(options.binary.resolve(), options.out.resolve())
