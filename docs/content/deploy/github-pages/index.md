+++
title = "GitHub Pages"
description = "Deploy your Hwaro site to GitHub Pages"
weight = 2
toc = true
+++

Deploy your Hwaro site to GitHub Pages for free hosting.

## Prerequisites

- GitHub repository
- Hwaro site ready to build

## Method 1: GitHub Actions (Recommended)

The workflow builds and publishes pushes to the default branch. Pull
requests run a build check.

1. In **Settings → Pages → Build and deployment**, select **GitHub Actions**.
2. Generate the workflow from the site directory.

   ```bash
   hwaro tool platform github-pages
   ```

3. Commit and push `.github/workflows/deploy.yml` to your default branch.
   The **Actions** tab shows the deployment status and the published URL.

The workflow builds into `[build] output_dir` and uploads the same
directory as a Pages artifact. When upgrading from the former generator,
compare and replace the old workflow, then switch the Pages source to
**GitHub Actions**.
[GitHub's official workflow guide](https://docs.github.com/en/pages/getting-started-with-github-pages/using-custom-workflows-with-github-pages)

### Action Inputs

| Input | Description | Default |
|-------|-------------|---------|
| `build_dir` | Directory containing the Hwaro site | `.` (repository root) |
| `build_only` | Only build without deploying | `false` |
| `pages_branch` | Branch to push the built site to | `gh-pages` |
| `output_dir` | Output directory the action builds into and deploys | `public` |
| `build_flags` | Extra flags passed to `hwaro build` | — |
| `mount_cjk_font` | Mount the Linux runner’s Noto Sans CJK Regular font read-only for [PNG previews](/deploy/docker/#cjk-fonts-for-og-images). Install `fonts-noto-cjk` on the runner first. | `false` |
| `repository` | Repository to deploy to | current repository |
| `github_hostname` | GitHub hostname (for GitHub Enterprise) | `github.com` |
| `token` | GitHub token for deployment | workflow token when deploying; none for `build_only` runs |

For a site in a subdirectory such as `docs/`, set `build_dir: docs` on
the build step and `path: docs/public` on the upload step. Adjust the
upload path if you set a different output directory.

### Build Hooks and the Token

The deploy token is kept out of the environment of the build, so a build
hook does not see it. The build and the deploy still share one container: a
hook that sets out to interfere with the later `git push` can. When you do
not control every hook or the packages it runs, build with
`build_only: true` and deploy in a separate job, as the generated workflow
above does.

### Pinning a Version

`@v1` follows the 1.x releases: a site gets fixes and new features, and never an unreleased build or the next major version (see [Stability](/start/stability/#choosing-what-your-site-follows)). To pin one release, use its tag (`hahwul/hwaro@v1.0.0`) or the full commit SHA of that tag (`hahwul/hwaro@<40-character SHA> # v1.0.0`). `@main` follows the development branch. The action runs the Docker image published for that release; a SHA that is not a release commit fails with an error, because only releases have an image.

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
hwaro deploy --check
hwaro deploy --dry-run
hwaro deploy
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

### Set the custom domain

Enter the domain under **Settings → Pages → Custom domain**. For branch
publishing, also put the domain on one line in `static/CNAME` to include
it in every build.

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
- Check that **Settings → Pages** lists the publishing source used by your deployment method
- Open the latest Pages deployment in **Actions** to check its status and URL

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
