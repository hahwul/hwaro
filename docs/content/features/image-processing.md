+++
title = "Image Processing"
description = "Automatic image resizing, LQIP placeholders, and dominant color extraction during build"
weight = 30
toc = true
+++

Hwaro can automatically generate resized image variants during build. This is useful for responsive images, thumbnails, and performance optimization. No external tools are required, since image processing is built into the binary using [stb](https://github.com/nothings/stb) libraries.

## Supported Formats

| Format | Read | Write |
|--------|------|-------|
| JPEG (.jpg, .jpeg) | Yes | Yes |
| PNG (.png) | Yes | Yes |
| BMP (.bmp) | Yes | Yes |
| WebP (.webp) | No (copied as is) | Yes, as extra variants (`formats`) |

An animated PNG (an `acTL` chunk before the first `IDAT`) is copied as is, like a GIF or an animated WebP, and gets no variants: a resized copy would lose the animation. It keeps its `width` and `height` attributes. Formats are recognised by the file's content, not its extension, so a PNG saved as `photo.jpg` is measured as the PNG it is.

A file that cannot be decoded is still copied, but gets no variants. The same goes for a truncated or corrupt file whose header claims far more pixels than the file can hold (for example a few hundred bytes that say 26000x26000). Hwaro skips it with a warning instead of allocating gigabytes for it. An image with a side longer than 1,048,576 pixels is skipped the same way, because the resizer cannot scale it safely, and so is one of more than 200 megapixels (the largest phone cameras stay below that), which takes over a gigabyte of memory to decode. This check also covers OG `logo` and `background_image` files.

## Configuration

Enable image processing in `config.toml`:

```toml
[image_processing]
enabled = true
widths = [320, 640, 1024, 1280]
quality = 85
```

| Key | Type | Default | Description |
|-----|------|---------|-------------|
| enabled | bool | false | Enable image resizing |
| widths | array | [] | Target widths to generate (in pixels) |
| quality | int | 85 | JPEG output quality (1-100), also used for WebP |
| formats | array | [] | Extra output formats beside the source's own: `["webp"]`. Any other value is a config error |
| dimensions | bool | false | Add intrinsic `width`/`height` to content images (works without `enabled`) |

### LQIP (Low-Quality Image Placeholders)

Enable LQIP to generate tiny base64-encoded placeholder images and extract dominant colors at build time. This eliminates CLS (Cumulative Layout Shift) and provides instant visual feedback while full images load.

```toml
[image_processing.lqip]
enabled = true
width = 32
quality = 20
```

| Key | Type | Default | Description |
|-----|------|---------|-------------|
| enabled | bool | false | Enable LQIP generation |
| width | int | 32 | Placeholder image width in pixels (8-128) |
| quality | int | 20 | JPEG quality for placeholder (1-100, lower = smaller) |

A width of 32 and quality of 20 typically produces ~400-800 byte base64 strings per image, small enough to inline directly in HTML.

### WebP Output

Set `formats = ["webp"]` to also write every width variant as WebP. WebP files are typically much smaller than the JPEG or PNG they come from at the same visual quality:

```toml
[image_processing]
enabled = true
widths = [320, 640, 1024]
quality = 80
formats = ["webp"]
```

- Each variant gets a WebP copy next to it: `hero_640w.jpg` and `hero_640w.webp`.
- WebP variants are lossy at `quality` (`100` is treated as `99`, since lossless WebP of a photo is larger than the JPEG). Transparency is kept, stored losslessly.
- Content images that get a `srcset` are wrapped in `<picture>` with a WebP `<source>`. Browsers without WebP support keep using the `<img>`:

  ```html
  <picture>
    <source type="image/webp" srcset="/hero_320w.webp 320w, /hero_640w.webp 640w" sizes="100vw">
    <img srcset="/hero_320w.jpg 320w, /hero_640w.jpg 640w" sizes="100vw" src="/hero.jpg" alt="Hero">
  </picture>
  ```

  An `<img>` already inside a `<picture>` you wrote still gets its `srcset`, but no WebP `<source>` and no second `<picture>`. An `<img>` with its own `srcset` is left alone. An image whose widest variant has no WebP copy (a WebP image is at most 16383px wide or tall, so wider variants are never written as WebP) gets its `srcset` but no `<picture>`, because browsers would pick the WebP `<source>` and never load the wider sizes. AMP pages keep only the `<img>`.
- In templates, `resize_image(path=…, width=…, format="webp")` returns the WebP variant (see [Using in Templates](#using-in-templates)).
- The encoder is built into Hwaro (pure Crystal), so no external tool or library is involved.
- WebP files are not used as sources: a `.webp` in `static/` or a page bundle is copied as is.
- Two sources that differ only in extension in the same directory (`hero.jpg` and `hero.png`) would write the same WebP names. The one whose path sorts first gets them, and a warning names the other one, which gets no WebP variants.
- Encoding WebP takes longer than JPEG, so cold builds with many images take longer. Warm `--cache` builds and `hwaro serve` reuse a variant while its source file and the encode settings (`quality`, the LQIP keys) are unchanged; the record is kept in `.hwaro/image_variants.log`. A Hwaro release that changes the encoder's output re-encodes every variant once on the next build.

### Image Dimensions

Set `dimensions = true` to stamp every local image in rendered page content with its intrinsic size, so the browser reserves the right box before the file arrives (no layout shift):

```toml
[image_processing]
dimensions = true   # does not need enabled = true
```

```html
<!-- ![Logo](/hwaro.png) renders as -->
<img width="512" height="512" src="/hwaro.png" alt="Logo" />
```

- Sizes are read from file headers, not by decoding: JPEG, PNG, BMP, GIF, WebP and SVG. For SVG, Hwaro reads unitless or `px` values from `width` and `height`, and uses `viewBox` for missing dimensions. Decimal and scientific notation are supported. A header claiming more than 16,777,216 pixels in either direction is treated as corrupt and gets no attributes.
- Only images that resolve to a local file are touched: page bundle assets, `static/` files and `[content.files]` copies. External URLs and missing or unreadable files are left as they are.
- A tag that already sets `width` or `height` keeps those attributes. Hwaro reads the tag's `src` attribute, including unquoted values in authored HTML.
- When responsive `srcset` variants are added, the attributes are still the original image's size.
- Generated `srcset` URLs retain percent escapes in the `base_url` deployment path and percent-encode the variant filename separately.

## How It Works

1. During build, Hwaro scans images in three locations:
   - **Page bundle assets** (images colocated with `index.md`)
   - **Content files** (images published via `[content.files]` config)
   - **Static files** (images in the `static/` directory)
2. For each image, resized variants are generated for every configured width
3. Aspect ratio is always preserved
4. If the target width is larger than the source, the original is copied as-is (no upscaling)
5. Each source image is decoded only once, then resized to all widths (efficient)
6. JPEG photos carrying an EXIF orientation (phone and camera shots) are rotated upright first, so variants, LQIP placeholders and `fill`/`crop` results match what browsers show for the original; `dimensions = true` stamps the displayed size

## Output Naming

Resized images follow the naming convention `{name}_{width}w.{ext}`. For example, with `static/hwaro.png`:

```
static/hwaro.png
  -> public/hwaro_320w.png
  -> public/hwaro_640w.png
  -> public/hwaro_1024w.png
  -> public/hwaro_1280w.png
```

A file you publish yourself under one of these names (for example an authored `static/hwaro_320w.png`) is never overwritten: that width is skipped and left out of the `srcset`.

With `formats = ["webp"]`, every variant also gets a `{name}_{width}w.webp` copy (`public/hwaro_320w.webp`, …). The same rule applies to an authored file with one of those names.

## Using in Templates

Use the `resize_image()` function to get the URL of a resized variant:

```jinja
{% set img = resize_image(path="/hwaro.png", width=640) %}
<img src="{{ img.url }}" width="{{ img.width }}">
```

For responsive images with `srcset`:

```jinja
{% set sm = resize_image(path="/hwaro.png", width=320) %}
{% set md = resize_image(path="/hwaro.png", width=640) %}
{% set lg = resize_image(path="/hwaro.png", width=1024) %}
<img
  src="{{ md.url }}"
  srcset="{{ sm.url }} 320w, {{ md.url }} 640w, {{ lg.url }} 1024w"
  sizes="(max-width: 640px) 320px, (max-width: 1024px) 640px, 1024px"
  alt="Hwaro logo"
>
```

The function selects the closest available width. If you request `width=500` and the configured widths are `[320, 640, 1024]`, it returns the 640px variant (smallest width >= requested). If no variant is large enough, it falls back to the largest available.

### Using LQIP Placeholders

When LQIP is enabled, `resize_image()` returns two additional properties: `lqip` (a base64 data URI) and `dominant_color` (a hex color string). Use them for blur-up effects or solid color placeholders:

**Blur-up effect:**

```jinja
{% set img = resize_image(path="/images/hero.jpg", width=1024) %}
<img
  src="{{ img.url }}"
  style="background-image: url({{ img.lqip }}); background-size: cover;"
  loading="lazy"
  alt="Hero image"
>
```

**Dominant color placeholder:**

```jinja
{% set img = resize_image(path="/images/hero.jpg", width=1024) %}
<img
  src="{{ img.url }}"
  style="background-color: {{ img.dominant_color }}"
  loading="lazy"
  alt="Hero image"
>
```

**Combined approach (color first, then blur, then full image):**

```jinja
{% set img = resize_image(path="/images/hero.jpg", width=1024) %}
<div style="background-color: {{ img.dominant_color }}">
  <img
    src="{{ img.url }}"
    style="background-image: url({{ img.lqip }}); background-size: cover;"
    loading="lazy"
    alt="Hero image"
  >
</div>
```

When LQIP is disabled, `lqip` and `dominant_color` return empty strings, so templates work without changes.

### WebP in Templates

With `formats = ["webp"]`, pass `format="webp"` to get the WebP copy of a variant. If no WebP variant exists, you get the source-format one:

```jinja
{% set webp = resize_image(path="/images/hero.jpg", width=1024, format="webp") %}
{% set jpg = resize_image(path="/images/hero.jpg", width=1024) %}
<picture>
  <source type="image/webp" srcset="{{ webp.url }}">
  <img src="{{ jpg.url }}" width="{{ jpg.width }}" alt="Hero">
</picture>
```

For images with transparency (PNG logos, icons), `dominant_color` is weighted by opacity, so transparent pixels do not darken it, and the `lqip` JPEG (which has no alpha channel) shows transparent areas as white.

### Crop and Fill

`resize_image()` takes an `op` and an `anchor` for thumbnails and fixed-size cards:

```jinja
{# Cover a 400x300 box and crop the overflow from the centre #}
{% set card = resize_image(path="/images/hero.jpg", width=400, height=300, op="fill") %}
<img src="{{ card.url }}" width="{{ card.width }}" height="{{ card.height }}">

{# Cut an unscaled 200x200 region from the top-left corner #}
{% set corner = resize_image(path="/images/hero.jpg", width=200, height=200, op="crop", anchor="top_left") %}
```

| op | Behaviour |
|----|-----------|
| `fit` | Default. Picks the closest pre-generated width variant (see above). Never upscales. |
| `fill` | Scales the image to cover `width`x`height`, then crops it to exactly that size around `anchor`. |
| `crop` | No scaling. Cuts a `width`x`height` region at `anchor` (clamped to the image size). |

`anchor` is one of `center` (default), `top`, `bottom`, `left`, `right`, `top_left`, `top_right`, `bottom_left`, `bottom_right`.

- `fill` and `crop` need both `width` and `height`. A missing size, or an unknown `op` or `anchor`, is a template error.
- These variants are written the first time a page renders and reused on warm builds while the source and `quality` are unchanged (the record is kept in `.hwaro/`). They do not need `enabled = true` or any `widths`. With `--skip-image-processing` the original URL is returned.
- The file name carries the size, op and anchor, e.g. `hero_400x300_fill_center.jpg`, next to the original.
- `width`/`height` in the result are the written file's size. `lqip` and `dominant_color` are empty for these variants.
- Only JPEG, PNG and BMP sources can be cropped. Other formats return the original URL.
- Add `format="webp"` to write the variant as WebP instead (`hero_400x300_fill_center.webp`). This works without `formats` in the config.

## Live Demo

### Resize Demo

This docs site has image processing enabled with `widths = [128, 256, 512, 640]` and LQIP enabled. The images below are automatically generated resized variants of `static/hwaro.png`:

**Original** (`hwaro.png`):

<img src="/hwaro.png" alt="Hwaro logo - original" style="max-width:256px">

**128px** (`hwaro_128w.png`):

<img src="/hwaro_128w.png" alt="Hwaro logo - 128px wide">

**256px** (`hwaro_256w.png`):

<img src="/hwaro_256w.png" alt="Hwaro logo - 256px wide">

**512px** (`hwaro_512w.png`):

<img src="/hwaro_512w.png" alt="Hwaro logo - 512px wide">

These files are generated at build time, so no runtime resizing or external services are needed. In your templates, use `resize_image()` to reference them:

```jinja
{% set img = resize_image(path="/hwaro.png", width=256) %}
<img src="{{ img.url }}">
{# renders as: <img src="https://example.com/hwaro_256w.png"> (img.url is absolute, under base_url) #}
```

### LQIP Demo

The `resize_image()` function also provides LQIP data. Here is the live output for `hwaro.png`:

{{ lqip_demo(src="/hwaro.png") }}

## Performance

- **Single decode**: Each source image is decoded once and resized to all target widths in memory
- **Parallel processing**: Multiple images are processed concurrently using a worker pool
- **No upscaling**: Images smaller than the target width are simply copied
- **Efficient LQIP**: LQIP thumbnails are generated from the smallest resize variant (not the full-resolution original), and dominant color is computed from the thumbnail

## Quick Example

Suppose your site has `static/hwaro.png` (the Hwaro logo) and you want to display it as a responsive image:

**config.toml:**

```toml
[image_processing]
enabled = true
widths = [128, 256, 512]
quality = 90

[image_processing.lqip]
enabled = true
width = 32
quality = 20
```

**Template:**

```jinja
{% set logo_sm = resize_image(path="/hwaro.png", width=128) %}
{% set logo_md = resize_image(path="/hwaro.png", width=256) %}
{% set logo_lg = resize_image(path="/hwaro.png", width=512) %}
<img
  src="{{ logo_md.url }}"
  srcset="{{ logo_sm.url }} 128w, {{ logo_md.url }} 256w, {{ logo_lg.url }} 512w"
  sizes="(max-width: 480px) 128px, (max-width: 768px) 256px, 512px"
  style="background-color: {{ logo_md.dominant_color }}"
  loading="lazy"
  alt="Hwaro"
>
```

**Build output:**

```
public/
  hwaro.png           (original, copied by static files)
  hwaro_128w.png      (128px wide)
  hwaro_256w.png      (256px wide)
  hwaro_512w.png      (512px wide)
```

## Blog Post Images

For blog posts with a hero image in front matter:

```toml
[image_processing]
enabled = true
widths = [320, 640, 1024]
quality = 85

[image_processing.lqip]
enabled = true

[content.files]
allow_extensions = ["jpg", "jpeg", "png"]
```

```jinja
{% if page.image %}
  {% set hero = resize_image(path=page.image, width=1024) %}
  {% set thumb = resize_image(path=page.image, width=320) %}
  <picture>
    <source media="(min-width: 768px)" srcset="{{ hero.url | e }}">
    <img
      src="{{ thumb.url | e }}"
      style="background-color: {{ thumb.dominant_color }}"
      loading="lazy"
      alt="{{ page.title | e }}"
    >
  </picture>
{% endif %}
```

## See Also

- [Content Files](/features/content-files/) — Publishing non-Markdown files from content/
- [Auto OG Images](/features/og-images/) — Auto-generated Open Graph preview images
- [Functions](/templates/functions/) — Template function reference
