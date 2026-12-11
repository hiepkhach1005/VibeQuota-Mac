# VibeQuota for macOS: spec

Two apps share the code in `mac/Sources` (Swift 5, AppKit, macOS 13+): the standalone menu bar app (`mac/`) and the
**Quota** module of the Stats fork (`mac-stats/`).

| Part | File |
|---|---|
| App logic | `mac/Sources/vibequota.swift` |
| Data, refresh, resets, account switch (both apps) | `mac/Sources/quota_core.swift` |
| Standalone UI (`class App`) | `mac/Sources/vibequota_app.swift` |
| Local log stats | `mac/Sources/usage_stats.swift` |
| Price tables | `mac/Sources/usage_stats_prices.swift` |
| OS plumbing | `mac/Sources/platform_mac.swift` |
| Stats module / widget | `mac-stats/Stats/Quota` / `mac-stats/Kit/Widgets/Quota.swift` |

## Data

1. **Sign-in detection** (`auth_kind`): `plan`, `apikey` or none. A tool with none is not shown.
   - Codex: `$CODEX_HOME/auth.json`; `OPENAI_API_KEY` / `CODEX_API_KEY`.
   - Claude: the Keychain item `Claude Code-credentials` (read-only, via `/usr/bin/security`), then
     `$CLAUDE_CONFIG_DIR/.credentials.json`; `ANTHROPIC_API_KEY` / `ANTHROPIC_AUTH_TOKEN`, `primaryApiKey`, `apiKeyHelper`.
2. **Endpoints**: `fetch_codex`, `fetch_codex_extra`, `codex_analytics`, `fetch_claude`, `use_limit_reset`.
   Labels: `5H`, `Week`, `<model> · Week` …
3. **Throttling** (`safe`): Claude every 180–210 s; 429 backoff 180/360/720/900 s or Retry-After;
   error texts (`not signed in`, `token expired: use the CLI once`, `rate limited, retry after HH:MM`, `offline (…)`).
4. **Local stats** (`usage_stats.stats`): periods `today, 7d, 30d, month, year, all`; record parsing, dedup,
   long-context pricing, `E` events (messages, lines). Returns the last result while no log file changed, for at most
   5 min and within the same day; price lookups are memoised per model.
5. **Several Codex accounts** (`extra_codex_files`, `switch_codex_account`): any sign-in `*.json` in `~/.codex`.
6. **Files** in `~/Library/Application Support/VibeQuota`: `settings.json`, `last_quota.json`.
7. There are no spending limits.

## Standalone app

- **Widget**: an `NSStatusItem` with two rows `[icon] 5H nn% W nn%`, order `MAC_ORDER` (Claude, Codex), system font
  10 pt; `--%` when unknown; `API key` across the row; Used % or Remaining %. Tags in the label colour; each % by what
  is **left** (`rem_color`: ≥ 30 label colour, 10–30 orange, < 10 red), in the details too.
- **Details** (`popup_segments`, `codex_extra_segments`): a click opens them in a popover; it closes on a click on the
  widget, anywhere else or Esc (`watch_clicks`). A click does not refresh. `DetailsColumn` places each piece at its
  character column, numbers right-aligned; notes and Top tools wrap to the table width. Segment tags
  (`title head dim err cost warn pct_ok pct_mid pct_hi use: yes: no: switch:`) are styled by `tag_attrs`.
- **Look**: SF Pro (monospaced digits), transparent popover, system colours (light / dark); no font settings.
- **Menu** (right-click / Control-click): Refresh · Settings… · VibeQuota vX · Check for Updates · Quit.
- **Start at login**: `SMAppService`. **Single instance**: a running app with the same bundle id.
- **Updater**: checks 30 s after start, then every 6 h, against `releases/latest` of `hiepkhach1005/VibeQuota-Mac`;
  unzips `VibeQuota-mac.zip` and swaps the `.app` bundle; automatic when "Auto update" is on.

## Stats build

- Quota is a Stats module: a two-row widget (Claude, Codex; 11 pt like Stats' own two-row widgets), details in a Stats
  popup with compact lines, settings in Stats' Settings window. Colour set, font, sizes, weights, icons, labels and
  which limits to show are widget settings.
- `EMBEDDED_IN_STATS = true` turns off VibeQuota's start-at-login and self-update.
- Local logs and extra Codex accounts are read only while the details are open (`details_open`); otherwise a refresh
  fetches only the %.

## Releasing

1. Raise `VERSION` in `mac/Sources/vibequota.swift`.
2. `mac/build.sh --release` → `mac/build/VibeQuota-mac.zip`.
3. Create release `vX.Y.Z` with that file, named exactly `VibeQuota-mac.zip`.
