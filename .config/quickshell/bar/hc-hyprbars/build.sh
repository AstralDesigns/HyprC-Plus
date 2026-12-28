#!/usr/bin/env bash
# ═══════════════════════════════════════════════════════════════════════════
#  hc-hyprbars/build.sh — build and self-check the HyprCandy hyprbars fork.
#
#  Fork of hyprbars at tag v0.57.0, the release cut against this desktop's
#  hyprland API. What the fork changes, why the button actions are spelled the way
#  they are, and how a bar gets onto a machine: BAR.md (here) and
#  PACKAGING-hc-hyprbars.md (two levels up, in the dotfiles repo root).
#
#  MODES
#    ./build.sh              invariants + compile + stamp
#    ./build.sh --check      invariants only (no compiler, fast)
#    ./build.sh --need       exit 0 when a rebuild is required, 1 when current
#    ./build.sh --install    invariants + compile + (re)load into the session
#    ./build.sh --uninstall  unload from the running session
#
#  DO NOT run --install / --uninstall against a live session: unloading hc-hyprbars
#  mid-session has crashed Hyprland into safe mode twice on 0.57.2 (decorations
#  outlive the unload). Build, then log out and back in; hyprviz.lua loads it at startup.
#
#  ENV — all optional. The path overrides exist so check-nonvacuity.py can point the
#  gates at a mutated copy; the live tree is never edited to prove a gate fires.
#    HC_HYPRBARS_SRC=DIR     run the invariants against a copy of the sources
#    HC_HYPRBARS_OUT=FILE    override the output .so path
#    HC_HYPRVIZ=FILE         another hyprviz.lua (config gates)
#    HC_LAYERRULES=FILE      layer rules, checked by I21
#    HC_WINDOWRULES=FILE     scratchpad rule, checked by I23
#    HC_STATESCRIPT=FILE     state renderer, checked by I23 and I24
#    HC_UNITS=DIR            systemd user units, checked by I26
#    HC_FIRSTBOOT=FILE       ISO first-login pass, checked by I26
#    HC_CANDYUPDATE=FILE     updater script, checked by I26
#    HC_DOCKQML=FILE         dock source I27 reads for the float parity target
#    HC_STRICT_DESKTOP_BLUR=1
#                            re-enables the retired blur half of I21. Off by default:
#                            the header bleed it was written for was the missing stencil
#                            write-mask reset (I22), not the blur. Run it to bisect a
#                            bleed report on a build that may have lost that line.
#    HC_HYPRBARS_SKIP_CONFIG=1
#                            source gates only. The config gates judge the *consumer*
#                            tree, which on a user's machine is their own edited copy;
#                            hc-hyprbars-sync.service sets this so a personal
#                            layer-rules.lua can never veto the rebuild that puts the bar
#                            back. Never set it for a maintainer's build.
#    HC_HYPRBARS_HYPR_SHIPPED=1
#                            declares the bar's ~/.config/hypr side has reached every
#                            desktop, so the updater may close the delivery path again.
#                            Set it as part of that cleanup, not before it.
#    HC_GATE_ALL=1           puts the retired groups (I16-I25, I17-I24) back in the
#                            default set for a full visual regression report.
#                            check-nonvacuity.py pins it on, so they stay exercised.
#    HC_GATE_CANDYUPDATE=1   also judge Candy_Update.sh. Maintainer-side only: the updater
#                            is not shipped from the dotfiles repo, so on a user desktop
#                            these checks have nothing to look at.
# ═══════════════════════════════════════════════════════════════════════════
set -uo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SRC="${HC_HYPRBARS_SRC:-$DIR}"
# The load/unload path is matched by hyprland as a *string*, and it happily loads the
# same .so twice when the spellings differ (~/.config/quickshell is a symlink into
# ~/.hyprcandy here, so `pwd` and $HOME/.config name the same file differently: measured
# to yield two live plugin instances). Every load therefore goes through this one
# spelling, the same one hyprviz.lua's `home("/...")` builds.
INSTALLED="${HOME}/.config/quickshell/bar/hc-hyprbars/hc-hyprbars.so"
OUT="${HC_HYPRBARS_OUT:-$INSTALLED}"
STAMP="$DIR/.hc-hyprbars-built-from"
HYPRVIZ="${HC_HYPRVIZ:-${HOME}/.config/hypr/hyprviz.lua}"
WINDOWRULES="${HC_WINDOWRULES:-${HOME}/.config/hypr/window-rules.lua}"
STATESCRIPT="${HC_STATESCRIPT:-${HOME}/.config/quickshell/bar/scripts/hyprland-lua-state.sh}"
HYPRLANDLUA="${HC_HYPRLANDLUA:-${HOME}/.config/hypr/hyprland.lua}"
DOCKQML="${HC_DOCKQML:-${HOME}/.config/quickshell/bar/DockWindow.qml}"
UNITS="${HC_UNITS:-${HOME}/.hyprcandy/.config/systemd/user}"
FIRSTBOOT="${HC_FIRSTBOOT:-${HOME}/.hyprcandy/.firstboot.sh}"
# A running desktop gets the updater clone at ~/.hyprcandy/candyinstall, the maintainer's
# tree keeps it as .candyinstall. Whichever exists is the file to judge.
if [ -n "${HC_CANDYUPDATE:-}" ]; then
    CANDYUPDATE="$HC_CANDYUPDATE"
else
    for CANDYUPDATE in "${HOME}/.hyprcandy/.candyinstall/Candy_Update.sh" \
                       "${HOME}/.hyprcandy/candyinstall/Candy_Update.sh"; do
        [ -f "$CANDYUPDATE" ] && break
    done
fi
SOURCES=(main.cpp barDeco.cpp BarPassElement.cpp)
HEADERS=(barDeco.hpp globals.hpp BarPassElement.hpp)

MODE="build"
case "${1:-}" in
    --check) MODE="check" ;;
    --need) MODE="need" ;;
    --install) MODE="install" ;;
    --uninstall) MODE="uninstall" ;;
    "") ;;
    *) printf 'usage: %s [--check|--need|--install|--uninstall]\n' "$0" >&2; exit 2 ;;
esac

ERRORS=0
fail() { printf '  FAIL %s\n' "$1" >&2; ERRORS=$((ERRORS + 1)); }
ok() { printf '  ok   %s\n' "$1"; }

# ═══════════════════════════════════════════════════════════════════════════
#  Invariants. Each one corresponds to a way this fork silently stops doing the
#  thing it exists for; none of them are style checks.
# ═══════════════════════════════════════════════════════════════════════════
check_sources() {
    printf '== fork sources (%s)\n' "$SRC"
    local f missing=0
    for f in "${SOURCES[@]}" "${HEADERS[@]}"; do
        [ -f "$SRC/$f" ] || { fail "missing $f"; missing=1; }
    done
    [ "$missing" -eq 0 ] || return 1

    # I1 — the rename has to be complete. A leftover "plugin:hyprbars:" key
    # would be rejected by addConfigValueV2 (the name must start with plugin:
    # and belongs to whoever registers it first), and a leftover Lua namespace
    # would make the config's add_button calls land on the wrong plugin.
    if grep -qn 'plugin:hyprbars:' "$SRC"/*.cpp "$SRC"/*.hpp; then
        fail "unrenamed config namespace 'plugin:hyprbars:' still present"
    else
        ok "config namespace renamed to plugin:hc_hyprbars:"
    fi
    if grep -qn '"hyprbars:' "$SRC"/*.cpp; then
        fail "unrenamed rule effect 'hyprbars:...' still present"
    else
        ok "rule effects renamed to hc-hyprbars:..."
    fi
    if grep -qn 'addLuaFunction(PHANDLE, "hyprbars"' "$SRC/main.cpp"; then
        fail "unrenamed Lua namespace addLuaFunction(..., \"hyprbars\", ...)"
    else
        ok "Lua namespace renamed"
    fi
    # The Lua namespace is looked up as hl.plugin.<ns>.<name>, so it has to be a
    # valid Lua identifier. A hyphenated one is not rejected loudly: it simply
    # never shows up in hl.plugin, and the bar silently ends up with no buttons.
    local LUANS
    LUANS="$(grep -o 'addLuaFunction(PHANDLE, "[^"]*"' "$SRC/main.cpp" | sed 's/.*, "//; s/"//' | sort -u)"
    if [ "$LUANS" = "hc_hyprbars" ]; then
        ok "Lua namespace hc_hyprbars is a valid Lua identifier"
    else
        fail "Lua namespace is not exactly hc_hyprbars (got: ${LUANS:-none}) — hl.plugin cannot address a hyphenated name"
    fi

    # I2 — the decoration display name is compared as a string in two files.
    # If they drift, onNewWindow's dedupe never matches and every window gets
    # a second bar stacked on the first (visible doubling, not a crash).
    local deco init
    deco="$(grep -c 'return "HcHyprbar";' "$SRC/barDeco.cpp")"
    init="$(grep -c 'getDisplayName() == "HcHyprbar"' "$SRC/main.cpp")"
    if [ "$deco" = "1" ] && [ "$init" = "1" ]; then
        ok "decoration display name pairs on \"HcHyprbar\""
    else
        fail "display name mismatch (barDeco.cpp:$deco main.cpp:$init must both be 1)"
    fi

    # I3 — the injection is the fork's reason to exist.
    if grep -qn 'spawn(expandButtonCmd(b.cmd' "$SRC/barDeco.cpp"; then
        ok "button commands are expanded against the bar's own window"
    else
        fail "doButtonPress does not inject the window into the button command"
    fi
    if grep -qn 'executor()->spawn(b.cmd)' "$SRC/barDeco.cpp"; then
        fail "raw spawn(b.cmd) still reachable (per-window targeting lost)"
    else
        ok "no un-injected button spawn left"
    fi
    grep -qn '{selector}' "$SRC/barDeco.cpp" && grep -qn '{address}' "$SRC/barDeco.cpp" \
        && ok "action tokens {address} and {selector} both substituted" \
        || fail "an action token ({address}/{selector}) is missing from expandButtonCmd"

    # I4 — inactive bar colour must be registered AND read, otherwise the
    # Control Center's border sliders write a config key nobody consumes.
    grep -qn '"plugin:hc_hyprbars:bar_color_inactive"' "$SRC/main.cpp" \
        && ok "bar_color_inactive is a registered config value" \
        || fail "bar_color_inactive is not registered"
    grep -qn 'addConfigValueV2(PHANDLE, g_pGlobalState->config.barColorInactive)' "$SRC/main.cpp" \
        && ok "bar_color_inactive is added to the config tree" \
        || fail "bar_color_inactive is never added to the config tree"
    grep -qn 'SELECTEDBARCOLOR' "$SRC/barDeco.cpp" \
        && ok "render pass picks the active/inactive bar colour" \
        || fail "render pass never consults the inactive bar colour"

    # I5 — upstream's ABI guard must stay. It is what turns a hyprland update
    # into a visible notification instead of a compositor crash.
    grep -qn '__hyprland_api_get_client_hash' "$SRC/main.cpp" \
        && ok "hyprland ABI self-check intact" \
        || fail "ABI self-check removed (a hyprland update would now crash the session)"

    # ── I16..I25: retired to opt-in (HC_GATE_ALL=1) ──────────────────────────────
    # The band/bl/stencil/junction and button-inset internals. Each shipped, each was proven
    # in both directions by check-nonvacuity.py, and the sources they read have not moved
    # since - so they no longer belong on every build. Kept rather than deleted: bisecting a
    # header-bleed, a junction seam or a corner-crowd report means running exactly these, and
    # the driver still runs them (it pins HC_GATE_ALL=1 per case). Nothing here is lost, and
    # nothing outside this block depends on it.
    if [ "${HC_GATE_ALL:-0}" = 1 ]; then
    # I16 — the opaque-header edit. bar_opaque has to be registered *and* read by
    # both places that consult the window alpha: renderPass() draws the band, but
    # needsLiveBlur() decides whether hyprland renders what is behind it. Leaving
    # the second one out keeps paying for a blur pass through a solid rectangle.
    grep -qn '"plugin:hc_hyprbars:bar_opaque"' "$SRC/main.cpp" \
        && ok "bar_opaque is a registered config value" \
        || fail "bar_opaque is not registered"
    grep -qn 'addConfigValueV2(PHANDLE, g_pGlobalState->config.barOpaque)' "$SRC/main.cpp" \
        && ok "bar_opaque is added to the config tree" \
        || fail "bar_opaque is never added to the config tree"
    grep -qn 'barOpaque->value() ? 1.F : a' "$SRC/barDeco.cpp" \
        && ok "render pass draws the band at its own alpha" \
        || fail "render pass still multiplies the band by the window alpha"
    grep -qn 'config.barOpaque->value())' "$SRC/BarPassElement.cpp" \
        && ok "needsLiveBlur agrees with the opaque band" \
        || fail "needsLiveBlur still asks for blur behind an opaque band"

    # I19 — the band opts out of the render-pass simplifier. CRenderPass::simplify() can
    # discard an element whose damage is covered by a later element's opaqueRegion(), and a
    # discarded band shows whatever is below the window in the shape of the damage. Both
    # files are checked because a mistyped signature silently keeps the base-class default
    # of false. NOTE: this was written as the fix for the header bleed and was measured not
    # to be it (the bleed survived a full repaint with this code live) — the cause is the
    # blurred desktop layer, gated by I21. Kept as a defensive opt-out, not as the fix.
    grep -qn 'disableSimplification(Render::CRenderContext&) override' "$SRC/BarPassElement.hpp" \
        && ok "bar pass element declares the simplifier opt-out" \
        || fail "BarPassElement.hpp does not override disableSimplification (band can be dropped)"
    if awk '/CBarPassElement::disableSimplification/,/^}/' "$SRC/BarPassElement.cpp" | grep -q 'return true;'; then
        ok "bar pass element returns true from disableSimplification"
    else
        fail "disableSimplification does not return true (band can still be dropped from the plan)"
    fi

    # I22 — the band/client junction keeps upstream's stencil cutout: a strip extending ROUNDING
    # * 3 past the bar with the client cut back out of it, because renderRect rounds all four
    # corners and 0.57.2's SRectRenderData has no per-corner radius. The load-bearing part is the
    # glStencilMask(0xFF) ahead of the clear: without it an earlier pass (the blur a floating
    # window gets) can leave the stencil write mask at 0, which makes the clear and the cutout
    # silent no-ops and discards the band. Checked first and hardest.
    if ! grep -qn 'glStencilMask(0xFF);' "$SRC/barDeco.cpp"; then
        fail "no glStencilMask(0xFF) before the stencil clear (floating/dialog bars get clipped by other windows' marks)"
    else
        local MASKLINE CLEARLINE
        MASKLINE="$(grep -n 'glStencilMask(0xFF);' "$SRC/barDeco.cpp" | head -n1 | cut -d: -f1)"
        CLEARLINE="$(grep -n 'glClear(GL_STENCIL_BUFFER_BIT);' "$SRC/barDeco.cpp" | head -n1 | cut -d: -f1)"
        if [ -n "$CLEARLINE" ] && [ "$MASKLINE" -lt "$CLEARLINE" ]; then
            ok "stencil write mask is restored before the clear that depends on it"
        else
            fail "glStencilMask(0xFF) does not precede glClear(GL_STENCIL_BUFFER_BIT) (clear is a no-op when a blur pass left the mask at 0)"
        fi
    fi
    grep -qn 'DECOBOX.h + ROUNDING \* 3 /\* to fill the bottom cuz we can.t disable rounding there \*/' "$SRC/barDeco.cpp" \
        && ok "bar box is extended to cover the client's rounded top corners" \
        || fail "bar box no longer extends past the bar (square band corners at the client junction)"
    grep -qn 'renderRect(ctx, titleBarBox, color' "$SRC/barDeco.cpp" \
        && ok "band is drawn into the extended bar box" \
        || fail "band is not drawn into the extended bar box (the strip that fills the junction is gone)"
    grep -qn 'CBox cutout = {DECOBOX.x - pMonitor->m_position.x + 1, DECOBOX.y - pMonitor->m_position.y + DECOBOX.h + BARBORDER' "$SRC/barDeco.cpp" \
        && ok "client cutout is derived from the decoration box" \
        || fail "cutout is not derived from DECOBOX (upstream builds it from position(), which double-counts floatingOffset for floating windows)"
    if grep -qn 'const auto BARBORDER = PRECEDENCE ? 0 : PWINDOW->presentation().borderSize();' "$SRC/barDeco.cpp"; then
        ok "cutout top honours bar_precedence_over_border"
    else
        fail "cutout top ignores bar_precedence_over_border"
    fi
    # The hole must be marked, not painted, and the band must be tested against it.
    if grep -Eqn 'if \(scaledRounding > 0\)' "$SRC/barDeco.cpp" && grep -qn 'glColorMask(GL_FALSE, GL_FALSE, GL_FALSE, GL_FALSE);' "$SRC/barDeco.cpp"; then
        ok "cutout is drawn with the colour mask off"
    else
        fail "cutout draw is not colour-masked (the hole would paint black over the client)"
    fi
    grep -qn 'glStencilFunc(GL_NOTEQUAL, 1, -1);' "$SRC/barDeco.cpp" \
        && ok "band render is cut by the stencil" \
        || fail "band render does not test against the cutout stencil"
    # State left behind leaks into every later pass, which is how this bug hid for so long.
    if awk '/cleanup stencil/,/^    }/' "$SRC/barDeco.cpp" | grep -q 'setCapStatus(GL_STENCIL_TEST, false);' \
        && awk '/cleanup stencil/,/^    }/' "$SRC/barDeco.cpp" | grep -q 'glStencilFunc(GL_ALWAYS, 1, 0xFF);'; then
        ok "stencil state is cleaned up after the band"
    else
        fail "stencil state is not restored after the band render (later passes inherit the test)"
    fi
    # Guard against the corner-patch approach creeping back: it squares the window's own top
    # corner once scaledRounding reaches the band height, and it is dead code with the strip back.
    if grep -qn 'PATCHH\|bandBox' "$SRC/barDeco.cpp"; then
        fail "a square junction patch is back (it squares the client's rounded corner at large rounding)"
    else
        ok "no square patch is drawn over the junction"
    fi

    # I25 — the button row keeps its distance from the window's rounded corner. Upstream starts the
    # row bar_padding from the edge, which parks the outer traffic light on top of the corner arc at
    # the radii the Control Center's rounding slider reaches (at rounding=20, border=3, bar_height=22,
    # 12px buttons the arc has receded 8.7px by the time it reaches the disc's top edge, past the 6px
    # padding). buttonRowInset() follows the arc instead, floored at bar_padding so low rounding is
    # unchanged. The invariant that matters is that all four geometry sites agree: the discs, the
    # icons, the press hit box and the hover damage box. One of them drifting back to the raw padding
    # either moves a disc off its click target or re-crowds the corner.
    grep -qn 'float buttonRowInset() const;' "$SRC/barDeco.hpp" \
        && ok "buttonRowInset is declared" \
        || fail "buttonRowInset is not declared in barDeco.hpp"
    local INSETS
    INSETS="$(grep -c 'buttonRowInset()' "$SRC/barDeco.cpp")"
    if [ "$INSETS" -ge 5 ]; then
        ok "button row inset is used at every geometry site ($INSETS)"
    else
        fail "only $INSETS button geometry sites derive their inset (discs, icons, press box and hover box must agree)"
    fi
    if grep -Eqn 'getVisibleButtonCount\(BARBUTTONPADDING, BARPADDING' "$SRC/barDeco.cpp"; then
        fail "visible-button count still reserves the raw padding (a button can be drawn over the corner and stay clickable)"
    else
        ok "visible-button count reserves the arc-aware inset"
    fi
    if awk '/float CHyprBar::buttonRowInset/,/^}/' "$SRC/barDeco.cpp" | grep -Fq 'presentation().rounding() + (PRECEDENCE ? 0 : PWINDOW->presentation().borderSize())'; then
        ok "button inset tracks the band's own corner radius"
    else
        fail "button inset does not track the band's corner radius (it drifts from the curve it is avoiding)"
    fi
    if awk '/float CHyprBar::buttonRowInset/,/^}/' "$SRC/barDeco.cpp" | grep -q 'std::sqrt'; then
        ok "inset is derived from the corner arc"
    else
        fail "inset is no longer arc-derived (a fixed bump either crowds high radii or wastes space at low ones)"
    fi
    if awk '/float CHyprBar::buttonRowInset/,/^}/' "$SRC/barDeco.cpp" | grep -q 'std::max((float)PADDING'; then
        ok "inset never shrinks below bar_padding"
    else
        fail "inset can drop below bar_padding (buttons get closer to the edge than the config asks at low rounding)"
    fi
    if awk '/float CHyprBar::buttonRowInset/,/^}/' "$SRC/barDeco.cpp" | grep -q 'std::min(LIMIT'; then
        ok "inset is bounded by the bar's own height"
    else
        fail "inset is unbounded (a hand-set decoration:rounding walks the button row into the title)"
    fi
    if grep -q 'bool CHyprBar::doButtonPress(Config::INTEGER barPadding' "$SRC/barDeco.cpp"; then
        fail "doButtonPress takes its inset from the caller again (press box and drawn discs can drift apart)"
    else
        ok "press hit box derives its own inset"
    fi

    fi

    # I28 — the float disc's align = "left" is only decoration unless the binary parses the key
    # and each geometry site consults it. One assertion for the whole path, because the failure
    # is silent both ways: an unparsed key leaves the disc in the traffic-light row, and a loop
    # that still reads the global puts the click target somewhere else than the drawn disc.
    if grep -q 'std::string          align' "$SRC/globals.hpp" \
       && grep -q 'lua_getfield(L, 1, "align")' "$SRC/main.cpp" \
       && [ "$(grep -c 'buttonOnRight(' "$SRC/barDeco.cpp")" -ge 4 ]; then
        ok "per-button align is parsed and honoured at every geometry site"
    else
        fail "per-button align is incomplete (needs the struct field, the Lua parse, and buttonOnRight at 3 loops + its definition)"
    fi

    return "$ERRORS"
}

check_config() {
    # These are the *consumer* side of the fork: the buttons live in the
    # generated hyprviz.lua, so build-time checking of the .so alone would
    # happily ship a bar whose minimize button does nothing.
    printf '== shipped config (%s)\n' "$HYPRVIZ"
    if [ ! -f "$HYPRVIZ" ]; then
        fail "hyprviz.lua not found"
        return 1
    fi
    if ! grep -q 'hc-hyprbars' "$HYPRVIZ"; then
        fail "hyprviz.lua has no hc-hyprbars bar section"
    else
        ok "hyprviz.lua declares an hc-hyprbars bar section"
    fi

    # I6 — the park target must be the bare special: form MinimizeState.qml
    # uses. 'name:hidden' creates a decoy desktop; 'special:minimized' is a
    # different park the dock also recognises but the shell does not animate.
    if grep -q "workspace = 'special:hidden'" "$HYPRVIZ"; then
        ok "bar minimize parks on special:hidden"
    else
        fail "bar minimize does not park on special:hidden"
    fi

    # I7 — legacy dispatch spelling is a silent no-op on 0.57.
    if grep -Eq 'hyprctl dispatch +(movetoworkspacesilent|movetoworkspace|togglespecialworkspace)' "$HYPRVIZ"; then
        fail "bar action uses a legacy 'hyprctl dispatch <name> <arg>' form (no-op on 0.57)"
    else
        ok "no legacy dispatch form in the bar actions"
    fi

    # I8 — buttons are drawn right-to-left in the order they are added, so the
    # close button must be added first for "minimize before close".
    local close_line min_line
    close_line="$(grep -n 'icon *= *"×"' "$HYPRVIZ" | head -1 | cut -d: -f1)"
    min_line="$(grep -n 'icon *= *"–"' "$HYPRVIZ" | head -1 | cut -d: -f1)"
    if [ -z "$close_line" ] || [ -z "$min_line" ]; then
        fail "bar section does not declare both shipped buttons (close + minimize)"
    elif [ "$close_line" -lt "$min_line" ]; then
        ok "close added before minimize (minimize sits left of close)"
    else
        fail "button order inverted: minimize is added before close"
    fi

    # I9 — titles off, as shipped.
    if grep -q 'bar_title_enabled *= *false' "$HYPRVIZ"; then
        ok "bar titles off by default"
    else
        fail "bar_title_enabled is not false in the bar section"
    fi

    # I10 — the plugin has to be loaded by absolute path; hyprpm is not used.
    if grep -q 'hc-hyprbars/hc-hyprbars.so' "$HYPRVIZ" && grep -q 'plugin load' "$HYPRVIZ"; then
        ok "hyprviz.lua loads the fork by absolute path"
    else
        fail "hyprviz.lua never loads hc-hyprbars.so"
    fi

    # I15 — the config namespace must be spelled the way Hyprland stores it (hc_hyprbars). A
    # ["hc-hyprbars"] key resolves to nothing: every bar setting is dropped as `unknown config
    # key` and the plugin renders with compile-time defaults and no buttons. That is the failure
    # this fork actually hit; the mechanism is in BAR.md, "Two traps that cost hours".
    # (Comment lines are excluded: both files document the bad spelling.)
    if grep -n '\["hc-hyprbars"\]' "$HYPRVIZ" | grep -vq '^[0-9]*:[[:space:]]*--'; then
        fail "hyprviz.lua writes the plugin config under a hyphenated key — hyprland stores it as plugin.hc_hyprbars.* so the write is dropped"
    elif ! grep -q 'hc_hyprbars = {' "$HYPRVIZ"; then
        fail "hyprviz.lua has no 'hc_hyprbars = {' config block"
    else
        ok "bar config block uses the hc_hyprbars spelling hyprland stores"
    fi
    # The Control Center's generated state file writes the same keys, so it is
    # covered by the same rule. It is also guarded, because on the first parse of
    # a fresh session the plugin is not loaded yet (it loads at hyprland.start).
    local renderer="${DIR}/../scripts/hyprland-lua-state.sh"
    if [ ! -f "$renderer" ]; then
        fail "state renderer not found at $renderer"
    elif grep -n '\["hc-hyprbars"\]' "$renderer" | grep -vq '^[0-9]*:[[:space:]]*#'; then
        fail "state renderer emits the hyphenated config key (dropped by hyprland)"
    elif ! grep -q 'if hl.plugin and hl.plugin.hc_hyprbars then' "$renderer"; then
        fail "state renderer emits bar config unguarded — unknown config key on every boot"
    else
        ok "state renderer writes guarded hc_hyprbars bar colours"
    fi

    # I11 — the add_button calls must be guarded: on a boot where the .so is
    # not loaded yet, hl.plugin["hc-hyprbars"] is nil and an unguarded call is
    # a Lua error that aborts the entire config (emergency config on next start).
    # Structural check: a guard on the plugin namespace must appear before the
    # first real (non-comment) add_button.
    local guard_line call_line
    guard_line="$(grep -n 'hl\.plugin.*hc_hyprbars' "$HYPRVIZ" | grep -v ':[[:space:]]*--' | head -1 | cut -d: -f1)"
    call_line="$(grep -n 'add_button' "$HYPRVIZ" | grep -v ':[[:space:]]*--' | head -1 | cut -d: -f1)"
    if [ -n "$guard_line" ] && [ -n "$call_line" ] && [ "$guard_line" -lt "$call_line" ] \
       && awk -v a="$guard_line" -v b="$call_line" '
            NR > a && NR < b && /^[[:space:]]*if[[:space:]]+[A-Za-z_][A-Za-z0-9_]*[[:space:]]+then/ { found = 1 }
            END { exit !found }' "$HYPRVIZ"; then
        ok "add_button is guarded by a plugin-namespace presence check"
    else
        fail "add_button is not guarded by a plugin-namespace presence check (unguarded = fatal config error when the .so is absent)"
    fi

    # ── I17..I24: retired to opt-in (HC_GATE_ALL=1) ──────────────────────────────
    # The shipped look (solid header, traffic-light colours, zoom semantics), the desktop
    # layer's click-through rule, the scratchpad border bridge and the colour derivation.
    # All confirmed on a live session and unchanged since; they stay reachable for a visual
    # regression report, and the driver keeps proving them by pinning the flag on.
    if [ "${HC_GATE_ALL:-0}" = 1 ]; then
    # I17 — the shipped look: solid header, macOS traffic lights, same discs whether
    # or not the window has focus. inactive_button_color is what would repaint them.
    if grep -q 'bar_opaque *= *true' "$HYPRVIZ"; then
        ok "bar_opaque is on in the shipped config"
    else
        fail "bar_opaque is not set true in hyprviz.lua (header stays see-through)"
    fi
    if grep -q 'bg_color *= *"rgba(ff5f56ff)"' "$HYPRVIZ" && grep -q 'bg_color *= *"rgba(ffbd2eff)"' "$HYPRVIZ"; then
        ok "close is macOS red and minimize is macOS yellow"
    else
        fail "the shipped buttons are not the macOS traffic-light colours (ff5f56 / ffbd2e)"
    fi
    if grep -n 'inactive_button_color[[:space:]]*=' "$HYPRVIZ" | grep -vq '^[0-9]*:[[:space:]]*--'; then
        fail "inactive_button_color is set — it repaints both discs grey when the window loses focus"
    else
        ok "no inactive_button_color, so the traffic lights keep their colour unfocused"
    fi

    # I20 — the green zoom disc: added after minimize (so it sits left of yellow), targeted at the
    # bar's own window, and mode 'maximized' rather than true fullscreen. A bare dispatcher would
    # hit whatever is focused, and FSMODE_FULLSCREEN drops decorations - the bar disappears and the
    # disc that put the window there is unreachable (measured: fs=2 leaves no bar pixels in the top
    # 60 rows). 'maximized' fills the work area and keeps the bar, which makes the disc two-way.
    local fs_line
    fs_line="$(grep -n 'icon *= *"⛶"' "$HYPRVIZ" | head -1 | cut -d: -f1)"
    if [ -z "$fs_line" ]; then
        fail "no fullscreen button (⛶) in the bar section"
    elif [ -n "$min_line" ] && [ "$min_line" -lt "$fs_line" ]; then
        ok "zoom added after minimize (green sits left of yellow)"
    else
        fail "zoom button is added before minimize (disc order inverted)"
    fi
    grep -qF "hl.dsp.window.fullscreen({ window = '{selector}', mode = 'maximized', action = 'toggle' })" "$HYPRVIZ" \
        && ok "zoom button toggles its own window maximized, keeping the bar" \
        || fail "zoom action is not the {selector}-targeted mode='maximized' toggle (a bare fullscreen hides the bar and strands the window)"
    grep -q 'bg_color *= *"rgba(28c840ff)"' "$HYPRVIZ" \
        && ok "zoom is macOS green" \
        || fail "zoom button is not macOS green (28c840)"

    # I21 — the desktop layer must be click-through (ignore_alpha). Without it the quickshell
    # desktop surface swallows the pointer over its whole extent, so the bar's own clicks and the
    # desktop icons underneath both go dead. The blur half of this gate is retired behind
    # HC_STRICT_DESKTOP_BLUR=1: the bleed it was written for was the missing stencil write-mask
    # reset (I22), not the blur, so desktop blur is now a taste choice.
    local LAYERRULES="${HC_LAYERRULES:-${HOME}/.config/hypr/layer-rules.lua}"
    local dsk
    # Lua comments are stripped first: the rule's own explanatory comment quotes the
    # very strings being grepped, which would make the gate read its own prose as config.
    dsk="$(awk 'BEGIN{RS="hl[.]layer_rule"} /namespace[[:space:]]*=[[:space:]]*"?quickshell:desktop/ {print}' "$LAYERRULES" 2>/dev/null | grep -v '^[[:space:]]*--')"
    if [ ! -f "$LAYERRULES" ]; then
        fail "layer rules not found at $LAYERRULES (desktop blur invariant unchecked)"
    elif [ -z "$dsk" ]; then
        fail "no layer rule matches the quickshell:desktop namespace"
    elif [ "${HC_STRICT_DESKTOP_BLUR:-0}" = "1" ] && printf '%s' "$dsk" | grep -Eq 'blur[[:space:]]*=[[:space:]]*true'; then
        fail "quickshell:desktop is blurred with HC_STRICT_DESKTOP_BLUR=1 (historically the header bleed; needs the I22 stencil mask reset)"
    elif ! printf '%s' "$dsk" | grep -Eq 'ignore_alpha'; then
        fail "quickshell:desktop has no ignore_alpha rule — desktop clicks would be swallowed"
    else
        ok "desktop layer is click-through, so the bar keeps its own clicks"
    fi

    # I23 — the Control Center's border picker has to reach the scratchpad rule. Three
    # separate ways this silently does nothing, all of them invisible at runtime: the state
    # renderer never writes the global, the rule never reads it, or the file that defines it
    # is loaded *after* the rule that consumes it (Lua globals do not back-date). The
    # `or primary_container` fallback is checked too — without it a fresh install, where no
    # picker has been touched yet, hands Hyprland `border_color = nil`.
    if [ ! -f "$WINDOWRULES" ]; then
        fail "window rules not found at $WINDOWRULES (scratchpad border invariant unchecked)"
    elif [ ! -f "$STATESCRIPT" ]; then
        fail "state renderer not found at $STATESCRIPT (scratchpad border invariant unchecked)"
    elif ! grep -q 'hc_scratchpad_border or primary_container' "$WINDOWRULES"; then
        fail "windowrule-2 does not read hc_scratchpad_border (scratchpad border stays static)"
    elif ! grep -q 'border_color = primary_container,' "$WINDOWRULES"; then
        ok "scratchpad rule has no static border_color left"
    else
        fail "windowrule-2 still sets a static border_color"
    fi
    grep -q "printf 'hc_scratchpad_border = %s" "$STATESCRIPT" \
        && ok "state renderer publishes hc_scratchpad_border" \
        || fail "state renderer never writes hc_scratchpad_border"
    if [ -f "$HYPRLANDLUA" ]; then
        local sord word
        sord="$(grep -n 'hyprviz-state' "$HYPRLANDLUA" | head -1 | cut -d: -f1)"
        word="$(grep -n 'window-rules' "$HYPRLANDLUA" | head -1 | cut -d: -f1)"
        if [ -z "$sord" ] || [ -z "$word" ]; then
            fail "hyprland.lua load order for the scratchpad border bridge is unresolvable"
        elif [ "$sord" -lt "$word" ]; then
            ok "state file is loaded before the window rules that read it"
        else
            fail "hyprviz-state.lua loads after window-rules.lua — hc_scratchpad_border would be nil"
        fi
    fi

    # I24 — the bar colours are *derived* from the Desktop-tab border pickers. The Control Center
    # has no bar-colour control, so if the state renderer stops reading active_border /
    # inactive_border the bar silently detaches from the border and becomes a setting nobody can
    # reach. Both wrong spellings fail silently (hyphenated key never matches; unguarded write
    # hits a parse where the plugin's keys are not registered yet) — BAR.md has the detail.
    grep -q 'render_plugin_block "\$active_border" "\$inactive_border"' "$STATESCRIPT" \
        && ok "bar colours are driven by the border state" \
        || fail "bar colours are no longer derived from the border pickers (they became unreachable)"
    if grep -q 'bar_color = %s' "$STATESCRIPT" && grep -q 'bar_color_inactive = %s' "$STATESCRIPT"; then
        ok "both the active and the inactive bar colour are emitted"
    else
        fail "the state renderer emits only one of bar_color / bar_color_inactive"
    fi
    # (the negative check only looks at emitted lines — the comment above the function names
    # the wrong spelling on purpose to explain why it is wrong)
    if grep -q 'hc_hyprbars = {' "$STATESCRIPT" && ! grep -F 'printf' "$STATESCRIPT" | grep -qF '["hc-hyprbars"]'; then
        ok "the plugin table key is the underscore spelling hc_hyprbars"
    else
        fail "the plugin table key is not hc_hyprbars (a hyphenated key never matches the config tree)"
    fi
    grep -qF 'if hl.plugin and hl.plugin.hc_hyprbars then' "$STATESCRIPT" \
        && ok "the bar config write is guarded by the plugin namespace" \
        || fail "the bar config write is unguarded (unknown config key on every boot without the plugin)"
    fi

    # I29 — the shipped baseline is a *pair*: the bar colour must come from the same variable
    # as the border colour it tracks. I24 only covers the Control Center path, which writes
    # both sides from one expression, so a one-sided edit of the static baseline is invisible
    # to it and desyncs exactly the case the state file cannot save: a fresh install, where no
    # hyprviz-state.lua exists yet. (Seen on this tree: the border moved to color4 /
    # inverse_primary while the bar stayed on color5 / background.)
    local B_ACTIVE B_INACTIVE BAR_ACTIVE BAR_INACTIVE
    B_ACTIVE="$(grep -m1 -- 'active_border *=' "$HYPRVIZ" | sed -E 's/.*=[[:space:]]*([a-zA-Z_0-9]+).*/\1/')"
    B_INACTIVE="$(grep -m1 -- 'inactive_border *=' "$HYPRVIZ" | sed -E 's/.*=[[:space:]]*([a-zA-Z_0-9]+).*/\1/')"
    BAR_ACTIVE="$(grep -m1 -- 'bar_color *= *coloror(' "$HYPRVIZ" | sed -E 's/.*coloror\(([a-zA-Z_0-9]+).*/\1/')"
    BAR_INACTIVE="$(grep -m1 -- 'bar_color_inactive *= *coloror(' "$HYPRVIZ" | sed -E 's/.*coloror\(([a-zA-Z_0-9]+).*/\1/')"
    if [ -z "$B_ACTIVE" ] || [ -z "$B_INACTIVE" ] || [ -z "$BAR_ACTIVE" ] || [ -z "$BAR_INACTIVE" ]; then
        fail "cannot read the shipped border/bar colour baseline out of $HYPRVIZ"
    elif [ "$B_ACTIVE" = "$BAR_ACTIVE" ] && [ "$B_INACTIVE" = "$BAR_INACTIVE" ]; then
        ok "the shipped bar baseline tracks the shipped border baseline ($B_ACTIVE / $B_INACTIVE)"
    else
        fail "bar baseline ($BAR_ACTIVE / $BAR_INACTIVE) is not the border baseline ($B_ACTIVE / $B_INACTIVE)"
    fi

    # I30 — the first-paint pre-fill. The plugin's keys cannot exist before it registers, so
    # without a write between `plugin load` and `hyprctl reload` every bar paints from the
    # compiled default for one whole reload. Two things are checked: the write must go through
    # `hyprctl eval` + hl.config, because this build rejects `hyprctl keyword` with "unknown
    # request" and exit status 0 (measured on 0.57.2, and it rejects general:gaps_in too, so a
    # keyword-based pre-fill is invisible); and it must name the same variables as the border,
    # which is the same parity rule as I29 applied to the second copy of the pair.
    local PRE_ACTIVE PRE_INACTIVE
    PRE_ACTIVE="$(grep -m1 -- "hyprctl eval 'hl.config({plugin={hc_hyprbars" "$HYPRVIZ" | sed -E 's/.*bar_color=([a-zA-Z_0-9]+).*/\1/')"
    PRE_INACTIVE="$(grep -m1 -- "hyprctl eval 'hl.config({plugin={hc_hyprbars" "$HYPRVIZ" | sed -E 's/.*bar_color_inactive=([a-zA-Z_0-9]+).*/\1/')"
    if grep -q -- 'hyprctl keyword plugin:hc_hyprbars' "$HYPRVIZ"; then
        fail "the loader pre-fills with 'hyprctl keyword', which this build rejects (silent no-op)"
    elif [ "$PRE_ACTIVE" = "$B_ACTIVE" ] && [ "$PRE_INACTIVE" = "$B_INACTIVE" ]; then
        ok "the loader pre-fills both bar colours through hyprctl eval ($PRE_ACTIVE / $PRE_INACTIVE)"
    else
        fail "the first-paint pre-fill is missing or names other variables ($PRE_ACTIVE / $PRE_INACTIVE vs $B_ACTIVE / $B_INACTIVE)"
    fi

    # ── I26: the prebuilt store actually reaches a session ──────────────────────
    # Every gate above is about what one bar looks like. This one is about whether the
    # bar exists at all after `pacman -Syu`, and it is the only group that can be
    # verified without a second machine: the fork's whole distribution story is three
    # links — stage-before-load at boot, a timer that compiles what is missing, and
    # something that enables that timer on each path a dotfiles update takes. Each link
    # fails silently and only on the *user's* machine, which is why they are checked
    # here rather than trusted.
    printf '== shipped automation (%s)\n' "$UNITS"
    SVC="$UNITS/hc-hyprbars-sync.service"
    TMU="$UNITS/hc-hyprbars-sync.timer"
    if [ ! -f "$SVC" ] || [ ! -f "$TMU" ]; then
        fail "hc-hyprbars-sync.{service,timer} are not in $UNITS (nothing rebuilds the plugin after a Hyprland bump)"
    else
        # --build, not --stage: the service is the compile path. Left on --stage it
        # would tick every 12h, find nothing and change nothing, forever.
        grep -q 'sync.sh --build' "$SVC" \
            && ok "the service runs the compile path" \
            || fail "the service does not run 'sync.sh --build'"
        # And it must reach that script through the interpreter. The mode bit does not
        # survive every path a dotfiles tree travels (an rsync without -p, a file copied
        # out of an archive), and a 126 here is invisible: the timer keeps ticking, the
        # log fills, and the bar never comes back. Measured on this tree.
        grep -Eq '^ExecStart=/usr/bin/bash[[:space:]]+%h/' "$SVC" \
            && ok "the build does not depend on sync.sh's mode bit" \
            || fail "ExecStart exec's sync.sh directly (a lost +x turns every tick into exit 126)"
        # Without the skip, build.sh's config gates judge the user's own ~/.config/hypr
        # and fail *before* the compiler runs: their edited config vetoes the fix.
        grep -q 'HC_HYPRBARS_SKIP_CONFIG=1' "$SVC" \
            && ok "the rebuild is not gated on the user's personal Hyprland config" \
            || fail "the service does not set HC_HYPRBARS_SKIP_CONFIG=1"
        # A compiler that outranks the session it exists to fix is a desktop that
        # feels frozen for the length of the build.
        grep -q '^Nice=' "$SVC" && grep -q '^IOSchedulingClass=' "$SVC" \
            && ok "the background build is de-prioritised against the session" \
            || fail "the build service is not de-prioritised (Nice= / IOSchedulingClass=)"
        # sync.sh keys everything on `hyprctl version`, which needs the session's
        # HYPRLAND_INSTANCE_SIGNATURE. Ordering is also what makes the env import land.
        grep -q 'After=hyprland-session.target' "$SVC" \
            && ok "the service is ordered after the Hyprland session" \
            || fail "the service is not ordered after hyprland-session.target (no instance signature to key a prebuilt on)"
        # A unit nothing wants is a file that looks installed and never runs.
        grep -Eq '^WantedBy=(hyprland-session|default|timers)\.target$' "$TMU" \
            && ok "the timer is wanted by a target" \
            || fail "the timer has no WantedBy, so enabling it starts nothing"
    fi

    # Link 1, the boot path: staging must precede the load *in the same shell*, because
    # hl.exec_cmd is fire-and-forget. Two exec_cmds would race and the load wins, which
    # reproduces exactly the bug this whole gate group exists for.
    LOADFN="$(awk '/^local function hc_hyprbars_load/,/^end$/' "$HYPRVIZ")"
    STAGEAT="$(printf '%s' "$LOADFN" | grep -bo -- '--stage' | head -1 | cut -d: -f1)"
    LOADAT="$(printf '%s' "$LOADFN" | grep -bo -- 'hyprctl plugin load' | head -1 | cut -d: -f1)"
    if [ -z "$STAGEAT" ] || [ -z "$LOADAT" ]; then
        fail "hc_hyprbars_load does not stage a prebuilt at all (boot runs on whatever the last session left)"
    elif [ "$STAGEAT" -lt "$LOADAT" ]; then
        ok "the matching prebuilt is staged before the plugin is loaded"
    else
        fail "the prebuilt is staged after 'hyprctl plugin load', so the session still loads the stale .so"
    fi

    # Link 3, enablement: an enabled-by-default unit that nothing enables is dead
    # code, and the two shipped scripts are the only things that run on a fresh ISO
    # and on a desktop that was already installed before the fork existed.
    if [ -f "$FIRSTBOOT" ]; then
        grep -q 'hc-hyprbars-sync.timer' "$FIRSTBOOT" \
            && ok "the ISO first-login pass enables the timer" \
            || fail ".firstboot.sh does not enable hc-hyprbars-sync.timer (installed systems never rebuild)"
    else
        fail "no .firstboot.sh to check at $FIRSTBOOT"
    fi
    # Retired to opt-in: Candy_Update.sh is not part of what ships (nothing named Candy_Update*/
    # candyinstall exists in the dotfiles repo, and a standard desktop keeps the updater outside
    # the stowed tree). In the default set it printed "ok (no Candy_Update.sh on disk)" on exactly
    # the machines the gate was written to protect - a green line for a check that never ran.
    # HC_GATE_CANDYUPDATE=1 runs it, and check-nonvacuity.py pins that flag per case, so every
    # assertion below is still proven in both directions.
    if [ "${HC_GATE_CANDYUPDATE:-0}" = 1 ]; then
    if [ ! -f "$CANDYUPDATE" ]; then
        fail "HC_GATE_CANDYUPDATE=1 but no Candy_Update.sh at $CANDYUPDATE"
    else
        grep -q 'hc-hyprbars-sync.timer' "$CANDYUPDATE" \
            && ok "Candy_Update.sh enables the timer for existing desktops" \
            || fail "Candy_Update.sh does not enable hc-hyprbars-sync.timer (updated desktops get no automation)"
        # The updater regenerates hyprviz.lua from a heredoc, so the bar section has to
        # live in that heredoc too: a breaking update would otherwise delete the bar
        # from every desktop it touches, and delete it silently.
        grep -q 'HC_BARS.add_button' "$CANDYUPDATE" \
            && ok "the updater's generated hyprviz.lua carries the bar buttons" \
            || fail "Candy_Update.sh writes a hyprviz.lua with no hc-hyprbars bar section"
        # The bar's consumer side lives in ~/.config/hypr, and the updater reaches that
        # directory exactly one of two ways: through the merge (needs "hypr" absent from
        # SKIP_DIRS) or through setup_custom_config's heredocs (needs its call uncommented
        # in main). Both closed is the silent failure this group exists to catch - the
        # plugin still loads, the bar section is simply gone, and the update succeeds.
        HC_SKIPDIRS="$(grep -m1 '^SKIP_DIRS=(' "$CANDYUPDATE")"
        if printf '%s' "$HC_SKIPDIRS" | grep -qF '"hypr"' \
           || printf '%s' "$HC_SKIPDIRS" | grep -qF "'hypr'"; then
            if grep -qE '^[[:space:]]*setup_custom_config[[:space:]]*$' "$CANDYUPDATE"; then
                ok "hypr config reaches updated desktops via setup_custom_config"
            elif [ "${HC_HYPRBARS_HYPR_SHIPPED:-0}" = "1" ]; then
                ok "hypr config delivery is closed off by choice (declared already shipped fleet-wide)"
            else
                fail "nothing delivers ~/.config/hypr: \"hypr\" is in SKIP_DIRS and setup_custom_config is not called"
            fi
        else
            ok "hypr config reaches updated desktops through the merge"
        fi
        # And while the merge can see .config/hypr, the repo's sample copies of the
        # runtime-generated state must not land on a live desktop: hyprviz-state.lua holds
        # the border colours this bar derives (I24), colors.lua the matugen palette,
        # animations* the user's selected preset. Overwriting them reads as "the update
        # reset my theme", and it is invisible in the update log.
        HC_GENMISS=""
        for hc_gen in hyprviz-state.lua colors.lua animations.lua animations-current; do
            grep -qF "exclude='**/hypr/$hc_gen'" "$CANDYUPDATE" || HC_GENMISS="$HC_GENMISS $hc_gen"
        done
        if [ -n "$HC_GENMISS" ]; then
            fail "the merge can overwrite generated state:$HC_GENMISS (updated desktops lose their theme)"
        else
            ok "the merge leaves the runtime-generated hypr state alone"
        fi
    fi
    fi

    # I27 — the fourth disc, toggle floating. Its whole point is that it does what the dock's
    # side-popup "Toggle Floating" item does, so the gate reads that item out of DockWindow.qml
    # rather than hardcoding a copy of it: a hardcoded copy would keep green-lighting a bar
    # button that silently disagrees with the menu the day someone edits _floatAddr, and
    # menu/button drift is exactly the failure this disc exists to avoid. If the dock moves,
    # this fails and the two get reconciled on purpose.
    local float_line float_block dock_float zoom_line bar_snap dock_snap
    zoom_line="$(grep -n 'icon *= *"⛶"' "$HYPRVIZ" | head -1 | cut -d: -f1)"
    float_line="$(grep -n 'icon *= *"⧉"' "$HYPRVIZ" | grep -v ':[[:space:]]*--' | head -1 | cut -d: -f1)"
    # Both sides are read in full before either is judged, because the snap size now lives in two
    # files and the useful failure is "they no longer agree", not "one of them looks odd".
    float_block=""
    [ -n "$float_line" ] && float_block="$(awk -v s="$float_line" 'NR>=s {print} NR>=s && /^    \}\)/{exit}' "$HYPRVIZ")"
    bar_snap="$(printf '%s' "$float_block" | grep -oE 'x = [0-9]+, y = [0-9]+' | head -1)"
    # Scoped to _floatAddr, not the file: _fullscreenAddr below it dispatches the same
    # "action = 'toggle' })" tail, so a whole-file grep would stay green while the dock's
    # floating item quietly became one-way and the bar disc could no longer undo it.
    dock_float="$(awk '/^    function _floatAddr/{f=1} f {print} f && /^    \}$/{exit}' "$DOCKQML" 2>/dev/null)"
    dock_snap="$(printf '%s' "$dock_float" | grep -oE 'x = [0-9]+, y = [0-9]+' | head -1)"
    if [ ! -f "$DOCKQML" ]; then
        fail "dock source not found at $DOCKQML (float parity unchecked)"
    elif [ -z "$float_line" ]; then
        fail "no float button (⧉) in the bar section"
    elif ! printf '%s' "$dock_float" | grep -qF "hl.dsp.window.float({ window = '" \
         || ! printf '%s' "$dock_float" | grep -qF '"address:" + dock._addr(a)'; then
        fail "the dock's _floatAddr no longer dispatches hl.dsp.window.float on an address: selector - re-read it and match the bar button"
    elif ! printf '%s' "$dock_float" | grep -qF "action = 'toggle' }"; then
        fail "the dock's Toggle Floating is no longer a toggle - the bar disc would not undo it"
    elif [ -n "$bar_snap" ] && [ "$dock_snap" != "$bar_snap" ]; then
        # Only while the disc still snaps: with the snap gone from the bar too, the block below
        # reports the real fault instead of blaming the dock for a difference of nothing.
        fail "the dock's Toggle Floating snaps to '${dock_snap:-nothing}', the bar disc to '${bar_snap:-nothing}' - one size, two files, keep them equal"
    else
        printf '%s' "$float_block" | grep -qF \
            "hl.dsp.window.float({ window = '{selector}', action = 'toggle' })" \
            && ok "float button dispatches the dock's own toggle, on the bar's own window" \
            || fail "float action is not the dock's hl.dsp.window.float {selector} toggle"
        # The disc also snaps the window it just floated. The guard is load-bearing: a resize sent
        # at a tiled window moves the tile split (645px -> 490px, measured). Numbers are reported.
        local FL2 GUARD RL CL
        FL2="$(printf '%s\n' "$float_block" | grep -n -m1 -- 'window.float' | cut -d: -f1)"
        GUARD="$(printf '%s\n' "$float_block" | grep -n -m1 -- '= true && {' | cut -d: -f1)"
        RL="$(printf '%s\n' "$float_block" | grep -n -m1 -- 'window.resize' | cut -d: -f1)"
        CL="$(printf '%s\n' "$float_block" | grep -n -m1 -- "center({ window = '{selector}' })" | cut -d: -f1)"
        if [ -z "$GUARD" ] || [ -z "$RL" ] || [ -z "$CL" ] || [ -z "$bar_snap" ]; then
            fail "the float disc's snap is missing or unguarded - an un-floating click would resize the tiled window (BAR.md)"
        elif [ "$FL2" -lt "$GUARD" ] && [ "$GUARD" -lt "$RL" ] && [ "$RL" -lt "$CL" ]; then
            ok "float disc snaps and centres the floated window ($bar_snap), guarded and ordered"
        else
            fail "float disc's snap is out of order, want float < guard < resize < center (got $FL2/$GUARD/$RL/$CL)"
        fi
        # Left of the traffic lights is the align below, not the add order; the order still
        # decides who gets truncated first on a narrow window, so it stays pinned here.
        # zoom_line is read here rather than borrowed from I20, which is opt-in now.
        if [ -n "$zoom_line" ] && [ "$zoom_line" -lt "$float_line" ]; then
            ok "float added after zoom (close outlives it when the window gets narrow)"
        else
            fail "float button is added before zoom (it would be the last disc truncated, over close)"
        fi
        # Neutral white/grey, stated explicitly, and left-pinned. A block with no align follows
        # the row's bar_buttons_alignment and lands with the traffic lights.
        printf '%s' "$float_block" | grep -qF 'bg_color = "rgba(e8e8e8ff)"' \
            && printf '%s' "$float_block" | grep -qF 'fg_color = "rgba(4a4a4aff)"' \
            && printf '%s' "$float_block" | grep -qF 'align = "left"' \
            && ok "float disc is the neutral white/grey key, aligned left of the row" \
            || fail "float block is missing the declared pair (e8e8e8 / 4a4a4a) or align = \"left\""
    fi

    # Four discs, counted on real call sites only - the guard's and the row's own comments
    # mention add_button, and a botched sync that drops or duplicates a block changes the row
    # width math without any other gate here noticing.
    local hc_btncount
    hc_btncount="$(grep -n 'HC_BARS[.]add_button' "$HYPRVIZ" | grep -v ':[[:space:]]*--' | wc -l)"
    [ "$hc_btncount" -eq 4 ] \
        && ok "the bar row is four discs" \
        || fail "the bar row has $hc_btncount add_button calls, expected 4 (a dropped block or a stray duplicate)"

    return "$ERRORS"
}

# ═══════════════════════════════════════════════════════════════════════════
#  Build
# ═══════════════════════════════════════════════════════════════════════════
# The stamp records what the .so currently on disk was compiled against, so an
# updater run can decide whether the (slow) compile is actually owed. The ABI
# guard inside pluginInit is the authority at load time; this is only the cheap
# pre-check that keeps Candy_Update.sh from re-running a compiler every update.
#
# Field #2 (the Hyprland commit) is read from the *installed* binary, not the live
# session. A rebuild triggered right after a package upgrade but before the next
# login would otherwise stamp the still-running compositor's old commit, disagreeing
# with the new headers g++ actually compiled against (field #1 already comes from the
# installed pkg-config) and forcing a second, identical rebuild once the new session
# starts. installed_commit() keeps the stamp honest in that window, so --need is
# stable across the restart.
installed_commit() {
    local bin c
    for bin in "$(command -v Hyprland 2>/dev/null)" /usr/bin/Hyprland /usr/local/bin/Hyprland; do
        [ -n "$bin" ] && [ -x "$bin" ] || continue
        # --version short-circuits to the same banner hyprctl prints, no session needed.
        # timeout so a --version that ever regressed into starting a compositor can't
        # hang or spawn a nested session from an update run.
        c="$(timeout 5 "$bin" --version 2>/dev/null | head -1 | grep -oE 'commit [0-9a-f]+' | awk '{print $2}')"
        [ -n "$c" ] && { printf '%s' "$c"; return 0; }
    done
    # No runnable binary: fall back to the live session (best effort, unchanged shape).
    hyprctl version 2>/dev/null | head -1 | grep -oE 'commit [0-9a-f]+' | awk '{print $2}'
}

current_stamp() {
    printf '%s|%s|%s\n' "$(pkg-config --modversion hyprland 2>/dev/null)" \
        "$(installed_commit)" \
        "$(cat "$SRC"/*.cpp "$SRC"/*.hpp 2>/dev/null | sha256sum | cut -c1-12)"
}

do_build() {
    printf '== toolchain\n'
    command -v g++ >/dev/null 2>&1 || { fail "g++ not found"; return 1; }
    pkg-config --exists hyprland 2>/dev/null || { fail "hyprland development headers (pkg-config hyprland) not found"; return 1; }

    local CFLAGS
    CFLAGS="$(pkg-config --cflags hyprland pixman-1 libdrm libinput libudev wayland-server xkbcommon)" || {
        fail "pkg-config --cflags for hyprland's deps failed"; return 1; }

    local HLVER HLCOMMIT SRCHASH VERSION_STR TMP_OUT
    HLVER="$(pkg-config --modversion hyprland 2>/dev/null)"
    HLCOMMIT="$(hyprctl version 2>/dev/null | head -1 | grep -oE 'commit [0-9a-f]+' | awk '{print $2}')"
    SRCHASH="$(cat "$SRC"/*.cpp "$SRC"/*.hpp 2>/dev/null | sha256sum | cut -c1-12)"
    VERSION_STR="0.57.0-hc1+${SRCHASH}"

    ok "g++ $(g++ -dumpversion), hyprland headers ${HLVER:-?}, running commit ${HLCOMMIT:-?}"
    printf '== compiling -> %s\n' "$OUT"
    # Never write the .so in place. Hyprland has it mmap'd, and truncating a mapped
    # file leaves the running compositor with old faulted pages and new not-yet-faulted
    # ones mixed together. Compile to a sibling and rename: rename() swaps the directory
    # entry to a new inode and leaves the old one alive for whatever still maps it.
    TMP_OUT="${OUT}.new.$$"
    # -Wno-narrowing is upstream's own flag (see hyprland-plugins meson.build).
    # The shell below is sh, not zsh: the flag string must word-split.
    if ! sh -c "g++ -O2 -shared -fPIC -std=c++23 -Wno-narrowing -DHC_BARS_VERSION=\\\"$VERSION_STR\\\" $CFLAGS -I'$SRC' \
            '$SRC/${SOURCES[0]}' '$SRC/${SOURCES[1]}' '$SRC/${SOURCES[2]}' -o '$TMP_OUT'"; then
        fail "compile failed"
        rm -f "$TMP_OUT"
        return 1
    fi
    mv -f "$TMP_OUT" "$OUT" || { fail "could not put the new .so at $OUT"; return 1; }

    # I12 — a plugin that does not export the entry points loads as nothing
    # (hyprland logs and moves on), so the bar just never appears. 0.57 aliases
    # the PLUGIN_* macros in PluginAPI.hpp to these camelCase symbol names.
    local exports missing=""
    exports="$(nm -D --defined-only "$OUT" 2>/dev/null | awk '{print $3}' | tr '\n' ' ')"
    for sym in pluginInit pluginExit pluginAPIVersion; do
        case " $exports " in *" $sym "*) ;; *) missing="$missing $sym" ;; esac
    done
    if [ -n "$missing" ]; then
        fail "missing exported symbols:$missing"
        return 1
    fi
    ok "exports pluginInit, pluginExit, pluginAPIVersion"

    # The ABI guard inside PLUGIN_INIT is the authority; this stamp is only so
    # a later reader can tell which hyprland this .so was compiled against.
    current_stamp > "$STAMP" 2>/dev/null
    ok "stamped $(cat "$STAMP" 2>/dev/null)"
    return 0
}

# ═══════════════════════════════════════════════════════════════════════════
#  Install (into the running session)
# ═══════════════════════════════════════════════════════════════════════════
loaded_path() { hyprctl plugins list 2>/dev/null | grep -m1 '^Plugin hc-hyprbars by'; }

do_install() {
    printf '== session\n'
    hyprctl version >/dev/null 2>&1 || { fail "no running hyprland session to install into"; return 1; }
    [ -f "$OUT" ] || { fail "$OUT not built yet"; return 1; }

    # Hyprland keeps no notion of "already loaded" across path spellings, so every
    # spelling this file is reachable under is unloaded before the fresh load.
    #
    # But unloading is only safe when exactly one copy is live. Each copy registers
    # its values in the single shared config store under the same names, and
    # CConfigManager::onPluginUnload() erases those names from the store while the
    # other copy still holds pointers to them — the survivor then throws out of
    # Config::Values::CStringValue::value() and takes the compositor down (SIGABRT,
    # measured: core.Hyprland at the second unload of a duplicated load). So
    # duplicates are refused rather than unwound.
    local live
    live="$(hyprctl plugins list 2>/dev/null | grep -c '^Plugin hc-hyprbars by')"
    if [ "${live:-0}" -gt 1 ]; then
        fail "$live hc-hyprbars instances are live; unloading any of them would crash the session. Restart the session instead."
        return 1
    fi
    local p
    for p in "$OUT" "$INSTALLED" "$DIR/hc-hyprbars.so"; do
        [ -e "$p" ] || continue
        hyprctl plugin unload "$p" >/dev/null 2>&1
    done
    # The unload has to have actually happened: hyprland answers "ok" to loading a
    # path it already has, so a failed unload followed by a "successful" load leaves
    # the previous build running and reports nothing.
    live="$(hyprctl plugins list 2>/dev/null | grep -c '^Plugin hc-hyprbars by')"
    if [ "${live:-0}" -gt 0 ]; then
        fail "the live hc-hyprbars instance would not unload; loading again would give two, and unloading either later crashes the session"
        return 1
    fi
    local reply
    reply="$(hyprctl plugin load "$OUT" 2>&1)"
    printf '  ..   hyprctl plugin load: %s\n' "${reply:-<no output>}"
    # I18 — proof that the code now running is the code just compiled. The version
    # string carries the source hash (see PLUGIN_INIT). glibc keeps an image mapped
    # while its dlopen reference count is up, and that count survives an unequal number
    # of historical loads, so a rebuild can be silently refused by the old image.
    local want have
    want="0.57.0-hc1+$(cut -d'|' -f3 "$STAMP" 2>/dev/null)"
    have="$(hyprctl plugins list 2>/dev/null | awk '/^Plugin hc-hyprbars by/{f=1} f && /Version:/ {print $2; exit}')"
    if [ -z "${want##*+}" ]; then
        printf '  ..   no source hash in %s, cannot verify which image is running\n' "$STAMP"
    elif [ "$have" = "$want" ]; then
        ok "running image is the one just built ($have)"
    else
        fail "session is running ${have:-nothing}, not the freshly built $want: the old image is still mapped, so this build cannot be hot-swapped. Log out and back in."
        return 1
    fi
    # The plugin calls HyprlandAPI::reloadConfig() on init; reload once more
    # explicitly so the bar section of hyprviz.lua runs with hl.plugin present
    # (the first pass ran before this .so existed).
    hyprctl reload config-only >/dev/null 2>&1
    if [ -n "$(loaded_path)" ]; then
        ok "hc-hyprbars loaded"
    else
        fail "hc-hyprbars is not in 'hyprctl plugins list' after load"
        return 1
    fi
    # I14 — two live copies would mean two g_pGlobalState owners: doubled buttons,
    # doubled input listeners. Only possible through mismatched path spellings.
    local copies
    copies="$(hyprctl plugins list 2>/dev/null | grep -c '^Plugin hc-hyprbars by')"
    if [ "$copies" = "1" ]; then
        ok "exactly one hc-hyprbars instance loaded"
    else
        fail "$copies hc-hyprbars instances are loaded (path spellings disagree)"
        return 1
    fi
    # I13 — the buttons are config-driven; a missing namespace or an unrun bar
    # section means the bar renders with no buttons at all.
    local state
    state="$(hyprctl repl 'return tostring(hl.plugin.hc_hyprbars ~= nil and hl.plugin.hc_hyprbars.add_button ~= nil)' 2>&1)"
    case "$state" in
        true) ok "hl.plugin.hc_hyprbars.add_button is reachable from Lua" ;;
        *) fail "hl.plugin.hc_hyprbars.add_button is not reachable from Lua (answered: ${state:-<empty>})" ;;
    esac
    # The config side of the same story: if hyprviz.lua's bar section never ran,
    # the keys keep their compile-time defaults and `set` stays false.
    local applied
    applied="$(hyprctl getoption plugin:hc_hyprbars:bar_height 2>/dev/null | grep -c 'set: true')"
    if [ "$applied" = "1" ]; then
        ok "bar config section was applied by the running config"
    else
        fail "plugin:hc_hyprbars:* options were never set from hyprviz.lua (bar runs on defaults)"
    fi
    # And the negative side: a config block whose keys hyprland cannot find is
    # dropped silently apart from this list, so read the list (I15's runtime twin).
    local stray
    stray="$(hyprctl configerrors 2>/dev/null | grep -i 'hc.hyprbars')"
    if [ -n "$stray" ]; then
        fail "hyprland rejected the bar config keys: $(printf '%s' "$stray" | head -1)"
    else
        ok "no config error mentions hc-hyprbars"
    fi
    return 0
}

do_uninstall() {
    printf '== session\n'
    local p
    for p in "$OUT" "$INSTALLED" "$DIR/hc-hyprbars.so"; do
        [ -e "$p" ] || continue
        hyprctl plugin unload "$p" 2>&1 | sed 's/^/  ..   /'
    done
    hyprctl reload >/dev/null 2>&1
    return 0
}

# ═══════════════════════════════════════════════════════════════════════════
case "$MODE" in
    uninstall)
        do_uninstall
        exit $?
        ;;
    need)
        # 0 = a rebuild is owed, 1 = the .so on disk matches headers + sources.
        [ -f "$OUT" ] || exit 0
        [ "$(cat "$STAMP" 2>/dev/null)" = "$(current_stamp)" ] && exit 1
        exit 0
        ;;
    check)
        check_sources || exit 1
        # The config side is only meaningful for the real tree: a mutated copy
        # in /tmp must not be judged against the shipped hyprviz.lua.
        # HC_HYPRBARS_SKIP_CONFIG=1 drops it for the background service, which runs
        # on machines whose owner edited their own Hyprland config.
        [ "$SRC" = "$DIR" ] && [ "${HC_HYPRBARS_SKIP_CONFIG:-0}" != "1" ] && check_config
        ;;
    build | install)
        check_sources || exit 1
        [ "$SRC" = "$DIR" ] && [ "${HC_HYPRBARS_SKIP_CONFIG:-0}" != "1" ] && { check_config || exit 1; }
        do_build || exit 1
        [ "$MODE" = "install" ] && { do_install || exit 1; }
        ;;
esac

if [ "$ERRORS" -ne 0 ]; then
    printf '\n%d check(s) failed.\n' "$ERRORS" >&2
    exit 1
fi
printf '\nAll checks passed.\n'
exit 0
