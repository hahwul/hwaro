+++
title = "Docker"
description = "Deploy your Hwaro site using Docker"
weight = 8
+++

Deploy your Hwaro site using Docker.

## Official Image

The official Docker image is available at `ghcr.io/hahwul/hwaro`.

```bash
docker pull ghcr.io/hahwul/hwaro:latest
```

## Multi-stage Build

You can use a multi-stage build to compile your site and serve it with a lightweight web server like Nginx.

Create a `Dockerfile` in your project root:

```dockerfile
# Stage 1: Build the site
FROM ghcr.io/hahwul/hwaro:latest AS builder

WORKDIR /site
COPY . .

# Build the site
RUN hwaro build

# Stage 2: Serve with Nginx
FROM nginx:alpine

# Copy built assets from builder stage
COPY --from=builder /site/public /usr/share/nginx/html

# Expose port 80
EXPOSE 80

CMD ["nginx", "-g", "daemon off;"]
```

### Build and Run

```bash
# Build the image
docker build -t my-hwaro-site .

# Run the container
docker run -d -p 8080:80 my-hwaro-site
```

Visit `http://localhost:8080` to see your site.

## CLI Usage

You can run Hwaro commands directly using the Docker image without installing Crystal or Hwaro locally.

```bash
# Build the site
docker run --rm -v $(pwd):/site -w /site ghcr.io/hahwul/hwaro build

# Interactive shell
docker run --rm -it -v $(pwd):/site -w /site --entrypoint /bin/sh ghcr.io/hahwul/hwaro
```

## CJK fonts for OG images

The image keeps CJK fonts out of its layers. To include Korean, Japanese or Chinese text in [Open Graph previews](/features/og-images/), mount **one font file** read-only at `/usr/local/share/fonts/hwaro/cjk`. Hwaro reads the font directly, so you don't need to install it inside the container.

Enable PNG generation in `config.toml` and leave `font_path` unset.

```toml
[og.auto_image]
enabled = true
format = "png"
```

From the site root, set `CJK_FONT` to the absolute path of a font on the host. This example uses Noto Sans CJK from the Debian or Ubuntu `fonts-noto-cjk` package.

```bash
CJK_FONT=/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc
docker run --rm -v "$PWD:/site" -w /site \
  --mount "type=bind,src=$CJK_FONT,dst=/usr/local/share/fonts/hwaro/cjk,readonly" \
  ghcr.io/hahwul/hwaro:main build --cache
```

Keep the mount on each build. Adding, replacing or removing the font refreshes the affected PNGs even with `--cache`. Check the title and description in `public/og-images/`. If you set `font_path`, that font takes precedence and must cover the characters you need.

For the [GitHub Pages action](/deploy/github-pages/#action-inputs), install `fonts-noto-cjk` on the Linux runner and set `mount_cjk_font: true` under `with` in the `hahwul/hwaro@main` step.

## See Also

- [Deploy Configuration](/deploy/config/) — Target setup and matchers
- [CLI Reference](/start/cli/) — All build/deploy options
- Other platforms: [GitHub Pages](/deploy/github-pages/) | [Netlify](/deploy/netlify/) | [Vercel](/deploy/vercel/)
