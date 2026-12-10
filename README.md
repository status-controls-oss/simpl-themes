# simpl-themes

A small Windows tool to manage color themes for **Crestron SIMPL Windows** and **SIMPL+** — the two editors that ship without any built-in way to save, share, or preview color schemes.

Ships with popular palettes (Solarized, Gruvbox, Dracula, Nord, Monokai, One Dark) plus the stock Crestron defaults. Lets you build your own themes around a shared 16-swatch palette, save and share them as plain JSON, and snapshot whatever you've got configured today.

Repo: <https://github.com/status-controls-oss/simpl-themes>

![SIMPL Themes showing the Dracula theme: the theme list, its palette, and previews of SIMPL Windows signals and SIMPL+ code](docs/screenshot-dracula.png)

<details>
<summary>Solarized Light</summary>

![SIMPL Themes showing the Solarized Light theme](docs/screenshot-solarized-light.png)

</details>

## Install

1. Download the latest release zip from <https://github.com/status-controls-oss/simpl-themes/releases>, or `git clone https://github.com/status-controls-oss/simpl-themes.git`.
2. Extract anywhere you like (a folder under your repos works fine).
3. Double-click `simpl-themes.cmd`, or right-click → **Run as administrator** if you want to apply themes right away.

No build step, no PowerShell modules to install, no admin needed to *preview* themes — only to apply them (since SIMPL Windows writes to `Program Files` and SIMPL+ writes to `HKLM`).

## Running

- **Preview-only mode** (non-admin): open `simpl-themes.cmd` normally. The orange banner at the top will offer a one-click elevate when you're ready to apply something.
- **Editing mode** (admin): right-click `simpl-themes.cmd` → Run as administrator. Lets you click **Apply to SIMPL** without an extra UAC prompt per theme.

The launcher starts the GUI without a console window; only the app window stays open. If something fails before the window appears, the error is shown in a message box.

The status bar at the bottom shows where the tool detected your SIMPL install (`SIMPL: C:\... (default)`). If it's not found, click **Locate SIMPL...** and pick the folder containing `smpwin.ini`.

## Where things live

| What | Where |
|---|---|
| SIMPL Windows colors | `<install>\smpwin.ini` → `[Colors]` |
| SIMPL+ colors | `HKLM:\Software\WOW6432Node\Crestron Electronics Inc.\SIMPL+\EditorSettings` |
| Built-in themes (read-only) | `themes/builtin/*.json` |
| Your saved themes | `themes/user/*.json` (gitignored) |
| Pre-apply snapshots | `backups/pre-<theme>-<timestamp>/` (gitignored) |
| Apply logs | `backups/apply-<timestamp>.log` (gitignored) |
| Theme being applied | `%TEMP%\simpl-themes-apply-<guid>.json`, deleted once Apply finishes |
| Per-user path override | `%APPDATA%\simpl-themes\config.json` |

All numeric values in `smpwin.ini` and SIMPL+'s registry are stored as Windows `COLORREF` integers (`0x00BBGGRR`); SIMPL+ stores them as REG_SZ strings. The tool handles both.

## How themes work

A theme is a JSON file with a **shared 16-swatch palette** and **role indices** into that palette:

```json
{
  "schema": 2,
  "id": "solarized-dark",
  "name": "Solarized Dark",
  "palette": ["#002B36", "#073642", "#586E75", ...],
  "simplWindows": { "BackgroundIdx": 0, "TextIdx": 5, "NoDrivingIdx": 8, "NoDestinationIdx": 10 },
  "simplPlus":    { "BackgroundIdx": 0, "TextIdx": 5, "CommentIdx": 2, "StringIdx": 14,
                    "ReservedWordIdx": 15, "PreprocessorIdx": 13, "FunctionsIdx": 8 }
}
```

Themes hold colors only. The SIMPL+ editor font is left as you set it in SIMPL+'s own Editor Preferences; Apply never changes it.

In the editor:
- **Click a swatch** to change its color (standard Windows color picker). Every role pointing at that swatch updates live.
- **Click a role** (the SIMPL Windows preview, any SIMPL+ syntax chip) to pick which swatch it uses.
- **Save / Save As** writes to `themes/user/`. Built-in themes are locked — editing one prompts to duplicate.

## Apply behavior

When you click **Apply to SIMPL**:

1. The current working copy is serialized to a temp JSON.
2. If non-admin, UAC prompts for elevation.
3. The elevated apply takes a **snapshot of your current settings** into `backups/pre-<theme>-<timestamp>/` (both `smpwin.ini` and a `.reg` export of the SIMPL+ key) so you can always roll back.
4. SIMPL Windows `[Colors]` is rewritten in place (other sections like MRU, window placement, compiler flags are preserved).
5. SIMPL+'s seven EditorSettings color values are removed and recreated as REG_SZ `COLORREF` strings. Its font values aren't touched.
6. An apply log lands in `backups/apply-<timestamp>.log` with the resolved values and the post-apply registry state.

**Close SIMPL Windows and SIMPL+ before applying.** Both load their settings at startup and save their own copy when they exit, which would undo the theme. If either is open, Apply asks you to close it first, and the headless apply refuses to run. Open them again afterwards to see the theme.

## Security and privacy

SIMPL Themes has no network code. It doesn't check for updates, send telemetry or contact any server. It only writes to the locations listed under [Where things live](#where-things-live).

Theme files are plain JSON and are only read as data: colors and swatch numbers. Only Apply needs admin rights, and it changes nothing but the `[Colors]` section of `smpwin.ini` and the SIMPL+ `EditorSettings` color values, after backing both up. Saved themes record your Windows user name as `author`; edit it before sharing a theme if you'd rather not include it. To report a vulnerability, see [SECURITY.md](SECURITY.md).

## Sharing themes

Themes are plain JSON files, so you share them directly. **Export selected...** saves the current theme to a file. To add a theme someone sent you, use **Import...**, or drop the file into `themes/user/`. It shows up in the list immediately.

New themes aren't being added to the built-in set, so keep your own in `themes/user/`.

## Headless apply

```powershell
# Run elevated. Useful for build scripts or pushing themes to a fleet of dev machines.
.\simpl-themes.ps1 -ApplyTheme .\themes\builtin\dracula.json -IncludeSimplWindows -IncludeSimplPlus
```

## Layout

```
simpl-themes/
  simpl-themes.cmd              ← double-click launcher
  simpl-themes.ps1              ← entry point (GUI + headless apply)
  VERSION                       ← shown in window title
  LICENSE                       ← MIT
  SECURITY.md                   ← how to report a vulnerability
  src/
    SimplBridge.ps1             ← path resolution, ini + registry I/O, COLORREF helpers
    ThemeStore.ps1              ← JSON schema, load/save, capture current, v1 -> v2 migration
    UI.xaml                     ← WPF window
  themes/
    builtin/                    ← shipped themes (committed)
    user/                       ← your saved themes (gitignored)
  backups/                      ← pre-apply snapshots + apply logs (gitignored)
  docs/                         ← README screenshots (not in the release zip)
  tests/Test-Repo.ps1           ← checks the scripts and built-in themes (CI; not in the release zip)
  .github/                      ← CI, CodeQL, Scorecard and release workflows
```

## Compatibility

- Windows 10 / 11
- Windows PowerShell 5.1 (built in — no install needed)
- SIMPL Windows 4.x and the SIMPL+ Cross Compiler that ships with it (the tool detects the install location automatically)

## Releases

Bump `VERSION`, commit, then push a matching tag (`v1.2.3`). The workflow in `.github/workflows/release.yml` checks the tag matches `VERSION`, builds the zip with `git archive`, attests where it was built, and creates a draft release with the zip's SHA-256 to review before publishing.

## Feedback

Bug reports and suggestions are welcome as [issues](https://github.com/status-controls-oss/simpl-themes/issues). Pull requests aren't being accepted for now. To report a vulnerability, see [SECURITY.md](SECURITY.md) rather than opening an issue.

## AI disclosure

Most of this project's code and documentation was written by Claude, Anthropic's AI model, using Claude Code. A person at Status Controls directed the work, chose its design and tested it. Most commits carry a `Co-Authored-By: Claude` trailer to show this.

## License

[MIT](LICENSE)

Not affiliated with or endorsed by Crestron Electronics, Inc. Crestron, SIMPL Windows and SIMPL+ are trademarks of their respective owner.
