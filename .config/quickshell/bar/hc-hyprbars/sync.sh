#!/usr/bin/env bash
# ═══════════════════════════════════════════════════════════════════════════
#  hc-hyprbars/sync.sh — keep hc-hyprbars.so matched to the running Hyprland.
#
#  The .so is not portable: it links against hyprland's internal C++ ABI and keeps
#  upstream's own guard, which refuses to load on a hash mismatch. So a hyprland
#  update invalidates it, and it ships *prebuilt* one image per commit under
#  prebuilt/<commit>/. This script picks the image for the running compositor and puts
#  it at the path hyprviz.lua loads. Why no rebuild runs here: BAR.md.
#
#  MODES
#    --stage   pick and install the prebuilt for the running hyprland. Never
#              compiles, never blocks: this is what runs inline before
#              `hyprctl plugin load`. Exit 0 installed|already-current|no-match.
#    --build   like --stage, but compiles (and stashes the result) when no
#              prebuilt matches. This is the slow path: systemd runs it in the
#              background so a session never waits on a compiler.
#    --stash   publish the .so currently on disk into prebuilt/<commit>/ for the
#              running hyprland. Run by whoever cuts a release.
#    --status  report what is live, what is on disk and what is owed.
#
#  It never reloads the plugin — a load after an unload returns the old build under
#  the same handle, and unwinding two live copies aborts the compositor. Stage, and
#  let the next session pick it up. Evidence: BAR.md, "Two traps that cost hours".
#
#  ENV
#    HC_HYPRBARS_DIR=DIR   override where the fork lives (default: this file's dir)
#    HC_HYPRBARS_STASH=1   allow --build to publish into prebuilt/ (off by default
#                          so a user's machine never writes into a read-only store)
# ═══════════════════════════════════════════════════════════════════════════
set -uo pipefail

DIR="${HC_HYPRBARS_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)}"
LIVE="$DIR/hc-hyprbars.so"
PREBUILT="$DIR/prebuilt"
QUIET=0

MODE="stage"
case "${1:-stage}" in
    --stage) MODE="stage" ;;
    --build) MODE="build" ;;
    --stash) MODE="stash" ;;
    --status) MODE="status" ;;
    -q|--quiet) QUIET=1 ;;
    -h|--help) sed -n '2,45p' "${BASH_SOURCE[0]}"; exit 0 ;;
    *) printf 'usage: %s [--stage|--build|--stash|--status|-q]\n' "$0" >&2; exit 2 ;;
esac
# --stage --build etc. take -q alongside
for a in "$@"; do [ "$a" = "-q" ] || [ "$a" = "--quiet" ] && QUIET=1; done

say() { [ "$QUIET" -eq 1 ] || printf 'hc-hyprbars-sync: %s\n' "$1"; }

# The key. Identical derivation to build.sh's stamp field #2, so a prebuilt
# published by build.sh --stash is found by --stage on another machine.
hl_commit() { hyprctl version 2>/dev/null | head -1 | grep -oE 'commit [0-9a-f]+' | awk '{print $2}'; }
# hyprland's own compatibility string (commit + aquamarine/hyprutils/hyprgraphics/
# hyprcursor/hyprlang majors). Two commits can share an ABI; a prebuilt whose ABI
# string differs from the running one is refused even if the commit matches.
hl_abi() { hyprctl version 2>/dev/null | sed -n 's/^Version ABI string: //p' | head -1; }

# The version string compiled into an image, e.g. 0.57.0-hc1+9ad050a1d72c.
# grep -a rather than strings(1): binutils is a build-time dependency, and this has
# to answer on a machine that has never had a compiler on it.
so_version() { grep -a -o -m1 -E '0\.[0-9]+\.[0-9]+-hc1\+[0-9a-f]{12}' "$1" 2>/dev/null; }

# Atomic: write beside, then rename. A reader that opens the path mid-copy would
# otherwise dlopen a truncated file, and hyprland reports that as a plain load
# failure with no hint that the sync raced it.
install_from() {
    local src="$1" tmp
    [ -r "$src" ] || { say "unreadable source $src"; return 1; }
    tmp="${LIVE}.new.$$"
    cp -f "$src" "$tmp" 2>/dev/null || { say "copy to $tmp failed"; return 1; }
    chmod 0755 "$tmp"
    mv -f "$tmp" "$LIVE" || { say "rename onto $LIVE failed"; rm -f "$tmp"; return 1; }
    return 0
}

do_stage() {
    local commit abi want have
    commit="$(hl_commit)"
    if [ -z "$commit" ]; then
        say "no running hyprland to match against (hyprctl version gave nothing); leaving $LIVE alone"
        return 0
    fi
    abi="$(hl_abi)"
    want="$PREBUILT/$commit/hc-hyprbars.so"

    if [ -f "$want" ]; then
        # Refuse a prebuilt recorded against a different ABI than we run: the commit
        # is the directory key, the ABI string is the actual compatibility contract.
        if [ -n "$abi" ] && [ -f "$PREBUILT/$commit/abi" ] && [ "$(cat "$PREBUILT/$commit/abi")" != "$abi" ]; then
            say "prebuilt for $commit was recorded against '$(cat "$PREBUILT/$commit/abi")', session is '$abi' — skipped"
        elif cmp -s "$want" "$LIVE" 2>/dev/null; then
            say "already current ($commit, $(so_version "$LIVE"))"
            return 0
        else
            install_from "$want" || return 1
            say "staged prebuilt for $commit -> $(so_version "$LIVE")"
            have="$(so_version "$LIVE")"
            [ -z "$have" ] || return 0
        fi
    fi

    # No prebuilt for this commit. --build compiles; --stage stops here so the
    # inline call at hyprland.start never waits on a compiler.
    if [ "$MODE" = "build" ]; then
        if ! command -v g++ >/dev/null 2>&1 || ! pkg-config --exists hyprland 2>/dev/null; then
            say "no prebuilt for $commit and no compiler/headers to make one"
            return 1
        fi
        say "no prebuilt for $commit — compiling"
        # Plain build, deliberately not --install: --install unloads and reloads the
        # plugin, and a reload cannot swap code (see the header) while an unload of a
        # duplicated instance aborts the compositor. A background service must never
        # be able to take a session down, so it only writes the file and the next
        # session picks it up.
        bash "$DIR/build.sh" || { say "build.sh failed"; return 1; }
        [ "${HC_HYPRBARS_STASH:-0}" = "1" ] && do_stash
        return 0
    fi

    say "no prebuilt for $commit yet (background sync will build it, or restart after building)"
    return 0
}

do_stash() {
    local commit abi
    [ -f "$LIVE" ] || { say "nothing to stash, $LIVE is missing"; return 1; }
    commit="$(hl_commit)"; abi="$(hl_abi)"
    [ -n "$commit" ] || { say "no running hyprland to key the prebuilt on"; return 1; }
    mkdir -p "$PREBUILT/$commit" || return 1
    install_from "$LIVE" >/dev/null 2>&1
    cp -f "$LIVE" "$PREBUILT/$commit/hc-hyprbars.so" || return 1
    printf '%s\n' "${abi:-unknown}" > "$PREBUILT/$commit/abi"
    printf '%s\n' "$(so_version "$LIVE")" > "$PREBUILT/$commit/version"
    say "stashed $(so_version "$LIVE") as prebuilt/$commit/"
    return 0
}

do_status() {
    local commit abi want
    commit="$(hl_commit)"; abi="$(hl_abi)"
    want="$PREBUILT/$commit/hc-hyprbars.so"
    printf 'running hyprland          : %s\n' "${commit:-<none>}"
    printf 'abi string                : %s\n' "${abi:-<none>}"
    printf 'on disk                   : %s\n' "$(so_version "$LIVE" 2>/dev/null || echo '<missing>')"
    printf 'prebuilt for this commit: %s\n' "$([ -f "$want" ] && echo yes || echo no)"
    printf 'prebuilts shipped         : %s\n' "$(ls -1 "$PREBUILT" 2>/dev/null | grep -c .)"
    local livever
    livever="$(hyprctl plugins list 2>/dev/null | sed -n 's/^[[:space:]]*Version: //p' | head -1)"
    printf 'live in session           : %s\n' "${livever:-<not loaded>}"
    if [ -n "$livever" ] && [ "$livever" != "$(so_version "$LIVE" 2>/dev/null)" ]; then
        printf 'restart owed              : yes (the session cannot hot-swap the .so)\n'
        return 10
    fi
    printf 'restart owed              : no\n'
    return 0
}

case "$MODE" in
    stage|build) do_stage ;;
    stash) do_stash ;;
    status) do_status ;;
esac
