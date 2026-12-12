+++
title = "Start"
description = "Create a blog with Hwaro and preview it locally."
weight = 1
sort_by = "weight"
toc = true
+++

<nav class="guide-links" id="quick-start">
  <a href="/start/installation/">Install for your OS</a>
  <a href="/start/first-site/">Build your first site</a>
</nav>

## Install Hwaro

If you use Homebrew, run this command in your terminal.

```bash
brew install hahwul/hwaro/hwaro
```

## Create a blog

Create a blog from the built-in scaffold and switch to its directory.

```bash
hwaro init my-site --scaffold blog
cd my-site
```

## Start the development server

```bash
hwaro serve
```

Open [http://localhost:3000](http://localhost:3000) in your browser to preview your blog.

## What is Hwaro?

Hwaro is a static site generator written in [Crystal](https://crystal-lang.org). It builds HTML from Markdown with TOML, YAML, or JSON front matter and Jinja2-compatible templates rendered by Crinja.

You can write your own templates and CSS or start from a scaffold. Hwaro supports parallel builds and incremental caching. The development server reloads the browser as you edit.

## Why "Hwaro"?

Hwaro (화로) means “furnace” in Korean. It is also the name of the Furnace block in the Korean version of Minecraft.

![Hwaro in Minecraft](/images/hwaro-minecraft.webp)
