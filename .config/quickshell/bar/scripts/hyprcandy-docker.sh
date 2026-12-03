#!/usr/bin/env bash
# ── hyprcandy-docker.sh ────────────────────────────────────────────────────────
# Controls the SearXNG Docker container for the HyprCandy launcher web-search tab.
# Designed to be invoked by GJS via GLib async subprocess and permitted via sudoers.
# `start` is the user's own request (it may pull the image); `autostart` is the
# perpetual one the bar runs at launch and on every link coming up (never pulls).

set -e

# Self-elevation via passwordless sudo if not already root
if [ "$EUID" -ne 0 ] && [ -z "$_HYPRCANDY_DOCKER_NO_SUDO" ]; then
    export _HYPRCANDY_DOCKER_NO_SUDO=1
    if sudo -nl "$0" >/dev/null 2>&1; then
        exec sudo -n "$0" "$@"
    fi
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ACTION="${1:-status}"
CONTAINER_NAME="hyprcandy-searxng"
IMAGE_REF="searxng/searxng:latest"

# Helper to check if docker daemon is responding
ensure_docker_daemon() {
    if ! systemctl is-active docker >/dev/null 2>&1; then
        systemctl start docker 2>/dev/null || true
    fi

    # Wait briefly for docker socket
    local waited=0
    while [ $waited -lt 10 ]; do
        if docker info >/dev/null 2>&1; then
            break
        fi
        sleep 0.5
        waited=$((waited + 1))
    done

    # If running as root, ensure non-root users in 'docker' group can communicate
    if [ -S /var/run/docker.sock ]; then
        chmod 660 /var/run/docker.sock 2>/dev/null || true
        chgrp docker /var/run/docker.sock 2>/dev/null || true
    fi
}

# Fix overlay-on-overlay issue (live ISO cowspace or CachyOS BTRFS snapshot boot)
ensure_storage_driver_ready() {
    if [ "$EUID" -ne 0 ]; then
        return 0
    fi

    local root_fs
    root_fs=$(df -T / 2>/dev/null | awk 'NR==2 {print $2}')

    if [ "$root_fs" = "overlay" ]; then
        # Live ISO: /var/lib/docker and /var/cache/docker both sit on overlayfs,
        # which makes docker's overlay2 driver fail with EINVAL. Use tmpfs + vfs.
        local restart_needed=0
        mkdir -p /run/docker-data /etc/docker
        if [ ! -f /etc/docker/daemon.json ] || ! grep -q '"vfs"' /etc/docker/daemon.json 2>/dev/null; then
            cat > /etc/docker/daemon.json << 'EOF'
{
  "storage-driver": "vfs",
  "data-root": "/run/docker-data"
}
EOF
            restart_needed=1
        fi
        if [ "$restart_needed" -eq 1 ]; then
            systemctl restart docker 2>/dev/null || true
            sleep 1
        fi
        return 0
    fi

    # Installed system (btrfs/ext4): only fall back to /var/cache/docker if
    # docker itself fails or busybox (when already cached) fails to run.
    local test_failed=0
    if ! docker info >/dev/null 2>&1; then
        test_failed=1
    elif docker image inspect busybox >/dev/null 2>&1 && ! docker run --rm --net=none busybox true >/dev/null 2>&1; then
        test_failed=1
    fi

    if [ "$test_failed" -eq 1 ]; then
        # Use /var/cache which resides on persistent BTRFS mount (@cache) even during snapshot boot
        local restart_needed=0
        mkdir -p /var/cache/docker /var/cache/containerd /etc/docker /etc/containerd

        if [ ! -f /etc/docker/daemon.json ] || ! grep -q "/var/cache/docker" /etc/docker/daemon.json 2>/dev/null; then
            cat > /etc/docker/daemon.json << 'EOF'
{
  "data-root": "/var/cache/docker"
}
EOF
            restart_needed=1
        fi

        if [ ! -f /etc/containerd/config.toml ] || ! grep -q "/var/cache/containerd" /etc/containerd/config.toml 2>/dev/null; then
            cat > /etc/containerd/config.toml << 'EOF'
version = 2
root = "/var/cache/containerd"
state = "/run/containerd"
EOF
            systemctl restart containerd 2>/dev/null || true
            restart_needed=1
        fi

        if [ "$restart_needed" -eq 1 ]; then
            systemctl restart docker 2>/dev/null || true
            sleep 1
        fi
    fi
}

ensure_settings_file() {
    mkdir -p "$SCRIPT_DIR/searxng-settings"
    local settings_file="$SCRIPT_DIR/searxng-settings/settings.yml"
    # Per-install random SearXNG secret. It used to be a committed constant,
    # which let anyone reproduce the instance's CSRF/signing key straight from
    # the public repo. The file lives under the user's home and is bind-mounted
    # into the container (which reads it as root), so owner-only perms are safe.
    local secret
    secret="$(head -c 32 /dev/urandom | od -An -tx1 | tr -d ' \n')"
    if [ ! -f "$settings_file" ]; then
        cat > "$settings_file" << EOF
use_default_settings: true

general:
  debug: false
  instance_name: "HyprCandy SearXNG"

server:
  port: 8080
  bind_address: "0.0.0.0"
  secret_key: "$secret"
  limiter: false
  image_proxy: true

search:
  safe_search: 0
  formats:
    - html
    - json
EOF
    elif grep -q "hyprcandy-permanent-local-secret-key" "$settings_file"; then
        # Rotate any install still carrying the old shipped default.
        sed -i "s/hyprcandy-permanent-local-secret-key-3f98a21b44c8/$secret/" "$settings_file"
    fi
    chmod 700 "$SCRIPT_DIR/searxng-settings" 2>/dev/null || true
    chmod 600 "$settings_file" 2>/dev/null || true
}

# Make the image available locally. $1 = "pull" allows the registry as a last resort;
# without it this uses only what the install already has (the prepackaged tar or an
# image pulled earlier) and returns non-zero when neither is there. The perpetual
# `autostart` path calls it without "pull", so starting the bar can never turn into a
# registry download nobody asked for.
load_image() {
    docker image inspect "$IMAGE_REF" >/dev/null 2>&1 && return 0
    if [ -f /usr/local/share/hyprcandy/searxng-image.tar.zst ]; then
        zstd -dc /usr/local/share/hyprcandy/searxng-image.tar.zst | docker load >/dev/null 2>&1 || true
        docker image inspect "$IMAGE_REF" >/dev/null 2>&1 && return 0
    fi
    if [ "${1:-}" = "pull" ]; then
        docker pull "$IMAGE_REF" >/dev/null 2>&1 || true
    fi
    docker image inspect "$IMAGE_REF" >/dev/null 2>&1
}

# (Re)create the container with the current mount configuration and wait until it
# runs. Exits the script the way the case blocks that used this inline did.
run_container() {
    # Ensure container uses latest mount configuration
    docker rm -f "$CONTAINER_NAME" >/dev/null 2>&1 || true

    # Launch fresh SearXNG container. The secret comes from the
    # per-install settings.yml (bind-mounted below); no committed constant.
    docker run -d \
        --name "$CONTAINER_NAME" \
        -p 127.0.0.1:8080:8080 \
        -v "$SCRIPT_DIR/searxng-settings:/etc/searxng:rw" \
        --restart unless-stopped \
        "$IMAGE_REF" >/dev/null 2>&1 || true

    # Verify it reaches running status
    for _ in {1..30}; do
        if docker ps -q --filter name="$CONTAINER_NAME" --filter status=running 2>/dev/null | grep -q .; then
            echo "running"
            exit 0
        fi
        sleep 0.5
    done

    echo "failed"
    exit 1
}

case "$ACTION" in
    status)
        if docker ps -q --filter name="$CONTAINER_NAME" --filter status=running 2>/dev/null | grep -q .; then
            echo "running"
            exit 0
        else
            echo "stopped"
            exit 1
        fi
        ;;

    start)
        ensure_docker_daemon
        ensure_storage_driver_ready
        ensure_settings_file

        # Check if container is already running
        if docker ps -q --filter name="$CONTAINER_NAME" --filter status=running 2>/dev/null | grep -q .; then
            echo "already_running"
            exit 0
        fi

        # Load prepackaged image if present, otherwise pull on first run
        if ! load_image pull; then
            echo "no_image"
            exit 1
        fi

        run_container
        ;;

    # The perpetual path the bar runs once per session (and again whenever a link
    # comes back): SearXNG is simply there while the bar runs, instead of being
    # started and stopped by the web-search tab's ON/OFF toggle. Idempotent exactly
    # like `start` - the container has a fixed name and a running one is reported as
    # already_running - so a bar restart re-attaches to the same container rather than
    # needing a teardown first, which is why nothing has to stop it on exit. The one
    # difference: it never pulls. No image installed means the user has not opted into
    # SearXNG, and that is reported as success, not as a failure to retry forever.
    autostart)
        ensure_docker_daemon
        ensure_storage_driver_ready
        ensure_settings_file

        if docker ps -q --filter name="$CONTAINER_NAME" --filter status=running 2>/dev/null | grep -q .; then
            echo "already_running"
            exit 0
        fi

        if ! load_image; then
            echo "no_image"
            exit 0
        fi

        run_container
        ;;

    stop)
        docker stop -t 2 "$CONTAINER_NAME" >/dev/null 2>&1 || true
        echo "stopped"
        exit 0
        ;;

    restart)
        "$0" stop
        sleep 1
        "$0" start
        ;;

    setup)
        ensure_docker_daemon
        ensure_storage_driver_ready
        ensure_settings_file
        echo "setup_complete"
        exit 0
        ;;

    *)
        echo "Usage: $0 {status|start|autostart|stop|restart|setup}"
        exit 1
        ;;
esac
