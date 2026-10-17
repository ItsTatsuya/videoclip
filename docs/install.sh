#!/bin/sh
# Git-free Videoclip install/update for Linux and macOS.
# Installs the latest GitHub release after checking it against the release's SHA256SUMS.
# Everything runs inside main so a truncated `curl | sh` download executes nothing.
# A fresh install asks for a few settings on the terminal; --defaults skips the questions.
set -eu

can_prompt() {
    [ "$defaults" = no ] && [ -t 1 ] && ( exec </dev/tty ) 2>/dev/null
}

# Usage: ask VAR PROMPT DEFAULT [ALLOWED...]. Answers are read from fd 3, the terminal, since stdin is the script.
ask() {
    var=$1 prompt=$2 default=$3
    shift 3
    while :; do
        printf '%s [%s]: ' "$prompt" "$default"
        IFS= read -r answer <&3 || answer=
        [ -n "$answer" ] || answer=$default
        if [ "$#" -eq 0 ]; then break; fi
        answer=$(printf '%s' "$answer" | tr '[:upper:]' '[:lower:]')
        for allowed in "$@"; do
            if [ "$answer" = "$allowed" ]; then break 2; fi
        done
        echo "Enter one of: $*"
    done
    eval "$var=\$answer"
}

set_option() {
    KEY=$1 VALUE=$2 awk 'BEGIN { k = ENVIRON["KEY"]; v = ENVIRON["VALUE"] }
        index($0, k "=") == 1 { print k "=" v; next } { print }' "$3" > "$3.new"
    mv "$3.new" "$3"
}

configure() {
    echo
    echo 'Set up Videoclip. Press Enter to keep a default; change anything later with p in mpv.'
    ask video_folder 'Folder for video clips' '~/Videos'
    ask audio_folder 'Folder for audio clips' '~/Music'
    ask video_format 'Video format (mp4, vp9, vp8)' mp4 mp4 vp9 vp8
    set_option video_folder_path "$video_folder" "$1"
    set_option audio_folder_path "$audio_folder" "$1"
    set_option video_format "$video_format" "$1"
    if [ "$video_format" = mp4 ]; then
        ask encoder 'Encoder: cpu, or gpu (falls back to cpu if unsupported)' cpu cpu gpu
        set_option video_encoder "$encoder" "$1"
    fi
    ask height 'Video height (240, 360, 480, 720, 1080, 1440, 2160)' 480 240 360 480 720 1080 1440 2160
    set_option video_height "$height" "$1"
    echo
}

main() {
    defaults=no
    if [ "${1:-}" = --defaults ]; then defaults=yes; shift; fi
    config_dir=${1:-${MPV_HOME:-${XDG_CONFIG_HOME:-$HOME/.config}/mpv}}
    case "$config_dir" in /*) ;; *) config_dir="$PWD/$config_dir" ;; esac
    target="$config_dir/scripts/videoclip"
    if [ -e "$target/.git" ]; then
        echo "This is a Git checkout. Use git pull or move it out of scripts first: $target" >&2
        exit 1
    fi
    if [ -L "$target" ] || { [ -e "$target" ] && [ ! -f "$target/main.lua" ]; }; then
        echo "Move the unrecognized or linked installation aside first: $target" >&2
        exit 1
    fi
    command -v tar >/dev/null 2>&1 || { echo 'tar is required.' >&2; exit 1; }
    if command -v sha256sum >/dev/null 2>&1; then
        hash_file() { sha256sum "$1" | cut -d ' ' -f 1; }
    elif command -v shasum >/dev/null 2>&1; then
        hash_file() { shasum -a 256 "$1" | cut -d ' ' -f 1; }
    else
        echo 'sha256sum or shasum is required to verify the download.' >&2
        exit 1
    fi
    temporary=$(mktemp -d)
    trap 'rm -rf -- "$temporary"' EXIT
    trap 'exit 1' HUP INT TERM
    echo 'Downloading Videoclip...'
    release='https://github.com/ItsTatsuya/videoclip/releases/latest/download'
    archive=videoclip-installer.tar.gz
    for name in "$archive" SHA256SUMS; do
        if command -v curl >/dev/null 2>&1; then
            curl -fL --retry 2 --connect-timeout 20 "$release/$name" -o "$temporary/$name"
        elif command -v wget >/dev/null 2>&1; then
            wget -O "$temporary/$name" "$release/$name"
        else
            echo 'Install curl or wget to download Videoclip.' >&2
            exit 1
        fi
    done
    expected=$(awk -v name="$archive" '$2 == name || $2 == "*" name { print $1 }' "$temporary/SHA256SUMS")
    actual=$(hash_file "$temporary/$archive")
    if [ -z "$expected" ] || [ "$expected" != "$actual" ]; then
        echo "The download failed its SHA-256 check. Your installed plugin has not been changed." >&2
        exit 1
    fi
    tar -xzf "$temporary/$archive" -C "$temporary"
    source_dir="$temporary/videoclip"
    for required in main.lua videoclip/main.lua videoclip/videoclip.lua videoclip/config/default_config.conf; do
        if [ ! -f "$source_dir/$required" ]; then
            echo 'Incomplete download. Your installed plugin has not been changed.' >&2
            exit 1
        fi
    done
    mkdir -p "$config_dir/scripts" "$config_dir/script-opts"
    stage=$(mktemp -d "$config_dir/videoclip-stage.XXXXXX")
    if ! { cp "$source_dir/main.lua" "$source_dir/LICENSE" "$stage/" && cp -R "$source_dir/videoclip" "$stage/"; }; then
        rm -rf -- "$stage"
        echo 'Could not stage the new version. Your installed plugin has not been changed.' >&2
        exit 1
    fi
    if [ ! -e "$config_dir/script-opts/videoclip.conf" ]; then
        cp "$source_dir/videoclip/config/default_config.conf" "$temporary/videoclip.conf"
        if can_prompt; then
            exec 3</dev/tty
            configure "$temporary/videoclip.conf"
            exec 3<&-
        fi
        cp "$temporary/videoclip.conf" "$config_dir/script-opts/videoclip.conf"
    fi
    backup=''
    if [ -e "$target" ]; then
        mkdir -p "$config_dir/videoclip-backups"
        backup=$(mktemp -d "$config_dir/videoclip-backups/previous.XXXXXX")
        mv "$target" "$backup/videoclip"
    fi
    if ! mv "$stage" "$target"; then
        if [ -n "$backup" ] && [ ! -e "$target" ]; then mv "$backup/videoclip" "$target"; fi
        echo "Installation failed. Staged files: $stage" >&2
        exit 1
    fi
    printf 'Installed: %s\nPreferences: %s\n' "$target" "$config_dir/script-opts/videoclip.conf"
    if [ -n "$backup" ]; then printf 'Previous version: %s/videoclip\n' "$backup"; fi
    echo 'Restart mpv, open a video, and press c. Press p then s to save preferences.'
}

main "$@"
