+++
title = "Environment Variables"
description = "Reference environment variables in configuration files and templates"
weight = 21
toc = true
+++

Hwaro supports environment variable substitution in both `config.toml` and templates, enabling dynamic configuration for CI/CD pipelines, secret management, and per-developer settings.

## Config Substitution

Environment variables in `config.toml` are resolved before TOML parsing.

A value placed inside a double-quoted string is inserted as exactly the characters the variable holds: quotes, backslashes and newlines are escaped for you, so `SITE_TITLE='Say "hi"'` or a Windows path loads verbatim. A placeholder outside any string (`paginate = ${PER_PAGE}`) is inserted as TOML, so numbers and booleans work, and a `${VAR:-default}` default is used exactly as written in the file. Placeholders inside `#` comments are left alone.

### Syntax

| Pattern | Description |
|---------|-------------|
| `${VAR}` | Replace with the value of `VAR` |
| `$VAR` | Same (bare form) |
| `${VAR:-default}` | Use `default` if `VAR` is unset or empty |

### Examples

```toml
# Dynamic base URL for CI/CD
base_url = "${SITE_URL:-http://localhost:3000}"

# Bare form
title = "$SITE_TITLE"

# Default values
description = "${SITE_DESC:-My awesome site}"

[og]
fb_app_id = "${FB_APP_ID:-}"
```

Missing variables without a default value are left unchanged and produce a build-time warning:

```
[WARN] Environment variable 'SITE_URL' is not set (referenced in config.toml)
```

Inside a string, a value is only ever text. Outside one (`per_page = ${PER_PAGE}`) it is read as TOML, line breaks included, so use that form only for variables whose content you control, not for a branch name or a commit title.

### Hooks and Deploy Commands

[Build hooks](/features/build-hooks/) (`hooks.pre`, `hooks.post`) and the `command` of a [deployment target](/deploy/config/) are shell commands, so Hwaro leaves their variables to the shell. The command runs with your environment, and a value such as `$(…)` or `a; b` stays data instead of becoming part of the command. The log shows the variable's name, not its value.

```toml
[build]
hooks.pre = ["curl -fsS -H \"Authorization: Bearer $API_TOKEN\" https://api.example.com/team -o data/team.json"]
```

- The usual shell rules apply: a variable inside single quotes is not expanded. Hwaro warns when a set variable stands there.
- A `${VAR:-default}` whose variable is unset or empty is replaced by the default as you wrote it, quotes and all.
- Quote a variable whose value may contain spaces: `"$DIR"`.
- A variable that is not set, and that the command does not set itself, still produces the warning above.
- On Windows, `cmd.exe` does not read `$VAR`, so Hwaro writes the value into the command. A value holding `&`, `|`, `<`, `>`, `^`, `"`, `%`, `!` or a line break is not written in, with a warning: read that variable from a script.

## Template Function

Use the `env()` function to read environment variables inside templates.

```jinja
{{ env("ANALYTICS_ID") | e }}
{{ env("API_KEY", default="none") | e }}
```

| Parameter | Type | Description |
|-----------|------|-------------|
| name | String | Variable name |
| default | String? | Fallback if unset or empty, matching `${VAR:-default}` (optional) |

If the variable is not set and no default is provided, an empty string is returned and a warning is logged (once per variable per build).

### Examples

**Conditional analytics snippet:**

```jinja
{% if env("GA_ID") %}
<script async src="https://www.googletagmanager.com/gtag/js?id={{ env("GA_ID") | e }}"></script>
<script>
  window.dataLayer = window.dataLayer || [];
  function gtag(){dataLayer.push(arguments);}
  gtag('js', new Date());
  gtag('config', {{ env("GA_ID") | tojson }});
</script>
{% endif %}
```

**API endpoint with fallback:**

```jinja
<script>
  const API_URL = {{ env("API_URL", default="https://api.example.com") | tojson }};
</script>
```

Inside a `<script>`, print the value with `| tojson`: it writes a quoted JavaScript string that is safe in a script. A bare `{{ env(...) }}` between quotes would be HTML-escaped there under autoescape, so a `&` in the URL would reach the script as `&amp;`.

## Use Cases

### CI/CD Pipelines

Set the base URL per deployment environment:

```bash
SITE_URL=https://staging.example.com hwaro build
SITE_URL=https://example.com hwaro build
```

### Secret Management

Keep API keys and tracking IDs out of version control:

```toml
# config.toml
[og]
fb_app_id = "${FB_APP_ID}"
```

```bash
export FB_APP_ID="123456789"
hwaro build
```

### Per-Developer Settings

Each developer can override values locally via their shell environment without modifying `config.toml`:

```bash
export SITE_URL="http://localhost:3000"
hwaro serve
```

## See Also

- [Configuration](/start/config/) — Full config reference
- [Functions](/templates/functions/) — All template functions
