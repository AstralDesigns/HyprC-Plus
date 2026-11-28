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
  diag "Official repositories could not be queried: $out"
  diag "Fix it with: sudo pacman-key --init && sudo pacman-key --populate && sudo pacman -Sy"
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
    diag "No flatpak apps installed - nothing for flatpak to update."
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
    ${aur_helper} -Syu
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

  # Print update summary header
  aur_updates_now=$(${aur_helper} -Qua 2>/dev/null | grep -c '^' || echo )
  official_updates_now=$(SYSTEM_UPDATE_VERBOSE=1 official_updates)
  flatpak_updates_now=$(SYSTEM_UPDATE_VERBOSE=1 flatpak_updates)
  printf "Official:  %-10s\nAUR (%s): %-10s\nFlatpak:   %-10s\n\n" \
    "$official_updates_now" "$aur_helper" "$aur_updates_now" "$flatpak_updates_now"

  ${aur_helper} -Syu

  command -v cargo >/dev/null && cargo install-update -a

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
