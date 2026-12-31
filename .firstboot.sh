#!/usr/bin/env bash
# HyprCandy ISO first-login setup — runs once, before the graphical session.
# Everything heavy (packages, shell configs, wallpapers, agent-app dist) is
# baked into the ISO; this only links dotfiles and enables user services.
set -Eeuo pipefail

# -E (errtrace) is load-bearing for functions and ( ... ) subshells; the file has none today, so
# what the trap adds over bash's own message is the SCOPE: "everything after this line did not
# happen", which a bare `line 143: ... command not found` never says. Silent non-zero exits
# (stow, grep, systemctl returning 1 with no stderr) print nothing at all without it.
#
# This unit runs as the USER, Before=graphical-session.target, and it is what stows the dotfiles,
# sets the script exec bits, enables theme/cursor/background watchers, seeds the GTK icon theme
# into dconf, drops the live-only Calamares pin, removes the SDDM autologin drop-in on installs,
# strips the ISO block from custom.lua, adds the flathub remote and sets up hcproxy. Without a
# named line, an early failure looks identical to a configured desktop: the bar comes up from the
# baked /etc/skel copies, and the missing watchers, un-stripped installer pin, dead hcproxy and
# uncleaned custom.lua are only discoverable by hand. The sentinel at the bottom is therefore also
# the retry switch: `firstboot-done` is not written, so the next login runs the whole pass again.
# Read it with: journalctl --user -b -u hyprcandy-firstboot.service
trap 'echo "HyprCandy ERROR: .firstboot.sh failed at line $LINENO - every later step was skipped and firstboot will retry next login"' ERR

HC="$HOME/.hyprcandy"
STATE="$HOME/.local/state/hyprcandy"
mkdir -p "$STATE"

# 1. Drop the skel-seeded real copy of the firstboot unit so stow can symlink
#    the repo-managed one (identical content).
rm -f "$HOME/.config/systemd/user/hyprcandy-firstboot.service"

# 2. Stow dotfiles. wallpaper/fish-plugin state stays as baked real files;
#    iso-seeds is packaging-only. (No --ignore='wallpaper' — it would also
#    exclude quickshell/wallpaper, since stow matches basenames.)
cd "$HC"
STOW_ARGS=(-v -t "$HOME" --ignore='Gifs' --ignore='GJS' --ignore='Greeter' --ignore='Wallhaven' --ignore='iso-seeds' --ignore='ISO' --ignore='transparent.png' --ignore='.firstboot.sh')
# Older firstboot stows linked transparent.png into $HOME; it ships only as the
# real Pictures/ copy (prepare-payload). Drop the stray symlink, never a real file.
if [ -L "$HOME/transparent.png" ]; then rm -f "$HOME/transparent.png"; fi
stow "${STOW_ARGS[@]}" . || stow -R "${STOW_ARGS[@]}" .

# 3. Executable bits for scripts/hooks.
for d in "$HOME/.config/hypr/scripts" "$HOME/.config/hyprcandy/scripts" \
         "$HOME/.config/hyprcandy/hooks" "$HOME/.config/quickshell/bar" \
         "$HOME/.config/quickshell/bar/scripts" "$HOME/.config/quickshell/lockscreens" \
         "$HOME/.config/quickshell/wallpaper" "$HC/GJS/hyprcandydock"; do
  [ -d "$d" ] && find "$d" -name '*.sh' -exec chmod +x {} +
done

# 4. User services (watchers; hcproxy stays opt-in via the launcher).
#    theme/cursor watchers are WantedBy=default.target, which has already
#    been reached by the time firstboot runs -> `enable` alone would not
#    start them this session, so use --now. background watcher is
#    WantedBy=hyprland-session.target, which is reached LATER (firstboot is
#    Before=graphical-session.target): plain `enable` installs the wants
#    symlink so the session pulls it in once Hyprland is up (starting it now,
#    before the Hyprland IPC exists, would just fail its import-environment
#    ExecStartPre). lock-watcher.service is retired: its only action was a
#    waybar refresh and the Quickshell shell ships no waybar, while its
#    ExecStart script only ever came from install.sh's waybar branch, so the
#    stowed unit failed 203/EXEC on every graphical session.
systemctl --user daemon-reload
systemctl --user enable --now theme-watcher.service cursor-theme-watcher.service obex.service 2>/dev/null || true
systemctl --user enable background-watcher.service 2>/dev/null || true
# hc-hyprbars rebuild automation: same hyprland-session.target reasoning as the
# background watcher, so plain `enable` — starting it here would run sync.sh before
# the Hyprland IPC exists and it would have no commit to key a prebuilt on. hyprviz.lua's
# hyprland.start hook also enables it, so a dotfiles update on an older install heals
# without a re-flash.
systemctl --user enable hc-hyprbars-sync.timer 2>/dev/null || true

# 4b. Seed the GTK icon theme into dconf ONCE (this script runs once per user,
#     live and installed). GTK3's gsettings backend overrides gtk-3.0/settings.ini
#     on dbus sessions, and a fresh dconf defaults icon-theme to Adwaita. Seeding
#     here - not in per-session autostart - keeps later nwg-look/CC choices intact.
#     Wait briefly for the user bus socket (firstboot precedes the session).
for _ in $(seq 1 10); do
  [ -S "${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/bus" ] && break
  sleep 0.5
done
export DBUS_SESSION_BUS_ADDRESS="${DBUS_SESSION_BUS_ADDRESS:-unix:path=${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/bus}"
gsettings set org.gnome.desktop.interface icon-theme 'Tela-circle-black' || echo "firstboot: gsettings icon-theme failed (bus=${DBUS_SESSION_BUS_ADDRESS})"
gsettings set org.gnome.desktop.wm.preferences button-layout ":" 2>/dev/null || true

# 5. Repair path only: rebuild the agent workspace if the baked dist is missing.
if [ ! -f "$HC/GJS/hyprcandydock/agent-app/dist/index.html" ]; then
  bash "$HC/GJS/hyprcandydock/agent-app/build.sh" || true
fi

# 6. Installed systems only: drop the live-only installer dock pin.
# (cat > keeps the inode/ownership; sed -i would replace the file as root-owned
# when run from system contexts, and firstboot runs as the user anyway.)
if ! grep -q 'archisobasedir=' /proc/cmdline && [ -f "$HOME/.config/pinned" ]; then
  if grep -qx 'io.calamares.calamares' "$HOME/.config/pinned"; then
    grep -vx 'io.calamares.calamares' "$HOME/.config/pinned" > "$HOME/.config/pinned.tmp"
    cat "$HOME/.config/pinned.tmp" > "$HOME/.config/pinned"
    rm -f "$HOME/.config/pinned.tmp"
  fi
fi

# 7. Installed systems only: the live SDDM autologin drop-in survives unpackfs
#    but references the removed liveuser. Drop it so the greeter owns login
#    (wheel carries NOPASSWD sudo from the baked g_wheel rule).
if ! grep -q 'archisobasedir=' /proc/cmdline; then
  if grep -qs 'liveuser' /etc/sddm.conf.d/autologin.conf; then
    sudo rm -f /etc/sddm.conf.d/autologin.conf || true
  fi
  # Older ISOs logged the installer into the home dir; drop any legacy copy
  # (the launcher now logs to /tmp, live tmpfs that is never shipped).
  rm -f "$HOME/cachy-install.log"
fi

# 8. Installed systems only: strip the ISO live-session block from custom.lua.
#    prepare-payload.sh injects the installer/wallpaper autostart chunk between
#    '-- BEGIN/END HyprCandy ISO live session' markers into the repo copy, so
#    deleting the marked range returns the file to the clean keybinding-only
#    form the dotfiles repo ships. Home-side ~/.config/custom/custom.lua is a
#    stow SYMLINK into ~/.hyprcandy, and the repo file is the one every tool
#    (stow, git, Candy_Update) expects - rewrite it in place with `cat >` so
#    the inode, ownership and the symlink survive. Firstboot runs
#    Before=graphical-session.target, so Hyprland reads the cleaned file.
if ! grep -q 'archisobasedir=' /proc/cmdline; then
  hc_custom="$HC/.config/custom/custom.lua"
  if [ -f "$hc_custom" ]; then
    hc_custom_tmp=$(mktemp)
    if grep -qx -- '-- BEGIN HyprCandy ISO live session' "$hc_custom"; then
      awk '/^-- BEGIN HyprCandy ISO live session$/{s=1; next} /^-- END HyprCandy ISO live session$/{s=0; next} !s' \
          "$hc_custom" > "$hc_custom_tmp"
    elif grep -q '^-- HyprCandy ISO live session:' "$hc_custom" && grep -q '^return true' "$hc_custom"; then
      # ISOs staged before the markers existed: that block always sat directly
      # above the trailing `return true`, so drop the comment..return range
      # (requires the return line, else the skip would swallow everything after
      # it). Leaves one harmless spare blank line above `return true`.
      awk '/^-- HyprCandy ISO live session:/{s=1} /^return true/{s=0} !s' \
          "$hc_custom" > "$hc_custom_tmp"
    else
      cat "$hc_custom" > "$hc_custom_tmp"
    fi
    cat "$hc_custom_tmp" > "$hc_custom"
    rm -f "$hc_custom_tmp"
  fi
fi

# 9. Flatpak: install.sh enables the flathub remote (install.sh L703-704) so the
#    bar can count flatpak updates; the ISO never did, so the counter stayed at
#    zero even with apps installed. Arch's flatpak package already ships a
#    system-wide flathub remote, so add the user one only when NO flathub remote
#    exists at all (a duplicate user+system pair confuses `flatpak remotes`).
if command -v flatpak >/dev/null 2>&1 && ! flatpak remotes 2>/dev/null | grep -qE '^flathub'; then
  flatpak remote-add --if-not-exists flathub \
      https://dl.flathub.org/repo/flathub.flatpakrepo >/dev/null 2>&1 || true
fi

# 10. hcproxy (launcher web tab). The Chromium flag
#     --proxy-server=http://127.0.0.1:8888 is COMMITTED in bar/shell.qml, so a
#     fresh desktop that never ran hcproxy sends every websearch load to a dead
#     proxy ("proxy connection error" on the SearXNG home tab) and has no
#     `hcproxy` on PATH. Link the CLI into ~/.local/bin and run the idempotent
#     'setup' (full first-time install -> repair once present).
#     Its deps (mitmproxy + python-adblock - the `No module named 'adblock'`
#     case) are baked into the image. If either is missing, skip instead of
#     running setup: install_deps would fire pkexec before any polkit agent
#     exists, and the update chain's _hcProxySetupProc retries it later.
hc_proxy="$HOME/.config/quickshell/bar/scripts/webproxy/hcproxy"
if [ -f "$hc_proxy" ]; then
  mkdir -p "$HOME/.local/bin"
  ln -sf "$hc_proxy" "$HOME/.local/bin/hcproxy"
  if ! python3 -c 'import email.utils, http.server' >/dev/null 2>&1; then
    echo "firstboot: python stdlib (email.utils/http.server) incomplete - reinstall python"
  elif command -v mitmdump >/dev/null 2>&1 && python -c 'import adblock' >/dev/null 2>&1; then
    bash "$hc_proxy" setup || true
    bash "$hc_proxy" repair >/dev/null 2>&1 || true
    systemctl --user restart hcproxy.service >/dev/null 2>&1 || true
  else
    echo "firstboot: mitmproxy/python-adblock missing - leaving hcproxy to the updater chain"
  fi
fi

# 11. Retire the home-side firstboot link. The unit ExecStarts
#     %h/.hyprcandy/.firstboot.sh, so the ~/.firstboot.sh symlink that
#     install.sh's root-dot stow (and Candy_Update's parity link) drops in is
#     pure clutter on new desktops. Remove the LINK only - a real file at that
#     path is the user's. Candy_Update checks firstboot-done before re-linking.
#     Kept as a self-heal now that the stow ignore above and prepare-payload.sh's
#     pre-stow stop creating it: homes built from an older image (or by an
#     install.sh that still stows the root dot) still carry the link.
if [ -L "$HOME/.firstboot.sh" ]; then rm -f "$HOME/.firstboot.sh"; fi

touch "$STATE/firstboot-done"
