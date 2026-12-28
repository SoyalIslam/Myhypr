#!/usr/bin/env python3
import os
import re
import subprocess
import sys

CONFIG_PATH = os.path.expanduser("~/.config/MangoHud/MangoHud.conf")

DEFAULT_CONFIG = """### MangoHud Configuration (Managed with ~/.config/hypr/scripts/toggle_mangohud.sh)

# Start hidden by default (toggled via SUPER + F12 / SUPER + G)
no_display

# Enable control socket per process
control=mangohud-%p

# Do not attach MangoHud to desktop, browser, terminal, launcher, or compositor apps
blacklist=brave,chromium,firefox,google-chrome,vivaldi,zen-bin,ghostty,kitty,alacritty,foot,wezterm,waybar,rofi,dunst,thunar,dolphin,code,codium,electron,discord,vesktop,obs,mpv,vlc,steam,steamwebhelper,heroic,lutris,xdg-desktop-portal-hyprland,xdg-desktop-portal-gtk,hyprlock,hyprpicker,swappy,grim

# Clean HUD layout & metrics
fps
frametime=0
gpu_stats
gpu_temp
cpu_stats
cpu_temp
vram
ram
font_size=22
background_alpha=0.45
round_corners=8
position=top-left

# Fallback X11/XWayland hotkeys
toggle_hud=Shift_R+F12
reload_cfg=Shift_L+F4
"""


def ensure_config():
    os.makedirs(os.path.dirname(CONFIG_PATH), exist_ok=True)
    if not os.path.exists(CONFIG_PATH):
        with open(CONFIG_PATH, "w", encoding="utf-8") as f:
            f.write(DEFAULT_CONFIG)


def has_active_game_socket():
    try:
        with open("/proc/net/unix", "r", encoding="utf-8") as f:
            data = f.read()
        return bool(re.search(r"@mangohud-[0-9]+|@mangohud\b", data))
    except Exception:
        return False


def write_in_place(content):
    # Modify in-place to preserve the file inode so MangoHud's inotify watcher triggers reliably
    with open(CONFIG_PATH, "r+", encoding="utf-8") as f:
        f.seek(0)
        f.write(content)
        f.truncate()
        f.flush()
        os.fsync(f.fileno())


def set_hidden():
    ensure_config()
    with open(CONFIG_PATH, "r", encoding="utf-8") as f:
        content = f.read()

    if re.search(r"(?m)^#\s*no_display\b.*$", content):
        new_content = re.sub(r"(?m)^#\s*no_display\b.*$", "no_display", content, count=1)
    elif not re.search(r"(?m)^no_display\b", content):
        new_content = "no_display\n" + content
    else:
        return

    write_in_place(new_content)


def toggle_mangohud():
    ensure_config()
    with open(CONFIG_PATH, "r", encoding="utf-8") as f:
        content = f.read()

    if re.search(r"(?m)^no_display\b.*$", content):
        new_content = re.sub(r"(?m)^no_display\b.*$", "# no_display", content, count=1)
        enabled = True
    elif re.search(r"(?m)^#\s*no_display\b.*$", content):
        new_content = re.sub(r"(?m)^#\s*no_display\b.*$", "no_display", content, count=1)
        enabled = False
    else:
        new_content = "no_display\n" + content
        enabled = False

    write_in_place(new_content)

    if enabled:
        msg = "Overlay Enabled" if has_active_game_socket() else "Overlay Enabled (will show in games)"
    else:
        msg = "Overlay Hidden"

    subprocess.run(
        ["notify-send", "-t", "1400", "-u", "low", "-a", "MangoHud", "MangoHud", msg],
        check=False,
    )


if __name__ == "__main__":
    if len(sys.argv) > 1 and sys.argv[1] == "--reset":
        set_hidden()
    else:
        toggle_mangohud()
