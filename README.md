# WinFy Setup

A single-window installer for **Spotify Desktop + Spicetify + adblock**. English UI,
black-and-white rounded design, no admin rights required.

This repository contains the full source for WinFy. Built installers are distributed
on the WINTER site; `WinFy.exe` / `WinFy.AutoSetup.exe` are build outputs and are not
committed here.

Open `WinFy.exe`, pick an action, done.

For a hands-off install, run **`WinFy.AutoSetup.exe`**: it installs Spotify Desktop (if missing),
Spicetify, adblock, the Marketplace and the guard in one pass, then shows a completion message.
No PowerShell window appears. Log: `logs\auto-setup.log`.

---

## What it does

| Action | Result |
|---|---|
| **Install / Repair All** | Spotify Desktop (winget, GitHub fallback) → Spicetify CLI → `adblock.js` → patch + apply |
| **Repair after Spotify update** | Re-applies the Spicetify patch to a Spotify that updated itself |
| **Revert changes** | `spicetify restore` + removes `adblock.js` and any leftover WinFy branding files (Spicetify stays installed) |
| **Open Spotify** | Launches Spotify, waiting for the Spicetify patch to be in place |

Status dots at the top show what is already installed:

- **Spotify** — Desktop build present (Microsoft Store build alone is not enough)
- **Spicetify** — CLI installed
- **No-Ads** — `adblock.js` exists *and* is listed in the Spicetify config

**READY** appears when all three are green and Spotify is patched.

---

## Requirements

- Windows 10 / 11 (x64)
- PowerShell 5.1 — built into Windows
- Internet connection (Spotify, Spicetify, extension downloads)
- Your own Spotify account
- No administrator rights needed — everything installs per user

If Spotify from the **Microsoft Store** is installed, the installer asks before removing it.
Your playlists and library live in your Spotify account, so nothing is lost.

---

## Install

1. Extract the whole folder somewhere permanent, for example `D:\WinFy`
   (do not run it from inside the ZIP or from `Downloads`)
2. If Windows marked the files as downloaded: right-click the ZIP → **Properties** → **Unblock**
   before extracting
3. Run `WinFy.exe` — if SmartScreen appears, choose **More info → Run anyway**
   (the exe is not code-signed)
4. Click **Install / Repair All** once, then **Open Spotify**

> **Keep the folder together.** `WinFy.exe` is only the UI — it needs `WinFy.engine.ps1`
> and the `assets\` folder next to it. Copying the exe alone will open the window but every
> action will fail.

After the first install, opening `WinFy.exe` re-runs the setup automatically whenever
Spotify is present but not patched.

---

## Files

```
WinFy.exe            the app (UI only) — build output, not committed
WinFy.AutoSetup.exe  one-click full setup — build output, not committed
WinFy.engine.ps1     installer engine: status, install, repair, launch, uninstall
WinFy.ps1            the UI (PowerShell / WPF)
WinFy.vbs            fallback launcher that starts WinFy.ps1 hidden
README.md
LICENSE              MIT
THIRD-PARTY-NOTICES.md
LICENSES\            third-party license texts
assets\winfy.ico           app icon
assets\winfy-w.png         W used for the splash and the background watermark
assets\marketplace\        bundled Spicetify Marketplace (MIT)
scripts\spicetify-guard.*  hidden auto-repair after Spotify updates
```

Logs are written to `logs\` next to the exe.

## Building from source

No build step is required to run from source:

```powershell
.\WinFy.vbs
# or
powershell.exe -NoProfile -ExecutionPolicy Bypass -Sta -File .\WinFy.ps1
```

`WinFy.exe` is produced with [ps2exe](https://github.com/MScholtes/PS2EXE):

```powershell
Invoke-ps2exe -inputFile .\WinFy.ps1 -outputFile .\WinFy.exe -noConsole -STA -iconFile .\assets\winfy.ico
```

## License

WinFy is open source under the MIT License — see `LICENSE`. Third-party components and
attribution are listed in `THIRD-PARTY-NOTICES.md`.

---

## Naming

- The installer window is **WinFy Setup**.
- Setup creates a **`Spotify` shortcut in the Start Menu** with the normal Spotify icon, so
  after installing you can search "Spotify" and start the patched client without opening WinFy.
  The shortcut is never renamed — `Spotify` stays findable.
- The patched client keeps its normal **Spotify** window title and taskbar icon. WinFy no
  longer renames or re-icons Spotify.
- `Spotify.exe` itself is never patched or renamed — Spotify refuses to start when its
  executable is modified (`0x80000003`).
- **Revert changes** removes adblock, the guard entry and any leftover WinFy branding files.

## Look and feel

- **Launch splash** — the window opens fully transparent with only the silver **W** in the
  middle, then fades into the app after ~1.5 s.
- **W watermark** — the same W sits faintly behind the whole UI so text stays readable.
- Both use `assets\winfy-w.png`. The splash is skipped in `-Capture` / `-SelfTest` runs.
- Tuning: `Opacity="0.10"` on `BgW`, splash `Width="430"` and the 1550 ms timer in
  `WinFy.ps1`, then rebuild the exe.

---

## Troubleshooting

| Symptom | Fix |
|---|---|
| Window opens but every action fails | `WinFy.engine.ps1` or `assets\` is missing — extract the full folder |
| "Microsoft Store Spotify is installed" | Keep **Remove Microsoft Store Spotify** ticked, then Install again |
| Spotify starts unpatched after an update | Click **Repair after Spotify update** |
| Antivirus flags the exe | It is a self-extracting PowerShell script built with ps2exe; add an exclusion or run `WinFy.ps1` with PowerShell |
| Nothing happens on launch | Check `logs\` for the newest `.log` file |

## Security notes

- The official Spicetify installer is downloaded from
  `https://raw.githubusercontent.com/spicetify/spicetify-cli/master/install.ps1`,
  checked against a pinned SHA-256 and its prompts, then executed with `-File` — never `iex`.
- Spotify comes from `winget` (`Spotify.Spotify`) or the official download URL.
- `adblock.js` blocks ads locally; ad blocking may violate Spotify's Terms of Use.
  Use at your own risk. Not affiliated with Spotify.

## Marketplace + Spotify updates

- Setup enables the Spicetify Marketplace when its files are present (bundled in `assets\marketplace`).
- A hidden guard (`scripts\spicetify-guard.ps1`, started by `WinFy Guard.lnk` at sign-in) runs a **startup check**. If Spotify Desktop or the Spicetify CLI is not installed, it logs that and exits immediately.
- When Spotify's executable reports a newer version than the Spicetify config (i.e. Spotify updated itself), the patched bundle is stale, or the Marketplace route is missing, the guard **auto-updates on the spot** — even if a Spotify window is open: it closes Spotify, keeps `custom_apps = marketplace`, sets `current_theme = marketplace` if no theme is chosen, re-applies the Spicetify patch (`spicetify backup apply -n`, with `apply` / `restore backup apply` fallbacks), relaunches Spotify, then exits.
- After the patch check, the guard runs a **startup health check**: it waits for Spotify's window, verifies it responds, and exits. If Spotify is closed it starts it; if the window is hung it restarts Spotify; if it still fails it re-applies Spicetify, checks once more, then exits.
- Guard log: `logs\spicetify-guard.log` (includes `Auto-update needed`, `Re-apply complete`, `Health check: OK` / `FAILED` lines).