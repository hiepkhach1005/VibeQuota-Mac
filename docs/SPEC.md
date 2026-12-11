# VibeQuota for macOS: spec

One menu bar app (Swift 5, AppKit): a fork of Stats (system monitors) with VibeQuota as its **Quota** module.

| Part | File |
|---|---|
| Quota module: reader, popup, settings | `App/Quota/Quota.swift`, `popup.swift`, `settings.swift`, `config.plist` |
| Menu bar widget | `Kit/Widgets/Quota.swift` (`widget_t.quota`) |
| Data, refresh, resets, account switch (`QuotaCore`) | `App/Quota/quota_core.swift` |
| Sign-in, endpoints, details text | `App/Quota/vibequota.swift` |
| Details drawing (`DetailsColumn`) | `App/Quota/details_column.swift` |
| Local log stats / price tables | `App/Quota/usage_stats.swift` / `usage_stats_prices.swift` |
| JSON, dates, colours, resources | `App/Quota/platform_mac.swift` |
| Other modules / shared UI | `Modules/` / `Kit/` |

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

## Quota module

- **Widget**: two rows `[icon] 5H nn% W nn%`, order `MAC_ORDER` (Claude, Codex); `--%` when unknown; `API key` across
  the row; Used % or Remaining %. Colour set, font, sizes, weights, icons, labels and which limits to show are widget
  settings. Default colours go by what is **left** (`rem_color`: ≥ 30 label colour, 10–30 orange, < 10 red), in the
  details too.
- **Details** (`popup_segments`, `codex_extra_segments`): a click opens them in the module popup, one tool under the
  other, with compact lines and a Refresh button. Opening reads the local logs; the % keep their own schedule.
  `DetailsColumn` places each piece at its character column, numbers right-aligned; notes and Top tools wrap to the table
  width. Segment tags (`title head dim err cost warn pct_ok pct_mid pct_hi use: yes: no: switch:`) are styled by
  `tag_attrs`.
- **Settings** are in the app's Settings window.
- Local logs and extra Codex accounts are read only while the details are open (`details_open`); otherwise a refresh
  fetches only the %.

## App

- Bundle id `com.vibequota.app`. On first start it copies the settings saved under the old id `eu.exelban.Stats`.
- Self-update is off (`checkForNewVersion`): the app must never be replaced by an upstream Stats release.
- The version is `MARKETING_VERSION` in `VibeQuota.xcodeproj`.
