#!/usr/bin/env bash

YELLOW='\033[1;33m'
NC='\033[0m'

print_warning() { echo -e "${YELLOW}WARNING:${NC} $1"; }
print_status() { echo "$1"; }

# Check release
if [ ! -f /etc/arch-release ]; then
  exit 0
fi

pkg_installed() {
  local pkg=$1
  if pacman -Qi "${pkg}" &>/dev/null; then
    return 0
  elif pacman -Qi "flatpak" &>/dev/null && flatpak info "${pkg}" &>/dev/null; then
    return 0
  elif command -v "${pkg}" &>/dev/null; then
    return 0
  else
    return 1
  fi
}

get_aur_helper() {
  if pkg_installed yay; then
    aur_helper="yay"
  elif pkg_installed paru; then
    aur_helper="paru"
  fi
}

resolve_user() {
  _inv_uid="${PKEXEC_UID:-${SUDO_UID:-$(id -u)}}"
  USER_NAME="$(getent passwd "$_inv_uid" | cut -d: -f1)"
  USER_HOME="$(getent passwd "$_inv_uid" | cut -d: -f6)"
  [ -z "$USER_HOME" ] && USER_HOME="${SUDO_HOME:-$HOME}"
  [ -z "$USER_NAME" ] && USER_NAME="$(id -un)"
  USER_RUNTIME="/run/user/${_inv_uid}"
  USER_PATH="$USER_HOME/.cargo/bin:$USER_HOME/.local/bin:/usr/local/sbin:/usr/local/bin:/usr/bin:/usr/sbin:/sbin:/bin"
}

resolve_user

# Run a command as the invoking user when this script is elevated (e.g. pkexec).
# Changes cwd to $USER_HOME and resets HOME/USER/PWD/XDG_*/PATH (and clears
# UV_CONFIG_FILE) so paru/yay, cargo, uv, user flatpak, and hyprctl target
# the user's home and session instead of /root (e.g. uv probing /root/uv.toml).
run_as_user() {
  if [ "$(id -u)" -eq 0 ] && [ -n "$USER_NAME" ] && [ "$USER_NAME" != "root" ]; then
    if command -v runuser >/dev/null 2>&1; then
      (
        cd "$USER_HOME" || exit 1
        runuser -u "$USER_NAME" -- env \
          -u UV_CONFIG_FILE \
          HOME="$USER_HOME" \
          PWD="$USER_HOME" \
          USER="$USER_NAME" \
          LOGNAME="$USER_NAME" \
          XDG_RUNTIME_DIR="$USER_RUNTIME" \
          XDG_CONFIG_HOME="$USER_HOME/.config" \
          XDG_CACHE_HOME="$USER_HOME/.cache" \
          XDG_DATA_HOME="$USER_HOME/.local/share" \
          XDG_STATE_HOME="$USER_HOME/.local/state" \
          UV_CACHE_DIR="$USER_HOME/.cache/uv" \
          PATH="$USER_PATH" \
          "$@"
      )
    else
      local _cmd
      printf -v _cmd '%q ' "$@"
      (
        cd "$USER_HOME" || exit 1
        su -s /bin/bash "$USER_NAME" -c "cd $(printf '%q' "$USER_HOME") && unset UV_CONFIG_FILE && HOME=$(printf '%q' "$USER_HOME") PWD=$(printf '%q' "$USER_HOME") XDG_RUNTIME_DIR=$(printf '%q' "$USER_RUNTIME") XDG_CONFIG_HOME=$(printf '%q' "$USER_HOME/.config") XDG_CACHE_HOME=$(printf '%q' "$USER_HOME/.cache") XDG_DATA_HOME=$(printf '%q' "$USER_HOME/.local/share") XDG_STATE_HOME=$(printf '%q' "$USER_HOME/.local/state") UV_CACHE_DIR=$(printf '%q' "$USER_HOME/.cache/uv") PATH=$(printf '%q' "$USER_PATH") $_cmd"
      )
    fi
  else
    "$@"
  fi
}

run_hyprctl_reload() {
  if [ "$(id -u)" -eq 0 ] && [ -n "$USER_NAME" ] && [ "$USER_NAME" != "root" ]; then
    local _hpid _his
    _hpid="$(pgrep -u "$USER_NAME" -x Hyprland 2>/dev/null | head -1 || true)"
    [ -n "$_hpid" ] || return 0
    _his="$(tr '\0' '\n' < "/proc/$_hpid/environ" 2>/dev/null | sed -n 's/^HYPRLAND_INSTANCE_SIGNATURE=//p' | head -1 || true)"
    [ -n "$_his" ] || return 0
    run_as_user env HYPRLAND_INSTANCE_SIGNATURE="$_his" hyprctl reload >/dev/null 2>&1 || true
  else
    hyprctl reload
  fi
}

get_aur_helper
export -f pkg_installed

# ── Update counters (shared by the `run` header and the bar tooltip) ─────────
# Diagnostics go to stderr so the JSON line this script finally prints on stdout
# (the waybar/QML tooltip payload) can never be polluted by them - and they are
# narrated only for a human reader: the bar polls this script hourly, where a
# note would be pure log noise.
diag() {
  [ -t 2 ] || [ -n "${SYSTEM_UPDATE_VERBOSE:-}" ] || return 0
  echo -e "${YELLOW}note:${NC} $1" >&2
}

# Line count of a possibly-empty string (a bare `grep -c '^'` on one empty line
# would report 1, which is how "0 updates" used to turn into "1 update").
line_count() {
  local s="$1"
  if [ -z "$s" ]; then echo 0; else printf '%s\n' "$s" | grep -c '^' || true; fi
}

# Classify a failed repository query BEFORE any advice is printed. "Could not resolve
# host" on every mirror is a link/DNS problem - a keyring cannot make a hostname
# unresolvable - yet this used to answer it with `pacman-key --init && --populate`,
# which the 261128 report shows running clean (trustdb rebuilt, "next trustdb check due
# at ...") while every download still failed. Probes only run after a failure, cost one
# syscall each, and ask the same resolver path pacman/curl use.
blame_failed_scan() {
  local out="$1" ns
  # A repository stanza whose Include file is not installed is fatal, and pacman says so
  # in a line nobody recognises as config: "error: config file
  # /etc/pacman.d/chaotic-mirrorlist could not be read". It happens on machines where
  # [chaotic-aur] was appended by hand before the mirrorlist package landed.
  if printf '%s' "$out" | grep -qiE 'config file .* could not be read|could not parse file'; then
    diag "pacman.conf itself is broken - a repository Include points at a file that is not installed:"
    diag "  $out"
    diag "Install the mirrorlist package, or drop the stanza again (it deletes every"
    diag "  [chaotic-aur] block, so the guard keeps a working one):"
    diag "  [ -f /etc/pacman.d/chaotic-mirrorlist ] || sudo sed -i '/^\\[chaotic-aur\\]\$/,+1d' /etc/pacman.conf"
    return
  fi
  if printf '%s' "$out" | grep -qiE 'could not resolve host|name or service not known|temporary failure in name resolution'; then
    if ! ip route show default 2>/dev/null | grep -q .; then
      diag "No default route - this machine is not connected. Connect first; no keyring fix can help that."
      return
    fi
    ns=$(grep -cE '^[[:space:]]*nameserver' /etc/resolv.conf 2>/dev/null || true)
    if [ "${ns:-0}" -eq 0 ]; then
      diag "DNS is broken, not the keyring: /etc/resolv.conf has no nameserver line."
      diag "CachyOS delegates DNS to systemd-resolved (cachyos-settings sets NetworkManager dns=systemd-resolved), so:"
      diag "  sudo systemctl enable --now systemd-resolved && sudo ln -sf /usr/lib/systemd/resolv.conf /etc/resolv.conf"
      diag "Still failing? Tell plumbing from connectivity apart: printf 'nameserver 1.1.1.1' | sudo tee /etc/resolv.conf then getent hosts archlinux.cachyos.org"
      return
    fi
    if ! getent hosts archlinux.cachyos.org >/dev/null 2>&1; then
      diag "DNS is broken, not the keyring: the resolver has ${ns} nameserver(s) but none answers for archlinux.cachyos.org."
      diag "Try: resolvectl status | head -20   (or point /etc/resolv.conf at the systemd-resolved stub)"
      return
    fi
    diag "Resolution works again now - the scan just ran before the link/resolver was up. Re-run it."
    return
  fi
  diag "Official repositories could not be queried: $out"
  diag "If pacman reports unknown/unreadable signing keys, fix it with: sudo pacman-key --init && sudo pacman-key --populate && sudo pacman -Sy"
}

# checkupdates exits 0 with lines, 2 when genuinely up to date and 1 on ANY
# error (missing fakeroot/pacman-contrib, dead mirror, unreadable keyring). The
# old `checkupdates | grep -c '^'` collapsed all three into "0", so a broken
# pacman path was indistinguishable from an up-to-date system and the reason
# (stderr was swallowed) never surfaced. Retries once against a clean temp db -
# a stale /tmp/checkup-db-$UID left behind by a killed run is the common cause.
#
# The scan is a download, and it is the reason a slow link looks like a stuck bar:
# SYNC=1 is checkupdates' default (/usr/bin/checkupdates:26) and the sync it runs is
# `fakeroot -- pacman -Sy --disable-sandbox-filesystem --dbpath $TMPDIR/checkup-db-$UID`
# (line 150), i.e. a fresh copy of every enabled repository database - 11 MiB measured
# here, 8.7 MiB of it extra.db - on EVERY invocation. The system's own
# /var/lib/pacman/sync is not involved at all, so no amount of root-side syncing makes
# this scan cheaper; the hourly poll pays it again whether or not anything changed.
# `-n` (--nosync) reuses the copy already on disk, so it is used whenever that copy is
# under 12 h old, and the timeout means a mirror that stops answering can never hold the
# bar's spinner open (Quickshell's Process has no timeout of its own).
official_updates() {
  local out rc cache="${TMPDIR:-/tmp}/checkup-db-$(id -u)" cu_flags=()
  if ! command -v checkupdates >/dev/null 2>&1; then
    diag "checkupdates not found - install pacman-contrib to scan the official repos."
    echo 0; return
  fi
  if ! command -v fakeroot >/dev/null 2>&1; then
    diag "fakeroot not found - checkupdates cannot run (install fakeroot)."
    echo 0; return
  fi
  if [ -n "$(find "$cache/sync" -name '*.db' -mmin -720 -print -quit 2>/dev/null)" ]; then
    cu_flags=(-n)
  fi
  out=$(timeout "${HC_CHECK_SCAN_TIMEOUT:-300}" checkupdates "${cu_flags[@]}" 2>&1); rc=$?
  if [ "$rc" -eq 0 ]; then line_count "$out"; return; fi
  if [ "$rc" -eq 2 ]; then echo 0; return; fi
  # 124 is timeout(1)'s status, 137 the SIGKILL escalation after it.
  if [ "$rc" -eq 124 ] || [ "$rc" -eq 137 ]; then
    diag "checkupdates was still fetching after ${HC_CHECK_SCAN_TIMEOUT:-300}s - reporting 0 for this scan rather than hanging the bar. The next poll retries."
    echo 0; return
  fi
  # A mirror or DNS failure is not a poisoned cache, and the retry below would download
  # the same 11 MiB a second time on a link that just proved it cannot carry it. Only the
  # local failure class (a dead temp db from a killed run) is worth re-running.
  if printf '%s' "$out" | grep -qiE 'could not resolve host|name or service not known|temporary failure in name resolution|failed to initiate|Connection timed out|Operation too slow|failed retrieving file'; then
    blame_failed_scan "$out"
    echo 0; return
  fi
  diag "checkupdates failed ($out) - retrying with a clean temp database."
  rm -rf "$cache"
  out=$(timeout "${HC_CHECK_SCAN_TIMEOUT:-300}" checkupdates 2>&1); rc=$?
  if [ "$rc" -eq 0 ]; then line_count "$out"; return
  elif [ "$rc" -eq 2 ]; then echo 0; return
  elif [ "$rc" -eq 124 ] || [ "$rc" -eq 137 ]; then
    diag "the clean-cache retry hit the same ${HC_CHECK_SCAN_TIMEOUT:-300}s ceiling - the mirrors, not the cache."
  fi
  blame_failed_scan "$out"
  echo 0
}

# `flatpak remote-ls --updates` only reports installed apps/runtimes, so a
# machine with no flatpak apps legitimately shows 0. Say so once instead of
# looking like the scanner skipped flatpak. (The flathub remote itself ships
# with Arch's flatpak package as /usr/share/flatpak/remotes.d/flathub.flatpakrepo;
# .firstboot.sh adds it if-not-exists for install.sh parity.)
flatpak_updates() {
  local n
  if ! pkg_installed flatpak; then echo 0; return; fi
  n=$(flatpak list --app 2>/dev/null | grep -c '^' || true)
  if [ "${n:-0}" -eq 0 ]; then
    echo 0; return
  fi
  line_count "$(flatpak remote-ls --updates 2>/dev/null)"
}

# Ensure ~/.cargo/bin is on PATH in the active login shell's rc, appending the
# block only when it is missing. Mirrors Candy_Update so whichever update path
# runs first retro-fits cargo PATH for existing HyprCandy+ installs.
ensure_cargo_path() {
  local sh rc marker
  marker="# HyprCandy: cargo bin on PATH"
  sh="$(basename "$(getent passwd "$_inv_uid" | cut -d: -f7)")"
  [ -n "$sh" ] || sh="$(basename "${SHELL:-bash}")"
  case "$sh" in
    fish) rc="$USER_HOME/.config/fish/config.fish" ;;
    zsh)  rc="$USER_HOME/.zshrc" ;;
    bash) rc="$USER_HOME/.bashrc" ;;
    *)    return 0 ;;
  esac
  [ -f "$rc" ] || return 0
  grep -qF "$marker" "$rc" && return 0
  if [ "$sh" = "fish" ]; then
    printf '\n%s\nif test -d ~/.cargo/bin\n    set -x PATH ~/.cargo/bin $PATH\nend\n' "$marker" >> "$rc"
  else
    printf '\n%s\ncase ":$PATH:" in\n  *":$HOME/.cargo/bin:"*) ;;\n  *) [ -d "$HOME/.cargo/bin" ] && export PATH="$HOME/.cargo/bin:$PATH" ;;\nesac\n' "$marker" >> "$rc"
  fi
  print_status "Added cargo bin to PATH in $rc"
}

# Cache clearing and the reboot prompt are intentionally gone. The System Updates
# button (UpdatesPopup.qml) now runs this end-to-end and closes the window on
# completion, so any interactive `read` here would leave the kitty hanging open
# waiting on input that never comes. CachyOS raises its own reboot-required
# notification when an update needs a restart, and the user reboots from the
# start menu whenever they like; package-cache hygiene is left to an explicit
# `pacman -Scc` when the user actually wants it.

# Trigger upgrade (legacy — via waybar/kitty self-spawn)
if [ "$1" == "up" ]; then
  trap 'pkill -RTMIN+20 waybar' EXIT
  export -f print_warning print_status
  export YELLOW NC aur_helper
  command="
    $0 upgrade
    if [ "$aur_helper" = "paru" ]; then
      PAGER=cat PARU_PAGER=cat paru -Syu --skipreview --noconfirm
    else
      PAGER=cat ${aur_helper} -Syu --noconfirm
    fi
    echo
    if command -v checkrebuild >/dev/null; then
        echo
        print_status \"Checking for packages requiring a rebuild...\"
        broken_pkgs=\$(checkrebuild | grep '^foreign' | awk '{print \$2}')
        if [ -n \"\$broken_pkgs\" ]; then
            print_warning \"Found broken packages: \$broken_pkgs\"
            print_status \"Rebuilding them now...\"
            ${aur_helper} -S --rebuild \$broken_pkgs
        else
            print_status \"No packages require rebuilding.\"
        fi
    fi
    echo
    command -v cargo >/dev/null && cargo install-update -a
    hyprctl reload
    if pkg_installed flatpak; then flatpak update; fi
    "
  kitty --title "   System Update" sh -c "${command}"
fi

# Run upgrade inside terminal (launched directly by QML via kitty).
# Accepts "run" (standalone) or "run-noexit" (chained before Candy_Update.sh
# in a shared kitty terminal; skips redundant hyprctl reload on success since
# the HC+ post-update recolor reloads Hyprland).
# Supports execution both as the user and elevated via pkexec.
if [ "$1" == "run" ] || [ "$1" == "run-noexit" ]; then
  _hc_chained=0
  [ "$1" == "run-noexit" ] && _hc_chained=1
  _is_root=0
  [ "$(id -u)" -eq 0 ] && _is_root=1
  cd "$USER_HOME" 2>/dev/null || true

  # A step failing mid-run must not look like a hang. This trap used to end in `read`, so
  # ANY non-zero command - a failed `hyprctl reload`, `flatpak update`, `checkrebuild` or
  # `cargo install-update` was enough - stopped a still-running upgrade at "Press Enter to
  # close..." while the transaction carried on behind it, which is precisely how a slow run
  # reads as a stuck one. It also reported "exit code: 0" every time, because the leading
  # `echo` reset `$?` before it was read; the status is now captured first. Only the
  # upgrade itself gets the window held open, and that is handled explicitly below.
  trap 'hc_step_rc=$?; echo; print_warning "note: a step exited $hc_step_rc (continuing)"' ERR

  if [ -z "$aur_helper" ] && [ "$_is_root" -eq 0 ]; then
      print_warning "No AUR helper (yay/paru) found in PATH."
      echo "PATH: $PATH"
      echo "Press Enter to close..."
      # `|| true`: with no tty stdin (or an Enter already consumed) the read fails and the
      # ERR trap above would print a second, misleading "a step exited 1" under the exit 1.
      read _hc_dismiss || true
      exit 1
  fi

  _do_sys_upgrade() {
    if [ "$_is_root" -eq 1 ]; then
      # Elevated (pkexec): upgrade official repos directly as root (no sudo
      # prompt), then upgrade AUR packages as the invoking user because
      # makepkg/paru/yay refuse to run as root.
      pacman -Syu --noconfirm || return $?
      if [ -n "$aur_helper" ]; then
        if [ "$aur_helper" = "paru" ]; then
          run_as_user env PAGER=cat PARU_PAGER=cat paru -Sua --skipreview --noconfirm || return $?
        else
          run_as_user env PAGER=cat "${aur_helper}" -Sua --noconfirm || return $?
        fi
      fi
    else
      if [ "$aur_helper" = "paru" ]; then
        PAGER=cat PARU_PAGER=cat paru -Syu --skipreview --noconfirm || return $?
      else
        PAGER=cat "${aur_helper}" -Syu --noconfirm || return $?
      fi
    fi
  }

  if [ "$_is_root" -eq 1 ]; then
    print_status ":: Starting full system upgrade (pacman -Syu${aur_helper:+ + $aur_helper -Sua})..."
  else
    print_status ":: Starting full system upgrade ($aur_helper -Syu)..."
  fi
  echo

  # --noconfirm on both helpers, matching what the CachyOS package installer does
  # (`cachyos-pi-helper upgrade` runs `pacman -Syu --noconfirm`, measured). Without it the
  # popup-launched kitty stops at "Proceed with installation? [Y/n]" - after a download that
  # took minutes on a slow link, which is indistinguishable from a hang. paru keeps
  # --skipreview, so the AUR PKGBUILD review prompt is gone too.
  # `|| hc_up_rc=$?` rather than a following `hc_up_rc=$?` for one specific reason: bash does
  # not run the ERR trap for a command on the left of ||, so the upgrade's failure produces
  # the dedicated report below instead of also tripping the generic "a step exited N" note -
  # and `$?` still holds the helper's status when the assignment runs (verified).
  hc_up_rc=0
  _do_sys_upgrade || hc_up_rc=$?

  # Retry the transaction once. The first slow-Wi-Fi run measured here spent 08:28 pulling
  # 26.2 MiB at 52.9 KiB/s average and then upgraded nothing: `github-cli` alone took 7m16s
  # from one mirror, because pacman only abandons a server below 1 byte/s over 10 s - a
  # mirror dribbling at 27 KiB/s is, to pacman, healthy - after which `uv` timed out against
  # four more, one of which "does not seem to support byte ranges. Cannot resume", giving
  # `error: failed to commit transaction (failed to retrieve some files)`. That is a
  # per-server verdict and pacman rotates servers between attempts, so the retry is what
  # made the second manual run on that machine succeed. It is deliberately gated on the
  # resolver rather than on the transaction text: /var/log/pacman.log is world-readable but
  # carries only the summary, not curl's per-mirror errors, so the class cannot be read back.
  # "No resolver" fails identically twice and is skipped; "a resolver that answers" means the
  # link works and some server in the list does not.
  if [ "$hc_up_rc" -ne 0 ] && grep -qE '^[[:space:]]*nameserver' /etc/resolv.conf 2>/dev/null &&
     ip route show default 2>/dev/null | grep -q .; then
    echo
    print_warning "The upgrade failed (exit $hc_up_rc). That is usually one bad mirror rather than"
    print_warning "no network, and pacman tries different servers each run - retrying once."
    print_warning "Ctrl-C stops it if you would rather wait for a better link."
    echo
    hc_up_rc=0
    _do_sys_upgrade || hc_up_rc=$?
  fi

  if [ "$hc_up_rc" -ne 0 ]; then
    echo
    print_warning "The upgrade did not complete (exit $hc_up_rc) - nothing further is safe to clean up."
    print_warning "Common causes, in order of likelihood on this image: a mirror that is too slow to"
    print_warning "finish a file (rank mirrors: sudo cachyos-rate-mirrors, or CachyOS Hello), or no DNS."
    echo "Press Enter to close..."
    # `|| true` because read returns non-zero at EOF, and a non-TTY caller (the state test
    # that pipes this script) would otherwise trip the ERR trap above with a note about a
    # step that was only the prompt running out of input.
    read _hc_dismiss || true
    exit "$hc_up_rc"
  fi

  # ── The rest of the Tela circle pack, on demand ──────────────────────────────
  if ! pacman -Qq tela-circle-icon-theme-all >/dev/null 2>&1 &&
     [ ! -d /run/archiso/airootfs ] && [ ! -e "$USER_HOME/.config/hyprcandy/no-tela-pack" ] &&
     ip route show default 2>/dev/null | grep -q .; then
    echo
    print_status ":: This system ships the Tela-circle-black icon theme only."
    print_status "   Fetching tela-circle-icon-theme-all (14 more variants) so you can"
    print_status "   pick another one: open 'GTK Settings' from the app launcher, Icons tab, Select theme, Apply."
    _tela_rc=0
    if [ "$_is_root" -eq 1 ] && pacman -Si tela-circle-icon-theme-all >/dev/null 2>&1; then
      pacman -S --noconfirm --needed tela-circle-icon-theme-all || _tela_rc=$?
    elif [ -n "$aur_helper" ]; then
      run_as_user "${aur_helper}" -S --noconfirm --needed tela-circle-icon-theme-all || _tela_rc=$?
    else
      _tela_rc=1
    fi
    if [ "$_tela_rc" -eq 0 ]; then
      print_status ":: tela-circle-icon-theme-all is installed - pick a variant in GTK Settings."
    else
      print_warning "tela-circle-icon-theme-all could not be installed; the next update will try again."
    fi
  else
    :
  fi

  echo

  if PATH="$USER_PATH" command -v cargo >/dev/null 2>&1 &&
     PATH="$USER_PATH" command -v cargo-install-update >/dev/null 2>&1; then
    run_as_user cargo install-update -a || print_warning "cargo install-update failed (continuing)"
  fi

  echo

  ensure_cargo_path

  echo

  # Keep the agent runtime venv's pip + declared packages current (skipped if
  # the runtime isn't installed). requirements.txt has no version pins, so
  # --upgrade safely moves the runtime deps to their latest releases only when
  # an update exists; unrelated/transitive packages are left untouched.
  agent_venv="$USER_HOME/.hyprcandy/GJS/hyprcandydock/Agents/local_runtime/.venv"
  agent_py="$agent_venv/bin/python3"
  agent_reqs="$USER_HOME/.hyprcandy/GJS/hyprcandydock/Agents/requirements.txt"
  if [ -x "$agent_py" ] && [ -f "$agent_reqs" ]; then
      print_status "Updating HyprCandy agent runtime Python dependencies..."
      if PATH="$USER_PATH" command -v uv >/dev/null 2>&1; then
          run_as_user uv pip install --python "$agent_py" --upgrade -r "$agent_reqs" || print_warning "uv agent runtime update failed (continuing)"
      elif run_as_user "$agent_py" -m pip --version >/dev/null 2>&1; then
          run_as_user "$agent_py" -m pip install --upgrade pip
          run_as_user "$agent_py" -m pip install --upgrade -r "$agent_reqs"
      fi
  fi

  echo

  if command -v checkrebuild >/dev/null; then
      echo
      print_status "Checking for packages requiring a rebuild..."
      # Use -v so optional KWin effect plugins (e.g. darkly-bin's
      # floatingTitlebar.so -> libkwin.so.6 on Hyprland where kwin is not
      # installed) don't trigger a pointless rebuild + sudo prompt on every
      # update. Any package missing ANY other library is still rebuilt.
      _skip_kwin=0
      pacman -Qq kwin >/dev/null 2>&1 || _skip_kwin=1
      broken_pkgs=$(checkrebuild -v 2>/dev/null | awk -v skip_kwin="$_skip_kwin" '
        function flush() {
          if (pkg != "" && has_real_missing) print pkg
          pkg = ""; has_real_missing = 0
        }
        /^foreign[[:space:]]+/ { flush(); pkg = $2; next }
        /=>[[:space:]]+not found/ {
          if (pkg == "") next
          if (skip_kwin && $1 == "libkwin.so.6") next
          has_real_missing = 1
        }
        END { flush() }
      ')
      if [ -n "$broken_pkgs" ] && [ -n "$aur_helper" ]; then
          print_warning "Found broken packages: $broken_pkgs"
          print_status "Rebuilding them now..."
          # --noconfirm so the run never stalls on a [Y/n] with the window held
          # open (and --skipreview for paru so no $EDITOR pops mid-automation).
          if [ "$aur_helper" = "paru" ]; then
              run_as_user env PAGER=cat PARU_PAGER=cat paru -S --noconfirm --skipreview --rebuild $broken_pkgs
          else
              run_as_user env PAGER=cat "${aur_helper}" -S --noconfirm --rebuild $broken_pkgs
          fi
      else
          print_status "No packages require rebuilding."
      fi
  fi

  if [ "$_hc_chained" -eq 0 ]; then
    run_hyprctl_reload
  fi

  if pkg_installed flatpak; then
    if [ "$_is_root" -eq 1 ]; then
      if [ "$(flatpak list --system --app 2>/dev/null | grep -c '^' || true)" -gt 0 ]; then
        flatpak update --system -y || print_warning "system flatpak update failed (continuing)"
      fi
      if [ "$(run_as_user flatpak list --user --app 2>/dev/null | grep -c '^' || true)" -gt 0 ]; then
        run_as_user flatpak update --user -y || print_warning "user flatpak update failed (continuing)"
      fi
    else
      flatpak update
    fi
  fi

  if [ "$_hc_chained" -eq 1 ]; then
    echo
    print_status ":: System updates complete — continuing to HC+ updates..."
  fi

  exit 0
fi

# ── Single flight (bar poll only — never an install) ─────────────────────────
# Every scan below reads one shared database: checkupdates' temp copy at
# ${TMPDIR:-/tmp}/checkup-db-$UID. Before the scan moved into UpdatesPopupState
# the bar ran three copies of it at once (Bar.qml instantiates modules/Updates.qml
# three times), and a failure in one of them makes official_updates() `rm -rf`
# that directory and re-download it - pulling the db out from under the siblings
# that are still reading it. Measured here: three concurrent cold scans, two
# printed "Packages are up to date", the third printed the true 29.
#
# The singleton fixes the source; this covers a second Quickshell instance or a
# manual run. Scoped to no-argument check mode on purpose - `up`, `upgrade` and
# `run` are the installer paths, and making one of them exit silently because an
# hourly poll happened to be in flight would be a worse bug than the race.
#
# `touch` comes first because a failed `exec` redirection makes a non-interactive
# bash exit before the `||` can run; if the file can be created the open cannot
# fail. Exiting with no stdout is deliberate: the bar keeps its last real verdict
# instead of reading a bare "0" as "up to date".
if [ -z "${1:-}" ] && command -v flock >/dev/null 2>&1; then
  LOCK="${TMPDIR:-/tmp}/hyprcandy-update-check.lock"
  if touch "$LOCK" 2>/dev/null; then
    exec 9>"$LOCK" || exit 0
    flock -n 9 || exit 0
  fi
fi

# Check for AUR updates. Bounded and counted like the official scan: `grep -c '^'` on empty
# output reports 1, which is the exact bug line_count() above exists to avoid, and an
# unbounded `paru -Qua` reaches the AUR RPC over the same link that took 8 minutes for 26
# MiB - with no ceiling the bar's spinner has no way to end.
if [ -n "$aur_helper" ]; then
  aur_updates=$(line_count "$(timeout "${HC_AUR_SCAN_TIMEOUT:-120}" ${aur_helper} -Qua 2>/dev/null)")
else
  aur_updates=0
fi

# Check for official repository updates
official_updates_count=$(official_updates)

# Check for Flatpak updates
flatpak_updates=$(flatpak_updates)

total_updates=$((official_updates_count + aur_updates + flatpak_updates))

if [ "$aur_helper" == "yay" ]; then
  [ "${1}" == upgrade ] && printf "Official:  %-10s\nAUR ($aur_helper): %-10s\nFlatpak:   %-10s\n\n" "$official_updates_count" "$aur_updates" "$flatpak_updates" && exit
  tooltip="Official:  $official_updates_count\nAUR ($aur_helper): $aur_updates\nFlatpak:   $flatpak_updates"
elif [ "$aur_helper" == "paru" ]; then
  [ "${1}" == upgrade ] && printf "Official:   %-10s\nAUR ($aur_helper): %-10s\nFlatpak:    %-10s\n\n" "$official_updates_count" "$aur_updates" "$flatpak_updates" && exit
  tooltip="Official:   $official_updates_count\nAUR ($aur_helper): $aur_updates\nFlatpak:    $flatpak_updates"
fi

if [ $total_updates -eq 0 ]; then
  echo "{\"text\":\"󰏗\", \"tooltip\":\"Packages are up to date\"}"
else
  echo "{\"text\":\"󰏖\", \"tooltip\":\"${tooltip//\"/\\\"}\"}"
fi
