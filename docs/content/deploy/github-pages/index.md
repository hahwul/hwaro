+++
title = "GitHub Pages"
description = "Deploy your Hwaro site to GitHub Pages"
weight = 2
+++

Deploy your Hwaro site to GitHub Pages for free hosting.

## Prerequisites

- GitHub repository
- Hwaro site ready to build

## Method 1: GitHub Actions (Recommended)

Use the official [`hahwul/hwaro`](https://github.com/hahwul/hwaro) action to build and deploy without installing Hwaro manually.

### Create Workflow

You can auto-generate the workflow file using:

```bash
hwaro tool platform github-pages
```

Or create `.github/workflows/deploy.yml` manually:

```yaml
---
name: Hwaro CI/CD

on:
  push:
    branches: [main]
  pull_request:
    branches: [main]
  workflow_dispatch:

permissions:
  contents: write

jobs:
  build:
    runs-on: ubuntu-latest
    if: github.event_name == 'pull_request'
    steps:
      - name: Checkout
        uses: actions/checkout@v6

      - name: Build Only
        uses: hahwul/hwaro@v1
        with:
          build_only: true

  deploy:
    runs-on: ubuntu-latest
    if: (github.event_name == 'push' || github.event_name == 'workflow_dispatch') && github.ref == 'refs/heads/main'
    steps:
      - name: Checkout
        uses: actions/checkout@v6

      - name: Build and Deploy
        uses: hahwul/hwaro@v1
        with:
          token: ${{ secrets.GITHUB_TOKEN }}
```

### Action Inputs

| Input | Description | Default |
|-------|-------------|---------|
| `build_dir` | Directory containing the Hwaro site | `.` (repository root) |
| `build_only` | Only build without deploying | `false` |
| `pages_branch` | Branch to push the built site to | `gh-pages` |
| `output_dir` | Output directory the action builds into and deploys | `public` |
| `build_flags` | Extra flags passed to `hwaro build` | — |
| `repository` | Repository to deploy to | current repository |
| `github_hostname` | GitHub hostname (for GitHub Enterprise) | `github.com` |
| `token` | GitHub token for deployment | workflow token when deploying; none for `build_only` runs |

If your Hwaro site is in a subdirectory (e.g., `docs/`), set `build_dir`:

```yaml
- name: Build and Deploy
  uses: hahwul/hwaro@v1
  with:
    build_dir: "docs"
    token: ${{ secrets.GITHUB_TOKEN }}
```

### Pinning a Version

`@v1` follows the 1.x releases: a site gets fixes and new features, and never an unreleased build or the next major version (see [Stability](/start/stability/#choosing-what-your-site-follows)). To pin one release, use its tag (`hahwul/hwaro@v1.0.0`) or the full commit SHA of that tag (`hahwul/hwaro@<40-character SHA> # v1.0.0`). `@main` follows the development branch. The action runs the Docker image published for that release; a SHA that is not a release commit fails with an error, because only releases have an image.

### OG Image Caching

The action automatically caches OG images between deploys. Before each build, it restores previously generated images from the `gh-pages` branch and enables `--cache` mode. Only pages with changed content (title, description, URL) or updated OG config will have their images regenerated. This significantly speeds up builds for large sites.

### Configure GitHub Pages

1. Go to repository **Settings** → **Pages**
2. Under "Build and deployment", select **Deploy from a branch**
3. Choose `gh-pages` branch, `/ (root)` folder
4. Push to `main` branch to trigger deployment

### Set Base URL

Update `config.toml`:

```toml
# For user/org site (username.github.io)
base_url = "https://username.github.io"

# For project site (username.github.io/repo)
base_url = "https://username.github.io/repo"
```

## Method 2: Deploy via `hwaro deploy`

Add the target to `config.toml` in your local Git checkout. This example
builds from your source branch, such as `main`, and publishes to `gh-pages`
on `origin`. Create a dedicated publishing branch and select it in your
repository's **Settings → Pages** under **Deploy from a branch**, using
the **/ (root)** folder. [GitHub publishing source settings](https://docs.github.com/en/pages/getting-started-with-github-pages/configuring-a-publishing-source-for-your-github-pages-site)

```toml
[deployment]
target = "pages"

[[deployment.targets]]
name = "pages"
type = "github-pages"
remote = "origin"
branch = "gh-pages"
build = true
```

```bash
hwaro deploy
hwaro deploy --dry-run
```

The build uses `[build] output_dir` (default `public/`). To publish an
already-built site, set `build = false` or run `hwaro deploy --source dist`.
An explicit `--source` publishes that directory directly.

Hwaro uses your existing Git credentials and pushes a fast-forward
update. It adds an empty `.nojekyll` if needed, carries over `CNAME` and
other generated dotfiles, and deletes paths missing from the output.
If you use a custom domain, put it in `static/CNAME` so it is included
in every build. If the publishing tree already matches, Hwaro skips the
commit. If another push updates the branch during deployment, run
`hwaro deploy` again.

## Method 3: Manual Branch Deploy

```bash
hwaro build

# Create orphan branch
git checkout --orphan gh-pages

# Remove all files
git rm -rf .

# Copy built site
cp -r public/* .

# Commit and push
git add .
git commit -m "Deploy site"
git push origin gh-pages --force

# Return to main branch
git checkout main
```

## Custom Domain

### Configure DNS

Add a CNAME record pointing to `username.github.io`:

| Type | Name | Value |
|------|------|-------|
| CNAME | www | username.github.io |
| A | @ | 185.199.108.153 |
| A | @ | 185.199.109.153 |
| A | @ | 185.199.110.153 |
| A | @ | 185.199.111.153 |

### Add CNAME File

Create `static/CNAME`:

```
www.yourdomain.com
```

### Update Config

```toml
base_url = "https://www.yourdomain.com"
```

### Enable HTTPS

1. Go to repository **Settings** → **Pages**
2. Check **Enforce HTTPS**

## Troubleshooting

### 404 Errors

- Check `base_url` matches your GitHub Pages URL
- Ensure CNAME file is in `static/` directory
- Wait a few minutes for deployment to complete

### Assets Not Loading

- Verify `base_url` has no trailing slash
- Check asset paths use `{{ base_url }}` prefix

### Build Failures

- Review Actions logs for error messages
- Check that `build_dir` points to the correct directory

## Example Repository Structure

```
my-site/
├── .github/
│   └── workflows/
│       └── deploy.yml
├── content/
├── templates/
├── static/
│   └── CNAME
├── config.toml
└── README.md
```

## See Also

- [Deploy Configuration](/deploy/config/) — Target setup and matchers
- [CLI Reference](/start/cli/) — All deploy command options
- Other platforms: [GitLab CI](/deploy/gitlab-ci/) | [Netlify](/deploy/netlify/) | [Vercel](/deploy/vercel/) | [Codeberg Pages](/deploy/codeberg-pages/)
