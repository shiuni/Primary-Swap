# Primary Swap

Stream Deck primary-monitor switcher that keeps desktop icons in place.

<img width="464" alt="Primary Swap" src="docs/screenshot.png" />

## Features

Switches the primary monitor and then restores the desktop icon layout to its previous arrangement.
Designed for use with Stream Deck.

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
