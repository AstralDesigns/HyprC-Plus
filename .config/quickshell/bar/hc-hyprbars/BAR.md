# hc-hyprbars and its bar config — maintainer notes

Companion to [PACKAGING-hc-hyprbars.md](../../../../PACKAGING-hc-hyprbars.md), which covers how the
plugin reaches other machines. This file covers how the feature works and why it is shaped the way
it is. Read it before editing any of these:

| file | role |
|---|---|
| `.config/quickshell/bar/hc-hyprbars/` | the fork: `main.cpp`, `barDeco.cpp/.hpp`, `BarPassElement.cpp/.hpp`, `globals.hpp`, plus `build.sh`, `sync.sh`, `check-nonvacuity.py`, `prebuilt/` |
| `hc-hyprbars.so` in that directory | the live image the session loads (swapped by `sync.sh --stage`, never unloaded at runtime) |
| `.config/hypr/hyprviz.lua` | the bar section at the end — config, button row, load hook |
| `.config/quickshell/bar/DockWindow.qml` | the dock, whose menu the bar buttons mirror |
| `.candyinstall/Candy_Update.sh` | `setup_custom_config()`, which regenerates both lua files on a fresh install |

## Why a fork of hyprbars

Forked from <https://github.com/hyprwm/hyprland-plugins> at tag **v0.57.0**, the release cut against
the 0.57 window/decoration API this desktop ships. Reusing a mature decoration plugin is deliberate:
per-window drawing, input grabbing, blur, rounding, hover damage, rule overrides and hyprland's ABI
self-check all already work, and all of them are things a from-scratch minimize plugin would have to
re-invent and get wrong first.

## The minimize contract

Hyprland has no minimize. A client's `xdg_toplevel.set_minimized` is dropped, so the only way to
minimize is to park the window on a special workspace. `bar/MinimizeState.qml` owns that contract
for the shell and `DockWindow.qml` reads `special:hidden` back as "minimized" and restores from it.
The yellow disc therefore dispatches the same move, and it must keep targeting `special:hidden` —
`special:1` is the user's scratchpad, and a bar button that parks windows there silently loses them.

The action has to be the **lua-expression form**. The legacy
`hyprctl dispatch movetoworkspace,special:hidden` spelling is dead on 0.57: hyprctl hands the string
to lua unquoted, so it parses as a syntax error and nothing happens — silently. `check_config` refuses
to build against a config that still uses it.

The plugin's own `add_minimize_button` is deliberately unused: it emits `requests minimize`, the
dropped request. Everything goes through `add_button`, whose `{selector}` expands to
`address:0x<hex>` of the window the bar belongs to. That is the whole point of the fork — clicking
minimize on a window acts on *that* window, not on whichever one is focused.

## The button row

Added first == drawn rightmost. The order in `hyprviz.lua` is close, minimize, zoom, float, which
lands visually as:

```
[float]                                   [green][yellow][red]
```

Two consequences of that order:

- **Truncation priority.** `getVisibleButtonCount` walks the vector and stops at the first disc that
  no longer fits, so on a narrow window float disappears first and close survives longest. Adding
  in any other order silently inverts that.
- **The float disc is the odd one out.** `bar_buttons_alignment` is a single global, so pinning one
  disc to the opposite end needed per-button `align` (below).

Colours are fixed macOS traffic lights (`ff5f56` / `ffbd2e` / `28c840`) plus a neutral key cap for
float (`e8e8e8` disc, `4a4a4a` glyph), not theme-derived — they identify the action, and the header
already carries the theme through `bar_color`. Glyphs are `×` (U+00D7), `–` (U+2013), `⛶` (U+26F6),
`⧉` (U+29C9) with dark fg on all four: hyprland picks black for a light disc anyway, and the
measured contrast (relative luminance) is 0.125 / 0.154 / 0.147 / 0.184 — the float glyph is the
*most* legible of the set.

Glyph coverage was measured, not assumed, with `fc-match "Sans:charset=<cp>"` against
`bar_text_font` (default `Sans` → Noto Sans): `00d7` → DejaVuSans, `2013` → NotoSans, `26f6` →
NotoSansSymbols, `29c9` → AdwaitaMono. All four resolve to a face with a real glyph, so none render
as tofu. `Symbols Nerd Font` was tried for the float icon (U+F10AC) and rejected: it lacks `00d7`,
`2013` and `26f6`, so it would move the *other three* discs onto fallback and split the row's style.

## Per-button `align` (fork-only)

Upstream has one global `bar_buttons_alignment`. The fork adds an optional `align` key to
`add_button` (`""` = follow the row). It is three pieces and all are required:

- `globals.hpp` — `std::string align` in `SHyprButton`
- `main.cpp` — the optional `lua_getfield(L, 1, "align")` read (optional unlike the other four keys;
  absent means follow the row, so the traffic lights need no change)
- `barDeco.cpp` — `buttonOnRight()` applied at **four** geometry sites: `doButtonPress`,
  `renderBarButtons`, `renderBarButtonsText` (scaled *and* unscaled offsets), `damageOnButtonHover`.

Missing any one of the four sites produces a disc that is drawn in one place and clicked in another,
or that never repaints its hover ring. `renderBarButtonsText` draws the glyph only when the bar is
taller than the button, so a mis-positioned glyph is the usual symptom.

## Maximize, not fullscreen

The green disc toggles `mode = 'maximized'`. `mode = 'fullscreen'` would give no margins and no bar,
because the plugin suppresses the bar on true-fullscreen windows (`PML_FULL`) — the window would
lose its own close button.

## Two traps that cost hours

**The config namespace is `hc_hyprbars`, with an underscore.** Hyprland stores every config name
with `:` and `-` rewritten to `.` and `_` (`CConfigManager::luaConfigValueName`,
`/usr/include/hyprland/src/config/lua/ConfigManager.hpp`) and resolves `hl.config` table paths against that store verbatim. A
`["hc-hyprbars"]` key never matches a registered value: the write is dropped with
`unknown config key`, and the bar runs on compile-time defaults with no buttons — which is exactly
what happened once. The plugin's *name*, folder and `.so` keep the hyphenated `hc-hyprbars`.

**Never unload the plugin at runtime, and don't expect a hot-swap to work.** Measured on 0.57.2:
`hyprctl plugin unload <path>` reports ok and drops the plugin from `hyprctl plugins list`, but a
following `plugin load` of the same path comes back with the *same handle* and the *previous build's*
version string — the DSO was never really unmapped, so new code cannot be swapped in. Loading under a
second path spelling does map the new code, but leaves two instances sharing one config store, and
unloading either then aborts the compositor: each copy registers its values in the shared store under
the same names, and `CConfigManager::onPluginUnload()` erases those names while the survivor still
holds pointers to them. Independently, unloading has crashed the session into Hyprland's safe mode
twice (decorations outlive the unload). So upgrades stage the file and let the next login pick it up
— `sync.sh --status` reports that as "restart owed". Config-only changes (buttons, colours) are a
different matter and *are* safe to apply live with `hyprctl reload`.

## Load chain

The buttons are declared in `hyprviz.lua`, not a one-shot script, because `add_button` is
session-scoped: the plugin clears its button vector in its `onPreConfigReload` hook, so any
`hyprctl reload` would otherwise leave bars with no buttons. The plugin also re-runs the whole lua
config when it is loaded, which is why the same file both loads and configures:

```lua
hc_hyprbars_load()  →  sync.sh --stage -q ; hyprctl plugin load <so> && hyprctl reload
```

Staging runs first and inside the same `hl.exec_cmd`, because that call is fire-and-forget and a
separate one could not be trusted to finish before the load. `--stage` only ever *copies*
`prebuilt/<commit>/hc-hyprbars.so` over the live file — it never compiles — so a session can never
end up waiting on a compiler. Without it the `.so` on disk is whatever the previous session left,
the plugin's ABI guard rejects it after a package upgrade, and the desktop comes up with no title
bars. Compiling what is missing is the background `hc-hyprbars-sync.{service,timer}` pair's job,
never that line's.

`hyprland.start` fires before any reload, so the loader runs even when this pass found the plugin
absent — the normal case on a fresh boot. The timer is enabled from the same hook rather than from
firstboot or `Candy_Update.sh`, because `hyprviz.lua` is the one place every path reaches (ISO
install, updater-patched desktop, dev machine).

## Colours and the Control Center

`bar_color` / `bar_color_inactive` are the *same variables* `general:col.active_border` /
`inactive_border` use (`color5` / `background` from `colors.lua`), so the border sliders in Control
Center move the bar with the window border. `coloror()` guards a missing colors file: a nil omitted
from `hl.config` is harmless, but a nil reaching `add_button` is a hard Lua error that aborts the
whole config.

`inactive_button_color` is deliberately left at its default 0. While it is set, the plugin repaints
every button with it when the window loses focus and the traffic lights turn grey.

`bar_opaque = true` is separate from opacity: the window is translucent (`active_opacity`), and
without it the desktop and other windows show through the header. It drops only the bar's share; the
client area and border keep the window's opacity.

## Gates

`./build.sh --check` runs the source gates plus the config gate. Every shipped fix has one, and
`check-nonvacuity.py` breaks the inputs on purpose to prove each gate can fail.

- `HC_GATE_ALL=1` — gates retired from the default run once their fix was confirmed in the shipped
  image: **I16–I25** in `check_sources` (band alpha, blur agreement, simplifier opt-out,
  stencil/junction theming, button-inset internals) and **I17–I24** in `check_config` (shipped look,
  zoom semantics, desktop layer rule, scratchpad bridge, colour derivation). They stay maintained:
  the driver pins the flag, so a regression still shows up as an uncaught mutation.
- `HC_STRICT_DESKTOP_BLUR=1` — the retired blur half of I21 (see above).
- `HC_HYPRBARS_SKIP_CONFIG=1` — source gates only; set by the sync service, never by a maintainer.
- `HC_HYPRBARS_HYPR_SHIPPED=1` — declares that the bar's `~/.config/hypr` side has reached every
  desktop, so the updater may close the delivery path again. Set it *as part of* that cleanup, not
  before it: with neither path open and no flag, an updated desktop silently keeps a `hyprviz.lua`
  with no bar section.
- `HC_GATE_CANDYUPDATE=1` — gates I13–I15, which check `Candy_Update.sh`'s `setup_custom_config()`.
  That function is re-commented out in the upstream clone, so they would veto a merge that is
  actually correct.
- `HC_DOCKQML` points the parity gate at a dock file elsewhere; unset skips that half of I27 with a
  `note:` rather than failing, so the gate works on a machine with no shell checkout.

The parity gate (I27) compares the float disc's dispatch against `_floatAddr` in `DockWindow.qml`
rather than hardcoding the command, so it fails when the dock changes and the bar didn't follow. It
is the only gate that can catch the mistake of copying the dock's *old* command.

## Changes made to the fork

Deltas from upstream hyprbars, each marked in the sources with a `hc-hyprbars fork:` comment:

| change | file | why |
|---|---|---|
| `{address}` / `{selector}` token expansion in button actions | `barDeco.cpp` `expandButtonCmd` | 0.57 has no per-window "this window" selector, so a command run from two windows' bars would both hit the focused one |
| optional `align` key on `add_button` | `globals.hpp`, `main.cpp`, `barDeco.cpp` | left-pin one disc while the row stays right-aligned |
| config `bar_color_inactive` | `main.cpp:195` | lets the bar track `general:col.active/inactive_border` |
| config `bar_opaque` | `main.cpp:205`, `BarPassElement.cpp` | solid header on a translucent window; the render element must mirror the decision or the band flickers |
| focus tracking no longer gated on `inactive_button_color` | `barDeco.cpp:574` | the bar background needs focus too |
| arc-aware `buttonRowInset()` | `barDeco.hpp:88` | discs used to crowd the rounded corner |
| render-plan keep for the bar element | `BarPassElement.cpp:36` | the simplifier was dropping the band, losing the bar background |
| `HC_BARS_VERSION` passed with `-D` | `build.sh` | the version doubles as a build fingerprint; `sync.sh` compares it |
| `hyprbars` → `hc-hyprbars` throughout | all | plugin name, config namespace `plugin:hc_hyprbars:`, rule effects `hc-hyprbars:{no_bar,bar_color,title_color}`, Lua namespace `hc_hyprbars`, decoration display name `HcHyprbar` — so it can coexist with, or replace, upstream hyprbars without clobbering its keys |
