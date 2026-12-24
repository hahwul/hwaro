+++
title = "Tools & Completion"
description = "Utility tools for content management and shell completion"
weight = 8
toc = true
sort_by = "weight"
+++

Hwaro includes utility tools for content management and shell completion scripts for a better CLI experience.

## Tool Commands

The `hwaro tool` command provides utility subcommands for working with content files.

| Subcommand | Description |
|------------|-------------|
| [convert](/start/tools/convert/) | Convert frontmatter between TOML, YAML, and JSON formats |
| [list](/start/tools/list/) | List content files by status |
| [check-links](/start/tools/check-links/) | Check links in content files or built HTML |
| [stats](/start/tools/stats/) | Show content statistics |
| [validate](/start/tools/validate/) | Validate content frontmatter and markup |
| [unused-assets](/start/tools/unused-assets/) | Find unreferenced static files |
| [urls](/start/tools/urls/) | Preview the URLs a build would publish |
| [explain-template](/start/tools/explain-template/) | Show which template a page uses and why |
| [graph](/start/tools/graph/) | List body links and pages with no incoming links |
| [platform](/start/tools/platform/) | Generate hosting platform config files |
| [import](/start/tools/import/) | Import content from various platforms |
| [export](/start/tools/export/) | Export content to other platforms |
| [agents-md](/start/tools/agents-md/) | Generate or update AGENTS.md file |

Configuration, template, and structure checks run through the top-level [`hwaro doctor`](/start/tools/doctor/) command.

Options that take a value consume the next argument even if it looks like a flag. For example, `hwaro tool list all -c -q -j` lists the directory named `-q` in JSON format.

---

## Shell Completion

Hwaro can generate completion scripts for your shell, providing tab completion for commands, subcommands, and flags.

### Supported Shells

| Shell | Command |
|-------|---------|
| Bash | `hwaro completion bash` |
| Zsh | `hwaro completion zsh` |
| Fish | `hwaro completion fish` |

### Installation

#### Bash

Add to your `~/.bashrc`:

```bash
eval "$(hwaro completion bash)"
```

This works with Bash's built-in completion; the optional `bash-completion` package is not required.
At a subcommand prompt, type `-` to complete command flags (for example, `hwaro tool --<TAB>`).

Or save to a file:

```bash
hwaro completion bash > /etc/bash_completion.d/hwaro
```

#### Zsh

Add this to your `~/.zshrc` after initializing completion with `compinit`:

```zsh
eval "$(hwaro completion zsh)"
```

Alternatively, save the script as `_hwaro`:

```zsh
mkdir -p ~/.zsh/completions
hwaro completion zsh > ~/.zsh/completions/_hwaro
```

Add the directory to `fpath` before initializing completion in `~/.zshrc`:

```zsh
fpath=(~/.zsh/completions $fpath)
autoload -Uz compinit && compinit
```

#### Fish

Add to your `~/.config/fish/config.fish`:

```fish
hwaro completion fish | source
```

Or save to the completions directory:

```bash
hwaro completion fish > ~/.config/fish/completions/hwaro.fish
```

### What Gets Completed

The completion scripts provide tab completion for:

- **Commands**: `hwaro <TAB>` → `init`, `build`, `serve`, `new`, `deploy`, `tool`, `doctor`, `completion`, `version`, `help`
- **Subcommands**: `hwaro tool <TAB>` → `convert`, `list`, `stats`, `validate`, `export`, etc.
- **Flags**: `hwaro build <TAB>` → `--output`, `--drafts`, `--minify`, etc.
- **Positional arguments**: `hwaro completion <TAB>` → `bash`, `zsh`, `fish`
- **Positional choices**: `hwaro tool convert <TAB>` → `to-yaml`, `to-toml`, `to-json`

### Automatic Updates

Completion scripts are generated dynamically from command metadata. When you update Hwaro to a new version with new commands or flags, regenerating the completion script will automatically include them.

```bash
# Regenerate after updating hwaro
eval "$(hwaro completion bash)"
```

## See Also

- [CLI](/start/cli/) — Full CLI command reference
- [Configuration](/start/config/) — Site configuration
- [Build Hooks](/features/build-hooks/) — Custom build commands
