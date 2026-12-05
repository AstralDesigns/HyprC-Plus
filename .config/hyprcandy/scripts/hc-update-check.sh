#!/usr/bin/env bash
# hc-update-check.sh — the bar's HyprCandy Plus update probe (hourly + on demand).
#
# It pulls upstream into ~/.HCUpdates (the STORE) and reports whether that pull
# advanced the store. Applying is a separate step: the popup's HC+ button runs
# Candy_Update.sh, which copies the store over ~/.hyprcandy. So "HC+ updates
# available" here means exactly "the store holds commits the home tree has not
# been synced with yet" — and since nobody pulls into ~/.HCUpdates by hand, this
# scan is the only thing that ever populates it.
#
# State file: ~/.config/hyprcandy/hc-update-state
#   - Written when a pull advances HEAD, so the pending verdict survives a bar
#     restart and is cleared only by the apply chain (_hcStateClearProc).
#   - It is a RESULT cache, never a reason to skip the pull. Reading it before
#     pulling is what froze detection: the first hit returned early forever, so
#     the store stopped advancing and every later release went unreported.
#
# Outputs one JSON line:
#   {"hasUpdates": true|false, "tooltip": "...", "noStore": true|false}

HC_STORE="$HOME/.HCUpdates"
STATE_FILE="$HOME/.config/hyprcandy/hc-update-state"
SENTINEL="$HOME/.config/hyprcandy/.hc-update-sentinel"

emit() {
    local has="$1" tip="$2" nostore="${3:-false}"
    # Only quotes get escaped here, so a newline in a tip would split the JSON
    # across lines and the bar's SplitParser would parse the tail alone.
    tip="${tip//$'\n'/ }"
    tip="${tip//\"/\\\"}"
    echo "{\"hasUpdates\":${has},\"tooltip\":\"${tip}\",\"noStore\":${nostore}}"
}

pending_before=0
[ -f "$STATE_FILE" ] && pending_before=1

saved_tip() {
    local t=""
    [ -f "$STATE_FILE" ] && t=$(head -n1 "$STATE_FILE" 2>/dev/null)
    [ -z "$t" ] && t="HC+ files changed — 󰇚 to sync."
    printf '%s' "$t"
}

write_state() {
    mkdir -p "$(dirname "$STATE_FILE")" 2>/dev/null
    printf '%s\n' "$1" > "$STATE_FILE" 2>/dev/null
}

# ── Single flight ─────────────────────────────────────────────────────────────
# Two probes pulling the same repo at once make git fight over index.lock, and
# the loser's "Unable to create ... lock" is exactly the kind of failure that
# used to be reported as "up to date". The singleton now serialises the scans, so
# this only has to cover a second Quickshell instance or a manual run; if the
# lock is held we print nothing and let the holder's verdict stand.
LOCK="${TMPDIR:-/tmp}/hyprcandy-hc-check.lock"
if command -v flock >/dev/null 2>&1 && touch "$LOCK" 2>/dev/null; then
    exec 9>"$LOCK" || exit 0
    flock -n 9 || exit 0
fi

# ── Store absent or not a git repo → needs setup (the apply chain clones it) ───
if [ ! -d "$HC_STORE" ] || [ ! -d "$HC_STORE/.git" ]; then
    tip="HC+ store not found — 󰇚 to set up and sync dotfiles."
    write_state "$tip"
    emit "true" "$tip" "true"
    exit 0
fi

# ── An apply is in flight: don't move the store out from under Candy_Update.sh ─
# Bounded by age on purpose. Honouring the sentinel forever would re-create the
# bug above — a crashed apply leaves the file behind and detection stops again —
# and a real run is minutes, not hours.
if [ -n "$(find "$SENTINEL" -mmin -120 -print -quit 2>/dev/null)" ]; then
    emit "true" "$(saved_tip)" "false"
    exit 0
fi

# ── Pull, then decide ─────────────────────────────────────────────────────────
# Detection compares HEAD before/after instead of grepping git's English "Already
# up to date" (locale-coupled, and it also matches nothing on a real fast-forward
# that prints a diffstat). GIT_TERMINAL_PROMPT=0 matters most: there is no tty
# under Quickshell, so a credential prompt would hang until the bar's 15-minute
# watchdog, and sysChecking/hcChecking gate every button in the popup meanwhile.
export GIT_TERMINAL_PROMPT=0 LC_ALL=C
TMO="${HC_PULL_TIMEOUT:-120}"
old_head=$(git -C "$HC_STORE" rev-parse HEAD 2>/dev/null)
pull_out=$(timeout "$TMO" git -C "$HC_STORE" pull --ff-only 2>&1); pull_exit=$?
new_head=$(git -C "$HC_STORE" rev-parse HEAD 2>/dev/null)

changed=0
if [ -n "$old_head" ] && [ -n "$new_head" ] && [ "$old_head" != "$new_head" ]; then
    changed=1
elif [ $pull_exit -ne 0 ] || [ -z "$new_head" ]; then
    # Diverged history, an upstream force-push, a stale index.lock, an
    # unreachable host: ask the remote rather than reporting "up to date" or
    # hiding a pending update.
    if timeout "$TMO" git -C "$HC_STORE" fetch --quiet 2>/dev/null; then
        remote_head=$(git -C "$HC_STORE" rev-parse '@{u}' 2>/dev/null)
        [ -n "$remote_head" ] && [ "$remote_head" != "$new_head" ] && changed=1
    elif [ "$pending_before" -eq 1 ]; then
        # Network/remote failure is not evidence that the home tree is synced.
        emit "true" "$(saved_tip)" "false"
        exit 0
    else
        emit "false" "HC+ check failed: ${pull_out//$'\n'/ }" "false"
        exit 0
    fi
fi

if [ "$changed" -eq 1 ]; then
    # New commits landed in the store — mark it so the button stays visible
    # until the apply chain clears the state.
    n=$(git -C "$HC_STORE" rev-list --count "${old_head}..${new_head}" 2>/dev/null)
    if [ -n "$n" ] && [ "$n" -gt 0 ] 2>/dev/null; then
        tip="HC+ files changed (${n} commit$([ "$n" -gt 1 ] && echo s)) — 󰇚 to sync."
    else
        tip="HC+ files changed — 󰇚 to sync."
    fi
    write_state "$tip"
    # Notify on the transition only, or the hourly poll would repeat the same
    # toast for every hour the update sits unapplied.
    if [ "$pending_before" -eq 0 ] && command -v notify-send >/dev/null 2>&1; then
        notify-send " HC+ Updates" "New updates available" >/dev/null 2>&1 || true
    fi
    emit "true" "$tip" "false"
    exit 0
fi

if [ "$pending_before" -eq 1 ]; then
    emit "true" "$(saved_tip)" "false"
    exit 0
fi

emit "false" "HyprCandy Plus is up to date" "false"
