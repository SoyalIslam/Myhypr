#!/usr/bin/env bash
# Waybar CachyOS / Arch & AUR Update + Keyring Reset Module

set -u

CACHE_DIR="${XDG_CACHE_HOME:-$HOME/.cache}"
CACHE_FILE="$CACHE_DIR/waybar-updates.cache"
LIST_FILE="$CACHE_DIR/waybar-updates.list"
ROFI_APPLET_THEME="$HOME/.config/rofi/applets/type-1/style-1.rasi"
CACHE_MAX_AGE=1800

mkdir -p "$CACHE_DIR"

detect_terminal() {
    for term in ghostty kitty alacritty; do
        if command -v "$term" >/dev/null 2>&1; then
            echo "$term"
            return 0
        fi
    done
    return 1
}

detect_aur_helper() {
    for helper in paru yay; do
        if command -v "$helper" >/dev/null 2>&1; then
            echo "$helper"
            return 0
        fi
    done
    return 1
}

signal_waybar() {
    pkill -RTMIN+8 waybar 2>/dev/null || true
}

refresh_cache() {
    local repo_list=""
    local aur_list=""
    local repo_count=0
    local aur_count=0
    local total=0
    local aur_helper=""

    if command -v checkupdates >/dev/null 2>&1; then
        repo_list=$(checkupdates 2>/dev/null || true)
        repo_count=$(printf '%s\n' "$repo_list" | awk 'NF {c++} END {print c+0}')
    fi

    if aur_helper=$(detect_aur_helper); then
        aur_list=$("$aur_helper" -Qua 2>/dev/null || true)
        aur_count=$(printf '%s\n' "$aur_list" | awk 'NF {c++} END {print c+0}')
    fi

    total=$((repo_count + aur_count))

    {
        echo "TIMESTAMP=$(date +%s)"
        echo "REPO_COUNT=$repo_count"
        echo "AUR_COUNT=$aur_count"
        echo "TOTAL=$total"
    } > "$CACHE_FILE"

    {
        if [ "$repo_count" -gt 0 ]; then
            printf '%s\n' "$repo_list" | sed 's/^/[CachyOS\/Arch] /'
        fi
        if [ "$aur_count" -gt 0 ]; then
            printf '%s\n' "$aur_list" | sed 's/^/[AUR] /'
        fi
    } > "$LIST_FILE"
}

load_cache() {
    TIMESTAMP=0
    REPO_COUNT=0
    AUR_COUNT=0
    TOTAL=0

    if [ -f "$CACHE_FILE" ]; then
        # shellcheck disable=SC1090
        source "$CACHE_FILE" 2>/dev/null || true
    fi

    local now
    now=$(date +%s)
    if [ ! -f "$CACHE_FILE" ] || [ $((now - TIMESTAMP)) -ge "$CACHE_MAX_AGE" ]; then
        refresh_cache
        # shellcheck disable=SC1090
        source "$CACHE_FILE" 2>/dev/null || true
    fi
}

cmd_status() {
    refresh_cache
    # shellcheck disable=SC1090
    source "$CACHE_FILE" 2>/dev/null || true

    local text tooltip class
    if [ "${TOTAL:-0}" -gt 0 ]; then
        text="󰚰  $TOTAL"
        tooltip=$'Total Updates: '"$TOTAL"$'\nCachyOS / Arch: '"$REPO_COUNT"$'  |  AUR: '"$AUR_COUNT"$'\n\nLeft-click: Update & Keyring Menu\nRight-click: Refresh'
        class="pending"
    else
        text="󰚰"
        tooltip=$'System is up to date (0 updates)\n\nLeft-click: Update & Keyring Menu\nRight-click: Refresh'
        class="updated"
    fi

    jq -cn --arg text "$text" --arg tooltip "$tooltip" --arg class "$class" \
        '{text: $text, tooltip: $tooltip, class: $class}'
}

cmd_refresh() {
    refresh_cache
    signal_waybar
}

rofi_menu() {
    local prompt="$1"
    local mesg="$2"
    local lines="$3"
    local width="${4:-480px}"

    if [ -f "$ROFI_APPLET_THEME" ]; then
        rofi -dmenu \
            -i \
            -p "$prompt" \
            -mesg "$mesg" \
            -theme "$ROFI_APPLET_THEME" \
            -theme-str "window {width: $width;} listview {columns: 1; lines: $lines;}"
    else
        rofi -dmenu \
            -i \
            -p "$prompt" \
            -mesg "$mesg" \
            -theme-str "window {width: $width;} listview {lines: $lines;}"
    fi
}

cmd_menu() {
    load_cache

    local opt_update="󰚰  Update System (${TOTAL} updates)"
    local opt_keyring="󰌆  Reset Keyrings (CachyOS & Arch)"
    local opt_refresh="󰑐  Refresh Update Count"
    local opt_list="󰏗  View Pending Packages (${TOTAL})"

    local mesg="Total Updates: ${TOTAL}  |  CachyOS/Arch: ${REPO_COUNT}  |  AUR: ${AUR_COUNT}"
    local options lines choice

    if [ "${TOTAL:-0}" -gt 0 ]; then
        options="${opt_update}\n${opt_list}\n${opt_keyring}\n${opt_refresh}"
        lines=4
    else
        options="${opt_update}\n${opt_keyring}\n${opt_refresh}"
        lines=3
    fi

    choice=$(printf '%b\n' "$options" | rofi_menu "System Updates" "$mesg" "$lines" "520px")
    [ -z "${choice:-}" ] && exit 0

    local term_cmd
    case "$choice" in
        "$opt_update")
            if term_cmd=$(detect_terminal); then
                "$term_cmd" -e "$0" run-update &
            else
                dunstify -u critical "System Update" "No supported terminal emulator found (ghostty/kitty/alacritty)."
            fi
            ;;
        "$opt_keyring")
            if term_cmd=$(detect_terminal); then
                "$term_cmd" -e "$0" run-keyring-reset &
            else
                dunstify -u critical "Reset Keyrings" "No supported terminal emulator found (ghostty/kitty/alacritty)."
            fi
            ;;
        "$opt_list")
            local pkg_choice
            if [ -s "$LIST_FILE" ]; then
                pkg_choice=$( { echo "← Back"; cat "$LIST_FILE"; } | rofi_menu "Pending Updates ($TOTAL)" "$mesg" "10" "680px" )
            else
                pkg_choice=$( echo "← Back" | rofi_menu "Pending Updates (0)" "No pending updates found." "2" "520px" )
            fi
            if [ "${pkg_choice:-}" = "← Back" ]; then
                exec "$0" menu
            fi
            ;;
        "$opt_refresh")
            command -v dunstify >/dev/null 2>&1 && dunstify -t 2500 -i system-software-update "System Updates" "Checking CachyOS, Arch & AUR updates..."
            cmd_refresh
            exec "$0" menu
            ;;
    esac
}

cmd_run_update() {
    local aur_helper=""
    echo "===================================================="
    echo "  CachyOS / Arch Linux & AUR System Update"
    echo "===================================================="
    echo ""

    if aur_helper=$(detect_aur_helper); then
        echo "Running: $aur_helper -Syu"
        echo ""
        "$aur_helper" -Syu --needed
    else
        echo "Running: sudo pacman -Syu"
        echo ""
        sudo pacman -Syu --needed
    fi
    local rc=$?

    echo ""
    echo "Refreshing Waybar update status..."
    cmd_refresh

    if [ "$rc" -eq 0 ]; then
        echo "System update completed successfully!"
    else
        echo "System update exited with status $rc."
    fi
    echo ""
    read -n 1 -s -r -p "Press any key to close..."
}

cmd_run_keyring_reset() {
    echo "===================================================="
    echo "  Reset Pacman Keyrings (CachyOS & Arch Linux)"
    echo "===================================================="
    echo ""
    echo "This will:"
    echo "  1. Remove /etc/pacman.d/gnupg/"
    echo "  2. Initialize a fresh pacman keyring (pacman-key --init)"
    echo "  3. Populate Arch & CachyOS keyrings (pacman-key --populate)"
    echo "  4. Receive & locally sign CachyOS key (F3B607488DB35A47)"
    echo "  5. Sync archlinux-keyring & cachyos-keyring packages"
    echo ""

    sudo rm -rf /etc/pacman.d/gnupg/ && \
    sudo pacman-key --init && \
    sudo pacman-key --populate archlinux cachyos && \
    { sudo pacman-key --recv-keys F3B607488DB35A47 --keyserver keyserver.ubuntu.com && \
      sudo pacman-key --lsign-key F3B607488DB35A47 || \
      echo "Warning: keyserver fetch skipped/failed; continuing with keyring package sync..."; } && \
    sudo pacman -Sy --noconfirm archlinux-keyring cachyos-keyring
    local rc=$?

    echo ""
    if [ "$rc" -eq 0 ]; then
        echo "CachyOS & Arch keyrings reset successfully!"
        cmd_refresh
    else
        echo "Keyring reset encountered an error (exit code $rc)."
    fi
    echo ""
    read -n 1 -s -r -p "Press any key to close..."
}

case "${1:-status}" in
    status)
        cmd_status
        ;;
    refresh)
        cmd_refresh
        ;;
    menu)
        cmd_menu
        ;;
    run-update)
        cmd_run_update
        ;;
    run-keyring-reset)
        cmd_run_keyring_reset
        ;;
    *)
        echo "Usage: $0 {status|refresh|menu|run-update|run-keyring-reset}" >&2
        exit 1
        ;;
esac
