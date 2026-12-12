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

## Apple Developer ID Signing & Notarization

Add these repository secrets in **Settings → Secrets and variables → Actions** to enable Developer ID signing + Apple notarization + stapling on every release:

1. `DEVELOPER_ID_P12_BASE64`: `base64 -i DeveloperID.p12 | pbcopy`
2. `DEVELOPER_ID_P12_PASSWORD`: export password for `DeveloperID.p12`
3. Notarization credentials (choose **one** option):
   - **App Store Connect API Key (recommended):** `APPLE_API_KEY_ID`, `APPLE_API_ISSUER_ID`, `APPLE_API_KEY_P8_BASE64`
   - **Apple ID:** `APPLE_ID`, `APPLE_APP_PASSWORD` (app-specific password), `APPLE_TEAM_ID`

If these secrets are not configured, releases fall back to ad-hoc signing.

## Homebrew Tap auto-bump

If `HOMEBREW_TAP_TOKEN` (a fine-grained PAT with `Contents: Read and write` on `filiptepper/homebrew-tap`) is set in repository secrets, the `update-homebrew-tap` job automatically updates `Casks/gemini-bar-limit.rb` on every release.
