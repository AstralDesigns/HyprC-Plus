#!/usr/bin/env bash
# launcher-autostart.sh — bar-boot gate for the detached launcher process.
# Starts `qs -n -p bar/launcher-shell.qml` only when at least one of the
# websearch / agent-workspace toggles is enabled. Both default to true when
# their state file is missing (new desktop), so fresh installs still autostart.
# When both are off the launcher stays dead until the user opens it (dock start
# button or any launcher keybind revives it via HCCLauncherState.open()); the
# launcher then idle-kills itself again 30 s after being hidden (see
# launcher-shell.qml). -n makes a second launch a no-op while one is running.
set -u

STATE_DIR="$HOME/.local/share/hyprcandy"

# enabled <file>: exit 0 when the toggle is on (or the file is missing/unreadable
# = default true), exit 1 when explicitly disabled.
enabled() {
    python3 -c 'import json,sys
try:
    o = json.load(open(sys.argv[1]))
    sys.exit(0 if o.get("enabled", True) else 1)
except Exception:
    sys.exit(0)' "$1"
}

if enabled "$STATE_DIR/websearch-startup-state.json" ||
   enabled "$STATE_DIR/workspace-startup-state.json"; then
    exec qs -n -p "$HOME/.config/quickshell/bar/launcher-shell.qml"
fi
exit 0