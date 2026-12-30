<p align="center">
  <img src="Assets/icon.svg" width="88" height="88" alt="">
</p>
<h1 align="center">Touken</h1>
<p align="center">
  <strong>Track AI coding usage and remaining quota from your Mac menu bar.</strong><br>
  Apple silicon · macOS 26 or later · English and Simplified Chinese
</p>
<p align="center">
  <a href="https://github.com/ruanbyte/Touken/releases"><strong>Releases</strong></a> ·
  <a href="#quick-start">Quick start</a> ·
  <a href="#supported-tools">Tools</a> ·
  <a href="README.zh-CN.md">简体中文</a>
</p>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="Screenshots/overview-dark-en.png">
  <img src="Screenshots/overview-en.png" width="100%" alt="Touken overview showing hourly token usage, the busiest sessions, project totals and model shares">
</picture>
<p align="center"><sub>Captured in the Mac app with sample projects, sessions and quota readings.</sub></p>

## Quick start

1. Download the DMG from [Releases](https://github.com/ruanbyte/Touken/releases) and open it. You can also unzip the file ending in `-macOS-arm64.zip`. Drag **Touken** to **Applications** and open it from there.
2. Choose the tools you use and select **Local Usage Only**. You can start without signing in. Run a task in one of those tools, then open Touken from the menu bar.
3. Want reset times too? Open **Settings → Tools & Accounts** and connect a supported provider. You can keep tracking local usage without enabling online checks.

Touken checks for updates daily by default. When a new version is available, click the arrow next to the appearance switch to review and install it. You can also choose **Touken → Check for Updates**. Manage checks and opt in to automatic installation under **Settings → Software Update**.

## Floating Quota Bar

<a href="Screenshots/floating-en.png"><img align="right" width="36%" src="Screenshots/floating-en.png" alt="Floating Quota Bar showing Codex and Grok Build, with both Codex reset times"></a>

Keep your editor full screen and your limits in sight. Each tool shows its lowest remaining quota. Hover over an icon to see when each limit resets.

Click the overlapping windows in the menu bar panel, or press <kbd>⇧</kbd> <kbd>⌘</kbd> <kbd>E</kbd> with Touken in front. Drag the bar to any screen edge. It stays visible when you close the main window, as long as you have a current reading.

<br clear="right">

## Model Detection

Which model does a reply resemble? Download the fingerprint library in **Model Detection**. Send three prompts to the same model, starting a new chat for each one. Copy each full reply. With Smart Clipboard on, Touken puts the next prompt on your clipboard when it recognizes a reply. You can also paste replies manually.

Touken compares the replies on your Mac. **The ranking shows similarity to known samples. It can’t verify which model the service used.**

<a href="Screenshots/detection-en.png"><img width="100%" src="Screenshots/detection-en.png" alt="Model Detection showing a sample ranking after three replies"></a>

## From a spike to a session

In the overview at the top, usage peaks at 2 PM. Open **Sessions** and expand **Check imported rows**. The hourly bars show that this session alone used about 172K tokens that hour. Select the bar to inspect individual records.

<p align="center">
  <a href="Screenshots/menu-en.png"><img src="Screenshots/menu-en.png" width="26%" alt="Menu bar panel with pinned tools, remaining quotas and recent sessions"></a>
  <a href="Screenshots/sessions-en.png"><img src="Screenshots/sessions-en.png" width="71%" alt="Expanded Codex session showing input, output, excluded cache reads and four hourly totals"></a>
</p>

- **Follow a task across agents.** Touken groups Codex subagents with their parent when the logs confirm the relationship. Expand a session to see each agent’s contribution. Unmatched threads stay separate.
- **Compare projects and models.** Switch between token counts and estimated API costs. Excluding cache reads changes the token chart. Cost estimates still use the original breakdown and the applicable rates. Your provider’s invoice is the source of truth for charges.

## Supported tools

Local tracking reads compatible records on this Mac. Quota availability depends on the tool version, account and plan. Touken never estimates a subscription balance from local token counts.

| Tool | Local usage | Quota or balance |
| --- | --- | --- |
| Codex | Sessions and archives | Connect the Codex CLI |
| Claude Code | Session logs | Optional status line integration |
| Grok Build | Editor records and project index | Signed-in Grok CLI, including 2.x |
| GitHub Copilot CLI | Session database, excluding editor completions | Experimental, when the CLI reports limits |
| Antigravity | Compatible session data or status logs | Experimental, requires a supported `agy` account |
| OpenCode | Database and message files | Connect OpenCode Go separately |
| Kilo Code | Database and supported editor tasks | Read-only credit balance |
| Cline | Editor tasks and compatible CLI sessions | Check with your provider |
| Gemini CLI | Compatible historical sessions | Check in the CLI where available |

Grok Build estimates use the model selected in the editor. The service may route a request to a different model. Expired readings disappear from the floating bar until a fresh reading arrives.

## Privacy and controls

Local usage tracking works without a Touken account. On first setup you can turn off session analysis before connecting. When enabled, session analysis shows available titles by default. Titles stay in memory and are excluded from history, backups and exports. Hide project names to hide titles as well.

Online quota checks, device pairing and team sync each need permission. Before sharing your screen, remember that the floating bar stays above other windows. See [data handling](PRIVACY.md) and [private reporting](SECURITY.md). Keep account details, raw logs and backups out of public issues.

<details>
<summary><strong>Build and test from source</strong></summary>

Use an Apple silicon Mac with macOS 26 or later, Xcode 26 or a compatible toolchain, Python 3 and zstd. The build looks in `/opt/homebrew/opt/zstd` by default. Set `ZSTD_PREFIX` if yours is elsewhere.

From the root of the source archive, verify the unmodified files and build the validation app.

```sh
shasum -a 256 -c SOURCE.sha256
./build.sh .build
open ".build/Touken Validation.app"
```

The validation app uses separate preferences and usage history. Pairing, team receipts and Claude Code configuration are shared within the same macOS user account.

Run `./build.sh .build-tests test` in a logged-in graphical session with Git and an officially signed Node.js 24.2 or later. Tests use sample data and local loopback services. See [build and update notes](RELEASE.md).

</details>

## Special thanks to CodeBurn

Thank you to **AgentSeal** and everyone who contributes to [CodeBurn](https://github.com/getagentseal/codeburn). Touken builds on your work reading local session logs, accounting for cached tokens, and estimating costs across models.

Every coding tool records usage a little differently. By sharing how you handle those differences, you’ve made it easier for the whole community to check the numbers, spot mistakes, and build tools of our own.

## License

Touken’s own code and documentation use the [MIT license](LICENSE). See the [brand terms](BRAND.md), [third-party notices](NOTICE.md) and [icon credits](marks/NOTICE.md).
