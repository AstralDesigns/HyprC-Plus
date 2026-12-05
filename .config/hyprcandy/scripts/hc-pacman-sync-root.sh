#!/usr/bin/env bash
# HyprCandy pacman database sync — the root half of the Updates popup gate.
#
# ONE implementation, TWO callers:
#   * ISO  /etc/NetworkManager/dispatcher.d/90-hyprcandy-pacman-sync, on the first
#          network connection of a fresh desktop (installed systems ship with no
#          /var/lib/pacman/sync at all — measured against the shipped
#          cachyos-desktop-*-airootfs.sfs, which has var/lib/pacman/local but no
#          var/lib/pacman/sync).
#   * bar  UpdatesPopup's "Sync package database" button, via pkexec-wrapper /
#          pkexec / sudo -n, for the case the dispatcher could not handle
#          (unreachable mirrors, offline first boot, plain dotfile install).
#
# It publishes /run/hyprcandy-pacman-sync.state (0644) so the bar — which is NOT
# allowed to write or even open anything in /run — can tell scheduled / running /
# done / failed apart. hc-pacman-db.sh is the reader; keep the two token lists in
# sync. Same world-readable-`/run`-file pattern as /run/hyprcandy-hotspot.state.
#
# The keyring half is deliberately a no-op on an image that was baked correctly:
# customize_airootfs.sh bakes it and system-setup.sh §0c heals it before the DM,
# and both gate on key COUNT rather than on a filename, because pacman-key
# pre-creates an empty pubring.gpg (see the long comment in system-setup.sh §0c).
# This script reuses that same count test and nothing else.
#
# This script does NOT rank mirrors. That is a deliberate house rule, not an
# oversight: mirror ranking belongs to the Calamares install step and to
# cachyos-rate-mirrors.timer (system-setup.sh documents why a per-boot kick was
# deleted). A failed sync here reports "network" and leaves; the user's fix is
# CachyOS Hello's rank button or the timer, not a second ranker.
set -u

STATE="${HC_PACMAN_SYNC_STATE:-/run/hyprcandy-pacman-sync.state}"
LOCK="${HC_PACMAN_SYNC_LOCK:-/run/hyprcandy-pacman-sync.lock}"
DB_DIR="${HC_PACMAN_DB_DIR:-/var/lib/pacman/sync}"
DB_LOCK="${HC_PACMAN_DB_LOCK:-/var/lib/pacman/db.lck}"
GNUPG_DIR="${HC_PACMAN_GNUPG_DIR:-/etc/pacman.d/gnupg}"
RESOLV="${HC_PACMAN_RESOLV:-/etc/resolv.conf}"
DNS_WAIT_TRIES="${HC_PACMAN_DNS_WAIT_TRIES:-15}"          # x2s = 30s ceiling
LOG_TAG="${HC_PACMAN_SYNC_LOG_TAG:-hyprcandy-pacman-sync}"

say() { printf '%s: %s\n' "$LOG_TAG" "$*"; }

publish() { # publish <token> [reason]
    local tmp="${STATE}.tmp.$$"
    # umask matters: the bar reads this file as a normal user.
    (
        umask 022
        printf '%s %s\n' "$1" "${2:-}" >"$tmp" 2>/dev/null && mv -f "$tmp" "$STATE" 2>/dev/null
    ) || rm -f "$tmp" 2>/dev/null
}

db_count() {
    local n=0 _d
    for _d in "$DB_DIR"/*.db; do [ -e "$_d" ] && n=$((n + 1)); done
    echo "$n"
}

# Already done, or already running: never fight a live transaction, and never
# re-sync a healthy database just because the popup was clicked.
# The publish is not optional. The dispatcher writes `scheduled dispatcher` before it
# spawns this, and it only spawns when no db.lck existed - so reaching this branch means
# a transaction started in the gap. Exiting silently left that announcement standing
# with no databases and no terminal state behind it, which is the one shape
# hc-pacman-db.sh reads as "syncing": the popup sat gated on a transaction that was not
# ours and would not have been affected by our leaving. `running held` is the honest
# token - whoever holds the lock is about to produce the databases - and it is the same
# token the flock-lost branch below already publishes, so the reader's state table does
# not grow.
if [ -e "$DB_LOCK" ]; then
    publish running held
    say "a pacman transaction holds $DB_LOCK — leaving the database alone"
    exit 0
fi
# flock is only a mutex against a second copy of this script; /run/hyprcandy-pacman-sync.lock
# lives in a root-only-writable directory, so exactly one of the two branches below is
# reachable for a given caller and losing must not look like a failure.
if command -v flock >/dev/null 2>&1; then
    if ! { exec 9>"$LOCK"; } 2>/dev/null; then
        say "cannot create $LOCK — running unguarded"
    elif ! flock -n 9; then
        # Refresh, so a long legitimate sync cannot age out of the reader's window
        # and get misreported as "nothing is running".
        publish running held
        exit 0
    fi
else
    say "flock is missing; running unguarded"
fi

if [ "$(db_count)" -gt 0 ] && [ "${1:-}" != "--force" ]; then
    publish done present
    say "$(db_count) sync database(s) already present — nothing to do"
    exit 0
fi

publish running start

# NetworkManager fires "up" as soon as the link is up, which is not yet when a
# resolver is usable, and the old dispatcher papered over it with a flat `sleep 2`.
# Wait — bounded — for an actual nameserver line instead: system-setup.sh §0d is the
# thing that heals /etc/resolv.conf, and it runs before the display manager, so on a
# correctly built image this loop exits on the first iteration. This is a wait, not a
# fix: it never writes resolv.conf and never touches mirror ranking.
for _i in $(seq 1 "$DNS_WAIT_TRIES"); do
    grep -qE '^[[:space:]]*nameserver' "$RESOLV" 2>/dev/null && break
    sleep 2
done

# Keyring: gate on state, never on a filename (see header).
if command -v gpg >/dev/null 2>&1; then
    keys=$(gpg --homedir "$GNUPG_DIR" --no-autostart --batch --with-colons --list-keys 2>/dev/null | grep -c '^pub:' || true)
    if [ "${keys:-0}" -lt 10 ] && command -v pacman-key >/dev/null 2>&1; then
        say "keyring holds ${keys:-0} public key(s) — re-initialising"
        pacman-key --init >/dev/null 2>&1 || true
        pacman-key --populate >/dev/null 2>&1 || true
    fi
fi

# gpg leaves a control socket plus root-only modes behind in /etc/pacman.d/gnupg;
# checkupdates/paru run libalpm AS THE USER and report "Public keyring not found"
# rather than "permission denied" when they cannot read it. Normalise the public
# material after every pass. This list is the union of system-setup.sh §0c's three
# files and the two extra ones the dispatcher used to chmod, so moving the body here
# cannot make a keyring less readable than the version that shipped.
if [ -d "$GNUPG_DIR" ]; then
    find "$GNUPG_DIR" -type s -delete 2>/dev/null || true
    chmod 755 "$GNUPG_DIR" 2>/dev/null || true
    for _pub in pubring.gpg pubring.kbx trustdb.gpg tofu.db gpg.conf dirmngr.conf; do
        [ -f "$GNUPG_DIR/$_pub" ] && chmod 644 "$GNUPG_DIR/$_pub" 2>/dev/null || true
    done
fi

say "refreshing sync databases"
if pacman -Sy --noconfirm >/dev/null 2>&1; then
    n=$(db_count)
    if [ "$n" -gt 0 ]; then
        publish done "ok:$n"
        say "$n sync database(s) ready"
        rc=0
    else
        publish failed "network:no-db"
        say "pacman -Sy succeeded but produced no database — reporting empty"
        rc=1
    fi
else
    n=$(db_count)
    if [ "$n" -gt 0 ]; then
        publish partial "ok:$n"
        say "pacman -Sy failed but $n database(s) are usable"
        rc=0
    else
        publish failed network
        say "pacman -Sy failed and no database exists (mirrors unreachable, or no resolver yet)"
        rc=1
    fi
fi

# checkupdates caches its own db copy under $TMPDIR. A scan that ran while the
# database was empty (or while the keyring was unreadable) leaves a poisoned
# cache behind, which is why the bar kept showing 0 after a successful sync.
rm -rf /tmp/checkup-db-* 2>/dev/null || true
if command -v checkupdates >/dev/null 2>&1; then
    for rt in /run/user/*; do
        uid="${rt##*/}"
        [ "$uid" -ge 1000 ] 2>/dev/null || continue
        uhome=$(getent passwd "$uid" | cut -d: -f6)
        [ -n "$uhome" ] && [ -d "$uhome" ] || continue
        runuser -u "#$uid" -- env HOME="$uhome" checkupdates >/dev/null 2>&1 || true
    done
fi

exit "$rc"
