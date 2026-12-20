# Installation

On both OSs if you wish to automatically set the color of your rgb you have to use [OpenRGB](https://openrgb.org/)

## Linux
Make sure that the Install-Linux.sh file is executable and run it
```
chmod +x Install-Linux.sh
./Install-Linux.sh --install
```
Any dependency will be checked by the script and it will inform you if there are missing ones

### Wallpaper layout and series
Wallpapers are organised as `sfw/<aspect-ratio>/<series>/<files>` (and `nsfw/<aspect-ratio>/<series>/nsfw-*` files). The installer asks for the aspect ratios, then whether to include NSFW, and finally **which series to install**. That last question is only asked when more than one series is available for your choices:
 - a series that exists in several aspect ratios is listed once;
 - series that only exist in the NSFW folders are listed only if you chose to include NSFW;
 - it is a keyboard menu like the aspect-ratio one: arrow keys move, space ticks a series, `a` selects or clears everything, enter confirms (at least one series must stay selected). Without a terminal every series is installed.

Series you do not pick are not copied, and series already on disk are never touched. `--update-wallpapers` is not affected: it keeps syncing every series of the installed aspect ratios.

#### Choosing individual characters
Inside a series the wallpapers are named `[nsfw-]<firstCharacter>[-<secondCharacter>...]-<n>.<ext>`: character names are camelCase and the `-` only separates the optional `nsfw` identifier, the characters and the number, so `nsfw-rem-ram-3.png` is a group wallpaper of `rem` and `ram`. For a series with more than one character you can narrow the choice to some of them. The rule for group wallpapers is that **a wallpaper is installed only if all of its characters are selected**, so unticking `ram` also skips every group wallpaper `ram` appears in. Wallpapers without a character in their name follow their series. Characters that only appear in NSFW wallpapers are offered only if you chose to include NSFW, and characters already on disk are never removed.

In the terminal menu each series is marked `[*]` (everything selected), `[-]` (only some of its characters) or `[ ]` (nothing), and series with several characters show their count, e.g. `(13 characters)`. Press the right arrow on such a series to open a second menu listing its characters (space ticks one, `a` selects or clears them all, left arrow or enter goes back); space on the series line itself selects all of its characters, or clears them if they were all selected. Long lists scroll (page up/down, home/end work), and `j`/`k`/`h`/`l` move like the arrows.

### Graphical installer
Prefer a window over the terminal questions? Run
```
python3 Install-Linux-GUI.py
```
It first installs PyQt6 if it is missing (with the same package manager layer the installer uses). The administrator password is asked in your desktop's own authentication dialog (polkit), so no terminal is needed; without polkit it falls back to `sudo` in the terminal. It then opens a wizard: existing files, wallpaper source (bundled, your own folder or a git repo), aspect ratios (pre-ticked to match your connected displays, with an NSFW switch on the same page when the source has NSFW wallpapers), the wallpaper series and the extras. The series page, which lists what your aspect ratio and NSFW choices make available, is only shown when more than one series is available for your aspect ratio and NSFW choices; it is a matrix of checkboxes (with *Select all* / *Select none*) whose rows and columns follow the window size, and long names wrap instead of widening a column. A series with several characters has an arrow that opens a second matrix with its characters (with *All* / *None* for that series); its checkbox then shows all, some or none of them. It then runs the same `Install-Linux.sh` and answers its questions for you; a `sudo` password or any question it did not expect shows up as a dialog. The wizard also covers `--update-scripts`, `--update-wallpapers`, `--thumbnails` and `--zen-hotreload`.

The terminal installer's questions can also be answered in advance with `WC_ANSWER_<KEY>` variables (see `./Install-Linux.sh --help`), for example `WC_ANSWER_RATIOS="16-9 21-9" WC_ANSWER_NSFW=n ./Install-Linux.sh --install`. The series are preset with `WC_ANSWER_SERIES` (one entry per line: `series` for every character, `series:charA+charB` for only those characters, or `ALL`); anything not preset is asked as usual.

To ensure the script works at its best please remember to configure [matugen](https://github.com/InioX/matugen) on your system

## Windows
Requirements:
 - [PowerShell 7](https://github.com/PowerShell/PowerShell) (`winget install Microsoft.PowerShell`) - the scripts run in `pwsh`, not the built-in Windows PowerShell 5.1
 - [Wallpaper Engine](https://store.steampowered.com/app/431960/Wallpaper_Engine/) - found automatically in any Steam library on any drive (or set `wallpaperEngineExe` in `config.json`)
 - [matugen](https://github.com/InioX/matugen) for the theming. Upstream has no Windows binary, so it is built with Rust: the installer checks for it and, if you agree, runs `cargo install matugen --locked` (installing Rust via winget first when needed)
 - optional: [File Pilot](https://filepilot.tech) (the installer offers it via winget; proprietary, free during its beta), [OpenRGB](https://openrgb.org/) for RGB, [AutoHotkey v2](https://www.autohotkey.com/) for the keyboard shortcuts (the installer offers it via winget), Python 3.9+ with PyQt6 for the wallpaper picker GUI and thumbnails (the installer finds a working Python - the Microsoft Store `python.exe` stub is skipped - or offers to install one with winget, then creates a private virtual environment with PyQt6 in it; nothing is changed in your system Python)

Install - from the repo root (works from `powershell.exe` too: the installer re-launches itself in PowerShell 7 and offers to install it):
```
powershell.exe -ExecutionPolicy Bypass -File .\install-Windows.ps1
```
### Graphical installer
Prefer a window over the terminal questions? Double-click `Install-Windows-GUI.cmd` (or run `Install-Windows-GUI.ps1`). If PowerShell 7 is missing it offers to install it with winget first (a normal Windows permission prompt, no terminal needed), then opens a wizard: what was found on your PC, the wallpaper source and aspect ratios (pre-ticked to match your connected monitors, with an NSFW switch on the same page when the source has NSFW wallpapers), the wallpaper series (only when more than one is available for your choices: a matrix of checkboxes with *Select all* / *Select none* that reflows as you resize the window, long names wrap; a series with several characters has an arrow that opens a matrix of its characters), which programs to install, and the extras (cache, shortcuts, OpenRGB task). It then runs the same `install-Windows.ps1` in a hidden PowerShell and answers its questions for you; anything it did not expect shows up as a dialog.

The terminal installer's questions can also be answered in advance with `WC_ANSWER_<KEY>` environment variables (`RUST`, `MATUGEN`, `FILEPILOT`, `AUTOHOTKEY`, `PYTHON`, `PYVENV`, `SYNC_WALLPAPERS`, `NSFW`, `BUILD_CACHE`, `CACHE_WATCHER` = `y` or `n`; see the notes in `install-Windows.ps1`); unset ones are asked as usual.

### Terminal installer
The installer asks which aspect ratios to install (arrow keys + space; the ratios of your connected monitors and your previous choice are pre-ticked); skip the question with `-AspectRatios 16-9,21-9` or `-AllAspectRatios`. When more than one series is available for the chosen ratios (and NSFW choice) it then opens the same keyboard menu as on Linux (space ticks a series, right arrow opens its characters, `[*]` / `[-]` / `[ ]` show what is selected, enter confirms); skip that question with `-Series frieren,oshi-no-ko` or `-AllSeries`. `-Series 're-zero:rem+ram,frieren'` takes only some characters of a series a wallpaper named `[nsfw-]character1-character2-n.ext` is installed only if all its characters are selected. Series that are not picked are neither copied nor touched. Folders already on disk are never deleted. `-Yes` answers yes to the dependency prompts, `-NonInteractive` only reports what is missing. Wallpapers are taken from a `wallpapers` folder next to the installer, or - like on Linux - from the bundled `wallpapersDefaultInstall/windows` if there is none (it needs the same `sfw/<aspect-ratio>/<series>/...` layout as the Linux one). Everything lands in `%LOCALAPPDATA%\WallpaperChanger`; re-running updates the scripts and keeps `config.json` and the caches. Wallpapers go in `%USERPROFILE%\Pictures\wallpapers\<aspect-ratio>\` (16-9, 21-9, ...), same layout as on Linux.

# Usage on Windows

```
pwsh -File "$env:LOCALAPPDATA\WallpaperChanger\setRandomWallpaper-WE.ps1"                 # random wallpaper + theme refresh
pwsh -File ... setRandomWallpaper-WE.ps1 -Filter Sfw                                        # or Nsfw (also: setRandomWallpaper-WE-SFW/NSFW.ps1)
pwsh -File ... setRandomWallpaper-WE.ps1 -Wallpaper 'series\image.png'                      # a specific one, on every monitor
pwsh -File ... ThemeRefresher.ps1 -Mode Full|Softrun|Rgb                                    # re-theme from the current wallpaper only
python "$env:LOCALAPPDATA\WallpaperChanger\WallpaperGui.py"                                # picker GUI (same file as on Linux)
```
Keyboard shortcuts (AutoHotkey v2, started at login by the installer): `Win+Shift+W` random wallpaper, `Win+Ctrl+Shift+W` random SFW, `Win+Shift+Alt+W` random NSFW, `Win+W` picker GUI (press again to close it). Presses while a run is still in progress are ignored, and a failed run shows a notification. `Win+W` replaces Windows' Widgets shortcut while the script runs; the bindings are in the HOTKEYS block of `wallpaperHotkey.ahk`.

`ThemeRefresher.ps1` mirrors the Linux modes: `Full` closes the apps that cache their theme (VS Code, Vesktop, Ferdium, SourceGit, Thunderbird/Betterbird, Spotify via Spicetify), patches everything in parallel and relaunches only the apps that were running; `Softrun` never closes anything; `Rgb` only recolors RGB. Only apps that are installed are touched: VS Code, Vesktop, Ferdium icons, SourceGit, Firefox, Zen, Thunderbird/Betterbird and Spicetify (via the same matugen templates as on Linux). The system accent color is left to Wallpaper Engine.

**Thumbnail and color caches.** The picker makes thumbnails as you scroll and the theme refresh computes a wallpaper's accent color the first time it is used, so everything works without any setup. To have it all ready ahead of time (like `GenerateWallpaperThumbnails.sh` on Linux), run `pwsh -File "$env:LOCALAPPDATA\WallpaperChanger\Build-WallpaperCache.ps1"` - parallel and incremental, so re-running only touches new or changed wallpapers (`-Ratios 16-9,21-9`, `-NoColors`, `-NoThumbnails`, `-Force`). The random picker also keeps a per-ratio list of your wallpapers (`cache\\wallpaper-lists`); it validates itself against the folders' modification times, so added, deleted or renamed wallpapers are noticed on the next run even without a watcher, and the watcher simply keeps it warm. With `-Watch` it stays running and, a few seconds after the wallpaper folder stops changing, refreshes the lists, the accent colors and the thumbnails (changes that happen while a pass is running are queued, not lost), the equivalent of the Linux systemd path watcher; the installer can set that up as a hidden login item (`-CacheWatcher`, or answer yes when asked; `-BuildCache` builds immediately, `-NoCache` skips all of this). Thumbnails need Python with PyQt6; colors need matugen only as a fallback for very dark wallpapers. If matugen is missing, a dark wallpaper no longer aborts the theme refresh: its dominant color is brightened, or the last accent is kept (else a default blue), and such fallback colors are never cached, so the real color is computed once matugen is installed. If the picker cannot start because PyQt6 is missing, it says so in a message box instead of failing silently. Caches live in `%LOCALAPPDATA%\WallpaperChanger\cache` and `clearCache-Windows.ps1 -All` wipes them.

Settings live in `%LOCALAPPDATA%\WallpaperChanger\config.json`: `wallpaperDir`, `wallpaperEngineExe`, `wallpaperEngineAutoStart` (start Wallpaper Engine first if it is not running, default on) and `wallpaperEngineSettleSeconds` (pause after it appears, default 3), `openRgbExe`, `openRgbPort`, `rgbEnabled`, `refreshMode` (`Full` | `Softrun` | `Rgb` | `None`, what runs after a wallpaper change), and `pythonExe` / `pythonwExe` / `pwshExe` (set by the installer; the hotkeys use exactly these interpreters). The picker's Python packages are listed in `scripts-cross-platform/requirements.txt`, which the Windows installer feeds to pip; on Linux use your distro's `python-pyqt6` / `python3-pyqt6` package or `pip install -r scripts-cross-platform/requirements.txt`.

**RGB and administrator rights.** Some hardware (e.g. Corsair RAM) needs OpenRGB to run elevated. Run `pwsh -File "$env:LOCALAPPDATA\WallpaperChanger\Register-OpenRgbServer.ps1"` once: it registers a scheduled task that starts the OpenRGB *server* elevated at logon, and the scripts then talk to it as a normal user - no UAC prompt per wallpaper change, and nothing user-writable ever runs with admin rights. Without the task, the scripts fall back to launching OpenRGB elevated each time (one UAC prompt).

Not ported (no Windows counterpart): GTK/KDE theming, the icon theme, tray-icon patching, Waybar and Hyprland layout preservation.

# Usage on Linux

Once installed, the day-to-day entry point on Linux is `ThemeRefresher.sh` (found in `~/.config/WallpaperChanger/`), which picks an accent color from your current wallpaper and applies it system-wide. It supports three modes:

```
./ThemeRefresher.sh --full      # full refresh: theming, icons, RGB, AND restarts affected apps
./ThemeRefresher.sh --rgb       # apply the accent color to RGB devices only
./ThemeRefresher.sh --softrun   # theming, icons, and RGB, but does not restart any apps
```

`--full` is the most thorough option — it also restarts apps whose running instance needs to pick up the new theme, and (on Hyprland) restarts Waybar.

## LED Brightness When the Screens Go Off

`LedBrightness.py` (installed into `~/.config/WallpaperChanger/` alongside `ThemeRefresher.sh`) dims every OpenRGB device when the displays turn off and puts them back exactly as they were when the displays come back on.

```
./LedBrightness.py dim [percent]   # default 50; snapshots the current state first
./LedBrightness.py restore         # reapply that snapshot
```

It is wired into hypridle's "Turn off screen" listener in [hypr-dotfiles](https://github.com/FC3243D4/hypr-dotfiles), so it runs on its own once both repos are installed. `restore` reproduces the colours `ThemeRefresher.sh --rgb` had set, rather than assuming a fixed accent colour, so the two scripts do not fight each other. OpenRGB exposes no brightness parameter in the modes most hardware uses, so dimming is done by scaling the RGB values. Needs `openrgb`; does nothing if it is not installed.

## Hyprland Layout Preservation

Restarting apps to apply a new theme inevitably scatters your windows. On Hyprland, `--full` automatically saves your current window layout beforehand and restores it afterward, using `HyprLayoutPreservation.sh` (in the same support scripts folder). This happens transparently — no extra setup needed to just use `--full` as-is.

It supports **all four Hyprland layouts** — `master`, `dwindle`, `scrolling`, and `monocle` — including **mixed setups where different workspaces use different layouts simultaneously**. By default every workspace is assumed to use whatever `general:layout` is currently set to, but you can override this per-workspace by adding a `layout` field to a workspace rule in `~/.config/hypr/UserConfigs/WorkSpaceRules.lua`, following standard Hyprland Lua syntax:

```lua
hl.workspace_rule({ workspace = "2", layout = "master" })
hl.workspace_rule({ workspace = "5", layout = "dwindle" })
hl.workspace_rule({ workspace = "7", layout = "scrolling" })
hl.workspace_rule({ workspace = "9", layout = "monocle" })
```

Any workspace without a matching rule falls back to the global default. Commented-out rules (both `--` and `--[[ ]]` style) are correctly ignored.

One thing worth knowing: for every layout except `monocle`, saving is completely passive — it just reads window positions, with no visible side effects. `monocle` is the exception: since every window in a monocle stack occupies the exact same space, there's no positional information to read, and no way to query the stack order directly. To capture it, the save step briefly switches to each monocle workspace and cycles through its windows to record the order, then returns you to wherever you started. You'll see a brief flash on monocle workspaces specifically when saving; every other layout is unaffected.

Layout restoration can also be run manually, independent of `ThemeRefresher.sh`:

```
HyprLayoutPreservation.sh save      # snapshot the current layout of every workspace
HyprLayoutPreservation.sh restore   # restore the most recent snapshot
```

## Wallpaper Thumbnails

Rofi's wallpaper menu can get slow to render once you have a lot of wallpapers, since it has to generate a thumbnail on the fly every time. Running:

```
./Install-Linux.sh --thumbnails
```

installs a systemd user watcher that pre-generates thumbnails in the background whenever wallpapers are added or changed, so the menu stays snappy. It automatically detects whichever aspect-ratio folders exist under `~/Pictures/wallpapers` — no manual configuration needed, and it stays in sync automatically if you later add wallpapers via `--update-wallpapers`.

## Icons

This repo ships the monochrome icon set used by `ThemeRefresher.sh`'s icon patching step (and by the icon patchers in [hypr-dotfiles](https://github.com/FC3243D4/hypr-dotfiles), which consumes this set rather than shipping its own). Most icons come from [Tabler Icons](https://tabler.io/icons), used under the [MIT License](https://github.com/tabler/tabler-icons/blob/main/LICENSE), with no modifications to the icon shapes themselves beyond recoloring to the current accent color. A number of icons (mainly per-game/per-app overrides not covered by Tabler's set) are custom-made.