+++
title = "Codeberg Pages"
description = "Deploy your Hwaro site to Codeberg Pages"
weight = 7
toc = true
+++

Codeberg Pages publishes sites from repositories named `pages` at
`https://USERNAME.codeberg.page/` and other repository sites at
`https://USERNAME.codeberg.page/REPO/`. Set `base_url` in `config.toml` to
your site's public URL.

## Automatic deployment with Forgejo Actions

Enable Actions under repository **Settings → Actions**, then generate the
workflow.

```bash
hwaro tool platform codeberg-pages
```

Commit and push `.forgejo/workflows/deploy.yml` to the default branch.
The workflow builds your site and publishes it through the official
`git-pages` action using the token provided by Forgejo. A hosted runner
or a runner connected to the repository is required.
[Codeberg's Forgejo Actions guide](https://docs.codeberg.org/codeberg-pages/forgejo-actions/)

## Deploy locally with `hwaro deploy`

1. Create a `pages` publishing branch in the public repository.
2. In **Settings → Webhooks → Add webhook**, choose **git-pages**. Verify
   the site URL and set the branch filter to `pages`.
3. Add the target to `config.toml` in your local Git checkout.

```toml
[deployment]
target = "pages"

[[deployment.targets]]
name = "pages"
type = "codeberg-pages"
remote = "origin"
branch = "pages"
build = true
```

```bash
hwaro deploy --check
hwaro deploy
```

The default remote and branch are `origin` and `pages`. User and
organization sites also use the `pages` branch. Run `--check` to verify
read access to the branch before deploying. To upload an existing build,
run `hwaro deploy --source dist`.
[Codeberg's webhook setup](https://docs.codeberg.org/codeberg-pages/)

## Custom domains

Follow the official guide to configure DNS and repository authorization.
For webhook deployment, change the site URL. For Forgejo Actions, set
`site` to the custom URL and add `server: codeberg.page` to the deploy step.
Set Hwaro's `base_url` to the same URL.
[Codeberg's custom domain guide](https://docs.codeberg.org/codeberg-pages/using-custom-domain/)

See the [migration guide](https://docs.codeberg.org/codeberg-pages/migrating-from-pages-v2/)
for existing Pages v2 sites.
