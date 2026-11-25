# simpl-themes

A small Windows tool to manage color themes for **Crestron SIMPL Windows** and **SIMPL+** — the two editors that ship without any built-in way to save, share, or preview color schemes.

Ships with popular palettes (Solarized, Gruvbox, Dracula, Nord, Monokai, One Dark) plus the stock Crestron defaults. Lets you build your own themes around a shared 16-swatch palette, save and share them as plain JSON, and snapshot whatever you've got configured today.

Repo: <https://github.com/status-controls-oss/simpl-themes>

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
| SIMPL+ colors / font | `HKLM:\Software\WOW6432Node\Crestron Electronics Inc.\SIMPL+\EditorSettings` |
| Built-in themes (read-only) | `themes/builtin/*.json` |
| Your saved themes | `themes/user/*.json` (gitignored) |
| Pre-apply snapshots | `backups/pre-<theme>-<timestamp>/` (gitignored) |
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
                    "ReservedWordIdx": 15, "PreprocessorIdx": 13, "FunctionsIdx": 8,
                    "font": { "name": "Consolas", "size": 11, "bold": false, "italic": false } }
}
```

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
5. SIMPL+ EditorSettings registry values are removed and recreated as REG_SZ with the resolved hex values.
6. An apply log lands in `backups/apply-<timestamp>.log` with the resolved values and the post-apply registry state.

**Restart SIMPL Windows / SIMPL+ after Apply** — both editors load their settings at startup.

## Contributing themes

Built-in themes live in `themes/builtin/`. To propose a new one:

1. Build it in the GUI and save it. It lands in `themes/user/<id>.json`.
2. Open a pull request that moves it to `themes/builtin/<id>.json`. Set `"builtin": true` and a descriptive `"author"`.
3. Include a one-line description so the GUI's left panel reads well.

If you've made a theme worth sharing but don't want to open a PR, post the JSON in an issue or paste it in your team's chat — anyone can drop a JSON file into `themes/user/` and it'll show up in the list immediately.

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
  src/
    SimplBridge.ps1             ← path resolution, ini + registry I/O, COLORREF helpers
    ThemeStore.ps1              ← JSON schema, load/save, capture current, v1 -> v2 migration
    UI.xaml                     ← WPF window
  themes/
    builtin/                    ← shipped themes (committed)
    user/                       ← your saved themes (gitignored)
  backups/                      ← pre-apply snapshots + apply logs (gitignored)
```

## Compatibility

- Windows 10 / 11
- Windows PowerShell 5.1 (built in — no install needed)
- SIMPL Windows 4.x and the SIMPL+ Cross Compiler that ships with it (the tool detects the install location automatically)

## Releases

Bump `VERSION`, commit, then push a matching tag (`v1.2.3`). The GitHub Actions workflow in `.github/workflows/release.yml` builds the zip with `git archive` and publishes the Release. It fails if the tag doesn't match `VERSION`.

## License

MIT — see `LICENSE`.

Not affiliated with or endorsed by Crestron Electronics, Inc. Crestron, SIMPL Windows and SIMPL+ are trademarks of their respective owner.
