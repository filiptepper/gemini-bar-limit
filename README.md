# GeminiBarLimit

A local macOS menu bar app for your Gemini & Antigravity usage limits, modeled on [tfiechowski/claude-bar-limit](https://github.com/tfiechowski/claude-bar-limit).

## Features

- **One glance in the menu bar (`G: 23%`)** — track Gemini 5-hour, Gemini Weekly, or the highest Gemini limit.
- **Per-group breakdown** — shows all model groups reported by `agy /usage` (e.g., `Gemini Models` covering Gemini 4 Neon/Carbon/Hydrogen/Orchestrator, plus `Claude and GPT models`).
- **Reset countdown + local time** — see both relative countdown and exact reset timestamp.
- **Threshold alerts** — optional yellow (`80%`) / red (`95%`) menu bar tint and sound alerts.
- **Sleep & wake safe** — pauses on sleep, Dark Wake, screen lock, and offline networks, and runs `agy` with `CI=true` so wake never opens browser sign-in prompts.
- **Automated updates** — checks GitHub Releases daily (`↑` indicator + 1-click **Update & Relaunch** with SHA-256 verification), or update via Homebrew.

## Install

Requires macOS 13+ and [Antigravity CLI (`agy`)](https://antigravity.google/download) installed and signed in.

### Option 1: Homebrew

```sh
brew install --cask filiptepper/tap/gemini-bar-limit
```

### Option 2: Direct download

Download [**GeminiBarLimit-macOS.zip**](https://github.com/filiptepper/gemini-bar-limit/releases/latest/download/GeminiBarLimit-macOS.zip), unzip, and move `GeminiBarLimit.app` to **Applications**.

> First launch: the app is ad-hoc signed and not notarized. If macOS blocks it, open **System Settings → Privacy & Security** and click **Open Anyway**.

## Build & Test from Source

```sh
./scripts/test.sh
./scripts/build.sh
open dist/GeminiBarLimit.app
```

If `agy` is installed in a non-standard location:

```sh
defaults write dev.local.geminibarlimit customCLIPath /path/to/agy
```

## License

[MIT](LICENSE). Unofficial open-source utility; not affiliated with or endorsed by Google.
