# VibeQuota for macOS

Swift menu bar app showing Codex and Claude Code usage limits. Read `docs/SPEC.md` first. The Windows app is a separate
project ([VibeQuota](https://github.com/hiepkhach1005/VibeQuota)); the two are developed and released independently.

## Layout

A fork of [Stats](https://github.com/exelban/stats) (MIT) with VibeQuota as its **Quota** module. Bundle id `com.vibequota.app`.

- `App/`: the app target. `App/Quota` is the Quota module: module glue in `Quota.swift`, `popup.swift`, `settings.swift`;
  `quota_core.swift` (`QuotaCore`: data, refresh, cache, details view, resets, account switch); logic in
  `vibequota.swift`; local log stats in `usage_stats.swift`; OS plumbing in `platform_mac.swift`.
- `Kit/`: shared UI and plumbing. The Quota widget is `Kit/Widgets/Quota.swift` (`widget_t.quota`).
- `Modules/`: CPU, GPU, RAM, Disk, Sensors, Net, Battery, Bluetooth, Clock, Remote. `SMC/`: sensors tool and fan helper.
- `Widgets/`: the WidgetKit extension. `LaunchAtLogin/`: login helper for macOS 12. `Tests/`.

## Rules

- A new Swift file must also be added to its target in `VibeQuota.xcodeproj`.
- Prices: edit `App/Quota/usage_stats_prices.swift`.
- Keep both copyright lines in `LICENSE` and the Stats authors' file headers (MIT requires the notice).
- Keep work off the main thread: fetches and the sign-in check (Keychain) run on a background queue.
- If you change behaviour, update `docs/SPEC.md` and `README.md` too. Keep `AGENTS.md` identical to this file.

## Build / check

- `xcodebuild -project VibeQuota.xcodeproj -scheme VibeQuota -configuration Release build`.
  Without the team's certificate, add `CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= PROVISIONING_PROFILE_SPECIFIER=` (ad-hoc signing).
- SMC tests: `python3 Kit/scripts/run-smc-tests.py`.
