#!/bin/bash
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HELPER="$SCRIPT_DIR/hyprland-lua-state.sh"
# X-Ray toggle/status with Lua state persistence.
#
# hyprcandy-bar.conf's `xray` is the single source of truth: it is what
# hyprland-lua-state.sh renders into hyprviz-state.lua, so the Control Center can
# never display a state Hyprland is not running (the old separate sentinel file
# could drift - e.g. the helper failing left "on/off" disagreeing with the config,
# and `mkdir -p "$(dirname '$STATE_FILE')"` never expanded, creating a junk
# "'$STATE_FILE'" directory instead).
# ~/.config/hyprcandy/xray.state is only read, to migrate installs made by the
# old script version.
STATE_FILE="$HOME/.config/hyprcandy/xray.state"

current_state() {
    if [ -x "$HELPER" ] || [ -f "$HELPER" ]; then
        [ "$(bash "$HELPER" get xray 2>/dev/null || echo false)" = "true" ]
        return
    fi
    # Helper unavailable: fall back to the legacy sentinel.
    [ -f "$STATE_FILE" ]
}

case "${1:-toggle}" in
    status)
        if current_state; then echo "on"; else echo "off"; fi
        ;;
    toggle|*)
        if current_state; then
            "$HELPER" set xray false >/dev/null
            rm -f "$STATE_FILE"
            echo "off"
        else
            "$HELPER" set xray true >/dev/null
            rm -f "$STATE_FILE"
            echo "on"
        fi
        hyprctl reload 2>/dev/null || true
        ;;
esac
