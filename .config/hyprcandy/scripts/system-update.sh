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
official_updates() {
  local out rc
  if ! command -v checkupdates >/dev/null 2>&1; then
    diag "checkupdates not found - install pacman-contrib to scan the official repos."
    echo 0; return
  fi
  if ! command -v fakeroot >/dev/null 2>&1; then
    diag "fakeroot not found - checkupdates cannot run (install fakeroot)."
    echo 0; return
  fi
  out=$(checkupdates 2>&1); rc=$?
  if [ "$rc" -eq 0 ]; then line_count "$out"; return; fi
  if [ "$rc" -eq 2 ]; then echo 0; return; fi
  diag "checkupdates failed ($out) - retrying with a clean temp database."
  rm -rf "${TMPDIR:-/tmp}/checkup-db-$(id -u)"
  out=$(checkupdates 2>&1); rc=$?
  if [ "$rc" -eq 0 ]; then line_count "$out"; return
  elif [ "$rc" -eq 2 ]; then echo 0; return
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
  sh="$(basename "${SHELL:-$(getent passwd "$(id -u)" | cut -d: -f7)}")"
  case "$sh" in
    fish) rc="$HOME/.config/fish/config.fish" ;;
    zsh)  rc="$HOME/.zshrc" ;;
    bash) rc="$HOME/.bashrc" ;;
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

clean_cache() {
    echo
    print_warning "Clearing the cache frees disk space but requires redownloading if you need to downgrade later."
    echo -e "${YELLOW}󰩺 Would you like to clear your $aur_helper package cache? (n/Y)${NC}"
    read -r clean_choice
    case "$clean_choice" in
        [nN][oO]|[nN])
            print_status "Cache cleaning skipped."
            ;;
        *)
            if [ -n "$aur_helper" ]; then
                print_status "󰩺 Cleaning $aur_helper cache..."
                $aur_helper -Scc
                print_status "󰸞 $aur_helper cache cleared."
            fi
            ;;
    esac
}

prompt_reboot() {
    echo
    print_warning "A reboot is recommended to ensure all changes take effect properly."
    echo
    echo -e "${YELLOW}󰜉 Would you like to reboot now? (n/Y)${NC}"
    read -r reboot_choice
    case "$reboot_choice" in
        [nN][oO]|[nN])
            print_status "Reboot skipped. Please reboot manually when convenient."
            ;;
        *)
            print_status "󰜉 Rebooting system..."
            sudo reboot
            ;;
    esac
}

# Trigger upgrade (legacy — via waybar/kitty self-spawn)
if [ "$1" == "up" ]; then
  trap 'pkill -RTMIN+20 waybar' EXIT
  export -f prompt_reboot print_warning print_status clean_cache
  export YELLOW NC aur_helper
  command="
    $0 upgrade
    if [ "$aur_helper" = "paru" ]; then
    PAGER=cat PARU_PAGER=cat paru -Syu --skipreview
  else
    PAGER=cat ${aur_helper} -Syu
  fi
    command -v cargo >/dev/null && cargo install-update -a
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
    hyprctl reload
    if pkg_installed flatpak; then flatpak update; fi
    clean_cache
    prompt_reboot
    "
  kitty --title "   System Update" sh -c "${command}"
fi

# Run upgrade inside terminal (launched directly by QML via kitty)
if [ "$1" == "run" ]; then
  # Keep window open on any error
  trap 'echo; print_warning "An error occurred (exit code: $?)"; echo "Press Enter to close..."; read' ERR

  if [ -z "$aur_helper" ]; then
      print_warning "No AUR helper (yay/paru) found in PATH."
      echo "PATH: $PATH"
      echo "Press Enter to close..."
      read
      exit 1
  fi

  print_status ":: Starting full system upgrade ($aur_helper -Syu)..."
  echo

  if [ "$aur_helper" = "paru" ]; then
    PAGER=cat PARU_PAGER=cat paru -Syu --skipreview
  else
    PAGER=cat ${aur_helper} -Syu
  fi

  # ── The rest of the Tela circle pack, on demand ──────────────────────────────
  # The ISO and install.sh ship only Tela-circle-black, the variant these dotfiles
  # actually select (gtk-icon-theme-name in gtk-3/gtk-4/xsettingsd, icon_theme in
  # qt5ct/qt6ct - measured: those five files are the only places any Tela-circle name
  # appears in the dotfiles). tela-circle-icon-theme-all is a metapackage of 15 variant
  # packages, and each of them owns 45,921 paths and 184 MiB of disk (23 MiB of that is
  # content; the rest is 4 KiB rounding on a quarter of a million tiny SVGs). So the pack
  # is 688,815 paths and 2.7 GiB - about 70% of the 981,659 entries the installer's unpack
  # step creates, for an icon theme nobody chose.
  # Someone who wants to *choose* an icon theme needs the pack, and this is the one
  # place that runs on the installed desktop, in a terminal the user is watching, with
  # the mirrors just refreshed. Each skip has its own reason: the pack is already
  # installed (so this happens at most once), the live medium (2.5 GiB into an overlayfs
  # that vanishes at reboot, and Calamares would copy it into the install), no default
  # route (nothing to download from), or the opt-out file - creating
  # ~/.config/hyprcandy/no-tela-pack is the only way to stop it, and a failed download
  # simply leaves the file absent so the next run tries again.
  if ! pacman -Qq tela-circle-icon-theme-all >/dev/null 2>&1 &&
     [ ! -d /run/archiso/airootfs ] && [ ! -e "$HOME/.config/hyprcandy/no-tela-pack" ] &&
     ip route show default 2>/dev/null | grep -q .; then
    echo
    print_status ":: This system ships the Tela-circle-black icon theme only."
    print_status "   Fetching tela-circle-icon-theme-all (14 more variants) so you can"
    print_status "   pick another one: open 'GTK Settings' from the app launcher, Icons tab, Select theme, Apply."
    if ${aur_helper} -S --noconfirm --needed tela-circle-icon-theme-all; then
      print_status ":: tela-circle-icon-theme-all is installed - pick a variant in GTK Settings."
    else
      print_warning "tela-circle-icon-theme-all could not be installed; the next update will try again."
    fi
  else
    # Silent skip. bash requires a command in an else body, so this is the null one - an echo here
    # would print a blank line into a run that has nothing to say. Reached when the pack is already
    # installed, and then all fifteen variants are ordinary members of the package database: the
    # $aur_helper -Syu above updates them, which is why this block is a once-only step rather than a
    # line item on every future update. The other three reasons are the live medium, the
    # ~/.config/hyprcandy/no-tela-pack opt-out, and no default route.
    :
  fi

  [ -d "$HOME/.cargo/bin" ] && case ":$PATH:" in *":$HOME/.cargo/bin:"*) ;; *) export PATH="$HOME/.cargo/bin:$PATH" ;; esac
  if command -v cargo >/dev/null && command -v cargo-install-update >/dev/null; then
    cargo install-update -a || print_warning "cargo install-update failed (continuing)"
  fi

  ensure_cargo_path

  # Keep the agent runtime venv's pip + declared packages current (skipped if
  # the runtime isn't installed). requirements.txt has no version pins, so
  # --upgrade safely moves the runtime deps to their latest releases only when
  # an update exists; unrelated/transitive packages are left untouched.
  agent_pip="$HOME/.hyprcandy/GJS/hyprcandydock/Agents/local_runtime/.venv/bin/python3"
  agent_reqs="$HOME/.hyprcandy/GJS/hyprcandydock/Agents/requirements.txt"
  if [ -x "$agent_pip" ]; then
      "$agent_pip" -m pip install --upgrade pip
      [ -f "$agent_reqs" ] && "$agent_pip" -m pip install --upgrade -r "$agent_reqs"
  fi

  if command -v checkrebuild >/dev/null; then
      echo
      print_status "Checking for packages requiring a rebuild..."
      broken_pkgs=$(checkrebuild | grep '^foreign' | awk '{print $2}')
      if [ -n "$broken_pkgs" ]; then
          print_warning "Found broken packages: $broken_pkgs"
          print_status "Rebuilding them now..."
          ${aur_helper} -S --rebuild $broken_pkgs
      else
          print_status "No packages require rebuilding."
      fi
  fi

  hyprctl reload
  if pkg_installed flatpak; then flatpak update; fi

  clean_cache
  prompt_reboot
  exit 0
fi

# Check for AUR updates
if [ -n "$aur_helper" ]; then
  aur_updates=$(${aur_helper} -Qua | grep -c '^')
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
