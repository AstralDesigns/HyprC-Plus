#!/usr/bin/env python3
"""Non-vacuity driver for the hc-hyprbars gates.

A gate that cannot be made to fail proves nothing. Each mutation below breaks the
thing a gate is supposed to protect and must produce that gate's FAIL line; the
unmutated baseline must produce none. build.sh's fail() writes to stderr, so both
streams are captured and the exit code is asserted too.

Nothing here touches the live tree: every input is copied to a scratch dir and
pointed at with its hook (HC_HYPRBARS_SRC, HC_HYPRVIZ, HC_LAYERRULES,
HC_WINDOWRULES, HC_STATESCRIPT, HC_HYPRLANDLUA, HC_UNITS, HC_FIRSTBOOT,
HC_CANDYUPDATE). Run it after adding a gate:

    python3 check-nonvacuity.py             # must end with "N/N mutations caught"

Gate placement rule, learned the hard way: `check_sources` always runs, but
build.sh skips `check_config` whenever HC_HYPRBARS_SRC is set (a mutated source
copy is not the shipped config tree). A source gate filed under check_config is
therefore invisible to this driver and shows up as a silent VACUOUS result.
"""
import os
import re
import shutil
import subprocess
import sys
import tempfile

FORK = os.path.expanduser("~/.hyprcandy/.config/quickshell/bar/hc-hyprbars")
BUILD = os.path.join(FORK, "build.sh")
HYPRVIZ = os.path.expanduser("~/.config/hypr/hyprviz.lua")
LAYERRULES = os.path.expanduser("~/.config/hypr/layer-rules.lua")
WINDOWRULES = os.path.expanduser("~/.config/hypr/window-rules.lua")
STATESCRIPT = os.path.expanduser("~/.config/quickshell/bar/scripts/hyprland-lua-state.sh")
HYPRLANDLUA = os.path.expanduser("~/.config/hypr/hyprland.lua")
DOCKQML = os.path.expanduser("~/.config/quickshell/bar/DockWindow.qml")
UNITS = os.path.expanduser("~/.hyprcandy/.config/systemd/user")
FIRSTBOOT = os.path.expanduser("~/.hyprcandy/.firstboot.sh")
CANDYUPDATE = os.path.expanduser("~/.hyprcandy/.candyinstall/Candy_Update.sh")

# kind -> (hook env var, file or dir to copy, basename it must keep).
# A None basename means "copy this whole directory": the I26 unit pair has to be
# judged as a pair, and build.sh reads them by name out of one directory.
KINDS = {
    "src": ("HC_HYPRBARS_SRC", None, None),
    "config": ("HC_HYPRVIZ", HYPRVIZ, "hyprviz.lua"),
    "layer": ("HC_LAYERRULES", LAYERRULES, "layer-rules.lua"),
    "windowrules": ("HC_WINDOWRULES", WINDOWRULES, "window-rules.lua"),
    "statescript": ("HC_STATESCRIPT", STATESCRIPT, "hyprland-lua-state.sh"),
    "hyprlandlua": ("HC_HYPRLANDLUA", HYPRLANDLUA, "hyprland.lua"),
    "dock": ("HC_DOCKQML", DOCKQML, "DockWindow.qml"),
    "units": ("HC_UNITS", UNITS, None),
    "firstboot": ("HC_FIRSTBOOT", FIRSTBOOT, ".firstboot.sh"),
    "candyupdate": ("HC_CANDYUPDATE", CANDYUPDATE, "Candy_Update.sh"),
}


def run(env_extra):
    env = dict(os.environ, **env_extra)
    p = subprocess.run(["bash", BUILD, "--check"], env=env, text=True,
                       stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    return p.returncode, p.stdout


def check(label, mutate, expect, kind="src", extra=None):
    """Runs build.sh --check against a mutated copy of one input. Nothing here touches
    the live tree: every input is copied to a scratch dir and pointed at with its hook."""
    hook, origin, basename = KINDS[kind]
    with tempfile.TemporaryDirectory() as td:
        if origin is None:
            src_dir = os.path.join(td, "src")
            os.makedirs(src_dir)
            for f in os.listdir(FORK):
                if f.endswith((".cpp", ".hpp")):
                    shutil.copyfile(os.path.join(FORK, f), os.path.join(src_dir, f))
            mutate(src_dir)
            env = {hook: src_dir, **GATE, **(extra or {})}
        elif basename is None:
            src_dir = os.path.join(td, os.path.basename(origin.rstrip("/")))
            shutil.copytree(origin, src_dir)
            mutate(src_dir)
            env = {hook: src_dir, **GATE, **(extra or {})}
        else:
            src = os.path.join(td, basename)
            shutil.copyfile(origin, src)
            mutate(src)
            env = {hook: src, **GATE, **(extra or {})}

        rc, out = run(env)
        if expect is None:
            # The reverse half of a non-vacuity proof: a legitimate alternative state must
            # stay green, or the gate is vetoing a valid configuration rather than catching
            # a broken one.
            if rc != 0:
                print(f"VETOED   {label}: valid state refused (rc={rc})\n{out}")
                return False
            print(f"ACCEPTED {label}: valid state stays green")
            return True
        caught = expect in out
        if rc == 0 and not caught:
            # baseline behaviour on a mutation means the gate is decorative
            print(f"VACUOUS  {label}: gate never fired (rc=0)\n{out}")
            return False
        if not caught:
            print(f"WRONG    {label}: failed for another reason (rc={rc})\n{out}")
            return False
        if rc == 0:
            print(f"WRONG    {label}: FAIL printed but exit code was 0")
            return False
        print(f"CAUGHT   {label}: rc={rc} -> {expect}")
        return True


def sub(path, pattern, repl, flags=0):
    s = open(path, encoding="utf-8").read()
    new, n = re.subn(pattern, repl, s, count=1, flags=flags)
    assert n == 1, f"mutation did not apply: {pattern}"
    open(path, "w", encoding="utf-8").write(new)


def swap(path, old, new_text=""):
    """Exact-string version of sub(): the I26 targets are long shell/ini lines full of
    regex metacharacters, where an escaping mistake would silently un-apply."""
    s = open(path, encoding="utf-8").read()
    assert old in s, f"mutation did not apply: {old}"
    open(path, "w", encoding="utf-8").write(s.replace(old, new_text, 1))


def drop_line(path, needle):
    """Removes the whole line, so a leftover empty continuation cannot keep passing."""
    lines = open(path, encoding="utf-8").read().splitlines(keepends=True)
    kept = [l for l in lines if needle not in l]
    assert len(kept) < len(lines), f"mutation did not apply: {needle}"
    open(path, "w", encoding="utf-8").writelines(kept)


# ── source mutations (I19) ───────────────────────────────────────────────────
def drop_hpp_override(d):
    sub(os.path.join(d, "BarPassElement.hpp"),
        r"[^\n]*disableSimplification\(Render::CRenderContext&\) override;[^\n]*\n", "")


def return_false(d):
    s = open(os.path.join(d, "BarPassElement.cpp"), encoding="utf-8").read()
    body = s[s.index("CBarPassElement::disableSimplification"):]
    assert "return true;" in body, "baseline cpp does not return true"
    s = s.replace(body, body.replace("return true;", "return false;", 1), 1)
    open(os.path.join(d, "BarPassElement.cpp"), "w", encoding="utf-8").write(s)


# ── config mutations (I20) ───────────────────────────────────────────────────
def button_block(text, icon):
    """The whole add_button block whose icon line contains `icon`."""
    lines = text.splitlines(keepends=True)
    idx = next(i for i, l in enumerate(lines) if icon in l and "icon" in l)
    start = next(i for i in range(idx, -1, -1) if "HC_BARS.add_button" in lines[i])
    end = next(i for i in range(idx, len(lines)) if lines[i].strip() == "})")
    return start, end + 1


def remove_fs(p):
    text = open(p, encoding="utf-8").read()
    a, b = button_block(text, "\u26f6")
    open(p, "w", encoding="utf-8").write("".join(text.splitlines(keepends=True)[:a]
                                                 + text.splitlines(keepends=True)[b:]))


def fs_before_minimize(p):
    text = open(p, encoding="utf-8").read()
    lines = text.splitlines(keepends=True)
    fa, fb = button_block(text, "\u26f6")
    ma, mb = button_block(text, "\u2013")
    block = lines[fa:fb]
    rest = lines[:fa] + lines[fb:]
    ma = next(i for i, l in enumerate(rest) if "\u2013" in l and "icon" in l)
    start = next(i for i in range(ma, -1, -1) if "HC_BARS.add_button" in rest[i])
    out = rest[:start] + block + rest[start:]
    open(p, "w", encoding="utf-8").write("".join(out))


def fs_wrong_green(p):
    sub(p, r'bg_color = "rgba\(28c840ff\)"', 'bg_color = "rgba(00ff00ff)"')


def fs_targets_active(p):
    sub(p, r"hl\.dsp\.window\.fullscreen\(\{ window = '\{selector\}', mode = 'maximized', action = 'toggle' \}\)",
        "hl.dsp.window.fullscreen({ mode = 'maximized', action = 'toggle' })")


def fs_true_fullscreen(p):
    """The regression this gate exists for: a bare call lands on FSMODE_FULLSCREEN, which
    hides the bar, so the disc that zoomed the window in can never zoom it back out."""
    sub(p, r", mode = 'maximized', action = 'toggle'", "")


# ── float button mutations (I27) ─────────────────────────────────────────────
FLOAT = "\u29c9"
ZOOM = "\u26f6"
BAR_FLOAT_ACTION = "hl.dsp.window.float({ window = '{selector}', action = 'toggle' })"


def remove_float(p):
    text = open(p, encoding="utf-8").read()
    a, b = button_block(text, FLOAT)
    open(p, "w", encoding="utf-8").write("".join(text.splitlines(keepends=True)[:a]
                                                 + text.splitlines(keepends=True)[b:]))


def float_before_zoom(p):
    """Reorder only, and only the two blocks: the disc would land in the corner, right of
    the traffic lights, where close has always lived."""
    text = open(p, encoding="utf-8").read()
    lines = text.splitlines(keepends=True)
    fa, fb = button_block(text, FLOAT)
    block = lines[fa:fb]
    rest = lines[:fa] + lines[fb:]
    zi = next(i for i, l in enumerate(rest) if ZOOM in l and "icon" in l)
    start = next(i for i in range(zi, -1, -1) if "HC_BARS.add_button" in rest[i])
    open(p, "w", encoding="utf-8").write("".join(rest[:start] + block + rest[start:]))


def duplicate_float(p):
    text = open(p, encoding="utf-8").read()
    lines = text.splitlines(keepends=True)
    fa, fb = button_block(text, FLOAT)
    open(p, "w", encoding="utf-8").write("".join(lines[:fb] + lines[fa:fb] + lines[fb:]))


def float_targets_active(p):
    swap(p, BAR_FLOAT_ACTION, "hl.dsp.window.float({ action = 'toggle' })")


def float_not_a_toggle(p):
    swap(p, BAR_FLOAT_ACTION, "hl.dsp.window.float({ window = '{selector}', action = 'on' })")


def float_inherits_theme_colour(p):
    drop_line(p, 'bg_color = "rgba(e8e8e8ff)"')


def float_not_aligned_left(p):
    """The key the fork's align support reads. Dropped, the disc joins the traffic lights and
    the config still parses, so nothing else here would notice."""
    drop_line(p, 'align = "left"')


def binary_ignores_align(p):
    """Config says left, the .so never learned the key: the disc lands in the row anyway."""
    drop_line(os.path.join(p, "main.cpp"), 'lua_getfield(L, 1, "align")')


def dock_float_renamed(p):
    """The dock's dispatch keyword moves; the bar's copy is now aimed at nothing."""
    swap(p, "hl.dsp.window.float({ window = '",
         "hl.dsp.window.floating({ window = '")


def dock_float_one_way(p):
    """The dock's item becomes pin-on. _fullscreenAddr keeps the identical
    "action = 'toggle' })" tail, so this is the case that proves the parity check is
    scoped to _floatAddr and not to the file."""
    swap(p, "+ \"', action = 'toggle' })\\\"; test", "+ \"', action = 'on' })\\\"; test")


def dock_float_snap_drift(p):
    """The snap size is in two files now. Editing only the dock - retuning it, or reverting the
    item to a plain toggle - leaves both sides valid on their own and the two entry points
    disagreeing about where a floated window lands."""
    swap(p, "x = 800, y = 500", "x = 760, y = 500")


def float_other_size(p):
    """A legitimate variation the gates must not veto: the float disc need not copy the
    traffic lights' 12px. If this ever fails, I27 has over-constrained the row."""
    swap(p, 'icon = "\u29c9",\n        size = 12', 'icon = "\u29c9",\n        size = 14')


# The snap the float disc adds on top of the dock's toggle, verbatim. swap() raises if the
# anchor is gone, so a stale copy here fails loudly instead of quietly gating nothing.
FLOAT_SNAP_ACTION = '''        action = [[hyprctl dispatch "hl.dsp.window.float({ window = '{selector}', action = 'toggle' })"; ]] ..
                 [[test "$(hyprctl clients -j | jq -r 'map(select(.address=="{address}"))[0].floating')" = true && { ]] ..
                 [[hyprctl dispatch "hl.dsp.window.resize({ window = '{selector}', x = 800, y = 500 })"; ]] ..
                 [[hyprctl dispatch "hl.dsp.window.center({ window = '{selector}' })"; }]],'''
FLOAT_BARE_ACTION = '''        action = [[hyprctl dispatch "hl.dsp.window.float({ window = '{selector}', action = 'toggle' })"]],'''
FLOAT_SNAP_TAIL = '''[[hyprctl dispatch "hl.dsp.window.resize({ window = '{selector}', x = 800, y = 500 })"; ]] ..
                 [[hyprctl dispatch "hl.dsp.window.center({ window = '{selector}' })"; }]],'''
FLOAT_SNAP_TAIL_SWAPPED = '''[[hyprctl dispatch "hl.dsp.window.center({ window = '{selector}' })"; ]] ..
                 [[hyprctl dispatch "hl.dsp.window.resize({ window = '{selector}', x = 800, y = 500 })"; }]],'''


def float_snap_absent(p):
    """Someone simplifies the disc back to the dock's bare toggle. Valid Lua, works, and the
    floated window keeps whatever size the tile gave it - the thing the snap exists to fix."""
    swap(p, FLOAT_SNAP_ACTION, FLOAT_BARE_ACTION)


def float_snap_unguarded(p):
    """Dropping the state read looks harmless - center already refuses to act on a tiled
    window - but resize does not: an un-floating click moves the tile split."""
    swap(p, '= true && { ', '; { ')


def float_snap_wrong_order(p):
    """Centre before resize: the position is computed from the size the window no longer has.
    The connectors move with the lines, so this stays valid Lua and valid shell."""
    swap(p, FLOAT_SNAP_TAIL, FLOAT_SNAP_TAIL_SWAPPED)


# ── layer-rule mutations (I21) ───────────────────────────────────────────────
DESKTOP_RULE = '''hl.layer_rule({
    name = "layer-rule-21",
    match = {
        namespace = "quickshell:desktop",
    },'''


def readd_desktop_blur(p):
    s = open(p, encoding="utf-8").read()
    assert DESKTOP_RULE in s, "desktop rule shape changed"
    open(p, "w", encoding="utf-8").write(s.replace(DESKTOP_RULE, DESKTOP_RULE + "\n    blur = true,", 1))


def drop_desktop_rules(p):
    s = open(p, encoding="utf-8").read()
    open(p, "w", encoding="utf-8").write(s.replace('namespace = "quickshell:desktop"',
                                                   'namespace = "quickshell:something-else"'))


def drop_desktop_ignore_alpha(p):
    s = open(p, encoding="utf-8").read()
    tail = s[s.index(DESKTOP_RULE):]
    block = tail[tail.index("name = \"layer-rule-22\""):]
    cut = block.index("    ignore_alpha = 0.01,\n")
    open(p, "w", encoding="utf-8").write(s.replace(block[:cut + len("    ignore_alpha = 0.01,\n")],
                                                   block[:cut], 1))


# ── source mutations (I22: upstream's fill strip, cut through a reset stencil) ──
def drop_stencil_mask(d):
    """The exact bug this fork shipped with: without the write-mask reset, an earlier blur
    pass leaves the mask at 0, the clear and the cutout do nothing, and other windows' stale
    marks make GL_NOTEQUAL discard the whole band."""
    sub(os.path.join(d, "barDeco.cpp"), r"        glStencilMask\(0xFF\);\n", "")


def mask_after_clear(d):
    sub(os.path.join(d, "barDeco.cpp"),
        r"        glStencilMask\(0xFF\);\n        glClearStencil\(0\);\n        glClear\(GL_STENCIL_BUFFER_BIT\);\n",
        "        glClearStencil(0);\n        glClear(GL_STENCIL_BUFFER_BIT);\n        glStencilMask(0xFF);\n")


def no_fill_strip(d):
    sub(os.path.join(d, "barDeco.cpp"), r"DECOBOX\.h \+ ROUNDING \* 3 /\* to fill",
        "DECOBOX.h + 0 /* to fill")


def band_not_drawn_into_the_strip(d):
    sub(os.path.join(d, "barDeco.cpp"), r"renderRect\(ctx, titleBarBox, color",
        "renderRect(ctx, cutout, color")


def cutout_from_position(d):
    """Upstream's own derivation. position() already returns the visual box, so upstream's
    extra floatingOffset() double-counts it and the hole lands off the client for floating
    windows; DECOBOX is the space the strip is built in."""
    sub(os.path.join(d, "barDeco.cpp"),
        r"CBox cutout = \{DECOBOX\.x - pMonitor->m_position\.x \+ 1, DECOBOX\.y - pMonitor->m_position\.y \+ DECOBOX\.h \+ BARBORDER",
        "CBox cutout = {PWINDOW->position(Desktop::View::IGeometric::GEOMETRIC_CURRENT).x - pMonitor->m_position.x + 1, PWINDOW->position(Desktop::View::IGeometric::GEOMETRIC_CURRENT).y - pMonitor->m_position.y")


def cutout_ignores_precedence(d):
    sub(os.path.join(d, "barDeco.cpp"),
        r"const auto BARBORDER = PRECEDENCE \? 0 : PWINDOW->presentation\(\)\.borderSize\(\);",
        "const auto BARBORDER = PWINDOW->presentation().borderSize();")


def cutout_painted_not_marked(d):
    sub(os.path.join(d, "barDeco.cpp"),
        r"        glColorMask\(GL_FALSE, GL_FALSE, GL_FALSE, GL_FALSE\);\n", "")


def band_not_cut(d):
    sub(os.path.join(d, "barDeco.cpp"), r"glStencilFunc\(GL_NOTEQUAL, 1, -1\);",
        "glStencilFunc(GL_ALWAYS, 1, -1);")


def no_stencil_cleanup(d):
    p = os.path.join(d, "barDeco.cpp")
    s = open(p, encoding="utf-8").read()
    a = s.index("        // cleanup stencil")
    b = s.index("glStencilFunc(GL_ALWAYS, 1, 0xFF);\n", a) + len("glStencilFunc(GL_ALWAYS, 1, 0xFF);\n")
    open(p, "w", encoding="utf-8").write(s[:a] + s[b:])


def square_patch_returns(d):
    sub(os.path.join(d, "barDeco.cpp"), r"    if \(SHOULDBLUR\)\n",
        "    if (color.a >= 1.F && scaledRounding > 0) {\n"
        "        CBox bandBox = titleBarBox;\n"
        "        const int PATCHH = R;\n"
        "        g_pHyprOpenGL->renderRect(ctx, bandBox, color, CHyprOpenGLImpl::SRectRenderData{.round = 0});\n"
        "    }\n\n"
        "    if (SHOULDBLUR)\n")


# ── button row inset mutations (I25) ────────────────────────────────────────
def drop_hpp_inset_declaration(d):
    sub(os.path.join(d, "barDeco.hpp"),
        "[^\\n]*buttonRowInset\\(\\) const;[^\\n]*\\n", "")


def press_box_back_to_raw_padding(d):
    """The drift this gate is really about: a disc that moved but a hit box that did not.
    Needle is doButtonPress's own inset line (the per-button align split made it an INSET
    local); the count gate is what catches a site that stops deriving from the arc."""
    sub(os.path.join(d, "barDeco.cpp"), r"    const float INSET   = buttonRowInset\(\);",
        "    const float INSET   = g_pGlobalState->config.barPadding->value();")


def count_reserves_raw_padding(d):
    for _ in range(2):
        sub(os.path.join(d, "barDeco.cpp"), r"getVisibleButtonCount\(BARBUTTONPADDING, ROWINSET,",
            "getVisibleButtonCount(BARBUTTONPADDING, BARPADDING,")


def inset_ignores_border(d):
    sub(os.path.join(d, "barDeco.cpp"),
        r"const auto R          = PWINDOW->presentation\(\)\.rounding\(\) \+ \(PRECEDENCE \? 0 : PWINDOW->presentation\(\)\.borderSize\(\)\);",
        "const auto R          = PWINDOW->presentation().rounding();")


def inset_is_a_fixed_bump(d):
    sub(os.path.join(d, "barDeco.cpp"),
        r"std::ceil\(R - std::sqrt\(\(float\)R \* R - \(R - Y\) \* \(R - Y\)\)\) \+ 1\.F",
        "std::ceil(R / 2.F) + 1.F")


def inset_can_shrink_below_padding(d):
    sub(os.path.join(d, "barDeco.cpp"), r"std::max\(\(float\)PADDING,",
        "std::min((float)PADDING,")


def inset_is_unbounded(d):
    """Arc recession has no natural ceiling once the radius passes the bar's height; the
    clamp is what stops a typed decoration:rounding from moving the row into the title."""
    sub(os.path.join(d, "barDeco.cpp"), r"return std::min\(LIMIT, std::max", "return std::max")


def press_box_from_caller(d):
    sub(os.path.join(d, "barDeco.cpp"),
        r"bool CHyprBar::doButtonPress\(Config::INTEGER barButtonPadding",
        "bool CHyprBar::doButtonPress(Config::INTEGER barPadding, Config::INTEGER barButtonPadding")


# ── scratchpad border bridge mutations (I23) ─────────────────────────────────
def scratchpad_static_border(p):
    sub(p, r"border_color = hc_scratchpad_border or primary_container,",
        "border_color = primary_container,")


def drop_scratchpad_emit(p):
    s = open(p, encoding="utf-8").read()
    needle = "            printf 'hc_scratchpad_border = %s\\n\\n' \"$(color_expr \"$active_border\")\"\n"
    assert needle in s, "emission line shape changed"
    open(p, "w", encoding="utf-8").write(s.replace(needle, "", 1))


def swap_load_order(p):
    """Lua globals do not back-date: if window-rules.lua is dofile'd before the state
    file that defines hc_scratchpad_border, the rule silently keeps the fallback."""
    lines = open(p, encoding="utf-8").read().splitlines(keepends=True)
    a = next(i for i, l in enumerate(lines) if "hyprviz-state" in l)
    b = next(i for i, l in enumerate(lines) if "window-rules" in l)
    lines[a], lines[b] = lines[b], lines[a]
    open(p, "w", encoding="utf-8").writelines(lines)


# ── state renderer mutations (I24: bar colours follow the border pickers) ────
def bar_colors_not_from_border(p):
    sub(p, r'render_plugin_block "\$active_border" "\$inactive_border"',
        'render_plugin_block "$rounding" "$gaps_in"')


def drop_inactive_bar_color(p):
    s = open(p, encoding="utf-8").read()
    needle = "        printf '                bar_color_inactive = %s,\\n' \"$(color_expr \"$inactive\")\"\n"
    assert needle in s, "inactive bar colour emission line shape changed"
    open(p, "w", encoding="utf-8").write(s.replace(needle, "", 1))


def hyphenated_plugin_key(p):
    sub(p, r"printf '%s\\n' '            hc_hyprbars = \{'",
        """printf '%s\\n' '            ["hc-hyprbars"] = {'""")


def unguarded_bar_write(p):
    s = open(p, encoding="utf-8").read()
    needle = """    printf '%s\\n' 'if hl.plugin and hl.plugin.hc_hyprbars then'\n"""
    assert needle in s, "guard line shape changed"
    open(p, "w", encoding="utf-8").write(s.replace(needle, "", 1))


def bar_baseline_stale(p):
    """The defect this tree actually carried: the border moved to color4 / inverse_primary
    while the bar block stayed on color5 / background. I24 cannot see it (that gate reads the
    state renderer, which always writes both sides from one expression), and it only bites
    where there is no generated state yet: a fresh install."""
    s = open(p, encoding="utf-8").read()
    cur = re.search(r"bar_color = coloror\(([a-z_0-9]+),", s).group(1)
    stale = "color5" if cur != "color5" else "color4"
    for old, new in ((f"bar_color = coloror({cur},", f"bar_color = coloror({stale},"),
                     ("bar_color_inactive = coloror(inverse_primary,", "bar_color_inactive = coloror(background,")):
        assert old in s, "shipped bar baseline line shape changed"
        s = s.replace(old, new)
    open(p, "w", encoding="utf-8").write(s)


def prefill_absent(p):
    drop_line(p, "hyprctl eval")


def prefill_uses_keyword(p):
    """The route that reads correctly and does nothing: this build answers every
    `hyprctl keyword` with "unknown request" and exit status 0, so a keyword-based
    pre-fill leaves the bars on the compiled default while looking like it worked."""
    s = open(p, encoding="utf-8").read()
    line = next(l for l in s.split("\n") if "hyprctl eval" in l)
    kw = ('                "hyprctl keyword plugin:hc_hyprbars:bar_color '
          '$(hyprctl getoption general:col.active_border -j); " ..')
    open(p, "w", encoding="utf-8").write(s.replace(line, kw))


# ── automation wiring mutations (I26) ────────────────────────────────────────
# Each one is a way the distribution story breaks quietly: correct on the machine
# that built it, absent on the one that only received it.
def swap_load_call(p, new_text):
    """The loader chain, located by its stable anchors rather than its colours: which pywal slot
    the pre-fill names is the shipped default and the maintainer may change it, so a needle
    carrying that name would stop applying (and silently un-gate I26) the day they do."""
    s = open(p, encoding="utf-8").read()
    start = s.index("""hl.exec_cmd("bash '" .. HC_HYPRBARS_SYNC""")
    end = s.index('hyprctl reload")', start) + len('hyprctl reload")')
    open(p, "w", encoding="utf-8").write(s[:start] + new_text + s[end:])


def service_stages_instead_of_building(d):
    """--stage in a background unit is a no-op loop: it finds nothing, changes nothing,
    and every later tick repeats it."""
    swap(os.path.join(d, "hc-hyprbars-sync.service"), "sync.sh --build", "sync.sh --stage")


def service_execs_the_script_directly(d):
    """The failure actually measured here: sync.sh without a mode bit, ExecStart without
    an interpreter, and a timer that exits 126 forever while looking enabled."""
    swap(os.path.join(d, "hc-hyprbars-sync.service"),
         "ExecStart=/usr/bin/bash %h/", "ExecStart=/usr/bin/bash -c '%h/")


def service_gates_on_user_config(d):
    drop_line(os.path.join(d, "hc-hyprbars-sync.service"), "HC_HYPRBARS_SKIP_CONFIG=1")


def service_ignores_the_session(d):
    drop_line(os.path.join(d, "hc-hyprbars-sync.service"), "After=hyprland-session.target")


def timer_nothing_wants(d):
    swap(os.path.join(d, "hc-hyprbars-sync.timer"),
         "WantedBy=hyprland-session.target", ";WantedBy=hyprland-session.target")


def boot_loads_before_staging(p):
    swap_load_call(p,
         '''hl.exec_cmd("hyprctl plugin load '" .. HC_HYPRBARS_SO .. "' && hyprctl reload; " ..
                        "bash '" .. HC_HYPRBARS_SYNC .. "' --stage -q")''')


def boot_never_stages(p):
    swap_load_call(p,
         '''hl.exec_cmd("hyprctl plugin load '" .. HC_HYPRBARS_SO .. "' && hyprctl reload")''')


def firstboot_skips_timer(p):
    drop_line(p, "enable hc-hyprbars-sync.timer")


def updater_skips_timer(p):
    drop_line(p, "hc-hyprbars-sync.timer")


def updater_drops_bar_section(p):
    s = open(p, encoding="utf-8").read()
    assert "HC_BARS.add_button" in s, "heredoc carries no bar buttons to remove"
    open(p, "w", encoding="utf-8").write(s.replace("HC_BARS.add_button", "HC_BARS.no_button"))


def updater_closes_hypr_delivery(p):
    # Re-close the delivery path the shipped config relies on: put "hypr" back in SKIP_DIRS
    # while setup_custom_config stays commented. Both halves of the bar's consumer side
    # (hyprviz.lua, window-rules.lua) then stop arriving, and the update still reports success.
    s = open(p, encoding="utf-8").read()
    assert '"kitty" "hyprcandy"' in s, "SKIP_DIRS does not have the expected shape"
    open(p, "w", encoding="utf-8").write(
        s.replace('"kitty" "hyprcandy"', '"kitty" "hypr" "hyprcandy"', 1))


def updater_merges_generated_state(p):
    # The other direction of the same edit: an unskipped "hypr" must not carry the repo's
    # sample hyprviz-state.lua over a user's live Control Center state.
    s = open(p, encoding="utf-8").read()
    assert "exclude='**/hypr/hyprviz-state.lua'" in s, "no generated-state guard to remove"
    open(p, "w", encoding="utf-8").write(
        s.replace("    --exclude='**/hypr/hyprviz-state.lua'\n", "", 1))


def updater_heredoc_route_instead(p):
    """The other legitimate steady state: hypr re-skipped, delivery moved back onto the
    heredocs. Must stay green, so restoring SKIP_DIRS later is not blocked by this gate."""
    s = open(p, encoding="utf-8").read()
    s = s.replace('"kitty" "hyprcandy"', '"kitty" "hypr" "hyprcandy"', 1)
    assert s.count("    #setup_custom_config") == 1, "setup_custom_config call not found to enable"
    s = s.replace("    #setup_custom_config", "    setup_custom_config", 1)
    open(p, "w", encoding="utf-8").write(s)


def updater_declares_shipped(p):
    """And the documented opt-out: hypr re-skipped, heredocs still off, fleet already
    synced. Green only with HC_HYPRBARS_HYPR_SHIPPED=1, which the next case asserts."""
    s = open(p, encoding="utf-8").read()
    open(p, "w", encoding="utf-8").write(
        s.replace('"kitty" "hyprcandy"', '"kitty" "hypr" "hyprcandy"', 1))


# The updater gates are opt-in inside build.sh, and run() inherits os.environ, so an
# ambient value would silently turn them on for every case including the baseline. Pin the
# off state here and let a case that wants them override it via its extra env.
# build.sh retired the confirmed groups behind two opt-in switches so a routine build stays
# short. The driver does not get to skip them: pinning both on means every mutation below is
# still judged by the full set, and the one case that clears HC_GATE_ALL proves the reduced
# default set is self-consistent rather than accidentally green.
GATE = {"HC_GATE_CANDYUPDATE": "0", "HC_GATE_ALL": "1"}
CU = {"HC_GATE_CANDYUPDATE": "1", "HC_GATE_ALL": "1"}


def unchanged(_p):
    """No mutation: used to ask whether a legitimate state passes, not just a broken one."""


CASES = [
    # The updater gates are opt-in in build.sh (they cannot see anything on a shipped
    # desktop), so every case below has to ask for them explicitly. The one case that does
    # not is the proof that the retirement is real.
    ("I19a hpp override removed", drop_hpp_override,
     "BarPassElement.hpp does not override disableSimplification", "src"),
    ("I19b cpp returns false", return_false,
     "disableSimplification does not return true", "src"),
    ("I20a fullscreen button deleted", remove_fs,
     "no fullscreen button", "config"),
    ("I20b fullscreen added before minimize", fs_before_minimize,
     "disc order inverted", "config"),
    ("I20c green swapped for a non-macOS green", fs_wrong_green,
     "zoom button is not macOS green", "config"),
    ("I20d action no longer targets {selector}", fs_targets_active,
     "zoom action is not the", "config"),
    ("I20e reverted to true fullscreen", fs_true_fullscreen,
     "zoom action is not the", "config"),
    ("I21a desktop layer blur re-added (strict mode)", readd_desktop_blur,
     "blurred with HC_STRICT_DESKTOP_BLUR=1", "layer", {"HC_STRICT_DESKTOP_BLUR": "1"}),
    ("I21b desktop rules no longer match", drop_desktop_rules,
     "no layer rule matches the quickshell:desktop", "layer"),
    ("I21c desktop click-through rule removed", drop_desktop_ignore_alpha,
     "no ignore_alpha rule", "layer"),
    ("I22a stencil write mask reset dropped", drop_stencil_mask,
     "no glStencilMask(0xFF) before the stencil clear", "src"),
    ("I22b mask reset comes after the clear it guards", mask_after_clear,
     "does not precede glClear(GL_STENCIL_BUFFER_BIT)", "src"),
    ("I22c fill strip no longer extends past the bar", no_fill_strip,
     "bar box no longer extends past the bar", "src"),
    ("I22d band drawn somewhere other than the strip", band_not_drawn_into_the_strip,
     "band is not drawn into the extended bar box", "src"),
    ("I22e cutout rebuilt from position() like upstream", cutout_from_position,
     "cutout is not derived from DECOBOX", "src"),
    ("I22f cutout top ignores bar precedence", cutout_ignores_precedence,
     "cutout top ignores bar_precedence_over_border", "src"),
    ("I22g cutout painted instead of marked", cutout_painted_not_marked,
     "cutout draw is not colour-masked", "src"),
    ("I22h band no longer tested against the cutout", band_not_cut,
     "band render does not test against the cutout stencil", "src"),
    ("I22i stencil state left on for later passes", no_stencil_cleanup,
     "stencil state is not restored after the band render", "src"),
    ("I22j square corner patch creeps back", square_patch_returns,
     "a square junction patch is back", "src"),
    ("I25a inset declaration removed from the header", drop_hpp_inset_declaration,
     "buttonRowInset is not declared", "src"),
    ("I25b press hit box back to raw padding", press_box_back_to_raw_padding,
     "button geometry sites derive their inset", "src"),
    ("I25c visible-button count reserves raw padding", count_reserves_raw_padding,
     "visible-button count still reserves the raw padding", "src"),
    ("I25d inset ignores the border under the bar", inset_ignores_border,
     "button inset does not track the band's corner radius", "src"),
    ("I25e inset replaced by a fixed fraction of the radius", inset_is_a_fixed_bump,
     "inset is no longer arc-derived", "src"),
    ("I25f inset can go below bar_padding", inset_can_shrink_below_padding,
     "inset can drop below bar_padding", "src"),
    ("I25h inset clamp past the bar height removed", inset_is_unbounded,
     "inset is unbounded", "src"),
    ("I25g doButtonPress takes the inset from its caller again", press_box_from_caller,
     "doButtonPress takes its inset from the caller again", "src"),
    ("I23a scratchpad rule back to a static colour", scratchpad_static_border,
     "does not read hc_scratchpad_border", "windowrules"),
    ("I23b state renderer stops publishing the bridge", drop_scratchpad_emit,
     "never writes hc_scratchpad_border", "statescript"),
    ("I23c window rules load before the state file", swap_load_order,
     "hc_scratchpad_border would be nil", "hyprlandlua"),
    ("I24a bar colours read something other than the border state", bar_colors_not_from_border,
     "bar colours are no longer derived from the border pickers", "statescript"),
    ("I24b inactive bar colour is never emitted", drop_inactive_bar_color,
     "emits only one of bar_color", "statescript"),
    ("I24c hyphenated plugin table key emitted", hyphenated_plugin_key,
     "table key is not hc_hyprbars", "statescript"),
    ("I24d unguarded plugin config write", unguarded_bar_write,
     "bar config write is unguarded", "statescript"),
    ("I26a build service downgraded to --stage", service_stages_instead_of_building,
     "does not run 'sync.sh --build'", "units"),
    ("I26a2 build service depends on the mode bit", service_execs_the_script_directly,
     "exec's sync.sh directly", "units"),
    ("I26b rebuild gated on the user's own config", service_gates_on_user_config,
     "does not set HC_HYPRBARS_SKIP_CONFIG=1", "units"),
    ("I26c build service not ordered after the session", service_ignores_the_session,
     "not ordered after hyprland-session.target", "units"),
    ("I26d timer wanted by nothing", timer_nothing_wants,
     "no WantedBy, so enabling it starts nothing", "units"),
    ("I26e boot loads the stale .so, then stages", boot_loads_before_staging,
     "staged after 'hyprctl plugin load'", "config"),
    ("I26f boot never stages a prebuilt", boot_never_stages,
     "does not stage a prebuilt at all", "config"),
    ("I26g ISO first login does not enable the timer", firstboot_skips_timer,
     ".firstboot.sh does not enable hc-hyprbars-sync.timer", "firstboot"),
    ("I26h updater does not enable the timer", updater_skips_timer,
     "does not enable hc-hyprbars-sync.timer", "candyupdate", CU),
    ("I26i updater's generated hyprviz.lua lost the bar", updater_drops_bar_section,
     "no hc-hyprbars bar section", "candyupdate", CU),
    ("I26j updater has no path that delivers the hypr config", updater_closes_hypr_delivery,
     "nothing delivers ~/.config/hypr", "candyupdate", CU),
    ("I26j-alt heredoc route instead of the merge", updater_heredoc_route_instead,
     None, "candyupdate", CU),
    ("I26j-alt declared shipped, delivery closed", updater_declares_shipped,
     None, "candyupdate", {**CU, "HC_HYPRBARS_HYPR_SHIPPED": "1"}),
    ("I26j-off updater gates stay off by default", updater_closes_hypr_delivery,
     None, "candyupdate"),
    ("I26k merge overwrites generated hypr state", updater_merges_generated_state,
     "the merge can overwrite generated state", "candyupdate", CU),
    ("I27a float button deleted", remove_float,
     "no float button", "config"),
    ("I27b float added before zoom", float_before_zoom,
     "added before zoom", "config"),
    ("I27c float block duplicated", duplicate_float,
     "expected 4", "config"),
    ("I27d float action no longer targets {selector}", float_targets_active,
     "float action is not the dock's", "config"),
    ("I27e float button became one-way", float_not_a_toggle,
     "float action is not the dock's", "config"),
    ("I27f float disc inherits the theme colour", float_inherits_theme_colour,
     "missing the declared pair", "config"),
    ("I27g dock's float dispatch renamed", dock_float_renamed,
     "no longer dispatches hl.dsp.window.float", "dock"),
    ("I27h dock's Toggle Floating became one-way", dock_float_one_way,
     "no longer a toggle", "dock"),
    ("I27i float block has no align", float_not_aligned_left,
     "missing the declared pair", "config"),
    ("I27j float snap removed", float_snap_absent,
     "snap is missing or unguarded", "config"),
    ("I27k float snap no longer guarded on floating", float_snap_unguarded,
     "snap is missing or unguarded", "config"),
    ("I27l float snaps centres before resizing", float_snap_wrong_order,
     "snap is out of order", "config"),
    ("I27m dock and disc snap to different sizes", dock_float_snap_drift,
     "one size, two files", "dock"),
    ("I28 binary does not parse align", binary_ignores_align,
     "per-button align is incomplete", "src"),
    ("I27-alt float disc sized differently is still valid", float_other_size,
     None, "config"),
    ("I29a bar baseline left behind the border baseline", bar_baseline_stale,
     "is not the border baseline", "config"),
    ("I30a first-paint pre-fill removed", prefill_absent,
     "pre-fill is missing", "config"),
    ("I30b pre-fill uses the rejected keyword verb", prefill_uses_keyword,
     "this build rejects", "config"),
    ("profile default gate set is self-consistent", unchanged,
     None, "config", {"HC_GATE_ALL": "0"}),
]

rc, out = run(dict(GATE))  # baseline: full gate set (both switches pinned), clean tree
if rc != 0:
    print(f"BASELINE FAILED — nothing to prove yet\n{out}")
    sys.exit(1)
print("BASELINE   clean tree passes (rc=0)")

results = []
for case in CASES:
    label, mutate, expect, kind, *rest = case
    results.append((expect is None,
                    check(label, mutate, expect, kind, rest[0] if rest else None)))
accepted = sum(1 for want, ok_ in results if want and ok_)
caught = sum(1 for want, ok_ in results if not want and ok_)
print(f"\n{caught}/{len(results) - accepted} mutations caught, "
      f"{accepted}/{accepted} valid states accepted")
sys.exit(0 if all(ok_ for _, ok_ in results) else 1)
