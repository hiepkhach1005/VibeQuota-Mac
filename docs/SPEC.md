# VibeQuota shared spec

VibeQuota has two codebases that must behave the same:

| | Windows | macOS |
|---|---|---|
| Folder | `windows/` | `mac/` |
| Language | Python 3.11 (tkinter, pystray) | Swift 5 (AppKit), macOS 13+ |
| App logic | `windows/vibequota.py` | `mac/Sources/vibequota.swift` |
| UI (`class App`) | `windows/vibequota.py` (bottom half) | `mac/Sources/vibequota_app.swift` |
| Local log stats | `windows/usage_stats.py` | `mac/Sources/usage_stats.swift` |
| Price table | `PRICES` / `LONG_PRICES` in `usage_stats.py` | `mac/Sources/usage_stats_prices.swift` (generated) |
| OS plumbing | inline (winreg, ctypes) | `mac/Sources/platform_mac.swift` |
| Build | `windows/build.ps1` → `VibeQuota.exe` | `mac/build.sh --release` → `VibeQuota-mac.zip` |

**Rule: when shared logic changes on one side, make the same change on the other in the same commit.**
Function names are the same on both sides (snake_case in Swift too) and appear in the same order, so a
change to `fetch_claude` in Python means a change to `fetch_claude` in Swift.

## What is shared (must match)

1. **Version**: `VERSION` in `vibequota.py` and `vibequota.swift`, equal to the release tag (`v1.0.10`).
   One GitHub release carries both assets: `VibeQuota.exe` and `VibeQuota-mac.zip`.
2. **Sign-in detection** (`auth_kind`): `plan`, `apikey` or none. A tool with none is not shown.
   - Codex: `$CODEX_HOME/auth.json` (or `auth.json.vibequota-locked` while blocked); `OPENAI_API_KEY` / `CODEX_API_KEY`.
   - Claude: `$CLAUDE_CONFIG_DIR/.credentials.json`; **Mac also reads the Keychain item `Claude Code-credentials`**
     (read-only, via `/usr/bin/security`); `ANTHROPIC_API_KEY` / `ANTHROPIC_AUTH_TOKEN`, `primaryApiKey`, `apiKeyHelper`.
3. **Endpoints and headers**: `fetch_codex`, `fetch_codex_extra`, `codex_analytics`, `fetch_claude`,
   `use_limit_reset`. Same URLs, same headers, same parsing, same labels (`5H`, `Week`, `<model> · Week` …).
4. **Throttling** (`safe`): Claude every 180–210 s; 429 backoff 180/360/720/900 s or Retry-After;
   error texts (`not signed in`, `token expired: use the CLI once`, `rate limited, retry after HH:MM`, `offline (…)`).
5. **Local stats** (`usage_stats.stats`): periods `today, 7d, 30d, month, year, all`; record parsing,
   dedup, long-context pricing, `E` events (messages, lines). Result keys are identical.
6. **Prices**: edit only the Python table, then run `python3 scripts/gen_prices.py`.
7. **Widget**: two rows `[icon] 5H nn% W nn%`, colour green < 70 ≤ orange < 90 ≤ red; `--%` when unknown;
   `API key`, `$used / $limit` or `BLOCKED` across the row; Used % or Remaining %.
8. **Hover / details layout** (`popup_segments`, `codex_extra_segments`): same lines, same column widths, same tags
   (`title head dim err cost warn pct_ok pct_mid pct_hi use: yes: no: switch:`) on both. **Do not change the layout on one side only.**
   Only fonts / colours differ (`tag_attrs` on Mac). The Mac skips the spending-limit lines (no spending limits).
9. **Spending limits** (Windows only) (`enforce_limit`, `DEFAULT_LIMIT`, `LIMIT_*`): $3/day on by default with an API key, off
   with a subscription; warnings at 80/85/90/95/100 % once per period (`limit_alerts.json`);
   Codex: move `auth.json` aside; Claude: `UserPromptSubmit` hook in `settings.json` + `claude_blocked` flag file.
10. **Several Codex accounts** (`extra_codex_files`, `switch_codex_account`): any sign-in `*.json` in `~/.codex`.
11. **Files** in the data folder (same JSON shape on both systems): `settings.json`, `last_quota.json`,
    `limit_alerts.json`, `claude_blocked`.
12. **Menu**: Windows: Refresh · Settings… · Codex spending limit… · Claude Code spending limit… · VibeQuota vX · Check for updates · Exit. Mac (right-click / Control-click): Refresh · Settings… · VibeQuota vX · Check for Updates · Quit, without the spending limits.
13. **Updater**: check 30 s after start then every 6 h against `releases/latest`; auto when "Auto update" is on.

## What differs on purpose (platform only)

| | Windows | macOS |
|---|---|---|
| Where the widget lives | child window inside the taskbar + tray icon | `NSStatusItem` in the menu bar |
| Widget layout | two rows `[icon] 5H nn% W nn%`, tool order `SOURCE_KEYS` (Codex, Claude) | two rows, order `MAC_ORDER` (Claude, Codex); font: system 10 pt (standalone) / 11 pt like Stats' two-row widgets (Quota module) |
| Stats-based build | — | `mac-stats/` compiles `mac/Sources` into a fork of Stats; VibeQuota is its **Quota** module (`mac-stats/Stats/Quota`): two-row widget (Claude, Codex), details in a Stats popup with compact lines, settings in Stats' Settings window. `QuotaCore` (`quota_core.swift`) holds the data / refresh / reset / switch logic for both Mac apps. `EMBEDDED_IN_STATS = true` turns off VibeQuota's start-at-login and self-update there. Local logs and extra Codex accounts are read only while the details are open (`details_open`); otherwise a refresh fetches only the % |
| Local stats reuse | every refresh recomputes | `usage_stats.stats` returns the last result while no log file changed, for at most 5 min and within the same day; price lookups memoised per model (same numbers, far less CPU each minute) |
| Data folder | `%APPDATA%\VibeQuota` | `~/Library/Application Support/VibeQuota` |
| Start with system | HKCU `Run` key ("Start with Windows") | `SMAppService` ("Start at login") |
| Self-update | rename running exe, swap in new exe | unzip `VibeQuota-mac.zip`, swap the `.app` bundle |
| Close Codex on block | `taskkill /F /IM codex.exe` | `pkill -x codex` |
| Hook shell | Git Bash | sh |
| Details | hover popup; click = refresh | **click** opens the details in a popover; it closes on a click on the widget, anywhere else (any app, desktop) or Esc (`watch_clicks`); a click does **not** refresh (menu Refresh or the timer). **Same layout as Windows** (`popup_segments`, `codex_extra_segments`): `DetailsColumn` places each piece at the same character column, numbers right-aligned; text lines (notes, Top tools) wrap to the table width |
| Widget colours | tags and % coloured by % used (green < 70 ≤ orange < 90 ≤ red) | tags in the label colour; each % by what is **left** (`rem_color`, macOS style: ≥ 30 label colour, 10–30 orange, < 10 red); same in the details. Quota module: colour set, font, sizes, weights, icons, labels and which limits to show are widget settings (`Kit/Widgets/Quota.swift`) |
| Spending limits (bell, dialogs, blocking Codex / Claude) | yes | **none** on the Mac |
| Fonts / colours | Tahoma 10 (widget), Consolas (hover), hex colours; Font / Size / Bold / Italic in Settings | macOS default font SF Pro everywhere (digits monospaced), transparent popover (liquid glass), system colours (light / dark); **no font settings** |
| Theme | registry `SystemUsesLightTheme` | system appearance (automatic) |
| Single instance | named mutex | running app with the same bundle id |
| Claude sign-in | file only | Keychain first, then file |

## Releasing

1. Raise `VERSION` in **both** `windows/vibequota.py` and `mac/Sources/vibequota.swift`.
2. Windows: `windows\build.ps1` → `windows\dist\VibeQuota.exe`.
3. Mac: `mac/build.sh --release` → `mac/build/VibeQuota-mac.zip`.
4. Create release `vX.Y.Z` with both assets, named exactly `VibeQuota.exe` and `VibeQuota-mac.zip`.
