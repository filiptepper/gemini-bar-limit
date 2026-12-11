# Releasing

## Tag-triggered release (recommended)

1. Bump `VERSION` and update `CHANGELOG.md`.
2. Commit changes and push to `main`.
3. Tag and push:
   ```sh
   git tag vX.Y.Z && git push --tags
   ```

## GitHub UI release (`workflow_dispatch`)

Run **Actions → Release → Run workflow** with `version` set to `X.Y.Z`. The workflow bumps `VERSION`, creates tag `vX.Y.Z`, builds, tests, packages `GeminiBarLimit-X.Y.Z-macOS.zip` + `.sha256` + `GeminiBarLimit-macOS.zip`, and publishes the GitHub Release.

## Homebrew Tap auto-bump

If `HOMEBREW_TAP_TOKEN` (a fine-grained PAT with `Contents: Read and write` on `filiptepper/homebrew-tap`) is set in repository secrets, the `update-homebrew-tap` job automatically updates `Casks/gemini-bar-limit.rb` on every release.

The app is ad-hoc signed and **not notarized**; never describe it otherwise.
