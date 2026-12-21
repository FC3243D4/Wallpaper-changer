#!/usr/bin/env bash
# Install-Linux.sh
# Entry point for installing/updating WallpaperChanger: dependency checks,
# wallpaper/script copying, theme package install, optional Zen hot-reload
# support, and an initial wallpaper application to theme the system
# immediately. Each numbered step in cmd_install is a module under
# $supportDir, sourced so its variables and functions land in this shell.
#
# Usage: Install-Linux.sh --install|--thumbnails|--update-scripts|
#                          --update-wallpapers|--zen-hotreload|--help

# Kill all child processes (e.g. rsync) if the script is interrupted or killed.
trap 'echo ""; echo "Installation interrupted. Cleaning up..."; kill 0' SIGINT SIGTERM

supportDir="./scripts-linux/installSupportScripts"

usage() {
    cat << EOF
Usage: ./Install-Linux.sh [OPTION]

Options:
  --install             Run the full installation process
  --thumbnails          Install the automated wallpaper thumbnail watcher
  --update-scripts      Copy only new and updated scripts to the destination
  --update-wallpapers   Copy only new and updated wallpapers to the destination
  --zen-hotreload       Install live theme reload support for Zen Browser
  --help                Show this help message

Every question can be answered in advance with an environment variable, which is
how Install-Linux-GUI.py drives this script: WC_ANSWER_<KEY>=y|n for DELETE_CONFIG_DIR,
COPY_SCRIPTS, DELETE_WALLPAPERS_DIR, COPY_WALLPAPERS, CREATE_PICTURES_DIR, CLONE_OFFER,
NSFW and APPLY_NOW; WC_ANSWER_RATIOS="16-9 21-9" for the aspect ratios;
WC_ANSWER_SERIES for the wallpaper series (one entry per line: "series" for every
character or "series:charA+charB" for only those characters, or ALL; only asked when
more than one series is available); and ZEN_HOTRELOAD_AUTO=yes|no for Zen. A wallpaper
named [nsfw-]char1-char2-n.ext is installed only if all its characters are selected.
Unset ones are asked as usual.
EOF
}

# Regenerates the wallpaper-thumbnails.path unit's PathChanged= list so it
# always matches whatever aspect-ratio folders currently exist under
# ~/Pictures/wallpapers, instead of a hardcoded "16-9". Safe to call
# repeatedly (--thumbnails, --update-wallpapers, --install) — it only
# rewrites the file and reloads/restarts the watcher if it's actually
# installed and enabled.
generate_thumbnails_path_unit() {
    local wallBaseDir="$HOME/Pictures/wallpapers"
    local unitDir="$HOME/.config/systemd/user"
    local pathUnit="$unitDir/wallpaper-thumbnails.path"

    # Base dir first (catches new/removed ratio folders themselves),
    # then every existing ratio subfolder (catches files dropped inside).
    local watchDirs=("$wallBaseDir")
    if [ -d "$wallBaseDir" ]; then
        while IFS= read -r dir; do
            watchDirs+=("$dir")
        done < <(find "$wallBaseDir" -mindepth 1 -maxdepth 1 -type d | sort)
    fi

    mkdir -p "$unitDir"
    {
        echo "[Unit]"
        echo "Description=Watch for new wallpapers"
        echo ""
        echo "[Path]"
        for dir in "${watchDirs[@]}"; do
            echo "PathChanged=$dir"
        done
        echo "Unit=wallpaper-thumbnails.service"
        echo ""
        echo "[Install]"
        echo "WantedBy=default.target"
    } > "$pathUnit"
}

cmd_thumbnails() {
    echo "Enabling automated watcher for wallpaper thumbnails..."
    mkdir -p ~/.config/systemd/user
    cp ./scripts-linux/wallpaper-thumbnails.service ~/.config/systemd/user
    generate_thumbnails_path_unit
    systemctl --user daemon-reload
    systemctl --user enable --now wallpaper-thumbnails.path
    echo "Thumbnail watcher installed successfully."
}

cmd_zen_hotreload() {
    echo "Installing Zen Browser live theme reload support..."
    source "$supportDir/ZenHotReloadInstall.sh"
}

cmd_update_wallpapers() {
    if [ ! -d "$HOME/Pictures/wallpapers" ]; then
        echo "Wallpapers directory not found at $HOME/Pictures/wallpapers."
        echo "Run --install first."
        exit 1
    fi

    # Sourcing WallpaperInstall.sh only defines detect_aspect_ratios and
    # validate_wallpaper_structure here — its copy logic is gated behind
    # $createPicturesDir/$wallpapersDirExists/$copyWallpapers, which are
    # never set to true in this code path, so nothing else in it runs.
    source "$supportDir/WallpaperInstall.sh"

    wallpapersSource="./wallpapers"
    if ! validate_wallpaper_structure "$wallpapersSource"; then
        echo "The wallpapers folder structure in the repo is invalid or incomplete, skipping wallpaper update."
        exit 1
    fi

    # Detect aspect ratios dynamically instead of relying on a hardcoded list,
    # so new ratio folders added to the repo are picked up automatically.
    detectedRatios=()
    detect_aspect_ratios "$wallpapersSource" detectedRatios
    installedRatios=()
    mapfile -t installedRatios < <(
        find "$HOME/Pictures/wallpapers" -mindepth 1 -maxdepth 1 -type d -printf '%f\n' | sort
    )

    if (( ${#installedRatios[@]} == 0 )); then
        echo "there are no installed wallpaper, please run --install first."
        exit 1
    fi

    in_array() {
        local needle="$1"; shift
        local item
        for item in "$@"; do
            [[ "$item" == "$needle" ]] && return 0
        done
        return 1
    }

    # Check if any nsfw wallpapers are already present in the destination
    # by looking for files whose names start with "nsfw".
    syncNsfw=false
    if find "$HOME/Pictures/wallpapers" -maxdepth 3 -name "nsfw*" -print -quit 2>/dev/null | grep -q .; then
        syncNsfw=true
        echo "Detected existing nsfw wallpapers — those will be synced too."
    fi

    sfwDirs=()
    nsfwDirs=()
    for ratio in "${detectedRatios[@]}"; do
        in_array "$ratio" "${installedRatios[@]}" || continue
        [ -d "$wallpapersSource/sfw/$ratio" ]  && sfwDirs+=("$wallpapersSource/sfw/$ratio")
        [ -d "$wallpapersSource/nsfw/$ratio" ] && nsfwDirs+=("$wallpapersSource/nsfw/$ratio")
    done

    dest="$HOME/Pictures/wallpapers/"

    if (( ${#sfwDirs[@]} == 0 )) && (( ${#nsfwDirs[@]} == 0 )); then
        echo "No matching aspect ratio folders found in the repo to sync with installed wallpapers."
        exit 1
    fi

    # sfw: skip anything named nsfw-*, so those files are also protected from deletion
    copy_with_bar "Syncing wallpapers..." --delete --exclude='nsfw-*' "${sfwDirs[@]}" "$dest"

    # nsfw: only touch nsfw-* files (keep directories, include nsfw-*, exclude the rest)
    if [ "$syncNsfw" = true ] && (( ${#nsfwDirs[@]} > 0 )); then
        copy_with_bar "Syncing nsfw wallpapers..." --delete \
            --include='*/' --include='nsfw-*' --exclude='*' \
            "${nsfwDirs[@]}" "$dest"
    fi

    # Invalidate aspect ratio cache so the changer picks up new wallpapers
    [ -f "$HOME/.cache/wallpaper_ratios.cache" ] && rm "$HOME/.cache/wallpaper_ratios.cache"

    # If the thumbnail watcher is already installed, refresh which folders
    # it watches — new ratio folders synced just now won't be picked up
    # otherwise until the .path unit is regenerated.
    if [ -f "$HOME/.config/systemd/user/wallpaper-thumbnails.path" ]; then
        generate_thumbnails_path_unit
        systemctl --user daemon-reload
        systemctl --user restart wallpaper-thumbnails.path
        echo "Thumbnail watcher folder list refreshed."
    fi

    echo "Wallpapers synced successfully."
}

cmd_update_scripts() {
    source "$supportDir/Utils.sh"

    if [ ! -d "$HOME/.config/WallpaperChanger" ]; then
        echo "WallpaperChanger directory not found at $HOME/.config/WallpaperChanger."
        echo "Run --install first."
        exit 1
    fi

    # Detect which display utility was originally installed
    if [ -f "$HOME/.config/WallpaperChanger/WallpaperMenuXrandr.sh" ]; then
        useXrandr=true
    else
        useXrandr=false
    fi

    if [ "$useXrandr" = true ]; then
        copy_with_bar "Updating Xrandr scripts..." \
            "./scripts-linux/Xrandr/" "$HOME/.config/WallpaperChanger/"
    else
        copy_with_bar "Updating Wayland scripts..." \
            "./scripts-linux/wayland/" "$HOME/.config/WallpaperChanger/"
    fi

    copy_with_bar "Updating applicator support scripts..." \
        "./scripts-linux/AspectRatioChecker.sh" \
        "./scripts-linux/ThemeRefresher.sh" \
        "./scripts-linux/GenerateWallpaperThumbnails.sh" \
        "./scripts-cross-platform/WallpaperGui.py" \
        "./scripts-linux/LedBrightness.py" \
        "$HOME/.config/WallpaperChanger/"

    copy_with_bar "Updating theme refresher support scripts..." \
        "./scripts-linux/themeRefresherSupportScripts/appPatchers" \
        "./scripts-linux/themeRefresherSupportScripts/AppRestarter.sh" \
        "./scripts-linux/themeRefresherSupportScripts/ColorChooser.sh" \
        "./scripts-linux/themeRefresherSupportScripts/dominantcolor" \
        "./scripts-linux/themeRefresherSupportScripts/GtkPatcher.sh" \
        "./scripts-linux/themeRefresherSupportScripts/HyprLayoutPreservation.sh" \
        "./scripts-linux/themeRefresherSupportScripts/IconPatcher.sh" \
        "./scripts-linux/themeRefresherSupportScripts/KdePatcher.sh" \
        "./scripts-linux/themeRefresherSupportScripts/RgbApply.sh" \
        "./scripts-linux/themeRefresherSupportScripts/TrayIconPatcher.sh" \
        "$HOME/.config/WallpaperChanger/themeRefresherSupportScripts/"

    copy_with_bar "Updating icon patcher support scripts..." \
        "./scripts-linux/themeRefresherSupportScripts/iconPatcherSupportScripts"/* \
        "$HOME/.config/WallpaperChanger/themeRefresherSupportScripts/iconPatcherSupportScripts/"

    copy_with_bar "Updating tray icon patcher support scripts..." \
        "./scripts-linux/themeRefresherSupportScripts/trayIconPatcherSupportScripts"/* \
        "$HOME/.config/WallpaperChanger/themeRefresherSupportScripts/trayIconPatcherSupportScripts/"

    copy_with_bar "Updating hypr layout preservation support scripts..." \
        "./scripts-linux/themeRefresherSupportScripts/hyprLayoutPreservationSupportScripts"/* \
        "$HOME/.config/WallpaperChanger/themeRefresherSupportScripts/hyprLayoutPreservationSupportScripts"

    copy_with_bar "Updating base icons..." \
        "./scripts-linux/themeRefresherSupportScripts/svg/" \
        "$HOME/.config/WallpaperChanger/themeRefresherSupportScripts/svg/"

    chmod +x "$HOME/.config/WallpaperChanger"/*
    chmod +x "$HOME/.config/WallpaperChanger/themeRefresherSupportScripts"/*
    chmod +x "$HOME/.config/WallpaperChanger/themeRefresherSupportScripts/appPatchers"/*
    echo "Scripts updated successfully."
}

cmd_install() {
    echo "Starting installation process..."
    chmod +x "$supportDir"/*
    source "$supportDir/Utils.sh"     # ask_read: questions can be preset via WC_ANSWER_<KEY>
    source "$supportDir/SeriesSelect.sh"   # list_series / select_series / series_filter_args, used by WallpaperInstall.sh

    packageList=()
    useWayland=true
    useXrandr=false
    createPicturesDir=false
    configDirExists=false
    copyScripts=true
    wallpapersDirExists=false
    copyWallpapers=true
    copyNsfw=false
    wallpapersRepo=false

    # 1 CHECK DEPENDENCIES
    if ! source "$supportDir/DependencyCheck.sh"; then
        echo "Dependency check failed. Stopping."
        exit 1
    fi

    # 2 WALLPAPER CLONE AND FALLBACK
    # If no wallpapers are cloned it will use the fallback
    if [ ! -d "./wallpapers" ] && [ -d "./wallpapersDefaultInstall/linux" ]; then
        source "$supportDir/WallpaperClone.sh"
        echo "No ./wallpapers folder found — using bundled wallpapersDefaultInstall instead."
        ln -s "./wallpapersDefaultInstall/linux" "./wallpapers"
    fi

    # 3 CHECK FOR EXISTING DIRECTORIES AND FILES
    source "$supportDir/DirectorySetup.sh"

    # 4 SCRIPT INSTALLATION
    source "$supportDir/ScriptsInstall.sh"

    # 5 WALLPAPER INSTALLATION
    # After its aspect-ratio and NSFW questions this step must call select_series
    # (SeriesSelect.sh) and apply series_filter_args to the copy; see that file.
    source "$supportDir/WallpaperInstall.sh"

    # 6 INSTALL THEMES
    source "$supportDir/InstallThemes.sh"

    # 7 OFFER ZEN BROWSER HOT RELOAD (only if Zen is detected)
    source "$supportDir/ZenHotReloadPrompt.sh"

    # 8 APPLY WALLPAPER/THEME NOW
    # Nearly everything downstream (matugen, icon theming, GTK/KDE colors,
    # tray icons, etc.) depends on .current_wallpaper existing — nothing
    # sets that until a wallpaper is actually applied. Do it now instead
    # of waiting for the next Hyprland session start, so the system is
    # fully themed the moment installation finishes.
    if [ -x "$HOME/.config/WallpaperChanger/WallpaperApplicator.sh" ]; then
        ask_read APPLY_NOW -p "wallpaperApplicator.sh random will now be run, be advised that some of your programs might be closed and open again for the theming to be applied, do you wish to procede? [Y/n]"
        echo ""
        echo ""
        if [[ ! $REPLY =~ ^[Nn]$ ]]; then
            echo "Applying a random wallpaper to finish setting up theming..."
            "$HOME/.config/WallpaperChanger/WallpaperApplicator.sh" random
        else
            echo "It is strongly advised for you to run this script once the installation is done to theme everything"
        fi
    fi

    # 9 FINAL MESSAGE
    source "$supportDir/FinalMessage.sh"
}

case "$1" in
    --install)            cmd_install ;;
    --thumbnails)         cmd_thumbnails ;;
    --update-scripts)     cmd_update_scripts ;;
    --update-wallpapers)  cmd_update_wallpapers ;;
    --zen-hotreload)      cmd_zen_hotreload ;;
    --help)               usage ;;
    *)
        if [ -z "$1" ]; then
            echo "No option provided."
        else
            echo "Unknown option: $1"
        fi
        echo ""
        usage
        exit 1
        ;;
esac