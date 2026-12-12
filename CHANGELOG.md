# Changelog

## 0.1.2 - 2026-12-12

- Redesigned menu bar popover with progress bars, clean flat layout, and a compact `Settings` menu.

## 0.1.1 - 2026-12-12

- Developer ID signed and Apple notarized (stapled `.app` bundle).
- Fixed Homebrew Caskroom symlink detection in `AppUpdater`.

## 0.1.0 - 2026-12-11

- Native macOS menu bar display (`G: N%`) backed by `agy -p /usage --output-format json`.
- Supports switching menu bar display between Gemini 5-hour, Gemini Weekly, and highest Gemini limit, plus full per-group dropdown breakdown (`Gemini Models` and `Claude and GPT models`).
- Threshold alerts (yellow at 80%, red at 95%, optional sound), configurable polling interval, and Launch at Login (`SMAppService`).
- Pauses polling on sleep, Dark Wake, screen lock, and offline state with `CI=true` and reachability preflight so wake never triggers interactive OAuth prompts.
- Built-in SHA-256-verified GitHub Releases updater (notify + 1-click update, optional auto-install) and Homebrew Cask packaging.
