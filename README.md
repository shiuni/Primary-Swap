# Primary Swap

Stream Deck primary-monitor switcher that keeps desktop icons in place.

<img width="464" alt="Primary Swap" src="docs/screenshot.png" />

## Features

- **One key, one primary** — exports a `primary_<name>.lnk` per monitor that makes it the primary display. Assign them to Stream Deck keys with the System → Open action. The shortcuts launch the windowless exe directly, so nothing flashes on screen — no console window at all.
- **Icons stay put** — the desktop icon layout is snapshotted right before the switch and restored right after, so changing the primary no longer scrambles the desktop. No presets to re-save when you rearrange icons.
- **Config GUI** — pick monitors on the arrangement map (same layout as Windows display settings, the current primary is dotted) and export a launcher per row. Light / dark theme follows the OS, with an acrylic backdrop on Windows 11.
- **Stable targeting** — monitors are addressed by PNP id + serial number, so launchers keep working when Windows renumbers displays and twin monitors of the same model are told apart.
- **Modern display API** — the primary is changed through `SetDisplayConfig` (CCD), which still works on Windows 11 24H2+ where the legacy `ChangeDisplaySettingsEx` path fails; the legacy path remains as a fallback. Relative monitor positions are preserved.
- **Zero dependencies** — one small exe compiled by the C# compiler that ships with Windows (`build.bat`, no SDK needed) plus Windows PowerShell 5.1 for the GUI. Nothing to install.

## Setup

1. Run `PrimarySwapConfig.bat` — it builds `PrimarySwap.exe` on first launch, then opens the GUI.
2. Name a launcher per monitor (rows are pre-filled), press **Export**.
3. The generated shortcuts appear in `out\`. Point your Stream Deck keys at them. Re-export if you move the folder (shortcuts embed absolute paths).

CLI:

```
PrimarySwap /list                 list monitors and their keys
PrimarySwap /switch <key>         save icons, switch primary, restore icons
PrimarySwap /save | /restore      icon layout snapshot on its own
powershell -NoProfile -ExecutionPolicy Bypass -File src\PrimarySwapConfig.ps1 -Probe
powershell -NoProfile -ExecutionPolicy Bypass -File src\PrimarySwapConfig.ps1 -Presets "work=<key>,game=<key>"
```

Notes: icon restore needs desktop auto-arrange to be off (align-to-grid is fine). A per-run log is written to `%LOCALAPPDATA%\PrimarySwap\last.log`.

## License

[Apache License 2.0](LICENSE) — free for personal and commercial use.
