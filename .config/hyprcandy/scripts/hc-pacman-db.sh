#!/usr/bin/env bash
# HyprCandy pacman database health — read-only, unprivileged, one token on stdout.
#
#   ready    sync dbs present and free            -> do NOT gate the Updates popup
#   locked   a pacman/paru transaction holds the db -> gate ("another transaction")
#   syncing  the root-side first sync is scheduled/running and the dbs are not
#            there yet                                    -> gate ("syncing database")
#   empty    no /var/lib/pacman/sync/*.db at all   -> do NOT gate; offer a manual sync
#
# WHY THIS FILE EXISTS
# The popup used to decide by asking whether *it* could take the sync lock:
#
#   if [ -e /var/lib/pacman/db.lck ] || ! flock -n /run/hyprcandy-pacman-sync.lock true; then gate
#
# /run is 0755 root:root, so a normal user cannot even open that lock file:
# flock exits 66 with "cannot open lock file … Permission denied" (measured:
# rc=66 on a healthy host where the file did not exist). The `! flock` half was
# therefore true on every machine, forever, and the popup gated healthy desktops
# — the opposite of "first db sync only". An unprivileged helper can never
# observe a lock it is not allowed to touch, so the state is read from the three
# things a normal user CAN see:
#
#   /var/lib/pacman/sync/*.db   (0755 dir — listable by anyone)
#   /var/lib/pacman/db.lck      (presence + age)
#   /run/hyprcandy-pacman-sync.state   written 0644 by the root side, same
#                            pattern the hotspot toggle already uses
#                            (/run/hyprcandy-hotspot.state)
#
# FAIL-OPEN IS LOAD-BEARING: this feeds a gate. Anything it cannot prove
# (unreadable dir, missing sentinel, stale lock) resolves to the least
# restrictive state it can still justify, and it always exits 0. A diagnostic
# that can hang or die must never be able to lock the user out of their updates.
#
# Paths and thresholds are env-overridable so the state table is testable
# without touching the real system (see ISO/.qtest/hc-pacman-db-proof.sh).
set -u

DB_DIR="${HC_PACMAN_DB_DIR:-/var/lib/pacman/sync}"
DB_LOCK="${HC_PACMAN_DB_LOCK:-/var/lib/pacman/db.lck}"
STATE="${HC_PACMAN_SYNC_STATE:-/run/hyprcandy-pacman-sync.state}"

# A live `pacman -Syu` legitimately holds db.lck for tens of minutes; only an
# orphan (SIGKILL'd pacman leaves the file behind) should ever look this old.
# Past that it is treated as absent, so a crash cannot gate the popup forever.
LOCK_MAX_AGE="${HC_PACMAN_DB_LOCK_MAX_AGE:-21600}"        # 6 h
# The root side rewrites the sentinel at every state change, so a fresh
# scheduled/running means it is alive. Past this window it died mid-sync without
# writing a terminal state -> stop trusting it and fall through to the db check.
STATE_MAX_AGE="${HC_PACMAN_SYNC_STATE_MAX_AGE:-300}"      # 5 min

now=$(date +%s 2>/dev/null) || { echo ready; exit 0; }

age_of() { # age_of <path> -> seconds, or nothing when unreadable
    local m
    m=$(stat -c %Y -- "$1" 2>/dev/null) || return 1
    case "$m" in ('' | *[!0-9]*) return 1 ;; esac
    [ "$m" -le "$now" ] || return 1
    echo $((now - m))
}

dbs=0
for _db in "$DB_DIR"/*.db; do
    [ -e "$_db" ] && dbs=$((dbs + 1))
done

# 1. A transaction owns the database. This covers the root first sync's own
#    `pacman -Sy` window, which is the longest part of it.
if [ -e "$DB_LOCK" ]; then
    lock_age=$(age_of "$DB_LOCK" || true)
    if [ -z "$lock_age" ] || [ "$lock_age" -le "$LOCK_MAX_AGE" ]; then
        [ "${1:-}" = "--explain" ] && printf 'lock=%s age=%s dbs=%s\n' "$DB_LOCK" "${lock_age:-?}" "$dbs" >&2
        echo locked
        exit 0
    fi
fi

# 2. The root-side first sync announced itself and has not produced databases
#    yet. If dbs already exist the announcement is irrelevant — never gate a
#    host that is demonstrably usable.
if [ -r "$STATE" ] && [ "$dbs" -eq 0 ]; then
    # First field only: the root side writes "<token> <reason>" (e.g.
    # "scheduled dispatcher", "running start"). Stripping all whitespace used to
    # glue the reason onto the token and the case never matched, so a genuinely
    # syncing fresh host read as "empty".
    st=$(head -n 1 -- "$STATE" 2>/dev/null)
    st=${st%%[[:space:]]*}
    st_age=$(age_of "$STATE" || true)
    [ "${1:-}" = "--explain" ] && printf 'state=%s age=%s dbs=%s\n' "${st:-?}" "${st_age:-?}" "$dbs" >&2
    case "$st" in
        scheduled | running)
            if [ -z "$st_age" ] || [ "$st_age" -le "$STATE_MAX_AGE" ]; then
                echo syncing
                exit 0
            fi
            ;;
    esac
fi

[ "${1:-}" = "--explain" ] && printf 'dbs=%s dir=%s\n' "$dbs" "$DB_DIR" >&2
if [ "$dbs" -gt 0 ]; then echo ready; else echo empty; fi
