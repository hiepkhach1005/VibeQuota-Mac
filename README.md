# VibeQuota for macOS

A small widget in the **macOS menu bar** that shows how much of your **Codex** and **Claude Code** subscription limits
you have used. On Windows? See [VibeQuota](https://github.com/hiepkhach1005/VibeQuota).

```
[Claude icon] 5H 94%   W 43%
[Codex icon]  5H 100%  W 43%
```

- **5H**: the 5-hour window. **W**: the weekly limit. Shown as % used or % remaining.
  A number turns orange when less than 30% is left and red below 10%.
- **Click**: the details for both tools. Click again, elsewhere, or press Esc to close.
  - account, plan, every limit with its reset time;
  - limit resets with their expiry, each with a **[Use]** button;
  - **This machine (local logs)**: messages, lines of code, sessions, requests, tool calls, tokens and estimated cost
    for Today / 7 days / 30 days / Year / All time;
  - **Account (server)** (Codex only): the whole account on every machine, as in the Codex app's *Settings →
    Analytics*. The server updates it with a delay;
  - top models and top tools of the last 7 days.
- **Right-click** (or Control-click): Refresh, Settings…, Check for Updates, Quit.
- A row is only shown when that tool is signed in or has an API key. With an API key there are no 5H / W limits: the
  row reads **API key** and the details show only the stats from local logs.

## Two versions

| | Standalone (`mac/`) | With system stats (`mac-stats/`) |
|---|---|---|
| What it is | Only the VibeQuota widget | A copy of [Stats](https://github.com/exelban/stats) (MIT): CPU, RAM, disk, sensors, network…, with VibeQuota as the **Quota** module |
| Get it | Build it (below) | Build it (below) |
| Self-update | Yes | No |

Both are named `VibeQuota.app` and use the same `settings.json`. Run one at a time.

In the Stats version, the Disk module can also show the temperature of external HDDs / SSDs (Text widget value
`$temperature.drives`; turn on *Show removable disks* and *ATA SMART*).

## Build from source

Requires macOS 13+ and Xcode.

```bash
mac/build.sh             # standalone: build, install to ~/Applications, open
mac/build.sh --release   # standalone: universal app -> mac/build/VibeQuota-mac.zip
```

For the Stats version, open `mac-stats/Stats.xcodeproj`, scheme **Stats**, configuration **Release** (Debug is several
times slower). Keep `mac/` and `mac-stats/` side by side: the Stats project uses the files in `mac/`.
Without a signing certificate, build it ad-hoc signed from the command line:

```bash
xcodebuild -project mac-stats/Stats.xcodeproj -scheme Stats -configuration Release \
  CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= PROVISIONING_PROFILE_SPECIFIER= build
```

The app is not notarized. If macOS refuses to open a downloaded copy, allow it in *System Settings → Privacy & Security*.

## Limit resets

When an account has limit resets (Codex reset credits, Claude's monthly full reset), each one has a **[Use]** button.
Clicking it asks *Use this reset now?*; **[Yes]** spends it and refreshes the limits. A used reset cannot be given back.

## Several Codex accounts

Any other `*.json` file in `~/.codex` whose content is a Codex sign-in is listed with its own limits and a **[Switch]**
button. Switching makes it `auth.json` and saves the previous sign-in next to it. Close Codex first: a running Codex can
write its old token back.

`CODEX_HOME` and `CLAUDE_CONFIG_DIR` are respected when they are set.

## Where the data comes from

| Data | Codex | Claude Code |
|---|---|---|
| % used, resets | `chatgpt.com/backend-api/wham/usage` and `wham/rate-limit-reset-credits` (newest local log if they fail) | `api.anthropic.com/api/oauth/usage` |
| Using a reset | `wham/rate-limit-reset-credits/consume` | `api.anthropic.com/api/organizations/{org}/reset_rate_limits` |
| *Account (server)* | `wham/analytics/*` | none |
| *This machine* | `~/.codex/sessions` | `~/.claude/projects` |

These endpoints are **undocumented** and can change without notice. Cost is an estimate from public per-token prices.

VibeQuota reads the sign-in that Codex (`~/.codex/auth.json`) and Claude Code (the Keychain, or
`~/.claude/.credentials.json`) already store. It never refreshes those tokens: if one expires, use the CLI once. It
writes Codex's sign-in files only when you switch accounts. Usage data is requested only from those two providers;
the update check contacts GitHub.

Settings and the last numbers are kept in `~/Library/Application Support/VibeQuota`.

## Releasing a new version

1. Raise `VERSION` in `mac/Sources/vibequota.swift`.
2. Run `mac/build.sh --release`, then commit and push.
3. Create a GitHub release with the matching tag (`vX.Y.Z`) and attach `mac/build/VibeQuota-mac.zip`.

## License

[MIT](LICENSE). `mac-stats/` is based on Stats, also MIT: see [mac-stats/LICENSE](mac-stats/LICENSE).
