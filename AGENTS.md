# VibeQuota for macOS

Swift menu bar app showing Codex and Claude Code usage limits. Read `docs/SPEC.md` first. The Windows app is a separate
project ([VibeQuota](https://github.com/hiepkhach1005/VibeQuota)); the two are developed and released independently.

## Layout

- `mac/`: the standalone app. Logic in `mac/Sources/vibequota.swift`, UI in `vibequota_app.swift`, local log stats in
  `usage_stats.swift`, OS plumbing in `platform_mac.swift`.
- `mac/Sources/quota_core.swift` (`QuotaCore`): data, refresh, cache, details view, resets, account switch. Used by
  the standalone `App` and by the Stats module.
- `mac-stats/`: a fork of Stats (MIT) with VibeQuota as its **Quota** module: `mac-stats/Stats/Quota` (Quota.swift,
  popup.swift, settings.swift, config.plist) and the widget `mac-stats/Kit/Widgets/Quota.swift` (`widget_t.quota`).

## Rules

- `mac-stats` compiles `mac/Sources/*.swift` (all but `main.swift`) and `mac/Resources/*.png` by reference
  (`../mac/…` in `Stats.xcodeproj`). Do not copy those files into it, and keep both folders side by side. A new Swift
  file in `mac/Sources` must also be added to the Stats target there.
- A change in `mac/Sources` affects both apps: build both.
- Prices: edit `mac/Sources/usage_stats_prices.swift`.
- `VERSION` in `mac/Sources/vibequota.swift` must equal the release tag.
- Keep work off the main thread: fetches and the sign-in check (Keychain) run on a background queue.
- If you change behaviour, update `docs/SPEC.md` and `README.md` too. Keep `AGENTS.md` identical to this file.

## Build / check

- Standalone: `mac/build.sh` (builds, installs to ~/Applications, opens). Release: `mac/build.sh --release`.
- Stats build: `xcodebuild -project mac-stats/Stats.xcodeproj -scheme Stats -configuration Release`.
  Without the team's certificate, add `CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= PROVISIONING_PROFILE_SPECIFIER=` (ad-hoc signing).
