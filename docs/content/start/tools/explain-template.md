+++
title = "explain-template"
description = "Explain which layout a page or section will use"
weight = 10
+++

Run `hwaro tool explain-template` with a content path or published URL to see the
layout chosen by the build. It reports the candidates tested in order and the
setting behind a custom, cascaded, or section-default template. The command
does not write site files.

```bash
hwaro tool explain-template content/guide/install.md
hwaro tool explain-template /guide/install/
hwaro tool explain-template -i ./site -e production /guide/install/ --json
```

| Flag | Description |
|------|-------------|
| -i, --input DIR | Project directory (default: current directory) |
| -e, --env ENV | Configuration overlay. Defaults to `HWARO_ENV` |
| -j, --json | Emit a JSON report |
| -h, --help | Show help |

```text
content/guide/install.md → /guide/install/
Layout: templates/guide.html
  templates/missing.html · template, content/guide/install.md (front matter) · missing
  templates/guide.html · page_template, content/guide/_index.md · selected
```

The JSON report includes `source`, `url`, `status`, and `candidates`. When a
layout is selected, `selected` repeats the winning candidate with its source
setting and template file when applicable. Other statuses are `redirect`,
`unpublished`, and `raw-content`. Exit code 5 indicates that the path or URL
did not match a content page or section in the selected build.

The command explains authored pages, sections, aliases, and section pagination
URLs. It also recognizes single-page reading views and pages generated from local data. Use the content path to
examine a headless page. A content path whose URL is published by another writer, such as a taxonomy index, reports `unpublished`. Draft or future content is available when the
selected build configuration includes it.
