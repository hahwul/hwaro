+++
title = "Start"
description = "Get up and running with Hwaro"
weight = 1
sort_by = "weight"
+++

[Install for your OS](/start/installation/) · [Build your first site](/start/first-site/)

## What is Hwaro?

Hwaro is a static site generator written in [Crystal](https://crystal-lang.org). It builds HTML from Markdown with TOML, YAML, or JSON front matter and Jinja2-compatible templates rendered by Crinja.

You can write your own templates and CSS or start from a scaffold. Hwaro supports parallel builds and incremental caching. The development server reloads the browser as you edit.

## Quick Start

```bash
# Install (see Installation for all methods)
brew tap hahwul/hwaro && brew install hwaro

# Create a new site
hwaro init my-site --scaffold blog
cd my-site

# Start dev server with live reload
hwaro serve
```

Open `http://localhost:3000` to preview your site.

## Why "Hwaro"?

Hwaro (화로) means “furnace” in Korean. It is also the name of the Furnace block in the Korean version of Minecraft.

![Hwaro in Minecraft](/images/hwaro-minecraft.webp)
