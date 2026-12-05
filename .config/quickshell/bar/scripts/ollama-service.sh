#!/usr/bin/env bash
set -e

ACTION="${1:-status}"

# The port the daemon has to answer on. runtime_server.py passes the host from the user's AI settings;
# without it, ollama's own default. The probe, the freeing and the wait all have to talk about the port
# the UI is about to call - otherwise this script clears a port nothing is on and never sees the one
# that is.
PORT="${OLLAMA_PORT:-}"
if [ -z "$PORT" ] && [ -n "${OLLAMA_HOST:-}" ]; then
    PORT=$(printf '%s' "$OLLAMA_HOST" | sed -n 's|.*[/:]\([0-9][0-9]*\).*|\1|p' | head -1)
fi
[ -n "$PORT" ] || PORT=11434
ADDR=127.0.0.1
LOG="$HOME/.local/share/hyprcandy/ollama.log"

# stdout carries exactly one status word (active|inactive|failed): Agents/local_runtime/runtime_server.py
# returns it as the API's "status" field and the ModelManager polls it. Anything that explains a
# decision goes to stderr, which the same endpoint hands back as "error".
note() { printf 'ollama-service: %s\n' "$*" >&2; }

# $1 is how long to wait for an answer. A daemon that is up but loading a model replies slowly, and
# killing that would throw away a working inference session - so the callers that are about to kill
# something probe with patience, and plain status checks stay quick.
is_running() {
    curl -s --noproxy '*' --connect-timeout 1 --max-time "${1:-2}" \
        "http://${ADDR}:${PORT}/api/version" >/dev/null 2>&1
}

# Is anything listening? Deliberately independent of who owns it: unprivileged ss names only same-uid
# sockets, so "no pid" does not mean "no listener", and those two cases are handled differently below.
port_busy() {
    [ -n "$(ss -ltn "sport = :$PORT" 2>/dev/null | tail -n +2)" ]
}

# The ollama processes holding this port that this user is allowed to signal.
own_ollama_pids() {
    local pid user cmd
    for pid in $(ss -ltnp "sport = :$PORT" 2>/dev/null |
                 sed -n 's/.*pid=\([0-9][0-9]*\).*/\1/p' | sort -u); do
        read -r user cmd < <(ps -o user=,comm= -p "$pid" 2>/dev/null) || continue
        [ "$cmd" = "ollama" ] || continue
        printf '%s\n' "$pid"
    done
}

# Free $PORT the way a desktop session can: TERM then KILL on a stale serve this user owns, and for a
# listener it does not - the packaged system unit runs as user "ollama", which is exactly what made a
# reboot look like the only cure - go through systemctl using the sudoers drop-in HyprCandy already
# ships (ISO/profile/airootfs/usr/local/lib/hyprcandy/sudoers.template: NOPASSWD /usr/bin/systemctl
# stop ollama, mirrored by install.sh). A process that is not ollama is never touched. Returns 0 once
# the port is free, or once the thing holding it turns out to be a healthy slow daemon.
free_port() {
    local pid i
    port_busy || return 0
    if is_running 6; then
        note "port $PORT answered on a longer probe - keeping that daemon"
        return 0
    fi
    for pid in $(own_ollama_pids); do
        note "stale ollama serve (pid $pid) holds :$PORT - terminating it"
        kill "$pid" 2>/dev/null || true
    done
    for i in 1 2 3 4 5 6 7 8 9 10 11 12; do port_busy || return 0; sleep 0.25; done
    for pid in $(own_ollama_pids); do
        note "pid $pid ignored SIGTERM - SIGKILL"
        kill -9 "$pid" 2>/dev/null || true
    done
    for i in 1 2 3 4; do port_busy || return 0; sleep 0.25; done
    if port_busy && systemctl list-unit-files 'ollama.service' --no-legend 2>/dev/null | grep -q .; then
        note "port $PORT is held by the system ollama unit - stopping it"
        sudo -n systemctl stop ollama 2>/dev/null ||
            note "that needs a password: sudo systemctl stop ollama"
        for i in 1 2 3 4 5 6 7 8; do port_busy || return 0; sleep 0.25; done
    fi
    ! port_busy
}

case "$ACTION" in
    status)
        if is_running; then
            echo "active"
        else
            echo "inactive"
        fi
        ;;
    start)
        if is_running; then
            echo "active"
            exit 0
        fi

        # Free the port BEFORE anything is started. Both start routes below fail identically while
        # something dead-but-listening holds 11434, and the listener is usually not this user's
        # process, so the failure used to read as "needs a reboot".
        free_port || true
        if is_running 6; then
            echo "active"
            exit 0
        fi

        # "Whichever is already present", in the order this session can reach. The ollama package
        # ships no user unit (only /usr/lib/systemd/system/ollama.service, as User=ollama with
        # OLLAMA_MODELS=/var/lib/ollama), so the --user start is here for machines that define one
        # and must not be assumed; the serve owned by this user stays the fallback because it is
        # what makes the models in $HOME visible to the agent.
        if systemctl --user list-unit-files 'ollama.service' --no-legend 2>/dev/null | grep -q .; then
            systemctl --user start ollama 2>/dev/null || true
            if is_running 5; then
                echo "active"
                exit 0
            fi
        fi
        if port_busy && ! is_running; then
            note "port $PORT is still held by a process this session may not signal - not starting a serve that cannot bind"
            echo "failed"
            exit 1
        fi
        OLLAMA_BIN="$(command -v ollama || true)"
        [ -n "$OLLAMA_BIN" ] || { echo "failed"; exit 1; }
        mkdir -p "$(dirname "$LOG")"
        setsid "$OLLAMA_BIN" serve </dev/null >"$LOG" 2>&1 &
        for i in {1..50}; do
            if is_running; then
                echo "active"
                exit 0
            fi
            sleep 0.2
        done
        # A bare "failed" tells the user nothing. This is where ollama's own reason is - GPU init, an
        # unbindable port, a bad OLLAMA_MODELS - so it leaves on stderr and the API returns it as
        # "error" instead of vanishing into a log file nobody opens.
        note "ollama did not answer on $PORT within 5 s. Last lines of $LOG:"
        tail -n 8 "$LOG" 2>/dev/null | sed 's/^/    /' >&2 || true
        echo "failed"
        exit 1
        ;;
    stop)
        systemctl --user stop ollama 2>/dev/null || true
        sudo -n systemctl stop ollama 2>/dev/null || true
        pkill -x ollama 2>/dev/null || true
        pkill -f "ollama serve" 2>/dev/null || true
        echo "inactive"
        ;;
    toggle)
        if is_running; then
            "$0" stop
        else
            "$0" start
        fi
        ;;
    *)
        echo "Usage: $0 {status|start|stop|toggle}"
        exit 1
        ;;
esac
