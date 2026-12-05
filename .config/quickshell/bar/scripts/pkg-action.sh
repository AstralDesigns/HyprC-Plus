#!/usr/bin/env bash
# ── pkg-action.sh ────────────────────────────────────────────────────────────
# Privileged package transaction runner for the launcher Packages tab.
# Spawned by scripts/pkg-priv-run.sh, which puts it on a real PTY with one shared
# sudo ticket already open, so the transaction streams inline without ever asking
# again: the helper reuses that ticket, HC_NONINTERACTIVE=1 turns into
# --noconfirm/--skipreview so there is no review screen to answer, and any output
# (including an unexpected question) is shown in the log instead of hanging blind.
# Run straight from a terminal it still works - it just elevates per call.
#
#   pkg-action.sh <install|uninstall|update> <group>...
#   group = native:a,b | aur:c | flatpak:org.a,org.b
#
# An AUR helper (paru/yay) is the preferred front-end: it covers the native
# repos AND the AUR in a single transaction and self-elevates via sudo, so a
# mixed selection is one prompt instead of a split pacman + paru pair. Flatpak
# always stays user-scoped (running it wholesale under root would target the
# wrong install).
set -u

VERB="${1:-}"
shift || true
if [ -z "$VERB" ]; then
    echo "usage: pkg-action.sh <install|uninstall|update> <group>..." >&2
    exit 2
fi

AUR_HELPER="$(command -v paru || command -v yay || true)"

NATIVE=(); AUR=(); FP=()
for grp in "$@"; do
    case "$grp" in
        native:*)   IFS=',' read -ra _a <<< "${grp#native:}";   NATIVE+=("${_a[@]}") ;;
        aur:*)      IFS=',' read -ra _a <<< "${grp#aur:}";      AUR+=("${_a[@]}") ;;
        flatpak:*)  IFS=',' read -ra _a <<< "${grp#flatpak:}";  FP+=("${_a[@]}") ;;
    esac
done

# pacman-side selection = native + AUR (installed AUR lives in the same local
# DB, so the helper treats both uniformly). Prefer the helper; else pacman+pkexec.
PKGS=( "${NATIVE[@]}" "${AUR[@]}" )
if [ -n "$AUR_HELPER" ]; then
    PKG="$AUR_HELPER"; PRIV=()        # helper self-elevates via sudo
elif [ "$(id -u 2>/dev/null || echo x)" = "0" ]; then
    PKG="pacman"; PRIV=()             # already elevated (defensive: no nesting)
elif [ "${HC_PRIV_TICKET:-0}" = "1" ] && command -v sudo >/dev/null 2>&1 \
        && sudo -n true 2>/dev/null; then
    # Streamed path: pkg-priv-run.sh authenticated on this PTY, so reuse the
    # ticket. `-n` is the guarantee that we never block on an unreadable prompt;
    # if the ticket is somehow gone it fails at once and reports "cancelled".
    PKG="pacman"; PRIV=(sudo -n)
else
    PKG="pacman"; PRIV=(pkexec)       # terminal path: polkit asks for itself
fi

CONFIRM_FLAGS=()
if [ "${HC_NONINTERACTIVE:-0}" = "1" ]; then
    CONFIRM_FLAGS=(--noconfirm)
    # Compare the program name, not the path: `command -v paru` yields
    # /usr/bin/paru, so an equality test against "paru" never matched and the
    # review screen was silently kept after all. yay has no equivalent flag, so
    # anything it still asks is answered from the log's answer row instead.
    case "${PKG##*/}" in
        paru) CONFIRM_FLAGS+=(--skipreview) ;;
    esac
fi

banner() { printf '\n\033[1m==> %s\033[0m\n' "$*"; }

# Overall outcome of the transaction: ok | cancelled | blocked | failed.
# The last non-zero command decides the wording, so a mixed run still reports
# the most informative status. `run <kind> <cmd...>` keeps a command's raw exit
# code out of the messaging; `kind=remove` maps a non-zero exit to "blocked"
# (a reverse-dependency refusal or an answered-no prompt) rather than "failed".
FINAL="ok"
run() {
    local kind="$1"; shift
    "$@"
    local rc=$?
    if [ "$rc" -ne 0 ]; then
        case "$rc" in
            126|127) FINAL="cancelled" ;;                       # auth declined (pkexec/sudo)
            130)     FINAL="cancelled" ;;                       # SIGINT: interrupted
            *)       [ "$kind" = "remove" ] && FINAL="blocked" || FINAL="failed" ;;
        esac
    fi
    return 0
}

case "$VERB" in
    install)
        if [ "${#PKGS[@]}" -gt 0 ]; then
            banner "Installing packages: ${PKGS[*]}"
            run install "${PRIV[@]}" "$PKG" -S --needed "${CONFIRM_FLAGS[@]}" "${PKGS[@]}"
        fi
        if [ "${#FP[@]}" -gt 0 ]; then
            banner "Installing Flatpak apps: ${FP[*]}"
            run install flatpak install -y --noninteractive flathub "${FP[@]}"
        fi
        ;;
    uninstall)
        # Interactive on purpose in terminal; non-interactive when streamed inline.
        if [ "${#PKGS[@]}" -gt 0 ]; then
            banner "Removing packages: ${PKGS[*]}"
            run remove "${PRIV[@]}" "$PKG" -Rns "${CONFIRM_FLAGS[@]}" "${PKGS[@]}"
        fi
        if [ "${#FP[@]}" -gt 0 ]; then
            banner "Removing Flatpak apps: ${FP[*]}"
            run remove flatpak uninstall -y --noninteractive "${FP[@]}"
        fi
        ;;
    update)
        if [ "${#PKGS[@]}" -gt 0 ]; then
            banner "Updating packages: ${PKGS[*]}"
            run update "${PRIV[@]}" "$PKG" -S --needed "${CONFIRM_FLAGS[@]}" "${PKGS[@]}"
        fi
        if [ "${#FP[@]}" -gt 0 ]; then
            banner "Updating Flatpak apps: ${FP[*]}"
            run update flatpak update -y --noninteractive "${FP[@]}"
        fi
        ;;
    *)
        echo "unknown verb: $VERB" >&2
        exit 2
        ;;
esac

case "$FINAL" in
    ok)
        printf '\n\033[1;32m==> Done — transaction complete.\033[0m\n' ;;
    cancelled)
        printf '\n\033[1;33m==> Cancelled — authentication was declined or interrupted. No changes were made.\033[0m\n' ;;
    blocked)
        printf '\n\033[1;33m==> Nothing removed — pacman refused the transaction (a reverse dependency, or you answered no). See the messages above.\033[0m\n' ;;
    failed)
        printf '\n\033[1;31m==> Finished with errors — review the output above.\033[0m\n' ;;
esac

[ "$FINAL" = ok ] && exit 0 || exit 1
