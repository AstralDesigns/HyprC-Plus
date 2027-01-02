#!/bin/bash

CONFIG_BG="$HOME/.config/background"
WP_CONFIG="$HOME/.config/wallpaper/wallpaper.ini"
WAYPAPER_CONFIG="$HOME/.config/waypaper/config.ini"
MATUGEN_CONFIG="$HOME/.config/matugen/config.toml"
RELOAD_SO="/usr/local/lib/gtk3-reload.so"
RELOAD_SRC="/usr/local/share/gtk3-reload/gtk3-reload.c"
HOOKS_DIR="$HOME/.config/hyprcandy/hooks"

# ── Single-owner cancel & restart ─────────────────────────────────────────────
# Every theme/wallpaper application funnels through this script. Run in our own
# session so a NEWER application can cancel this ENTIRE tree (wallust, wal,
# matugen, magick, hooks) with one process-group kill — a different theme button
# or wallpaper change restarts cleanly instead of queueing behind / overlapping
# the previous ~40s run.
if [ "${HC_WI_SESSION:-}" != "1" ]; then
    export HC_WI_SESSION=1
    exec setsid bash "$0" "$@"
fi
RUNFILE="${XDG_CACHE_HOME:-$HOME/.cache}/hyprcandy/wi-apply.pgid"
mkdir -p "$(dirname "$RUNFILE")"
_oldpgid=$(cat "$RUNFILE" 2>/dev/null)
# Verify the stale pgid still belongs to an integration run before killing —
# pgid numbers get reused by unrelated processes after a reboot / exit.
if [ -n "$_oldpgid" ] && [ "$_oldpgid" != "$$" ] \
   && pgrep -g "$_oldpgid" -f "wallpaper_integration.sh" >/dev/null 2>&1; then
    echo "⏹ Cancelling previous theme application (pgid $_oldpgid)"
    kill -TERM -- "-$_oldpgid" 2>/dev/null
    for _i in 1 2 3 4 5 6 7 8; do
        kill -0 -- "-$_oldpgid" 2>/dev/null || break
        sleep 0.25
    done
    kill -KILL -- "-$_oldpgid" 2>/dev/null
fi
echo "$$" > "$RUNFILE"
# Only clear the registration if it is still OURS — a newer run may have
# already overwritten it while we were being cancelled.
trap '[ "$(cat "$RUNFILE" 2>/dev/null)" = "$$" ] && rm -f "$RUNFILE"' EXIT

get_waypaper_background() {
    # Prefer quickshell wallpaper picker config, fall back to waypaper config
    for cfg in "$WP_CONFIG" "$WAYPAPER_CONFIG"; do
        if [ -f "$cfg" ]; then
            current_bg=$(grep -E "^wallpaper\s*=" "$cfg" | head -n1 | cut -d'=' -f2- | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')
            if [ -n "$current_bg" ]; then
                current_bg=$(echo "$current_bg" | sed "s|^~|$HOME|")
                echo "$current_bg"
                return 0
            fi
        fi
    done
    return 1
}

update_config_background() {
    local bg_path="$1"
    if [ -f "$bg_path" ] && [ -f "$MATUGEN_CONFIG" ]; then
        pkill -f magick
        echo "🎨 Triggering color generation..."
# Resolve wallust the way the cargo-update commands are resolved (PATH first), then
# fall back to the two places the binary is actually shipped: ~/.cargo/bin (what
# `cargo install cargo-update wallust` builds into) and /usr/local/bin (what the image
# carries for desktops where that build never ran). The old hardcoded $HOME/.cargo/bin
# path failed there with a non-fatal "No such file or directory", so the wallpaper
# changed while the palette silently kept the previous colors.
WALLUST="$(command -v wallust 2>/dev/null || true)"
[ -x "$WALLUST" ] || WALLUST=""
for _wallust_candidate in "$HOME/.cargo/bin/wallust" "/usr/local/bin/wallust"; do
    [ -n "$WALLUST" ] || { [ -x "$_wallust_candidate" ] && WALLUST="$_wallust_candidate"; }
done
if [ -n "$WALLUST" ]; then
    "$WALLUST" -s run "$bg_path"
else
    echo "⚠️  wallust not found (PATH, ~/.cargo/bin, /usr/local/bin); skipping palette regen"
fi
        wal -s -t -i "$bg_path" -n --cols16 foxify-darken --backend wal --contrast 1.5 --saturate 0.25 2>/dev/null
        matugen image "$bg_path" --type scheme-neutral -m dark -r nearest --base16-backend wal --lightness-dark -0.10 --source-color-index 0 --contrast 0.30 2>/dev/null
        sleep 0.5
        magick "$bg_path" "$HOME/.config/background"
        sleep 1
        "$HOOKS_DIR/update_background.sh"
        # matugen just rewrote colors.lua; Hyprland only picks it up on reload.
        # Without this the fresh palette stays pending until a manual reload
        # (e.g. a Control Center slider nudge) - first-boot colors never apply.
        hyprctl reload 2>/dev/null || true
        #echo "✅ Updated ~/.config/background to point to: $bg_path"
        return 0
    else
        echo "❌ Background file not found: $bg_path"
        return 1
    fi
}

main() {
    echo "🎯 Waypaper integration triggered"
    current_bg=$(get_waypaper_background)
    if [ $? -eq 0 ]; then
        echo "📸 Current Waypaper background: $current_bg"
        if update_config_background "$current_bg"; then
           echo "✅ Color generation processes complete"
        fi
    else
        echo "⚠️  Could not determine current Waypaper background"
    fi
}

main
