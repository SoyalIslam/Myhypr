#!/usr/bin/env python3
"""Save and restore open Hyprland windows and workspaces across shutdown/reboot."""

import configparser
import json
import os
import shlex
import shutil
import subprocess
import sys
import tempfile
import time

SESSION_DIR = os.path.expanduser("~/.local/share/hypr")
SESSION_FILE = os.path.join(SESSION_DIR, "session.json")

RUNTIME_DIR = os.environ.get("XDG_RUNTIME_DIR") or "/tmp"
INSTANCE_SIG = os.environ.get("HYPRLAND_INSTANCE_SIGNATURE", "default")
RESTORED_MARKER = os.path.join(RUNTIME_DIR, f"hypr-session-restored-{INSTANCE_SIG}")
RESTORING_UNTIL_FILE = os.path.join(RUNTIME_DIR, f"hypr-session-restoring-{INSTANCE_SIG}")
DEBOUNCE_FILE = os.path.join(RUNTIME_DIR, f"hypr-session-debounce-{INSTANCE_SIG}")
SAVE_LOCK_FILE = os.path.join(RUNTIME_DIR, f"hypr-session-save-{INSTANCE_SIG}.lock")

IGNORED_CLASSES = {
    "rofi",
    "waybar",
    "dunst",
    "hyprlock",
    "polkit-gnome-authentication-agent-1",
    "cursor-clip",
    "io.github.sirulex.cursor-clip",
    "xdg-desktop-portal-gtk",
    "xdg-desktop-portal-hyprland",
    "nm-applet",
    "blueman-applet",
}

CHROMIUM_BROWSERS = {
    "brave": "brave",
    "brave-browser": "brave",
    "google-chrome": "google-chrome-stable",
    "google-chrome-stable": "google-chrome-stable",
    "chromium": "chromium",
    "vivaldi": "vivaldi-stable",
    "vivaldi-bin": "vivaldi-stable",
}

SESSION_SELF_RESTORING_BINS = {
    "brave",
    "google-chrome",
    "google-chrome-stable",
    "chromium",
    "firefox",
    "zen-browser",
    "zen",
    "vivaldi-stable",
    "code",
    "codium",
    "cursor",
    "antigravity",
}

TERMINAL_CWD_FLAGS = {
    "ghostty": lambda cwd: ["ghostty", "--gtk-single-instance=false", f"--working-directory={cwd}"],
    "kitty": lambda cwd: ["kitty", "--directory", cwd],
    "alacritty": lambda cwd: ["alacritty", "--working-directory", cwd],
    "foot": lambda cwd: ["foot", "--working-directory", cwd],
    "wezterm": lambda cwd: ["wezterm", "start", "--cwd", cwd],
    "wezterm-gui": lambda cwd: ["wezterm", "start", "--cwd", cwd],
}

INTERNAL_FLAG_PREFIXES = (
    "--type=",
    "--enable-features=",
    "--disable-features=",
    "--ozone-platform",
    "--enable-wayland-ime",
    "--no-sandbox",
    "--disable-gpu-sandbox",
    "--user-data-dir=",
    "--crash-handler",
    "--lang=",
    "--num-raster-threads=",
    "--enable-crashpad",
    "--shared-files=",
    "--field-trial-handle=",
    "--variations-seed-version",
    "--gtk-version=",
    "--class=",
    "--name=",
)

DESKTOP_DIRS = [
    os.path.expanduser("~/.local/share/applications"),
    "/usr/local/share/applications",
    "/usr/share/applications",
]


LOG_FILE = "/tmp/hypr-session.log"


def log_msg(msg):
    """Append a timestamped diagnostic line to /tmp/hypr-session.log."""
    try:
        ts = time.strftime("%H:%M:%S")
        with open(LOG_FILE, "a", encoding="utf-8") as f:
            f.write(f"[{ts}] {msg}\n")
    except Exception:
        pass


def run_hyprctl_json(subcmd):
    """Run `hyprctl <subcmd> -j` and parse JSON output."""
    try:
        out = subprocess.check_output(
            ["hyprctl", subcmd, "-j"],
            stderr=subprocess.DEVNULL,
            text=True,
            timeout=3,
        )
        return json.loads(out)
    except Exception:
        return None


def read_proc_cmdline(pid):
    """Read /proc/<pid>/cmdline as a list of arguments."""
    if not pid or pid <= 0:
        return []
    try:
        with open(f"/proc/{pid}/cmdline", "rb") as f:
            raw = f.read()
        if not raw:
            return []
        return [arg.decode("utf-8", errors="replace") for arg in raw.split(b"\0") if arg]
    except Exception:
        return []


def read_proc_cwd(pid):
    """Read /proc/<pid>/cwd, preferring a child shell's cwd when present."""
    if not pid or pid <= 0:
        return None
    child_pid = find_first_child_pid(pid)
    for candidate in (child_pid, pid):
        if not candidate:
            continue
        try:
            cwd = os.readlink(f"/proc/{candidate}/cwd")
            if cwd and os.path.isdir(cwd):
                return cwd
        except Exception:
            continue
    return None


def find_first_child_pid(parent_pid):
    """Find the first child PID of parent_pid by scanning /proc/<pid>/stat."""
    try:
        for entry in os.scandir("/proc"):
            if not entry.name.isdigit():
                continue
            try:
                with open(f"/proc/{entry.name}/stat", "r", encoding="utf-8", errors="replace") as f:
                    stat = f.read()
                rparen = stat.rfind(")")
                if rparen == -1:
                    continue
                fields = stat[rparen + 2 :].split()
                if len(fields) >= 2 and int(fields[1]) == parent_pid:
                    return int(entry.name)
            except Exception:
                continue
    except Exception:
        pass
    return None


def build_desktop_index():
    """Map lowercase StartupWMClass and desktop IDs to cleaned Exec commands."""
    wm_class_map = {}
    for ddir in DESKTOP_DIRS:
        if not os.path.isdir(ddir):
            continue
        for root, _, files in os.walk(ddir):
            for fname in files:
                if not fname.endswith(".desktop"):
                    continue
                path = os.path.join(root, fname)
                cp = configparser.ConfigParser(interpolation=None)
                try:
                    cp.read(path, encoding="utf-8")
                    if "Desktop Entry" not in cp:
                        continue
                    entry = cp["Desktop Entry"]
                    if entry.get("NoDisplay", "").lower() == "true":
                        continue
                    exec_line = entry.get("Exec", "").strip()
                    if not exec_line:
                        continue
                    tokens = [
                        t
                        for t in shlex.split(exec_line)
                        if t not in {"%f", "%F", "%u", "%U", "%i", "%c", "%k"}
                    ]
                    if not tokens:
                        continue
                    wm_class = entry.get("StartupWMClass", "").strip().lower()
                    desktop_id = fname[:-8].lower()
                    if wm_class and wm_class not in wm_class_map:
                        wm_class_map[wm_class] = tokens
                    if desktop_id and desktop_id not in wm_class_map:
                        wm_class_map[desktop_id] = tokens
                except Exception:
                    continue
    return wm_class_map


def clean_cmdline(cmdline):
    """Strip transient Electron/Chromium/GTK helper flags from a command line."""
    if not cmdline:
        return []
    exe = cmdline[0]
    exe_base = os.path.basename(exe)
    resolved = shutil.which(exe_base)
    out = [exe_base if resolved else exe]
    for arg in cmdline[1:]:
        if any(arg.startswith(prefix) for prefix in INTERNAL_FLAG_PREFIXES):
            continue
        out.append(arg)
    return out


def resolve_launch_command(client, desktop_index):
    """Determine a clean launch command list for a Hyprland window."""
    pid = client.get("pid", 0)
    win_class = (client.get("class") or "").strip()
    init_class = (client.get("initialClass") or "").strip()
    cmdline = read_proc_cmdline(pid)
    exe_base = os.path.basename(cmdline[0]).lower() if cmdline else ""

    # 1. Terminals: preserve explicit `-e` command or reopen in the active working directory
    term_key = exe_base if exe_base in TERMINAL_CWD_FLAGS else win_class.lower()
    if term_key in TERMINAL_CWD_FLAGS:
        if "-e" in cmdline or "--" in cmdline:
            cleaned_term = clean_cmdline(cmdline)
            if term_key == "ghostty" and "--gtk-single-instance=false" not in cleaned_term:
                cleaned_term.insert(1, "--gtk-single-instance=false")
            return cleaned_term
        cwd = read_proc_cwd(pid)
        if cwd:
            return TERMINAL_CWD_FLAGS[term_key](cwd)
        if term_key == "ghostty":
            return ["ghostty", "--gtk-single-instance=false"]
        return [term_key]

    # 2. Chromium-based browsers: launch once with --restore-last-session
    browser_key = CHROMIUM_BROWSERS.get(exe_base) or CHROMIUM_BROWSERS.get(win_class.lower())
    if browser_key and shutil.which(browser_key):
        return [browser_key, "--restore-last-session"]

    # 3. Desktop entry lookup by StartupWMClass / class
    for candidate in (init_class.lower(), win_class.lower()):
        if candidate and candidate in desktop_index:
            return desktop_index[candidate]

    # 4. Fallback to cleaned /proc/<pid>/cmdline
    cleaned = clean_cmdline(cmdline)
    if cleaned:
        first_base = os.path.basename(cleaned[0]).lower()
        # Avoid launching raw runtime interpreters without arguments
        if first_base in {"python", "python3", "electron", "java", "node"} and len(cleaned) == 1:
            return None
        return cleaned

    # 5. Last resort: class name if executable on PATH
    if win_class and shutil.which(win_class.lower()):
        return [win_class.lower()]
    return None


def is_restoring():
    """Return True if a session restore is currently in progress."""
    try:
        with open(RESTORING_UNTIL_FILE, "r", encoding="utf-8") as f:
            until = float(f.read().strip())
        return time.time() < until
    except Exception:
        return False


def load_existing_session():
    """Load the saved session JSON if present."""
    try:
        with open(SESSION_FILE, "r", encoding="utf-8") as f:
            return json.load(f)
    except Exception:
        return None


def write_session_atomic(data):
    """Atomically persist session JSON to disk."""
    os.makedirs(SESSION_DIR, exist_ok=True)
    fd, tmp_path = tempfile.mkstemp(dir=SESSION_DIR, prefix="session_", suffix=".tmp")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            json.dump(data, f, indent=2)
        os.replace(tmp_path, SESSION_FILE)
    except Exception:
        if os.path.exists(tmp_path):
            os.unlink(tmp_path)
        raise


def notify(title, body):
    """Send a brief desktop notification when triggered interactively."""
    for tool in ("dunstify", "notify-send"):
        if shutil.which(tool):
            subprocess.run(
                [tool, "-u", "low", "-a", "Session", "-t", "1800", title, body],
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                check=False,
            )
            return


def is_system_stopping():
    """Return True if systemd is currently tearing down the system for shutdown/reboot."""
    try:
        res = subprocess.run(
            ["systemctl", "is-system-running"],
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            text=True,
            timeout=1,
            check=False,
        )
        return res.stdout.strip() == "stopping"
    except Exception:
        return False


def wait_for_debounce():
    """Coalesce rapid window/workspace event bursts without a compositor timer."""
    token = f"{time.time_ns()}-{os.getpid()}"
    try:
        with open(DEBOUNCE_FILE, "w", encoding="utf-8") as f:
            f.write(token)
        time.sleep(0.3)
        with open(DEBOUNCE_FILE, "r", encoding="utf-8") as f:
            return f.read().strip() == token
    except Exception:
        return True


def save_session(on_shutdown=False, show_notify=False):
    """Snapshot currently open windows and active workspace."""
    if is_restoring():
        return

    if not on_shutdown and not show_notify:
        if not wait_for_debounce():
            return
        if is_system_stopping():
            log_msg("auto-save skipped (system stopping)")
            return

    import fcntl
    with open(SAVE_LOCK_FILE, "w", encoding="utf-8") as lockf:
        fcntl.flock(lockf, fcntl.LOCK_EX)
        _save_session_locked(on_shutdown=on_shutdown, show_notify=show_notify)


def _save_session_locked(on_shutdown=False, show_notify=False):
    """Perform the actual Hyprland query and atomic write under file lock."""

    clients = run_hyprctl_json("clients")
    if clients is None:
        log_msg(f"save skipped (hyprctl clients unavailable, on_shutdown={on_shutdown})")
        if show_notify:
            notify("Session Save Failed", "Could not query Hyprland windows.")
        return

    active_ws = run_hyprctl_json("activeworkspace") or {}
    desktop_index = build_desktop_index()

    saved_windows = []
    seen_self_restoring = set()

    for client in clients:
        if not client.get("mapped", True):
            continue

        win_class = (client.get("class") or "").strip()
        init_class = (client.get("initialClass") or "").strip()
        if win_class.lower() in IGNORED_CLASSES or init_class.lower() in IGNORED_CLASSES:
            continue

        ws = client.get("workspace") or {}
        ws_name = ws.get("name") or str(ws.get("id") or "")
        if not ws_name:
            continue

        cmd = resolve_launch_command(client, desktop_index)
        if not cmd:
            continue

        cmd_bin = os.path.basename(cmd[0]).lower()
        if cmd_bin in SESSION_SELF_RESTORING_BINS:
            if cmd_bin in seen_self_restoring:
                continue
            seen_self_restoring.add(cmd_bin)

        saved_windows.append(
            {
                "class": win_class or init_class,
                "cmd": cmd,
                "workspace": ws_name,
                "floating": bool(client.get("floating", False)),
                "fullscreen": int(client.get("fullscreen", 0) or 0),
                "at": client.get("at") or [0, 0],
                "size": client.get("size") or [0, 0],
            }
        )

    # During system shutdown/logout, apps may be SIGTERM'd milliseconds before Hyprland exits.
    # Never wipe a non-empty saved session with an empty one on shutdown.
    if on_shutdown and not saved_windows:
        existing = load_existing_session()
        if existing and existing.get("windows"):
            log_msg("shutdown save skipped empty overwrite; preserving existing session")
            return

    payload = {
        "saved_at": int(time.time()),
        "active_workspace": active_ws.get("name") or str(active_ws.get("id") or ""),
        "windows": saved_windows,
    }
    write_session_atomic(payload)
    log_msg(f"saved {len(saved_windows)} window(s), active_ws={payload['active_workspace']} (on_shutdown={on_shutdown})")
    if show_notify:
        count = len(saved_windows)
        noun = "window" if count == 1 else "windows"
        notify("Session Saved", f"Saved {count} {noun} (workspace {payload['active_workspace'] or '?'})")


def build_exec_rules(win):
    """Build Hyprland `[rule; ...]` prefix for restoring window placement/state."""
    rules = []
    ws = str(win.get("workspace") or "").strip()
    if ws:
        rules.append(f"workspace {ws} silent")

    if win.get("floating"):
        rules.append("float")
        at = win.get("at") or []
        size = win.get("size") or []
        if len(size) == 2 and size[0] > 50 and size[1] > 50:
            rules.append(f"size {int(size[0])} {int(size[1])}")
        if len(at) == 2:
            rules.append(f"move {int(at[0])} {int(at[1])}")

    fullscreen = int(win.get("fullscreen") or 0)
    if fullscreen == 2:
        rules.append("fullscreen")
    elif fullscreen == 1:
        rules.append("maximize")

    return "; ".join(rules)


def restore_session(force=False):
    """Reopen saved applications onto their saved workspaces on Hyprland start."""
    if not force and os.path.exists(RESTORED_MARKER):
        log_msg("restore skipped (already restored for this instance)")
        return

    try:
        with open(RESTORED_MARKER, "w", encoding="utf-8") as f:
            f.write(str(os.getpid()))
    except Exception:
        pass

    session = load_existing_session()
    if not session:
        log_msg("restore skipped (no session.json)")
        if force:
            notify("Session Restore", "No saved session found.")
        return

    windows = session.get("windows") or []
    if not windows:
        log_msg("restore skipped (0 windows saved)")
        if force:
            notify("Session Restore", "Saved session is empty.")
        return

    log_msg(f"restoring {len(windows)} window(s)...")

    try:
        with open(RESTORING_UNTIL_FILE, "w", encoding="utf-8") as f:
            f.write(str(time.time() + 8.0))
    except Exception:
        pass

    # Allow monitors, dbus, waybar, and wallpaper daemon to finish initializing on startup
    if not force:
        time.sleep(1.5)
    else:
        notify("Session Restore", f"Restoring {len(windows)} window(s)...")

    for win in windows:
        cmd = win.get("cmd") or []
        if not cmd:
            continue
        cmd_str = " ".join(shlex.quote(str(part)) for part in cmd)
        rules = build_exec_rules(win)
        exec_arg = f"[{rules}] {cmd_str}" if rules else cmd_str
        subprocess.run(
            ["hyprctl", "dispatch", "exec", exec_arg],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            check=False,
        )
        time.sleep(0.15)

    active_ws = str(session.get("active_workspace") or "").strip()
    if active_ws and not active_ws.startswith("special:"):
        subprocess.run(
            ["hyprctl", "dispatch", "workspace", active_ws],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            check=False,
        )
    log_msg("restore completed")


def clear_session(show_notify=False):
    """Remove any saved session file."""
    if os.path.exists(SESSION_FILE):
        os.unlink(SESSION_FILE)
    if show_notify:
        notify("Session Cleared", "Saved session removed.")


def main():
    action = sys.argv[1] if len(sys.argv) > 1 else "save"
    flags = set(sys.argv[2:])
    if action == "save":
        save_session(on_shutdown="--on-shutdown" in flags, show_notify="--notify" in flags)
    elif action == "restore":
        restore_session(force="--force" in flags)
    elif action == "clear":
        clear_session(show_notify="--notify" in flags)
    elif action == "status":
        print(json.dumps(load_existing_session() or {"windows": []}, indent=2))
    else:
        print("Usage: session_manager.py {save [--on-shutdown] [--notify]|restore [--force]|clear [--notify]|status}", file=sys.stderr)
        sys.exit(1)


if __name__ == "__main__":
    main()
