# VibeQuota

One app, two codebases: `windows/` (Python) and `mac/` (Swift). Read `docs/SPEC.md` first.

## Keep both sides in sync (required)

- Any change to shared behaviour (endpoints, parsing, stats, prices, widget text, hover text, spending limits,
  accounts, settings keys, cache files, menu, updater, version) must be made in **both** codebases in the same change.
  Do not finish a task with only one side changed; if the other side truly cannot change, say why.
- Function names match across languages (snake_case in Swift too) and sit in the same order:
  `windows/vibequota.py` ↔ `mac/Sources/vibequota.swift` + `mac/Sources/vibequota_app.swift`,
  `windows/usage_stats.py` ↔ `mac/Sources/usage_stats.swift`. Find the twin by name and port the change.
- Prices: edit only `PRICES` / `LONG_PRICES` in `windows/usage_stats.py`, then run `python3 scripts/gen_prices.py`.
- `VERSION` must be equal in `windows/vibequota.py` and `mac/Sources/vibequota.swift`.
- The details layout (`popup_segments`, `codex_extra_segments`) must stay identical on both; on the Mac only fonts /
  colours (`tag_attrs`), click-to-open and the missing spending limits differ.
- Platform-only code (taskbar, tray, registry / menu bar, Keychain, SMAppService) stays on its side; list new
  differences in the "differs on purpose" table of `docs/SPEC.md`.
- If you change shared behaviour, update `docs/SPEC.md` and `README.md` too.

## mac-stats

`mac-stats/` is a fork of Stats (MIT) that compiles `mac/Sources/*.swift` (all but `main.swift`) and
`mac/Resources/*.png` by reference from `Stats.xcodeproj`. Do not copy those files into it. A new Swift file in
`mac/Sources` must also be added to the Stats target there.
- `mac/Sources/quota_core.swift` (`QuotaCore`): data, refresh, cache, details view, resets, account switch. Used by
  the standalone `App` (`vibequota_app.swift`) and by the Stats module `mac-stats/Stats/Quota` (Quota.swift,
  popup.swift, settings.swift, config.plist); the widget is `mac-stats/Kit/Widgets/Quota.swift` (`widget_t.quota`).
- Keep work off the main thread: fetches and the sign-in check (Keychain) run on a background queue.
- Build: `xcodebuild -project mac-stats/Stats.xcodeproj -scheme Stats -configuration Release`.

## Build / check

- Mac: `mac/build.sh` (builds, installs to ~/Applications, opens). Release: `mac/build.sh --release`.
- Windows: `windows\build.ps1` (on Windows). On a Mac you can still check the stats logic:
  `cd windows && python3 -c "import usage_stats as u; print(u.stats('claude')['today'])"` and compare with the Mac hover.
