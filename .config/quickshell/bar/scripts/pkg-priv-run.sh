#!/usr/bin/env bash
# ── pkg-priv-run.sh ──────────────────────────────────────────────────────────
# One password, one transaction, no second prompt.
#
# Why this exists: the launcher Packages tab streams scripts/pkg-action.sh inline
# through a Quickshell Process, and a Process has NO controlling terminal. That one
# detail is the whole bug. sudo caches credentials per tty by default, and sudoers(5)
# is explicit about the fallback: "If no terminal is present, the behavior is the same
# as ppid", where "commands run via sudo with a different parent process ID, for
# example from a shell script, will be authenticated separately". So the ticket that
# the QML command string had just obtained with `sudo -S -v` belonged to that shell,
# and paru - a different process, self-elevating for its own pacman call - got a
# separate record and asked again, into a stdin nobody feeds. The run then died
# *after* the removal had already been applied. Seen from the UI as: password popup,
# the stream asks for a password again, transaction failed.
#
# The fix is to give the transaction a real terminal: util-linux `script` (part of
# base, no new dependency) allocates a PTY and makes it the controlling terminal of
# the whole tree, so sudo stops falling back to per-parent records - every sudo in the
# run, ours and the helper's, matches the one ticket we open up front from the password
# the UI already collected. Running the whole transaction *as root* instead is not an
# option - paru refuses ("can't install AUR package as root") and makepkg refuses
# outright, so the helper has to stay a user process and elevate per call.
#
# Rules this file exists to keep:
#   * the password reaches the PTY'd shell through the environment and is unset before
#     the transaction starts, so pacman, paru and every alpm hook get a clean env.
#     (It used to be exported to the whole tree, where /proc/<pid>/environ shows it.)
#   * it is piped to sudo, never typed into the terminal: a PTY echoes its input
#     straight back into the log the user is watching.
#   * `-p ''` means sudo can never print "[sudo] password for ..." into the stream.
#     A silent transaction that needs no answer is the whole point of the inline view.
#   * a background refresher holds the ticket open for the duration, so a long AUR
#     build cannot outlive sudo's 15-minute timeout and prompt mid-flight.
#   * exit 126 always means "authentication did not happen" - nothing was changed -
#     and the UI turns that into one more password prompt instead of a generic failure.
#
#   usage: pkg-priv-run.sh <install|uninstall|update> <group>...
#          same argv as pkg-action.sh; HC_SUDO_PW carries the password when needed.
#
#   env:   HC_PRIV_SUDO   elevation front-end (default `sudo`) - a test seam, so a
#                         gate can prove both the accepted and the refused path
#                         without touching the real sudo or the system.
#          HC_PRIV_KEEP   ticket refresh interval, s (default 300)
#          HC_PRIV_SUDO_REQUIRED  0 = skip authentication entirely (flatpak-only)
#          HC_ACTION_SH   path to pkg-action.sh
set -u

SELF="${BASH_SOURCE[0]}"
case "$SELF" in
    /*) ;;
    *)  SELF="$(cd "$(dirname "$SELF")" && pwd)/$(basename "$SELF")" ;;
esac
ACTION="${HC_ACTION_SH:-$(dirname "$SELF")/pkg-action.sh}"

if [ "$#" -lt 1 ]; then
    echo "usage: pkg-priv-run.sh <install|uninstall|update> <group>..." >&2
    exit 2
fi
if [ ! -f "$ACTION" ]; then
    echo "pkg-priv-run: transaction script not found at $ACTION" >&2
    exit 2
fi

# ── phase 1: hand the same argv to a PTY ────────────────────────────────────
if [ "${HC_PRIV_PTY:-}" != "1" ]; then
    if ! command -v script >/dev/null 2>&1; then
        # No terminal available. Run it anyway: a cached ticket may already work, and
        # pkg-action.sh falls back to pkexec, which authenticates through polkit and
        # needs no tty. Loudly, because this is the degraded path.
        echo "pkg-priv-run: util-linux 'script' is missing - running without a PTY;"
        echo "             a helper that re-elevates may ask for the password again."
        HC_NONINTERACTIVE=1 exec bash "$ACTION" "$@"
    fi
    # %q keeps each group intact across `script -c <string>`; package names and
    # flatpak ids cannot contain shell metacharacters, but the quoting is free.
    # The typescript goes to the positional file (not -o, which on util-linux 2.42
    # only takes a size), -e propagates the child's exit status, -f flushes every
    # line so the stream stays live instead of arriving in one block at the end.
    inner="$(printf '%q ' "$SELF" "$@")"
    if command -v python3 >/dev/null 2>&1; then
        env HC_PRIV_PTY=1 script -qef -c "bash $inner" /dev/null | python3 -u -c '
import sys
buf = bytearray()
r = sys.stdin.buffer
w = sys.stdout.buffer
while True:
    b = r.read(1)
    if not b:
        if buf:
            w.write(bytes(buf) + b"\n")
            w.flush()
        break
    if b == b"\r":
        nxt = r.peek(1)[:1]
        if nxt == b"\n":
            r.read(1)
            w.write(bytes(buf) + b"\n")
        elif buf:
            w.write(b"\x1e" + bytes(buf) + b"\n")
        w.flush()
        buf.clear()
    elif b == b"\n":
        w.write(bytes(buf) + b"\n")
        w.flush()
        buf.clear()
    else:
        buf.extend(b)
'
        exit "${PIPESTATUS[0]}"
    fi
    exec env HC_PRIV_PTY=1 script -qef -c "bash $inner" /dev/null
fi

# ── phase 2: inside the PTY - authenticate once, then run ───────────────────
# A space-separated value is split on purpose: HC_PRIV_SUDO="doas" etc.
if [ -n "${HC_PRIV_SUDO:-}" ]; then
    read -r -a SUDO <<< "$HC_PRIV_SUDO"
else
    SUDO=(sudo)
fi
KEEP="${HC_PRIV_KEEP:-300}"
pw="${HC_SUDO_PW:-}"
unset HC_SUDO_PW          # not one of the children ever sees it

# Flatpak-only selections need no elevation at all, so they must not cost the user a
# password they have no reason to type. HC_PRIV_SUDO_REQUIRED=0 lets the caller
# override the argv scan.
NEED=0
for a in "$@"; do
    case "$a" in native:*|aur:*) NEED=1 ;; esac
done
[ "${HC_PRIV_SUDO_REQUIRED:-1}" = "0" ] && NEED=0
TICKET=0

if [ "$NEED" = "1" ] && [ "$(id -u 2>/dev/null || echo x)" != "0" ]; then
    if ! "${SUDO[@]}" -n true 2>/dev/null; then
        if [ -z "$pw" ]; then
            echo "==> Needs your password for this transaction - nothing was changed."
            exit 126
        fi
        if ! printf '%s\n' "$pw" | "${SUDO[@]}" -S -p '' -v 2>/dev/null; then
            echo "==> Wrong password - nothing was changed."
            exit 126
        fi
    fi
    # The ticket has to be reusable by the helper's own sudo, not just by us, so probe
    # it from a *separate* child process - a same-process check always passes, because
    # under the no-terminal ppid fallback the record is keyed to this very shell. If the
    # probe fails, the terminal is not shared and the double prompt is back: stop here
    # instead of letting the transaction hang on a prompt nobody can answer, and stop
    # before anything has been changed.
    if ! "${SUDO[@]}" -n true 2>/dev/null \
        || ! bash -c 'priv=("$0" "$@"); "${priv[@]}" -n true >/dev/null 2>&1' "${SUDO[@]}"; then
        echo "==> sudo would ask again mid-transaction (no shared terminal)"
        echo "    Aborted before changing anything."
        exit 126
    fi
    # Detached from both the terminal and the log: it must never compete with the
    # helper for stdin (that would steal an answer) nor print into the stream.
    (
        while :; do
            printf '%s\n' "$pw" | "${SUDO[@]}" -S -p '' -v 2>/dev/null || break
            # 1s ticks rather than one long sleep: if we are killed mid-wait (the UI's
            # Abort button) nothing long-lived survives us.
            for _ in $(seq "$KEEP"); do sleep 1 || break; done
        done
    ) </dev/null >/dev/null 2>&1 &
    keep=$!
    trap 'kill "$keep" 2>/dev/null || true' EXIT HUP INT TERM
    TICKET=1
fi

HC_NONINTERACTIVE=1 HC_PRIV_TICKET="$TICKET" bash "$ACTION" "$@"
FINAL=$?

if [ -n "${keep:-}" ]; then
    kill "$keep" 2>/dev/null || true
    wait "$keep" 2>/dev/null || true
fi
pw=""
exit "$FINAL"
