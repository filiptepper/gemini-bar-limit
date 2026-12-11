# How GeminiBarLimit uses Antigravity CLI

## Verified (`agy`, macOS, Apple Silicon)

- `agy -p /usage --output-format json --print-timeout 15s` runs locally against your existing Antigravity CLI session with `CI=true` (so headless polls never open interactive browser sign-in windows) and returns structured JSON on `stdout`.
- Polling pauses automatically on macOS sleep, screen sleep (Dark Wake), screen lock, and offline transitions, with a 15-second wake grace period so Wi-Fi and DNS can settle.
- Before spawning `agy`, GeminiBarLimit performs a lightweight `HEAD https://oauth2.googleapis.com` reachability check (3-second timeout, no credentials or user data sent) so `agy` is never invoked while DNS or routing is down.
- It executes the built-in `/usage` slash command without starting a model turn (`num_turns: 0`, `usage.total_tokens: 0`, `conversation_id: ""`), so checking usage spends zero quota.
- Legacy `google/gemini-cli` personal OAuth (`oauth-personal`) was retired server-side (`UNSUPPORTED_CLIENT`, directing users to Antigravity), so GeminiBarLimit uses `agy` directly.

## What the app does not do

- It does not read `~/.gemini/oauth_creds.json`, `~/.gemini/gemini-credentials.json`, keychains, or browser cookies.
- It does not call Google / Antigravity quota or model APIs directly; it only launches the user's own `agy` binary without a shell (plus the credential-free `HEAD` reachability preflight).
- It does not send prompts to a model.

## Known limitations

- This is an unofficial tool subject to the user's own agreement with Google.
- If `agy` is configured to use a personal API key (BYOK) rather than an Antigravity plan, no subscription quota groups are reported and the menu says so.
