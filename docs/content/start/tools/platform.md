+++
title = "platform"
description = "Generate platform config and CI/CD workflow files"
weight = 5
+++

Generate platform configuration and CI/CD workflow files for popular providers. Reads your `config.toml` and content aliases to produce ready-to-use deploy configs.

```bash
# Hosting platforms
hwaro tool platform netlify
hwaro tool platform vercel
hwaro tool platform cloudflare

# CI/CD workflows
hwaro tool platform github-pages
hwaro tool platform gitlab-ci
hwaro tool platform codeberg-pages

# Output to custom path
hwaro tool platform netlify -o deploy/netlify.toml

# Print to stdout instead of writing file
hwaro tool platform vercel --stdout
```

> **Note:** `hwaro tool ci` has been removed. `hwaro tool platform github-pages` writes the same `.github/workflows/deploy.yml`.

## Supported Platforms

| Platform | Output File | Description |
|----------|-------------|-------------|
| netlify | `netlify.toml` | Build settings, redirects, headers |
| vercel | `vercel.json` | Build command, routing, cache headers |
| cloudflare | `wrangler.toml` | Cloudflare Pages config (`pages_build_output_dir`) |
| github-pages | `.github/workflows/deploy.yml` | GitHub Actions build + deploy workflow |
| gitlab-ci | `.gitlab-ci.yml` | GitLab CI/CD pipeline |
| codeberg-pages | `.forgejo/workflows/deploy.yml` | Codeberg Pages (Forgejo Actions) deploy workflow |

## Options

| Flag | Description |
|------|-------------|
| -o, --output PATH | Output file path (default: auto-detected) |
| --stdout | Print to stdout instead of writing file |
| -f, --force | Overwrite existing file without warning |
| -h, --help | Show help |

If the output file already exists, use `--force` to overwrite. A destination
inside the project that is a symlink (or sits under a symlinked directory)
resolving outside the project is refused, `--force` or not; pass `-o` with the
real path to write there deliberately.

## Generated Config

Each config includes:

- **Build command**: `hwaro build`
- **Output directory**: your `[build] output_dir` (`public/` by default).
  A customized value is carried into every generated config, so the host
  publishes the directory `hwaro build` actually writes. For `gitlab-ci` a
  non-default directory also adds `publish:` to the `pages` job. The
  `github-pages` workflow is the exception: the `hahwul/hwaro` action builds
  with `-o` into its own `output_dir` input (`public` by default) and deploys
  that, so set the input instead (see
  [Action Inputs](/deploy/github-pages/#action-inputs)).

`netlify` and `vercel` also include:

- **Redirects** — 301 redirects for [aliases](/writing/pages/) the build publishes, such as `aliases: ["/old-url/"]`. If an alias would overwrite an existing page, that page keeps its URL.
  `cloudflare` lists the same redirects as comments to copy into
  `static/_redirects`
- **Cache headers**: a year-long `immutable` rule for the `[assets]` output directory, emitted only when every file there is content-hashed: the asset pipeline is enabled with `fingerprint = true` and at least one `[[assets.bundles]]`, and no `static/<output_dir>/` directory is copied into the same URLs unhashed

### Netlify Output

```toml
[build]
  command = "hwaro build"
  publish = "public"

[build.environment]
  # Add environment variables here
  # HWARO_VERSION = "1.1.0"

[[redirects]]
  from = "/old-url/"
  to = "/posts/new-post/"
  status = 301
  force = true

[[headers]]
  for = "/assets/*"
  [headers.values]
    Cache-Control = "public, max-age=31536000, immutable"
```

### Vercel Output

```json
{
  "buildCommand": "hwaro build",
  "outputDirectory": "public",
  "redirects": [
    {
      "source": "/old-url/",
      "destination": "/posts/new-post/",
      "statusCode": 301
    }
  ],
  "headers": [
    {
      "source": "/assets/(.*)",
      "headers": [
        {
          "key": "Cache-Control",
          "value": "public, max-age=31536000, immutable"
        }
      ]
    }
  ]
}
```

## See Also

- [GitHub Pages](/deploy/github-pages/) | [GitLab CI](/deploy/gitlab-ci/) | [Netlify](/deploy/netlify/) | [Vercel](/deploy/vercel/) | [Cloudflare Pages](/deploy/cloudflare-pages/) | [Codeberg Pages](/deploy/codeberg-pages/) — Platform deploy guides
- [CLI Reference](/start/cli/#tool) — All tool commands
