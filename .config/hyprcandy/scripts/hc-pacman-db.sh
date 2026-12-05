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

# A live `pacman -Syu` legitimately holds db.lck; on the slow link this was measured
# on, one 26 MiB transaction took 8m28s of downloading before it aborted. Six hours is
# far past any real transaction and it is how a killed pacman gates the popup for half
# a working day, so the ceiling is now 45 min AND the lock is only believed when a
# process that could own it is actually running (see db_lock_held).
LOCK_MAX_AGE="${HC_PACMAN_DB_LOCK_MAX_AGE:-2700}"          # 45 min
# Test hook: a command whose exit status decides "the lock has an owner". Lets the
# state table be exercised without spawning a real transaction.
LOCK_HELD_CMD="${HC_PACMAN_DB_LOCK_HELD:-}"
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

# Does anything actually own db.lck? pacman removes the lock on SIGINT/SIGTERM but a
# SIGKILL, a power cut or an OOM kill leaves the file behind with no owner, and presence
# alone then reads as "a transaction is running" forever. /proc/<pid>/comm is world
# readable, so this needs no privilege. `checkupdates` runs pacman too - under fakeroot,
# against a copy of the database in $TMPDIR - so a warm scan can make an orphan look
# held; that only ever keeps the previous verdict for at most LOCK_MAX_AGE, and the
# worst case is a button that does nothing because pacman itself refuses a second
# transaction.
db_lock_held() {
    local _p _c _seen=0
    if [ -n "$LOCK_HELD_CMD" ]; then
        $LOCK_HELD_CMD >/dev/null 2>&1
        return $?
    fi
    for _p in /proc/[0-9]*; do
        _c=$(cat "$_p/comm" 2>/dev/null) || continue
        _seen=$((_seen + 1))
        case "$_c" in
            pacman | paru | yay | pamac | pamac-manager | octopi | topgrade) return 0 ;;
        esac
    done
    # An unreadable /proc proves nothing; keep trusting the lock rather than inventing
    # an orphan and sending the user a button that cannot work.
    [ "$_seen" -eq 0 ]
}

# 1. A transaction owns the database. This covers the root first sync's own
#    `pacman -Sy` window, which is the longest part of it.
if [ -e "$DB_LOCK" ] && db_lock_held; then
    lock_age=$(age_of "$DB_LOCK" || true)
    if [ -z "$lock_age" ] || [ "$lock_age" -le "$LOCK_MAX_AGE" ]; then
        [ "${1:-}" = "--explain" ] && printf 'lock=%s age=%s dbs=%s held=1\n' "$DB_LOCK" "${lock_age:-?}" "$dbs" >&2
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
