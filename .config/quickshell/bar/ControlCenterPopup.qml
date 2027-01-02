pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Layouts
import QtQuick.Controls
import QtQuick.Effects
import QtCore
import Quickshell
import Quickshell.Wayland
import Quickshell.Hyprland
import Quickshell.Io
import "scripts/cavapaint.js" as CP

// ═══════════════════════════════════════════════════════════════════════════
//  Control Center — hyprcandy quickshell edition.
//
//  Layout:
//    • Anchored like startmenu/notifications — same gap from bar edge,
//      horizontally centered, tracks top/bottom bar position.
//    • Left sidebar (vertical nav) → Right content pane
//    • Sidebar: user icon (click → wallpaper picker) + tab buttons
//    • Content: Bar sub-tabs + Hyprland / Themes / Dock / Menus / SDDM
//
//  Slider style matches startmenu SliderBg exactly:
//    trough = 14 px tall, innerH = 8 px, gradient fill (inversePrimary→onPrimary), dot-glyph thumb.
//
//  User-icon gallery (wpPickerOverlay):
//    • Clicking the user icon circle opens a folder-browsing overlay rendered
//      ABOVE the control center (higher layer order).
//    • Clicking an image opens the avatar crop overlay to set it as the user
//      icon; right-clicking opens a coverflow lightbox preview (ported from the
//      wallpaper panel's local-folder lightbox) with ← / → cycle + Enter apply.
//
//  Layer: Top layer, explicit width/height so the surface only wraps the popup
//         (no full-screen stretch → blur only around the panel, not full-width).
// ═══════════════════════════════════════════════════════════════════════════
PanelWindow {
    id: ccWin

    // ── Weather location state ────────────────────────────────────────────────
    readonly property string _weatherLocFile: Quickshell.env("HOME") + "/.config/hyprcandy/weather-location.conf"
    property string _weatherPinnedName: ""   // display name of pinned location
    property bool   _weatherPinned:     false
    property double _weatherPinnedLat:  0.0
    property double _weatherPinnedLon:  0.0

    // ── Bar state (read from qs_bar_state.json, same as startmenu) ───────
    property bool   _barAtBottom: Config.barPosition === "bottom"
    property real _barGap: Config.barMode === "fixed"
        ? (Config.shellArmThickness + Config.moduleHeight + Config.barPad + (Config.fixedFusedPanels ? FusedPopups.barEdgeGap : 6))
        : ((Config.barMode === "shell" ? (Config.shellArmThickness + Config.outerMarginTop - 8) : Config.outerMarginTop + 4) + Config.barHeight)
    property real _barGapBot: Config.barMode === "fixed"
        ? (Config.shellArmThickness + Config.moduleHeight + Config.barPad + (Config.fixedFusedPanels ? FusedPopups.barEdgeGap : 6))
        : ((Config.barMode === "shell" ? (Config.shellArmThickness + Config.outerMarginBottom - 8) : Config.outerMarginBottom + 4) + Config.barHeight)
    property real   _sideMargin:  Config.outerMarginSide

    // ── Scripts directory
    readonly property string scriptDir: Quickshell.env("HOME") + "/.config/quickshell/bar/scripts"

    // X-Ray live state — preloaded on CC open so the Hyprland-tab pill matches reality.
    property bool _xrayOn: false

    // ── Login-shell switcher: floating-installer kitty (mirrors UpdatesPopup) ──
    // CC lives in a Loader gated on ControlCenterState.visible, so hiding it
    // DESTROYS this component and Quickshell's Process destructor would kill
    // the kitty child (unlike UpdatesPopup, which is instantiated persistently
    // and never torn down). setsid --fork orphans kitty into its own session so
    // the terminal survives the CC being hidden.
    Process {
        id: shellSwitchProc
        running: false
        command: [
            "setsid", "--fork", "kitty",
            "--class", "floating-installer",
            "--title", "   Change Shell",
            "-e", "bash", "-ic",
            ccWin.scriptDir + "/shell-switch.sh"
        ]
        onExited: running = false
    }

    // Dock geometry/values are owned directly by Config now (no config.js read).
    // Auto-hide + layer + margin — bar values come from Config directly;
    // dock values still need _confReadProc since GJS is a separate process
    property bool   _barAhEnabled:  Config.barAutoHide
    property string _barAhDelay:    Config.barAutoHideDelay.toString()
    property bool   _dockAhEnabled: Config.dockAutoHide
    property string _dockAhDelay:   Config.dockAutoHideDelay.toString()
    property int    _dockMarginVal: Config.dockMargin

    // ── SDDM current values ───────────────────────────────────────────────
    property string _sddmHeaderVal:  ""
    property string _sddmFormVal:    "center"
    property string _sddmBlurVal:    "55"
    property string _sddmWidthVal:   ""
    property string _sddmHeightVal:  ""
    property string _sddmFontVal:    ""

    // ── Hyprland entry values ─────────────────────────────────────────────
    property string _opacEntryVal:       ""
    property string _blurSizeEntryVal:   ""
    property string _blurPassesEntryVal: ""
    property string _gapsInnerEntryVal:  ""
    property string _gapsOuterEntryVal:  ""
    property string _borderWEntryVal:    ""
    property string _borderREntryVal:    ""
    property string _currentLayout:      ""   // "scrolling" | "dwindle" | "master" | "monocle"

    // Game-mode mirror of the ALT+G hyprviz.lua keybind: true = eye-candy off
    // (animations/blur/shadow disabled). Seeded from live Hyprland config on open.
    property bool   _gameMode:           false

    // hyprviz.lua misc:disable_splash_rendering. Not a live option — Hyprland
    // draws the splash once at compositor start — so it is read from the file
    // rather than from hyprctl getoption.
    property bool   _splashDisabled:     false

    // ── Hyprland slider real-number backing (used by CCSlider; seeded from
    //    hyprcandy-bar.conf [hyprland] on open, or Config.hyprDefault* if unset) ──
    property real _hyprOpacSlider:    -1   // -1 = not yet loaded from state file
    property real _winBgAlpha:       -1   // -1 = not yet read from gtk template
    property int  _hyprBlurSzSlider:  -1
    property int  _hyprBlurPsSlider:  -1
    property int  _hyprGapsInSlider:  -1
    property int  _hyprGapsOutSlider: -1
    property int  _hyprBorderWSlider: -1
    property int  _hyprBorderRSlider: -1

    // Resolved slider value: state-file value if set, otherwise Config default
    readonly property real hyprOpacVal:    _hyprOpacSlider    >= 0 ? _hyprOpacSlider    : Config.hyprDefaultOpacity
    readonly property int  hyprBlurSzVal:  _hyprBlurSzSlider  >= 0 ? _hyprBlurSzSlider  : Config.hyprDefaultBlurSize
    readonly property int  hyprBlurPsVal:  _hyprBlurPsSlider  >= 0 ? _hyprBlurPsSlider  : Config.hyprDefaultBlurPasses
    readonly property int  hyprGapsInVal:  _hyprGapsInSlider  >= 0 ? _hyprGapsInSlider  : Config.hyprDefaultGapsIn
    readonly property int  hyprGapsOutVal: _hyprGapsOutSlider >= 0 ? _hyprGapsOutSlider : Config.hyprDefaultGapsOut
    readonly property int  hyprBorderWVal: _hyprBorderWSlider >= 0 ? _hyprBorderWSlider : Config.hyprDefaultBorderW
    readonly property int  hyprBorderRVal: _hyprBorderRSlider >= 0 ? _hyprBorderRSlider : Config.hyprDefaultBorderR

    // ── Hyprland border colors ─────────────────────────────────────────────
    property color _activeBorderColor:   Theme.cPrimary
    property color _inactiveBorderColor: Theme.cOnSecondary
    
    // Border color mode: "matugen" | "pywal"
    property string _activeBorderMode: "matugen"
    property string _inactiveBorderMode: "matugen"
    
    // Selected matugen variables for borders
    property string _activeBorderVar: "$source_color"
    property string _inactiveBorderVar: "$background"

    // Selected pywal variables for borders
    property string _activeBorderPywalVar: "$color4"
    property string _inactiveBorderPywalVar: "$color0"

    // Available matugen border variables
    readonly property var _matugenBorderVars: [
        {label: "$source_color", var: "$source_color"},
        {label: "$primary", var: "$primary"},
        {label: "$primary_container", var: "$primary_container"},
        {label: "$primary_fixed_dim", var: "$primary_fixed_dim"},
        {label: "$inverse_primary", var: "$inverse_primary"},
        {label: "$secondary", var: "$secondary"},
        {label: "$secondary_container", var: "$secondary_container"},
        {label: "$secondary_fixed_dim", var: "$secondary_fixed_dim"},
        {label: "$tertiary", var: "$tertiary"},
        {label: "$tertiary_container", var: "$tertiary_container"},
        {label: "$tertiary_fixed_dim", var: "$tertiary_fixed_dim"},
        {label: "$background", var: "$background"},
        {label: "$surface", var: "$surface"},
        {label: "$surface_container", var: "$surface_container"},
        {label: "$outline", var: "$outline"},
        {label: "$outline_variant", var: "$outline_variant"},
        {label: "$on_secondary", var: "$on_secondary"},
        {label: "$scrim", var: "$scrim"}
    ]

    // Available pywal border variables (color0–color15 + foreground/background)
    readonly property var _pywalBorderVars: [
        {label: "$color0",      var: "$color0"},
        {label: "$color1",      var: "$color1"},
        {label: "$color2",      var: "$color2"},
        {label: "$color3",      var: "$color3"},
        {label: "$color4",      var: "$color4"},
        {label: "$color5",      var: "$color5"},
        {label: "$color6",      var: "$color6"},
        {label: "$color7",      var: "$color7"},
        {label: "$color8",      var: "$color8"},
        {label: "$color9",      var: "$color9"},
        {label: "$color10",     var: "$color10"},
        {label: "$color11",     var: "$color11"},
        {label: "$color12",     var: "$color12"},
        {label: "$color13",     var: "$color13"},
        {label: "$color14",     var: "$color14"},
        {label: "$color15",     var: "$color15"},
        {label: "$foreground",  var: "$foreground"},
        {label: "$background",  var: "$background"}
    ]

    // Available wallust border variables (color0–color15)
    readonly property var _wallustBorderVars: [
        {label: "$color0",  var: "$color0"},
        {label: "$color1",  var: "$color1"},
        {label: "$color2",  var: "$color2"},
        {label: "$color3",  var: "$color3"},
        {label: "$color4",  var: "$color4"},
        {label: "$color5",  var: "$color5"},
        {label: "$color6",  var: "$color6"},
        {label: "$color7",  var: "$color7"},
        {label: "$color8",  var: "$color8"},
        {label: "$color9",  var: "$color9"},
        {label: "$color10", var: "$color10"},
        {label: "$color11", var: "$color11"},
        {label: "$color12", var: "$color12"},
        {label: "$color13", var: "$color13"},
        {label: "$color14", var: "$color14"},
        {label: "$color15", var: "$color15"}
    ]

    // Helper: resolve a pywal $varname to a live color via Theme.walColors
    // (Theme.walColors is a JS object populated from ~/.cache/wal/colors-hyprland.conf)
    function _resolvePywalColor(varName) {
        if (typeof Theme.walColors === "object" && Theme.walColors !== null) {
            const key = varName.replace(/^\$/, "")
            const val = Theme.walColors[key]
            if (val) return val
        }
        return Theme.cPrimary
    }

    // Helper: resolve a wallust $colorN to a live color via Theme.wallustColors
    // (Theme.wallustColors is a JS object populated from WallustColors.qml)
    function _resolveWallustColor(varName) {
        if (typeof Theme.wallustColors === "object" && Theme.wallustColors !== null) {
            const key = varName.replace(/^\$/, "")
            const val = Theme.wallustColors[key]
            if (val) return val
        }
        // Fallback to typed cWc* properties when map isn't populated yet
        switch (varName) {
            case "$color0":  return Theme.cWc0
            case "$color1":  return Theme.cWc1
            case "$color2":  return Theme.cWc2
            case "$color3":  return Theme.cWc3
            case "$color4":  return Theme.cWc4
            case "$color5":  return Theme.cWc5
            case "$color6":  return Theme.cWc6
            case "$color7":  return Theme.cWc7
            case "$color8":  return Theme.cWc8
            case "$color9":  return Theme.cWc9
            case "$color10": return Theme.cWc10
            case "$color11": return Theme.cWc11
            case "$color12": return Theme.cWc12
            case "$color13": return Theme.cWc13
            case "$color14": return Theme.cWc14
            case "$color15": return Theme.cWc15
            default:         return Theme.cWc7
        }
    }

    // Helper: resolve a matugen $varname to live Theme color (mirrors Config._cavaThemeColor)
    function _cavaThemeColorLocal(varName) {
        switch (varName) {
            case "$source_color":           return Theme.cPrimary
            case "$primary":                return Theme.cPrimary
            case "$on_primary":             return Theme.cOnPrimary
            case "$primary_container":      return Theme.cPrimaryContainer
            case "$on_primary_container":   return Theme.cOnPrimaryContainer
            case "$primary_fixed":          return Theme.cPrimaryFixed
            case "$primary_fixed_dim":      return Theme.cPrimaryFixedDim
            case "$inverse_primary":        return Theme.cInversePrimary
            case "$secondary":              return Theme.cSecondary
            case "$on_secondary":           return Theme.cOnSecondary
            case "$secondary_container":    return Theme.cSecondaryContainer
            case "$secondary_fixed_dim":    return Theme.cPrimaryFixedDim
            case "$tertiary":               return Theme.cTertiary
            case "$on_tertiary":            return Theme.cOnSurf
            case "$tertiary_container":     return Theme.cTertiaryContainer
            case "$tertiary_fixed_dim":     return Theme.cTertiary
            case "$background":             return Theme.cBackground
            case "$on_background":          return Theme.cOnBackground
            case "$surface":                return Theme.cSurface
            case "$surface_variant":        return Theme.cSurfVariant
            case "$surface_container":      return Theme.cSurfMid
            case "$surface_container_low":  return Theme.cSurfLow
            case "$surface_container_high": return Theme.cSurfHi
            case "$on_surface":             return Theme.cOnSurf
            case "$on_surface_variant":     return Theme.cOnSurfVar
            case "$inverse_surface":        return Theme.cInverseSurface
            case "$outline":                return Theme.cOutline
            case "$outline_variant":        return Theme.cOutVar
            case "$error":                  return Theme.cErr
            case "$scrim":                  return Theme.cScrim
            case "$shadow":                 return Theme.cShadow
            // Wallust colors
            case "$color0":                 return Theme.cWc0
            case "$color1":                 return Theme.cWc1
            case "$color2":                 return Theme.cWc2
            case "$color3":                 return Theme.cWc3
            case "$color4":                 return Theme.cWc4
            case "$color5":                 return Theme.cWc5
            case "$color6":                 return Theme.cWc6
            case "$color7":                 return Theme.cWc7
            case "$color8":                 return Theme.cWc8
            case "$color9":                 return Theme.cWc9
            case "$color10":                return Theme.cWc10
            case "$color11":                return Theme.cWc11
            case "$color12":                return Theme.cWc12
            case "$color13":                return Theme.cWc13
            case "$color14":                return Theme.cWc14
            case "$color15":                return Theme.cWc15
            default:                        return Theme.cPrimary
        }
    }

    // Resolve a "$varname" string → the matching Theme color
    // Used by the cava color pickers to apply matugen vars to Config properties
    // Load launcher + sddm + hyprland values when CC opens
    Connections {
        target: ControlCenterState
        function onVisibleChanged() {
            if (ControlCenterState.visible) {
                // Force activation tab when not licensed — runs before any
                // other reader so the user always lands on tab 6 first.
                if (!LicenseState.activated) {
                    mainStack.currentIndex = 6
                    ccTabSettings.activeTab = 6
                    return
                }
                _sddmValReader.running = true
                _weatherLocReader.running = true
                _hyprlandValReader.running = true
                _layoutReader.running = true
                _hyprStateReader.running = true
                _xrayStatusReader.running = true
                _gameModeReader.running   = true
                _splashFlagReader.running = true
                ccWin._maybereVerify()
            }
        }
    }

    // Kick all readers immediately on component creation (CC uses Loader so
    // Component.onCompleted fires each time the CC opens).
    Component.onCompleted: {
        // Bar autohide state comes from Config — already bound via property defaults above.
        // Dock values are Config-driven outright now (qs dock) — no conf readers.
        _hyprlandValReader.running = true
        _layoutReader.running      = true
        _sddmValReader.running     = true
        _weatherLocReader.running  = true
        _hyprStateReader.running   = true
        _winBgAlphaReader.running  = true
        _xrayStatusReader.running  = true
        _gameModeReader.running    = true
        _splashFlagReader.running  = true
        // Seed from persisted value immediately; reader overrides only on first-ever launch
        if (ccAppearanceSettings.winBgAlpha > 0)
            ccWin._winBgAlpha = ccAppearanceSettings.winBgAlpha
    }

    // X-Ray status reader (top-level so it runs on every CC open regardless of tab).
    Process {
        id: _xrayStatusReader
        command: [scriptDir + "/hyprland-xray.sh", "status"]
        running: false
        stdout: SplitParser {
            splitMarker: "\n"
            onRead: function(l) { const t = l.trim(); if (t === "on" || t === "off") ccWin._xrayOn = (t === "on") }
        }
    }

    // Game-mode state reader: mirrors the ALT+G keybind, which turns ALL THREE
    // of animations/blur/shadow off. Reading animations:enabled alone falsely
    // reported game-mode whenever an animation preset disabled animations while
    // blur/shadow stayed on, so the pill lit up on CC launch with no game-mode.
    // Active only when all three are off. Top-level so it re-syncs on every CC
    // open even if the keybind flipped state meanwhile.
    Process {
        id: _gameModeReader
        command: ["bash", "-c",
            "hyprctl getoption animations:enabled -j 2>/dev/null; " +
            "hyprctl getoption decoration:blur:enabled -j 2>/dev/null; " +
            "hyprctl getoption decoration:shadow:enabled -j 2>/dev/null"]
        running: false
        property bool _anim: true
        property bool _blur: true
        property bool _shadow: true
        onRunningChanged: if (running) { _anim = true; _blur = true; _shadow = true }
        stdout: SplitParser {
            splitMarker: "\n"
            onRead: function(l) {
                const m = l.match(/"bool":\s*(true|false)/)
                if (!m) return
                const on = m[1] === "true"
                if (l.indexOf('"animations:enabled"') > -1)             _gameModeReader._anim = on
                else if (l.indexOf('"decoration:blur:enabled"') > -1)   _gameModeReader._blur = on
                else if (l.indexOf('"decoration:shadow:enabled"') > -1) _gameModeReader._shadow = on
                else return
                ccWin._gameMode = !_gameModeReader._anim && !_gameModeReader._blur && !_gameModeReader._shadow
            }
        }
    }
    // Game-mode writer: ON disables animations/blur/shadow, OFF restores them
    // (same three keywords as the hyprviz.lua hl.config block).
    Process {
        id: _gameModeProc
        running: false
        onExited: running = false
    }
    // Live sync while the CC is open: re-read animations:enabled on a short poll
    // so pressing the ALT+G keybind with the popup already visible flips the
    // pill without closing/reopening. Only runs while the CC is shown, so no
    // cost when it's hidden.
    Timer {
        id: _gameModePoll
        interval: 600
        repeat: true
        running: ControlCenterState.visible && LicenseState.activated
        onTriggered: if (!_gameModeReader.running) _gameModeReader.running = true
    }

    // Splash-flag reader: seeds the Desktop-tab pill from hyprviz.lua's misc block
    // (top-level, so it re-syncs on every CC open even if the file was edited
    // elsewhere). Only a literal true/false is accepted, so a missing file or a
    // commented-out key leaves the persisted state alone.
    Process {
        id: _splashFlagReader
        command: ["bash", "-c",
            "grep -m1 -E '^[[:space:]]*disable_splash_rendering[[:space:]]*=' " +
            "\"$HOME/.config/hypr/hyprviz.lua\" 2>/dev/null " +
            "| tr -d ' \t' | cut -d= -f2 | cut -d, -f1"]
        running: false
        stdout: SplitParser {
            splitMarker: "\n"
            onRead: function(l) {
                const t = l.trim().toLowerCase()
                if (t === "true" || t === "false") ccWin._splashDisabled = (t === "true")
            }
        }
        onExited: running = false
    }
    // Splash-flag writer: rewrites just that one key in the misc block, then
    // reloads only if the file actually carries the new bool.
    Process {
        id: _splashFlagProc
        running: false
        onExited: running = false
    }

    // Read hyprland config values
    Process {
        id: _hyprlandValReader
        // Read from the Lua-aware helper. It resolves Control Center state first,
        // then falls back to the migrated/static Hyprland defaults.
        command: ["bash", "-c",
            'h="$HOME/.config/quickshell/bar/scripts/hyprland-lua-state.sh"; ' +
            '"$h" get opacity; ' +
            '"$h" get blur_size; ' +
            '"$h" get blur_passes; ' +
            '"$h" get gaps_in; ' +
            '"$h" get gaps_out; ' +
            '"$h" get border_size; ' +
            '"$h" get rounding; ' +
            '"$h" get active_border; ' +
            '"$h" get inactive_border; ' +
            'hyprctl getoption general:layout -j 2>/dev/null | grep -oP "(?<=\\\"str\\\": \\\")[^\\\"]+" || ' +
            'hyprctl getoption general:layout 2>/dev/null | awk "/^str:/{print \\$2}"']
        running: false
        property string _output: ""
        stdout: SplitParser {
            splitMarker: "\n"
            onRead: function(l) { _hyprlandValReader._output += l.trim() + "\n" }
        }
        Component.onCompleted: {
            // Restore persisted border colors and modes on startup
            if (ccBorderColorSettings.activeBorderMode !== "")
                ccWin._activeBorderMode = ccBorderColorSettings.activeBorderMode
            if (ccBorderColorSettings.inactiveBorderMode !== "")
                ccWin._inactiveBorderMode = ccBorderColorSettings.inactiveBorderMode
            if (ccBorderColorSettings.activeBorderVar !== "")
                ccWin._activeBorderVar = ccBorderColorSettings.activeBorderVar
            if (ccBorderColorSettings.inactiveBorderVar !== "")
                ccWin._inactiveBorderVar = ccBorderColorSettings.inactiveBorderVar
            if (ccBorderColorSettings.activeBorderPywalVar !== "")
                ccWin._activeBorderPywalVar = ccBorderColorSettings.activeBorderPywalVar
            if (ccBorderColorSettings.inactiveBorderPywalVar !== "")
                ccWin._inactiveBorderPywalVar = ccBorderColorSettings.inactiveBorderPywalVar
            if (ccBorderColorSettings.activeBorderColor !== "")
                ccWin._activeBorderColor = ccBorderColorSettings.activeBorderColor
            if (ccBorderColorSettings.inactiveBorderColor !== "")
                ccWin._inactiveBorderColor = ccBorderColorSettings.inactiveBorderColor
            // Cava color mode/var/binding now owned by Config — no CC-side restore needed
        }
        onExited: {
            const lines = _output.trim().split("\n")
            _output = ""
            // Only update backing properties — let the text: bindings propagate.
            // Direct TI.text assignments break QML bindings permanently.
            if (lines[0] && lines[0].length > 0) _opacEntryVal       = lines[0]
            if (lines[1] && lines[1].length > 0) _blurSizeEntryVal   = lines[1]
            if (lines[2] && lines[2].length > 0) _blurPassesEntryVal = lines[2]
            if (lines.length > 3) _gapsInnerEntryVal = lines[3] || "0"
            if (lines.length > 4) _gapsOuterEntryVal = lines[4] || "0"
            if (lines.length > 5) _borderWEntryVal   = lines[5] || "0"
            if (lines.length > 6) _borderREntryVal   = lines[6] || "0"
            // Parse border colors — detect matugen/pywal variables or hex colors
            if (lines.length > 7) {
                const activeVal = lines[7] ? lines[7].trim() : ""
                if (activeVal.length > 0) {
                    if (activeVal.startsWith("$color") || activeVal === "$foreground" || activeVal === "$background" && lines[7].indexOf("color") < 0) {
                        // Pywal variable detected (color0-color15, foreground, background from wal)
                        // NOTE: "$background" exists in BOTH _matugenBorderVars and _pywalBorderVars,
                        // so the raw value alone can't tell them apart. Fall back to the last
                        // persisted mode/var to break the tie instead of always assuming matugen.
                        const isPywal = /^\$(color\d+|foreground)$/.test(activeVal) ||
                            (activeVal === "$background" &&
                             ccBorderColorSettings.activeBorderMode === "pywal" &&
                             ccBorderColorSettings.activeBorderPywalVar === "$background")
                        if (isPywal) {
                            ccWin._activeBorderMode = "pywal"
                            ccWin._activeBorderPywalVar = activeVal
                        } else if (activeVal.startsWith("$")) {
                            ccWin._activeBorderMode = "matugen"
                            ccWin._activeBorderVar = activeVal
                        }
                    } else if (activeVal.startsWith("$")) {
                        // Matugen variable detected
                        ccWin._activeBorderMode = "matugen"
                        ccWin._activeBorderVar = activeVal
                    } else {
                        // Hex color detected
                        ccWin._activeBorderMode = "matugen"
                        const hex = activeVal.replace(/^#+/, "").replace(/^0x/, "")
                        if (hex.startsWith("ff") && hex.length === 8) {
                            ccWin._activeBorderColor = "#" + hex.substring(2)
                        } else if (hex.length === 8) {
                            ccWin._activeBorderColor = "#" + hex
                        } else {
                            ccWin._activeBorderColor = "#" + hex
                        }
                    }
                }
            }
            if (lines.length > 8) {
                const inactiveVal = lines[8] ? lines[8].trim() : ""
                if (inactiveVal.length > 0) {
                    // NOTE: "$background" exists in BOTH _matugenBorderVars and _pywalBorderVars
                    // (and is the DEFAULT matugen var for inactive border, see _inactiveBorderVar),
                    // so a raw value of "$background" is inherently ambiguous — the regex alone
                    // can't tell whether it came from matugen or pywal. Fall back to the last
                    // persisted mode/var to break the tie instead of always assuming matugen,
                    // which is what was causing pywal's "$background" selection to keep
                    // reverting to matugen every time the panel re-read the config.
                    const isPywal = /^\$(color\d+|foreground)$/.test(inactiveVal) ||
                        (inactiveVal === "$background" &&
                         ccBorderColorSettings.inactiveBorderMode === "pywal" &&
                         ccBorderColorSettings.inactiveBorderPywalVar === "$background")
                    if (isPywal) {
                        ccWin._inactiveBorderMode = "pywal"
                        ccWin._inactiveBorderPywalVar = inactiveVal
                    } else if (inactiveVal.startsWith("$")) {
                        // Matugen variable detected
                        ccWin._inactiveBorderMode = "matugen"
                        ccWin._inactiveBorderVar = inactiveVal
                    } else {
                        // Hex color detected
                        ccWin._inactiveBorderMode = "matugen"
                        const hex = inactiveVal.replace(/^#+/, "").replace(/^0x/, "")
                        if (hex.startsWith("ff") && hex.length === 8) {
                            ccWin._inactiveBorderColor = "#" + hex.substring(2)
                        } else if (hex.length === 8) {
                            ccWin._inactiveBorderColor = "#" + hex
                        } else {
                            ccWin._inactiveBorderColor = "#" + hex
                        }
                    }
                }
            }
            // Parse current layout (line 9 — from hyprctl getoption or grep fallback)
            if (lines.length > 9 && lines[9] && lines[9].trim().length > 0)
                ccWin._currentLayout = lines[9].trim().toLowerCase()
        }
    }
    // ── Shared conf writer for hyprcandy-bar.conf ────────────────────────────
    // All auto-hide and layer writes funnel through this single Process.
    // The caller sets _cmd then starts the process.  If a write is already
    // in-flight, _pendingCmd captures the latest command; it is launched
    // immediately when the current run finishes so no slider value is lost.
    Process {
        id: _confWriteProc
        property string _cmd: ""
        property string _pendingCmd: ""
        command: ["bash", "-c", _confWriteProc._cmd]
        onExited: {
            running = false
            if (_pendingCmd !== "") {
                _cmd = _pendingCmd
                _pendingCmd = ""
                running = true
            }
        }
    }

    // ── Read hyprcandy-bar.conf on CC open ────────────────────────────────────
    Process {
        id: _confReadProc
        command: ["bash", "-c",
            "f=\"$HOME/.config/hyprcandy/hyprcandy-bar.conf\"; " +
            "[ -f \"$f\" ] || exit 0; " +
            "awk '/^\\[bar\\]/{s=1;next} /^\\[/{s=0} s&&/^autohide=/{print \"BAR_AH=\"$0} s&&/^autohide_delay=/{print \"BAR_DELAY=\"$0}' \"$f\"; " +
            "awk '/^\\[dock\\]/{s=1;next} /^\\[/{s=0} s&&/^autohide=/{print \"DOCK_AH=\"$0} s&&/^autohide_delay=/{print \"DOCK_DELAY=\"$0} s&&/^margin_from_edge=/{print \"DOCK_MARGIN=\"$0}' \"$f\""]
        running: false
        stdout: SplitParser {
            splitMarker: "
"
            onRead: function(l) {
                const kv = l.trim()
                // Bar autohide is now owned by Config.qml — skip BAR_* keys
                if      (kv.startsWith("DOCK_AH=autohide="))         { ccWin._dockAhEnabled = kv.slice(17) === "true";  Config.dockAutoHide      = ccWin._dockAhEnabled }
                else if (kv.startsWith("DOCK_DELAY=autohide_delay=")) { ccWin._dockAhDelay   = kv.slice(26);            Config.dockAutoHideDelay = parseInt(kv.slice(26)) || 5 }
                else if (kv.startsWith("DOCK_MARGIN=margin_from_edge=")){ ccWin._dockMarginVal = parseInt(kv.slice(29)) || 6; Config.dockMargin = ccWin._dockMarginVal }
            }
        }
    }

    // ── Read [hyprland] slider values from hyprcandy-bar.conf ────────────────
    // Keyboard layout overrides — mirror hyprcandy-bar.conf [hyprland] kb_* keys.
    // Blank when never set (fresh install); _hyprStateReader repopulates on open.
    property string _kbLayout:  ""
    property string _kbVariant: ""
    property string _kbModel:   ""
    property string _kbOptions: ""

    // Values written here take priority over Config.hyprDefault* fallbacks.
    Process {
        id: _hyprStateReader
        command: ["bash", "-c",
            "f=\"$HOME/.config/hyprcandy/hyprcandy-bar.conf\"; " +
            "[ -f \"$f\" ] || exit 0; " +
            "awk '/^\\[hyprland\\]/{s=1;next} /^\\[/{s=0} s{print}' \"$f\""]
        running: false
        property string _buf: ""
        onRunningChanged: if (running) _buf = ""
        stdout: SplitParser {
            splitMarker: "\n"
            onRead: function(l) { _hyprStateReader._buf += l.trim() + "\n" }
        }
        onExited: {
            const lines = _buf.trim().split("\n")
            _buf = ""
            for (const line of lines) {
                const eq = line.indexOf("=")
                if (eq < 0) continue
                const k = line.slice(0, eq).trim()
                const v = line.slice(eq + 1).trim()
                if      (k === "opacity")     { const f = parseFloat(v); if (!isNaN(f)) ccWin._hyprOpacSlider    = f }
                else if (k === "blur_size")   { const i = parseInt(v);   if (!isNaN(i)) ccWin._hyprBlurSzSlider  = i }
                else if (k === "blur_passes") { const i = parseInt(v);   if (!isNaN(i)) ccWin._hyprBlurPsSlider  = i }
                else if (k === "gaps_in")     { const i = parseInt(v);   if (!isNaN(i)) ccWin._hyprGapsInSlider  = i }
                else if (k === "gaps_out")    { const i = parseInt(v);   if (!isNaN(i)) ccWin._hyprGapsOutSlider = i }
                else if (k === "border_size") { const i = parseInt(v);   if (!isNaN(i)) ccWin._hyprBorderWSlider = i }
                else if (k === "rounding")    { const i = parseInt(v);   if (!isNaN(i)) ccWin._hyprBorderRSlider = i }
                else if (k === "kb_layout")   { ccWin._kbLayout  = v }
                else if (k === "kb_variant")  { ccWin._kbVariant = v }
                else if (k === "kb_model")    { ccWin._kbModel   = v }
                else if (k === "kb_options")  { ccWin._kbOptions = v }
            }
        }
    }


    // Reads current alpha from gtk4 matugen template so the slider seeds correctly on open.
    Process {
        id: _winBgAlphaReader
        command: ["bash", "-c",
            "grep -oP '(?<=alpha\\(@on_secondary, )\\d+\\.?\\d*(?=\\))'" +
            " \"$HOME/.config/matugen/templates/gtk4.css\" 2>/dev/null | head -1"]
        running: false
        stdout: SplitParser {
            splitMarker: "\n"
            onRead: function(l) {
                const f = parseFloat(l.trim())
                if (!isNaN(f)) ccWin._winBgAlpha = Math.round(f * 20) / 20
            }
        }
        onExited: running = false
    }

    // ── Write one key=value into hyprcandy-bar.conf [hyprland] section ───────
    // Caller sets _key and _val then sets running = true.
    // Uses the same queue pattern as _confWriteProc.
    Process {
        id: _hyprStateWriter
        property string _key: ""
        property string _val: ""
        property string _pendingKey: ""
        property string _pendingVal: ""
        command: ["bash", "-c",
            "f=\"$HOME/.config/hyprcandy/hyprcandy-bar.conf\"; " +
            "mkdir -p \"$(dirname \"$f\")\"; " +
            // Create file + section if missing
            "grep -q '^\\[hyprland\\]' \"$f\" 2>/dev/null || echo -e '\\n[hyprland]' >> \"$f\"; " +
            // Replace existing key or append under section
            "if grep -q '^" + _hyprStateWriter._key + "=' \"$f\" 2>/dev/null; then " +
            "  sed -i 's|^" + _hyprStateWriter._key + "=.*|" + _hyprStateWriter._key + "=" + _hyprStateWriter._val + "|' \"$f\"; " +
            "else " +
            "  sed -i '/^\\[hyprland\\]/a " + _hyprStateWriter._key + "=" + _hyprStateWriter._val + "' \"$f\"; " +
            "fi"]
        running: false
        onExited: {
            running = false
            if (_pendingKey !== "") {
                _key = _pendingKey; _val = _pendingVal
                _pendingKey = ""; _pendingVal = ""
                running = true
            }
        }
    }

    // Helper: write a hyprland value to both hyprcandy-bar.conf and hyprviz-state.lua.
    // The helper preserves the legacy CC state file while rendering Lua overrides.
    function _writeHyprState(key, val) {
        const safeVal = String(val).replace(/'/g, "'\\''")
        const cmd = "h=\"$HOME/.config/quickshell/bar/scripts/hyprland-lua-state.sh\"; " +
            "[ -x \"$h\" ] && \"$h\" set " + key + " '" + safeVal + "' >/dev/null"
        if (_confWriteProc.running) {
            _confWriteProc._pendingCmd = cmd
        } else {
            _confWriteProc._cmd = cmd
            _confWriteProc.running = true
        }
    }

    // Launcher slider values now live in Config.launcher* (persisted via
    // Settings) — the qs launcher reads them reactively, so no external
    // reader/writer for GJS launcherConfig.js is needed anymore.
    
    // Individual SDDM value readers — state-file override first, then the
    // active theme's theme.conf via greeter-set.sh get (no sudo needed for
    // reads; the setter script resolves whichever theme is current).
    Process {
        id: _sddmValReader
        command: ["bash", "-c", "true"]   // kept so existing _sddmValReader.running = true calls are harmless
        running: false
    }
    Process {
        id: _sddmReadHeader
        command: ["bash", "-c",
            "\"$HOME/.config/quickshell/bar/scripts/greeter-set.sh\" get HeaderText 2>/dev/null | head -1"]
        running: false
        stdout: SplitParser {
            splitMarker: "\n"
            onRead: function(l) { _sddmHeaderVal = l.trim() }
        }
    }
    Process {
        id: _sddmReadForm
        command: ["bash", "-c",
            "\"$HOME/.config/quickshell/bar/scripts/greeter-set.sh\" get FormPosition 2>/dev/null | head -1"]
        running: false
        stdout: SplitParser {
            splitMarker: "\n"
            onRead: function(l) { _sddmFormVal = l.trim() }
        }
    }
    Process {
        id: _sddmReadBlur
        command: ["bash", "-c",
            "\"$HOME/.config/quickshell/bar/scripts/greeter-set.sh\" get BlurRadius 2>/dev/null | head -1"]
        running: false
        stdout: SplitParser {
            splitMarker: "\n"
            onRead: function(l) { _sddmBlurVal = l.trim() }
        }
    }
    Process {
        id: _sddmReadWidth
        command: ["bash", "-c",
            "\"$HOME/.config/quickshell/bar/scripts/greeter-set.sh\" get ScreenWidth 2>/dev/null | head -1"]
        running: false
        stdout: SplitParser {
            splitMarker: "\n"
            onRead: function(l) { _sddmWidthVal = l.trim() }
        }
    }
    Process {
        id: _sddmReadHeight
        command: ["bash", "-c",
            "\"$HOME/.config/quickshell/bar/scripts/greeter-set.sh\" get ScreenHeight 2>/dev/null | head -1"]
        running: false
        stdout: SplitParser {
            splitMarker: "\n"
            onRead: function(l) { _sddmHeightVal = l.trim() }
        }
    }
    Process {
        id: _sddmReadFont
        command: ["bash", "-c",
            "\"$HOME/.config/quickshell/bar/scripts/greeter-set.sh\" get Font 2>/dev/null | head -1"]
        running: false
        stdout: SplitParser {
            splitMarker: "\n"
            onRead: function(l) { _sddmFontVal = l.trim() }
        }
    }

    // ── Weather location reader ───────────────────────────────────────────────
    Process {
        id: _weatherLocReader
        command: ["bash", "-c",
            'f="$HOME/.config/hyprcandy/weather-location.conf"; ' +
            '[ -f "$f" ] && source "$f" 2>/dev/null && echo "PINNED:${NAME:-Pinned}" || echo "UNPINNED"'
        ]
        running: false
        stdout: SplitParser {
            splitMarker: "\n"
            onRead: function(l) {
                const t = l.trim()
                if (t.startsWith("PINNED:")) {
                    ccWin._weatherPinned = true
                    ccWin._weatherPinnedName = t.slice(7)
                } else {
                    ccWin._weatherPinned = false
                    ccWin._weatherPinnedName = ""
                }
            }
        }
        onExited: running = false
    }
    // Geocoding search process — queries Open-Meteo geocoding API
    Process {
        id: _weatherGeoProc
        property string _query: ""
        command: ["bash", "-c",
            'Q=$(python3 -c "import urllib.parse,sys; print(urllib.parse.quote(sys.argv[1]))" "' +
            _weatherGeoProc._query.replace(/'/g, "") + '" 2>/dev/null || ' +
            'echo "' + _weatherGeoProc._query.replace(/[^a-zA-Z0-9 ]/g, "").replace(/ /g, "+") + '"); ' +
            'curl -sf --max-time 6 ' +
            '"https://geocoding-api.open-meteo.com/v1/search?name=${Q}&count=5&language=en&format=json" ' +
            '2>/dev/null || echo "{}"'
        ]
        running: false
        property string _buf: ""
        stdout: SplitParser {
            splitMarker: "\n"
            onRead: function(l) { _weatherGeoProc._buf += l }
        }
        onRunningChanged: if (running) _buf = ""
        onExited: {
            try {
                const d = JSON.parse(_weatherGeoProc._buf)
                ccWin._weatherGeoResults = d.results || []
            } catch(e) {
                ccWin._weatherGeoResults = []
            }
            ccWin._weatherGeoSearching = false
        }
    }
    // Save process — writes conf file and busts weather cache
    Process {
        id: _weatherLocSave
        running: false
        // What the user just chose, carried here so onExited can hand it to the
        // weather singleton once the write has actually landed. Both the pin and
        // the Clear button reuse this one process, so the mode is recorded too -
        // without it a Clear would re-apply the coordinates of the previous pin.
        property double _lat: 0.0
        property double _lon: 0.0
        property string _name: ""
        property bool   _clearing: false
        onExited: {
            running = false
            _weatherCacheBust.running = true
            _weatherLocReader.running = true
            // Same fetch pipeline the bar polls, driven directly: nothing else
            // tells WeatherPopupState the file changed, so the new location (or
            // the return to IP geolocation) would otherwise wait out a full
            // Config.weatherInterval tick before it showed in the bar or popup.
            if (_weatherLocSave._clearing) {
                _weatherLocSave._clearing = false
                WeatherPopupState.clearLocation()
            } else {
                WeatherPopupState.applyLocation(_weatherLocSave._lat, _weatherLocSave._lon,
                                                _weatherLocSave._name)
            }
        }
    }
    Process {
        id: _weatherCacheBust
        command: ["bash", "-c", "rm -f /tmp/astal-weather-cache.json"]
        running: false
        onExited: running = false
    }

    // Geocoding results and search state (bound by the CC widget below)
    property var    _weatherGeoResults:  []
    property bool   _weatherGeoSearching: false

    // ── Panel sizing — explicit width/height so the layer surface only
    //    surrounds the popup (no full-screen stretch = no full-width blur).
    //    The width is clamped between 620 and 940 px (and the card pins its own);
    //    height fills most of the available vertical space minus the bar gap, but
    //    never past the content height recorded just below.
    property real _screenH: screen ? screen.height : 900
    property real _panelW:  Math.min(1060, Math.max(700, (screen ? screen.width : 1920) * 0.62))
    property real _activeGap: _barAtBottom ? _barGapBot : _barGap
    // The height the 0.82 factor below produces on the 1366x768 panel this layout is
    // tuned against: 768 * 0.82 = 630, the size at which the nav column ends with
    // "System" immediately above the Support row. The sidebar's own content is about
    // 615 tall - 14px margins, a 125px user block, ten 38px rows with 5px between them
    // and the version row - and the Item { Layout.fillHeight: true } under the nav rows
    // absorbs whatever the panel has left over. Uncapped, that filler is where every
    // extra pixel of a 1440p or 4K screen went: a widening gap below "System" and an
    // equally tall, equally empty settings pane. Capped, a big screen gets the same
    // compact card this one has and the tall tabs keep scrolling as they already do.
    readonly property real _panelHMax: 630
    property real _panelH:  Math.min(_screenH - _activeGap - 24,
                                     Math.max(500, _screenH * 0.82),
                                     _panelHMax)

    // StartMenu-style backdrop: full width, single bar-edge anchor, tall enough
    // to reach the far screen edge so the z:-1 backdrop catches a click anywhere.
    // Single vertical anchor avoids the full-height surface stretching when the
    // bar position toggles.
    anchors {
        top:    !_barAtBottom
        bottom:  _barAtBottom
        left:    true
        right:   true
    }
    margins {
        top:    _barAtBottom ? 0 : _barGap
        bottom: _barAtBottom ? _barGapBot : 0
    }
    implicitHeight: (screen ? screen.height : 1080)

    exclusionMode: ExclusionMode.Ignore
    WlrLayershell.layer: FusedPopups.surfaceLayer
    WlrLayershell.namespace: "quickshell-controlcenter"
    WlrLayershell.keyboardFocus: WlrKeyboardFocus.OnDemand
    color: "transparent"
    visible: ControlCenterState.visible && !((Config.barMode === "fixed" && Config.fixedFusedPanels) && FusedPopups.fullscreen) && !ccWin._remapPulse

    // ── Fused-toggle z-order repair ─────────────────────────────────────────
    // Turning fused panels ON remaps the bar's backdrop surface to Overlay
    // *after* this popup (which mapped earlier), so same-layer map order drops
    // the fill over the CC content. Half a second after the toggle settles we
    // pulse this surface's visibility once (unmap + remap) so it lands back on
    // top of the Overlay stack, above the backdrop. The 50 ms gap guarantees a
    // real unmap/map rather than a same-frame no-op.
    readonly property bool _fusedActive: Config.barMode === "fixed" && Config.fixedFusedPanels
    property bool _remapPulse: false
    on_FusedActiveChanged: if (ccWin._fusedActive && ControlCenterState.visible) ccFusedRemapTimer.restart()
    Timer {
        id: ccFusedRemapTimer
        interval: 500
        repeat: false
        onTriggered: { ccWin._remapPulse = true; ccFusedRemapRestore.restart() }
    }
    Timer {
        id: ccFusedRemapRestore
        interval: 5
        repeat: false
        onTriggered: ccWin._remapPulse = false
    }

    // ── Dismiss on focus change ──────────────────────────────────────────────
    // When the user clicks into a real app window, close the control center.
    // This mirrors the startmenu's dismiss-on-focus pattern.
    Connections {
        target: (typeof HyprlandFocusedClient !== "undefined") ? HyprlandFocusedClient : null
        ignoreUnknownSignals: true
        function onAddressChanged() {
            if (ControlCenterState.visible && HyprlandFocusedClient.address !== "")
                ControlCenterState.close()
        }
    }

    // ── Settings persistence for tab and weather location ───────────────────
    Settings {
        id: ccTabSettings
        category: "cc-tabs-v1"
        property int activeTab: 1  // Default to Hyprland tab (index 1)
        property int activeBarSubTab: 0  // Remembered Bar sub-tab (default: General)
        property int activeKbSubTab:  0  // Remembered Keybinds sub-tab (0 = View, 1 = Edit)
        property int activeSysSubTab: 0  // Remembered System sub-tab (0 = Info, 1 = Hotspot, 2 = SSH, 3 = Input, 4 = Hypridle, 5 = GitHub, 6 = V.Machine, 7 = VPN)
        property int activeGreetSubTab: 0  // Remembered Greeter sub-tab (0 = Themes, 1 = Edit)
        property int activeMenusSubTab: 0  // Remembered Menus sub-tab (0 = Launcher, 1 = Productivity)
    }
    Settings {
        id: ccLocSettings
        category: "cc-weather-loc-v1"
        property string pinnedName: ""
        property double pinnedLat: 0.0
        property double pinnedLon: 0.0
    }
    Settings {
        id: ccBorderColorSettings
        category: "cc-border-colors-v1"
        property string activeBorderColor:        ""
        property string inactiveBorderColor:      ""
        property string activeBorderMode:         "matugen"  // "matugen" | "pywal"
        property string inactiveBorderMode:       "matugen"  // "matugen" | "pywal"
        property string activeBorderVar:          "$source_color"
        property string inactiveBorderVar:        "$background"
        property string activeBorderPywalVar:     "$color4"
        property string inactiveBorderPywalVar:   "$color0"
    }
    Settings {
        id: ccThemeSettings
        category: "cc-theme-v1"
        property string currentTheme: "scheme-content"
    }
    // ── Appearance persistence (window alpha) ─────────────────────────────────
    Settings {
        id: ccAppearanceSettings
        category: "cc-appearance-v1"
        property real winBgAlpha: 1.00
    }
    // ── HyprCandy+ license persistence ───────────────────────────────────────
    Settings {
        id: ccLicenseSettings
        category: "cc-license-v1"
        property string licenseKey:    ""
        property string licenseStatus: ""
        property string licensedEmail: ""
        property string lastVerified:  ""
    }
    // ── Color generation (matugen + pywal) toggle persistence ────────────────
    Settings {
        id: ccColorRegenSettings
        category: "cc-color-regen-v1"
        property bool colorRegenEnabled: true   // default: live colors on
    }

    property string _licKeyInput:    ccLicenseSettings.licenseKey
    property string _licStatus:      ccLicenseSettings.licenseStatus
    property string _licEmail:       ccLicenseSettings.licensedEmail
    property string _licLastChecked: ccLicenseSettings.lastVerified
    property bool   _licVerifying:   false
    property bool   _licDeactivating: false
    property string _licError:       ""

    // ── Static shipped licence ─────────────────────────────────────────────
    // HyprCandy ships via ISO with a pre-verified cc-license-v1 block (key,
    // status=active, email). No Gumroad scans and no deactivation: the display
    // properties above bind straight to the persisted Settings, so the UI
    // always reports the shipped state. These entry points only clear transient
    // flags — they must never assign the bound display properties (that would
    // break the Settings bindings) nor spawn verification processes.
    function _verifyLicense(key, incrementUses) {
        _licVerifying    = false
        _licDeactivating = false
        _licError        = ""
    }

    function _maybereVerify() {
        // Static licence: nothing to re-check, ever.
        return
    }

    function _deactivateLicense() {
        // Static licence: deactivation removed on purpose.
        return
    }
    // Click-outside dismiss (StartMenu-style backdrop).
    MouseArea {
        anchors.fill: parent
        z: -1
        onClicked: ControlCenterState.close()
    }

    // ── The panel itself ───────────────────────────────────────────────────
    Rectangle {
        id: panel
        anchors.horizontalCenter: parent.horizontalCenter
        y: ccWin._barAtBottom ? (parent.height - height) : 0
        height: ccWin._panelH
        width: 825//ccWin._panelW

        readonly property bool _fused: Config.barMode === "fixed" && Config.fixedFusedPanels
        topLeftRadius:     (_fused && !ccWin._barAtBottom) ? Config.shellInnerRadius : 20
        topRightRadius:    (_fused && !ccWin._barAtBottom) ? Config.shellInnerRadius : 20
        bottomLeftRadius:  (_fused && ccWin._barAtBottom)  ? Config.shellInnerRadius : 20
        bottomRightRadius: (_fused && ccWin._barAtBottom)  ? Config.shellInnerRadius : 20
        color:  _fused ? "transparent" : (Config.barRectBgStyle === "gradient" ? "transparent" : Theme.blurBackground)
        border.width: _fused ? 0 : Config.barBorderWidth
        border.color: Qt.rgba(Config.barBorderColor.r, Config.barBorderColor.g,
                      Config.barBorderColor.b, Config.barBorderAlpha)

        Rectangle {
            anchors { fill: parent; margins: parent.border.width }
            radius: 20
            visible: !panel._fused && Config.barRectBgStyle === "gradient"
            z: -1
            gradient: Gradient {
                orientation: Gradient.Vertical
                GradientStop { position: 0.0; color: Theme.cScrim }
                GradientStop { position: 0.5; color: Theme.cInversePrimary }
                GradientStop { position: 1.0; color: Theme.cScrim }
            }
        }

        function _syncFused() {
            const on = _fused && ControlCenterState.visible
            const sw = ccWin.screen ? ccWin.screen.width : 0
            // The loader creates this panel and its surface together, so on the
            // first frame the window may not be on a screen yet. A guessed x
            // would centre the shell extension on the wrong monitor — the
            // onScreenChanged publish below is the one that lands.
            if (on && sw <= 0) return
            const sx = Math.round((sw - width) / 2)
            FusedPopups.set("cc", "center", on, sx, width, height)
        }
        onWidthChanged: _syncFused()
        onHeightChanged: _syncFused()
        on_FusedChanged: _syncFused()
        Connections {
            target: ControlCenterState
            function onVisibleChanged() { panel._syncFused() }
        }
        Connections {
            target: ccWin
            function onScreenChanged() { panel._syncFused() }
        }
        Connections {
            target: FusedPopups
            function onClosedByFusion(id) { if (id === "cc") ControlCenterState.close() }
        }
        Component.onDestruction: FusedPopups.set("cc", "center", false, 0, 0, 0)
        clip: false

        // Fused: the card reads the backdrop's own progress. "cc" is in
        // snapRetractIds, so its shape drains over snapRetractMs, not retractMs
        // — tracking the shape is what stops the content outliving the fill it
        // sits on, which the mirrored easeMs fade used to do by ~130ms.
        readonly property real _fuseProg: panel._fused ? FusedPopups.shapeProgress("cc") : 1.0
        scale: panel._fused ? 1.0 : (ControlCenterState.visible ? 1.0 : 0.94)
        transformOrigin: _barAtBottom ? Item.Bottom : Item.Top
        Behavior on scale { enabled: !panel._fused; NumberAnimation { duration: 200; easing.type: Easing.OutCubic } }
        transform: Translate {
            y: panel._fused ? (1.0 - panel._fuseProg) * (ccWin._barAtBottom ? 12 : -12) : 0
        }

        opacity: panel._fused ? panel._fuseProg : (ControlCenterState.visible ? 1.0 : 0.0)
        Behavior on opacity { enabled: !panel._fused; NumberAnimation { duration: 200 } }

        Keys.onEscapePressed: ControlCenterState.close()
        focus: true

        Component.onCompleted: {
            _syncFused()
            // Initialize weather pinned location from settings
            if (ccLocSettings.pinnedName) {
                ccWin._weatherPinned = true
                ccWin._weatherPinnedName = ccLocSettings.pinnedName
                ccWin._weatherPinnedLat = ccLocSettings.pinnedLat
                ccWin._weatherPinnedLon = ccLocSettings.pinnedLon
            }
        }

        Connections {
            target: ControlCenterState
            function onVisibleChanged() {
                if (ControlCenterState.visible) panel.forceActiveFocus()
            }
        }

        // ── Clip wrapper — keeps children inside the panel's rounded corners ──
        Rectangle {
            anchors.fill: parent
            radius: parent.radius
            clip: true
            color: "transparent"

        // Sidebar and content pane are absolutely-positioned siblings with
        // no shared edge — eliminates all sub-pixel bleed at the boundary.
        Item {
            anchors.fill: parent

            // ═══════════════════════════════════════════════════════════════
            //  LEFT SIDEBAR — standalone rounded rect, left-anchored
            // ═══════════════════════════════════════════════════════════════
            Item {
                id: sidebar
                anchors { left: parent.left; top: parent.top; bottom: parent.bottom }
                width: 190 + 14  // card width + left padding
                z: 2            // float over the content pane

            Item {
                id: sidebarCard
                anchors {
                    left: parent.left;   leftMargin:   14
                    top: parent.top;     topMargin:    14
                    bottom: parent.bottom; bottomMargin: 14
                    right: parent.right
                }

                MouseArea {
                    anchors.fill: parent
                    onWheel: function(wheel) {
                        // When not activated, scrolling is locked to tab 6 (activation tab)
                        if (!LicenseState.activated) return

                        const tabs = [1, 0, 2, 3, 4, 5, 11, 7, 8, 9]
                        let currIdx = tabs.indexOf(ccTabSettings.activeTab)
                        if (currIdx === -1) currIdx = 0

                        if (wheel.angleDelta.y > 0) {
                            // Scroll up -> Previous tab
                            currIdx = (currIdx - 1 + tabs.length) % tabs.length
                        } else {
                            // Scroll down -> Next tab
                            currIdx = (currIdx + 1) % tabs.length
                        }

                        const nextTab = tabs[currIdx]
                        mainStack.currentIndex = nextTab
                        ccTabSettings.activeTab = nextTab
                    }
                }


                // Full sidebar background — panel.radius rounds all four
                // corners; the clip wrapper above trims the right two.
                Rectangle {
                    anchors.fill: parent
                    radius: 14
                    color: Qt.rgba(Theme.cOnSecondary.r, Theme.cOnSecondary.g,
                                   Theme.cOnSecondary.b, 0.35)
                                                       
		    border.width: 1
        	    border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.20)
                }

                ColumnLayout {
                    anchors { fill: parent; margins: 14 }
                    spacing: 5

                    // ── User info card ─────────────────────────────────────
                    // Transparent container (no panel bg / scrim border): the avatar
                    // floats free at the top, followed by the clickable username chip.
                    Rectangle {
                        Layout.fillWidth: true
                        height: 125
                        color: "transparent"

                        ColumnLayout {
                            anchors.centerIn: parent
                            spacing: 6

                            // User icon circle — click opens wallpaper picker overlay
                            Rectangle {
                                id: userIconCircle
                                Layout.alignment: Qt.AlignHCenter
                                width: 80; height: 80; radius: 99
                                color: Qt.rgba(Theme.cInversePrimary.r, Theme.cInversePrimary.g,
                                               Theme.cInversePrimary.b, 0.32)
                                border.width: 2
                        	border.color: Qt.rgba(Theme.cSurface.r, Theme.cSurface.g,
                                              Theme.cSurface.b, 0.65)
                                clip: true

                                Image {
                                    id: userImg
                                    anchors.fill: parent
                                    source: "file://" + Quickshell.env("HOME") + "/.config/hyprcandy/user-icon.png"
                                    fillMode: Image.PreserveAspectCrop
                                    smooth: true
                                    mipmap: true
                                    visible: status === Image.Ready
                                }
                                Text {
                                    anchors.centerIn: parent
                                    visible: userImg.status !== Image.Ready
                                    text: "󰀄"
                                    font.family: Config.fontFamily
                                    font.pixelSize: 28
                                    color: Theme.cPrimary
                                }

                                // Hover edit overlay
                                Rectangle {
                                    anchors.fill: parent; radius: parent.radius
                                    color: Qt.rgba(0, 0, 0, 0.38)
                                    visible: iconHoverArea.containsMouse
                                    Text {
                                        anchors.centerIn: parent
                                        text: "󰄀"
                                        font.family: Config.fontFamily
                                        font.pixelSize: 18
                                        color: "white"
                                    }
                                }
                                MouseArea {
                                    id: iconHoverArea
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: wpPickerOverlay.open()
                                }
                            }

                            // Username chip — OnSecondary @0.3 pill (→0.5 on hover),
                            // cWc5 user glyph + SurfaceTint text. Click opens the User tab.
                            Rectangle {
                                id: userNameChip
                                Layout.alignment: Qt.AlignHCenter
                                radius: 99
                                color: Qt.rgba(Theme.cOnSecondary.r, Theme.cOnSecondary.g,
                                               Theme.cOnSecondary.b,
                                               chipHover.containsMouse ? 0.5 : 0.3)
                                implicitWidth:  chipRow.implicitWidth + 26
                                implicitHeight: chipRow.implicitHeight + 12
                                Behavior on color { ColorAnimation { duration: 150 } }

                                RowLayout {
                                    id: chipRow
                                    anchors.centerIn: parent
                                    spacing: 7
                                    Text {
                                        text: "\uf2bd"          // nf-fa-user_circle
                                        font.family: Config.fontFamily
                                        font.pixelSize: 15
                                        color: Theme.cWc5
                                        Layout.alignment: Qt.AlignVCenter
                                    }
                                    Text {
                                        id: userNameText
                                        text: "—"
                                        color: Theme.cSurfaceTint
                                        font.family: Config.styleFont
                                        font.pixelSize: 12
                                        font.weight: Font.Bold
                                        font.italic: true
                                        Layout.alignment: Qt.AlignVCenter
                                    }
                                }

                                MouseArea {
                                    id: chipHover
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: { if (mainStack.currentIndex !== 10) userTab._returnTo = mainStack.currentIndex; mainStack.currentIndex = 10 }   // open User tab (don't clobber _returnTo on multi-click)
                                }
                            }
                        }
                    }

                    // ── Nav buttons ───────────────────────────────────────
                    Repeater {
                        model: [
                            { icon: "", label: "Desktop",    idx: 1 },
                            { icon: "󰇜", label: "Bar",        idx: 0 },
                            { icon: "󰔎", label: "Themes",     idx: 2 },
                            { icon: "󰍹", label: "Display",    idx: 3 },
                            { icon: "󰮫", label: "Menus",      idx: 4 },
                            { icon: "󰍂", label: "Greeter",    idx: 5 },
                            { icon: "󰌾", label: "Lockscreen", idx: 11 },
                            { icon: "󰌌", label: "Keybinds",   idx: 7 },
                            { icon: "󰗘", label: "Animations", idx: 8 },
                            { icon: "󰍛", label: "System",     idx: 9 }
                        ]

                        delegate: Rectangle {
                            required property var modelData
                            required property int index
                            // ComponentBehavior: Bound — capture outer id as required property
                            property int _stackIdx: mainStack.currentIndex
                            Layout.fillWidth: true
                            height: 38; radius: 11
                            // Dim the entire button when locked
                            opacity: LicenseState.activated ? 1.0 : 0.35
                            Behavior on opacity { NumberAnimation { duration: 300 } }
                            color: _stackIdx === modelData.idx
                                ? Qt.rgba(Theme.cSurfaceTint.r, Theme.cSurfaceTint.g,
                                          Theme.cSurfaceTint.b, 0.8)
                                : (navHover.containsMouse && LicenseState.activated
                                    ? Qt.rgba(Theme.cInversePrimary.r, Theme.cInversePrimary.g,
                                              Theme.cInversePrimary.b, 0.2)
                                    : "transparent")
                            border.width: _stackIdx === modelData.idx ? 1 : 0
                            border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g,
                                                  Theme.cPrimary.b, 0.38)

                            Row {
                                anchors { left: parent.left; verticalCenter: parent.verticalCenter
                                          leftMargin: 14 }
                                spacing: 10
                                Text {
                                    text: modelData.icon
                                    font.family: Config.fontFamily; font.pixelSize: 15
                                    color: _stackIdx === modelData.idx ? Theme.cOnSecondary : Theme.cSurfaceTint
                                    anchors.verticalCenter: parent.verticalCenter
                                }
                                Text {
                                    text: modelData.label
                                    font.family: Config.labelFont; font.pixelSize: 13
                                    font.weight: (modelData && _stackIdx === modelData.idx) ? 600 : 400
                                    color: _stackIdx === modelData.idx ? Theme.cOnSecondary : Theme.cPrimary
                                    anchors.verticalCenter: parent.verticalCenter
                                }
                            }
                            // Active indicator pill on right
                            Rectangle {
                                anchors { right: parent.right; rightMargin: 4
                                          verticalCenter: parent.verticalCenter }
                                width: 3; height: 20; radius: 2
                                color: Theme.cWc5
                                visible: parent._stackIdx === modelData.idx
                            }

                            MouseArea {
                                id: navHover
                                anchors.fill: parent
                                cursorShape: LicenseState.activated ? Qt.PointingHandCursor : Qt.ForbiddenCursor
                                hoverEnabled: true
                                enabled: LicenseState.activated
                                onClicked: {
                                    mainStack.currentIndex = modelData.idx
                                    ccTabSettings.activeTab = modelData.idx
                                }
                            }
                            Behavior on color { ColorAnimation { duration: 150 } }
                        }
                    }

                    Item { Layout.fillHeight: true }

                    // Version / close row
                    RowLayout {
                        Layout.fillWidth: true
                        Text {
                            text: "♥️ Support HyprCandy"
                            color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g,
                                           Theme.cPrimary.b,
                                           hcTextHov.containsMouse ? 0.85 : 0.65)
                            font.family: Config.labelFont; font.pixelSize: 10
                            Behavior on color { ColorAnimation { duration: 120 } }
                            MouseArea {
                                id: hcTextHov
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                propagateComposedEvents: true
                                onClicked: function(mouse) {
                                    mainStack.currentIndex = 6
                                    ccTabSettings.activeTab = 6
                                    mouse.accepted = true
                                }
                            }
                        }
                        Item { Layout.fillWidth: true }
                    }
                }
              } // sidebarCard
            } // sidebar

            // ═══════════════════════════════════════════════════════════════
            //  RIGHT CONTENT PANE — own rounded rect, no shared edge with sidebar
            // ═══════════════════════════════════════════════════════════════
            Rectangle {
                anchors {
                    left: sidebar.right; right: parent.right
                    top: parent.top;   bottom: parent.bottom
                }
                radius: 20
                color: "transparent"
                clip: true

                // Inner OnSecondary card (UpdatesPopup parity), 10% alpha. Sits
                // behind the content stack and starts just right of the sidebar
                // (this pane is anchored left: sidebar.right), inset from the
                // pane edges to echo the sidebar card's 14px margins.
                Rectangle {
                    anchors { fill: parent; margins: 14 }
                    radius: 14
                    color: Qt.rgba(Theme.cOnSecondary.r, Theme.cOnSecondary.g,
                                   Theme.cOnSecondary.b, 0.35)
                    border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g,
                                          Theme.cPrimary.b, 0.2)
                }

                StackLayout {
                    id: mainStack
                    // Inset the viewport to card+4 (the OnSecondary card is 14 from
                    // the pane → 18 here) on ALL sides. This gives every tab a clean
                    // 4px margin inside the card and — because the Flickable scroll
                    // panes clip to their bounds — stops tall tabs (e.g. Hyprland)
                    // from running past the card vertically.
                    anchors { fill: parent; margins: 18 }
                    currentIndex: ccTabSettings.activeTab

                    // ── TAB 0: Bar ──────────────────────────────────────────
                    Item {
                        // Clip to the card-inset viewport so the Bar body can't
                        // scroll past the inset card (mirrors the Flickable clip
                        // the other tabs already get from CCScrollPane).
                        clip: true
                        ColumnLayout {
                            anchors.fill: parent
                            anchors.margins: 14
                            spacing: 6

                            // Bar sub-tab header row. Reclaim the column's 14px
                            // inset via negative layout margins so all 8 sub-tab
                            // buttons fit within the card — they overflowed once
                            // the viewport gained its 18px inset.
                            Row {
                                Layout.fillWidth: true
                                Layout.leftMargin:  -13
                                Layout.rightMargin: -14
                                spacing: 4
                                Repeater {
                                    model: ["General","Borders","Icons","Workspaces","Cava","Background","Dock","Visibility"]
                                    delegate: Rectangle {
                                        required property string modelData
                                        required property int index
                                        property int _subIdx: barSubStack.currentIndex
                                        height: 30
                                        implicitWidth: _stLabel.implicitWidth + 18
                                        radius: 9
                                        color: _subIdx === index
                                            ? Qt.rgba(Theme.cSurfaceTint.r, Theme.cSurfaceTint.g,
                                                      Theme.cSurfaceTint.b, 0.8)
                                            : Qt.rgba(Theme.cOnSecondary.r, Theme.cOnSecondary.g, 
                                            	      Theme.cOnSecondary.b, 0.3)
                                        border.width: _subIdx === index ? 1 : 0
                                        border.color: Qt.rgba(Theme.cInversePrimary.r, Theme.cInversePrimary.g,
                                                      Theme.cInversePrimary.b, 0.42)
                                        Text {
                                            id: _stLabel; anchors.centerIn: parent
                                            text: modelData; color: (_subIdx === index ? Theme.cOnSecondary : Theme.cPrimary)
                                            font.family: Config.labelFont; font.pixelSize: 12
                                            font.weight: (index !== undefined && _subIdx === index) ? 600 : 400
                                        }
                                        MouseArea {
                                            anchors.fill: parent; cursorShape: Qt.PointingHandCursor
                                            onClicked: {
                                                barSubStack.currentIndex = index
                                                ccTabSettings.activeBarSubTab = index
                                            }
                                        }
                                        Behavior on color { ColorAnimation { duration: 120 } }
                                    }
                                }
                            }

                            // Separator
                            Rectangle {
                                Layout.fillWidth: true; height: 1
                                color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.22)
                            }

                            // Bar sub-tab content
                            StackLayout {
                                id: barSubStack
                                Layout.fillWidth: true
                                Layout.fillHeight: true
                                currentIndex: ccTabSettings.activeBarSubTab

                                // ── General ────────────────────────────────
                                CCScrollPane {
                                    ColumnLayout {
                                        width: parent.width; spacing: 5

                                        CCSection { text: "Weather Location" }

                                        // Current location status row
                                        RowLayout {
                                            Layout.fillWidth: true; spacing: 6
                                            Text {
                                                text: ccWin._weatherPinned
                                                    ? ("󰍎 " + ccWin._weatherPinnedName)
                                                    : "󰇢 Auto (IP geolocation)"
                                                color: ccWin._weatherPinned
                                                    ? Theme.cOnSurf
                                                    : Qt.rgba(Theme.cOnSurf.r, Theme.cOnSurf.g,
                                                              Theme.cOnSurf.b, 0.75)
                                                font.family: Config.labelFont; font.pixelSize: 12
                                                font.weight: ccWin._weatherPinned ? Font.Medium : Font.Normal
                                                Layout.fillWidth: true; elide: Text.ElideRight
                                            }
                                            Rectangle {
                                                visible: ccWin._weatherPinned
                                                height: 22; radius: 6
                                                implicitWidth: _clrLbl.implicitWidth + 14
                                                color: _clrHov.containsMouse
                                                    ? Qt.rgba(Theme.cErr.r, Theme.cErr.g, Theme.cErr.b, 0.22)
                                                    : Qt.rgba(Theme.cErr.r, Theme.cErr.g, Theme.cErr.b, 0.10)
                                                border.width: 1
                                                border.color: Qt.rgba(Theme.cErr.r, Theme.cErr.g,
                                                                       Theme.cErr.b, 0.45)
                                                Behavior on color { ColorAnimation { duration: 100 } }
                                                Text {
                                                    id: _clrLbl; anchors.centerIn: parent
                                                    text: "Clear"; color: Theme.cErr
                                                    font.family: Config.labelFont; font.pixelSize: 11
                                                }
                                                MouseArea {
                                                    id: _clrHov; anchors.fill: parent
                                                    hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                                                    onClicked: {
                                                        _weatherLocSave.command = ["bash", "-c",
                                                            'rm -f "$HOME/.config/hyprcandy/weather-location.conf"']
                                                        _weatherLocSave._clearing = true
                                                        _weatherLocSave.running = true
                                                        ccWin._weatherPinned = false
                                                        ccWin._weatherPinnedName = ""
                                                        ccWin._weatherPinnedLat = 0.0
                                                        ccWin._weatherPinnedLon = 0.0
                                                        // Clear settings
                                                        ccLocSettings.pinnedName = ""
                                                        ccLocSettings.pinnedLat = 0.0
                                                        ccLocSettings.pinnedLon = 0.0
                                                    }
                                                }
                                            }
                                        }

                                        // Search row
                                        RowLayout {
                                            Layout.fillWidth: true; spacing: 6
                                            Rectangle {
                                                Layout.fillWidth: true; height: 28; radius: 7
                                                color: Qt.rgba(Theme.cOnSecondary.r, Theme.cOnSecondary.g,
                                                                Theme.cOnSecondary.b, 0.85)
                                                border.width: 1
                                                border.color: _wLocInput.activeFocus
                                                    ? Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g,
                                                              Theme.cPrimary.b, 0.55)
                                                    : Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g,
                                                              Theme.cPrimary.b, 0.2)
                                                Behavior on border.color { ColorAnimation { duration: 120 } }
                                                TextInput {
                                                    selectionColor: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.10)
                                                    id: _wLocInput
                                                    anchors { fill: parent; margins: 6 }
                                                    color: Theme.cPrimary
                                                    font.family: Config.labelFont; font.pixelSize: 12
                                                    verticalAlignment: TextInput.AlignVCenter; clip: true
                                                    // placeholderText only available in Qt 5.12+; using overlay text instead
                                                    Keys.onReturnPressed: {
                                                        const q = text.trim()
                                                        if (q.length < 2) return
                                                        ccWin._weatherGeoResults  = []
                                                        ccWin._weatherGeoSearching = true
                                                        _weatherGeoProc._query = q
                                                        _weatherGeoProc.running = true
                                                    }
                                                }
                                                // Placeholder label
                                                Text {
                                                    anchors { fill: parent; leftMargin: 7 }
                                                    verticalAlignment: Text.AlignVCenter
                                                    visible: _wLocInput.text === "" && !_wLocInput.activeFocus
                                                    text: "Search city or district…"
                                                    color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g,
                                                                   Theme.cPrimary.b, 0.8)
                                                    font.family: Config.labelFont; font.pixelSize: 12
                                                }
                                            }
                                            // Search button
                                            Rectangle {
                                                width: 28; height: 28; radius: 7
                                                color: _wSrchHov.containsMouse
                                                    ? Qt.rgba(Theme.cInversePrimary.r, Theme.cInversePrimary.g,
                                                              Theme.cInversePrimary.b, 0.38)
                                                    : Qt.rgba(Theme.cInversePrimary.r, Theme.cInversePrimary.g,
                                                              Theme.cInversePrimary.b, 0.16)
                                                Behavior on color { ColorAnimation { duration: 100 } }
                                                Text {
                                                    anchors.centerIn: parent
                                                    text: ccWin._weatherGeoSearching ? "󰑪" : "󰍉"
                                                    font.family: Config.fontFamily; font.pixelSize: 14
                                                    color: Theme.cPrimary
                                                    RotationAnimator on rotation {
                                                        from: 0; to: 360; duration: 900
                                                        loops: Animation.Infinite
                                                        running: ccWin._weatherGeoSearching
                                                    }
                                                }
                                                MouseArea {
                                                    id: _wSrchHov; anchors.fill: parent
                                                    hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                                                    onClicked: {
                                                        const q = _wLocInput.text.trim()
                                                        if (q.length < 2) return
                                                        ccWin._weatherGeoResults  = []
                                                        ccWin._weatherGeoSearching = true
                                                        _weatherGeoProc._query = q
                                                        _weatherGeoProc.running = true
                                                    }
                                                }
                                            }
                                        }

                                        // Search results list
                                        Repeater {
                                            model: ccWin._weatherGeoResults
                                            delegate: Rectangle {
                                                required property var modelData
                                                required property int index
                                                Layout.fillWidth: true; height: 38; radius: 8
                                                color: _resHov.containsMouse
                                                    ? Qt.rgba(Theme.cOnSecondary.r, Theme.cOnSecondary.g,
                                                              Theme.cOnSecondary.b, 0.15)
                                                    : Qt.rgba(Theme.cOnSecondary.r, Theme.cOnSecondary.g,
                                                              Theme.cOnSecondary.b, 0.35)
                                                Behavior on color { ColorAnimation { duration: 100 } }
                                                ColumnLayout {
                                                    anchors { fill: parent; leftMargin: 10; rightMargin: 8
                                                              topMargin: 4; bottomMargin: 4 }
                                                    spacing: 1
                                                    Text {
                                                        Layout.fillWidth: true
                                                        text: modelData.name || ""
                                                        color: Theme.cPrimary
                                                        font.family: Config.labelFont; font.pixelSize: 12
                                                        font.weight: Font.Medium; elide: Text.ElideRight
                                                    }
                                                    Text {
                                                        Layout.fillWidth: true
                                                        text: [modelData.admin1, modelData.admin2,
                                                               modelData.country].filter(Boolean).join(", ")
                                                        color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g,
                                                                       Theme.cPrimary.b, 0.55)
                                                        font.family: Config.labelFont; font.pixelSize: 10
                                                        elide: Text.ElideRight
                                                    }
                                                }
                                                MouseArea {
                                                    id: _resHov; anchors.fill: parent
                                                    hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                                                    onClicked: {
                                                        const r    = modelData
                                                        const lat  = (r.latitude  || 0).toFixed(4)
                                                        const lon  = (r.longitude || 0).toFixed(4)
                                                        const name = (r.name || "Location").replace(/'/g, "")
                                                            + (r.admin1 ? ", " + r.admin1.replace(/'/g, "") : "")
                                                        const content =
                                                            "LAT=" + lat + "\n" +
                                                            "LON=" + lon + "\n" +
                                                            "NAME='" + name + "'\n"
                                                        _weatherLocSave.command = ["bash", "-c",
                                                            'mkdir -p "$HOME/.config/hyprcandy" && ' +
                                                            "printf '%s' '" + content + "' > " +
                                                            '"$HOME/.config/hyprcandy/weather-location.conf"']
                                                        // Handed to WeatherPopupState when the write exits (see _weatherLocSave)
                                                        _weatherLocSave._clearing = false
                                                        _weatherLocSave._lat  = parseFloat(lat)
                                                        _weatherLocSave._lon  = parseFloat(lon)
                                                        _weatherLocSave._name = name
                                                        _weatherLocSave.running = true
                                                        // Save to settings for persistence across CC launches
                                                        ccLocSettings.pinnedName = name
                                                        ccLocSettings.pinnedLat = parseFloat(lat)
                                                        ccLocSettings.pinnedLon = parseFloat(lon)
                                                        ccWin._weatherGeoResults = []
                                                        _wLocInput.text = ""
                                                    }
                                                }
                                            }
                                        }

                                        // Hint when no results yet
                                        Text {
                                            visible: ccWin._weatherGeoResults.length === 0
                                                  && !ccWin._weatherGeoSearching
                                            text: "Type a city, town or district and press Enter/Return"
                                	        color: Theme.cOnSurf
            				                opacity: 0.65
                                            font.family: Config.labelFont; font.pixelSize: 10
                                            wrapMode: Text.Wrap; Layout.fillWidth: true
                                        }
                                        Text {
                                            visible: ccWin._weatherGeoResults.length === 0
                                                  && ccWin._weatherGeoSearching
                                            text: "Searching…"
                                            color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g,
                                                           Theme.cPrimary.b, 0.45)
                                            font.family: Config.labelFont; font.pixelSize: 11
                                            Layout.fillWidth: true
                                        }

                                        CCSection { text: "Mode & Position" }
                                        CCSegmented {
                                            label: "Bar Mode"
                                            // Frontend labels only — keys remain the real Config.barMode values.
                                            // "fixed" is a fixed shell -> shown as "shell"; "shell" combines a
                                            // fixed shell + tri arms -> shown as "combo". Ordered alphabetically.
                                            options: [
                                                { key: "bar",    label: "bar"    },
                                                { key: "shell",  label: "combo"  },
                                                { key: "island", label: "island" },
                                                { key: "fixed",  label: "shell"  },
                                                { key: "tri",    label: "tri"    }
                                            ]
                                            current: Config.barMode
                                            onPicked: function(v) { Config.barMode = v }
                                        }
                                        CCSegmented {
                                            label: "Position"
                                            options: ["top","bottom"] //,"left","right" (commented currently broken left&right position)
                                            current: Config.barPosition
                                            onPicked: function(v) { Config.barPosition = v }
                                        }
                                        CCToggle {
                                            visible: Config.barMode === "fixed"
                                            label: "Fused Panels"
                                            value: Config.fixedFusedPanels
                                            onToggled: function(v) { Config.fixedFusedPanels = v }
                                        }

                                        CCSection { text: "Corner Radius" }
                                        // bar / island — single rect corners
                                        CCSlider { visible: Config.barMode !== "tri" && Config.barMode !== "shell" && Config.barMode !== "fixed" && Config.barMode !== "island"; label:"Top-Left";     from:0;to:90; value:Config.barTopLeftRadius;     onMoved:function(v){Config.barTopLeftRadius=v} }
                                        CCSlider { visible: Config.barMode !== "tri" && Config.barMode !== "shell" && Config.barMode !== "fixed" && Config.barMode !== "island"; label:"Top-Right";    from:0;to:90; value:Config.barTopRightRadius;    onMoved:function(v){Config.barTopRightRadius=v} }
                                        CCSlider { visible: Config.barMode !== "tri" && Config.barMode !== "shell" && Config.barMode !== "fixed" && Config.barMode !== "island"; label:"Bottom-Left";  from:0;to:90; value:Config.barBottomLeftRadius;  onMoved:function(v){Config.barBottomLeftRadius=v} }
                                        CCSlider { visible: Config.barMode !== "tri" && Config.barMode !== "shell" && Config.barMode !== "fixed" && Config.barMode !== "island"; label:"Bottom-Right"; from:0;to:90; value:Config.barBottomRightRadius; onMoved:function(v){Config.barBottomRightRadius=v} }
                                        // tri — per-segment corners (left uses bar*Radius)
                                        CCSlider { visible: Config.barMode === "tri" || Config.barMode === "shell"; label:"L.Top-Left";     from:0;to:90; value:Config.barTopLeftRadius;          onMoved:function(v){Config.barTopLeftRadius=v} }
                                        CCSlider { visible: Config.barMode === "tri" || Config.barMode === "shell"; label:"L.Top-Right";    from:0;to:90; value:Config.triLeftTopRightRadius;    onMoved:function(v){Config.triLeftTopRightRadius=v} }
                                        CCSlider { visible: Config.barMode === "tri" || Config.barMode === "shell"; label:"L.Bottom-Left";  from:0;to:90; value:Config.barBottomLeftRadius;       onMoved:function(v){Config.barBottomLeftRadius=v} }
                                        CCSlider { visible: Config.barMode === "tri" || Config.barMode === "shell"; label:"L.Bottom-Right"; from:0;to:90; value:Config.triLeftBottomRightRadius; onMoved:function(v){Config.triLeftBottomRightRadius=v} }
                                        CCSlider { visible: Config.barMode === "tri"; label:"C.Top-Left";     from:0;to:90; value:Config.triCenterTopLeftRadius;     onMoved:function(v){Config.triCenterTopLeftRadius=v} }
                                        CCSlider { visible: Config.barMode === "tri"; label:"C.Top-Right";    from:0;to:90; value:Config.triCenterTopRightRadius;    onMoved:function(v){Config.triCenterTopRightRadius=v} }
                                        CCSlider { visible: Config.barMode === "tri"; label:"C.Bottom-Left";  from:0;to:90; value:Config.triCenterBottomLeftRadius;  onMoved:function(v){Config.triCenterBottomLeftRadius=v} }
                                        CCSlider { visible: Config.barMode === "tri"; label:"C.Bottom-Right"; from:0;to:90; value:Config.triCenterBottomRightRadius; onMoved:function(v){Config.triCenterBottomRightRadius=v} }
                                        CCSlider { visible: Config.barMode === "tri" || Config.barMode === "shell"; label:"R.Top-Left";     from:0;to:90; value:Config.triRightTopLeftRadius;     onMoved:function(v){Config.triRightTopLeftRadius=v} }
                                        CCSlider { visible: Config.barMode === "tri" || Config.barMode === "shell"; label:"R.Top-Right";    from:0;to:90; value:Config.barTopRightRadius;       onMoved:function(v){Config.barTopRightRadius=v} }
                                        CCSlider { visible: Config.barMode === "tri" || Config.barMode === "shell"; label:"R.Bottom-Left";  from:0;to:90; value:Config.triRightBottomLeftRadius;  onMoved:function(v){Config.triRightBottomLeftRadius=v} }
                                        CCSlider { visible: Config.barMode === "tri" || Config.barMode === "shell"; label:"R.Bottom-Right"; from:0;to:90; value:Config.barBottomRightRadius;    onMoved:function(v){Config.barBottomRightRadius=v} }
                                        CCSlider { label:"Island"; from:0;to:90; value:Config.islandRadius; onMoved:function(v){Config.islandRadius=v} }
                                        // Shell-specific geometry
                                         CCSlider { visible: Config.barMode === "shell" || Config.barMode === "fixed"; label:"Inner Radii"; from:0;to:20;               value:Config.shellInnerRadius;           onMoved:function(v){Config.shellInnerRadius=v} }
                                         //CCSlider { visible: Config.barMode === "shell"; label:"C.Junction";  from:0;to:90;               value:Config.shellCenterJunctionRadius;  onMoved:function(v){Config.shellCenterJunctionRadius=v} }

                                         CCSection { text: "Dimensions" }
                                         CCSlider { visible: Config.barMode === "shell" || Config.barMode === "fixed"; label:"Shell Pad";   from:1;to:20; stepSize:1;  value:Config.shellArmThickness;         onMoved:function(v){Config.shellArmThickness=v} }
                                         CCSlider { label:"Bar Pad";    from:0;to:24;  stepSize:1;  value:Config.barPad;    onMoved:function(v){Config.barPad=v} }
                                         CCSlider { label:"Module Height";  from:12;to:30;  stepSize:2;  value:Config.moduleHeight;  onMoved:function(v){Config.moduleHeight=v} }

                                         CCSection { text: "Margins" }
                                         CCSlider { visible: Config.barMode !== "fixed"; label:"Top Margin";    from:0;to:30; value:Config.outerMarginTop;    onMoved:function(v){Config.outerMarginTop=v} }
                                         CCSlider { visible: Config.barMode !== "fixed"; label:"Bottom Margin"; from:0;to:30; value:Config.outerMarginBottom; onMoved:function(v){Config.outerMarginBottom=v} }
                                         CCSlider { visible: Config.barMode === "fixed" && Config.barPosition === "top";    label:"Bottom Margin"; from:0;to:30; value:Config.fixedMarginBottom; onMoved:function(v){Config.fixedMarginBottom=v} }
                                         CCSlider { visible: Config.barMode === "fixed" && Config.barPosition === "bottom"; label:"Top Margin";    from:0;to:30; value:Config.fixedMarginTop;    onMoved:function(v){Config.fixedMarginTop=v} }
                                         // "tri" and "shell" islands have their own side-margin, split from bar/island's outerMarginSide
                                         CCSlider { visible: Config.barMode !== "tri" && Config.barMode !== "shell" && Config.barMode !== "fixed"; label:"Side Margin";       from:0;to:200; value:Config.outerMarginSide;      onMoved:function(v){Config.outerMarginSide=v} }
                                         CCSlider { visible: Config.barMode === "tri";                              label:"Side Margin (Tri)";   from:0;to:200; value:Config.triModuleSideMargin;  onMoved:function(v){Config.triModuleSideMargin=v} }
                                         CCSlider { visible: Config.barMode === "shell";                            label:"Side Margin (Shell)"; from:0;to:200; value:Config.shellModuleSideMargin;onMoved:function(v){Config.shellModuleSideMargin=v} }
                                         // Edge Pad L/R folded into the "Bar Pad" slider (uniform padding) for bar/tri/shell.

                                        CCSection { text: "Spacing & Padding" }
                                        CCSlider { label:"Island Spacing";  from:0;to:24; value:Config.islandSpacing;  onMoved:function(v){Config.islandSpacing=v} }
                                        CCSlider { label:"Grouped Spacing"; from:0;to:12; value:Config.groupedSpacing; onMoved:function(v){Config.groupedSpacing=v} }
                                        CCSlider { label:"Module Pad H";    from:3;to:20; value:Config.modPadH;        onMoved:function(v){Config.modPadH=v} }

                                        CCSection { text: "Module Tooltips" }
                                        Text {
                                            Layout.fillWidth: true
                                            text: "Toggle each pill to show/hide that module's hover tooltip"
                                            color: Theme.cOnSurf
                                            opacity: 0.65
                                            font.family: Config.labelFont; font.pixelSize: 11
                                            wrapMode: Text.Wrap
                                        }
                                        CCToggle { label:"Power Profiles";   value:Config.tipPowerProfiles;    onToggled:function(v){Config.tipPowerProfiles=v} }
                                        CCToggle { label:"Overview";         value:Config.tipOverview;         onToggled:function(v){Config.tipOverview=v} }
                                        CCToggle { label:"Productivity";     value:Config.tipWeb;              onToggled:function(v){Config.tipWeb=v} }
                                        CCToggle { label:"System Menu";     value:Config.tipPower;            onToggled:function(v){Config.tipPower=v} }
                                        CCToggle { label:"System Tray";      value:Config.tipSystemTray;       onToggled:function(v){Config.tipSystemTray=v} }
                                        CCToggle { label:"Notifications";    value:Config.tipNotifications;    onToggled:function(v){Config.tipNotifications=v} }
                                        CCToggle { label:"Media Player";     value:Config.tipMedia;            onToggled:function(v){Config.tipMedia=v} }
                                        CCToggle { label:"Weather";          value:Config.tipWeather;          onToggled:function(v){Config.tipWeather=v} }
                                        CCToggle { label:"Sys-Monitor/Bat";  value:Config.tipBattery;          onToggled:function(v){Config.tipBattery=v} }
                                        CCToggle { label:"Clock";            value:Config.tipClock;            onToggled:function(v){Config.tipClock=v} }
                                        CCToggle { label:"Date";             value:Config.tipDate;             onToggled:function(v){Config.tipDate=v} }
                                        CCToggle { label:"Wallpaper";        value:Config.tipWallpaper;        onToggled:function(v){Config.tipWallpaper=v} }
                                        CCToggle { label:"Updates";          value:Config.tipUpdates;          onToggled:function(v){Config.tipUpdates=v} }
                                        CCToggle { label:"Control Center";   value:Config.tipControlCenter;    onToggled:function(v){Config.tipControlCenter=v} }
                                        CCToggle { label:"Idle Inhibitor";   value:Config.tipIdleInhibitor;    onToggled:function(v){Config.tipIdleInhibitor=v} }

                                        Item { height: 10 }
                                    }
                                }

                                // ── Borders ───────────────────────────────────
                                CCScrollPane {
                                    ColumnLayout {
                                        width: parent.width; spacing: 5

                                         CCSection { text: "Border" }
                                         CCSlider {
                                             label: "Border W"
                                             from: 0; to: 8
                                             value: Config.barBorderWidth
                                             onMoved: function(v) {
                                                 Config.barBorderWidth = v
                                                 Config.launcherBorderWidth = Math.round(v)
                                            }
                                         }
                                         CCSlider { label:"Border 󰀫";  from:0;to:1;stepSize:0.01;decimals:2; value:Config.barBorderAlpha;    onMoved:function(v){Config.barBorderAlpha=v} }
                                         CCSlider {
                                             label: "Island B-W"
                                             from: 0; to: 8
                                             value: Config.islandBorder
                                             onMoved: function(v) {
                                                 Config.islandBorder = v
                                             }
                                         }
                                         CCSlider {
                                             label: "Island B-󰀫"
                                             from: 0; to: 1; stepSize: 0.01; decimals: 2
                                             value: Config.islandBorderAlpha
                                             onMoved: function(v) {
                                                 Config.islandBorderAlpha = v
                                             }
                                         }

                                        CCSection { text: "Bar Border Color" }
                                        // ── matugen / wallust 2-option pill ─────────────────────────
                                        RowLayout {
                                            Layout.fillWidth: true; spacing: 8
                                            Rectangle {
                                                Layout.preferredWidth: 174; height: 28; radius: 9
                                                color: Qt.rgba(Theme.cInversePrimary.r, Theme.cInversePrimary.g, Theme.cInversePrimary.b, 0.55)
                                    		border.width: 1
                                    		border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.18)
                                                Row {
                                                    anchors.fill: parent; anchors.margins: 2; spacing: 2
                                                    Repeater {
                                                        model: ["matugen", "wallust"]
                                                        delegate: Rectangle {
                                                            required property string modelData
                                                            property bool _sel: Config.barBorderMode === modelData
                                                            width: (parent.width - 4) / 2; height: parent.height; radius: 7
                                                            color: _sel ? Qt.rgba(Theme.cSurfaceTint.r, Theme.cSurfaceTint.g, 
                                                                                  Theme.cSurfaceTint.b, 0.8) : "transparent"
                                                	    border.width: _sel ? 1 : 0
                                                	    border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.45)
                                                            Text {
                                                                anchors.centerIn: parent
                                                                text: modelData.charAt(0).toUpperCase() + modelData.slice(1)
                                                                color: _sel ? Theme.cOnSecondary : Theme.cPrimary
                                                                font.family: Config.labelFont; font.pixelSize: 12
                                                                font.weight: _sel ? 600 : 400
                                                            }
                                                            MouseArea {
                                                                anchors.fill: parent; cursorShape: Qt.PointingHandCursor
                                                                onClicked: {
                                                                    Config.barBorderMode = modelData
                                                                }
                                                            }
                                                            Behavior on color { ColorAnimation { duration: 120 } }
                                                        }
                                                    }
                                                }
                                            }
                                        }
                                        // ── Matugen swatches (bar border) ───────────────────────────
                                        Item {
                                            Layout.fillWidth: true
                                            implicitHeight: Config.barBorderMode === "matugen"
                                                ? (_barBorderMatLoader.item ? _barBorderMatLoader.item.height : 0)
                                                : (_barBorderWalLoader.item ? _barBorderWalLoader.item.height : 0)
                                            Loader {
                                                id: _barBorderMatLoader
                                                anchors { left: parent.left; right: parent.right; top: parent.top }
                                                active: Config.barBorderMode === "matugen"
                                                sourceComponent: Flow {
                                                    width: parent ? parent.width : 0; spacing: 5
                                                    Repeater {
                                                        model: ccWin._matugenBorderVars
                                                        delegate: Item {
                                                            required property var modelData
                                                            width: 28; height: 28
                                                            Rectangle {
                                                                anchors.fill: parent; radius: 6
                                                                color: ccWin._cavaThemeColorLocal(modelData.var)
                                                                border.width: Config.barBorderVar === modelData.var ? 2 : 1
                                                                border.color: Config.barBorderVar === modelData.var
                                                                    ? Theme.cPrimary
                                                                    : Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.25)
                                                                MouseArea {
                                                                    id: _bbMatHov
                                                                    onEntered: BarTipState.show(modelData.var, parent, 0, 10)
                                                                    onExited: BarTipState.hide(parent)
                                                                    anchors.fill: parent; cursorShape: Qt.PointingHandCursor
                                                                    hoverEnabled: true
                                                                    onClicked: {
                                                                        Config.barBorderVar = modelData.var
                                                                    }
                                                                }
                                                                Behavior on border.width { NumberAnimation { duration: 100 } }
                                                            }
                                                        }
                                                    }
                                                }
                                            }
                                            // ── Wallust swatches (bar border) ─────────────────────
                                            Loader {
                                                id: _barBorderWalLoader
                                                anchors { left: parent.left; right: parent.right; top: parent.top }
                                                active: Config.barBorderMode === "wallust"
                                                sourceComponent: Flow {
                                                    width: parent ? parent.width : 0; spacing: 5
                                                    Repeater {
                                                        model: ccWin._wallustBorderVars
                                                        delegate: Item {
                                                            required property var modelData
                                                            width: 28; height: 28
                                                            Rectangle {
                                                                anchors.fill: parent; radius: 6
                                                                color: ccWin._resolveWallustColor(modelData.var)
                                                                border.width: Config.barBorderWallustVar === modelData.var ? 2 : 1
                                                                border.color: Config.barBorderWallustVar === modelData.var
                                                                    ? Theme.cPrimary
                                                                    : Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.25)
                                                                MouseArea {
                                                                    id: _bbWalHov
                                                                    onEntered: BarTipState.show(modelData.var, parent, 0, 10)
                                                                    onExited: BarTipState.hide(parent)
                                                                    anchors.fill: parent; cursorShape: Qt.PointingHandCursor
                                                                    hoverEnabled: true
                                                                    onClicked: {
                                                                        Config.barBorderWallustVar = modelData.var
                                                                    }
                                                                }
                                                                Behavior on border.width { NumberAnimation { duration: 100 } }
                                                            }
                                                        }
                                                    }
                                                }
                                            }
                                        }
                                        CCSection { text: "Island Border Color" }
                                        // ── matugen / wallust 2-option pill ─────────────────────────
                                        RowLayout {
                                            Layout.fillWidth: true; spacing: 8
                                            Rectangle {
                                                Layout.preferredWidth: 174; height: 28; radius: 9
                                                color: Qt.rgba(Theme.cInversePrimary.r, Theme.cInversePrimary.g, Theme.cInversePrimary.b, 0.55)
                                    		border.width: 1
                                    		border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.18)
                                                Row {
                                                    anchors.fill: parent; anchors.margins: 2; spacing: 2
                                                    Repeater {
                                                        model: ["matugen", "wallust"]
                                                        delegate: Rectangle {
                                                            required property string modelData
                                                            property bool _sel: Config.islandBorderMode === modelData
                                                            width: (parent.width - 4) / 2; height: parent.height; radius: 7
                                                            color: _sel ? Qt.rgba(Theme.cSurfaceTint.r, Theme.cSurfaceTint.g, 
                                                                                  Theme.cSurfaceTint.b, 0.8) : "transparent"
                                                	    border.width: _sel ? 1 : 0
                                                	    border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.45)
                                                            Text {
                                                                anchors.centerIn: parent
                                                                text: modelData.charAt(0).toUpperCase() + modelData.slice(1)
                                                                color: _sel ? Theme.cOnSecondary : Theme.cPrimary
                                                                font.family: Config.labelFont; font.pixelSize: 12
                                                                font.weight: _sel ? 600 : 400
                                                            }
                                                            MouseArea {
                                                                anchors.fill: parent; cursorShape: Qt.PointingHandCursor
                                                                onClicked: {
                                                                    Config.islandBorderMode = modelData
                                                                }
                                                            }
                                                            Behavior on color { ColorAnimation { duration: 120 } }
                                                        }
                                                    }
                                                }
                                            }
                                        }
                                        // ── Matugen swatches (island border) ────────────────────────
                                        Item {
                                            Layout.fillWidth: true
                                            implicitHeight: Config.islandBorderMode === "matugen"
                                                ? (_islBorderMatLoader.item ? _islBorderMatLoader.item.height : 0)
                                                : (_islBorderWalLoader.item ? _islBorderWalLoader.item.height : 0)
                                            Loader {
                                                id: _islBorderMatLoader
                                                anchors { left: parent.left; right: parent.right; top: parent.top }
                                                active: Config.islandBorderMode === "matugen"
                                                sourceComponent: Flow {
                                                    width: parent ? parent.width : 0; spacing: 5
                                                    Repeater {
                                                        model: ccWin._matugenBorderVars
                                                        delegate: Item {
                                                            required property var modelData
                                                            width: 28; height: 28
                                                            Rectangle {
                                                                anchors.fill: parent; radius: 6
                                                                color: ccWin._cavaThemeColorLocal(modelData.var)
                                                                border.width: Config.islandBorderVar === modelData.var ? 2 : 1
                                                                border.color: Config.islandBorderVar === modelData.var
                                                                    ? Theme.cPrimary
                                                                    : Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.25)
                                                                MouseArea {
                                                                    id: _ibMatHov
                                                                    onEntered: BarTipState.show(modelData.var, parent, 0, 10)
                                                                    onExited: BarTipState.hide(parent)
                                                                    anchors.fill: parent; cursorShape: Qt.PointingHandCursor
                                                                    hoverEnabled: true
                                                                    onClicked: {
                                                                        Config.islandBorderVar = modelData.var
                                                                    }
                                                                }
                                                                Behavior on border.width { NumberAnimation { duration: 100 } }
                                                            }
                                                        }
                                                    }
                                                }
                                            }
                                            // ── Wallust swatches (island border) ──────────────────
                                            Loader {
                                                id: _islBorderWalLoader
                                                anchors { left: parent.left; right: parent.right; top: parent.top }
                                                active: Config.islandBorderMode === "wallust"
                                                sourceComponent: Flow {
                                                    width: parent ? parent.width : 0; spacing: 5
                                                    Repeater {
                                                        model: ccWin._wallustBorderVars
                                                        delegate: Item {
                                                            required property var modelData
                                                            width: 28; height: 28
                                                            Rectangle {
                                                                anchors.fill: parent; radius: 6
                                                                color: ccWin._resolveWallustColor(modelData.var)
                                                                border.width: Config.islandBorderWallustVar === modelData.var ? 2 : 1
                                                                border.color: Config.islandBorderWallustVar === modelData.var
                                                                    ? Theme.cPrimary
                                                                    : Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.25)
                                                                MouseArea {
                                                                    id: _ibWalHov
                                                                    onEntered: BarTipState.show(modelData.var, parent, 0, 10)
                                                                    onExited: BarTipState.hide(parent)
                                                                    anchors.fill: parent; cursorShape: Qt.PointingHandCursor
                                                                    hoverEnabled: true
                                                                    onClicked: {
                                                                        Config.islandBorderWallustVar = modelData.var
                                                                    }
                                                                }
                                                                Behavior on border.width { NumberAnimation { duration: 100 } }
                                                            }
                                                        }
                                                    }
                                                }
                                            }
                                        }
                                        CCSection { text: "Per-Island Borders" }
                                        Text {
                                            Layout.fillWidth: true
                                            text: "Toggle each pill to show/hide that island’s border • all share the Island B-W / B-α settings above"
                                            color: Theme.cOnSurf
                                            opacity: 0.65
                                            font.family: Config.labelFont; font.pixelSize: 11
                                            wrapMode: Text.Wrap
                                        }
                                        CCToggle { label:"Workspaces"; value:Config.borderWs; onToggled:function(v){Config.borderWs=v} }
                                        CCToggle { label:"Clock & Date"; value:Config.borderClockDate; onToggled:function(v){Config.borderClockDate=v} }
                                        CCToggle { label:"Weather & Bat"; value:Config.borderWeatherBat; onToggled:function(v){Config.borderWeatherBat=v} }
                                        CCToggle { label:"Left Group"; value:Config.borderLeftGroup; onToggled:function(v){Config.borderLeftGroup=v} }
                                        CCToggle { label:"Right Group"; value:Config.borderRightGroup; onToggled:function(v){Config.borderRightGroup=v} }
                                        CCToggle { label:"Start Menu"; value:Config.borderStartMenu; onToggled:function(v){Config.borderStartMenu=v} }
                                        CCToggle { label:"Media"; value:Config.borderMedia; onToggled:function(v){Config.borderMedia=v} }
                                        CCToggle { label:"Cava"; value:Config.borderCava; onToggled:function(v){Config.borderCava=v} }
                                        CCToggle { label:"Distro"; value:Config.borderDistro; onToggled:function(v){Config.borderDistro=v} }
                                        CCToggle { label:"Start & Trash"; value:Config.borderStartTrash; onToggled:function(v){Config.borderStartTrash=v} }

                                        Item { height: 10 }
                                    }
                                }

                                // ── Icons ──────────────────────────────────
                                CCScrollPane {
                                    ColumnLayout {
                                        width: parent.width; spacing: 5

                                        CCSection { text: "Icon Sizes" }
                                        CCSlider { label:"Glyph Size";   from:8;to:24;stepSize:2; value:Config.glyphSize;      onMoved:function(v){Config.glyphSize=v} }
                                        CCSlider { label:"Info Glyph";   from:8;to:24;stepSize:2; value:Config.infoGlyphSize;  onMoved:function(v){Config.infoGlyphSize=v} }
                                        CCSlider { label:"Weather Icon"; from:8;to:24;stepSize:2; value:Config.weatherIconSize; onMoved:function(v){Config.weatherIconSize=v} }

                                        CCSection { text: "Text Sizes" }
                                        CCSlider { label:"Module Text"; from:8;to:20; value:Config.infoFontSize;  onMoved:function(v){Config.infoFontSize=v} }

                                        CCSection { text: "Media" }
                                        CCSlider { label:"Thumb Size"; from:10;to:40;stepSize:2; value:Config.mediaThumbSize; onMoved:function(v){Config.mediaThumbSize=v} }
                                        CCSlider { label:"Media Glyph"; from:8;to:24;stepSize:2; value:Config.mediaGlyphSize; onMoved:function(v){Config.mediaGlyphSize=v} }

                                        CCSection { text: "Control Center & Dock Start Button" }
                                        // Icon source mode: Glyph | Distro | Custom (mirrored by the dock start button)
                                        RowLayout {
                                            Layout.fillWidth: true; spacing: 8
                                            Text {
                                                text: "Icon Mode"
                                                color: Theme.cOnSurf
                                                font.family: Config.labelFont; font.pixelSize: 13
                                                Layout.preferredWidth: 100
                                            }
                                            // Three-button mode selector (matches the Cava color-mode pill)
                                            Rectangle {
                                                Layout.preferredWidth: 216; height: 28; radius: 9
                                                color: Qt.rgba(Theme.cInversePrimary.r, Theme.cInversePrimary.g, Theme.cInversePrimary.b, 0.55)
                                                border.width: 1
                                                border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.18)
                                                Row {
                                                    anchors.fill: parent; anchors.margins: 2; spacing: 2
                                                    Repeater {
                                                        model: ["glyph", "distro", "custom"]
                                                        delegate: Rectangle {
                                                            required property string modelData
                                                            property bool _sel: Config.ccIconMode === modelData
                                                            width: (parent.width - 6) / 3; height: parent.height; radius: 7
                                                            color: _sel ? Qt.rgba(Theme.cSurfaceTint.r, Theme.cSurfaceTint.g,
                                                                                  Theme.cSurfaceTint.b, 0.8) : "transparent"
                                                            border.width: _sel ? 1 : 0
                                                            border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.45)
                                                            Text {
                                                                anchors.centerIn: parent
                                                                text: modelData.charAt(0).toUpperCase() + modelData.slice(1)
                                                                color: _sel ? Theme.cOnSecondary : Theme.cPrimary
                                                                font.family: Config.labelFont; font.pixelSize: 12
                                                                font.weight: _sel ? 600 : 400
                                                            }
                                                            MouseArea {
                                                                anchors.fill: parent; cursorShape: Qt.PointingHandCursor
                                                                onClicked: { Config.ccIconMode = modelData }
                                                            }
                                                            Behavior on color { ColorAnimation { duration: 120 } }
                                                        }
                                                    }
                                                }
                                            }
                                        }
                                        CCIconEntry {
                                            label:"Icon"
                                            visible: Config.ccIconMode === "glyph"
                                            value:Config.ccGlyph
                                            onApplied:function(v){
                                                Config.ccGlyph=v
                                                // Also write to candy-start-icon.txt for hot-update
                                                _ccGlyphWrite.command = ["bash", "-c",
                                                    "echo -n '" + v + "' > \"$HOME/.config/hyprcandy/candy-start-icon.txt\""]
                                                _ccGlyphWrite.running = true
                                            }
                                        }
                                        CCSlider { label:"Icon Opacity"; from:0;to:1;stepSize:0.05;decimals:2; value:Config.ccGlyphOpacity; onMoved:function(v){Config.ccGlyphOpacity=v} }
                                        RowLayout {
                                            visible: Config.ccIconMode === "custom"
                                            Layout.fillWidth: true; spacing: 8
                                            Text {
                                                text: "Icon Image"
                                                color: Theme.cOnSurf
                                                font.family: Config.labelFont; font.pixelSize: 13
                                                Layout.preferredWidth: 100
                                            }
                                            // Gallery trigger — one active segment of the CCSegmented pill
                                            Rectangle {
                                                width: 104; height: 28; radius: 9
                                                color: Qt.rgba(Theme.cInversePrimary.r, Theme.cInversePrimary.g, Theme.cInversePrimary.b, 0.55)
                                                border.width: 1
                                                border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.18)
                                                Rectangle {
                                                    anchors { fill: parent; margins: 2 }
                                                    radius: 7
                                                    color: ccPickMa.containsMouse
                                                           ? Qt.rgba(Theme.cSurfaceTint.r, Theme.cSurfaceTint.g, Theme.cSurfaceTint.b, 0.95)
                                                           : Qt.rgba(Theme.cSurfaceTint.r, Theme.cSurfaceTint.g, Theme.cSurfaceTint.b, 0.8)
                                                    border.width: 1
                                                    border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.45)
                                                    Behavior on color { ColorAnimation { duration: 120 } }
                                                    RowLayout {
                                                        anchors.centerIn: parent; spacing: 6
                                                        Text {
                                                            text: "\u{F0976}"
                                                            color: Theme.cOnSecondary
                                                            font.family: Config.fontFamily; font.pixelSize: 13
                                                        }
                                                        Text {
                                                            text: "Icons"
                                                            color: Theme.cOnSecondary
                                                            font.family: Config.labelFont; font.pixelSize: 12
                                                            font.weight: Font.DemiBold
                                                        }
                                                    }
                                                }
                                                MouseArea {
                                                    id: ccPickMa
                                                    anchors.fill: parent
                                                    hoverEnabled: true
                                                    cursorShape: Qt.PointingHandCursor
                                                    onClicked: ccIconGalleryOverlay.open()
                                                }
                                            }
                                        }
                                        Process { id:_ccGlyphWrite; running:false }

                                        CCSection { text: "Battery" }
                                        CCToggle { label:"Radial Visible"; value:Config.batteryRadialVisible; onToggled:function(v){Config.batteryRadialVisible=v} }
                                        CCSlider { label:"Radial Size";  from:12;to:48; stepSize:4; value:Config.batteryRadialSize;  onMoved:function(v){Config.batteryRadialSize=v} }
                                        CCSlider { label:"Radial Stroke";from:1;to:6;  value:Config.batteryRadialWidth; onMoved:function(v){Config.batteryRadialWidth=v} }

                                        CCSection { text: "Tray" }
                                        //CCSlider { label:"Icon Size";    from:10;to:32; value:Config.trayIconSz;     onMoved:function(v){Config.trayIconSz=v} }
                                        //CCSlider { label:"Item Pad H";   from:0;to:8;   value:Config.trayItemPadH;   onMoved:function(v){Config.trayItemPadH=v} }
                                        CCSlider { label:"Item Spacing"; from:0;to:10;  value:Config.trayItemSpacing; onMoved:function(v){Config.trayItemSpacing=v} }

                                        Item { height: 10 }
                                    }
                                }

                                // ── Workspaces ─────────────────────────────
                                CCScrollPane {
                                    ColumnLayout {
                                        width: parent.width; spacing: 5

                                        CCSection {
                                            text: "Bar Monitor Display"
                                            visible: Quickshell.screens.length > 1
                                        }
                                        RowLayout {
                                            visible: Quickshell.screens.length > 1
                                            spacing: 8
                                            Layout.fillWidth: true
                                            Layout.bottomMargin: 4

                                            Repeater {
                                                model: Quickshell.screens.length
                                                delegate: Rectangle {
                                                    required property int index
                                                    readonly property bool isSelected: {
                                                        const list = Config.barMonitors || [0]
                                                        return list.indexOf(index) !== -1 || (Quickshell.screens[index] && list.indexOf(Quickshell.screens[index].name) !== -1)
                                                    }
                                                    width: 32; height: 32; radius: 16
                                                    color: isSelected ? Theme.cPrimary : Theme.cOnSecondary
                                                    border.width: 1
                                                    border.color: isSelected ? Theme.cPrimary : Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.25)
                                                    scale: monMa.containsMouse ? (monMa.pressed ? 0.92 : 1.06) : 1.0
                                                    Behavior on scale { NumberAnimation { duration: 120; easing.type: Easing.OutCubic } }
                                                    Behavior on color { ColorAnimation { duration: 150 } }

                                                    Text {
                                                        anchors.centerIn: parent
                                                        text: (index + 1).toString()
                                                        color: parent.isSelected ? Theme.cOnSecondary : Theme.cPrimary
                                                        font.family: Config.labelFont
                                                        font.pixelSize: 13
                                                        font.weight: Font.Bold
                                                    }

                                                    MouseArea {
                                                        id: monMa
                                                        anchors.fill: parent
                                                        hoverEnabled: true
                                                        cursorShape: Qt.PointingHandCursor
                                                        onClicked: {
                                                            let list = (Config.barMonitors || [0]).slice()
                                                            const idx = list.indexOf(index)
                                                            if (idx !== -1) {
                                                                if (list.length > 1) {
                                                                    list.splice(idx, 1)
                                                                }
                                                            } else {
                                                                list.push(index)
                                                            }
                                                            Config.barMonitors = list
                                                            Config._settings.setValue("barMonitors", JSON.stringify(list))
                                                            Config._settings.sync()
                                                        }
                                                    }
                                                }
                                            }
                                        }

                                        CCSection { text: "Workspace Slots" }
                                        CCSlider { label:"Slot Count"; from:1;to:10;stepSize:1;decimals:0; value:Config.wsCount; onMoved:function(v){Config.wsCount=v} }

                                        CCSection { text: "Display Mode" }
                                        // "dot" mode removed as requested — only number & icon
                                        CCSegmented {
                                            label: "Icon Mode"
                                            options: ["number","icon"]
                                            current: Config.wsIconMode === "dot" ? "number" : Config.wsIconMode
                                            onPicked: function(v) { Config.wsIconMode = v }
                                        }

                                        CCSection { text: "Sizing" }
                                        CCSlider { label:"Glyph Size"; from:8;to:24;stepSize:2; value:Config.wsGlyphSize; onMoved:function(v){Config.wsGlyphSize=v} }

                                        CCSection { text: "Separators" }
                                        CCToggle { label:"Show Separators"; value:Config.wsSeparators; onToggled:function(v){Config.wsSeparators=v} }
                                        CCSlider { visible: Config.wsSeparators; label:"Sep Size";  from:6;to:20;stepSize:2; value:Config.wsSeparatorSize;     onMoved:function(v){Config.wsSeparatorSize=v} }

                                        // With separators on, the glyph *is* the gap: Config.wsEffectiveSpacing
                                        // resolves to 0, so this row has nothing left to tune and is hidden.
                                        // wsSpacing itself is never written — the user's value survives and
                                        // starts applying again the moment the toggle goes back off.
                                        CCSection { visible: !Config.wsSeparators; text: "Spacing" }
                                        CCSlider { visible: !Config.wsSeparators; label:"WS Spacing";   from:0;to:20; value:Config.wsSpacing;   onMoved:function(v){Config.wsSpacing=v} }

                                        CCSection { text: "Workspace Icon Glyphs" }
                                        CCIconEntry { label:"Active Dot";     value:Config.wsDotActive;     onApplied:function(v){Config.wsDotActive=v} }
                                        CCSlider { label:"Active Opacity";     from:0;to:1;stepSize:0.05;decimals:2; value:Config.wsActiveOpacity;     onMoved:function(v){Config.wsActiveOpacity=v} }
                                        CCIconEntry { label:"Persistent Dot"; value:Config.wsDotPersistent; onApplied:function(v){Config.wsDotPersistent=v} }
                                        CCSlider { label:"Persistent Opacity"; from:0;to:1;stepSize:0.05;decimals:2; value:Config.wsPersistentOpacity; onMoved:function(v){Config.wsPersistentOpacity=v} }
                                        CCIconEntry { label:"Empty Dot";      value:Config.wsDotEmpty;      onApplied:function(v){Config.wsDotEmpty=v} }
                                        CCSlider { label:"Empty Opacity";      from:0;to:1;stepSize:0.05;decimals:2; value:Config.wsEmptyOpacity;      onMoved:function(v){Config.wsEmptyOpacity=v} }
                                        CCIconEntry { label:"WS Separator";   value:Config.wsSeparatorGlyph;onApplied:function(v){Config.wsSeparatorGlyph=v} }
                                        CCSlider { label:"Separator Opacity";  from:0;to:1;stepSize:0.05;decimals:2; value:Config.wsSeparatorOpacity;  onMoved:function(v){Config.wsSeparatorOpacity=v} }

                                        Item { height: 10 }
                                    }
                                }

                                // ── Cava ───────────────────────────────────
                                CCScrollPane {
                                    ColumnLayout {
                                        width: parent.width; spacing: 5

                                        CCSection { text: "Style" }
                                        // Preview icons row — one per style, wraps to next line
                                        Flow {
                                            Layout.fillWidth: true
                                            spacing: 6
                                            Repeater {
                                                model: Object.keys(Config.cavaPaintMap)
                                                delegate: Item {
                                                    required property string modelData
                                                    required property int    index
                                                    // Fixed width so all cells align uniformly
                                                    width: 72; height: 52
                                                    // Preview colour for style thumbnails
                                                    readonly property color _cavaCol: Theme.cSurfaceTint

                                                    Column {
                                                        anchors.fill: parent
                                                        spacing: 4

                                                        // ── Preview chars ──────────────────────
                                                        Rectangle {
                                                            width: parent.width; height: 28
                                                            radius: 7
                                                            color: Config.cavaStyle === modelData
                                                                ? Qt.rgba(Theme.cOnSecondary.r, Theme.cOnSecondary.g,
                                                                          Theme.cOnSecondary.b, 0.65)
                                                                : Qt.rgba(Theme.cOnSecondary.r, Theme.cOnSecondary.g,
                                                                          Theme.cOnSecondary.b, 0.45)
                                                            Behavior on color { ColorAnimation { duration: 120 } }

                                                            // paint preset -> live Canvas thumbnail
                                                            Canvas {
                                                                anchors.fill: parent
                                                                anchors.margins: 5
                                                                visible: true
                                                                property color pen: Config.cavaStyle === modelData
                                                                    ? _cavaCol
                                                                    : Qt.rgba(_cavaCol.r, _cavaCol.g,
                                                                              _cavaCol.b, 0.55)
                                                                onPenChanged: requestPaint()
                                                                onWidthChanged: requestPaint()
                                                                onHeightChanged: requestPaint()
                                                                onVisibleChanged: if (visible) requestPaint()
                                                                onPaint: {
                                                                    if (!visible) return
                                                                    var ctx = getContext("2d")
                                                                    ctx.reset()
                                                                    var c = "rgba(" + Math.round(pen.r * 255) + "," +
                                                                          Math.round(pen.g * 255) + "," +
                                                                          Math.round(pen.b * 255) + "," + pen.a + ")"
                                                                    CP.paint(ctx, Config.cavaPaintMap[modelData],
                                                                             CP.test(22), width, height,
                                                                             { c0: c, c1: c, thickness: 1.4, smooth: true })
                                                                }
                                                            }
                                                        }

                                                        // ── Style name button ──────────────────
                                                        Rectangle {
                                                            width: parent.width; height: 20
                                                            radius: 6
                                                            color: Config.cavaStyle === modelData
                                                                ? Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g,
                                                                          Theme.cPrimary.b, 0.75)
                                                                : Qt.rgba(Theme.cOnSecondary.r, Theme.cOnSecondary.g,
                                                                          Theme.cOnSecondary.b, 0.45)
                                                            border.width: Config.cavaStyle === modelData ? 1 : 0
                                                            border.color: Qt.rgba(Theme.cInversePrimary.r, Theme.cInversePrimary.g,
                                                                          Theme.cInversePrimary.b, 0.5)
                                                            Behavior on color { ColorAnimation { duration: 120 } }
                                                            Text {
                                                                anchors.centerIn: parent
                                                                text: modelData
                                                                color: Config.cavaStyle === modelData ? Theme.cOnSecondary : Theme.cPrimary
                                                                font.family: Config.labelFont
                                                                font.pixelSize: 10
                                                                elide: Text.ElideRight
                                                                width: parent.width - 6
                                                                horizontalAlignment: Text.AlignHCenter
                                                            }
                                                            MouseArea {
                                                                anchors.fill: parent
                                                                cursorShape: Qt.PointingHandCursor
                                                                onClicked: {
                                                                    if (Config.cavaStyle !== modelData)
                                                                        Config.cavaStyle = modelData
                                                                }
                                                            }
                                                        }
                                                    }
                                                }
                                            }
                                        }

                                        CCSection { text: "Mirror & Area" }
                                        CCSlider { label:"Line Width";  from:1;to:6;stepSize:1;  value:Config.cavaWaveThickness; onMoved:function(v){Config.cavaWaveThickness=v} }
                                        CCToggle { label:"Smooth Curve"; value:Config.cavaWaveSmooth; onToggled:function(v){Config.cavaWaveSmooth=v} }

                                        CCSection { text: "Dimensions & Behavior" }
                                        CCSlider { label:"Module Width";   from:5;to:200;stepSize:1;   value:Config.cavaWidth;      onMoved:function(v){Config.cavaWidth=v} }
                                        CCSlider { label:"Bar Spacing"; from:0;to:6;stepSize:0.5;decimals:1; value:Config.cavaBarSpacing; onMoved:function(v){Config.cavaBarSpacing=v} }
                                        CCSlider { label:"Active Opacity";  from:0;to:1;stepSize:0.05;decimals:2; value:Config.cavaActiveOpacity;  onMoved:function(v){Config.cavaActiveOpacity=v} }
                                        CCSlider { label:"Inactive Opacity";from:0;to:1;stepSize:0.05;decimals:2; value:Config.cavaInactiveOpacity;onMoved:function(v){Config.cavaInactiveOpacity=v} }
                                        CCToggle { label:"Transparent Inactive"; value:Config.cavaTransparentWhenInactive; onToggled:function(v){Config.cavaTransparentWhenInactive=v} }

                                        CCSection { text: "Color" }
                                        CCToggle { label:"Gradient"; value:Config.cavaGradientEnabled; onToggled:function(v){Config.cavaGradientEnabled=v} }

                                        // ── Bar / Start Color ───────────────────────────────
                                        RowLayout {
                                            Layout.fillWidth: true; spacing: 8
                                            Text {
                                                text: Config.cavaGradientEnabled ? "Start Color" : "Bar Color"
                                                color: Theme.cOnSurf
                                                font.family: Config.labelFont; font.pixelSize: 13
                                                Layout.preferredWidth: 90
                                            }
                                            // Three-button mode selector
                                            Rectangle {
                                                Layout.preferredWidth: 216; height: 28; radius: 9
                                                color: Qt.rgba(Theme.cInversePrimary.r, Theme.cInversePrimary.g, Theme.cInversePrimary.b, 0.55)
                                    		border.width: 1
                                    		border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.18)
                                                Row {
                                                    anchors.fill: parent; anchors.margins: 2; spacing: 2
                                                    Repeater {
                                                        model: ["matugen", "pywal", "wallust"]
                                                        delegate: Rectangle {
                                                            required property string modelData
                                                            property bool _sel: Config.cavaStartMode === modelData
                                                            width: (parent.width - 6) / 3; height: parent.height; radius: 7
                                                            color: _sel ? Qt.rgba(Theme.cSurfaceTint.r, Theme.cSurfaceTint.g, 
                                                                                  Theme.cSurfaceTint.b, 0.8) : "transparent"
                                                	    border.width: _sel ? 1 : 0
                                                	    border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.45)
                                                            enabled: Config.cavaGradientEnabled
                                                            Text {
                                                                anchors.centerIn: parent
                                                                text: modelData.charAt(0).toUpperCase() + modelData.slice(1)
                                                                color: _sel ? Theme.cOnSecondary : Theme.cPrimary
                                                                font.family: Config.labelFont; font.pixelSize: 12
                                                                font.weight: _sel ? 600 : 400
                                                            }
                                                            MouseArea {
                                                                anchors.fill: parent; cursorShape: Qt.PointingHandCursor
                                                                onClicked: { Config.cavaStartMode = modelData }
                                                            }
                                                            Behavior on color { ColorAnimation { duration: 120 } }
                                                        }
                                                    }
                                                }
                                            }
                                        }
                                        Item {
                                            Layout.fillWidth: true
                                            implicitHeight: Config.cavaStartMode === "matugen"
                                                ? (_cavaStartMatugenLoader.item ? _cavaStartMatugenLoader.item.height : 0)
                                                : (Config.cavaStartMode === "pywal"
                                                    ? (_cavaStartPywalLoader.item ? _cavaStartPywalLoader.item.height : 0)
                                                    : (_cavaStartWallustLoader.item ? _cavaStartWallustLoader.item.height : 0))
                                            // Matugen color swatches
                                            Loader {
                                                id: _cavaStartMatugenLoader
                                                anchors { left: parent.left; right: parent.right; top: parent.top }
                                                active: Config.cavaStartMode === "matugen"
                                                sourceComponent: ColumnLayout {
                                                    spacing: 4
                                                    Flow {
                                                        Layout.fillWidth: true; spacing: 5
                                                        Repeater {
                                                            model: ccWin._matugenBorderVars
                                                            delegate: Item {
                                                                required property var modelData
                                                                width: 28; height: 28
                                                                Rectangle {
                                                                    anchors.fill: parent; radius: 6
                                                                    color: ccWin._cavaThemeColorLocal(modelData.var)
                                                                    border.width: Config.cavaStartVar === modelData.var ? 2 : 1
                                                                    border.color: Config.cavaStartVar === modelData.var
                                                                        ? Theme.cPrimary
                                                                        : Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.25)
                                                                    MouseArea {
                                                                        id: _csMatHover
                                                                        onEntered: BarTipState.show(modelData.var, parent, 0, 10)
                                                                        onExited: BarTipState.hide(parent)
                                                                        anchors.fill: parent; cursorShape: Qt.PointingHandCursor
                                                                        hoverEnabled: true
                                                                        onClicked: { Config.cavaStartVar = modelData.var }
                                                                    }
                                                                    Behavior on border.width { NumberAnimation { duration: 100 } }
                                                                }
                                                            }
                                                        }
                                                    }
                                                }
                                            }
                                            // Pywal color swatches
                                            Loader {
                                                id: _cavaStartPywalLoader
                                                anchors { left: parent.left; right: parent.right; top: parent.top }
                                                active: Config.cavaStartMode === "pywal"
                                                sourceComponent: ColumnLayout {
                                                    spacing: 4
                                                    Flow {
                                                        Layout.fillWidth: true; spacing: 5
                                                        Repeater {
                                                            model: ccWin._pywalBorderVars
                                                            delegate: Item {
                                                                required property var modelData
                                                                width: 28; height: 28
                                                                Rectangle {
                                                                    anchors.fill: parent; radius: 6
                                                                    color: ccWin._resolvePywalColor(modelData.var)
                                                                    border.width: Config.cavaStartPywalVar === modelData.var ? 2 : 1
                                                                    border.color: Config.cavaStartPywalVar === modelData.var
                                                                        ? Theme.cPrimary
                                                                        : Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.25)
                                                                    MouseArea {
                                                                        id: _csPywalHover
                                                                        onEntered: BarTipState.show(modelData.var, parent, 0, 10)
                                                                        onExited: BarTipState.hide(parent)
                                                                        anchors.fill: parent; cursorShape: Qt.PointingHandCursor
                                                                        hoverEnabled: true
                                                                        onClicked: { Config.cavaStartPywalVar = modelData.var }
                                                                    }
                                                                    Behavior on border.width { NumberAnimation { duration: 100 } }
                                                                }
                                                            }
                                                        }
                                                    }
                                                }
                                            }
                                            // Wallust color swatches
                                            Loader {
                                                id: _cavaStartWallustLoader
                                                anchors { left: parent.left; right: parent.right; top: parent.top }
                                                active: Config.cavaStartMode === "wallust"
                                                sourceComponent: ColumnLayout {
                                                    spacing: 4
                                                    Flow {
                                                        Layout.fillWidth: true; spacing: 5
                                                        Repeater {
                                                            model: ccWin._wallustBorderVars
                                                            delegate: Item {
                                                                required property var modelData
                                                                width: 28; height: 28
                                                                Rectangle {
                                                                    anchors.fill: parent; radius: 6
                                                                    color: ccWin._resolveWallustColor(modelData.var)
                                                                    border.width: Config.cavaStartWallustVar === modelData.var ? 2 : 1
                                                                    border.color: Config.cavaStartWallustVar === modelData.var
                                                                        ? Theme.cPrimary
                                                                        : Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.25)
                                                                    MouseArea {
                                                                        id: _csWallustHover
                                                                        onEntered: BarTipState.show(modelData.var, parent, 0, 10)
                                                                        onExited: BarTipState.hide(parent)
                                                                        anchors.fill: parent; cursorShape: Qt.PointingHandCursor
                                                                        hoverEnabled: true
                                                                        onClicked: { Config.cavaStartWallustVar = modelData.var }
                                                                    }
                                                                    Behavior on border.width { NumberAnimation { duration: 100 } }
                                                                }
                                                            }
                                                        }
                                                    }
                                                }
                                            }
                                        }

                                        Item { height: 6 }

                                        // ── End Color (gradient only) ───────────────────────
                                        RowLayout {
                                            Layout.fillWidth: true; spacing: 8
                                            opacity: Config.cavaGradientEnabled ? 1.0 : 0.4
                                            Text {
                                                text: "End Color"
                                                color: Theme.cOnSurf
                                                font.family: Config.labelFont; font.pixelSize: 13
                                                Layout.preferredWidth: 90
                                            }
                                            // Three-button mode selector
                                            Rectangle {
                                                Layout.preferredWidth: 216; height: 28; radius: 9
                                                color: Qt.rgba(Theme.cInversePrimary.r, Theme.cInversePrimary.g, Theme.cInversePrimary.b, 0.55)
                                    		border.width: 1
                                    		border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.18)
                                                Row {
                                                    anchors.fill: parent; anchors.margins: 2; spacing: 2
                                                    Repeater {
                                                        model: ["matugen", "pywal", "wallust"]
                                                        delegate: Rectangle {
                                                            required property string modelData
                                                            property bool _sel: Config.cavaEndMode === modelData
                                                            width: (parent.width - 6) / 3; height: parent.height; radius: 7
                                                            color: _sel ? Qt.rgba(Theme.cSurfaceTint.r, Theme.cSurfaceTint.g, 
                                                                                  Theme.cSurfaceTint.b, 0.8) : "transparent"
                                                	    border.width: _sel ? 1 : 0
                                                	    border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.45)
                                                            enabled: Config.cavaGradientEnabled
                                                            Text {
                                                                anchors.centerIn: parent
                                                                text: modelData.charAt(0).toUpperCase() + modelData.slice(1)
                                                                color: _sel ? Theme.cOnSecondary : Theme.cPrimary
                                                                font.family: Config.labelFont; font.pixelSize: 12
                                                                font.weight: _sel ? 600 : 400
                                                            }
                                                            MouseArea {
                                                                anchors.fill: parent; cursorShape: Qt.PointingHandCursor
                                                                onClicked: {
                                                                    if (!Config.cavaGradientEnabled) return
                                                                    Config.cavaEndMode = modelData
                                                                }
                                                            }
                                                            Behavior on color { ColorAnimation { duration: 120 } }
                                                        }
                                                    }
                                                }
                                            }
                                        }
                                        Item {
                                            Layout.fillWidth: true
                                            opacity: Config.cavaGradientEnabled ? 1.0 : 0.4
                                            implicitHeight: Config.cavaEndMode === "matugen"
                                                ? (_cavaEndMatugenLoader.item ? _cavaEndMatugenLoader.item.height : 0)
                                                : (Config.cavaEndMode === "pywal"
                                                    ? (_cavaEndPywalLoader.item ? _cavaEndPywalLoader.item.height : 0)
                                                    : (_cavaEndWallustLoader.item ? _cavaEndWallustLoader.item.height : 0))
                                            // Matugen color swatches
                                            Loader {
                                                id: _cavaEndMatugenLoader
                                                anchors { left: parent.left; right: parent.right; top: parent.top }
                                                active: Config.cavaEndMode === "matugen"
                                                sourceComponent: ColumnLayout {
                                                    spacing: 4
                                                    Flow {
                                                        Layout.fillWidth: true; spacing: 5
                                                        Repeater {
                                                            model: ccWin._matugenBorderVars
                                                            delegate: Item {
                                                                required property var modelData
                                                                width: 28; height: 28
                                                                Rectangle {
                                                                    anchors.fill: parent; radius: 6
                                                                    color: ccWin._cavaThemeColorLocal(modelData.var)
                                                                    border.width: Config.cavaEndVar === modelData.var ? 2 : 1
                                                                    border.color: Config.cavaEndVar === modelData.var
                                                                        ? Theme.cPrimary
                                                                        : Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.25)
                                                                    MouseArea {
                                                                        id: _ceMatHover
                                                                        onEntered: BarTipState.show(modelData.var, parent, 0, 10)
                                                                        onExited: BarTipState.hide(parent)
                                                                        anchors.fill: parent; cursorShape: Qt.PointingHandCursor
                                                                        hoverEnabled: true
                                                                        onClicked: {
                                                                            if (!Config.cavaGradientEnabled) return
                                                                            Config.cavaEndVar = modelData.var
                                                                        }
                                                                    }
                                                                    Behavior on border.width { NumberAnimation { duration: 100 } }
                                                                }
                                                            }
                                                        }
                                                    }
                                                }
                                            }
                                            // Pywal color swatches
                                            Loader {
                                                id: _cavaEndPywalLoader
                                                anchors { left: parent.left; right: parent.right; top: parent.top }
                                                active: Config.cavaEndMode === "pywal"
                                                sourceComponent: ColumnLayout {
                                                    spacing: 4
                                                    Flow {
                                                        Layout.fillWidth: true; spacing: 5
                                                        Repeater {
                                                            model: ccWin._pywalBorderVars
                                                            delegate: Item {
                                                                required property var modelData
                                                                width: 28; height: 28
                                                                Rectangle {
                                                                    anchors.fill: parent; radius: 6
                                                                    color: ccWin._resolvePywalColor(modelData.var)
                                                                    border.width: Config.cavaEndPywalVar === modelData.var ? 2 : 1
                                                                    border.color: Config.cavaEndPywalVar === modelData.var
                                                                        ? Theme.cPrimary
                                                                        : Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.25)
                                                                    MouseArea {
                                                                        id: _cePywalHover
                                                                        onEntered: BarTipState.show(modelData.var, parent, 0, 10)
                                                                        onExited: BarTipState.hide(parent)
                                                                        anchors.fill: parent; cursorShape: Qt.PointingHandCursor
                                                                        hoverEnabled: true
                                                                        onClicked: {
                                                                            if (!Config.cavaGradientEnabled) return
                                                                            Config.cavaEndPywalVar = modelData.var
                                                                        }
                                                                    }
                                                                    Behavior on border.width { NumberAnimation { duration: 100 } }
                                                                }
                                                            }
                                                        }
                                                    }
                                                }
                                            }
                                            // Wallust color swatches
                                            Loader {
                                                id: _cavaEndWallustLoader
                                                anchors { left: parent.left; right: parent.right; top: parent.top }
                                                active: Config.cavaEndMode === "wallust"
                                                sourceComponent: ColumnLayout {
                                                    spacing: 4
                                                    Flow {
                                                        Layout.fillWidth: true; spacing: 5
                                                        Repeater {
                                                            model: ccWin._wallustBorderVars
                                                            delegate: Item {
                                                                required property var modelData
                                                                width: 28; height: 28
                                                                Rectangle {
                                                                    anchors.fill: parent; radius: 6
                                                                    color: ccWin._resolveWallustColor(modelData.var)
                                                                    border.width: Config.cavaEndWallustVar === modelData.var ? 2 : 1
                                                                    border.color: Config.cavaEndWallustVar === modelData.var
                                                                        ? Theme.cPrimary
                                                                        : Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.25)
                                                                    MouseArea {
                                                                        id: _ceWallustHover
                                                                        onEntered: BarTipState.show(modelData.var, parent, 0, 10)
                                                                        onExited: BarTipState.hide(parent)
                                                                        anchors.fill: parent; cursorShape: Qt.PointingHandCursor
                                                                        hoverEnabled: true
                                                                        onClicked: {
                                                                            if (!Config.cavaGradientEnabled) return
                                                                            Config.cavaEndWallustVar = modelData.var
                                                                        }
                                                                    }
                                                                    Behavior on border.width { NumberAnimation { duration: 100 } }
                                                                }
                                                            }
                                                        }
                                                    }
                                                }
                                            }
                                        }

                                        CCSlider {
                                            label: "Color Ratio"
                                            visible: Config.cavaGradientEnabled
                                            from: 0.1; to: 0.9; stepSize: 0.05; decimals: 2
                                            value: Config.cavaGradientSplit
                                            onMoved: function(v) { Config.cavaGradientSplit = v }
                                        }

                                        Item { height: 10 }
                                    }
                                }

                                // ── Background ─────────────────────────────
                                CCScrollPane {
                                    ColumnLayout {
                                        width: parent.width; spacing: 5

                                        CCSection { text: "Island Pill Style" }
                                        Text {
                                            Layout.fillWidth: true
                                            text: "Background fill style → glass vs gradient tint"
                                    	    color: Theme.cOnSurf
            				                opacity: 0.65
                                            font.family: Config.labelFont; font.pixelSize: 11
                                            wrapMode: Text.Wrap
                                        }
                                        CCToggle {
                                            label: "Gradient Pills"
                                            value: Config.islandBgStyle === "gradient"
                                            onToggled: function(v) {
                                                Config.islandBgStyle = v ? "gradient" : "flat"
                                            }
                                        }

                                        Item { height: 4 }

                                        CCSection { text: "Bar / Shell / Tri + Dock Fill Style" }
                                        Text {
                                            Layout.fillWidth: true
                                            text: "Background fill style for the bar strip in 'bar' and 'shell' modes (shell paints the frame + center island), the 'tri' islands, and the dock."
                                    	    color: Theme.cOnSurf
            				                opacity: 0.65
                                            font.family: Config.labelFont; font.pixelSize: 11
                                            wrapMode: Text.Wrap
                                        }
                                        CCSegmented {
                                            label: "Background"
                                            options: ["glass", "gradient"]
                                            current: Config.barRectBgStyle
                                            onPicked: function(v) {
                                                Config.barRectBgStyle = v
                                                Config.dockBackgroundStyle = v
                                            }
                                        }

                                        Item { height: 4 }

                                        CCSection { text: "Per-Group Background Opacity" }
                                        Text {
                                            Layout.fillWidth: true
                                            text: "0.05 = lowest transparency maintaining blur  •  1 = fully opaque"
                                    	    color: Theme.cOnSurf
            				                opacity: 0.65
                                            font.family: Config.labelFont; font.pixelSize: 11
                                            wrapMode: Text.Wrap
                                        }

                                        CCSlider { label:"Workspaces";    from:0.05;to:1;stepSize:0.05;decimals:2; value:Config.wsBgOpacity;          onMoved:function(v){Config.wsBgOpacity=v} }
                                        CCSlider { label:"Clock & Date";  from:0.05;to:1;stepSize:0.05;decimals:2; value:Config.clockDateBgOpacity;   onMoved:function(v){Config.clockDateBgOpacity=v} }
                                        CCSlider { label:"Weather & Bat"; from:0.05;to:1;stepSize:0.05;decimals:2; value:Config.weatherBatBgOpacity; onMoved:function(v){Config.weatherBatBgOpacity=v} }
                                        CCSlider { label:"Left Group";    from:0.05;to:1;stepSize:0.05;decimals:2; value:Config.leftGroupBgOpacity;  onMoved:function(v){Config.leftGroupBgOpacity=v} }
                                        CCSlider { label:"Right Group";   from:0.05;to:1;stepSize:0.05;decimals:2; value:Config.rightGroupBgOpacity; onMoved:function(v){Config.rightGroupBgOpacity=v} }
                                        CCSlider { label:"Start Menu";    from:0.05;to:1;stepSize:0.05;decimals:2; value:Config.startMenuBgOpacity;    onMoved:function(v){Config.startMenuBgOpacity=v} }
                                        CCSlider { label:"Media";         from:0.05;to:1;stepSize:0.05;decimals:2; value:Config.mediaBgOpacity;        onMoved:function(v){Config.mediaBgOpacity=v} }
                                        CCSlider { label:"Cava";          from:0.05;to:1;stepSize:0.05;decimals:2; value:Config.cavaBgOpacity;         onMoved:function(v){Config.cavaBgOpacity=v} }
                                        CCSlider { label:"Distro";        from:0.05;to:1;stepSize:0.05;decimals:2; value:Config.distroBgOpacity;       onMoved:function(v){Config.distroBgOpacity=v} }

                                        Item { height: 10 }
                                    }
                                }

                                // ── Dock ──────────────────────────────────
                                ColumnLayout {
                                    width: parent.width; spacing: 5

                                    CCSection { text: "Screen Margin" }
                                    CCSlider { label:"Edge Gap"; from:0;to:40;stepSize:1; value:Config.dockMargin; onMoved:function(v){Config.dockMargin=v} }

                                    CCSection { text: "Position" }
                                    RowLayout {
                                        Layout.fillWidth: true
                                        spacing: 6
                                        Repeater {
                                            model: ["bottom", "left", "top", "right"]
                                            delegate: CCPillBtn {
                                                required property var modelData
                                                text: (DockState.position === modelData ? "● " : "○ ") +
                                                      modelData.charAt(0).toUpperCase() + modelData.slice(1)
                                                onClicked: DockState.setPosition(modelData)
                                            }
                                        }
                                    }

                                    CCSection { text: "Shape" }
                                    CCSlider { label:"Icon Size"; from:18;to:60;stepSize:2; value:Config.dockIconSize; onMoved:function(v){Config.dockIconSize=v} }
                                    //CCSlider { label:"Start Icon ×"; from:0.5;to:1.5;stepSize:0.05;decimals:2; value:Config.dockStartIconScale; onMoved:function(v){Config.dockStartIconScale=v} }
                                    //CCSlider { label:"Trash Icon ×"; from:0.5;to:1.5;stepSize:0.05;decimals:2; value:Config.dockTrashIconScale; onMoved:function(v){Config.dockTrashIconScale=v} }
                                    CCSlider { label:"Spacing"; from:0;to:30;stepSize:1; value:Config.dockButtonSpacing; onMoved:function(v){Config.dockButtonSpacing=v} }
                                    CCSlider { label:"Padding"; from:7;to:20;stepSize:1; value:Config.dockInnerPadding; onMoved:function(v){Config.dockInnerPadding=v} }

                                    CCSection { text: "Corner Radius" }
                                    CCSlider { label:"Top-Left"; from:0;to:60;stepSize:1; value:Config.dockTopLeftRadius; onMoved:function(v){Config.dockTopLeftRadius=v} }
                                    CCSlider { label:"Top-Right"; from:0;to:60;stepSize:1; value:Config.dockTopRightRadius; onMoved:function(v){Config.dockTopRightRadius=v} }
                                    CCSlider { label:"Bottom-Left"; from:0;to:60;stepSize:1; value:Config.dockBottomLeftRadius; onMoved:function(v){Config.dockBottomLeftRadius=v} }
                                    CCSlider { label:"Bottom-Right"; from:0;to:60;stepSize:1; value:Config.dockBottomRightRadius; onMoved:function(v){Config.dockBottomRightRadius=v} }

                                    Item { height: 10 }
                                }

                                // ── Visibility ─────────────────────────────
                                CCScrollPane {
                                    ColumnLayout {
                                        width: parent.width; spacing: 5

                                        CCSection { text: "Bar Auto-Hide" }

                                        CCToggle {
                                            id: _barAhToggle
                                            label: "Auto-Hide Bar"
                                            visible: Config.barMode !== "tri" && Config.barMode !== "shell" && Config.barMode !== "fixed"
                                            value: _barAhEnabled
                                            onToggled: function(v) {
                                                _barAhEnabled = v
                                                Config.barAutoHide = v
                                            }
                                        }

                                        CCSlider {
                                            label: "Delay (s)"
                                            visible: Config.barMode !== "tri" && Config.barMode !== "shell" && Config.barMode !== "fixed"
                                            from: 1; to: 60; stepSize: 1
                                            value: Config.barAutoHideDelay
                                            opacity: _barAhEnabled ? 1.0 : 0.4
                                            Behavior on opacity { NumberAnimation { duration: 120 } }
                                            onMoved: function(v) {
                                                _barAhDelay = v.toString()
                                                Config.barAutoHideDelay = v
                                            }
                                        }

                                        CCToggle {
                                            id: _triLeftAhToggle
                                            label: "Auto-Hide Left Panel"
                                            visible: Config.barMode === "tri" || Config.barMode === "shell" || Config.barMode === "fixed"
                                            value: Config.triLeftAutoHide
                                            onToggled: function(v) {
                                                Config.triLeftAutoHide = v
                                            }
                                        }

                                        CCSlider {
                                            label: "Left Delay (s)"
                                            visible: Config.barMode === "tri" || Config.barMode === "shell" || Config.barMode === "fixed"
                                            from: 1; to: 60; stepSize: 1
                                            value: Config.triLeftAutoHideDelay
                                            opacity: Config.triLeftAutoHide ? 1.0 : 0.4
                                            Behavior on opacity { NumberAnimation { duration: 120 } }
                                            onMoved: function(v) {
                                                Config.triLeftAutoHideDelay = v
                                            }
                                        }

                                        CCToggle {
                                            id: _triCenterAhToggle
                                            label: "Auto-Hide Center Panel"
                                            visible: Config.barMode === "tri" || Config.barMode === "shell" || Config.barMode === "fixed"
                                            value: Config.triCenterAutoHide
                                            onToggled: function(v) {
                                                Config.triCenterAutoHide = v
                                            }
                                        }

                                        CCSlider {
                                            label: "Center Delay (s)"
                                            visible: Config.barMode === "tri" || Config.barMode === "shell" || Config.barMode === "fixed"
                                            from: 1; to: 60; stepSize: 1
                                            value: Config.triCenterAutoHideDelay
                                            opacity: Config.triCenterAutoHide ? 1.0 : 0.4
                                            Behavior on opacity { NumberAnimation { duration: 120 } }
                                            onMoved: function(v) {
                                                Config.triCenterAutoHideDelay = v
                                            }
                                        }

                                        CCToggle {
                                            id: _triRightAhToggle
                                            label: "Auto-Hide Right Panel"
                                            visible: Config.barMode === "tri" || Config.barMode === "shell" || Config.barMode === "fixed"
                                            value: Config.triRightAutoHide
                                            onToggled: function(v) {
                                                Config.triRightAutoHide = v
                                            }
                                        }

                                        CCSlider {
                                            label: "Right Delay (s)"
                                            visible: Config.barMode === "tri" || Config.barMode === "shell" || Config.barMode === "fixed"
                                            from: 1; to: 60; stepSize: 1
                                            value: Config.triRightAutoHideDelay
                                            opacity: Config.triRightAutoHide ? 1.0 : 0.4
                                            Behavior on opacity { NumberAnimation { duration: 120 } }
                                            onMoved: function(v) {
                                                Config.triRightAutoHideDelay = v
                                            }
                                        }

                                        CCSection { text: "Dock Auto-Hide" }
                                        CCToggle { label:"Auto-Hide Dock"; value:Config.dockAutoHide; onToggled:function(v){Config.dockAutoHide=v} }
                                        CCSlider {
                                            label:"Delay (s)"
                                            from:1;to:60;stepSize:1
                                            value:Config.dockAutoHideDelay
                                            opacity: Config.dockAutoHide ? 1.0 : 0.4
                                            Behavior on opacity { NumberAnimation { duration: 120 } }
                                            onMoved:function(v){Config.dockAutoHideDelay=v}
                                        }

                                        Item { height: 6 }
                                        CCSection { text: "Show / Hide Modules" }
                                        CCToggle { label:"Clock";          value:Config.showClock;          onToggled:function(v){Config.showClock=v} }
                                        CCToggle { label:"Date";           value:Config.showDate;           onToggled:function(v){Config.showDate=v} }
                                        CCToggle { label:"Workspaces";     value:Config.showWorkspaces;     onToggled:function(v){Config.showWorkspaces=v} }
                                        CCToggle { label:"Cava";           value:Config.showCava;           onToggled:function(v){Config.showCava=v} }
                                        CCToggle {
                                            label:"Cava Auto-Hide"
                                            value:Config.cavaAutoHide
                                            enabled: Config.showCava
                                            onToggled:function(v){Config.cavaAutoHide=v}
                                        }
                                        CCToggle { label:"Weather";        value:Config.showWeather;        onToggled:function(v){Config.showWeather=v} }
                                        CCToggle { label:"Battery";        value:Config.showBattery;        onToggled:function(v){Config.showBattery=v} }
                                        CCToggle { label:"Media Player";   value:Config.showMediaPlayer;    onToggled:function(v){Config.showMediaPlayer=v} }
                                        CCToggle { label:"Idle Inhibitor"; value:Config.showIdleInhibitor;  onToggled:function(v){Config.showIdleInhibitor=v} }
                                        CCToggle { label:"Updates";        value:Config.showUpdates;        onToggled:function(v){Config.showUpdates=v} }
                                        CCToggle { label:"Power Profiles"; value:Config.showPowerProfiles;  onToggled:function(v){Config.showPowerProfiles=v} }
                                        CCToggle { label:"Overview";       value:Config.showOverview;       onToggled:function(v){Config.showOverview=v} }
                                        CCToggle { label:"Productivity";     value:Config.showWeb;            onToggled:function(v){Config.showWeb=v} }
                                        CCToggle { label:"Notifications";  value:Config.showNotifications;  onToggled:function(v){Config.showNotifications=v} }
                                        CCToggle { label:"Wallpaper Btn";  value:Config.showWallpaper;      onToggled:function(v){Config.showWallpaper=v} }
                                        CCToggle { label:"System Tray";    value:Config.showTray;           onToggled:function(v){Config.showTray=v} }
                                        //CCToggle { label:"Distro Icon";    value:Config.showDistro;         onToggled:function(v){Config.showDistro=v} }

                                        Item { height: 10 }
                                    }
                                }
                            }
                        }
                    }

                    // ── TAB 1: Hyprland ─────────────────────────────────────
                    CCScrollPane {
                        ColumnLayout {
                            Layout.fillWidth: true
                            Layout.margins: 14
                            spacing: 6

                            // ── Desktop icon layer ────────────────────────────────
                            CCSection { text: "Desktop Icons" }
                            CCToggle { label:"Show Icons";  value:Config.desktopVisible;   onToggled:function(v){ Config.desktopVisible=v } }
                            CCSlider { label:"Icon Size";  from:24; to:128; stepSize:4;
                                       value:Config.desktopIconSize;
                                       onMoved:function(v){ Config.desktopIconSize=v } }
                            CCSlider { label:"Label Size";   from:8;  to:20;  stepSize:1;
                                       value:Config.desktopLabelSize;
                                       onMoved:function(v){ Config.desktopLabelSize=v } }
                            CCSlider { label:"Label Radius"; from:0;  to:20;  stepSize:1;
                                       value:Config.desktopLabelRadius;
                                       onMoved:function(v){ Config.desktopLabelRadius=v } }

                            // ── Game-mode (mirrors the ALT+G hyprviz.lua keybind) ──
                            CCSection { text: "Game-Mode" }
                            CCToggle {
                                id: gameModeToggle
                                label: "Toggle game-mode"
                                value: ccWin._gameMode
                                onToggled: function(v) {
                                    ccWin._gameMode = v
                                    // Re-assert the external binding (the component
                                    // broke it with an imperative `value = !value`), so
                                    // later keybind/poll changes keep driving the pill.
                                    gameModeToggle.value = Qt.binding(function() { return ccWin._gameMode })
                                    // game-mode ON -> eye-candy disabled. Uses the same
                                    // hl.config() Lua API as the keybind via hyprctl eval
                                    // (this build rejects `hyprctl keyword`).
                                    const en = v ? "false" : "true"
                                    _gameModeProc.command = ["hyprctl", "eval",
                                        "hl.config({animations={enabled=" + en +
                                        "},decoration={blur={enabled=" + en +
                                        "},shadow={enabled=" + en + "}}})"]
                                    _gameModeProc.running = false
                                    _gameModeProc.running = true

                                    Quickshell.execDetached(["notify-send", "Game-mode", v ? "Activated" : "Deactivated", "-t", "2000"])
                                }
                            }

                            // Hyprland splash: one key of the hyprviz.lua misc block.
                            CCSection { text: "Hyprland splash" }
                            CCToggle {
                                id: splashToggle
                                label: "Disable splash"
                                value: ccWin._splashDisabled
                                onToggled: function(v) {
                                    ccWin._splashDisabled = v
                                    // Re-assert the binding the component broke with its
                                    // imperative write, so the reader keeps driving the pill.
                                    splashToggle.value = Qt.binding(function() { return ccWin._splashDisabled })
                                    const on = v ? "true" : "false"
                                    _splashFlagProc.command = ["bash", "-c",
                                        "f=\"$HOME/.config/hypr/hyprviz.lua\"; " +
                                        "[ -f \"$f\" ] || exit 1; " +
                                        // Anchor on the bare key, so the commented
                                        // "--disable_splash_rendering" variant is never hit.
                                        "if grep -qE '^[[:space:]]*disable_splash_rendering[[:space:]]*=' \"$f\"; then " +
                                        "sed -i 's/^\\([[:space:]]*disable_splash_rendering[[:space:]]*=[[:space:]]*\\)[A-Za-z]*/\\1" + on + "/' \"$f\"; " +
                                        "else " +
                                        "sed -i '/^[[:space:]]*misc[[:space:]]*=[[:space:]]*{/a\\        disable_splash_rendering = " + on + ",' \"$f\"; " +
                                        "fi; " +
                                        // Reload only once the file proves the new value.
                                        "grep -qE '^[[:space:]]*disable_splash_rendering[[:space:]]*=[[:space:]]*" + on + "[[:space:]]*,' \"$f\" && hyprctl reload"]
                                    _splashFlagProc.running = false
                                    _splashFlagProc.running = true
                                }
                            }
                            Text {
                                Layout.fillWidth: true
                                text: "Hyprland splash popup shown once at session startup."
                                color: Theme.cOnSurf; opacity: 0.55
                                font.family: Config.labelFont; font.pixelSize: 11
                                wrapMode: Text.WordWrap
                            }


                            // ── Layout switcher ───────────────────────────────────
                            CCSection { text: "Layout" }
                            Flow {
                                Layout.fillWidth: true
                                spacing: 6
                                Repeater {
                                    model: [
                                        { name: "Dwindle",   key: "dwindle"   },
                                        { name: "Master",    key: "master"    },
                                        { name: "Monocle",   key: "monocle"   },
                                        { name: "Scrolling", key: "scrolling" }
                                    ]
                                    delegate: CCPillBtn {
                                        required property var modelData
                                        text:   modelData.name
                                        active: ccWin._currentLayout === modelData.key
                                        onClicked: {
                                            ccWin._currentLayout = modelData.key
                                            _layoutProc.command = ["bash", "-c",
                                                // Persist to hyprviz.lua so the layout survives reload.
                                                // Anchor on ^<ws>layout so ONLY the general-layout key
                                                // is rewritten; without the anchor the pattern also
                                                // matches the tail of input.kb_layout and clobbers it.
                                                "f=\"$HOME/.config/hypr/hyprviz.lua\";" +
                                                "[ -f \"$f\" ] && sed -i" +
                                                "  's/^\\([[:space:]]*layout[[:space:]]*=[[:space:]]*\\)\"[^\"]*\"/\\1\"" + modelData.key + "\"/' \"$f\";" +
                                                // Apply immediately at runtime and reload so the
                                                // persisted value in hyprviz.lua takes effect
                                                "hyprctl keyword general:layout \"" + modelData.key + "\" 2>/dev/null;" +
                                                "hyprctl reload"
                                            ]
                                            _layoutProc.running = true
                                        }
                                    }
                                }
                            }
                            Process {
                                id: _layoutProc
                                running: false
                                onExited: {
                                    running = false
                                    // Re-read live layout after applying so highlight
                                    // always reflects actual Hyprland state
                                    _layoutReader.running = true
                                }
                            }
                            Process {
                                id: _layoutReader
                                command: ["bash", "-c",
                                    "hyprctl getoption general:layout 2>/dev/null | awk '/^str:/{print $2}'"]
                                running: false
                                property string _buf: ""
                                onRunningChanged: if (running) _buf = ""
                                stdout: SplitParser {
                                    splitMarker: "\n"
                                    onRead: function(l) {
                                        const t = l.trim()
                                        if (t) _layoutReader._buf = t
                                    }
                                }
                                onExited: {
                                    const v = _layoutReader._buf.trim().toLowerCase()
                                    if (v) ccWin._currentLayout = v
                                }
                            }

                            CCSection { text: "Color picker & X-Ray" }
                            
                            CCPillBtn { text: "󰈊  Hyprpicker"; onClicked: _picker.running = true }
                            Process { id: _picker; command: ["hyprpicker"]; running: false }

                            // ── X-Ray toggle ──────────────────────────────────────
                            CCToggle {
                                id: xrayToggle; label: "X-Ray"; value: ccWin._xrayOn
                                onToggled: function(v) {
                                    _xrayToggleProc.command = [scriptDir + "/hyprland-xray.sh", "toggle"]
                                    _xrayToggleProc.running = true
                                }
                            }
                            Process {
                                id: _xrayToggleProc
                                running: false
                                onExited: { _xrayStatusReader.running = true }
                            }
                            
                            CCSection { text: "Opacity & Blur" }

                            // ── Opacity slider ───────────────────────────────────
                            CCSlider {
                                label: "Opacity"
                                from: 0.0; to: 0.95; stepSize: 0.05; decimals: 2
                                value: ccWin.hyprOpacVal
                                onMoved: function(v) {
                                    ccWin._hyprOpacSlider = v
                                    ccWin._writeHyprState("opacity", v.toFixed(2))
                                    _opacSet.command = [scriptDir + "/hyprland-opacity-set.sh", v.toFixed(2)]
                                    _opacSet.running = true
                                }
                            }
                            Process { id: _opacSet; running: false }

                            // ── Blur Size slider ─────────────────────────────────
                            CCSlider {
                                label: "Blur Size"
                                from: 0; to: 20; stepSize: 1; decimals: 0
                                value: ccWin.hyprBlurSzVal
                                onMoved: function(v) {
                                    ccWin._hyprBlurSzSlider = v
                                    ccWin._writeHyprState("blur_size", Math.round(v).toString())
                                    _blurSizeSet.command = [scriptDir + "/hyprland-blur-size-set.sh", Math.round(v).toString()]
                                    _blurSizeSet.running = true
                                }
                            }
                            Process { id: _blurSizeSet; running: false }

                            // ── Blur Passes slider ───────────────────────────────
                            CCSlider {
                                label: "Blur Passes"
                                from: 0; to: 10; stepSize: 1; decimals: 0
                                value: ccWin.hyprBlurPsVal
                                onMoved: function(v) {
                                    ccWin._hyprBlurPsSlider = v
                                    ccWin._writeHyprState("blur_passes", Math.round(v).toString())
                                    _blurPassesSet.command = [scriptDir + "/hyprland-blur-passes-set.sh", Math.round(v).toString()]
                                    _blurPassesSet.running = true
                                }
                            }
                            Process { id: _blurPassesSet; running: false }

                            // ── Gaps & Border ─────────────────────────────────────
                            CCSection { text: "Gaps & Border" }

                            // Inner Gaps slider
                            CCSlider {
                                label: "Inner Gaps"
                                from: 0; to: 60; stepSize: 1; decimals: 0
                                value: ccWin.hyprGapsInVal
                                onMoved: function(v) {
                                    ccWin._hyprGapsInSlider = v
                                    ccWin._writeHyprState("gaps_in", Math.round(v).toString())
                                    _gapsInnerSet.command = [scriptDir + "/hyprland-gaps-inner-set.sh", Math.round(v).toString()]
                                    _gapsInnerSet.running = true
                                }
                            }
                            Process { id: _gapsInnerSet; running: false; onExited: { running = false; _hyprlandValReader.running = true } }

                            // Outer Gaps slider
                            CCSlider {
                                label: "Outer Gaps"
                                from: 0; to: 80; stepSize: 1; decimals: 0
                                value: ccWin.hyprGapsOutVal
                                onMoved: function(v) {
                                    ccWin._hyprGapsOutSlider = v
                                    ccWin._writeHyprState("gaps_out", Math.round(v).toString())
                                    _gapsOuterSet.command = [scriptDir + "/hyprland-gaps-outer-set.sh", Math.round(v).toString()]
                                    _gapsOuterSet.running = true
                                }
                            }
                            Process { id: _gapsOuterSet; running: false; onExited: { running = false; _hyprlandValReader.running = true } }

                            // Border Width slider
                            CCSlider {
                                label: "Border W"
                                from: 0; to: 10; stepSize: 1; decimals: 0
                                value: ccWin.hyprBorderWVal
                                onMoved: function(v) {
                                    ccWin._hyprBorderWSlider = v
                                    ccWin._writeHyprState("border_size", Math.round(v).toString())
                                    _borderWSet.command = [scriptDir + "/hyprland-border-width-set.sh", Math.round(v).toString()]
                                    _borderWSet.running = true
                                }
                            }
                            Process { id: _borderWSet; running: false; onExited: { running = false; _hyprlandValReader.running = true } }

                            // Border Radius (Rounding) slider
                            CCSlider {
                                label: "Border R"
                                from: 0; to: 20; stepSize: 1; decimals: 0
                                value: ccWin.hyprBorderRVal
                                onMoved: function(v) {
                                    ccWin._hyprBorderRSlider = v
                                    ccWin._writeHyprState("rounding", Math.round(v).toString())
                                    _borderRSet.command = [scriptDir + "/hyprland-border-radius-set.sh", Math.round(v).toString()]
                                    _borderRSet.running = true
                                }
                            }
                            Process { id: _borderRSet; running: false; onExited: { running = false; _hyprlandValReader.running = true } }

                            CCSection { text: "Gap Presets" }
                            Flow { Layout.fillWidth: true; spacing: 5
                                Repeater {
                                    model: ["minimal", "balanced", "spacious", "zero"]
                                    delegate: CCPillBtn {
                                        required property string modelData
                                        text: modelData.charAt(0).toUpperCase() + modelData.slice(1)
                                        onClicked: {
                                            _gapProc.command = ["bash", "-c",
                                                "$HOME/.config/hyprcandy/hooks/hyprland_gap_presets.sh " + modelData]
                                            _gapProc.running = true
                                        }
                                    }
                                }
                            }
                            Process { id: _gapProc; running: false }

                            // ── Border Colors ──────────────────────────────────────
                            CCSection { text: "Border Colors" }
                            Text {
                                Layout.fillWidth: true
                                text: "Matugen: follows matugen themes  •  Pywal: follows wal palette"
                                color: Theme.cOnSurf
            			opacity: 0.65
                                font.family: Config.labelFont; font.pixelSize: 11
                                wrapMode: Text.Wrap
                            }

                            // ── Active Border ────────────────────────────────────────
                            RowLayout {
                                Layout.fillWidth: true; spacing: 8
                                Text {
                                    text: "Active"
                                    color: Theme.cOnSurf
                                    font.family: Config.labelFont; font.pixelSize: 13
                                    Layout.preferredWidth: 100
                                }
                                // Three-button mode selector: Custom | Matugen | Pywal
                                Rectangle {
                                    Layout.preferredWidth: 144; height: 28; radius: 9
                                    color: Qt.rgba(Theme.cInversePrimary.r, Theme.cInversePrimary.g, Theme.cInversePrimary.b, 0.55)
                                    border.width: 1
                                    border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.18)
                                    Row {
                                        anchors.fill: parent; anchors.margins: 2; spacing: 2
                                        Repeater {
                                            model: ["matugen", "pywal"]
                                            delegate: Rectangle {
                                                required property string modelData
                                                property bool _sel: ccWin._activeBorderMode === modelData
                                                width: (parent.width - 4) / 2; height: parent.height; radius: 7
                                                color: _sel ? Qt.rgba(Theme.cSurfaceTint.r, Theme.cSurfaceTint.g, 
                                                                      Theme.cSurfaceTint.b, 0.8) 
                                                	    : "transparent"
                                                border.width: _sel ? 1 : 0
                                                border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.45)
                                                Text {
                                                    anchors.centerIn: parent
                                                    text: modelData.charAt(0).toUpperCase() + modelData.slice(1)
                                                    color: _sel ? Theme.cOnSecondary : Theme.cPrimary
                                                    font.family: Config.labelFont; font.pixelSize: 12
                                                    font.weight: _sel ? 600 : 400
                                                }
                                                MouseArea {
                                                    anchors.fill: parent; cursorShape: Qt.PointingHandCursor
                                                    onClicked: {
                                                        ccWin._activeBorderMode = modelData
                                                        ccBorderColorSettings.activeBorderMode = modelData
                                                        if (modelData === "matugen") {
                                                            _activeBorderApply.command = [scriptDir + "/hyprland-border-active-set.sh", ccWin._activeBorderVar]
                                                            _activeBorderApply.running = true
                                                        } else if (modelData === "pywal") {
                                                            _activeBorderApply.command = [scriptDir + "/hyprland-border-active-set.sh", ccWin._activeBorderPywalVar]
                                                            _activeBorderApply.running = true
                                                        }
                                                    }
                                                }
                                                Behavior on color { ColorAnimation { duration: 120 } }
                                            }
                                        }
                                    }
                                }
                            }

                            // Active border content area — switches based on mode
                            Item {
                                Layout.fillWidth: true
                                implicitHeight: ccWin._activeBorderMode === "matugen"
                                    ? (_activeMatugenLoader.item ? _activeMatugenLoader.item.height : 0)
                                    : (_activePywalLoader.item ? _activePywalLoader.item.height : 0)

                                // Matugen color swatches
                                Loader {
                                    id: _activeMatugenLoader
                                    anchors { left: parent.left; right: parent.right; top: parent.top }
                                    active: ccWin._activeBorderMode === "matugen"
                                    sourceComponent: ColumnLayout {
                                        spacing: 4
                                        //Text {
                                            //text: "  Matugen color:"
                                            //color: Theme.cOnSurfVar
                                            //font.family: Config.labelFont; font.pixelSize: 11
                                        //}
                                        Flow {
                                            Layout.fillWidth: true; spacing: 5
                                            Repeater {
                                                model: ccWin._matugenBorderVars
                                                delegate: Item {
                                                    required property var modelData
                                                    width: 28; height: 28
                                                    Rectangle {
                                                        anchors.fill: parent; radius: 6
                                                        color: ccWin._cavaThemeColorLocal(modelData.var)
                                                        border.width: ccWin._activeBorderVar === modelData.var ? 2 : 1
                                                        border.color: ccWin._activeBorderVar === modelData.var
                                                            ? Theme.cPrimary
                                                            : Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.25)
                                                        MouseArea {
                                                            id: _matAHover
                                                            onEntered: BarTipState.show(modelData.var, parent, 0, 10)
                                                            onExited: BarTipState.hide(parent)
                                                            anchors.fill: parent; cursorShape: Qt.PointingHandCursor
                                                            hoverEnabled: true
                                                            onClicked: {
                                                                ccWin._activeBorderVar = modelData.var
                                                                ccBorderColorSettings.activeBorderVar = modelData.var
                                                                _activeBorderApply.command = [scriptDir + "/hyprland-border-active-set.sh", modelData.var]
                                                                _activeBorderApply.running = true
                                                            }
                                                        }
                                                        Behavior on border.width { NumberAnimation { duration: 100 } }
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }

                                // Pywal color swatches
                                Loader {
                                    id: _activePywalLoader
                                    anchors { left: parent.left; right: parent.right; top: parent.top }
                                    active: ccWin._activeBorderMode === "pywal"
                                    sourceComponent: ColumnLayout {
                                        spacing: 4
                                        //Text {
                                            //text: "  Pywal color:"
                                            //color: Theme.cOnSurfVar
                                            //font.family: Config.labelFont; font.pixelSize: 11
                                        //}
                                        Flow {
                                            Layout.fillWidth: true; spacing: 5
                                            Repeater {
                                                model: ccWin._pywalBorderVars
                                                delegate: Item {
                                                    required property var modelData
                                                    width: 28; height: 28
                                                    Rectangle {
                                                        anchors.fill: parent; radius: 6
                                                        color: ccWin._resolvePywalColor(modelData.var)
                                                        border.width: ccWin._activeBorderPywalVar === modelData.var ? 2 : 1
                                                        border.color: ccWin._activeBorderPywalVar === modelData.var
                                                            ? Theme.cPrimary
                                                            : Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.25)
                                                        MouseArea {
                                                            id: _pywalAHover
                                                            onEntered: BarTipState.show(modelData.var, parent, 0, 10)
                                                            onExited: BarTipState.hide(parent)
                                                            anchors.fill: parent; cursorShape: Qt.PointingHandCursor
                                                            hoverEnabled: true
                                                            onClicked: {
                                                                ccWin._activeBorderPywalVar = modelData.var
                                                                ccBorderColorSettings.activeBorderPywalVar = modelData.var
                                                                _activeBorderApply.command = [scriptDir + "/hyprland-border-active-set.sh", modelData.var]
                                                                _activeBorderApply.running = true
                                                            }
                                                        }
                                                        Behavior on border.width { NumberAnimation { duration: 100 } }
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }

                            }
                            Process { id: _activeBorderWrite; running: false; onExited: running = false }
                            Process { id: _activeBorderApply; running: false; onExited: running = false }

                            Item { height: 8 }

                            // ── Inactive Border ─────────────────────────────────────
                            RowLayout {
                                Layout.fillWidth: true; spacing: 8
                                Text {
                                    text: "Inactive"
                                    color: Theme.cOnSurf
                                    font.family: Config.labelFont; font.pixelSize: 13
                                    Layout.preferredWidth: 100
                                }
                                // Three-button mode selector: Custom | Matugen | Pywal
                                Rectangle {
                                    Layout.preferredWidth: 144; height: 28; radius: 9
                                    color: Qt.rgba(Theme.cInversePrimary.r, Theme.cInversePrimary.g, Theme.cInversePrimary.b, 0.55)
                                    border.width: 1
                                    border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.18)
                                    Row {
                                        anchors.fill: parent; anchors.margins: 2; spacing: 2
                                        Repeater {
                                            model: ["matugen", "pywal"]
                                            delegate: Rectangle {
                                                required property string modelData
                                                property bool _sel: ccWin._inactiveBorderMode === modelData
                                                width: (parent.width - 4) / 2; height: parent.height; radius: 7
                                                color: _sel ? Qt.rgba(Theme.cSurfaceTint.r, Theme.cSurfaceTint.g, 
                                                                      Theme.cSurfaceTint.b, 0.8) 
                                                	    : "transparent"
                                                border.width: _sel ? 1 : 0
                                                border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.45)
                                                Text {
                                                    anchors.centerIn: parent
                                                    text: modelData.charAt(0).toUpperCase() + modelData.slice(1)
                                                    color: _sel ? Theme.cOnSecondary : Theme.cPrimary
                                                    font.family: Config.labelFont; font.pixelSize: 12
                                                    font.weight: _sel ? 600 : 400
                                                }
                                                MouseArea {
                                                    anchors.fill: parent; cursorShape: Qt.PointingHandCursor
                                                    onClicked: {
                                                        ccWin._inactiveBorderMode = modelData
                                                        ccBorderColorSettings.inactiveBorderMode = modelData
                                                        if (modelData === "matugen") {
                                                            _inactiveBorderApply.command = [scriptDir + "/hyprland-border-inactive-set.sh", ccWin._inactiveBorderVar]
                                                            _inactiveBorderApply.running = true
                                                        } else if (modelData === "pywal") {
                                                            _inactiveBorderApply.command = [scriptDir + "/hyprland-border-inactive-set.sh", ccWin._inactiveBorderPywalVar]
                                                            _inactiveBorderApply.running = true
                                                        }
                                                    }
                                                }
                                                Behavior on color { ColorAnimation { duration: 120 } }
                                            }
                                        }
                                    }
                                }
                            }

                            // Inactive border content area
                            Item {
                                Layout.fillWidth: true
                                implicitHeight: ccWin._inactiveBorderMode === "matugen"
                                    ? (_inactiveMatugenLoader.item ? _inactiveMatugenLoader.item.height : 0)
                                    : (_inactivePywalLoader.item ? _inactivePywalLoader.item.height : 0)

                                // Matugen color swatches
                                Loader {
                                    id: _inactiveMatugenLoader
                                    anchors { left: parent.left; right: parent.right; top: parent.top }
                                    active: ccWin._inactiveBorderMode === "matugen"
                                    sourceComponent: ColumnLayout {
                                        spacing: 4
                                        //Text {
                                            //text: "  Matugen color:"
                                            //color: Theme.cOnSurfVar
                                            //font.family: Config.labelFont; font.pixelSize: 11
                                        //}
                                        Flow {
                                            Layout.fillWidth: true; spacing: 5
                                            Repeater {
                                                model: ccWin._matugenBorderVars
                                                delegate: Item {
                                                    required property var modelData
                                                    width: 28; height: 28
                                                    Rectangle {
                                                        anchors.fill: parent; radius: 6
                                                        color: ccWin._cavaThemeColorLocal(modelData.var)
                                                        border.width: ccWin._inactiveBorderVar === modelData.var ? 2 : 1
                                                        border.color: ccWin._inactiveBorderVar === modelData.var
                                                            ? Theme.cPrimary
                                                            : Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.25)
                                                        MouseArea {
                                                            id: _matIHover
                                                            onEntered: BarTipState.show(modelData.var, parent, 0, 10)
                                                            onExited: BarTipState.hide(parent)
                                                            anchors.fill: parent; cursorShape: Qt.PointingHandCursor
                                                            hoverEnabled: true
                                                            onClicked: {
                                                                ccWin._inactiveBorderVar = modelData.var
                                                                ccBorderColorSettings.inactiveBorderVar = modelData.var
                                                                _inactiveBorderApply.command = [scriptDir + "/hyprland-border-inactive-set.sh", modelData.var]
                                                                _inactiveBorderApply.running = true
                                                            }
                                                        }
                                                        Behavior on border.width { NumberAnimation { duration: 100 } }
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }

                                // Pywal color swatches
                                Loader {
                                    id: _inactivePywalLoader
                                    anchors { left: parent.left; right: parent.right; top: parent.top }
                                    active: ccWin._inactiveBorderMode === "pywal"
                                    sourceComponent: ColumnLayout {
                                        spacing: 4
                                        //Text {
                                            //text: "  Pywal color:"
                                            //color: Theme.cOnSurfVar
                                            //font.family: Config.labelFont; font.pixelSize: 11
                                        //}
                                        Flow {
                                            Layout.fillWidth: true; spacing: 5
                                            Repeater {
                                                model: ccWin._pywalBorderVars
                                                delegate: Item {
                                                    required property var modelData
                                                    width: 28; height: 28
                                                    Rectangle {
                                                        anchors.fill: parent; radius: 6
                                                        color: ccWin._resolvePywalColor(modelData.var)
                                                        border.width: ccWin._inactiveBorderPywalVar === modelData.var ? 2 : 1
                                                        border.color: ccWin._inactiveBorderPywalVar === modelData.var
                                                            ? Theme.cPrimary
                                                            : Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.25)
                                                        MouseArea {
                                                            id: _pywalIHover
                                                            onEntered: BarTipState.show(modelData.var, parent, 0, 10)
                                                            onExited: BarTipState.hide(parent)
                                                            anchors.fill: parent; cursorShape: Qt.PointingHandCursor
                                                            hoverEnabled: true
                                                            onClicked: {
                                                                ccWin._inactiveBorderPywalVar = modelData.var
                                                                ccBorderColorSettings.inactiveBorderPywalVar = modelData.var
                                                                _inactiveBorderApply.command = [scriptDir + "/hyprland-border-inactive-set.sh", modelData.var]
                                                                _inactiveBorderApply.running = true
                                                            }
                                                        }
                                                        Behavior on border.width { NumberAnimation { duration: 100 } }
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }

                            }
                            Process { id: _inactiveBorderWrite; running: false; onExited: running = false }
                            Process { id: _inactiveBorderApply; running: false; onExited: running = false }
                            Item { height: 10 }
                        }
                    }

                    // ── TAB 2: Themes ────────────────────────────────────────
                    CCScrollPane {
                        ColumnLayout {
                            id: _themeTab
                            Layout.fillWidth: true
                            Layout.margins: 14
                            spacing: 6
                            // Seed the Settings sliders from the hook on each CC open.
                            Component.onCompleted: _matugenValReader.running = true

                            // Cancel-and-restart theme application: launch detached so a new
                            // click never queues behind the previous ~40s run — the integration
                            // script kills the in-flight tree (pgid file) before starting anew.
                            // The QML Process only tracks the short launcher, so a stale exit
                            // signal from a cancelled launch can never kill the new run.
                            function applyThemeScheme(scheme) {
                                ccThemeSettings.currentTheme = scheme
                                _themeProc.command = ["bash", "-c",
                                    "setsid bash " + JSON.stringify(scriptDir + "/theme-set.sh")
                                        + " " + JSON.stringify(scheme) + " >/dev/null 2>&1 &"]
                                if (_themeProc.running) _themeProc.running = false
                                _themeProc.running = true
                            }

                            // ── Color Generation toggle ────────────────────────────
                            CCSection { text: "󰔎 Color Generation" }
                            RowLayout {
                                Layout.fillWidth: true; spacing: 8

                                Text {
                                    text: "Apply matugen color palette from themes listed below?"
                                    color: Theme.cOnSurf
                                    font.family: Config.labelFont
                                    font.pixelSize: 13
                                    Layout.fillWidth: true
                                    Layout.alignment: Qt.AlignVCenter
                                }

                                // Pill toggle — mirrors CCPillBtn styling with active/idle states
                                Rectangle {
                                    id: _colorRegenPill
                                    implicitWidth: _colorRegenLabel.implicitWidth + 28
                                    implicitHeight: 28; radius: 9
                                    Layout.alignment: Qt.AlignVCenter

                                    property bool regenEnabled: ccColorRegenSettings.colorRegenEnabled

                                    color: regenEnabled
                                        ? Qt.rgba(Theme.cSurfaceTint.r, Theme.cSurfaceTint.g,
                                                  Theme.cSurfaceTint.b, 0.8)
                                        : (_colorRegenMA.containsMouse
                                            ? Qt.rgba(Theme.cSurfaceTint.r, Theme.cSurfaceTint.g, Theme.cSurfaceTint.b, 0.55)
                                            : Qt.rgba(Theme.cOnSecondary.r, Theme.cOnSecondary.g, Theme.cOnSecondary.b, 0.16))
                                    border.width: 1
                                    border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g,
                                                          Theme.cPrimary.b, regenEnabled ? 0.55 : 0.2)
                                    Behavior on color     { ColorAnimation { duration: 120 } }
                                    Behavior on border.color { ColorAnimation { duration: 120 } }

                                    Text {
                                        id: _colorRegenLabel
                                        anchors.centerIn: parent
                                        text: _colorRegenPill.regenEnabled ? " ON " : " OFF"
                                        color: _colorRegenPill.regenEnabled ? Theme.cOnSecondary : 
                                            (_colorRegenMA.containsMouse ? Theme.cOnSecondary : Theme.cPrimary)
                                        font.family: Config.labelFont
                                        font.pixelSize: 12
                                    }

                                    MouseArea {
                                        id: _colorRegenMA
                                        anchors.fill: parent
                                        hoverEnabled: true
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: {
                                            const nowEnabled = !_colorRegenPill.regenEnabled
                                            _colorRegenPill.regenEnabled = nowEnabled
                                            ccColorRegenSettings.colorRegenEnabled = nowEnabled
                                            // sed: comment/uncomment pywal + matugen lines (30-31) in the hook
                                            _colorRegenSedProc.command = [
                                                "bash", "-c",
                                                nowEnabled
                                                    ? 'f="$HOME/.config/hyprcandy/hooks/wallpaper_integration.sh"; ' +
                                                      'sed -i \'78s/^#[[:space:]]*//' + "'" + ' "$f"'
                                                    : 'f="$HOME/.config/hyprcandy/hooks/wallpaper_integration.sh"; ' +
                                                      'sed -i \'78s/^\\([^#]\\)/# \\1/' + "'" + ' "$f"'
                                            ]
                                            _colorRegenSedProc._runAfter = nowEnabled
                                            _colorRegenSedProc.running = true
                                        }
                                    }
                                }
                            }
                            
                            // Hint text — only visible when color generation is on
                            Text {
                                Layout.fillWidth: true
                                Layout.topMargin: 2
                                visible: _colorRegenPill.regenEnabled
                                text: " All color palette engines will be reloaded on all theme and background changes"
			 	color: Theme.cOnSurf
				opacity: 0.65
                                font.family: Config.labelFont
                                font.pixelSize: 11
                                wrapMode: Text.Wrap
                            }

                            // Hint text — only visible when color generation is off
                            Text {
                                Layout.fillWidth: true
                                Layout.topMargin: 2
                                visible: !_colorRegenPill.regenEnabled
                                text: " Only wallust and pywal accent colors will be reloaded - matugen is disabled"
			 	color: Theme.cOnSurf
				opacity: 0.65
                                font.family: Config.labelFont
                                font.pixelSize: 11
                                wrapMode: Text.Wrap
                            }

                            // sed writer — patches lines 30-31 of wallpaper_integration.sh
                            // _runAfter: set true by the click handler when enabling, so onExited
                            // chains into the integration script only after the uncomment lands.
                            Process {
                                id: _colorRegenSedProc
                                running: false
                                property bool _runAfter: false
                                onExited: {
                                    running = false
                                    if (_runAfter) {
                                        _runAfter = false
                                        _colorRegenRunProc.running = true
                                    }
                                }
                            }
                            // Runs the full integration script when re-enabling (live color refresh)
                            Process {
                                id: _colorRegenRunProc
                                command: [Quickshell.env("HOME") + "/.config/hyprcandy/hooks/wallpaper_integration.sh"]
                                running: false
                                onExited: running = false
                            }

                            // ── Light Mode button alone at top ─────────────────────────────────
                            CCSection { text: "Light Mode" }
                            RowLayout { Layout.fillWidth:true; spacing:5
                                CCPillBtn {
                                    text:"☀ Light"
                                    active: ccThemeSettings.currentTheme === "light"
                                    onClicked: _themeTab.applyThemeScheme("light")
                                }
                            }

                            // ── Dark Mode Schemes ───────────────────────────────────────────────
                            CCSection { text: "Dark Mode Schemes" }
                            Flow { Layout.fillWidth: true; spacing: 5
                                Repeater {
                                    model: [
                                        {name:"Fidelity",   scheme:"scheme-fidelity"},
                                        {name:"Monochrome", scheme:"scheme-monochrome"},
                                        {name:"Content",    scheme:"scheme-content"},
                                        {name:"Expressive", scheme:"scheme-expressive"},
                                        {name:"Neutral",    scheme:"scheme-neutral"},
                                        {name:"Rainbow",    scheme:"scheme-rainbow"},
                                        {name:"Tonal-spot", scheme:"scheme-tonal-spot"},
                                        {name:"Fruit",      scheme:"scheme-fruit-salad"},
                                        {name:"Vibrant",    scheme:"scheme-vibrant"}
                                    ]
                                    delegate: CCPillBtn {
                                        required property var modelData
                                        text: modelData.name
                                        active: ccThemeSettings.currentTheme === modelData.scheme
                                        onClicked: _themeTab.applyThemeScheme(modelData.scheme)
                                    }
                                }
                            }
                            // Re-read matugen-state shortly after launch to catch any
                            // discrepancy between what we set and what the script actually
                            // wrote. The QML Process exits right after spawning the detached
                            // launcher, so the read is delayed until theme-set.sh has landed
                            // the state file (it writes it before the long integration run).
                            Process {
                                id: _themeProc
                                running: false
                                onExited: { running = false; _themeReadDelay.restart() }
                            }
                            Timer {
                                id: _themeReadDelay
                                interval: 500
                                onTriggered: _themeRead.running = true
                            }
                            Process {
                                id: _themeRead
                                command: ["bash", "-c", "cat \"$HOME/.config/hyprcandy/matugen-state\" 2>/dev/null || echo scheme-content"]
                                running: false
                                stdout: SplitParser {
                                    splitMarker: "\n"
                                    onRead: function(l) {
                                        const v = l.trim()
                                        if (v) ccThemeSettings.currentTheme = v
                                    }
                                }
                            }
                            
                            // ── Smart Mode button alone at top ─────────────────────────────────
                            CCSection { text: "Adaptive" }
                            Text {
                                Layout.fillWidth: true
                                text: "Matugen automatically determines which scheme and mode to apply based on the wallpaper"
			 	color: Theme.cOnSurf
				opacity: 0.85
                                font.family: Config.labelFont; font.pixelSize: 11
                                wrapMode: Text.Wrap
                            }
                            RowLayout { Layout.fillWidth:true; spacing:5
                                CCPillBtn {
                                    text:" Smart"
                                    active: ccThemeSettings.currentTheme === "scheme-smart"
                                    onClicked: _themeTab.applyThemeScheme("scheme-smart")
                                }
                            }

                            // ── Settings: matugen contrast / lightness ──────────────
                            // Apply rewrites the two flags on the `matugen image`
                            // line of wallpaper_integration.sh (scoped so the wal
                            // line's own --contrast is untouched), then runs the
                            // hook to regenerate the palette live.
                            CCSection {
                                text: "Settings"
                                actionText: "✔ Apply"
                                onActionClicked: {
                                    const c = _contrastSlider.value.toFixed(2)
                                    const l = _lightnessSlider.value.toFixed(2)
                                    // No backreferences in the replacement (a bare
                                    // \1 before a digit reads as \10); rewrite the
                                    // whole flag token instead.
                                    _themeSettingsSedProc.command = [
                                        "sed", "-i", "-E",
                                        "/matugen image/ { s/--contrast -?[0-9.]+/--contrast " + c
                                            + "/; s/--lightness-dark -?[0-9.]+/--lightness-dark " + l + "/; }",
                                        Quickshell.env("HOME") + "/.config/hyprcandy/hooks/wallpaper_integration.sh"
                                    ]
                                    _themeSettingsSedProc.running = false
                                    _themeSettingsSedProc.running = true
                                }
                            }
                            Text {
                                Layout.fillWidth: true
                                Layout.topMargin: 2
                                text: "Tune the matugen palette generator"
                                color: Theme.cOnSurf
                                opacity: 0.65
                                font.family: Config.labelFont
                                font.pixelSize: 11
                                wrapMode: Text.Wrap
                            }
                            CCSlider {
                                id: _contrastSlider
                                label: "Contrast"
                                from: -1; to: 1; stepSize: 0.01; decimals: 2
                                value: 0.15
                            }
                            CCSlider {
                                id: _lightnessSlider
                                label: "Lightness"
                                from: -1; to: 1; stepSize: 0.01; decimals: 2
                                value: -0.1
                            }

                            // Seed the sliders from the hook's current matugen values.
                            Process {
                                id: _matugenValReader
                                running: false
                                command: ["bash", "-c",
                                    'f="$HOME/.config/hyprcandy/hooks/wallpaper_integration.sh"; ' +
                                    'line=$(sed -n "/matugen image/p" "$f" | head -n1); ' +
                                    'c=$(printf "%s" "$line" | grep -oP "(?<=--contrast )-?[0-9.]+"); ' +
                                    'l=$(printf "%s" "$line" | grep -oP "(?<=--lightness-dark )-?[0-9.]+"); ' +
                                    'if [ -z "$c" ]; then c=0.15; fi; if [ -z "$l" ]; then l=-0.1; fi; ' +
                                    'echo "CONTRAST $c"; echo "LIGHTNESS $l"']
                                stdout: SplitParser {
                                    splitMarker: "\n"
                                    onRead: function(line) {
                                        const t = line.trim().split(/\s+/)
                                        if (t.length < 2) return
                                        const v = parseFloat(t[1])
                                        if (isNaN(v)) return
                                        const cl = Math.max(-1, Math.min(1, v))
                                        if (t[0] === "CONTRAST") _contrastSlider.value = cl
                                        else if (t[0] === "LIGHTNESS") _lightnessSlider.value = cl
                                    }
                                }
                            }
                            // sed writer -> chain into a live palette regeneration,
                            // then re-read so the sliders reflect what landed.
                            Process {
                                id: _themeSettingsSedProc
                                running: false
                                onExited: { running = false; _themeSettingsRunProc.running = true }
                            }
                            Process {
                                id: _themeSettingsRunProc
                                command: [Quickshell.env("HOME") + "/.config/hyprcandy/hooks/wallpaper_integration.sh"]
                                running: false
                                onExited: { running = false; _matugenValReader.running = true }
                            }

                            Item { height:10 }
                        }
                    }

                    // ── TAB 3: Dock (hyprcandy-dock) ─────────────────────────
                    // Display tab: nwg-displays-style monitor management.
                    // Drag rects on the canvas to arrange; edit fields on the right;
                    // Apply regenerates ~/.config/hypr/monitors.lua + hyprctl reload.
                    Item {
                        id: dispTab
                        // Working copy of the currently selected monitor (dummy-safe
                        // before the first hyprctl read lands, so bindings never throw).
                        readonly property var sel: (DisplayState.draft.length > DisplayState.selected
                                && DisplayState.selected >= 0)
                            ? DisplayState.draft[DisplayState.selected]
                            : ({ name: "—", mode: "preferred", modes: [], x: 0, y: 0,
                                 w: 0, h: 0, scale: 1, transform: 0, mirror: "",
                                 bitdepth: 8, cm: "srgb", vrr: 0,
                                 sdrbrightness: 1, sdrsaturation: 1,
                                 disabled: false, dpms: true })

                        Component.onCompleted: {
                            DisplayState.refresh()
                            DisplayState.refreshProfiles()
                        }

                        ColumnLayout {
                            anchors.fill: parent
                            anchors.margins: 14
                            spacing: 8

                            // ── Header: title + actions ──────────────────────
                            RowLayout {
                                Layout.fillWidth: true
                                spacing: 8
                                Text {
                                    text: "󰍹 Displays"
                                    color: Theme.cOnSurf
                                    font.family: Config.labelFont; font.pixelSize: 15; font.weight: Font.Bold
                                }
                                Item { Layout.fillWidth: true }
                                CCPillBtn { text: "⟳ Refresh"; onClicked: DisplayState.refresh() }
                                CCPillBtn { text: "↺ Reset"; active: DisplayState.dirty; onClicked: DisplayState.reset() }
                                CCPillBtn { text: "✔ Apply"; active: DisplayState.dirty; onClicked: DisplayState.apply() }
                            }
                            Text {
                                Layout.fillWidth: true
                                text: DisplayState.statusText + (DisplayState.dirty ? "   •   unsaved changes" : "")
                                color: DisplayState.dirty ? Theme.cTertiary : Theme.cPrimary
                                opacity: 0.7
                                font.family: Config.labelFont; font.pixelSize: 11
                            }

                            ColumnLayout {
                                Layout.fillWidth: true
                                Layout.fillHeight: true
                                spacing: 12

                                // ── Top: draggable layout canvas ─────────────
                                Rectangle {
                                    id: dispCanvas
                                    Layout.fillWidth: true
                                    Layout.preferredHeight: 220
                                    radius: 12
                                    color: Qt.rgba(Theme.cScrim.r, Theme.cScrim.g, Theme.cScrim.b, 0.25)
                                    border.width: 1
                                    border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.25)
                                    clip: true

                                    property var dm: DisplayState.draft
                                    property real worldMinX: dm.length ? Math.min.apply(null, dm.map(function (m) { return m.x; })) : 0
                                    property real worldMinY: dm.length ? Math.min.apply(null, dm.map(function (m) { return m.y; })) : 0
                                    property real worldMaxX: dm.length ? Math.max.apply(null, dm.map(function (m) { return m.x + m.w; })) : 1
                                    property real worldMaxY: dm.length ? Math.max.apply(null, dm.map(function (m) { return m.y + m.h; })) : 1
                                    property real worldW: Math.max(1, worldMaxX - worldMinX)
                                    property real worldH: Math.max(1, worldMaxY - worldMinY)
                                    property real fitScale: Math.min((width - 48) / worldW, (height - 70) / worldH)
                                    property real userScale: -1
                                    property real viewScale: userScale > 0 ? userScale : fitScale
                                    property real offX: (width - worldW * viewScale) / 2
                                    property real offY: (height - worldH * viewScale) / 2

                                    function zoom(factor) { userScale = Math.max(0.02, Math.min(2.0, viewScale * factor)) }

                                    // Background: wheel-to-zoom (delegates add their own).
                                    MouseArea {
                                        anchors.fill: parent
                                        acceptedButtons: Qt.NoButton
                                        onWheel: function (e) { dispCanvas.zoom(e.angleDelta.y > 0 ? 1.15 : 0.87) }
                                    }

                                    Repeater {
                                        model: dispCanvas.dm
                                        delegate: Rectangle {
                                            id: monRect
                                            required property var modelData
                                            required property int index
                                            property real dragDx: 0
                                            property real dragDy: 0
                                            property bool isSel: index === DisplayState.selected

                                            x: (modelData.x - dispCanvas.worldMinX) * dispCanvas.viewScale + dispCanvas.offX + dragDx
                                            y: (modelData.y - dispCanvas.worldMinY) * dispCanvas.viewScale + dispCanvas.offY + dragDy
                                            width: Math.max(30, modelData.w * dispCanvas.viewScale)
                                            height: Math.max(20, modelData.h * dispCanvas.viewScale)
                                            radius: 4
                                            color: isSel
                                                ? Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.22)
                                                : Qt.rgba(Theme.cOnSecondary.r, Theme.cOnSecondary.g, Theme.cOnSecondary.b, 0.35)
                                            border.width: isSel ? 2 : 1
                                            border.color: isSel ? Theme.cPrimary : Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.35)
                                            Behavior on color { ColorAnimation { duration: 120 } }

                                            Text {
                                                anchors.centerIn: parent
                                                text: modelData.name
                                                color: Theme.cOnSurf
                                                font.family: Config.labelFont; font.pixelSize: 11; font.weight: Font.DemiBold
                                            }
                                            Text {
                                                anchors { bottom: parent.bottom; horizontalCenter: parent.horizontalCenter; bottomMargin: 2 }
                                                text: modelData.w + "x" + modelData.h
                                                color: Theme.cPrimary; opacity: 0.75
                                                font.family: Config.labelFont; font.pixelSize: 9
                                            }

                                            MouseArea {
                                                anchors.fill: parent
                                                cursorShape: Qt.SizeAllCursor
                                                property real _sx: 0
                                                property real _sy: 0
                                                property real _ox: 0
                                                property real _oy: 0
                                                onPressed: function (m) { _sx = m.x; _sy = m.y; _ox = monRect.dragDx; _oy = monRect.dragDy }
                                                onPositionChanged: function (m) {
                                                    monRect.dragDx = _ox + (m.x - _sx)
                                                    monRect.dragDy = _oy + (m.y - _sy)
                                                }
                                                onReleased: {
                                                    DisplayState.selected = monRect.index
                                                    var lx = dispCanvas.worldMinX + (monRect.x - dispCanvas.offX) / dispCanvas.viewScale
                                                    var ly = dispCanvas.worldMinY + (monRect.y - dispCanvas.offY) / dispCanvas.viewScale
                                                    DisplayState.setPosition(monRect.index, lx, ly)
                                                    DisplayState.snapAndCommit(monRect.index)
                                                    monRect.dragDx = 0; monRect.dragDy = 0
                                                }
                                                onWheel: function (e) { dispCanvas.zoom(e.angleDelta.y > 0 ? 1.15 : 0.87) }
                                            }
                                        }
                                    }

                                    // Zoom controls
                                    RowLayout {
                                        anchors { bottom: parent.bottom; horizontalCenter: parent.horizontalCenter; bottomMargin: 6 }
                                        spacing: 6
                                        CCPillBtn { text: "−"; onClicked: dispCanvas.zoom(0.87) }
                                        CCPillBtn { text: "Fit"; onClicked: dispCanvas.userScale = -1 }
                                        CCPillBtn { text: "+"; onClicked: dispCanvas.zoom(1.15) }
                                        Text {
                                            text: Math.round(dispCanvas.viewScale * 100) + "%"
                                            color: Theme.cPrimary; opacity: 0.7
                                            font.family: Config.labelFont; font.pixelSize: 11
                                        }
                                    }
                                }

                                // Canvas usage hint
                                Text {
                                    Layout.fillWidth: true
                                    text: "Drag a display to arrange it — edges snap together. Zoom with − / Fit / +."
                                    color: Theme.cOnSurf; opacity: 0.65
                                    font.family: Config.labelFont; font.pixelSize: 10
                                    wrapMode: Text.Wrap
                                }

                                // ── Bottom: per-monitor form ─────────────────
                                CCScrollPane {
                                    Layout.fillWidth: true
                                    Layout.fillHeight: true

                                    // ── Profiles (nwg-displays style) ──────────────
                                    CCSection { text: "Profiles" }
                                    Flow {
                                        Layout.fillWidth: true; spacing: 5
                                        Repeater {
                                            model: DisplayState.profileNames
                                            delegate: CCPillBtn {
                                                required property string modelData
                                                text: modelData
                                                active: modelData === DisplayState.activeProfile
                                                onClicked: DisplayState.loadProfile(modelData)
                                            }
                                        }
                                    }
                                    Text {
                                        visible: DisplayState.profileNames.length === 0
                                        Layout.fillWidth: true
                                        text: "No saved profiles yet — type a name below and press Enter to capture this layout."
                                        color: Theme.cOnSurf; opacity: 0.65
                                        font.family: Config.labelFont; font.pixelSize: 10
                                        wrapMode: Text.Wrap
                                    }
                                    CCEntryRow {
                                        label: "New profile"
                                        value: ""
                                        onApplied: function (v) { DisplayState.saveProfile(v) }
                                    }
                                    RowLayout {
                                        Layout.fillWidth: true; spacing: 6
                                        Item { Layout.fillWidth: true }
                                        CCPillBtn {
                                            text: "Save active"
                                            active: DisplayState.activeProfile !== ""
                                            opacity: DisplayState.activeProfile !== "" ? 1.0 : 0.4
                                            onClicked: DisplayState.saveCurrent()
                                        }
                                        CCPillBtn {
                                            text: "Delete"
                                            active: DisplayState.activeProfile !== ""
                                            opacity: DisplayState.activeProfile !== "" ? 1.0 : 0.4
                                            onClicked: DisplayState.deleteProfile(DisplayState.activeProfile)
                                        }
                                    }
                                    CCToggle {
                                        label: "Bind wallpapers"
                                        value: DisplayState.bindWallpapers
                                        onToggled: function (v) { DisplayState.bindWallpapers = v }
                                    }

                                    // ── Monitor selector ─────────────────────
                                    Flow {
                                        Layout.fillWidth: true
                                        spacing: 5
                                        Repeater {
                                            model: DisplayState.draft
                                            delegate: CCPillBtn {
                                                required property var modelData
                                                required property int index
                                                text: modelData.name
                                                active: index === DisplayState.selected
                                                onClicked: DisplayState.selected = index
                                            }
                                        }
                                    }

                                    CCSection { text: "Mode" }
                                    Flow {
                                        Layout.fillWidth: true; spacing: 5
                                        Repeater {
                                            model: ["preferred"].concat(dispTab.sel.modes || [])
                                            delegate: CCPillBtn {
                                                required property string modelData
                                                text: modelData
                                                active: dispTab.sel.mode === modelData
                                                onClicked: DisplayState.setField(DisplayState.selected, "mode", modelData)
                                            }
                                        }
                                    }

                                    CCSection { text: "Scale & Transform" }
                                    CCSlider { label: "Scale"; from: 0.5; to: 3; stepSize: 0.25; decimals: 2; value: dispTab.sel.scale; onMoved: function (v) { DisplayState.setField(DisplayState.selected, "scale", v) } }
                                    Flow {
                                        Layout.fillWidth: true; spacing: 5
                                        Repeater {
                                            model: ["0°", "90°", "180°", "270°", "↔", "↕", "⤡", "⤢"]
                                            delegate: CCPillBtn {
                                                required property string modelData
                                                required property int index
                                                text: modelData
                                                active: dispTab.sel.transform === index
                                                onClicked: DisplayState.setField(DisplayState.selected, "transform", index)
                                            }
                                        }
                                    }

                                    CCSection { text: "Position" }
                                    RowLayout {
                                        Layout.fillWidth: true; spacing: 8
                                        CCEntryRow {
                                            Layout.fillWidth: true
                                            label: "X"
                                            value: String(dispTab.sel.x)
                                            onApplied: function (v) { DisplayState.setPosition(DisplayState.selected, parseInt(v) || 0, dispTab.sel.y); DisplayState.snapAndCommit(DisplayState.selected) }
                                        }
                                        CCEntryRow {
                                            Layout.fillWidth: true
                                            label: "Y"
                                            value: String(dispTab.sel.y)
                                            onApplied: function (v) { DisplayState.setPosition(DisplayState.selected, dispTab.sel.x, parseInt(v) || 0); DisplayState.snapAndCommit(DisplayState.selected) }
                                        }
                                    }

                                    CCSection { text: "Mirror" }
                                    Flow {
                                        Layout.fillWidth: true; spacing: 5
                                        Repeater {
                                            model: ["None"].concat(DisplayState.draft.filter(function (m, i) { return i !== DisplayState.selected; }).map(function (m) { return m.name; }))
                                            delegate: CCPillBtn {
                                                required property string modelData
                                                text: modelData
                                                active: modelData === "None" ? (dispTab.sel.mirror === "") : (dispTab.sel.mirror === modelData)
                                                onClicked: DisplayState.setField(DisplayState.selected, "mirror", modelData === "None" ? "" : modelData)
                                            }
                                        }
                                    }

                                    CCSection { text: "Signal" }
                                    CCToggle { label: "Active"; value: !dispTab.sel.disabled; onToggled: function (v) { DisplayState.setField(DisplayState.selected, "disabled", !v) } }
                                    CCToggle { label: "DPMS (power)"; value: dispTab.sel.dpms; onToggled: function (v) { DisplayState.setDpms(DisplayState.selected, v) } }
                                    CCToggle { label: "Adaptive Sync"; value: dispTab.sel.vrr === 1; onToggled: function (v) { DisplayState.setField(DisplayState.selected, "vrr", v ? 1 : 0) } }
                                    CCSegmented { label: "Bit depth"; options: ["8", "10"]; current: String(dispTab.sel.bitdepth); onPicked: function (v) { DisplayState.setField(DisplayState.selected, "bitdepth", parseInt(v)) } }
                                    CCSegmented { label: "Color (cm)"; options: ["srgb", "auto", "none", "wcg"]; current: dispTab.sel.cm; onPicked: function (v) { DisplayState.setField(DisplayState.selected, "cm", v) } }
                                    Text {
                                        Layout.fillWidth: true
                                        text: "Available formats depend on the panel — Hyprland ignores unsupported values."
                                        color: Theme.cOnSurf; opacity: 0.65
                                        font.family: Config.labelFont; font.pixelSize: 10
                                        wrapMode: Text.Wrap
                                    }

                                    CCSection { text: "SDR (in HDR)" }
                                    Text {
                                        Layout.fillWidth: true
                                        text: "Tone-maps SDR content — visible only on HDR-capable outputs."
                                        color: Theme.cOnSurf; opacity: 0.65
                                        font.family: Config.labelFont; font.pixelSize: 10
                                        wrapMode: Text.Wrap
                                    }
                                    CCSlider { label: "Brightness"; from: 0.1; to: 3; stepSize: 0.05; decimals: 2; value: dispTab.sel.sdrbrightness; onMoved: function (v) { DisplayState.setField(DisplayState.selected, "sdrbrightness", v) } }
                                    CCSlider { label: "Saturation"; from: 0; to: 3; stepSize: 0.05; decimals: 2; value: dispTab.sel.sdrsaturation; onMoved: function (v) { DisplayState.setField(DisplayState.selected, "sdrsaturation", v) } }

                                    Item { height: 12 }
                                }
                            }
                        }
                    }

                    // ── TAB 4: Menus ─────────────────────────────────────────
                    CCScrollPane {
                        scrollable: false
                        ColumnLayout {
                            Layout.fillWidth: true
                            Layout.margins: 14
                            spacing: 6

                            // Launcher | Productivity sub-tab switcher (mirrors the
                            // Bar/Kb/System/Greeter sub-tab rows).
                            Row {
                                Layout.fillWidth: true
                                spacing: 4
                                Repeater {
                                    model: ["Launcher", "Productivity"]
                                    delegate: Rectangle {
                                        required property string modelData
                                        required property int index
                                        property int _subIdx: menusSubStack.currentIndex
                                        height: 30
                                        implicitWidth: _menusSubLabel.implicitWidth + 18
                                        radius: 9
                                        color: _subIdx === index
                                            ? Qt.rgba(Theme.cSurfaceTint.r, Theme.cSurfaceTint.g,
                                                      Theme.cSurfaceTint.b, 0.8)
                                            : Qt.rgba(Theme.cOnSecondary.r, Theme.cOnSecondary.g,
                                                      Theme.cOnSecondary.b, 0.3)
                                        border.width: _subIdx === index ? 1 : 0
                                        border.color: Qt.rgba(Theme.cInversePrimary.r, Theme.cInversePrimary.g,
                                                      Theme.cInversePrimary.b, 0.42)
                                        Text {
                                            id: _menusSubLabel; anchors.centerIn: parent
                                            text: modelData; color: (_subIdx === index ? Theme.cOnSecondary : Theme.cPrimary)
                                            font.family: Config.labelFont; font.pixelSize: 12
                                            font.weight: (_subIdx === index) ? 600 : 400
                                        }
                                        MouseArea {
                                            anchors.fill: parent; cursorShape: Qt.PointingHandCursor
                                            onClicked: {
                                                menusSubStack.currentIndex = index
                                                ccTabSettings.activeMenusSubTab = index
                                            }
                                        }
                                        Behavior on color { ColorAnimation { duration: 120 } }
                                    }
                                }
                            }

                            // Separator
                            Rectangle {
                                Layout.fillWidth: true; height: 1
                                color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.22)
                            }

                            StackLayout {
                                id: menusSubStack
                                Layout.fillWidth: true
                                currentIndex: ccTabSettings.activeMenusSubTab

                                // ── sub-page: Launcher ─────────────────────────
                                ColumnLayout {
                                    Layout.fillWidth: true
                                    spacing: 6

                            // ── Application Launcher ──────────────────────────────
                            CCSection { text: "󰮫 Application Launcher" }

                            // Search bar width fraction (0.2–1.0) shown as a slider
                            // Sliders bind directly to Config.launcher* — the qs launcher
                            // reads those reactively (same pattern as every other CC tab);
                            // values persist via Config's Settings store.
                            CCSlider {
                                label: "Search Width"
                                from: 0.2; to: 1.0; stepSize: 0.05; decimals: 2
                                value: Config.launcherSearchWidth
                                onMoved: function(v) {
                                    Config.launcherSearchWidth = v
                                }
                            }

                            CCSection { text: "Icon" }
                            CCSlider {
                                label: "Icon Size"
                                from: 24; to: 52; stepSize: 2
                                value: Config.launcherIconSize
                                onMoved: function(v) {
                                    Config.launcherIconSize = Math.round(v)
                                }
                            }
                            CCSlider {
                                label: "Text Size"
                                from: 8; to: 16; stepSize: 1
                                value: Config.launcherTextFontSize
                                onMoved: function(v) {
                                    Config.launcherTextFontSize = Math.round(v)
                                }
                            }

                            CCSection { text: "Tile Size (fixed container)" }
                            CCSlider {
                                label: "Tile Width"
                                from: 60; to: 150; stepSize: 5
                                value: Config.launcherFixedTileWidth
                                onMoved: function(v) {
                                    Config.launcherFixedTileWidth = Math.round(v)
                                }
                            }
                            CCSlider {
                                label: "Tile Height"
                                from: 50; to: 130; stepSize: 5
                                value: Config.launcherFixedTileHeight
                                onMoved: function(v) {
                                    Config.launcherFixedTileHeight = Math.round(v)
                                }
                            }

                            CCSection { text: "Borders" }
                            CCSlider {
                                label: "Outer Radius"
                                from: 0; to: 40
                                value: Config.launcherBorderRadius
                                onMoved: function(v) {
                                    Config.launcherBorderRadius = Math.round(v)
                                }
                            }
                            //CCSlider {
                                //label: "Outer Width"
                                //from: 0; to: 8
                                //value: Config.launcherBorderWidth
                                //onMoved: function(v) {
                                    //Config.launcherBorderWidth = Math.round(v)
                                //}
                            //}
                            // Search Radius slider stays off — the qs search field is a
                            // fixed 99px pill (GJS .search-frame parity).
                            CCSlider {
                                label: "List Radius"
                                from: 0; to: 30
                                value: Config.launcherListRadius
                                onMoved: function(v) {
                                    Config.launcherListRadius = Math.round(v)
                                }
                            }

                            CCSection { text: "Padding" }
                            CCSlider {
                                label: "Inner Padding"
                                from: 0; to: 30
                                value: Config.launcherInnerPadding
                                onMoved: function(v) {
                                    Config.launcherInnerPadding = Math.round(v)
                                }
                            }

                            Item { height: 10 }
                                }

                                // ── sub-page: Productivity ───────────────────
                                // Only the slider settings the productivity popup
                                // honours: Borders, Padding. Size is NOT a slider
                                // here — the popup is resized by dragging its four
                                // edge grips (which write Config.prodWidth/prodHeight
                                // directly). The popup is not dock-tied, so its size
                                // lives in its own prod* keys (WebPopup reads them
                                // reactively; Config's store is shared across the
                                // bar and web-shell processes).
                                ColumnLayout {
                                    Layout.fillWidth: true
                                    spacing: 6

                                    CCSection { text: "󰖟 Productivity Popup" }

                                    CCSection { text: "Borders" }
                                    CCSlider {
                                        label: "Outer Radius"
                                        from: 0; to: 40
                                        value: Config.prodBorderRadius
                                        onMoved: function(v) {
                                            Config.prodBorderRadius = Math.round(v)
                                        }
                                    }
                                    CCSlider {
                                        label: "Inner Radius"
                                        from: 0; to: 40
                                        value: Config.prodInnerRadius
                                        onMoved: function(v) {
                                            Config.prodInnerRadius = Math.round(v)
                                        }
                                    }

                                    CCSection { text: "Padding" }
                                    CCSlider {
                                        label: "Inner Padding"
                                        from: 0; to: 30
                                        value: Config.prodInnerPadding
                                        onMoved: function(v) {
                                            Config.prodInnerPadding = Math.round(v)
                                        }
                                    }

                                    Item { height: 10 }
                                }
                            }
                        }
                    }

                    // ── TAB 5: SDDM ──────────────────────────────────────────
                    Item {
                        id: greeterTabRoot

                        property var themes: []
                        property string currentTheme: ""
                        property string applyingTheme: ""
                        property string themeStatus: ""

                        // Theme-name filter for the Themes list (mirrors the
                        // Keybinds search); proactive for when the list grows.
                        property string _themeSearch: ""
                        readonly property var visibleThemes: {
                            const q = _themeSearch.trim().toLowerCase()
                            if (q === "") return themes
                            return themes.filter(function (t) {
                                return ((t.id || "") + " " + (t.label || "") + " " + (t.desc || ""))
                                    .toLowerCase().indexOf(q) !== -1
                            })
                        }

                        function _rerunProc(p) {
                            if (p.running) p.running = false
                            Qt.callLater(function() { p.running = true })
                        }

                        function reloadThemes() { _rerunProc(_themeListProc) }

                        function reloadSddmReads() {
                            // Clear first so an absent/empty key shows blank rather
                            // than a stale value (all reads are theme.conf-authoritative).
                            _sddmHeaderVal = ""; _sddmFormVal = ""; _sddmBlurVal = ""
                            _sddmWidthVal = ""; _sddmHeightVal = ""; _sddmFontVal = ""
                            _rerunProc(_sddmReadHeader); _rerunProc(_sddmReadForm)
                            _rerunProc(_sddmReadBlur);   _rerunProc(_sddmReadWidth)
                            _rerunProc(_sddmReadHeight); _rerunProc(_sddmReadFont)
                        }

                        function applyTheme(id) {
                            if (!id || _themeApplyProc.running || id === greeterTabRoot.currentTheme) return
                            greeterTabRoot.applyingTheme = id
                            greeterTabRoot.themeStatus = "Switching to " + id + "..."
                            _themeApplyProc._target = id
                            _themeApplyProc.command = ["sudo", "-n", scriptDir + "/greeter-set.sh", "current", id]
                            _themeApplyProc.running = true
                        }

                        // Themes list: id|name|description|current rows, parsed
                        // like the Animations tab's preset list.
                        Process {
                            id: _themeListProc
                            running: false
                            property var _buf: []
                            command: ["bash", "-c",
                                "cur=\"$(\"$HOME/.config/quickshell/bar/scripts/greeter-set.sh\" active 2>/dev/null)\"; " +
                                "for d in /usr/share/sddm/themes/*/; do " +
                                "  [ -f \"$d/metadata.desktop\" ] || continue; " +
                                "  id=\"$(basename \"$d\")\"; " +
                                "  name=\"$(grep -m1 '^Name=' \"$d/metadata.desktop\" | cut -d= -f2-)\"; " +
                                "  [ -n \"$name\" ] || name=\"$id\"; " +
                                "  desc=\"$(grep -m1 '^Comment=' \"$d/metadata.desktop\" | cut -d= -f2-)\"; " +
                                "  [ -n \"$desc\" ] || desc=\"$(grep -m1 '^Description=' \"$d/metadata.desktop\" | cut -d= -f2-)\"; " +
                                "  [ \"$id\" = \"$cur\" ] && mark=true || mark=false; " +
                                "  printf '%s|%s|%s|%s\\n' \"$id\" \"$name\" \"$desc\" \"$mark\"; " +
                                "done"]
                            stdout: SplitParser {
                                splitMarker: "\n"
                                onRead: function(l) {
                                    const t = l.trim()
                                    if (t) _themeListProc._buf.push(t)
                                }
                            }
                            onRunningChanged: if (running) _buf = []
                            onExited: function() {
                                const parsed = []
                                let current = ""
                                for (let i = 0; i < _buf.length; i++) {
                                    const parts = _buf[i].split("|")
                                    if (parts.length < 4) continue
                                    const row = { id: parts[0], label: parts[1], desc: parts[2], current: parts[3] === "true" }
                                    if (row.current) current = row.id
                                    parsed.push(row)
                                }
                                greeterTabRoot.themes = parsed
                                greeterTabRoot.currentTheme = current
                                if (parsed.length === 0)
                                    greeterTabRoot.themeStatus = "No SDDM themes found in /usr/share/sddm/themes."
                                else if (greeterTabRoot.themeStatus.indexOf("Applied ") !== 0)
                                    greeterTabRoot.themeStatus = "Select a theme - it applies at the next reboot or re-login."
                            }
                        }

                        Process {
                            id: _themeApplyProc
                            running: false
                            property string _target: ""
                            onExited: function(code) {
                                running = false
                                if (code === 0) {
                                    greeterTabRoot.currentTheme = _target
                                    greeterTabRoot.themeStatus = "Applied " + _target + ". Takes effect at the next reboot or re-login."
                                } else {
                                    greeterTabRoot.themeStatus = "Failed to switch to " + _target + "."
                                }
                                greeterTabRoot.applyingTheme = ""
                                greeterTabRoot.reloadThemes()
                                greeterTabRoot.reloadSddmReads()
                            }
                        }

                        Connections {
                            target: ccTabSettings
                            function onActiveTabChanged() {
                                if (ccTabSettings.activeTab === 5) {
                                    greeterTabRoot.reloadThemes()
                                    greeterTabRoot.reloadSddmReads()
                                }
                            }
                        }

                        Component.onCompleted: greeterTabRoot.reloadThemes()

                        ColumnLayout {
                            anchors.fill: parent
                            anchors.margins: 14
                            spacing: 6

                            // Themes | Edit sub-tab pills (mirrors the System tab:
                            // buttons top-left, separator directly after the row)
                            RowLayout {
                                Layout.fillWidth: true
                                spacing: 8

                                Repeater {
                                    model: ["Themes", "Edit"]
                                    delegate: Rectangle {
                                        required property string modelData
                                        required property int index
                                        property int _subIdx: greeterSubStack.currentIndex
                                        height: 30
                                        implicitWidth: _greeterSubLbl.implicitWidth + 18
                                        radius: 9
                                        color: _subIdx === index
                                            ? Qt.rgba(Theme.cSurfaceTint.r, Theme.cSurfaceTint.g, Theme.cSurfaceTint.b, 0.8)
                                            : Qt.rgba(Theme.cOnSecondary.r, Theme.cOnSecondary.g, Theme.cOnSecondary.b, 0.3)
                                        border.width: _subIdx === index ? 1 : 0
                                        border.color: Qt.rgba(Theme.cInversePrimary.r, Theme.cInversePrimary.g, Theme.cInversePrimary.b, 0.42)
                                        Behavior on color { ColorAnimation { duration: 120 } }
                                        Text {
                                            id: _greeterSubLbl
                                            anchors.centerIn: parent
                                            text: modelData
                                            color: (_subIdx === index ? Theme.cOnSecondary : Theme.cPrimary)
                                            font.family: Config.labelFont; font.pixelSize: 12
                                            font.weight: _subIdx === index ? 600 : 400
                                        }
                                        MouseArea {
                                            anchors.fill: parent; cursorShape: Qt.PointingHandCursor
                                            onClicked: ccTabSettings.activeGreetSubTab = index
                                        }
                                    }
                                }

                                // Filter the theme list by id / label / description.
                                Rectangle {
                                    visible: greeterSubStack.currentIndex === 0
                                    height: 30
                                    width: 180
                                    radius: 99
                                    color: Qt.rgba(Theme.cInversePrimary.r, Theme.cInversePrimary.g,
                                                   Theme.cInversePrimary.b, 0.3)
                                    border.width: 1
                                    border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g,
                                                          Theme.cPrimary.b, 0.18)
                                    Row {
                                        anchors { left: parent.left; leftMargin: 8; verticalCenter: parent.verticalCenter }
                                        spacing: 5
                                        Text {
                                            text: "\u{F0349}"
                                            color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.5)
                                            font.family: Config.fontFamily; font.pixelSize: 13
                                            anchors.verticalCenter: parent.verticalCenter
                                        }
                                        Item {
                                            width: 140; height: 20
                                            TextInput {
                                                selectionColor: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.10)
                                                anchors.fill: parent
                                                color: Theme.cPrimary
                                                font.family: Config.labelFont; font.pixelSize: 12
                                                verticalAlignment: TextInput.AlignVCenter
                                                onTextChanged: greeterTabRoot._themeSearch = text
                                            }
                                            Text {
                                                anchors.fill: parent
                                                text: "Search themes..."
                                                color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.8)
                                                font.family: Config.labelFont; font.pixelSize: 12
                                                verticalAlignment: Text.AlignVCenter
                                                visible: greeterTabRoot._themeSearch.length === 0
                                            }
                                        }
                                    }
                                }

                                // Push the preview / refresh controls to the
                                // top-right of the Themes header, leaving the
                                // search field docked right after the Edit pill.
                                Item { Layout.fillWidth: true; visible: greeterSubStack.currentIndex === 0 }

                                // Same preview action as the Edit sub-tab's button,
                                // surfaced on the Themes tab header.
                                CCPillBtn {
                                    visible: greeterSubStack.currentIndex === 0
                                    text: "\u{F0208} Preview"
                                    onClicked: _sddmPreview.running = true
                                }

                                Rectangle {
                                    visible: greeterSubStack.currentIndex === 0
                                    height: 30
                                    implicitWidth: _greeterRefreshLbl.implicitWidth + 18
                                    radius: 9
                                    color: _greeterRefreshHov.containsMouse
                                        ? Qt.rgba(Theme.cInversePrimary.r, Theme.cInversePrimary.g, Theme.cInversePrimary.b, 0.38)
                                        : Qt.rgba(Theme.cInversePrimary.r, Theme.cInversePrimary.g, Theme.cInversePrimary.b, 0.16)
                                    border.width: 1
                                    border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.20)
                                    Behavior on color { ColorAnimation { duration: 120 } }
                                    Text {
                                        id: _greeterRefreshLbl
                                        anchors.centerIn: parent
                                        text: _themeListProc.running ? "Loading" : "Refresh"
                                        color: Theme.cPrimary
                                        font.family: Config.labelFont; font.pixelSize: 12
                                    }
                                    MouseArea {
                                        id: _greeterRefreshHov
                                        anchors.fill: parent
                                        hoverEnabled: true
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: greeterTabRoot.reloadThemes()
                                    }
                                }
                            }

                            Rectangle {
                                Layout.fillWidth: true
                                height: 1
                                color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.22)
                            }

                            StackLayout {
                                id: greeterSubStack
                                Layout.fillWidth: true
                                Layout.fillHeight: true
                                currentIndex: ccTabSettings.activeGreetSubTab

                                // ── Themes sub-tab ──────────────────────────────
                                Item {
                                    ColumnLayout {
                                        anchors.fill: parent
                                        spacing: 6

                                        Text {
                                            Layout.fillWidth: true
                                            text: greeterTabRoot.themeStatus
                                            color: Theme.cOnSurf
                                            opacity: 0.65
                                            font.family: Config.labelFont
                                            font.pixelSize: 11
                                            wrapMode: Text.Wrap
                                            bottomPadding: 4
                                        }

                                        Item {
                                            Layout.fillWidth: true
                                            Layout.fillHeight: true

                                            Flickable {
                                                id: greeterThemesFlick
                                                anchors.fill: parent
                                                contentWidth: width
                                                contentHeight: greeterThemesCol.implicitHeight + 20
                                                clip: true
                                                boundsBehavior: Flickable.StopAtBounds
                                                ScrollBar.vertical: ScrollBar {
                                                    policy: greeterThemesFlick.contentHeight > greeterThemesFlick.height
                                                        ? ScrollBar.AsNeeded : ScrollBar.AlwaysOff
                                                    contentItem: Rectangle {
                                                        implicitWidth: 3
                                                        color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.15)
                                                        radius: 2
                                                    }
                                                    background: Rectangle { color: "transparent" }
                                                }

                                                ColumnLayout {
                                                    id: greeterThemesCol
                                                    width: parent.width - 8
                                                    anchors { left: parent.left; leftMargin: 2; top: parent.top; topMargin: 8 }
                                                    spacing: 0

                                                    Text {
                                                        visible: greeterTabRoot.visibleThemes.length === 0
                                                        Layout.fillWidth: true
                                                        text: _themeListProc.running
                                                            ? "Loading themes..."
                                                            : (greeterTabRoot.themes.length > 0
                                                                ? "No themes match your search."
                                                                : "No themes were found.")
                                                        color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.38)
                                                        font.family: Config.labelFont
                                                        font.pixelSize: 12
                                                        horizontalAlignment: Text.AlignHCenter
                                                        topPadding: 18
                                                        bottomPadding: 10
                                                    }

                                                    Repeater {
                                                        model: greeterTabRoot.visibleThemes
                                                        delegate: Rectangle {
                                                            required property var modelData
                                                            required property int index
                                                            Layout.fillWidth: true
                                                            height: 46
                                                            radius: 9
                                                            color: modelData.current
                                                                ? (_themeRowHov.containsMouse
                                                                    ? Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.14)
                                                                    : Qt.rgba(Theme.cOnSecondary.r, Theme.cOnSecondary.g, Theme.cOnSecondary.b, 0.35))
                                                                : (_themeRowHov.containsMouse
                                                                    ? Qt.rgba(Theme.cInversePrimary.r, Theme.cInversePrimary.g, Theme.cInversePrimary.b, 0.22)
                                                                    : (index % 2 === 0
                                                                        ? Qt.rgba(Theme.cInversePrimary.r, Theme.cInversePrimary.g, Theme.cInversePrimary.b, 0.10)
                                                                        : "transparent"))
                                                            border.width: modelData.current ? 2 : 0
                                                            border.color: Theme.cPrimary
                                                            Behavior on color { ColorAnimation { duration: 100 } }

                                                            RowLayout {
                                                                anchors { fill: parent; leftMargin: 10; rightMargin: 10 }
                                                                spacing: 8

                                                                Rectangle {
                                                                    height: 26
                                                                    implicitWidth: _themeNameLbl.implicitWidth + 16
                                                                    radius: 7
                                                                    color: modelData.current
                                                                        ? Qt.rgba(Theme.cInversePrimary.r, Theme.cInversePrimary.g, Theme.cInversePrimary.b, 0.50)
                                                                        : Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.14)
                                                                    border.width: 1
                                                                    border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.30)
                                                                    Text {
                                                                        id: _themeNameLbl
                                                                        anchors.centerIn: parent
                                                                        text: modelData.label
                                                                        color: Theme.cOnSurf
                                                                        font.family: Config.labelFont
                                                                        font.pixelSize: 11
                                                                        font.weight: Font.Medium
                                                                    }
                                                                }

                                                                Text {
                                                                    Layout.fillWidth: true
                                                                    text: modelData.desc
                                                                    color: Theme.cOnSurf
                                                                    opacity: 0.85
                                                                    font.family: Config.labelFont
                                                                    font.pixelSize: 12
                                                                    elide: Text.ElideRight
                                                                }

                                                                Text {
                                                                    visible: greeterTabRoot.applyingTheme === modelData.id
                                                                    text: "..."
                                                                    color: Theme.cOnSurf
                                                                    opacity: 0.7
                                                                    font.family: Config.labelFont
                                                                    font.pixelSize: 12
                                                                }

                                                                Text {
                                                                    visible: modelData.current && greeterTabRoot.applyingTheme !== modelData.id
                                                                    text: "Active"
                                                                    color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.75)
                                                                    font.family: Config.labelFont
                                                                    font.pixelSize: 10
                                                                }
                                                            }

                                                            MouseArea {
                                                                id: _themeRowHov
                                                                anchors.fill: parent
                                                                hoverEnabled: true
                                                                cursorShape: _themeApplyProc.running ? Qt.ForbiddenCursor : Qt.PointingHandCursor
                                                                enabled: !_themeApplyProc.running
                                                                onClicked: greeterTabRoot.applyTheme(modelData.id)
                                                            }
                                                        }
                                                    }

                                                    Item { height: 12 }
                                                }
                                            }
                                        }
                                    }
                                }

                                // ── Edit sub-tab ────────────────────────────────
                                CCScrollPane {
                                    ColumnLayout {
                                        Layout.fillWidth: true
                                        Layout.margins: 14
                                        spacing: 6

                            CCEntryRow {
                                label: "Header"
                                value: _sddmHeaderVal
                                onApplied: function(v) {
                                    _sddmHeaderVal = v
                                    _sddmHdr.command = ["sudo", "-n", scriptDir + "/greeter-set.sh", "set", "HeaderText", v, "sddm_header.state"]
                                    _sddmHdr.running = true
                                }
                            }
                            Process { id: _sddmHdr; running: false }

                            CCEntryRow {
                                label: "Width"
                                value: _sddmWidthVal
                                onApplied: function(v) {
                                    _sddmWidthVal = v
                                    _sddmWidth.command = ["sudo", "-n", scriptDir + "/greeter-set.sh", "set", "ScreenWidth", v, "sddm_width.state"]
                                    _sddmWidth.running = true
                                }
                            }
                            Process { id: _sddmWidth; running: false }

                            CCEntryRow {
                                label: "Height"
                                value: _sddmHeightVal
                                onApplied: function(v) {
                                    _sddmHeightVal = v
                                    _sddmHeight.command = ["sudo", "-n", scriptDir + "/greeter-set.sh", "set", "ScreenHeight", v, "sddm_height.state"]
                                    _sddmHeight.running = true
                                }
                            }
                            Process { id: _sddmHeight; running: false }

                            CCEntryRow {
                                label: "Font"
                                value: _sddmFontVal
                                onApplied: function(v) {
                                    _sddmFontVal = v
                                    _sddmFont.command = ["sudo", "-n", scriptDir + "/greeter-set.sh", "set", "Font", v, "sddm_font.state"]
                                    _sddmFont.running = true
                                }
                            }
                            Process { id: _sddmFont; running: false }

                            RowLayout {
                                Layout.fillWidth: true; spacing: 8
                                Text {
                                    text: "Form Pos"
                                    color: Theme.cOnSurf
                                    font.family: Config.labelFont; font.pixelSize: 13
                                    Layout.preferredWidth: 100
                                }
                                Flow {
                                    spacing: 5
                                    Repeater {
                                        model: ["left", "center", "right"]
                                        delegate: CCPillBtn {
                                            required property string modelData
                                            text: modelData.charAt(0).toUpperCase() + modelData.slice(1)
                                            active: _sddmFormVal === modelData
                                            onClicked: {
                                                _sddmFormVal = modelData
                                                _sddmForm.command = ["sudo", "-n", scriptDir + "/greeter-set.sh", "set", "FormPosition", modelData, "sddm_form.state"]
                                                _sddmForm.running = true
                                            }
                                        }
                                    }
                                }
                            }
                            Process { id: _sddmForm; running: false }

                            CCSlider {
                                label: "Blur R"
                                from: 0; to: 100; stepSize: 1; decimals: 0
                                value: parseInt(_sddmBlurVal) || 0
                                onMoved: function(v) {
                                    const n = Math.round(v)
                                    _sddmBlurVal = n.toString()
                                    _sddmBlur.command = ["sudo", "-n", scriptDir + "/greeter-set.sh", "set", "BlurRadius", n.toString(), "sddm_blur.state"]
                                    _sddmBlur.running = true
                                }
                            }
                            Process { id: _sddmBlur; running: false }

                            // Start all SDDM reads on tab render — same pattern as dock
                            Timer {
                                interval: 100; running: true; repeat: false
                                onTriggered: {
                                    _sddmHeaderVal = ""; _sddmFormVal = ""; _sddmBlurVal = ""
                                    _sddmWidthVal = ""; _sddmHeightVal = ""; _sddmFontVal = ""
                                    _sddmReadHeader.running = true
                                    _sddmReadForm.running   = true
                                    _sddmReadBlur.running   = true
                                    _sddmReadWidth.running  = true
                                    _sddmReadHeight.running = true
                                    _sddmReadFont.running   = true
                                }
                            }

                            CCPillBtn { text: "󰈈 Preview"; onClicked: _sddmPreview.running = true }
                            Process {
                                id: _sddmPreview
                                command: ["bash", "-c",
                                    "t=\"$(\"$HOME/.config/quickshell/bar/scripts/greeter-set.sh\" active 2>/dev/null)\"; " +
                                    "[ -d \"/usr/share/sddm/themes/$t\" ] || t=sugar-candy; " +
                                    "g=sddm-greeter; " +
                                    "[ \"$(grep -m1 '^QtVersion=' \"/usr/share/sddm/themes/$t/metadata.desktop\" 2>/dev/null | cut -d= -f2)\" = 6 ] && [ -x /usr/bin/sddm-greeter-qt6 ] && g=sddm-greeter-qt6; " +
                                    "setsid \"$g\" --test-mode --theme \"/usr/share/sddm/themes/$t\" </dev/null >/dev/null 2>&1 &"]
                                running: false
                                onExited: running = false
                            }
                            Item { height: 10 }
                        }
                                }
                            }
                        }
                    }

                    // ── TAB 6: HyprCandy+ ────────────────────────────────────
                    CCScrollPane {
                        ColumnLayout {
                            Layout.fillWidth: true
                            Layout.margins: 14
                            spacing: 6

                            // ── Status card ───────────────────────────────────
                            Rectangle {
                                Layout.fillWidth: true
                                height: 72; radius: 14
                                color: Qt.rgba(Theme.cInversePrimary.r, Theme.cInversePrimary.g,
                                               Theme.cInversePrimary.b, 0.18)
                                border.width: 1
                                border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g,
                                                      Theme.cPrimary.b, 0.22)
                                RowLayout {
                                    anchors { fill: parent; margins: 14 }
                                    spacing: 12
                                    Rectangle {
                                        width: 10; height: 10; radius: 5
                                        color: ccWin._licStatus === "active"  ? "#4caf50"
                                             : ccWin._licStatus === "invalid" ? Theme.cErr
                                             : Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g,
                                                       Theme.cPrimary.b, 0.3)
                                        Behavior on color { ColorAnimation { duration: 300 } }
                                    }
                                    ColumnLayout {
                                        Layout.fillWidth: true; spacing: 2
                                        Text {
                                            text: ccWin._licStatus === "active"  ? "HyprCandy+ Active"
                                                : ccWin._licStatus === "invalid" ? "License Invalid"
                                                : "HyprCandy+"
                                            color: Theme.cPrimary
                                            font.family: Config.labelFont
                                            font.pixelSize: 14; font.weight: Font.Bold
                                        }
                                        Text {
                                            text: ccWin._licStatus === "active"
                                                ? (ccWin._licEmail !== "" ? "Licensed by " + ccWin._licEmail : "Subscription active")
                                                : ccWin._licStatus === "invalid"
                                                    ? (ccWin._licError !== "" ? ccWin._licError : "Key not recognised")
                                                    : "Enter your license key to activate"
                                            color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g,
                                                           Theme.cPrimary.b, 0.6)
                                            font.family: Config.labelFont; font.pixelSize: 11
                                            Layout.fillWidth: true; wrapMode: Text.Wrap
                                        }
                                    }
                                }
                            }

                            Text {
                                visible: ccWin._licLastChecked !== ""
                                text: "Last verified: " + (ccWin._licLastChecked !== ""
                                    ? new Date(ccWin._licLastChecked).toLocaleDateString() : "—")
                                color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g,
                                               Theme.cPrimary.b, 0.38)
                                font.family: Config.labelFont; font.pixelSize: 10
                            }

                            Rectangle {
                                visible: ccWin._licKeyInput !== "" && ccWin._licStatus !== "active"
                                height: 28
                                implicitWidth: _clrKeyLbl.implicitWidth + 18
                                radius: 8
                                color: _clrKeyHov.containsMouse
                                    ? Qt.rgba(Theme.cErr.r, Theme.cErr.g, Theme.cErr.b, 0.22)
                                    : Qt.rgba(Theme.cErr.r, Theme.cErr.g, Theme.cErr.b, 0.10)
                                border.width: 1
                                border.color: Qt.rgba(Theme.cErr.r, Theme.cErr.g, Theme.cErr.b, 0.42)
                                Behavior on color { ColorAnimation { duration: 100 } }
                                Text {
                                    id: _clrKeyLbl; anchors.centerIn: parent
                                    text: "Remove Key"; color: Theme.cErr
                                    font.family: Config.labelFont; font.pixelSize: 11
                                }
                                MouseArea {
                                    id: _clrKeyHov; anchors.fill: parent
                                    hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                                    onClicked: {
                                        ccWin._licKeyInput    = ""
                                        ccWin._licStatus      = ""
                                        ccWin._licEmail       = ""
                                        ccWin._licLastChecked = ""
                                        ccWin._licError       = ""
                                        ccLicenseSettings.licenseKey    = ""
                                        ccLicenseSettings.licenseStatus = ""
                                        ccLicenseSettings.licensedEmail = ""
                                        ccLicenseSettings.lastVerified  = ""
                                        _licKeyTI.text = ""
                                    }
                                }
                            }

                            CCSection { text: "♥️ Support HyprCandy" }

                            Text {
                                Layout.fillWidth: true
                                text: "Enjoying hyprcandy? A Ko-fi tip helps keep development going — thank you!"
                                color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g,
                                               Theme.cPrimary.b, 0.55)
                                font.family: Config.labelFont; font.pixelSize: 11
                                wrapMode: Text.Wrap
                            }

                            Item {
                                Layout.fillWidth: true
                                height: 52
                                Image {
                                    id: _kofiBtnImg
                                    anchors.left: parent.left
                                    anchors.verticalCenter: parent.verticalCenter
                                    height: 44
                                    width: height * (sourceSize.width > 0 && sourceSize.height > 0
                                        ? sourceSize.width / sourceSize.height : 2.6)
                                    fillMode: Image.PreserveAspectFit
                                    smooth: true
                                    source: "file://" + scriptDir + "/../assets/kofi-support.png"
                                }
                                MouseArea {
                                    anchors.fill: _kofiBtnImg
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: _openKofi.running = true
                                }
                            }

                            Process {
                                id: _openKofi
                                command: ["xdg-open", "https://ko-fi.com/ianmking"]
                                running: false
                                onExited: running = false
                            }

                            Item { height: 10 }
                        }
                    }

                    // ── TAB 7: Keybinds ──────────────────────────────────────
                    Item {
                        id: kbTabRoot

                        // ── Keybind data model ─────────────────────────────────────────────
                        // hyprviz binds (read-only from ~/.config/hypr/hyprviz.lua)
                        property var hyprvizBinds: []
                        // custom binds (read/write from ~/.config/custom/custom.lua)
                        property var customBinds:  []
                        // Editor state
                        property int  editingIdx:   -1   // -1 = new entry
                        property string editKeys:   ""
                        property string editCmd:    ""
                        property string editDesc:   ""
                        // Search / filter
                        property string kbFilter:   ""
                        // Explicit descriptions for binds the line-parser can't read —
                        // e.g. a multi-line `hl.bind("KEYS", function() ... end,
                        // { description = "..." })`, whose description lives on a
                        // different line than the `hl.bind("KEYS"` header. Keyed by the
                        // exact bind string; only applied when the parsed desc is empty.
                        property var kbDescOverrides: ({ "ALT + G": "Toggle game-mode", "SUPER + M": "Minimize/hide window" })
                        // Sub-tab index (mirrored to/from ccTabSettings)
                        property int kbSubIdx: ccTabSettings.activeKbSubTab

                        // Preload both bind sources as soon as the CC popup is created
                        // (its Loader activates on open). The activeTabChanged hook below
                        // only fires on switches, so a CC opened straight onto the
                        // remembered Keybinds tab would otherwise show an empty list.
                        Component.onCompleted: {
                            if (!_kbHyprvizReader.running) _kbHyprvizReader.running = true
                            if (!_kbCustomReader.running)  _kbCustomReader.running  = true
                        }

                        // ── Lua line regex helper (pure JS) ─────────────────────────────
                        function parseBindLine(line) {
                            // Match: hl.bind("KEYS", ..., { description = "DESC" })
                            // or hl.bind("KEYS", hl.dsp.exec_cmd("CMD"), { description = "DESC" })
                            // Keys
                            const keysM = line.match(/hl\.bind\s*\(\s*"([^"]+)"/)
                            if (!keysM) return null
                            const keys = keysM[1]
                            // Description
                            const descM = line.match(/description\s*=\s*"([^"]*)"/)
                            let desc  = descM ? descM[1] : ""
                            // Fall back to an explicit override for binds whose
                            // description the single-line parser can't capture.
                            if (desc === "" && kbTabRoot.kbDescOverrides[keys] !== undefined)
                                desc = kbTabRoot.kbDescOverrides[keys]
                            // Command — try exec_cmd first, then whole second arg
                            let cmd = ""
                            const execM = line.match(/hl\.dsp\.exec_cmd\s*\(\s*"((?:[^"\\]|\\.)*)"\s*\)/)
                            if (execM) {
                                cmd = execM[1].replace(/\\"/g, '"').replace(/\\\\/g, '\\')
                            } else {
                                // Non-exec dispatch — capture table-arg dispatches
                                // (hl.dsp.window.move({ ... })) whole: the generic
                                // fallback stops at the first comma INSIDE the table
                                // and would truncate the argument list.
                                const tblM = line.match(/(hl\.dsp\.[\w.]+\(\{[^}]*\}\))/)
                                // The closing paren MUST be captured: zero-arg
                                // dispatches like hl.dsp.window.close() otherwise
                                // round-trip as close( — broken Lua on save.
                                const dispM = tblM || line.match(/hl\.bind\s*\(\s*"[^"]+"\s*,\s*(hl\.[^,\)]+\))/)
                                if (dispM) cmd = dispM[1].trim()
                            }
                            return { keys: keys, cmd: cmd, desc: desc, raw: line }
                        }

                        // Build hl.bind line for custom.lua
                        function makeBindLine(keys, cmd, desc) {
                            const escapedDesc = desc.replace(/"/g, '\\"')
                            // Non-exec dispatches (e.g. hl.dsp.window.move({ ... }))
                            // round-trip verbatim: wrapping them in exec_cmd would
                            // turn the dispatcher text into a broken shell command.
                            if (/^hl\.dsp\.(?!exec_cmd)/.test(cmd))
                                return 'hl.bind("' + keys + '", ' + cmd + ', { description = "' + escapedDesc + '" })'
                            const escapedCmd = cmd.replace(/\\/g, '\\\\').replace(/"/g, '\\"')
                            return 'hl.bind("' + keys + '", hl.dsp.exec_cmd("' + escapedCmd + '"), { description = "' + escapedDesc + '" })'
                        }

                        // Serialise binds to custom.lua content.
                        // Pass an explicit array to avoid QML notification timing issues
                        // (e.g. after splice, the property assignment may not have propagated yet).
                        function buildCustomLua(binds) {
                            const src = binds !== undefined ? binds : kbTabRoot.customBinds
                            let lines = [
                                '--  ██████╗ █████╗ ███╗   ██╗██████╗ ██╗   ██╗',
                                '-- ██╔════╝██╔══██╗████╗  ██║██╔══██╗╚██╗ ██╔╝',
                                '-- ██║     ███████║██╔██╗ ██║██║  ██║ ╚████╔╝ ',
                                '-- ██║     ██╔══██║██║╚██╗██║██║  ██║  ╚██╔╝  ',
                                '-- ╚██████╗██║  ██║██║ ╚████║██████╔╝   ██║   ',
                                '--  ╚═════╝╚═╝  ╚═╝╚═╝  ╚═══╝╚═════╝    ╚═╝   ',
                                '',
                            ]
                            for (let i = 0; i < src.length; i++)
                                lines.push(kbTabRoot.makeBindLine(src[i].keys, src[i].cmd, src[i].desc))
                            lines.push('')
                            lines.push('return true')
                            return lines.join('\n')
                        }

                        // ── Processes ─────────────────────────────────────────────────────
                        // Read hyprviz.lua (keybinds section from line 1808 onwards)
                        Process {
                            id: _kbHyprvizReader
                            command: ["bash", "-c",
                                "f=\"$HOME/.config/hypr/hyprviz.lua\"; " +
                                "[ -f \"$f\" ] && awk '/^-- Keybindings/,0' \"$f\" || true"]
                            running: false
                            property string _buf: ""
                            stdout: SplitParser {
                                splitMarker: "\n"
                                onRead: function(l) { _kbHyprvizReader._buf += l + "\n" }
                            }
                            onExited: {
                                const raw = _buf; _buf = ""
                                const lines = raw.split("\n")
                                const parsed = []
                                for (let i = 0; i < lines.length; i++) {
                                    const b = kbTabRoot.parseBindLine(lines[i].trim())
                                    if (b) parsed.push(b)
                                }
                                kbTabRoot.hyprvizBinds = parsed
                            }
                        }

                        // Read custom.lua
                        Process {
                            id: _kbCustomReader
                            command: ["bash", "-c",
                                "f=\"$HOME/.config/custom/custom.lua\"; " +
                                "[ -f \"$f\" ] && cat \"$f\" || true"]
                            running: false
                            property string _buf: ""
                            stdout: SplitParser {
                                splitMarker: "\n"
                                onRead: function(l) { _kbCustomReader._buf += l + "\n" }
                            }
                            onExited: {
                                const raw = _buf; _buf = ""
                                const lines = raw.split("\n")
                                const parsed = []
                                for (let i = 0; i < lines.length; i++) {
                                    const b = kbTabRoot.parseBindLine(lines[i].trim())
                                    if (b) parsed.push(b)
                                }
                                kbTabRoot.customBinds = parsed
                            }
                        }

                        // Write custom.lua — command is assigned imperatively (not as a
                        // declarative binding) so each call gets the current base64 payload.
                        // Quickshell snapshots declarative bindings at component creation,
                        // so a reactive binding on command would always use the initial empty _b64.
                        // btoa encodes content to base64 (alphanumeric+/+=) making it safe to
                        // single-quote in the shell command with zero escaping concerns.
                        // Atomic tmp→mv ensures no partial writes reach the file.
                        Process {
                            id: _kbCustomWriter
                            running: false
                            onExited: {
                                running = false
                                _kbReloadProc.running = true
                            }
                        }

                        // Reload Hyprland so new/edited/removed custom binds take effect immediately
                        Process {
                            id: _kbReloadProc
                            command: ["hyprctl", "reload"]
                            running: false
                            onExited: running = false
                        }

                        function saveToCustomLua(content) {
                            if (_kbCustomWriter.running) return
                            const b64 = Qt.btoa(content)
                            _kbCustomWriter.command = ["bash", "-c",
                                "mkdir -p \"$HOME/.config/custom\" && " +
                                "t=\"$(mktemp \"$HOME/.config/custom/.custom.lua.XXXXXX\")\" && " +
                                "printf '%s' '" + b64 + "' | base64 -d > \"$t\" && " +
                                "mv \"$t\" \"$HOME/.config/custom/custom.lua\""]
                            _kbCustomWriter.running = true
                        }

                        // Trigger reads when this tab becomes active
                        Connections {
                            target: ccTabSettings
                            function onActiveTabChanged() {
                                if (ccTabSettings.activeTab === 7) {
                                    _kbHyprvizReader.running = true
                                    _kbCustomReader.running  = true
                                }
                            }
                        }

                        // ── Layout ─────────────────────────────────────────────────────────
                        ColumnLayout {
                            anchors.fill: parent
                            anchors.margins: 14
                            spacing: 6

                            // Sub-tab header row
                            Row {
                                Layout.fillWidth: true
                                spacing: 4
                                Repeater {
                                    model: ["󰈈 View", "󰏫 Edit"]
                                    delegate: Rectangle {
                                        required property string modelData
                                        required property int index
                                        property int _subIdx: kbSubStack.currentIndex
                                        height: 30
                                        implicitWidth: _kbStLabel.implicitWidth + 18
                                        radius: 9
                                        color: _subIdx === index
                                            ? Qt.rgba(Theme.cSurfaceTint.r, Theme.cSurfaceTint.g,
                                                      Theme.cSurfaceTint.b, 0.8)
                                            : Qt.rgba(Theme.cOnSecondary.r, Theme.cOnSecondary.g, 
                                            	      Theme.cOnSecondary, 0.3)
                                        border.width: _subIdx === index ? 1 : 0
                                        border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g,
                                                              Theme.cPrimary.b, 0.42)
                                        Text {
                                            id: _kbStLabel; anchors.centerIn: parent
                                            text: modelData; color: _subIdx === index ? Theme.cOnSecondary : Theme.cPrimary
                                            font.family: Config.labelFont; font.pixelSize: 12
                                            font.weight: (index !== undefined && _subIdx === index) ? 600 : 400
                                        }
                                        MouseArea {
                                            anchors.fill: parent; cursorShape: Qt.PointingHandCursor
                                            onClicked: {
                                                kbSubStack.currentIndex = index
                                                ccTabSettings.activeKbSubTab = index
                                                kbTabRoot.kbSubIdx = index
                                            }
                                        }
                                        Behavior on color { ColorAnimation { duration: 120 } }
                                    }
                                }

                                // Search field (only on View sub-tab)
                                Item { width: 10; visible: kbSubStack.currentIndex === 0 }
                                Rectangle {
                                    visible: kbSubStack.currentIndex === 0
                                    height: 30
                                    width: 180
                                    radius: 99
                                    color: Qt.rgba(Theme.cInversePrimary.r, Theme.cInversePrimary.g,
                                                   Theme.cInversePrimary.b, 0.3)
                                    border.width: 1
                                    border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g,
                                                          Theme.cPrimary.b, 0.18)
                                    Row {
                                        anchors { left: parent.left; leftMargin: 8; verticalCenter: parent.verticalCenter }
                                        spacing: 5
                                        Text {
                                            text: "󰍉"
                                            color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.5)
                                            font.family: Config.fontFamily; font.pixelSize: 13
                                            anchors.verticalCenter: parent.verticalCenter
                                        }
                                        Item {
                                            width: 140; height: 20
                                            TextInput {
                                                selectionColor: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.10)
                                                id: kbSearchInput
                                                anchors.fill: parent
                                                color: Theme.cPrimary
                                                font.family: Config.labelFont; font.pixelSize: 12
                                                onTextChanged: kbTabRoot.kbFilter = text.toLowerCase()
                                                verticalAlignment: TextInput.AlignVCenter
                                            }
                                            Text {
                                                anchors.fill: parent
                                                text: "Search binds..."
                                                color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.8)
                                                font.family: Config.labelFont; font.pixelSize: 12
                                                verticalAlignment: Text.AlignVCenter
                                                visible: kbSearchInput.text.length === 0
                                            }
                                        }
                                    }
                                }
                            }

                            // Separator
                            Rectangle {
                                Layout.fillWidth: true; height: 1
                                color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.22)
                            }

                            // Sub-tab content
                            StackLayout {
                                id: kbSubStack
                                Layout.fillWidth: true
                                Layout.fillHeight: true
                                currentIndex: ccTabSettings.activeKbSubTab

                                // ── VIEW sub-tab ─────────────────────────────────
                                Item {
                                    Flickable {
                                        anchors.fill: parent
                                        contentWidth: width
                                        contentHeight: kbViewCol.implicitHeight + 20
                                        clip: true
                                        boundsBehavior: Flickable.StopAtBounds
                                        ScrollBar.vertical: ScrollBar {
                                            policy: ScrollBar.AsNeeded
                                            contentItem: Rectangle {
                                                implicitWidth: 3
                                                color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.15)
                                                radius: 2
                                            }
                                            background: Rectangle { color: "transparent" }
                                        }

                                        ColumnLayout {
                                            id: kbViewCol
                                            width: parent.width - 8
                                            anchors { left: parent.left; leftMargin: 2; top: parent.top; topMargin: 8 }
                                            spacing: 0

                                            // hyprviz.lua section
                                            RowLayout {
                                                Layout.fillWidth: true
                                                Layout.topMargin: 4; Layout.bottomMargin: 4
                                                Text {
                                                    text: "󰌌 hyprviz.lua"
                                                    color: Theme.cOnSurf
            					    opacity: 0.85
                                                    font.family: Config.labelFont
                                                    font.pixelSize: 15; font.weight: Font.Bold
                                                    font.letterSpacing: 0.5
                                                }
                                                Rectangle {
                                                    Layout.fillWidth: true; height: 1
                                                    color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.16)
                                                }
                                                Text {
                                                    text: "read-only"
                                                    color: Theme.cOnSurf
                                                    font.family: Config.labelFont; font.pixelSize: 10
                                                }
                                            }

                                            Repeater {
                                                model: {
                                                    const f = kbTabRoot.kbFilter
                                                    if (!f) return kbTabRoot.hyprvizBinds
                                                    return kbTabRoot.hyprvizBinds.filter(function(b) {
                                                        return b.keys.toLowerCase().indexOf(f) !== -1 ||
                                                               b.desc.toLowerCase().indexOf(f) !== -1 ||
                                                               b.cmd.toLowerCase().indexOf(f) !== -1
                                                    })
                                                }
                                                delegate: Rectangle {
                                                    required property var modelData
                                                    required property int index
                                                    Layout.fillWidth: true
                                                    height: 44; radius: 9
                                                    color: index % 2 === 0
                                                        ? Qt.rgba(Theme.cInversePrimary.r, Theme.cInversePrimary.g,
                                                                  Theme.cInversePrimary.b, 0.09)
                                                        : "transparent"
                                                    RowLayout {
                                                        anchors { fill: parent; leftMargin: 10; rightMargin: 10 }
                                                        spacing: 8
                                                        // Key badge
                                                        Rectangle {
                                                            height: 24
                                                            implicitWidth: _kbKeyLbl.implicitWidth + 16
                                                            radius: 6
                                                            color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g,
                                                                           Theme.cPrimary.b, 0.14)
                                                            border.width: 1
                                                            border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g,
                                                                                  Theme.cPrimary.b, 0.28)
                                                            Text {
                                                                id: _kbKeyLbl
                                                                anchors.centerIn: parent
                                                                text: modelData.keys
                                                                color: Theme.cOnSurf
                                                                font.family: Config.labelFont
                                                                font.pixelSize: 11; font.weight: Font.Medium
                                                            }
                                                        }
                                                        // Description
                                                        Text {
                                                            Layout.fillWidth: true
                                                            text: modelData.desc !== "" ? modelData.desc : modelData.cmd
                                                            color: Theme.cOnSurf
                                                            font.family: Config.labelFont; font.pixelSize: 12
                                                            elide: Text.ElideRight
                                                            opacity: 0.85
                                                        }
                                                    }
                                                }
                                            }

                                            // custom.lua section
                                            RowLayout {
                                                Layout.fillWidth: true
                                                Layout.topMargin: 14; Layout.bottomMargin: 4
                                                Text {
                                                    text: "󰏫 custom.lua"
                                                    color: Theme.cOnSurf
            					    opacity: 0.85
                                                    font.family: Config.labelFont
                                                    font.pixelSize: 15; font.weight: Font.Bold
                                                    font.letterSpacing: 0.5
                                                }
                                                Rectangle {
                                                    Layout.fillWidth: true; height: 1
                                                    color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.16)
                                                }
                                                Text {
                                                    text: "editable"
                                                    color: Theme.cOnSurf
                                                    font.family: Config.labelFont; font.pixelSize: 10
                                                }
                                            }

                                            // Empty state for custom
                                            Text {
                                                visible: kbTabRoot.customBinds.length === 0
                                                Layout.fillWidth: true
                                                text: "No custom keybinds yet — add some in the Edit tab."
                                                color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.38)
                                                font.family: Config.labelFont; font.pixelSize: 12
                                                horizontalAlignment: Text.AlignHCenter
                                                topPadding: 6; bottomPadding: 6
                                            }

                                            Repeater {
                                                model: {
                                                    const f = kbTabRoot.kbFilter
                                                    if (!f) return kbTabRoot.customBinds
                                                    return kbTabRoot.customBinds.filter(function(b) {
                                                        return b.keys.toLowerCase().indexOf(f) !== -1 ||
                                                               b.desc.toLowerCase().indexOf(f) !== -1 ||
                                                               b.cmd.toLowerCase().indexOf(f) !== -1
                                                    })
                                                }
                                                delegate: Rectangle {
                                                    required property var modelData
                                                    required property int index
                                                    Layout.fillWidth: true
                                                    height: 44; radius: 9
                                                    color: index % 2 === 0
                                                        ? Qt.rgba(Theme.cInversePrimary.r, Theme.cInversePrimary.g,
                                                                  Theme.cInversePrimary.b, 0.12)
                                                        : "transparent"
                                                    RowLayout {
                                                        anchors { fill: parent; leftMargin: 10; rightMargin: 10 }
                                                        spacing: 8
                                                        // Key badge (accent for custom)
                                                        Rectangle {
                                                            height: 24
                                                            implicitWidth: _ckbKeyLbl.implicitWidth + 16
                                                            radius: 6
                                                            color: Qt.rgba(Theme.cInversePrimary.r, Theme.cInversePrimary.g,
                                                                           Theme.cInversePrimary.b, 0.38)
                                                            border.width: 1
                                                            border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g,
                                                                                  Theme.cPrimary.b, 0.40)
                                                            Text {
                                                                id: _ckbKeyLbl
                                                                anchors.centerIn: parent
                                                                text: modelData.keys
                                                                color: Theme.cOnSurf
                                                                font.family: Config.labelFont
                                                                font.pixelSize: 11; font.weight: Font.Medium
                                                            }
                                                        }
                                                        // Description
                                                        Text {
                                                            Layout.fillWidth: true
                                                            text: modelData.desc !== "" ? modelData.desc : modelData.cmd
                                                            color: Theme.cOnSurf
                                                            font.family: Config.labelFont; font.pixelSize: 12
                                                            elide: Text.ElideRight
                                                            opacity: 0.85
                                                        }
                                                        // Quick-edit button
                                                        Rectangle {
                                                            width: 26; height: 26; radius: 7
                                                            color: _qeHov.containsMouse
                                                                ? Qt.rgba(Theme.cInversePrimary.r, Theme.cInversePrimary.g,
                                                                          Theme.cInversePrimary.b, 0.38)
                                                                : Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g,
                                                                          Theme.cPrimary.b, 0.08)
                                                            Behavior on color { ColorAnimation { duration: 100 } }
                                                            Text {
                                                                anchors.centerIn: parent; text: "󰏫"
                                                                font.family: Config.fontFamily; font.pixelSize: 13
                                                                color: Theme.cPrimary
                                                            }
                                                            MouseArea {
                                                                id: _qeHov; anchors.fill: parent
                                                                hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                                                                onClicked: {
                                                                    kbTabRoot.editingIdx = index
                                                                    kbTabRoot.editKeys   = modelData.keys
                                                                    kbTabRoot.editCmd    = modelData.cmd
                                                                    kbTabRoot.editDesc   = modelData.desc
                                                                    kbSubStack.currentIndex = 1
                                                                    ccTabSettings.activeKbSubTab = 1
                                                                }
                                                            }
                                                        }
                                                    }
                                                }
                                            }

                                            Item { height: 12 }
                                        }
                                    }
                                }

                                // ── EDIT sub-tab ─────────────────────────────────
                                Item {
                                    ColumnLayout {
                                        anchors.fill: parent
                                        anchors.margins: 4
                                        spacing: 8

                                        // List of custom binds for selection/deletion
                                        Rectangle {
                                            Layout.fillWidth: true
                                            Layout.preferredHeight: 180
                                            radius: 11
                                            color: Qt.rgba(Theme.cOnSecondary.r, Theme.cOnSecondary.g,
                                                           Theme.cOnSecondary.b, 0.45)
                                            border.width: 1
                                            border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g,
                                                                  Theme.cPrimary.b, 0.16)
                                            clip: true

                                            Flickable {
                                                anchors { fill: parent; margins: 4 }
                                                contentWidth: width
                                                contentHeight: kbEditList.implicitHeight
                                                clip: true
                                                boundsBehavior: Flickable.StopAtBounds
                                                ScrollBar.vertical: ScrollBar {
                                                    policy: ScrollBar.AsNeeded
                                                    contentItem: Rectangle {
                                                        implicitWidth: 3
                                                        color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.15)
                                                        radius: 2
                                                    }
                                                    background: Rectangle { color: "transparent" }
                                                }

                                                ColumnLayout {
                                                    id: kbEditList
                                                    width: parent.width - 8
                                                    spacing: 2

                                                    Text {
                                                        visible: kbTabRoot.customBinds.length === 0
                                                        text: "No custom binds — create one below"
                                                        color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.38)
                                                        font.family: Config.labelFont; font.pixelSize: 11
                                                        Layout.fillWidth: true
                                                        horizontalAlignment: Text.AlignHCenter
                                                        topPadding: 8
                                                    }

                                                    Repeater {
                                                        model: kbTabRoot.customBinds
                                                        delegate: Rectangle {
                                                            required property var modelData
                                                            required property int index
                                                            Layout.fillWidth: true
                                                            height: 36; radius: 8
                                                            color: kbTabRoot.editingIdx === index
                                                                ? Qt.rgba(Theme.cInversePrimary.r, Theme.cInversePrimary.g,
                                                                          Theme.cInversePrimary.b, 0.50)
                                                                : (_kbRowHov.hovered
                                                                    ? Qt.rgba(Theme.cInversePrimary.r, Theme.cInversePrimary.g,
                                                                              Theme.cInversePrimary.b, 0.22)
                                                                    : "transparent")
                                                            Behavior on color { ColorAnimation { duration: 100 } }

                                                            RowLayout {
                                                                anchors { fill: parent; leftMargin: 8; rightMargin: 6 }
                                                                spacing: 6
                                                                Text {
                                                                    text: modelData.keys
                                                                    color: Theme.cPrimary
                                                                    font.family: Config.labelFont
                                                                    font.pixelSize: 11; font.weight: Font.Medium
                                                                    Layout.preferredWidth: 130
                                                                    elide: Text.ElideRight
                                                                }
                                                                Text {
                                                                    Layout.fillWidth: true
                                                                    text: modelData.desc !== "" ? modelData.desc : modelData.cmd
                                                                    color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.70)
                                                                    font.family: Config.labelFont; font.pixelSize: 11
                                                                    elide: Text.ElideRight
                                                                }
                                                                // Delete button
                                                                Rectangle {
                                                                    width: 22; height: 22; radius: 6
                                                                    color: _delHov.containsMouse
                                                                        ? Qt.rgba(1, 0.3, 0.3, 0.35)
                                                                        : Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.06)
                                                                    Behavior on color { ColorAnimation { duration: 100 } }
                                                                    Text {
                                                                        anchors.centerIn: parent; text: "󰅙"
                                                                        font.family: Config.fontFamily; font.pixelSize: 11
                                                                        color: _delHov.containsMouse ? "#ff6e6e" : Theme.cPrimary
                                                                    }
                                                                    MouseArea {
                                                                        id: _delHov; anchors.fill: parent
                                                                        hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                                                                        onClicked: {
                                                                            let arr = kbTabRoot.customBinds.slice()
                                                                            arr.splice(index, 1)
                                                                            // saveToCustomLua MUST be called before customBinds = arr.
                                                                            // Assigning customBinds triggers the Repeater to synchronously
                                                                            // destroy delegates — including this one — tearing down the JS
                                                                            // execution context so any code after the assignment never runs.
                                                                            kbTabRoot.saveToCustomLua(kbTabRoot.buildCustomLua(arr))
                                                                            kbTabRoot.customBinds = arr
                                                                            if (kbTabRoot.editingIdx === index) {
                                                                                kbTabRoot.editingIdx = -1
                                                                                kbTabRoot.editKeys = ""
                                                                                kbTabRoot.editCmd  = ""
                                                                                kbTabRoot.editDesc = ""
                                                                            }
                                                                        }
                                                                    }
                                                                }
                                                            }

                                                            // TapHandler on the delegate itself — fires only when the click
                                                            // is NOT handled by a child item (e.g. the delete button's MouseArea).
                                                            // Replaces the full-row MouseArea which sat above _delHov in z-order
                                                            // and swallowed every click before the delete button could see it.
                                                            TapHandler {
                                                                onTapped: {
                                                                    kbTabRoot.editingIdx = index
                                                                    kbTabRoot.editKeys   = modelData.keys
                                                                    kbTabRoot.editCmd    = modelData.cmd
                                                                    kbTabRoot.editDesc   = modelData.desc
                                                                }
                                                            }
                                                            HoverHandler { id: _kbRowHov }
                                                        }
                                                    }
                                                }
                                            }
                                        }

                                        // ── Entry form ─────────────────────────────────────
                                        RowLayout {
                                            Layout.fillWidth: true
                                            Text {
                                                text: kbTabRoot.editingIdx >= 0 ? "Editing #" + (kbTabRoot.editingIdx + 1) : "New Bind"
                                                color: Theme.cOnSurf
                                                font.family: Config.labelFont; font.pixelSize: 12
                                                font.weight: Font.Bold
                                            }
                                            Item { Layout.fillWidth: true }
                                            // Clear / new button
                                            Rectangle {
                                                height: 26
                                                implicitWidth: _newBtnLbl.implicitWidth + 18
                                                radius: 99
                                                color: _newBtnHov.containsMouse
                                                    ? Qt.rgba(Theme.cInversePrimary.r, Theme.cInversePrimary.g,
                                                              Theme.cInversePrimary.b, 0.85)
                                                    : Qt.rgba(Theme.cInversePrimary.r, Theme.cInversePrimary.g,
                                                              Theme.cInversePrimary.b, 0.65)
                                                Behavior on color { ColorAnimation { duration: 100 } }
                                                Text {
                                                    id: _newBtnLbl; anchors.centerIn: parent
                                                    text: "󰐕 New"
                                                    color: Theme.cPrimary
                                                    font.family: Config.labelFont; font.pixelSize: 11
                                                }
                                                MouseArea {
                                                    id: _newBtnHov; anchors.fill: parent
                                                    hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                                                    onClicked: {
                                                        kbTabRoot.editingIdx = -1
                                                        kbTabRoot.editKeys = ""
                                                        kbTabRoot.editCmd  = ""
                                                        kbTabRoot.editDesc = ""
                                                    }
                                                }
                                            }
                                        }

                                        // Keys field
                                        RowLayout {
                                            Layout.fillWidth: true; spacing: 8
                                            Text {
                                                text: "Keys"
                                                color: Theme.cOnSurf
                                                font.family: Config.labelFont; font.pixelSize: 12
                                                Layout.preferredWidth: 64
                                            }
                                            Rectangle {
                                                Layout.fillWidth: true; height: 30; radius: 8
                                                color: Qt.rgba(Theme.cOnSecondary.r, Theme.cOnSecondary.g,
                                                                Theme.cOnSecondary.b, 0.85)
                                                border.width: kbKeysInput.activeFocus ? 1 : 0
                                                border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.4)
                                                Item {
                                                    anchors { left: parent.left; right: parent.right
                                                              leftMargin: 8; rightMargin: 8; verticalCenter: parent.verticalCenter }
                                                    height: 20
                                                    TextInput {
                                                        selectionColor: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.10)
                                                        id: kbKeysInput
                                                        anchors.fill: parent
                                                        text: kbTabRoot.editKeys
                                                        color: Theme.cPrimary
                                                        font.family: Config.labelFont; font.pixelSize: 12
                                                        onTextChanged: kbTabRoot.editKeys = text
                                                        verticalAlignment: TextInput.AlignVCenter
                                                    }
                                                    Text {
                                                        anchors.fill: parent
                                                        text: "e.g. SUPER + T"
                                                        color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.8)
                                                        font.family: Config.labelFont; font.pixelSize: 12
                                                        verticalAlignment: Text.AlignVCenter
                                                        visible: kbKeysInput.text.length === 0
                                                    }
                                                }
                                            }
                                        }

                                        // Command field
                                        RowLayout {
                                            Layout.fillWidth: true; spacing: 8
                                            Text {
                                                text: "Command"
                                                color: Theme.cOnSurf
                                                font.family: Config.labelFont; font.pixelSize: 12
                                                Layout.preferredWidth: 64
                                            }
                                            Rectangle {
                                                Layout.fillWidth: true; height: 30; radius: 8
                                                color: Qt.rgba(Theme.cOnSecondary.r, Theme.cOnSecondary.g,
                                                                Theme.cOnSecondary.b, 0.85)
                                                border.width: kbCmdInput.activeFocus ? 1 : 0
                                                border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.4)
                                                Item {
                                                    anchors { left: parent.left; right: parent.right
                                                              leftMargin: 8; rightMargin: 8; verticalCenter: parent.verticalCenter }
                                                    height: 20
                                                    TextInput {
                                                        selectionColor: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.10)
                                                        id: kbCmdInput
                                                        anchors.fill: parent
                                                        text: kbTabRoot.editCmd
                                                        color: Theme.cPrimary
                                                        font.family: Config.labelFont; font.pixelSize: 12
                                                        onTextChanged: kbTabRoot.editCmd = text
                                                        verticalAlignment: TextInput.AlignVCenter
                                                    }
                                                    Text {
                                                        anchors.fill: parent
                                                        text: "e.g. kitty"
                                                        color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.8)
                                                        font.family: Config.labelFont; font.pixelSize: 12
                                                        verticalAlignment: Text.AlignVCenter
                                                        visible: kbCmdInput.text.length === 0
                                                    }
                                                }
                                            }
                                        }

                                        // Description field
                                        RowLayout {
                                            Layout.fillWidth: true; spacing: 8
                                            Text {
                                                text: "Describe"
                                                color: Theme.cOnSurf
                                                font.family: Config.labelFont; font.pixelSize: 12
                                                Layout.preferredWidth: 64
                                            }
                                            Rectangle {
                                                Layout.fillWidth: true; height: 30; radius: 8
                                                color: Qt.rgba(Theme.cOnSecondary.r, Theme.cOnSecondary.g,
                                                                Theme.cOnSecondary.b, 0.85)
                                                border.width: kbDescInput.activeFocus ? 1 : 0
                                                border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.4)
                                                Item {
                                                    anchors { left: parent.left; right: parent.right
                                                              leftMargin: 8; rightMargin: 8; verticalCenter: parent.verticalCenter }
                                                    height: 20
                                                    TextInput {
                                                        selectionColor: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.10)
                                                        id: kbDescInput
                                                        anchors.fill: parent
                                                        text: kbTabRoot.editDesc
                                                        color: Theme.cPrimary
                                                        font.family: Config.labelFont; font.pixelSize: 12
                                                        onTextChanged: kbTabRoot.editDesc = text
                                                        verticalAlignment: TextInput.AlignVCenter
                                                    }
                                                    Text {
                                                        anchors.fill: parent
                                                        text: "What does this do?"
                                                        color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.8)
                                                        font.family: Config.labelFont; font.pixelSize: 12
                                                        verticalAlignment: Text.AlignVCenter
                                                        visible: kbDescInput.text.length === 0
                                                    }
                                                }
                                            }
                                        }

                                        // Save / Cancel row
                                        RowLayout {
                                            Layout.fillWidth: true; spacing: 6

                                            Item { Layout.fillWidth: true }

                                            // Save button
                                            Rectangle {
                                                height: 32
                                                implicitWidth: _saveBtnLbl.implicitWidth + 22
                                                radius: 99
                                                color: _saveBtnHov.containsMouse
                                                    ? Qt.rgba(Theme.cSurfaceTint.r, Theme.cSurfaceTint.g,
                                                              Theme.cSurfaceTint.b, 0.8)
                                                    : Qt.rgba(Theme.cSurfaceTint.r, Theme.cSurfaceTint.g,
                                                              Theme.cSurfaceTint.b, 0.45)
                                                border.width: 1
                                                border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g,
                                                                      Theme.cPrimary.b, 0.18)
                                                Behavior on color { ColorAnimation { duration: 100 } }
                                                Text {
                                                    id: _saveBtnLbl; anchors.centerIn: parent
                                                    text: kbTabRoot.editingIdx >= 0 ? "󰏫 Update" : "󰐕 Add Bind"
                                                    color: Theme.cOnSecondary
                                                    font.family: Config.labelFont; font.pixelSize: 12
                                                    font.weight: Font.Medium
                                                }
                                                MouseArea {
                                                    id: _saveBtnHov; anchors.fill: parent
                                                    hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                                                    onClicked: {
                                                        const k = kbTabRoot.editKeys.trim()
                                                        const c = kbTabRoot.editCmd.trim()
                                                        const d = kbTabRoot.editDesc.trim()
                                                        if (k === "" || c === "") return
                                                        let arr = kbTabRoot.customBinds.slice()
                                                        const entry = { keys: k, cmd: c, desc: d, raw: "" }
                                                        if (kbTabRoot.editingIdx >= 0) {
                                                            arr[kbTabRoot.editingIdx] = entry
                                                        } else {
                                                            arr.push(entry)
                                                        }
                                                        // Build from arr before assigning to avoid notification timing issues
                                                        const content = kbTabRoot.buildCustomLua(arr)
                                                        kbTabRoot.customBinds = arr
                                                        kbTabRoot.editingIdx  = -1
                                                        kbTabRoot.editKeys    = ""
                                                        kbTabRoot.editCmd     = ""
                                                        kbTabRoot.editDesc    = ""
                                                        kbTabRoot.saveToCustomLua(content)
                                                    }
                                                }
                                            }
                                        }

                                        Item { Layout.fillHeight: true }
                                    }
                                }
                            }
                        }
                    }

                    // ── TAB 8: Animations ───────────────────────────────────
                    Item {
                        id: animationsTabRoot

                        property var animations: []
                        property string currentAnimation: ""
                        property string applyingAnimation: ""
                        property string statusText: ""
                        property bool applyBusy: _animApplyProc.running

                        function reloadAnimations() {
                            if (_animListProc.running) _animListProc.running = false
                            Qt.callLater(function() { _animListProc.running = true })
                        }

                        Process {
                            id: _animListProc
                            command: [scriptDir + "/hyprcandy-animations.sh", "list"]
                            running: false
                            property var _buf: []
                            stdout: SplitParser {
                                splitMarker: "\n"
                                onRead: function(l) {
                                    const t = l.trim()
                                    if (t) _animListProc._buf.push(t)
                                }
                            }
                            onRunningChanged: if (running) _buf = []
                            onExited: function() {
                                const parsed = []
                                let current = ""
                                for (let i = 0; i < _buf.length; i++) {
                                    const parts = _buf[i].split("|")
                                    if (parts.length < 4) continue
                                    const row = {
                                        file: parts[0],
                                        label: parts[1],
                                        desc: parts[2],
                                        current: parts[3] === "true"
                                    }
                                    if (row.current) current = row.file
                                    parsed.push(row)
                                }
                                animationsTabRoot.animations = parsed
                                animationsTabRoot.currentAnimation = current
                                if (parsed.length === 0)
                                    animationsTabRoot.statusText = "No animation presets found in ~/.config/hypr/conf/animations."
                                else if (animationsTabRoot.statusText.indexOf("Applied ") !== 0)
                                    animationsTabRoot.statusText = "Select a preset to write ~/.config/hypr/animations.lua and reload Hyprland."
                            }
                        }

                        Process {
                            id: _animApplyProc
                            running: false
                            property string _target: ""
                            onExited: function(code) {
                                running = false
                                if (code === 0) {
                                    animationsTabRoot.currentAnimation = _target
                                    animationsTabRoot.statusText = "Applied " + _target + "."
                                } else {
                                    animationsTabRoot.statusText = "Failed to apply " + _target + "."
                                }
                                animationsTabRoot.applyingAnimation = ""
                                animationsTabRoot.reloadAnimations()
                            }
                        }

                        function applyAnimation(file) {
                            if (!file || _animApplyProc.running) return
                            applyingAnimation = file
                            statusText = "Applying " + file + "..."
                            _animApplyProc._target = file
                            _animApplyProc.command = [scriptDir + "/hyprcandy-animations.sh", "apply", file]
                            _animApplyProc.running = true
                        }

                        Connections {
                            target: ccTabSettings
                            function onActiveTabChanged() {
                                if (ccTabSettings.activeTab === 8)
                                    animationsTabRoot.reloadAnimations()
                            }
                        }

                        Component.onCompleted: reloadAnimations()

                        ColumnLayout {
                            anchors.fill: parent
                            anchors.margins: 14
                            spacing: 6

                            RowLayout {
                                Layout.fillWidth: true
                                spacing: 8

                                Text {
                                    text: " 󰗘 Animations"
                                    color: Theme.cOnSurf
				    opacity: 0.85
                                    font.family: Config.labelFont
                                    font.pixelSize: 15
                                    font.weight: Font.Bold
                                }

                                Rectangle {
                                    Layout.fillWidth: true
                                    height: 1
                                    color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.16)
                                }

                                Rectangle {
                                    height: 30
                                    implicitWidth: _animRefreshLbl.implicitWidth + 18
                                    radius: 9
                                    color: _animRefreshHov.containsMouse
                                        ? Qt.rgba(Theme.cInversePrimary.r, Theme.cInversePrimary.g,
                                                  Theme.cInversePrimary.b, 0.38)
                                        : Qt.rgba(Theme.cInversePrimary.r, Theme.cInversePrimary.g,
                                                  Theme.cInversePrimary.b, 0.16)
                                    border.width: 1
                                    border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g,
                                                          Theme.cPrimary.b, 0.20)
                                    Behavior on color { ColorAnimation { duration: 120 } }
                                    Text {
                                        id: _animRefreshLbl
                                        anchors.centerIn: parent
                                        text: _animListProc.running ? "󰔟 Loading" : "󰑐 Refresh"
                                        color: Theme.cPrimary
                                        font.family: Config.labelFont
                                        font.pixelSize: 12
                                    }
                                    MouseArea {
                                        id: _animRefreshHov
                                        anchors.fill: parent
                                        hoverEnabled: true
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: animationsTabRoot.reloadAnimations()
                                    }
                                }
                            }

                            Rectangle {
                                Layout.fillWidth: true
                                height: 1
                                color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.22)
                            }

                            Text {
                                Layout.fillWidth: true
                                text: animationsTabRoot.statusText
				color: Theme.cOnSurf
				opacity: 0.65
                                font.family: Config.labelFont
                                font.pixelSize: 11
                                wrapMode: Text.Wrap
                                bottomPadding: 4
                            }

                            Item {
                                Layout.fillWidth: true
                                Layout.fillHeight: true

                                Flickable {
                                    anchors.fill: parent
                                    contentWidth: width
                                    contentHeight: animationsListCol.implicitHeight + 20
                                    clip: true
                                    boundsBehavior: Flickable.StopAtBounds
                                    ScrollBar.vertical: ScrollBar {
                                        policy: ScrollBar.AsNeeded
                                        contentItem: Rectangle {
                                            implicitWidth: 3
                                            color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.15)
                                            radius: 2
                                        }
                                        background: Rectangle { color: "transparent" }
                                    }

                                    ColumnLayout {
                                        id: animationsListCol
                                        width: parent.width - 8
                                        anchors { left: parent.left; leftMargin: 2; top: parent.top; topMargin: 8 }
                                        spacing: 0

                                        Text {
                                            visible: animationsTabRoot.animations.length === 0
                                            Layout.fillWidth: true
                                            text: _animListProc.running
                                                ? "Loading animation presets..."
                                                : "No animation presets were found."
                                            color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g,
                                                           Theme.cPrimary.b, 0.38)
                                            font.family: Config.labelFont
                                            font.pixelSize: 12
                                            horizontalAlignment: Text.AlignHCenter
                                            topPadding: 18
                                            bottomPadding: 10
                                        }

                                        Repeater {
                                            model: animationsTabRoot.animations
                                            delegate: Rectangle {
                                                required property var modelData
                                                required property int index
                                                Layout.fillWidth: true
                                                height: 46
                                                radius: 9
                                                color: modelData.current
                                                    ? (_animRowHov.containsMouse
                                                        ? Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g,
                                                                  Theme.cPrimary.b, 0.14)
                                                        : Qt.rgba(Theme.cOnSecondary.r, Theme.cOnSecondary.g,
                                                                  Theme.cOnSecondary.b, 0.35))
                                                    : (_animRowHov.containsMouse
                                                        ? Qt.rgba(Theme.cInversePrimary.r, Theme.cInversePrimary.g,
                                                                  Theme.cInversePrimary.b, 0.22)
                                                        : (index % 2 === 0
                                                            ? Qt.rgba(Theme.cInversePrimary.r, Theme.cInversePrimary.g,
                                                                      Theme.cInversePrimary.b, 0.10)
                                                            : "transparent"))
                                                border.width: modelData.current ? 2 : 0
                                                border.color: Theme.cPrimary
                                                Behavior on color { ColorAnimation { duration: 100 } }

                                                RowLayout {
                                                    anchors { fill: parent; leftMargin: 10; rightMargin: 10 }
                                                    spacing: 8

                                                    Rectangle {
                                                        height: 26
                                                        implicitWidth: _animNameLbl.implicitWidth + 16
                                                        radius: 7
                                                        color: modelData.current
                                                            ? Qt.rgba(Theme.cInversePrimary.r, Theme.cInversePrimary.g,
                                                                      Theme.cInversePrimary.b, 0.50)
                                                            : Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g,
                                                                      Theme.cPrimary.b, 0.14)
                                                        border.width: 1
                                                        border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g,
                                                                              Theme.cPrimary.b, 0.30)
                                                        Text {
                                                            id: _animNameLbl
                                                            anchors.centerIn: parent
                                                            text: modelData.label
                                                            color: Theme.cOnSurf
                                                            font.family: Config.labelFont
                                                            font.pixelSize: 11
                                                            font.weight: Font.Medium
                                                        }
                                                    }

                                                    Text {
                                                        Layout.fillWidth: true
                                                        text: modelData.desc
                                                        color: Theme.cOnSurf
                                                        font.family: Config.labelFont
                                                        font.pixelSize: 12
                                                        elide: Text.ElideRight
                                                        opacity: 0.85
                                                    }

                                                    Text {
                                                        visible: animationsTabRoot.applyingAnimation === modelData.file
                                                        text: "󰔟"
                                                        color: Theme.cOnSurf
                                                        font.family: Config.fontFamily
                                                        font.pixelSize: 14
                                                        opacity: 0.7
                                                    }

                                                    Text {
                                                        visible: modelData.current && animationsTabRoot.applyingAnimation !== modelData.file
                                                        text: "current"
                                                        color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g,
                                                                       Theme.cPrimary.b, 0.75)
                                                        font.family: Config.labelFont
                                                        font.pixelSize: 10
                                                    }
                                                }

                                                MouseArea {
                                                    id: _animRowHov
                                                    anchors.fill: parent
                                                    hoverEnabled: true
                                                    cursorShape: _animApplyProc.running ? Qt.ForbiddenCursor : Qt.PointingHandCursor
                                                    enabled: !_animApplyProc.running
                                                    onClicked: animationsTabRoot.applyAnimation(modelData.file)
                                                }
                                            }
                                        }

                                        Item { height: 12 }
                                    }
                                }
                            }
                        }
                    }

                    // ── TAB 9: System ────────────────────────────────────────
                    Item {
                        clip: true
                        ColumnLayout {
                            anchors.fill: parent
                            anchors.margins: 14
                            spacing: 6

                            // System sub-tab header row (mirrors the Bar sub-tabs)
                            Row {
                                Layout.fillWidth: true
                                spacing: 4
                                Repeater {
                                    model: ["Info", "Hotspot", "SSH", "Input", "Hypridle", "GitHub", "V.Machine", "VPN"]
                                    delegate: Rectangle {
                                        required property string modelData
                                        required property int index
                                        property int _subIdx: sysSubStack.currentIndex
                                        height: 30
                                        implicitWidth: _sysTabLbl.implicitWidth + 18
                                        radius: 9
                                        color: _subIdx === index
                                            ? Qt.rgba(Theme.cSurfaceTint.r, Theme.cSurfaceTint.g,
                                                      Theme.cSurfaceTint.b, 0.8)
                                            : Qt.rgba(Theme.cOnSecondary.r, Theme.cOnSecondary.g,
                                                      Theme.cOnSecondary.b, 0.3)
                                        border.width: _subIdx === index ? 1 : 0
                                        border.color: Qt.rgba(Theme.cInversePrimary.r, Theme.cInversePrimary.g,
                                                      Theme.cInversePrimary.b, 0.42)
                                        Text {
                                            id: _sysTabLbl; anchors.centerIn: parent
                                            text: modelData
                                            color: (_subIdx === index ? Theme.cOnSecondary : Theme.cPrimary)
                                            font.family: Config.labelFont; font.pixelSize: 12
                                            font.weight: _subIdx === index ? 600 : 400
                                        }
                                        MouseArea {
                                            anchors.fill: parent; cursorShape: Qt.PointingHandCursor
                                            onClicked: {
                                                sysSubStack.currentIndex = index
                                                ccTabSettings.activeSysSubTab = index
                                            }
                                        }
                                        Behavior on color { ColorAnimation { duration: 120 } }
                                    }
                                }
                            }

                            // Separator
                            Rectangle {
                                Layout.fillWidth: true; height: 1
                                color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.22)
                            }

                            // System sub-tab content
                            StackLayout {
                                id: sysSubStack
                                Layout.fillWidth: true
                                Layout.fillHeight: true
                                currentIndex: ccTabSettings.activeSysSubTab

                                // ── Info sub-tab ─────────────────────────────
                                CCScrollPane {
                                    ColumnLayout {
                                        width: parent.width
                                        spacing: 10

                            // ── Fetch system info once when this tab becomes active ──
                            Item {
                                id: sysInfoRoot
                                Layout.fillWidth: true
                                Layout.preferredHeight: 1

                                property var info: ({})
                                property bool loaded: false

                                // Resolves distro PNG icon path from standard icon locations.
                                // Priority: /usr/share/pixmaps distro logo →
                                //           /usr/share/icons/hicolor/*/apps/distributor-logo →
                                //           /usr/share/icons/hicolor/*/places/distributor-logo →
                                //           "" (empty → Image falls back to visible-none)
                                // The LOGOICON field from /etc/os-release is tried first when present.
                                property string _distroIconPath: ""

                                // Fetched once alongside the rest of sysinfo; stored in info.LOGOICON
                                // and info.OSID so we can search systematically.

                                Process {
                                    id: sysInfoProc
                                    property var _buf: []
                                    running: false
                                    command: ["bash", "-c",
                                        // ── OS identity ──
                                        ". /etc/os-release 2>/dev/null; " +
                                        "OS_ID=${ID:-}; OS_NAME=${PRETTY_NAME:-Unknown}; LOGO=${LOGO:-}; " +
                                        "printf 'OSID:%s\n' \"$OS_ID\"; " +
                                        "printf 'OS:%s\n' \"$OS_NAME\"; " +
                                        // ── Distro PNG icon: search pixmaps + hicolor by OS_ID and LOGO hint ──
                                        "ICON_PATH=''; " +
                                        "ID_LOWER=$(echo \"${OS_ID}\" | tr '[:upper:]' '[:lower:]'); " +
                                        // Candidates: $LOGO hint → ID-based names → Arch fallback (CachyOS etc) → generic
                                        "for cand in \"$LOGO\" \"distributor-logo-${ID_LOWER}\" \"${ID_LOWER}-logo\" \"${ID_LOWER}\" \"distributor-logo-archlinux\" \"archlinux-logo\" \"distributor-logo\" \"logo\"; do " +
                                        "  [ -z \"$cand\" ] && continue; " +
                                        "  for ext in png svg; do f=\"/usr/share/pixmaps/${cand}.${ext}\"; [ -f \"$f\" ] && ICON_PATH=\"$f\" && break 2; done; " +
                                        "  for sz in 256x256 128x128 64x64 48x48 scalable; do " +
                                        "    for cat in apps places; do " +
                                        "      for ext in png svg; do f=\"/usr/share/icons/hicolor/${sz}/${cat}/${cand}.${ext}\"; [ -f \"$f\" ] && ICON_PATH=\"$f\" && break 3; done; " +
                                        "    done; " +
                                        "  done; " +
                                        "done; " +
                                        "printf 'LOGOICON:%s\n' \"$ICON_PATH\"; " +
                                        // ── System facts ──
                                        "printf 'HOST:%s\n' \"$(cat /sys/class/dmi/id/product_name 2>/dev/null || hostname)\"; " +
                                        "printf 'USERHOST:%s@%s\n' \"$(whoami)\" \"$(hostname)\"; " +
                                        "printf 'KERNEL:%s\n' \"$(uname -r)\"; " +
                                        "printf 'UPTIME:%s\n' \"$(cut -d. -f1 /proc/uptime)\"; " +
                                        "printf 'SHELL:%s\n' \"$(basename $SHELL)\"; " +
                                        "WMVER=$(hyprctl version 2>/dev/null | head -1 | grep -oP 'v[0-9.]+'); " +
                                        "printf 'WM:Hyprland %s\n' \"$WMVER\"; " +
                                        "printf 'CPU:%s\n' \"$(grep -m1 'model name' /proc/cpuinfo | cut -d: -f2 | sed 's/^ *//;s/(R)//g;s/(TM)//g;s/CPU//;s/  */ /g')\"; " +
                                        // ── GPUs: enumerate all cards with iGPU/dGPU heuristic (~ separator) ──
                                        // NVIDIA first
                                        "command -v nvidia-smi >/dev/null 2>&1 && " +
                                        "  nvidia-smi --query-gpu=name --format=csv,noheader,nounits 2>/dev/null " +
                                        "  | while read gname; do printf 'GPUINFO:%s~%s~%s\n' \"${gname# }\" '0' 'nvidia'; done; " +
                                        // AMD/Intel via driver symlinks — same heuristic as SystemMonitorPopup
                                        "for dp in /sys/class/drm/card*/device/driver; do " +
                                        "  [ -L \"$dp\" ] || continue; " +
                                        "  card=$(echo \"$dp\" | grep -oE 'card[0-9]+'); " +
                                        "  drv=$(readlink -f \"$dp\" 2>/dev/null | grep -oE '[^/]+$'); " +
                                        "  echo \"$drv\" | grep -qE '^(amdgpu|radeon|i915|xe)$' || continue; " +
                                        "  slot=$(grep -m1 '^PCI_SLOT_NAME=' /sys/class/drm/$card/device/uevent 2>/dev/null | cut -d= -f2); " +
                                        "  pname=$(cat /sys/class/drm/$card/device/product_name 2>/dev/null); " +
                                        "  if [ -z \"$pname\" ] && [ -n \"$slot\" ]; then pname=$(lspci -D -s \"$slot\" 2>/dev/null | sed 's/.*: //'); fi; " +
                                        "  [ -z \"$pname\" ] && pname=$drv; " +
                                        "  is_igpu=0; " +
                                        "  if echo \"$drv\" | grep -qE '^(i915|xe)$'; then is_igpu=1; echo \"$pname\" | grep -qiE '\\bArc\\b|\\bAlchemist\\b|\\bBattlemage\\b' && is_igpu=0; fi; " +
                                        "  echo \"$pname\" | grep -qiE 'Radeon Graphics|RENOIR|CEZANNE|REMBRANDT|RAPHAEL|PHOENIX|BARCELO|MENDOCINO|HAWK.?POINT|STRIX.?POINT|780M|760M|740M|VEGA|Radeon RX Vega [0-9]' && is_igpu=1; " +
                                        "  printf 'GPUINFO:%s~%s~%s\n' \"$pname\" \"$is_igpu\" \"$drv\"; " +
                                        "done; " +
                                        "printf 'RAM:%s\n' \"$(awk '/MemTotal/{t=$2} /MemAvailable/{a=$2} END{printf \"%.1f / %.1f GiB\", (t-a)/1048576, t/1048576}' /proc/meminfo)\"; " +
                                        "printf 'RAMPCT:%s\n' \"$(awk '/MemTotal/{t=$2} /MemAvailable/{a=$2} END{printf \"%.0f\", (t-a)/t*100}' /proc/meminfo)\"; " +
                                        "printf 'DISK:%s\n' \"$(df -h / 2>/dev/null | awk 'NR==2{printf \"%s / %s\", $3, $2}')\"; " +
                                        "printf 'DISKPCT:%s\n' \"$(df -h / 2>/dev/null | awk 'NR==2{gsub(\"%\",\"\",$5); printf \"%s\", $5}')\"; " +
                                        "printf 'PKGS:%s\n' \"$(command -v pacman >/dev/null && pacman -Qq 2>/dev/null | wc -l || (command -v dpkg >/dev/null && dpkg -l 2>/dev/null | grep -c '^ii') || echo '?')\"; " +
                                        // ── Displays: all monitors, one DISPLAY:name|WxH@hz line each ──
                                        "hyprctl monitors 2>/dev/null | awk '" +
                                        "/^Monitor /{name=$2} " +
                                        "/^[[:space:]]+[0-9]+x[0-9]+@/{match($0,/([0-9]+x[0-9]+@[0-9.]+)/,a); printf \"DISPLAY:%s|%s\\n\",name,a[1]}'"
                                    ]
                                    stdout: SplitParser {
                                        splitMarker: "\n"
                                        onRead: function(line) {
                                            const i = line.indexOf(":")
                                            if (i < 0) return
                                            sysInfoProc._buf.push([line.slice(0, i), line.slice(i + 1)])
                                        }
                                    }
                                    onRunningChanged: if (running) _buf = []
                                    onExited: function() {
                                        const m = {}
                                        const gpus = []        // [{name, isIgpu}]
                                        const displays = []    // [{name, res}]
                                        for (const [k, v] of sysInfoProc._buf) {
                                            if (k === "GPUINFO") {
                                                // v = "name~is_igpu~drv" (name may hold "~", so peel from the right)
                                                const _gp = v.split("~")
                                                const drv    = _gp.length >= 3 ? _gp.pop() : ""
                                                const _flag  = _gp.length >= 2 ? _gp.pop() : "0"
                                                const gname  = _gp.join("~")
                                                const isIgpu = _flag === "1"
                                                // Condense verbose lspci descriptions to the
                                                // user-facing product name. pci.ids style names
                                                // bracket the marketing name last, e.g.
                                                //   "Intel Corporation Ivy Bridge mobile GT2
                                                //    [HD Graphics 4000] (rev 09)"  → "HD Graphics 4000"
                                                //   "Advanced Micro Devices, Inc. [AMD/ATI]
                                                //    Mars [Radeon HD 8670M]"        → "Radeon HD 8670M"
                                                // Vendor-code / codename brackets come first,
                                                // so the LAST bracket wins. Bare "1234:5678"
                                                // id brackets carry no name → skip them. When
                                                // no bracket exists, strip the vendor phrase
                                                // and the (rev ..) tail instead.
                                                let clean = gname
                                                const groups = gname.match(/\[([^\]]+)\]/g)
                                                let last = groups && groups.length
                                                    ? groups[groups.length - 1].slice(1, -1)
                                                    : ""
                                                const isHexId  = /^[0-9a-f]{4}:[0-9a-f]{4}$/i.test(last)
                                                const isVendor = /^(AMD|ATI|AMD\/ATI|Intel|NVIDIA|VIA|Silicon|SMC)$/i.test(last)
                                                if (last && !isHexId && !isVendor)
                                                    clean = last
                                                else
                                                    clean = gname
                                                        .replace(/\s*\((?:rev|if)[^)]*\)/gi, "")
                                                        .replace(/Advanced Micro Devices(?:[,.]?\s*(?:Inc\.?|\[[^\]]*\]))+/gi, "")
                                                        .replace(/Intel\s+Corporation\s*/i, "")
                                                        .replace(/ATI\s+Technologies(\s+Inc\.?)?\s*/i, "")
                                                        .replace(/NVIDIA\s+Corporation\s*/i, "")
                                                        .replace(/\s+/g, " ").trim()
                                                gpus.push({ name: clean || gname || "GPU", isIgpu, drv })
                                            } else if (k === "DISPLAY") {
                                                // v = "monitorName|WxH@hz"
                                                const bar = v.indexOf("|")
                                                const dname = bar >= 0 ? v.slice(0, bar) : v
                                                const res   = bar >= 0 ? v.slice(bar + 1) : v
                                                displays.push({ name: dname, res })
                                            } else {
                                                m[k] = v
                                            }
                                        }
                                        m._gpus    = gpus
                                        m._displays = displays
                                        sysInfoRoot.info = m
                                        sysInfoRoot._distroIconPath = m.LOGOICON || ""
                                        sysInfoRoot.loaded = true
                                    }
                                }

                                function _fmtUptime(sec) {
                                    sec = parseInt(sec) || 0
                                    const d = Math.floor(sec / 86400)
                                    const h = Math.floor((sec % 86400) / 3600)
                                    const m = Math.floor((sec % 3600) / 60)
                                    return d > 0 ? d+"d "+h+"h "+m+"m" : h > 0 ? h+"h "+m+"m" : m+"m"
                                }

                                // Short vendor label from the driver, mirroring the
                                // SystemMonitorPopup arc-gap text; falls back to the
                                // (truncated) product name for unknown drivers.
                                function _vendor(drv, name) {
                                    const t = (drv || "").toLowerCase()
                                    if (t === "nvidia" || t === "nouveau") return "NVIDIA"
                                    if (t === "amdgpu" || t === "radeon")  return "AMD"
                                    if (t === "i915"   || t === "xe")       return "Intel"
                                    if (t === "vc4"    || t === "v3d")      return "Broadcom"
                                    if (t === "panfury" || t === "lima")    return "Arm"
                                    // NPU / accelerator drivers carry the vendor as a substring.
                                    if (t.indexOf("amd") >= 0)    return "AMD"
                                    if (t.indexOf("intel") >= 0)  return "Intel"
                                    if (t.indexOf("nvidia") >= 0) return "NVIDIA"
                                    const n = (name || "").trim()
                                    if (n !== "") return n.length > 14 ? n.slice(0, 14) + "\u2026" : n
                                    return t || "GPU"
                                }

                                // Device (product) name for the Info GPU/NPU cards.
                                // The parsing already strips vendor prefixes, so
                                // this shows the model (e.g. "HD Graphics 4000",
                                // "Radeon HD 8670M") rather than the driver/vendor;
                                // SystemMonitorPopup keeps its own vendor arc
                                // labels untouched. The card elides overflow, so no
                                // hard truncation here (a mid-word slice reads worse
                                // than the elide's ellipsis at the card edge).
                                function _device(name) {
                                    const n = (name || "").trim()
                                    return n === "" ? "GPU" : n
                                }

                                // Ordered accelerator cards: NPU(s) → iGPU → dGPU(s),
                                // each titled by role and valued by device name.
                                readonly property var gpuCards: {
                                    const out = []
                                    const npus = SystemMonitorPopupState.npus || []
                                    for (let i = 0; i < npus.length; i++) {
                                        const np = npus[i]
                                        out.push({ glyph: "󰧑", title: "NPU",
                                                   value: sysInfoRoot._device(np.name) })
                                    }
                                    const gs = (sysInfoRoot.info && sysInfoRoot.info._gpus) ? sysInfoRoot.info._gpus : []
                                    const ordered = gs.filter(g => g.isIgpu).concat(gs.filter(g => !g.isIgpu))
                                    for (let i = 0; i < ordered.length; i++) {
                                        const g = ordered[i]
                                        out.push({ glyph: g.isIgpu ? "󱤓" : "󰢮",
                                                   title: g.isIgpu ? "iGPU" : "dGPU",
                                                   value: sysInfoRoot._device(g.name) })
                                    }
                                    if (out.length === 0)
                                        out.push({ glyph: "󰢮", title: "GPU", value: "—" })
                                    return out
                                }

                                Connections {
                                    target: ccTabSettings
                                    function onActiveTabChanged() {
                                        if (ccTabSettings.activeTab === 9 && !sysInfoRoot.loaded && !sysInfoProc.running)
                                            sysInfoProc.running = true
                                    }
                                }
                                Component.onCompleted: {
                                    // Pre-load on CC launch instead of waiting for the
                                    // user to switch to the System tab. The CC is
                                    // Loader-gated on ControlCenterState.visible, so this
                                    // fires (and refreshes uptime/RAM/etc.) every open.
                                    // Guarded by the same license gate the other CC
                                    // readers honour in ControlCenterState.onVisibleChanged.
                                    if (LicenseState.activated) {
                                        sysInfoProc.running = true
                                        // Kick the shared NPU scan so the Info tab can
                                        // list the NPU card even if the monitor is closed.
                                        SystemMonitorPopupState.refreshNpus()
                                    }
                                }
                            }

                            // ── Header banner: distro icon + identity ────────────
                            Rectangle {
                                Layout.fillWidth: true
                                Layout.preferredHeight: 92
                                radius: 18
                                clip: true
                                color: Qt.rgba(Theme.cOnSecondary.r, Theme.cOnSecondary.g,
                                               Theme.cOnSecondary.b, 0.35)
                                border.width: 1
                                border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.20)

                                RowLayout {
                                    anchors.fill: parent
                                    anchors.leftMargin: 22
                                    anchors.rightMargin: 18
                                    spacing: 18

                                    // Distro icon: real brand image when the distro
                                    // ships one, else the Nerd Font glyph. Uses the
                                    // same DistroState + DistroIconView as the CC bar
                                    // button and the dock start badge.
                                    Item {
                                        Layout.alignment: Qt.AlignVCenter
                                        implicitWidth: 44
                                        implicitHeight: 44

                                        DistroIconView {
                                            anchors.fill: parent
                                            imagePath: DistroState.imagePath
                                            glyph: DistroState.glyph
                                            pixelSize: 44
                                            color: Theme.cWc6
                                        }
                                    }

                                    ColumnLayout {
                                        Layout.fillWidth: true
                                        spacing: 3
                                        Text {
                                            text: sysInfoRoot.info.USERHOST || "—"
                                            color: Theme.cWc5
                                            font.family: Config.labelFont
                                            font.pixelSize: 17
                                            font.weight: Font.Bold
                                        }
                                        Text {
                                            text: sysInfoRoot.info.OS || "Loading…"
                                            color: Qt.rgba(Theme.cOnSurf.r, Theme.cOnSurf.g, Theme.cOnSurf.b, 0.75)
                                            font.family: Config.labelFont
                                            font.pixelSize: 12
                                        }
                                        Text {
                                            text: (sysInfoRoot.info.WM || "Hyprland") +
                                                  "  ·  " + (sysInfoRoot.info.KERNEL || "—")
                                            color: Qt.rgba(Theme.cOnSurf.r, Theme.cOnSurf.g, Theme.cOnSurf.b, 0.55)
                                            font.family: Config.labelFont
                                            font.pixelSize: 11
                                        }
                                    }

                                    // Uptime pill
                                    Rectangle {
                                        Layout.alignment: Qt.AlignVCenter
                                        implicitWidth: upRow.implicitWidth + 24
                                        implicitHeight: 32
                                        radius: 99
                                        color: Theme.cOnSecondary
                                        RowLayout {
                                            id: upRow
                                            anchors.centerIn: parent
                                            spacing: 6
                                            Text {
                                                text: ""
                                                font.family: Config.fontFamily
                                                font.pixelSize: 13
                                                color: Theme.cPrimary
                                            }
                                            Text {
                                                text: sysInfoRoot.loaded ? sysInfoRoot._fmtUptime(sysInfoRoot.info.UPTIME) : "—"
                                                font.family: Config.labelFont
                                                font.pixelSize: 12
                                                font.weight: Font.DemiBold
                                                color: Theme.cPrimary
                                            }
                                        }
                                    }

                                    // Refresh button
                                    Rectangle {
                                        Layout.alignment: Qt.AlignVCenter
                                        implicitWidth: 32; implicitHeight: 32
                                        radius: 99
                                        color: refreshHov.containsMouse
                                            ? Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.90)
                                            : Theme.cPrimary
                                        Behavior on color { ColorAnimation { duration: 120 } }
                                        Text {
                                            id: refreshGlyph
                                            anchors.centerIn: parent
                                            text: "󰑐"
                                            font.family: Config.fontFamily
                                            font.pixelSize: 15
                                            color: Theme.cOnSecondary
                                            RotationAnimator {
                                                target: refreshGlyph
                                                from: 0; to: 360
                                                duration: 900
                                                loops: Animation.Infinite
                                                running: sysInfoProc.running
                                            }
                                        }
                                        MouseArea {
                                            id: refreshHov
                                            anchors.fill: parent
                                            hoverEnabled: true
                                            cursorShape: Qt.PointingHandCursor
                                            onClicked: if (!sysInfoProc.running) sysInfoProc.running = true
                                        }
                                    }
                                }
                            }

                                // ── Bento grid: hardware stat cards ───────────────────
                            GridLayout {
                                Layout.fillWidth: true
                                columns: 2
                                columnSpacing: 10
                                rowSpacing: 10

                                SysStatCard {
                                    glyph: ""
                                    title: "Processor"
                                    value: sysInfoRoot.info.CPU || "—"
                                }

                                // GPU cards — ordered NPU → iGPU → dGPU(s), valued by vendor
                                Repeater {
                                    model: sysInfoRoot.gpuCards
                                    SysStatCard {
                                        required property var modelData
                                        glyph:  modelData.glyph
                                        title:  modelData.title
                                        value:  modelData.value
                                    }
                                }

                                SysStatCard {
                                    glyph: ""
                                    title: "Memory"
                                    value: sysInfoRoot.info.RAM || "—"
                                    progress: parseInt(sysInfoRoot.info.RAMPCT || "0") / 100
                                }
                                SysStatCard {
                                    glyph: "󰉋"
                                    title: "Storage"
                                    value: sysInfoRoot.info.DISK || "—"
                                    progress: parseInt(sysInfoRoot.info.DISKPCT || "0") / 100
                                }
                            }

                            // ── Detail strip: smaller chip-style facts ────────────
                            Flow {
                                Layout.fillWidth: true
                                Layout.topMargin: 4
                                spacing: 8

                                SysChip { glyph: "";  label: "Shell"; value: sysInfoRoot.info.SHELL || "—"
                                    showChange: true
                                    onChangeRequested: if (!shellSwitchProc.running) shellSwitchProc.running = true
                                }

                                // Display chips — one per monitor (name + resolution@hz)
                                Repeater {
                                    model: (sysInfoRoot.info._displays && sysInfoRoot.info._displays.length > 0)
                                           ? sysInfoRoot.info._displays
                                           : [{ name: "Display", res: sysInfoRoot.info.RES || "—" }]
                                    SysChip {
                                        required property var modelData
                                        glyph: "󰍹"
                                        label: modelData.name || "Display"
                                        value: modelData.res  || "—"
                                    }
                                }

                                SysChip { glyph: "󰏖"; label: "Packages"; value: sysInfoRoot.info.PKGS || "—" }
                                SysChip { glyph: "󰟀"; label: "Host";     value: sysInfoRoot.info.HOST || "—" }
                            }

                                        Item { height: 4 }
                                    }
                                }

                                // ── Hotspot sub-tab ──────────────────────────
                                CCScrollPane {
                                    ColumnLayout {
                                        id: hsTab
                                        width: parent.width
                                        spacing: 12

                                        property string ssid: ""
                                        property string pass: ""
                                        property bool loaded: false
                                        property bool dirty: false
                                        property bool saved: false
                                        property bool reveal: false
                                        // WPA2 keys must be 8-63 chars. An empty key is legal
                                        // (the toggle script falls back to its default), so only
                                        // flag a non-empty value that is out of range.
                                        readonly property bool keyBad: hsPassTI.text.length > 0
                                            && (hsPassTI.text.length < 8 || hsPassTI.text.length > 63)

                                        function save() {
                                            hsWriteProc.command = ["bash", "-c",
                                                "umask 022; mkdir -p \"$HOME/.config/hyprcandy\"; " +
                                                "{ printf '# HyprCandy hotspot credentials. Edit here or Control Center \u25b8 System \u25b8 Hotspot.\\n'; " +
                                                "printf 'SSID_OVR=%q\\n' \"$0\"; printf 'PASSWORD_OVR=%q\\n' \"$1\"; } " +
                                                "> \"$HOME/.config/hyprcandy/hotspot.conf\"",
                                                hsSsidTI.text.trim(), hsPassTI.text]
                                            hsWriteProc.running = true
                                        }

                                        // Read the existing config (first time the sub-tab opens).
                                        // Source it exactly like hotspot-toggle.sh does, so the
                                        // editor shows the literal values the AP will use (handles
                                        // the %q escaping the Save writes).
                                        Process {
                                            id: hsReadProc
                                            running: false
                                            command: ["bash", "-c",
                                                "SSID_OVR=\"\" PASSWORD_OVR=\"\"; " +
                                                ". \"$HOME/.config/hyprcandy/hotspot.conf\" 2>/dev/null; " +
                                                "printf 'SSID\\t%s\\nPASS\\t%s\\n' \"$SSID_OVR\" \"$PASSWORD_OVR\""]
                                            stdout: SplitParser {
                                                splitMarker: "\n"
                                                onRead: function (line) {
                                                    if (line.startsWith("SSID\t"))      hsTab.ssid = line.slice(5)
                                                    else if (line.startsWith("PASS\t")) hsTab.pass = line.slice(5)
                                                }
                                            }
                                            onExited: {
                                                hsSsidTI.text = hsTab.ssid
                                                hsPassTI.text = hsTab.pass
                                                hsTab.loaded = true
                                                hsTab.dirty  = false
                                            }
                                        }
                                        Process {
                                            id: hsWriteProc
                                            running: false
                                            onExited: { hsTab.saved = true; hsTab.dirty = false; hsTab.loaded = true }
                                        }
                                        Connections {
                                            target: sysSubStack
                                            function onCurrentIndexChanged() {
                                                if (sysSubStack.currentIndex === 1 && !hsTab.loaded && !hsReadProc.running)
                                                    hsReadProc.running = true
                                            }
                                        }
                                        
                                        Text {
                                            Layout.fillWidth: true
                                            text: "Set the network name and password this machine broadcasts when the hotspot is on. " +
                                                  "Changes apply the next time the hotspot is turned on. Leave the name blank to " +
                                                  "auto-name it from your current network."
                                            wrapMode: Text.WordWrap
                                            color: Qt.rgba(Theme.cOnSurf.r, Theme.cOnSurf.g, Theme.cOnSurf.b, 0.7)
                                            font.family: Config.labelFont; font.pixelSize: 11
                                        }

                                        // Name field
                                        RowLayout {
                                            Layout.fillWidth: true; spacing: 8
                                            Text { text: "Name"; color: Theme.cOnSurf
                                                font.family: Config.labelFont; font.pixelSize: 13; Layout.preferredWidth: 46 }
                                            Rectangle {
                                                Layout.fillWidth: true; height: 30; radius: 7
                                                color: Qt.rgba(Theme.cOnSecondary.r, Theme.cOnSecondary.g, Theme.cOnSecondary.b, 0.85)
                                                border.width: 1
                                                border.color: hsSsidTI.activeFocus
                                                    ? Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.6)
                                                    : Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.2)
                                                Behavior on border.color { ColorAnimation { duration: 120 } }
                                                TextInput {
                                                    id: hsSsidTI
                                                    anchors { fill: parent; margins: 8 }
                                                    color: Theme.cPrimary
                                                    selectionColor: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.10)
                                                    font.family: Config.labelFont; font.pixelSize: 12
                                                    verticalAlignment: TextInput.AlignVCenter; clip: true
                                                    onTextChanged: { hsTab.dirty = true; hsTab.saved = false }
                                                }
                                                Text {
                                                    visible: hsSsidTI.text.length === 0 && !hsSsidTI.activeFocus
                                                    anchors { left: parent.left; leftMargin: 8; verticalCenter: parent.verticalCenter }
                                                    text: "Auto (<network>-HS)"; color: Qt.rgba(Theme.cOnSurf.r, Theme.cOnSurf.g, Theme.cOnSurf.b, 0.4)
                                                    font.family: Config.labelFont; font.pixelSize: 12
                                                }
                                            }
                                        }

                                        // Key field + reveal toggle
                                        RowLayout {
                                            Layout.fillWidth: true; spacing: 8
                                            Text { text: "Key"; color: Theme.cOnSurf
                                                font.family: Config.labelFont; font.pixelSize: 13; Layout.preferredWidth: 46 }
                                            Rectangle {
                                                Layout.fillWidth: true; height: 30; radius: 7
                                                color: Qt.rgba(Theme.cOnSecondary.r, Theme.cOnSecondary.g, Theme.cOnSecondary.b, 0.85)
                                                border.width: 1
                                                border.color: hsPassTI.activeFocus
                                                    ? Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.6)
                                                    : Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.2)
                                                Behavior on border.color { ColorAnimation { duration: 120 } }
                                                TextInput {
                                                    id: hsPassTI
                                                    anchors { left: parent.left; right: hsReveal.left; top: parent.top; bottom: parent.bottom }
                                                    anchors.leftMargin: 8; anchors.rightMargin: 30
                                                    color: Theme.cPrimary
                                                    selectionColor: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.10)
                                                    echoMode: hsTab.reveal ? TextInput.Normal : TextInput.Password
                                                    font.family: Config.labelFont; font.pixelSize: 12
                                                    verticalAlignment: TextInput.AlignVCenter; clip: true
                                                    onTextChanged: { hsTab.dirty = true; hsTab.saved = false }
                                                }
                                                Rectangle {
                                                    id: hsReveal
                                                    anchors { right: parent.right; rightMargin: 4; verticalCenter: parent.verticalCenter }
                                                    width: 22; height: 22; radius: 5
                                                    color: hsRevealMa.containsMouse
                                                        ? Qt.rgba(Theme.cOnSecondary.r, Theme.cOnSecondary.g, Theme.cOnSecondary.b, 0.6) : "transparent"
                                                    Text {
                                                        anchors.centerIn: parent
                                                        text: hsTab.reveal ? "\u{F06E}" : "\u{F070}"
                                                        font.family: Config.fontFamily; font.pixelSize: 12
                                                        color: Theme.cPrimary
                                                    }
                                                    MouseArea { id: hsRevealMa; anchors.fill: parent; hoverEnabled: true
                                                        cursorShape: Qt.PointingHandCursor
                                                        onClicked: hsTab.reveal = !hsTab.reveal }
                                                }
                                                Text {
                                                    visible: hsPassTI.text.length === 0 && !hsPassTI.activeFocus
                                                    anchors { left: parent.left; leftMargin: 8; verticalCenter: parent.verticalCenter }
                                                    text: "hyprcandy123 (default)"; color: Qt.rgba(Theme.cOnSurf.r, Theme.cOnSurf.g, Theme.cOnSurf.b, 0.4)
                                                    font.family: Config.labelFont; font.pixelSize: 12
                                                }
                                            }
                                        }

                                        // Save row
                                        RowLayout {
                                            Layout.fillWidth: true; spacing: 10
                                            Rectangle {
                                                Layout.preferredWidth: hsSaveLbl.implicitWidth + 24; height: 30; radius: 8
                                                color: hsTab.dirty && !hsTab.keyBad
                                                    ? (hsSaveMa.containsMouse ? Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.9) : Theme.cPrimary)
                                                    : Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.25)
                                                Behavior on color { ColorAnimation { duration: 120 } }
                                                Text { id: hsSaveLbl; anchors.centerIn: parent
                                                    text: "Save"
                                                    color: hsTab.dirty && !hsTab.keyBad ? Theme.cOnSecondary : Qt.rgba(Theme.cOnSecondary.r, Theme.cOnSecondary.g, Theme.cOnSecondary.b, 0.5)
                                                    font.family: Config.labelFont; font.pixelSize: 12; font.weight: Font.DemiBold }
                                                MouseArea { id: hsSaveMa; anchors.fill: parent; hoverEnabled: true
                                                    enabled: hsTab.dirty && !hsTab.keyBad; cursorShape: hsTab.dirty && !hsTab.keyBad ? Qt.PointingHandCursor : Qt.ArrowCursor
                                                    onClicked: hsTab.save() }
                                            }
                                            Text {
                                                Layout.fillWidth: true
                                                text: hsTab.keyBad
                                                      ? "Key must be 8–63 characters"
                                                      : (hsTab.saved ? "Saved — applies on next hotspot start" : "")
                                                color: hsTab.keyBad
                                                      ? Theme.cErr
                                                      : Qt.rgba(Theme.cOnSurf.r, Theme.cOnSurf.g, Theme.cOnSurf.b, 0.6)
                                                font.family: Config.labelFont; font.pixelSize: 11
                                            }
                                        }

                                        Item { height: 4 }
                                    }
                                }

                                // ── SSH sub-tab ──────────────────────────────────
                                Item {
                                    id: sshPage
                                    clip: true

                                    // ── backing state ───────────────────────────
                                    property var  hosts: []
                                    property string statusText: ""
                                    property bool sshdActive: false
                                    property bool sshdEnabled: false
                                    property bool sshdMissing: false
                                    property string sshdUnit: ""
                                    // add/edit form: -1 = closed, -2 = new entry, >= 0 = editing hosts[i]
                                    property int  editingIndex: -1
                                    property string fName: ""
                                    property string fHost: ""
                                    property string fUser: ""
                                    property string fPort: ""
                                    property string fIdent: ""

                                    function refreshAll() {
                                        _sshdStatusProc.running = false; _sshdStatusProc.running = true
                                        _sshHostsProc.running  = false; _sshHostsProc.running  = true
                                    }
                                    function openAdd() {
                                        fName = ""; fHost = ""; fUser = ""; fPort = ""; fIdent = ""
                                        statusText = ""
                                        editingIndex = -2
                                    }
                                    function openEdit(i) {
                                        var h = hosts[i]
                                        if (!h) return
                                        fName = h.name; fHost = h.hostname; fUser = h.user
                                        fPort = h.port; fIdent = h.identity
                                        statusText = ""
                                        editingIndex = i
                                    }
                                    function submitForm() {
                                        var name = fName.trim(), host = fHost.trim()
                                        var user = fUser.trim(), port = fPort.trim(), ident = fIdent.trim()
                                        if (name === "") { statusText = "err — host name required"; return }
                                        _sshMutateProc.command = editingIndex >= 0
                                            ? [scriptDir + "/ssh-config.sh", "edit", hosts[editingIndex].name,
                                               name, host, user, port, ident]
                                            : [scriptDir + "/ssh-config.sh", "add", name, host, user, port, ident]
                                        _sshMutateProc.running = false
                                        _sshMutateProc.running = true
                                    }
                                    function removeHost(name) {
                                        _sshMutateProc.command = [scriptDir + "/ssh-config.sh", "remove", name]
                                        _sshMutateProc.running = false
                                        _sshMutateProc.running = true
                                    }
                                    function connectHost(alias) {
                                        _sshConnectProc.command = [scriptDir + "/ssh-connect.sh", alias]
                                        _sshConnectProc.running = false
                                        _sshConnectProc.running = true
                                    }

                                    Component.onCompleted: refreshAll()

                                    // Pick up external sshd / ~/.ssh/config changes: re-read when the
                                    // SSH sub-tab is entered and when the CC re-opens onto it (same
                                    // freshness contract as the GitHub tab).
                                    Connections {
                                        target: sysSubStack
                                        function onCurrentIndexChanged() {
                                            if (sysSubStack.currentIndex === 2) sshPage.refreshAll()
                                        }
                                    }
                                    Connections {
                                        target: ControlCenterState
                                        function onVisibleChanged() {
                                            if (ControlCenterState.visible && sysSubStack.currentIndex === 2)
                                                sshPage.refreshAll()
                                        }
                                    }

                                    CCScrollPane {
                                        // Plain-Item page: Layout.* is inert here, so size via anchors
                                        anchors.fill: parent

                                        // ── Header: title + actions ─────────────
                                        RowLayout {
                                            Layout.fillWidth: true
                                            spacing: 8
                                            Text {
                                                text: "󰌍 SSH"
                                                color: Theme.cOnSurf
                                                font.family: Config.labelFont; font.pixelSize: 15; font.weight: Font.Bold
                                            }
                                            Item { Layout.fillWidth: true }
                                            CCPillBtn { text: "⟳ Refresh"; onClicked: sshPage.refreshAll() }
                                            CCPillBtn { text: "＋ Add Host"; active: true; onClicked: sshPage.openAdd() }
                                        }
                                        Text {
                                            Layout.fillWidth: true
                                            visible: sshPage.statusText !== ""
                                            text: sshPage.statusText
                                            color: sshPage.statusText.indexOf("err") === 0 ? Theme.cTertiary : Theme.cPrimary
                                            opacity: 0.8
                                            font.family: Config.labelFont; font.pixelSize: 11
                                            wrapMode: Text.Wrap
                                        }

                                        // ── Remote Login (sshd) ────────────────
                                        CCSection { text: "Remote Login" }
                                        Text {
                                            Layout.fillWidth: true
                                            text: "Lets other machines connect TO this computer over SSH (the sshd service). Leave off unless you need it. Toggling asks for authorisation."
                                            color: Theme.cOnSurf; opacity: 0.65
                                            font.family: Config.labelFont; font.pixelSize: 10
                                            wrapMode: Text.Wrap
                                        }
                                        CCToggle {
                                            id: sshdToggle
                                            label: "Allow SSH connections"
                                            value: sshPage.sshdActive
                                            onToggled: function (v) {
                                                sshPage.statusText = v ? "Enabling sshd… (authorisation prompt may appear)" : "Disabling sshd…"
                                                _sshdToggleProc.command = [scriptDir + "/sshd.sh", v ? "on" : "off"]
                                                _sshdToggleProc.running = false
                                                _sshdToggleProc.running = true
                                            }
                                        }
                                        Text {
                                            visible: !sshPage.sshdMissing
                                            Layout.fillWidth: true
                                            text: "Unit: " + sshPage.sshdUnit + "   •   "
                                                 + (sshPage.sshdActive ? "running" : "stopped")
                                                 + "   •   at boot: " + (sshPage.sshdEnabled ? "enabled" : "disabled")
                                            color: Theme.cPrimary; opacity: 0.7
                                            font.family: Config.labelFont; font.pixelSize: 10
                                        }
                                        Text {
                                            visible: sshPage.sshdMissing
                                            Layout.fillWidth: true
                                            text: "No ssh (sshd) service found — install openssh-server to enable Remote Login."
                                            color: Theme.cTertiary; opacity: 0.85
                                            font.family: Config.labelFont; font.pixelSize: 10
                                            wrapMode: Text.Wrap
                                        }

                                        // ── Saved hosts (~/.ssh/config) ────────
                                        CCSection { text: "Saved Hosts" }
                                        Text {
                                            Layout.fillWidth: true
                                            text: "Shortcuts to machines YOU connect to, stored in ~/.ssh/config. Connect opens your terminal running ssh."
                                            color: Theme.cOnSurf; opacity: 0.65
                                            font.family: Config.labelFont; font.pixelSize: 10
                                            wrapMode: Text.Wrap
                                        }
                                        Text {
                                            visible: sshPage.hosts.length === 0
                                            Layout.fillWidth: true
                                            text: "No Host entries yet — press ＋ Add Host to create one."
                                            color: Theme.cPrimary; opacity: 0.7
                                            font.family: Config.labelFont; font.pixelSize: 11
                                        }
                                        Repeater {
                                            model: sshPage.hosts
                                            delegate: Rectangle {
                                                required property var modelData
                                                required property int index
                                                Layout.fillWidth: true
                                                implicitHeight: 56
                                                radius: 10
                                                color: hostHover.containsMouse
                                                    ? Qt.rgba(Theme.cSurfaceTint.r, Theme.cSurfaceTint.g, Theme.cSurfaceTint.b, 0.45)
                                                    : Qt.rgba(Theme.cOnSecondary.r, Theme.cOnSecondary.g, Theme.cOnSecondary.b, 0.22)
                                                border.width: 1
                                                border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.15)
                                                Behavior on color { ColorAnimation { duration: 120 } }

                                                RowLayout {
                                                    anchors { fill: parent; leftMargin: 12; rightMargin: 8 }
                                                    spacing: 8
                                                    Column {
                                                        Layout.fillWidth: true
                                                        spacing: 2
                                                        Text {
                                                            width: parent.width
                                                            text: "󰋁 " + modelData.name
                                                            color: Theme.cOnSurf
                                                            font.family: Config.labelFont; font.pixelSize: 13; font.weight: Font.DemiBold
                                                            elide: Text.ElideRight
                                                        }
                                                        Text {
                                                            width: parent.width
                                                            text: {
                                                                var h = modelData
                                                                var dest = ((h.user ? h.user + "@" : "") + (h.hostname || "") + (h.port ? ":" + h.port : ""))
                                                                if (dest === "") dest = "(alias only — no HostName set)"
                                                                return dest + (h.identity ? "   •   " + h.identity : "")
                                                            }
                                                            color: Theme.cPrimary; opacity: 0.7
                                                            font.family: Config.labelFont; font.pixelSize: 10
                                                            elide: Text.ElideRight
                                                        }
                                                    }
                                                    CCPillBtn { text: "󰈀 Connect"; active: true; onClicked: sshPage.connectHost(modelData.name) }
                                                    CCPillBtn { text: "Edit"; onClicked: sshPage.openEdit(index) }
                                                    CCPillBtn { text: "Remove"; onClicked: sshPage.removeHost(modelData.name) }
                                                }
                                                MouseArea { id: hostHover; anchors.fill: parent; hoverEnabled: true; acceptedButtons: Qt.NoButton }
                                            }
                                        }

                                        Item { height: 12 }
                                    }

                                    // ── Add / edit overlay form ──────────────────
                                    Rectangle {
                                        anchors.fill: parent
                                        visible: sshPage.editingIndex !== -1
                                        color: Qt.rgba(0, 0, 0, 0.35)
                                        Rectangle {
                                            anchors.centerIn: parent
                                            width: Math.min(470, parent.width - 24)
                                            height: formCol.implicitHeight + 28
                                            radius: 12
                                            color: Qt.rgba(Theme.cOnSecondary.r, Theme.cOnSecondary.g, Theme.cOnSecondary.b, 0.92)
                                            border.width: 1
                                            border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.3)
                                            ColumnLayout {
                                                id: formCol
                                                anchors { fill: parent; margins: 14 }
                                                spacing: 6
                                                Text {
                                                    text: sshPage.editingIndex === -2 ? "Add SSH Host" : "Edit Host: " + (sshPage.hosts[sshPage.editingIndex] ? sshPage.hosts[sshPage.editingIndex].name : "")
                                                    color: Theme.cOnSurf
                                                    font.family: Config.labelFont; font.pixelSize: 14; font.weight: Font.Bold
                                                }
                                                CCEntryRow { label: "Name";         value: sshPage.fName;  onApplied: function (v) { sshPage.fName = v } }
                                                CCEntryRow { label: "HostName";     value: sshPage.fHost;  onApplied: function (v) { sshPage.fHost = v } }
                                                CCEntryRow { label: "User";         value: sshPage.fUser;  onApplied: function (v) { sshPage.fUser = v } }
                                                CCEntryRow { label: "Port";         value: sshPage.fPort;  onApplied: function (v) { sshPage.fPort = v } }
                                                CCEntryRow { label: "IdentityFile"; value: sshPage.fIdent; onApplied: function (v) { sshPage.fIdent = v } }
                                                Text {
                                                    Layout.fillWidth: true
                                                    text: "Only Name is required — the rest are optional (HostName = address/IP, IdentityFile = e.g. ~/.ssh/id_ed25519). Press Enter in a field to accept it."
                                                    color: Theme.cOnSurf; opacity: 0.6
                                                    font.family: Config.labelFont; font.pixelSize: 10
                                                    wrapMode: Text.Wrap
                                                }
                                                RowLayout {
                                                    Layout.fillWidth: true; spacing: 6
                                                    Item { Layout.fillWidth: true }
                                                    CCPillBtn { text: "Cancel"; onClicked: sshPage.editingIndex = -1 }
                                                    CCPillBtn { text: "Save"; active: true; onClicked: sshPage.submitForm() }
                                                }
                                            }
                                        }
                                    }

                                    // ── Processes ──────────────────────────────
                                    Process {
                                        id: _sshdStatusProc
                                        running: false
                                        command: [scriptDir + "/sshd.sh", "status"]
                                        stdout: StdioCollector {
                                            onStreamFinished: {
                                                var kv = {}
                                                text.trim().split(/\s+/).forEach(function (t) {
                                                    var i = t.indexOf("=")
                                                    if (i > 0) kv[t.slice(0, i)] = t.slice(i + 1)
                                                })
                                                sshPage.sshdUnit = kv.unit || "none"
                                                sshPage.sshdActive = kv.active === "active"
                                                sshPage.sshdEnabled = kv.enabled === "enabled"
                                                sshPage.sshdMissing = sshPage.sshdUnit === "none"
                                                // Re-sync the pill even after its binding was broken by a click
                                                sshdToggle.value = sshPage.sshdActive
                                                _sshdStatusProc.running = false
                                            }
                                        }
                                    }
                                    Process {
                                        id: _sshdToggleProc
                                        running: false
                                        onExited: { _sshdStatusProc.running = true; _sshdToggleProc.running = false }
                                    }
                                    Process {
                                        id: _sshHostsProc
                                        running: false
                                        command: [scriptDir + "/ssh-config.sh", "list"]
                                        stdout: StdioCollector {
                                            onStreamFinished: {
                                                try { sshPage.hosts = JSON.parse(text.trim() || "[]") }
                                                catch (e) { sshPage.hosts = [] }
                                                _sshHostsProc.running = false
                                            }
                                        }
                                    }
                                    Process {
                                        id: _sshMutateProc
                                        running: false
                                        stdout: StdioCollector {
                                            onStreamFinished: {
                                                var out = text.trim()
                                                sshPage.statusText = out
                                                if (out.indexOf("ok") === 0) sshPage.editingIndex = -1
                                            }
                                        }
                                        onExited: { _sshHostsProc.running = true; _sshMutateProc.running = false }
                                    }
                                    Process {
                                        id: _sshConnectProc
                                        running: false
                                        stdout: StdioCollector {
                                            onStreamFinished: { sshPage.statusText = text.trim() }
                                        }
                                        onExited: running = false
                                    }
                                } // ── end SSH sub-tab ──

                                // ── Input sub-tab ─────────────────────────────────────────
                                CCScrollPane {
                                    id: inputPage
                                    property var vals: ({})
                                    property var dirty: ({})
                                    property bool loaded: false
                                    property bool confirmReset: false
                                    property bool resyncAfterReload: false
                                    property string status: ""

                                    // Rows read and write through these helpers. `vals` is
                                    // replaced wholesale instead of mutated: a plain JS object
                                    // change would not notify the control bindings.
                                    function str(k) { return String(inputPage.vals[k] ?? "") }
                                    function bool(k) { return String(inputPage.vals[k] ?? "") === "true" }
                                    function num(k) { const f = parseFloat(inputPage.vals[k]); return isNaN(f) ? 0 : f }
                                    function opt(k, l) { return { key: k, label: l } }

                                    function apply(k, v) {
                                        const s = String(v)
                                        if (String(inputPage.vals[k] ?? "") === s) return
                                        const nv = Object.assign({}, inputPage.vals); nv[k] = s
                                        const nd = Object.assign({}, inputPage.dirty); nd[k] = s
                                        inputPage.vals = nv
                                        inputPage.dirty = nd
                                        inputPage.status = "Applying…"
                                        inputFlushTimer.restart()
                                    }

                                    function flush() {
                                        const keys = Object.keys(inputPage.dirty)
                                        if (keys.length === 0) { inputPage.status = ""; return }
                                        // A write already in flight wins: keep the pending
                                        // values and re-arm so nothing is dropped.
                                        if (_inputWriteProc.running) { inputFlushTimer.restart(); return }
                                        const args = [scriptDir + "/hyprland-lua-state.sh", "set-all"]
                                        for (const k of keys) args.push(k + "=" + String(inputPage.dirty[k]))
                                        inputPage.dirty = {}
                                        _inputWriteProc.command = args
                                        _inputWriteProc.running = true
                                    }

                                    // One row per Hyprland input option. Labels are the UI's
                                    // own; option keys, types and bounds live in the helper
                                    // script's registry, which also clamps every write, so a
                                    // control here cannot produce a value Hyprland rejects.
                                    readonly property var rows: [
                                        { k: "kb_layout",     sec: "Keyboard", label: "Layout",      kind: "entry" },
                                        { k: "kb_variant",    sec: "Keyboard", label: "Variant",     kind: "entry" },
                                        { k: "kb_model",      sec: "Keyboard", label: "Model",       kind: "entry" },
                                        { k: "kb_options",    sec: "Keyboard", label: "Options",     kind: "entry" },
                                        { k: "kb_rules",      sec: "Keyboard", label: "Rules",       kind: "entry" },
                                        { k: "kb_file",       sec: "Keyboard", label: "Keymap file", kind: "entry" },
                                        { k: "numlock_by_default", sec: "Keyboard", label: "Numlock", kind: "toggle" },
                                        { k: "repeat_rate",  sec: "Keyboard", label: "Repeat rate",  kind: "slider", from: 0, to: 200, step: 1 },
                                        { k: "repeat_delay", sec: "Keyboard", label: "Repeat delay", kind: "slider", from: 0, to: 2000, step: 10 },
                                        { k: "resolve_binds_by_sym", sec: "Keyboard", label: "Bind by symbol", kind: "toggle" },

                                        { k: "sensitivity", sec: "Pointer", label: "Sensitivity", kind: "slider", from: -1, to: 1, step: 0.05, decimals: 2 },
                                        { k: "accel_profile", sec: "Pointer", label: "Accel profile", kind: "seg", opts: [inputPage.opt("", "Default"), inputPage.opt("adaptive", "Adaptive"), inputPage.opt("flat", "Flat"), inputPage.opt("custom", "Custom")] },
                                        { k: "rotation", sec: "Pointer", label: "Rotation", kind: "slider", from: 0, to: 359, step: 1 },
                                        { k: "left_handed", sec: "Pointer", label: "Left-handed", kind: "toggle" },
                                        { k: "force_no_accel", sec: "Pointer", label: "Force no accel", kind: "toggle" },

                                        { k: "follow_mouse", sec: "Focus", label: "Follow mouse", kind: "seg", opts: [inputPage.opt("0", "Off"), inputPage.opt("1", "Standard"), inputPage.opt("2", "Force"), inputPage.opt("3", "At rate")] },
                                        { k: "follow_mouse_threshold", sec: "Focus", label: "Focus dist", kind: "slider", from: 0, to: 500, step: 1 },
                                        { k: "follow_mouse_shrink", sec: "Focus", label: "Hitbox shrink", kind: "slider", from: 0, to: 300, step: 1 },
                                        { k: "mouse_refocus", sec: "Focus", label: "Mouse refocus", kind: "toggle" },
                                        { k: "float_switch_override_focus", sec: "Focus", label: "Float switch", kind: "seg", opts: [inputPage.opt("0", "Off"), inputPage.opt("1", "Tile"), inputPage.opt("2", "Tile+float")] },
                                        { k: "focus_on_close", sec: "Focus", label: "Focus on close", kind: "seg", opts: [inputPage.opt("0", "Next"), inputPage.opt("1", "Under cursor"), inputPage.opt("2", "Recent")] },
                                        { k: "swallow_focus_click", sec: "Focus", label: "Swallow click", kind: "toggle" },
                                        { k: "special_fallthrough", sec: "Focus", label: "Fallthrough", kind: "toggle" },

                                        { k: "natural_scroll", sec: "Scrolling", label: "Natural scroll", kind: "toggle" },
                                        { k: "scroll_factor", sec: "Scrolling", label: "Scroll factor", kind: "slider", from: 0, to: 100, step: 0.1, decimals: 1 },
                                        { k: "scroll_button", sec: "Scrolling", label: "Scroll button", kind: "slider", from: 0, to: 300, step: 1 },
                                        { k: "scroll_button_lock", sec: "Scrolling", label: "Button lock", kind: "toggle" },
                                        { k: "scroll_method", sec: "Scrolling", label: "Scroll method", kind: "seg", opts: [inputPage.opt("", "Default"), inputPage.opt("2fg", "2 fingers"), inputPage.opt("edge", "Edge"), inputPage.opt("on_button_down", "On button"), inputPage.opt("no_scroll", "None")] },
                                        { k: "scroll_points", sec: "Scrolling", label: "Scroll points", kind: "entry" },
                                        { k: "emulate_discrete_scroll", sec: "Scrolling", label: "Discrete scroll", kind: "seg", opts: [inputPage.opt("0", "Off"), inputPage.opt("1", "Non-standard"), inputPage.opt("2", "Force")] },
                                        { k: "off_window_axis_events", sec: "Scrolling", label: "Off-window axis", kind: "seg", opts: [inputPage.opt("0", "Ignore"), inputPage.opt("1", "Out-of-bounds"), inputPage.opt("2", "Fake closest"), inputPage.opt("3", "Warp")] },

                                        { k: "touchpad_natural_scroll", sec: "Touchpad", label: "Natural scroll", kind: "toggle" },
                                        { k: "touchpad_scroll_factor", sec: "Touchpad", label: "Scroll factor", kind: "slider", from: 0, to: 100, step: 0.1, decimals: 1 },
                                        { k: "touchpad_tap_to_click", sec: "Touchpad", label: "Tap to click", kind: "toggle" },
                                        { k: "touchpad_tap_and_drag", sec: "Touchpad", label: "Tap and drag", kind: "toggle" },
                                        { k: "touchpad_drag_lock", sec: "Touchpad", label: "Drag lock", kind: "seg", opts: [inputPage.opt("0", "Off"), inputPage.opt("1", "Timeout"), inputPage.opt("2", "Sticky")] },
                                        { k: "touchpad_drag_3fg", sec: "Touchpad", label: "3-finger drag", kind: "seg", opts: [inputPage.opt("0", "Off"), inputPage.opt("1", "Touchpad"), inputPage.opt("2", "Any")] },
                                        { k: "touchpad_tap_button_map", sec: "Touchpad", label: "Tap button map", kind: "seg", opts: [inputPage.opt("", "Default"), inputPage.opt("lrm", "L R M"), inputPage.opt("lmr", "L M R")] },
                                        { k: "touchpad_clickfinger_behavior", sec: "Touchpad", label: "Clickfinger", kind: "toggle" },
                                        { k: "touchpad_middle_button_emulation", sec: "Touchpad", label: "Middle emul.", kind: "toggle" },
                                        { k: "touchpad_disable_while_typing", sec: "Touchpad", label: "Off while typing", kind: "toggle" },
                                        { k: "touchpad_flip_x", sec: "Touchpad", label: "Flip X", kind: "toggle" },
                                        { k: "touchpad_flip_y", sec: "Touchpad", label: "Flip Y", kind: "toggle" },

                                        { k: "touchdevice_enabled", sec: "Touchscreen", label: "Enabled", kind: "toggle" },
                                        { k: "touchdevice_output", sec: "Touchscreen", label: "Output", kind: "entry" },
                                        { k: "touchdevice_transform", sec: "Touchscreen", label: "Transform", kind: "slider", from: 0, to: 6, step: 1 },

                                        { k: "virtualkeyboard_release_pressed_on_close", sec: "Virtual keyboard", label: "Release keys", kind: "toggle" },
                                        { k: "virtualkeyboard_share_states", sec: "Virtual keyboard", label: "Share states", kind: "seg", opts: [inputPage.opt("0", "No"), inputPage.opt("1", "Yes"), inputPage.opt("2", "Unless IME")] },

                                        { k: "tablet_enabled", sec: "Tablet", label: "Enabled", kind: "toggle" },
                                        { k: "tablet_output", sec: "Tablet", label: "Output", kind: "entry" },
                                        { k: "tablet_transform", sec: "Tablet", label: "Transform", kind: "slider", from: 0, to: 6, step: 1 },
                                        { k: "tablet_left_handed", sec: "Tablet", label: "Left-handed", kind: "toggle" },
                                        { k: "tablet_relative_input", sec: "Tablet", label: "Relative", kind: "toggle" },
                                        { k: "tablet_absolute_region_position", sec: "Tablet", label: "Absolute region", kind: "toggle" },
                                    ]

                                    ColumnLayout {
                                        width: parent.width
                                        spacing: 10

                                        CCSection {
                                            text: "Input"
                                            actionText: inputPage.confirmReset ? "Confirm reset" : "Reset overrides"
                                            onActionClicked: {
                                                // Two-step: the pill asks once, then arms for 4s.
                                                if (!inputPage.confirmReset) {
                                                    inputPage.confirmReset = true
                                                    inputResetExpire.restart()
                                                    return
                                                }
                                                inputPage.confirmReset = false
                                                inputPage.status = "Restoring defaults…"
                                                _inputClearProc.running = true
                                            }
                                        }
                                        // Busy indicator only — shown while a write/reload is in flight.
                                        Text {
                                            Layout.fillWidth: true
                                            visible: inputPage.status !== ""
                                            text: inputPage.status
                                            color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.75)
                                            font.family: Config.labelFont; font.pixelSize: 11
                                            wrapMode: Text.WordWrap
                                        }
                                        // Every registered option gets a row; the control type
                                        // (and its bounds) come from the row model.
                                        Repeater {
                                            model: inputPage.rows
                                            delegate: ColumnLayout {
                                                required property var modelData
                                                required property int index
                                                Layout.fillWidth: true
                                                spacing: 10

                                                // Heading once per section: on its first row only.
                                                CCSection {
                                                    visible: index === 0
                                                        || inputPage.rows[index - 1].sec !== modelData.sec
                                                    text: modelData.sec
                                                }
                                                InputRow {
                                                    optKey: modelData.k
                                                    title: modelData.label
                                                    kind: modelData.kind
                                                    from: modelData.from ?? 0
                                                    to: modelData.to ?? 1
                                                    step: modelData.step ?? 1
                                                    decimals: modelData.decimals ?? 0
                                                    options: modelData.opts ?? []
                                                    text: inputPage.str(modelData.k)
                                                    flag: inputPage.bool(modelData.k)
                                                    number: inputPage.num(modelData.k)
                                                    choice: inputPage.str(modelData.k)
                                                    onCommitted: function (k, v) { inputPage.apply(k, v) }
                                                }
                                            }
                                        }
                                    }

                                    // ── Plumbing ──────────────────────────────────────────────
                                    // Seeded when the sub-tab is first shown, and again whenever
                                    // the CC lands on it, so external changes are picked up.
                                    Connections {
                                        target: sysSubStack
                                        function onCurrentIndexChanged() {
                                            if (sysSubStack.currentIndex === 3 && !inputPage.loaded && !_inputGetProc.running)
                                                _inputGetProc.running = true
                                        }
                                    }

                                    readonly property bool _tabVisible: ccWin.visible
                                        && ccTabSettings.activeTab === 9 && ccTabSettings.activeSysSubTab === 3
                                    on_TabVisibleChanged: {
                                        if (inputPage._tabVisible && !_inputGetProc.running && !_inputWriteProc.running
                                                && Object.keys(inputPage.dirty).length === 0)
                                            _inputGetProc.running = true
                                    }

                                    // Debounced: a burst of control changes becomes one write
                                    // followed by one reload, so dragging a slider cannot spawn
                                    // a reload per pixel.
                                    Timer {
                                        id: inputFlushTimer
                                        interval: 400
                                        onTriggered: inputPage.flush()
                                    }
                                    Timer {
                                        id: inputReloadTimer
                                        interval: 250
                                        onTriggered: _inputReloadProc.running = true
                                    }
                                    Timer {
                                        id: inputResetExpire
                                        interval: 4000
                                        onTriggered: inputPage.confirmReset = false
                                    }

                                    Process {
                                        id: _inputGetProc
                                        running: false
                                        command: [scriptDir + "/hyprland-lua-state.sh", "input-get"]
                                        property var lines: []
                                        onRunningChanged: if (running) lines = []
                                        stdout: SplitParser {
                                            splitMarker: "\n"
                                            onRead: function (l) { if (l.trim() !== "") _inputGetProc.lines.push(l) }
                                        }
                                        onExited: {
                                            running = false
                                            const nv = ({})
                                            for (const l of _inputGetProc.lines) {
                                                const c = l.split("\t")
                                                if (c.length > 1) nv[c[0]] = c[1]
                                            }
                                            inputPage.vals = nv
                                            inputPage.dirty = ({})
                                            inputPage.loaded = true
                                        }
                                    }

                                    Process {
                                        id: _inputWriteProc
                                        running: false
                                        command: ["bash", "-c", "true"]
                                        onExited: { running = false; inputReloadTimer.restart() }
                                    }

                                    Process {
                                        id: _inputClearProc
                                        running: false
                                        command: [scriptDir + "/hyprland-lua-state.sh", "input-clear"]
                                        onExited: {
                                            running = false
                                            inputPage.dirty = ({})
                                            inputPage.resyncAfterReload = true
                                            inputReloadTimer.restart()
                                        }
                                    }

                                    Process {
                                        id: _inputReloadProc
                                        running: false
                                        command: ["bash", "-c", "hyprctl reload >/dev/null 2>&1 || true"]
                                        onExited: {
                                            running = false
                                            inputPage.status = ""
                                            if (inputPage.resyncAfterReload) {
                                                inputPage.resyncAfterReload = false
                                                _inputGetProc.running = true
                                            }
                                        }
                                    }
                                }

                                // ── Hypridle sub-tab ──────────────────────────────────────────
                                CCScrollPane {
                                    ColumnLayout {
                                        id: idleTab
                                        width: parent.width
                                        spacing: 12

                                        property string dim: ""
                                        property string lock: ""
                                        property string off: ""
                                        property string suspend: ""
                                        property bool loaded: false
                                        property bool dirty: false
                                        property bool saving: false
                                        property bool isError: false
                                        property string statusText: ""

                                        function save() {
                                            const d = parseInt(idleDimTI.text.trim())
                                            const l = parseInt(idleLockTI.text.trim())
                                            const o = parseInt(idleOffTI.text.trim())
                                            const s = parseInt(idleSuspendTI.text.trim())
                                            if (isNaN(d) || isNaN(l) || isNaN(o) || isNaN(s) || d <= 0 || l <= 0 || o <= 0 || s <= 0) {
                                                idleTab.isError = true
                                                idleTab.statusText = "All timers must be positive integers"
                                                return
                                            }
                                            idleTab.isError = false
                                            idleTab.saving = true
                                            idleTab.statusText = "Saving..."
                                            idleWriteProc.command = [
                                                "python3", scriptDir + "/hypridle-config.py", "set",
                                                "--dim", d.toString(),
                                                "--lock", l.toString(),
                                                "--off", o.toString(),
                                                "--suspend", s.toString()
                                            ]
                                            idleWriteProc.running = true
                                        }


                                        Process {
                                            id: idleReadProc
                                            running: false
                                            command: ["python3", scriptDir + "/hypridle-config.py", "get"]
                                            stdout: SplitParser {
                                                splitMarker: "\n"
                                                onRead: function(line) {
                                                    const parts = line.trim().split("\t")
                                                    if (parts.length < 2) return
                                                    const key = parts[0].trim()
                                                    const val = parts[1].trim()
                                                    if (key === "DIM") {
                                                        idleTab.dim = val
                                                        if (!idleDimTI.activeFocus) idleDimTI.text = val
                                                    } else if (key === "LOCK") {
                                                        idleTab.lock = val
                                                        if (!idleLockTI.activeFocus) idleLockTI.text = val
                                                    } else if (key === "OFF") {
                                                        idleTab.off = val
                                                        if (!idleOffTI.activeFocus) idleOffTI.text = val
                                                    } else if (key === "SUSPEND") {
                                                        idleTab.suspend = val
                                                        if (!idleSuspendTI.activeFocus) idleSuspendTI.text = val
                                                    }
                                                }
                                            }
                                            onExited: {
                                                idleTab.loaded = true
                                                idleTab.dirty = false
                                                idleTab.saving = false
                                            }
                                        }

                                        Process {
                                            id: idleWriteProc
                                            running: false
                                            onExited: {
                                                idleTab.saving = false
                                                idleTab.dirty = false
                                                idleTab.statusText = "Saved & restarted hypridle"
                                                idleReadProc.running = true
                                            }
                                        }

                                        Connections {
                                            target: sysSubStack
                                            function onCurrentIndexChanged() {
                                                if (sysSubStack.currentIndex === 4 && !idleTab.loaded && !idleReadProc.running)
                                                    idleReadProc.running = true
                                            }
                                        }

                                        Component.onCompleted: {
                                            if (sysSubStack.currentIndex === 4 && !idleReadProc.running)
                                                idleReadProc.running = true
                                        }

                                        CCSection { text: "Idle Inhibitor" }
                                        ColumnLayout {
                                            Layout.fillWidth: true
                                            spacing: 4
                                            RowLayout {
                                                Layout.fillWidth: true; spacing: 8
                                                Text {
                                                    text: "Idle inhibitor always on"
                                                    color: Theme.cOnSurf
                                                    font.family: Config.labelFont; font.pixelSize: 13
                                                    Layout.fillWidth: true
                                                }
                                                // iOS-style pill (same design as CCToggle) bound to the
                                                // shared InhibitorState singleton: the bar module click and
                                                // this pill fire the identical toggle() + conf write, and
                                                // both reflect the persisted cross-session state.
                                                Rectangle {
                                                    id: inhPill
                                                    property bool _animate: false
                                                    width: 46; height: 26; radius: 13
                                                    color: InhibitorState.active
                                                        ? Qt.rgba(Theme.cInversePrimary.r, Theme.cInversePrimary.g,
                                                              Theme.cInversePrimary.b, 0.82)
                                                        : Qt.rgba(Theme.cScrim.r, Theme.cScrim.g, Theme.cScrim.b, 0.3)
                                                    border.width: 1
                                                    border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g,
                                                                          Theme.cPrimary.b, 0.6)
                                                    Rectangle {
                                                        width: 20; height: 20; radius: 10
                                                        color: Theme.cPrimary
                                                        anchors.verticalCenter: parent.verticalCenter
                                                        x: InhibitorState.active ? parent.width - width - 3 : 3
                                                        Behavior on x { enabled: inhPill._animate; NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }
                                                    }
                                                    MouseArea {
                                                        anchors.fill: parent; cursorShape: Qt.PointingHandCursor
                                                        onClicked: { inhPill._animate = true; InhibitorState.toggle() }
                                                    }
                                                    Behavior on color { enabled: inhPill._animate; ColorAnimation { duration: 150 } }
                                                }
                                            }
                                            Text {
                                                Layout.fillWidth: true
                                                text: "Keeps the session awake while hypridle timers would otherwise dim, lock or suspend. The applied setting persists across desktop sessions."
                                                color: Qt.rgba(Theme.cOnSurf.r, Theme.cOnSurf.g, Theme.cOnSurf.b, 0.6)
                                                font.family: Config.labelFont; font.pixelSize: 11
                                                wrapMode: Text.WordWrap
                                            }
                                        }

                                        CCSection { text: "Hypridle Sleep & Lock Timers" }
                                        Text {
                                            Layout.fillWidth: true
                                            text: "Configure timeout delays from hypridle.conf (in seconds). Press Enter or click Save to apply changes and restart hypridle."
                                            color: Qt.rgba(Theme.cOnSurf.r, Theme.cOnSurf.g, Theme.cOnSurf.b, 0.6)
                                            font.family: Config.labelFont; font.pixelSize: 11
                                            wrapMode: Text.WordWrap
                                        }

                                        // Screen Dimming
                                        RowLayout {
                                            Layout.fillWidth: true; spacing: 8
                                            Text {
                                                text: "Screen Dimming"
                                                color: Theme.cOnSurf
                                                font.family: Config.labelFont; font.pixelSize: 13
                                                Layout.preferredWidth: 120
                                            }
                                            Rectangle {
                                                Layout.preferredWidth: 90; Layout.maximumWidth: 120; height: 28; radius: 7
                                                color: Qt.rgba(Theme.cOnSecondary.r, Theme.cOnSecondary.g, Theme.cOnSecondary.b, 0.85)
                                                border.width: 1
                                                border.color: idleDimTI.activeFocus
                                                    ? Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.6)
                                                    : Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.2)
                                                Behavior on border.color { ColorAnimation { duration: 120 } }
                                                TextInput {
                                                    id: idleDimTI
                                                    anchors { fill: parent; margins: 6 }
                                                    color: Theme.cPrimary
                                                    selectionColor: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.10)
                                                    selectedTextColor: Theme.cPrimary
                                                    font.family: Config.labelFont; font.pixelSize: 12
                                                    verticalAlignment: TextInput.AlignVCenter; clip: true
                                                    inputMethodHints: Qt.ImhDigitsOnly
                                                    validator: IntValidator { bottom: 1; top: 86400 }
                                                    onTextChanged: {
                                                        if (idleTab.loaded) {
                                                            idleTab.dirty = (idleDimTI.text.trim() !== idleTab.dim ||
                                                                             idleLockTI.text.trim() !== idleTab.lock ||
                                                                             idleOffTI.text.trim() !== idleTab.off ||
                                                                             idleSuspendTI.text.trim() !== idleTab.suspend)
                                                            idleTab.statusText = ""
                                                        }
                                                    }
                                                    onAccepted: idleTab.save()
                                                }
                                            }
                                            Text {
                                                text: "seconds"
                                                color: Qt.rgba(Theme.cOnSurf.r, Theme.cOnSurf.g, Theme.cOnSurf.b, 0.6)
                                                font.family: Config.labelFont; font.pixelSize: 12
                                            }
                                        }

                                        // Screen Lock
                                        RowLayout {
                                            Layout.fillWidth: true; spacing: 8
                                            Text {
                                                text: "Screen Lock"
                                                color: Theme.cOnSurf
                                                font.family: Config.labelFont; font.pixelSize: 13
                                                Layout.preferredWidth: 120
                                            }
                                            Rectangle {
                                                Layout.preferredWidth: 90; Layout.maximumWidth: 120; height: 28; radius: 7
                                                color: Qt.rgba(Theme.cOnSecondary.r, Theme.cOnSecondary.g, Theme.cOnSecondary.b, 0.85)
                                                border.width: 1
                                                border.color: idleLockTI.activeFocus
                                                    ? Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.6)
                                                    : Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.2)
                                                Behavior on border.color { ColorAnimation { duration: 120 } }
                                                TextInput {
                                                    id: idleLockTI
                                                    anchors { fill: parent; margins: 6 }
                                                    color: Theme.cPrimary
                                                    selectionColor: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.10)
                                                    selectedTextColor: Theme.cPrimary
                                                    font.family: Config.labelFont; font.pixelSize: 12
                                                    verticalAlignment: TextInput.AlignVCenter; clip: true
                                                    inputMethodHints: Qt.ImhDigitsOnly
                                                    validator: IntValidator { bottom: 1; top: 86400 }
                                                    onTextChanged: {
                                                        if (idleTab.loaded) {
                                                            idleTab.dirty = (idleDimTI.text.trim() !== idleTab.dim ||
                                                                             idleLockTI.text.trim() !== idleTab.lock ||
                                                                             idleOffTI.text.trim() !== idleTab.off ||
                                                                             idleSuspendTI.text.trim() !== idleTab.suspend)
                                                            idleTab.statusText = ""
                                                        }
                                                    }
                                                    onAccepted: idleTab.save()
                                                }
                                            }
                                            Text {
                                                text: "seconds"
                                                color: Qt.rgba(Theme.cOnSurf.r, Theme.cOnSurf.g, Theme.cOnSurf.b, 0.6)
                                                font.family: Config.labelFont; font.pixelSize: 12
                                            }
                                        }

                                        // Screen Off
                                        RowLayout {
                                            Layout.fillWidth: true; spacing: 8
                                            Text {
                                                text: "Screen Off"
                                                color: Theme.cOnSurf
                                                font.family: Config.labelFont; font.pixelSize: 13
                                                Layout.preferredWidth: 120
                                            }
                                            Rectangle {
                                                Layout.preferredWidth: 90; Layout.maximumWidth: 120; height: 28; radius: 7
                                                color: Qt.rgba(Theme.cOnSecondary.r, Theme.cOnSecondary.g, Theme.cOnSecondary.b, 0.85)
                                                border.width: 1
                                                border.color: idleOffTI.activeFocus
                                                    ? Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.6)
                                                    : Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.2)
                                                Behavior on border.color { ColorAnimation { duration: 120 } }
                                                TextInput {
                                                    id: idleOffTI
                                                    anchors { fill: parent; margins: 6 }
                                                    color: Theme.cPrimary
                                                    selectionColor: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.10)
                                                    selectedTextColor: Theme.cPrimary
                                                    font.family: Config.labelFont; font.pixelSize: 12
                                                    verticalAlignment: TextInput.AlignVCenter; clip: true
                                                    inputMethodHints: Qt.ImhDigitsOnly
                                                    validator: IntValidator { bottom: 1; top: 86400 }
                                                    onTextChanged: {
                                                        if (idleTab.loaded) {
                                                            idleTab.dirty = (idleDimTI.text.trim() !== idleTab.dim ||
                                                                             idleLockTI.text.trim() !== idleTab.lock ||
                                                                             idleOffTI.text.trim() !== idleTab.off ||
                                                                             idleSuspendTI.text.trim() !== idleTab.suspend)
                                                            idleTab.statusText = ""
                                                        }
                                                    }
                                                    onAccepted: idleTab.save()
                                                }
                                            }
                                            Text {
                                                text: "seconds"
                                                color: Qt.rgba(Theme.cOnSurf.r, Theme.cOnSurf.g, Theme.cOnSurf.b, 0.6)
                                                font.family: Config.labelFont; font.pixelSize: 12
                                            }
                                        }

                                        // Suspension
                                        RowLayout {
                                            Layout.fillWidth: true; spacing: 8
                                            Text {
                                                text: "Suspension"
                                                color: Theme.cOnSurf
                                                font.family: Config.labelFont; font.pixelSize: 13
                                                Layout.preferredWidth: 120
                                            }
                                            Rectangle {
                                                Layout.preferredWidth: 90; Layout.maximumWidth: 120; height: 28; radius: 7
                                                color: Qt.rgba(Theme.cOnSecondary.r, Theme.cOnSecondary.g, Theme.cOnSecondary.b, 0.85)
                                                border.width: 1
                                                border.color: idleSuspendTI.activeFocus
                                                    ? Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.6)
                                                    : Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.2)
                                                Behavior on border.color { ColorAnimation { duration: 120 } }
                                                TextInput {
                                                    id: idleSuspendTI
                                                    anchors { fill: parent; margins: 6 }
                                                    color: Theme.cPrimary
                                                    selectionColor: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.10)
                                                    selectedTextColor: Theme.cPrimary
                                                    font.family: Config.labelFont; font.pixelSize: 12
                                                    verticalAlignment: TextInput.AlignVCenter; clip: true
                                                    inputMethodHints: Qt.ImhDigitsOnly
                                                    validator: IntValidator { bottom: 1; top: 86400 }
                                                    onTextChanged: {
                                                        if (idleTab.loaded) {
                                                            idleTab.dirty = (idleDimTI.text.trim() !== idleTab.dim ||
                                                                             idleLockTI.text.trim() !== idleTab.lock ||
                                                                             idleOffTI.text.trim() !== idleTab.off ||
                                                                             idleSuspendTI.text.trim() !== idleTab.suspend)
                                                            idleTab.statusText = ""
                                                        }
                                                    }
                                                    onAccepted: idleTab.save()
                                                }
                                            }
                                            Text {
                                                text: "seconds"
                                                color: Qt.rgba(Theme.cOnSurf.r, Theme.cOnSurf.g, Theme.cOnSurf.b, 0.6)
                                                font.family: Config.labelFont; font.pixelSize: 12
                                            }
                                        }

                                        Item { Layout.preferredHeight: 4 }

                                        // Action buttons & Status
                                        RowLayout {
                                            Layout.fillWidth: true; spacing: 8
                                            CCPillBtn {
                                                text: "Save"
                                                active: idleTab.dirty && !idleTab.saving
                                                onClicked: idleTab.save()
                                            }
                                            Text {
                                                Layout.fillWidth: true
                                                text: idleTab.statusText
                                                color: idleTab.isError
                                                    ? Theme.cTertiary
                                                    : Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.85)
                                                font.family: Config.labelFont; font.pixelSize: 11
                                                elide: Text.ElideRight
                                            }
                                        }

                                        Item { Layout.preferredHeight: 10 }
                                    }
                                }

                                // ── GitHub sub-tab ──────────────────────────────────────────
                                CCScrollPane {
                                    ColumnLayout {
                                        id: gitTab
                                        width: parent.width
                                        spacing: 10

                                        property string name: ""
                                        property string email: ""
                                        property string branch: ""
                                        property string helper: ""
                                        property string safedir: ""
                                        property string editor: ""
                                        property string ghUser: ""
                                        property var ghAccounts: []
                                        property bool ghAccountsOpen: false
                                        property string rawContent: ""
                                        property bool loaded: false
                                        property bool dirty: false
                                        property bool saving: false
                                        property bool saved: false
                                        property string statusText: ""
                                        property bool isError: false
                                        property bool showRaw: false

                                        function save() {
                                            gitTab.saving = true
                                            gitTab.isError = false
                                            gitTab.statusText = "Saving..."
                                            gitWriteProc.command = [
                                                "python3", ccWin.scriptDir + "/git-config.py", "set",
                                                "--branch",  gitBranchTI.text.trim(),
                                                "--helper",  gitHelperTI.text.trim(),
                                                "--safedir", gitSafeDirTI.text.trim(),
                                                "--editor",  gitEditorTI.text.trim()
                                            ]
                                            gitWriteProc.running = true
                                        }

                                        // Reader process: parses TSV and raw ~/.gitconfig
                                        Process {
                                            id: gitReadProc
                                            running: false
                                            command: ["python3", ccWin.scriptDir + "/git-config.py", "get"]
                                            property bool _inRaw: false
                                            property var _rawLines: []
                                            property var _accts: []
                                            stdout: SplitParser {
                                                splitMarker: "\n"
                                                onRead: function(line) {
                                                    if (gitReadProc._inRaw) {
                                                        gitReadProc._rawLines.push(line)
                                                        return
                                                    }
                                                    if (line === "RAW_START") {
                                                        gitReadProc._inRaw = true
                                                        return
                                                    }
                                                    if (line.startsWith("NAME\t"))       gitTab.name = line.slice(5)
                                                    else if (line.startsWith("EMAIL\t"))  gitTab.email = line.slice(6)
                                                    else if (line.startsWith("BRANCH\t")) gitTab.branch = line.slice(7)
                                                    else if (line.startsWith("HELPER\t")) gitTab.helper = line.slice(7)
                                                    else if (line.startsWith("SAFEDIR\t")) gitTab.safedir = line.slice(8)
                                                    else if (line.startsWith("EDITOR\t")) gitTab.editor = line.slice(7)
                                                    else if (line.startsWith("GH_USER\t")) gitTab.ghUser = line.slice(8)
                                                    else if (line.startsWith("GH_ACCT\t")) {
                                                        const p = line.split("\t")
                                                        if (p.length >= 3)
                                                            gitReadProc._accts.push({ login: p[1], active: p[2] === "1" })
                                                    }
                                                }
                                            }
                                            onRunningChanged: {
                                                if (running) {
                                                    _inRaw = false
                                                    _rawLines = []
                                                    _accts = []
                                                }
                                            }
                                            onExited: {
                                                gitTab.rawContent = _rawLines.join("\n")
                                                // Swap the accounts list in one go so an open container
                                                // never collapses to empty mid-refresh.
                                                gitTab.ghAccounts = _accts
                                                gitBranchTI.text  = gitTab.branch
                                                gitHelperTI.text  = gitTab.helper
                                                gitSafeDirTI.text = gitTab.safedir
                                                gitEditorTI.text  = gitTab.editor
                                                gitTab.loaded     = true
                                                gitTab.dirty      = false
                                                gitTab.statusText = ""
                                            }
                                        }

                                        Process {
                                            id: gitWriteProc
                                            running: false
                                            onExited: function(exitCode) {
                                                gitTab.saving = false
                                                if (exitCode === 0) {
                                                    gitTab.saved = true
                                                    gitTab.dirty = false
                                                    gitTab.isError = false
                                                    gitTab.statusText = "Saved to ~/.gitconfig"
                                                    gitReadProc.running = true
                                                } else {
                                                    gitTab.isError = true
                                                    gitTab.statusText = "Error saving git config"
                                                }
                                            }
                                        }

                                        Process {
                                            id: gitEditExtProc
                                            running: false
                                            command: [
                                                "setsid", "--fork", "bash", "-c",
                                                "xdg-open \"$HOME/.gitconfig\" 2>/dev/null || kitty --class floating-installer --title '   ~/.gitconfig' -e nano \"$HOME/.gitconfig\""
                                            ]
                                            onExited: running = false
                                        }

                                        Process {
                                            id: ghLoginProc
                                            running: false
                                            command: [
                                                "setsid", "--fork", "kitty",
                                                "--class", "github-terminal",
                                                "--title", "   GitHub Login",
                                                "-e", Quickshell.env("HOME") + "/.config/quickshell/bar/scripts/gh-auth-login.sh"
                                            ]
                                            onExited: {
                                                running = false
                                                gitReadProc.running = true
                                            }
                                        }

                                        Process {
                                            id: ghStatusProc
                                            running: false
                                            command: [
                                                "setsid", "--fork", "kitty",
                                                "--class", "github-terminal",
                                                "--title", "   GitHub Account Manager",
                                                "-e", Quickshell.env("HOME") + "/.config/quickshell/bar/scripts/gh-auth-menu.sh"
                                            ]
                                            onExited: {
                                                running = false
                                                gitReadProc.running = true
                                            }
                                        }

                                        Connections {
                                            target: sysSubStack
                                            function onCurrentIndexChanged() {
                                                if (sysSubStack.currentIndex === 5 && !gitReadProc.running)
                                                    gitReadProc.running = true
                                            }
                                        }

                                        // Reload on every CC open so logout / account switches made
                                        // outside (or in the gh terminal) are reflected immediately.
                                        Connections {
                                            target: ControlCenterState
                                            function onVisibleChanged() {
                                                if (ControlCenterState.visible && !gitReadProc.running)
                                                    gitReadProc.running = true
                                            }
                                        }

                                        Component.onCompleted: {
                                            // Pre-load gh / git data as soon as the CC exists so the
                                            // GitHub tab is populated before the user navigates to it.
                                            if (!gitReadProc.running)
                                                gitReadProc.running = true
                                        }

                                        // ── GitHub Account Banner ──
                                        Rectangle {
                                            Layout.fillWidth: true
                                            Layout.preferredHeight: 50
                                            radius: 10
                                            color: Qt.rgba(Theme.cOnSecondary.r, Theme.cOnSecondary.g, Theme.cOnSecondary.b, 0.45)
                                            border.width: 1
                                            border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.16)

                                            RowLayout {
                                                anchors { left: parent.left; right: parent.right; verticalCenter: parent.verticalCenter; leftMargin: 10; rightMargin: 10 }
                                                spacing: 10

                                                Text {
                                                    Layout.alignment: Qt.AlignVCenter
                                                    text: "\u{F09B}"
                                                    color: Theme.cPrimary
                                                    font.family: Config.fontFamily
                                                    font.pixelSize: 22
                                                }

                                                ColumnLayout {
                                                    Layout.fillWidth: true
                                                    Layout.alignment: Qt.AlignVCenter
                                                    spacing: 2
                                                    Text {
                                                        text: "GitHub & Global Git Config"
                                                        color: Theme.cPrimary
                                                        font.family: Config.labelFont
                                                        font.pixelSize: 12
                                                        font.weight: Font.DemiBold
                                                    }
                                                    Text {
                                                        text: gitTab.ghUser !== ""
                                                            ? ("Connected as @" + gitTab.ghUser + " (github.com)"
                                                               + (gitTab.ghAccounts.length > 1 ? "  ·  " + gitTab.ghAccounts.length + " accounts" : ""))
                                                            : "Not logged in to GitHub CLI (gh)"
                                                        color: gitTab.ghUser !== "" ? Theme.cOnSurf : Qt.rgba(Theme.cOnSurf.r, Theme.cOnSurf.g, Theme.cOnSurf.b, 0.5)
                                                        font.family: Config.labelFont
                                                        font.pixelSize: 11
                                                        elide: Text.ElideRight
                                                    }
                                                }

                                                CCPillBtn {
                                                    Layout.alignment: Qt.AlignVCenter
                                                    text: gitTab.ghUser !== "" ? (gitTab.ghAccountsOpen ? "Hide" : "Accounts") : "Login (gh)"
                                                    active: true
                                                    onClicked: {
                                                        if (gitTab.ghUser !== "") gitTab.ghAccountsOpen = !gitTab.ghAccountsOpen
                                                        else ghLoginProc.running = true
                                                    }
                                                }

                                                Rectangle {
                                                    Layout.alignment: Qt.AlignVCenter
                                                    width: 28; height: 28; radius: 8
                                                    color: ghWebHover.containsMouse
                                                        ? Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.14)
                                                        : "transparent"
                                                    Text {
                                                        anchors.centerIn: parent
                                                        text: "\u{F059F}"
                                                        color: ghWebHover.containsMouse ? Theme.cPrimary : Theme.cOnSurf
                                                        font.family: Config.fontFamily
                                                        font.pixelSize: 16
                                                    }
                                                    MouseArea {
                                                        id: ghWebHover
                                                        anchors.fill: parent
                                                        hoverEnabled: true
                                                        cursorShape: Qt.PointingHandCursor
                                                        onClicked: Quickshell.execDetached(["xdg-open", "https://github.com"])
                                                    }
                                                }
                                            }
                                        }

                                        // ── First-login browser hint ──
                                        // HyprCandy ships no default browser (the launcher's
                                        // pseudo-browser can't complete gh's device authorization),
                                        // so advise installing one before starting the login flow.
                                        Text {
                                            visible: gitTab.ghUser === ""
                                            Layout.fillWidth: true
                                            text: "Before logging in, make sure a default browser is installed — HyprCandy ships none, and the launcher's built-in browser can't complete GitHub's device authorization."
                                            color: Theme.cTertiary; opacity: 0.85
                                            font.family: Config.labelFont; font.pixelSize: 10
                                            wrapMode: Text.Wrap
                                        }

                                        // ── Collapsible accounts list ──
                                        // Click a row to make it the active account (same interaction
                                        // as the lockscreen / greeter / animations option rows); each
                                        // row also carries its own logout button.
                                        Rectangle {
                                            Layout.fillWidth: true
                                            visible: gitTab.ghAccountsOpen && gitTab.ghAccounts.length > 0
                                            radius: 10
                                            color: Qt.rgba(Theme.cOnSecondary.r, Theme.cOnSecondary.g, Theme.cOnSecondary.b, 0.30)
                                            border.width: 1
                                            border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.16)
                                            implicitHeight: acctCol.implicitHeight + 16

                                            ColumnLayout {
                                                id: acctCol
                                                anchors { left: parent.left; right: parent.right; top: parent.top; margins: 8 }
                                                spacing: 6

                                                RowLayout {
                                                    Layout.fillWidth: true
                                                    spacing: 8
                                                    Text {
                                                        text: "Accounts"
                                                        color: Theme.cPrimary
                                                        font.family: Config.labelFont
                                                        font.pixelSize: 12
                                                        font.weight: Font.DemiBold
                                                    }
                                                    Text {
                                                        text: gitTab.ghAccounts.length + " signed in"
                                                        color: Qt.rgba(Theme.cOnSurf.r, Theme.cOnSurf.g, Theme.cOnSurf.b, 0.6)
                                                        font.family: Config.labelFont
                                                        font.pixelSize: 11
                                                    }
                                                    Item { Layout.fillWidth: true }
                                                    CCPillBtn {
                                                        text: "Manage (gh)"
                                                        onClicked: ghStatusProc.running = true
                                                    }
                                                }

                                                Repeater {
                                                    model: gitTab.ghAccounts
                                                    delegate: Rectangle {
                                                        required property var modelData
                                                        Layout.fillWidth: true
                                                        Layout.preferredHeight: 36
                                                        radius: 8
                                                        color: acctRowMa.containsMouse
                                                            ? Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.10)
                                                            : (modelData.active ? Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.14) : "transparent")
                                                        border.width: 1
                                                        border.color: modelData.active
                                                            ? Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.40)
                                                            : Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.12)

                                                        MouseArea {
                                                            id: acctRowMa
                                                            anchors.fill: parent
                                                            hoverEnabled: true
                                                            cursorShape: Qt.PointingHandCursor
                                                            onClicked: {
                                                                if (!modelData.active) {
                                                                    ghSwitchProc._user = modelData.login
                                                                    ghSwitchProc.running = true
                                                                }
                                                            }
                                                        }

                                                        RowLayout {
                                                            anchors { fill: parent; leftMargin: 10; rightMargin: 8 }
                                                            spacing: 8
                                                            Text {
                                                                text: modelData.active ? "\u{F2BD}" : "\u{F2BE}"
                                                                color: modelData.active ? Theme.cPrimary : Qt.rgba(Theme.cOnSurf.r, Theme.cOnSurf.g, Theme.cOnSurf.b, 0.5)
                                                                font.family: Config.fontFamily
                                                                font.pixelSize: 14
                                                            }
                                                            Text {
                                                                Layout.fillWidth: true
                                                                text: "@" + modelData.login
                                                                color: Theme.cOnSurf
                                                                font.family: Config.labelFont
                                                                font.pixelSize: 12
                                                                elide: Text.ElideRight
                                                            }
                                                            Text {
                                                                visible: modelData.active
                                                                text: "active"
                                                                color: Theme.cPrimary
                                                                font.family: Config.labelFont
                                                                font.pixelSize: 10
                                                            }
                                                            CCPillBtn {
                                                                text: "Logout"
                                                                onClicked: {
                                                                    ghLogoutProc._user = modelData.login
                                                                    ghLogoutProc.running = true
                                                                }
                                                            }
                                                        }
                                                    }
                                                }

                                                Text {
                                                    Layout.fillWidth: true
                                                    text: "Click an account to make it active."
                                                    color: Qt.rgba(Theme.cOnSurf.r, Theme.cOnSurf.g, Theme.cOnSurf.b, 0.5)
                                                    font.family: Config.labelFont
                                                    font.pixelSize: 10
                                                }
                                            }
                                        }

                                        Process {
                                            id: ghSwitchProc
                                            running: false
                                            property string _user: ""
                                            command: ["bash", "-c",
                                                'gh auth switch --hostname github.com --user "$1" && ' +
                                                'python3 "$2" sync-gh >/dev/null 2>&1 || true',
                                                "_", _user, ccWin.scriptDir + "/git-config.py"]
                                            onExited: {
                                                running = false
                                                gitReadProc.running = true
                                            }
                                        }

                                        Process {
                                            id: ghLogoutProc
                                            running: false
                                            property string _user: ""
                                            // Logout, then if no active account remains but others do,
                                            // promote the first remaining one so the tab shows the next
                                            // account instead of falling back to "not logged in".
                                            // Always sync ~/.gitconfig [user] name/email to the active account.
                                            command: ["bash", "-c",
                                                'gh auth logout --hostname github.com --user "$1"; ' +
                                                'if ! gh api user -q .login >/dev/null 2>&1; then ' +
                                                'nxt=$(gh auth status 2>&1 | sed -n "s/.*Logged in to github.com account \\([^ ]*\\).*/\\1/p" | head -n1); ' +
                                                '[ -n "$nxt" ] && gh auth switch --hostname github.com --user "$nxt" >/dev/null 2>&1; fi; ' +
                                                'python3 "$2" sync-gh >/dev/null 2>&1 || true',
                                                "_", _user, ccWin.scriptDir + "/git-config.py"]
                                            onExited: {
                                                running = false
                                                gitTab.ghAccountsOpen = true
                                                gitReadProc.running = true
                                            }
                                        }

                                        // ── Git Preferences ──
                                        CCSection { text: "Git Preferences" }

                                        // Default Branch
                                        RowLayout {
                                            Layout.fillWidth: true; spacing: 8
                                            Text {
                                                text: "Default Branch"
                                                color: Theme.cOnSurf
                                                font.family: Config.labelFont
                                                font.pixelSize: 13
                                                Layout.preferredWidth: 145
                                                Layout.minimumWidth: 145
                                            }
                                            Rectangle {
                                                Layout.fillWidth: true; height: 30; radius: 7
                                                color: Qt.rgba(Theme.cOnSecondary.r, Theme.cOnSecondary.g, Theme.cOnSecondary.b, 0.85)
                                                border.width: 1
                                                border.color: gitBranchTI.activeFocus
                                                    ? Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.6)
                                                    : Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.2)
                                                Behavior on border.color { ColorAnimation { duration: 120 } }
                                                TextInput {
                                                    id: gitBranchTI
                                                    anchors { fill: parent; margins: 6 }
                                                    color: Theme.cPrimary
                                                    selectionColor: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.10)
                                                    selectedTextColor: Theme.cPrimary
                                                    font.family: Config.labelFont; font.pixelSize: 12
                                                    verticalAlignment: TextInput.AlignVCenter; clip: true
                                                    onTextChanged: { if (gitTab.loaded) { gitTab.dirty = true; gitTab.saved = false } }
                                                    onAccepted: gitTab.save()
                                                }
                                                Text {
                                                    visible: gitBranchTI.text.length === 0 && !gitBranchTI.activeFocus
                                                    anchors { left: parent.left; leftMargin: 8; verticalCenter: parent.verticalCenter }
                                                    text: "main (default)"
                                                    color: Qt.rgba(Theme.cOnSurf.r, Theme.cOnSurf.g, Theme.cOnSurf.b, 0.4)
                                                    font.family: Config.labelFont; font.pixelSize: 12
                                                }
                                            }
                                        }

                                        // Credential Helper
                                        RowLayout {
                                            Layout.fillWidth: true; spacing: 8
                                            Text {
                                                text: "Credential Helper"
                                                color: Theme.cOnSurf
                                                font.family: Config.labelFont
                                                font.pixelSize: 13
                                                Layout.preferredWidth: 145
                                                Layout.minimumWidth: 145
                                            }
                                            Rectangle {
                                                Layout.fillWidth: true; height: 30; radius: 7
                                                color: Qt.rgba(Theme.cOnSecondary.r, Theme.cOnSecondary.g, Theme.cOnSecondary.b, 0.85)
                                                border.width: 1
                                                border.color: gitHelperTI.activeFocus
                                                    ? Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.6)
                                                    : Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.2)
                                                Behavior on border.color { ColorAnimation { duration: 120 } }
                                                TextInput {
                                                    id: gitHelperTI
                                                    anchors { fill: parent; margins: 6 }
                                                    color: Theme.cPrimary
                                                    selectionColor: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.10)
                                                    selectedTextColor: Theme.cPrimary
                                                    font.family: Config.labelFont; font.pixelSize: 12
                                                    verticalAlignment: TextInput.AlignVCenter; clip: true
                                                    onTextChanged: { if (gitTab.loaded) { gitTab.dirty = true; gitTab.saved = false } }
                                                    onAccepted: gitTab.save()
                                                }
                                                Text {
                                                    visible: gitHelperTI.text.length === 0 && !gitHelperTI.activeFocus
                                                    anchors { left: parent.left; leftMargin: 8; verticalCenter: parent.verticalCenter }
                                                    text: "store / cache / oauth"
                                                    color: Qt.rgba(Theme.cOnSurf.r, Theme.cOnSurf.g, Theme.cOnSurf.b, 0.4)
                                                    font.family: Config.labelFont; font.pixelSize: 12
                                                }
                                            }
                                        }

                                        // Safe Directory
                                        RowLayout {
                                            Layout.fillWidth: true; spacing: 8
                                            Text {
                                                text: "Safe Directory"
                                                color: Theme.cOnSurf
                                                font.family: Config.labelFont
                                                font.pixelSize: 13
                                                Layout.preferredWidth: 145
                                                Layout.minimumWidth: 145
                                            }
                                            Rectangle {
                                                Layout.fillWidth: true; height: 30; radius: 7
                                                color: Qt.rgba(Theme.cOnSecondary.r, Theme.cOnSecondary.g, Theme.cOnSecondary.b, 0.85)
                                                border.width: 1
                                                border.color: gitSafeDirTI.activeFocus
                                                    ? Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.6)
                                                    : Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.2)
                                                Behavior on border.color { ColorAnimation { duration: 120 } }
                                                TextInput {
                                                    id: gitSafeDirTI
                                                    anchors { fill: parent; margins: 6 }
                                                    color: Theme.cPrimary
                                                    selectionColor: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.10)
                                                    selectedTextColor: Theme.cPrimary
                                                    font.family: Config.labelFont; font.pixelSize: 12
                                                    verticalAlignment: TextInput.AlignVCenter; clip: true
                                                    onTextChanged: { if (gitTab.loaded) { gitTab.dirty = true; gitTab.saved = false } }
                                                    onAccepted: gitTab.save()
                                                }
                                                Text {
                                                    visible: gitSafeDirTI.text.length === 0 && !gitSafeDirTI.activeFocus
                                                    anchors { left: parent.left; leftMargin: 8; verticalCenter: parent.verticalCenter }
                                                    text: "* (trust all) or /path"
                                                    color: Qt.rgba(Theme.cOnSurf.r, Theme.cOnSurf.g, Theme.cOnSurf.b, 0.4)
                                                    font.family: Config.labelFont; font.pixelSize: 12
                                                }
                                            }
                                        }

                                        // Editor
                                        RowLayout {
                                            Layout.fillWidth: true; spacing: 8
                                            Text {
                                                text: "Editor"
                                                color: Theme.cOnSurf
                                                font.family: Config.labelFont
                                                font.pixelSize: 13
                                                Layout.preferredWidth: 145
                                                Layout.minimumWidth: 145
                                            }
                                            Rectangle {
                                                Layout.fillWidth: true; height: 30; radius: 7
                                                color: Qt.rgba(Theme.cOnSecondary.r, Theme.cOnSecondary.g, Theme.cOnSecondary.b, 0.85)
                                                border.width: 1
                                                border.color: gitEditorTI.activeFocus
                                                    ? Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.6)
                                                    : Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.2)
                                                Behavior on border.color { ColorAnimation { duration: 120 } }
                                                TextInput {
                                                    id: gitEditorTI
                                                    anchors { fill: parent; margins: 6 }
                                                    color: Theme.cPrimary
                                                    selectionColor: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.10)
                                                    selectedTextColor: Theme.cPrimary
                                                    font.family: Config.labelFont; font.pixelSize: 12
                                                    verticalAlignment: TextInput.AlignVCenter; clip: true
                                                    onTextChanged: { if (gitTab.loaded) { gitTab.dirty = true; gitTab.saved = false } }
                                                    onAccepted: gitTab.save()
                                                }
                                                Text {
                                                    visible: gitEditorTI.text.length === 0 && !gitEditorTI.activeFocus
                                                    anchors { left: parent.left; leftMargin: 8; verticalCenter: parent.verticalCenter }
                                                    text: "micro / nano / vim / code / nvim etc."
                                                    color: Qt.rgba(Theme.cOnSurf.r, Theme.cOnSurf.g, Theme.cOnSurf.b, 0.4)
                                                    font.family: Config.labelFont; font.pixelSize: 12
                                                }
                                            }
                                        }

                                        // ── Configuration File Preview ──
                                        CCSection { text: "Configuration File" }

                                        Rectangle {
                                            Layout.fillWidth: true
                                            Layout.preferredHeight: gitTab.showRaw ? 150 : 44
                                            radius: 9
                                            color: Qt.rgba(Theme.cOnSecondary.r, Theme.cOnSecondary.g, Theme.cOnSecondary.b, 0.45)
                                            border.width: 1
                                            border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.18)
                                            clip: true
                                            Behavior on Layout.preferredHeight { NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }

                                            ColumnLayout {
                                                anchors { fill: parent; leftMargin: 8; rightMargin: 8; topMargin: 7; bottomMargin: 7 }
                                                spacing: 6

                                                RowLayout {
                                                    Layout.fillWidth: true
                                                    Layout.preferredHeight: 30
                                                    spacing: 6

                                                    Text {
                                                        text: "\u{F013}"
                                                        font.family: Config.fontFamily
                                                        font.pixelSize: 12
                                                        color: Theme.cPrimary
                                                    }
                                                    Text {
                                                        Layout.fillWidth: true
                                                        text: "~/.gitconfig"
                                                        font.family: Config.fontFamily
                                                        font.pixelSize: 11
                                                        color: Theme.cPrimary
                                                    }
                                                    CCPillBtn {
                                                        text: gitTab.showRaw ? "Collapse" : "Preview"
                                                        onClicked: gitTab.showRaw = !gitTab.showRaw
                                                    }
                                                    //CCPillBtn {
                                                        //text: "Open in Editor"
                                                        //onClicked: gitEditExtProc.running = true
                                                    //}
                                                }

                                                Flickable {
                                                    id: gitRawFlick
                                                    visible: gitTab.showRaw
                                                    Layout.fillWidth: true
                                                    Layout.fillHeight: true
                                                    contentWidth: width
                                                    contentHeight: gitRawText.implicitHeight + 10
                                                    clip: true
                                                    boundsBehavior: Flickable.StopAtBounds

                                                    ScrollBar.vertical: ScrollBar {
                                                        policy: (gitRawFlick.contentHeight > gitRawFlick.height) ? ScrollBar.AlwaysOn : ScrollBar.AlwaysOff
                                                        visible: gitRawFlick.contentHeight > gitRawFlick.height
                                                        width: 4
                                                        padding: 1
                                                        contentItem: Rectangle {
                                                            implicitWidth: 3
                                                            radius: 2
                                                            color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.45)
                                                        }
                                                    }

                                                    WheelHandler {
                                                        target: null
                                                        onWheel: function(e) {
                                                            let maxScroll = Math.max(0, gitRawFlick.contentHeight - gitRawFlick.height)
                                                            if (maxScroll > 0) {
                                                                let delta = e.angleDelta.y !== 0 ? e.angleDelta.y : e.pixelDelta.y * 4
                                                                gitRawFlick.contentY = Math.max(0, Math.min(maxScroll, gitRawFlick.contentY - delta))
                                                            }
                                                            e.accepted = true
                                                        }
                                                    }

                                                    Text {
                                                        id: gitRawText
                                                        width: parent.width - 8
                                                        text: gitTab.rawContent !== "" ? gitTab.rawContent : "# Empty ~/.gitconfig"
                                                        font.family: "monospace"
                                                        font.pixelSize: 11
                                                        color: Qt.rgba(Theme.cOnSurf.r, Theme.cOnSurf.g, Theme.cOnSurf.b, 0.85)
                                                        wrapMode: Text.WrapAnywhere
                                                    }
                                                }
                                            }
                                        }

                                        Item { Layout.preferredHeight: 4 }

                                        // Action buttons & Status
                                        RowLayout {
                                            Layout.fillWidth: true
                                            spacing: 8

                                            CCPillBtn {
                                                text: "Save"
                                                active: gitTab.dirty && !gitTab.saving
                                                onClicked: {
						    gitTab.save()
						    gitReadProc.running = true
						}
                                            }

                                            //CCPillBtn {
                                                //text: "Reload"
                                                //onClicked: gitReadProc.running = true
                                            //}

                                            Text {
                                                Layout.fillWidth: true
                                                text: gitTab.statusText !== ""
                                                    ? gitTab.statusText
                                                    : (gitTab.dirty ? "Unsaved changes" : "")
                                                color: gitTab.isError
                                                    ? Theme.cTertiary
                                                    : (gitTab.dirty ? Theme.cPrimary : Qt.rgba(Theme.cOnSurf.r, Theme.cOnSurf.g, Theme.cOnSurf.b, 0.65))
                                                font.family: Config.labelFont
                                                font.pixelSize: 11
                                                elide: Text.ElideRight
                                            }
                                        }

                                        Item { Layout.preferredHeight: 10 }
                                    }
                                }

                                // ── V.Machine sub-tab ─────────────────────────
                                // Probes the virt-manager stack (binary, libvirtd,
                                // libvirt group, KVM) and offers the auto-setup
                                // script in a floating kitty -- setsid --fork so
                                // the terminal survives CC hide, same as the shell
                                // switcher. setsid exits immediately after forking,
                                // so completion is observed by re-probing every 5s
                                // while this tab is open and setup is incomplete.
                                CCScrollPane {
                                    ColumnLayout {
                                        id: vmTab
                                        width: parent.width
                                        spacing: 10
                                        property bool loaded: false
                                        property bool vmOk: false
                                        property bool svcOk: false
                                        property bool grpOk: false
                                        property bool kvmOk: false
                                        readonly property bool ready: vmOk && svcOk && grpOk

                                        Process {
                                            id: vmReadProc
                                            running: false
                                            command: ["bash", "-c",
                                                "command -v virt-manager >/dev/null 2>&1 && echo VM=1 || echo VM=0; " +
                                                "systemctl is-active --quiet libvirtd && echo SVC=1 || echo SVC=0; " +
                                                "id -nG | grep -qw libvirt && echo GRP=1 || echo GRP=0; " +
                                                "lsmod | grep -q kvm && echo KVM=1 || echo KVM=0"]
                                            property string _buf: ""
                                            stdout: SplitParser {
                                                splitMarker: "\n"
                                                onRead: function(l) { vmReadProc._buf += l + "\n" }
                                            }
                                            onExited: {
                                                const raw = _buf; _buf = ""
                                                vmTab.vmOk = raw.indexOf("VM=1") > -1
                                                vmTab.svcOk = raw.indexOf("SVC=1") > -1
                                                vmTab.grpOk = raw.indexOf("GRP=1") > -1
                                                vmTab.kvmOk = raw.indexOf("KVM=1") > -1
                                                vmTab.loaded = true
                                            }
                                        }
                                        Process {
                                            id: vmSetupProc
                                            running: false
                                            command: [
                                                "setsid", "--fork", "kitty",
                                                "--class", "floating-installer",
                                                "--title", "   Virt-Manager Setup",
                                                "-e", "bash", "-ic",
                                                ccWin.scriptDir + "/virt-manager-auto-setup.sh"
                                            ]
                                            onExited: running = false
                                        }
                                        Process {
                                            id: vmOpenProc
                                            running: false
                                            command: ["setsid", "--fork", "bash", "-c",
                                                "if [ -x \"$HOME/.local/bin/vm-display-setup.sh\" ]; then \"$HOME/.local/bin/vm-display-setup.sh\"; else virt-manager; fi"]
                                            onExited: running = false
                                        }
                                        Connections {
                                            target: sysSubStack
                                            function onCurrentIndexChanged() {
                                                if (sysSubStack.currentIndex === 6 && !vmTab.loaded && !vmReadProc.running)
                                                    vmReadProc.running = true
                                            }
                                        }
                                        Timer {
                                            interval: 5000
                                            repeat: true
                                            running: sysSubStack.currentIndex === 6 && vmTab.loaded && !vmTab.ready
                                            onTriggered: if (!vmReadProc.running) vmReadProc.running = true
                                        }

                                        // ── Status banner ──
                                        Rectangle {
                                            Layout.fillWidth: true
                                            Layout.preferredHeight: 50
                                            radius: 10
                                            color: Qt.rgba(Theme.cOnSecondary.r, Theme.cOnSecondary.g, Theme.cOnSecondary.b, 0.45)
                                            border.width: 1
                                            border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.16)
                                            RowLayout {
                                                anchors { left: parent.left; right: parent.right; verticalCenter: parent.verticalCenter; leftMargin: 10; rightMargin: 10 }
                                                spacing: 10
                                                Text {
                                                    Layout.alignment: Qt.AlignVCenter
                                                    text: "\u{F108}"
                                                    color: vmTab.ready ? Theme.cPrimary : Theme.cTertiary
                                                    font.family: Config.fontFamily
                                                    font.pixelSize: 22
                                                }
                                                ColumnLayout {
                                                    Layout.fillWidth: true
                                                    Layout.alignment: Qt.AlignVCenter
                                                    spacing: 2
                                                    Text {
                                                        text: "Virtual Machines (virt-manager)"
                                                        color: Theme.cPrimary
                                                        font.family: Config.labelFont
                                                        font.pixelSize: 12
                                                        font.weight: Font.DemiBold
                                                    }
                                                    Text {
                                                        text: !vmTab.loaded ? "Probing virtualization state…"
                                                              : (vmTab.ready ? "Virtualization is set up and ready"
                                                                             : "Virtualization is not set up yet")
                                                        color: Qt.rgba(Theme.cOnSurf.r, Theme.cOnSurf.g, Theme.cOnSurf.b, 0.65)
                                                        font.family: Config.labelFont
                                                        font.pixelSize: 11
                                                    }
                                                }
                                            }
                                        }

                                        // ── Component chips ──
                                        RowLayout {
                                            Layout.fillWidth: true
                                            spacing: 6
                                            Repeater {
                                                model: [
                                                    { label: "virt-manager", ok: vmTab.vmOk },
                                                    { label: "libvirtd", ok: vmTab.svcOk },
                                                    { label: "libvirt group", ok: vmTab.grpOk },
                                                    { label: "KVM", ok: vmTab.kvmOk }
                                                ]
                                                delegate: Rectangle {
                                                    required property var modelData
                                                    Layout.fillWidth: true
                                                    Layout.preferredHeight: 26
                                                    radius: 8
                                                    color: Qt.rgba(Theme.cOnSecondary.r, Theme.cOnSecondary.g, Theme.cOnSecondary.b, 0.3)
                                                    Row {
                                                        anchors.centerIn: parent
                                                        spacing: 5
                                                        Text {
                                                            anchors.verticalCenter: parent.verticalCenter
                                                            text: modelData.ok ? "\u{F00C}" : "\u{F00D}"
                                                            color: modelData.ok ? Theme.cPrimary : Theme.cTertiary
                                                            font.family: Config.fontFamily
                                                            font.pixelSize: 11
                                                        }
                                                        Text {
                                                            anchors.verticalCenter: parent.verticalCenter
                                                            text: modelData.label
                                                            color: Qt.rgba(Theme.cOnSurf.r, Theme.cOnSurf.g, Theme.cOnSurf.b, 0.8)
                                                            font.family: Config.labelFont
                                                            font.pixelSize: 11
                                                        }
                                                    }
                                                }
                                            }
                                        }

                                        Text {
                                            visible: vmTab.loaded && !vmTab.ready
                                            Layout.fillWidth: true
                                            wrapMode: Text.WordWrap
                                            text: "Setup installs qemu/libvirt/virt-manager, enables libvirtd and the default network, and adds your user to the libvirt/kvm groups. It runs in a floating terminal and asks for your sudo password there."
                                            color: Qt.rgba(Theme.cOnSurf.r, Theme.cOnSurf.g, Theme.cOnSurf.b, 0.65)
                                            font.family: Config.labelFont
                                            font.pixelSize: 11
                                        }
                                        Text {
                                            visible: vmTab.loaded && vmTab.vmOk && vmTab.svcOk && !vmTab.grpOk
                                            Layout.fillWidth: true
                                            wrapMode: Text.WordWrap
                                            text: "Packages and service are ready -- log out and back in once to apply the libvirt group membership."
                                            color: Theme.cTertiary
                                            font.family: Config.labelFont
                                            font.pixelSize: 11
                                        }
                                        Text {
                                            visible: vmTab.loaded && vmTab.ready && !vmTab.kvmOk
                                            Layout.fillWidth: true
                                            wrapMode: Text.WordWrap
                                            text: "KVM acceleration is unavailable on this host; VMs will run with software emulation (TCG)."
                                            color: Qt.rgba(Theme.cOnSurf.r, Theme.cOnSurf.g, Theme.cOnSurf.b, 0.65)
                                            font.family: Config.labelFont
                                            font.pixelSize: 11
                                        }

                                        RowLayout {
                                            Layout.fillWidth: true
                                            spacing: 6
                                            CCPillBtn {
                                                text: vmTab.ready ? "Re-run setup" : "Set up virtualization"
                                                active: !vmTab.ready
                                                onClicked: vmSetupProc.running = true
                                            }
                                            CCPillBtn {
                                                text: "Open virt-manager"
                                                active: vmTab.ready
                                                onClicked: vmOpenProc.running = true
                                            }
                                            CCPillBtn {
                                                text: "Re-check"
                                                onClicked: if (!vmReadProc.running) vmReadProc.running = true
                                            }
                                        }

                                        Item { Layout.preferredHeight: 10 }
                                    }
                                }

                                // ── VPN sub-tab (proton-vpn-cli) ─────────────
                                Flickable {
                                    id: vpnTab
                                    Layout.fillWidth: true
                                    Layout.fillHeight: true
                                    contentWidth: width
                                    contentHeight: vpnCol.implicitHeight
                                    clip: true

                                    property bool cliInstalled: true
                                    property bool signedIn: false
                                    property bool connected: false
                                    property bool busy: false
                                    property bool revealPass: false
                                    property string statusText: "Checking ProtonVPN status..."
                                    property string infoText: ""
                                    property string accountName: ""

                                    readonly property bool _tabVisible: ccWin.visible && ccTabSettings.activeTab === 9 && ccTabSettings.activeSysSubTab === 7
                                    on_TabVisibleChanged: {
                                        if (_tabVisible && !vpnStatusProc.running) vpnStatusProc.running = true
                                    }

                                    // Pre-load like the other System sub-tabs. The CC is
                                    // Loader-gated and destroyed on hide, so this fires on
                                    // every CC open - by the time VPN is selected the real
                                    // install/sign-in/connection state is already there
                                    // instead of a "Checking ProtonVPN status..." placeholder.
                                    // sysSubStack is a StackLayout, so this Flickable is
                                    // instantiated even when another sub-tab is showing.
                                    // The handler above still re-probes on entry, which is
                                    // what picks up a connect/disconnect done from here.
                                    Component.onCompleted: {
                                        if (!vpnStatusProc.running) vpnStatusProc.running = true
                                    }

                                    Process {
                                        id: vpnStatusProc
                                        command: ["bash", "-c",
                                            "command -v protonvpn >/dev/null 2>&1 || { echo '__NO_CLI__'; exit 0; }; " +
                                            "echo '__INFO__'; protonvpn info 2>&1 || true; " +
                                            "echo '__STATUS__'; protonvpn status 2>&1 || true"]
                                        stdout: StdioCollector {
                                            onStreamFinished: {
                                                const raw = text.trim()
                                                if (raw.indexOf("__NO_CLI__") !== -1) {
                                                    vpnTab.cliInstalled = false
                                                    vpnTab.signedIn = false
                                                    vpnTab.connected = false
                                                    vpnTab.statusText = "proton-vpn-cli is not installed"
                                                    return
                                                }
                                                vpnTab.cliInstalled = true
                                                const parts = raw.split("__STATUS__")
                                                const infoPart = (parts[0] || "").replace("__INFO__", "").trim()
                                                const statusPart = (parts[1] || "").trim()
                                                vpnTab.infoText = infoPart
                                                const lowInfo = infoPart.toLowerCase()
                                                const lowStat = statusPart.toLowerCase()
                                                const acctMatch = infoPart.match(/^\s*Account:\s*['"]?([^'"\r\n]+)['"]?\s*$/im)
                                                const acct = acctMatch ? acctMatch[1].trim() : ""
                                                const hasInfoError = lowInfo.indexOf("unexpected error") !== -1
                                                    || lowInfo.indexOf("traceback") !== -1
                                                    || lowInfo.indexOf("not signed in") !== -1
                                                    || lowInfo.indexOf("sign in") !== -1
                                                vpnTab.signedIn = acct !== "" && acct.toLowerCase() !== "none" && !hasInfoError
                                                vpnTab.accountName = vpnTab.signedIn ? acct : ""
                                                vpnTab.connected = vpnTab.signedIn && /^status:\s*connected\b/im.test(statusPart)
                                                const hasStatError = lowStat.indexOf("unexpected error") !== -1
                                                    || lowStat.indexOf("traceback") !== -1
                                                if (!vpnTab.signedIn) {
                                                    vpnTab.statusText = (!hasStatError && statusPart && lowStat.indexOf("disconnected") === -1)
                                                        ? statusPart
                                                        : "Sign in with your Proton account to connect."
                                                } else {
                                                    vpnTab.statusText = (!hasStatError && statusPart) ? statusPart : "Signed in as " + vpnTab.accountName
                                                }
                                            }
                                        }
                                    }

                                    Process {
                                        id: vpnActionProc
                                        property string _cmd: "true"
                                        command: ["bash", "-c", vpnActionProc._cmd]
                                        stdout: StdioCollector {
                                            onStreamFinished: {
                                                const out = text.trim()
                                                if (out) vpnTab.statusText = out
                                            }
                                        }
                                        onExited: {
                                            vpnTab.busy = false
                                            vpnStatusProc.running = false
                                            vpnStatusProc.running = true
                                        }
                                        function runCmd(cmd) {
                                            vpnTab.busy = true
                                            _cmd = cmd + " 2>&1 || true"
                                            running = false
                                            running = true
                                        }
                                    }

                                    Process {
                                        id: vpnLoginProc
                                        property string _user: ""
                                        property string _pass: ""
                                        command: ["python3", "-c",
                                            "import os, pty, select, subprocess, sys\n" +
                                            "user = os.environ.get('HC_VPN_USER', '')\n" +
                                            "pw = os.environ.get('HC_VPN_PASS', '')\n" +
                                            "master, slave = pty.openpty()\n" +
                                            "p = subprocess.Popen(['protonvpn', 'signin', user], stdin=slave, stdout=slave, stderr=slave, close_fds=True)\n" +
                                            "os.close(slave)\n" +
                                            "sent_pw = False\n" +
                                            "out = b''\n" +
                                            "while True:\n" +
                                            "    r, _, _ = select.select([master], [], [], 0.3)\n" +
                                            "    if r:\n" +
                                            "        try:\n" +
                                            "            chunk = os.read(master, 4096)\n" +
                                            "        except OSError:\n" +
                                            "            break\n" +
                                            "        if not chunk:\n" +
                                            "            break\n" +
                                            "        out += chunk\n" +
                                            "        if not sent_pw and b'password' in out.lower():\n" +
                                            "            os.write(master, (pw + '\\n').encode())\n" +
                                            "            sent_pw = True\n" +
                                            "    elif p.poll() is not None:\n" +
                                            "        break\n" +
                                            "os.close(master)\n" +
                                            "p.wait()\n" +
                                            "sys.stdout.write(out.decode(errors='replace'))\n"]
                                        environment: ({
                                            "HC_VPN_USER": vpnLoginProc._user,
                                            "HC_VPN_PASS": vpnLoginProc._pass
                                        })
                                        stdout: StdioCollector {
                                            onStreamFinished: {
                                                const out = text.trim()
                                                if (out) vpnTab.statusText = out
                                            }
                                        }
                                        onExited: {
                                            vpnTab.busy = false
                                            vpnPassTI.text = ""
                                            vpnStatusProc.running = false
                                            vpnStatusProc.running = true
                                        }
                                        function signIn(u, p) {
                                            _user = u
                                            _pass = p
                                            vpnTab.busy = true
                                            vpnTab.statusText = "Signing in..."
                                            running = false
                                            running = true
                                        }
                                    }

                                    ColumnLayout {
                                        id: vpnCol
                                        width: parent.width
                                        spacing: 10

                                        Rectangle {
                                            Layout.fillWidth: true
                                            Layout.preferredHeight: 50
                                            radius: 10
                                            color: Qt.rgba(Theme.cOnSecondary.r, Theme.cOnSecondary.g, Theme.cOnSecondary.b, 0.45)
                                            border.width: 1
                                            border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.16)

                                            RowLayout {
                                                anchors { left: parent.left; right: parent.right; verticalCenter: parent.verticalCenter; leftMargin: 10; rightMargin: 10 }
                                                spacing: 10

                                                Text {
                                                    Layout.alignment: Qt.AlignVCenter
                                                    text: "\u{F0582}"
                                                    color: vpnTab.connected ? "#22c55e" : Theme.cPrimary
                                                    font.family: Config.fontFamily
                                                    font.pixelSize: 22
                                                }

                                                ColumnLayout {
                                                    Layout.fillWidth: true
                                                    Layout.alignment: Qt.AlignVCenter
                                                    spacing: 2
                                                    Text {
                                                        text: "ProtonVPN (CLI)"
                                                        color: Theme.cPrimary
                                                        font.family: Config.labelFont
                                                        font.pixelSize: 12
                                                        font.weight: Font.DemiBold
                                                    }
                                                    Text {
                                                        text: !vpnTab.cliInstalled
                                                            ? "Install proton-vpn-cli to manage VPN here"
                                                            : (vpnTab.connected
                                                                ? ("Connected" + (vpnTab.accountName ? " · " + vpnTab.accountName : ""))
                                                                : (vpnTab.signedIn
                                                                    ? ("Signed in" + (vpnTab.accountName ? " (" + vpnTab.accountName + ")" : "") + " · Disconnected")
                                                                    : "Not signed in"))
                                                        color: vpnTab.connected ? "#22c55e" : Qt.rgba(Theme.cOnSurf.r, Theme.cOnSurf.g, Theme.cOnSurf.b, 0.7)
                                                        font.family: Config.labelFont
                                                        font.pixelSize: 11
                                                        elide: Text.ElideRight
                                                    }
                                                }

                                                CCPillBtn {
                                                    Layout.alignment: Qt.AlignVCenter
                                                    text: "Refresh"
                                                    onClicked: if (!vpnStatusProc.running) vpnStatusProc.running = true
                                                }
                                            }
                                        }

                                        // Credentials card
                                        Rectangle {
                                            Layout.fillWidth: true
                                            implicitHeight: vpnAuthCol.implicitHeight + 20
                                            radius: 10
                                            color: Qt.rgba(Theme.cOnSecondary.r, Theme.cOnSecondary.g, Theme.cOnSecondary.b, 0.32)
                                            border.width: 1
                                            border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.12)

                                            ColumnLayout {
                                                id: vpnAuthCol
                                                anchors { left: parent.left; right: parent.right; top: parent.top; margins: 10 }
                                                spacing: 8

                                                RowLayout {
                                                    Layout.fillWidth: true; spacing: 8
                                                    Text { text: "User"; color: Theme.cOnSurf; font.family: Config.labelFont; font.pixelSize: 12; Layout.preferredWidth: 58 }
                                                    Rectangle {
                                                        Layout.fillWidth: true; height: 30; radius: 7
                                                        color: Qt.rgba(Theme.cOnSecondary.r, Theme.cOnSecondary.g, Theme.cOnSecondary.b, 0.85)
                                                        border.width: 1
                                                        border.color: vpnUserTI.activeFocus
                                                            ? Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.6)
                                                            : Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.2)
                                                        TextInput {
                                                            id: vpnUserTI
                                                            anchors { fill: parent; margins: 8 }
                                                            color: Theme.cPrimary
                                                            selectionColor: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.10)
                                                            font.family: Config.labelFont; font.pixelSize: 12
                                                            verticalAlignment: TextInput.AlignVCenter; clip: true
                                                        }
                                                        Text {
                                                            visible: vpnUserTI.text.length === 0 && !vpnUserTI.activeFocus
                                                            anchors { left: parent.left; leftMargin: 8; verticalCenter: parent.verticalCenter }
                                                            text: "Proton username"; color: Qt.rgba(Theme.cOnSurf.r, Theme.cOnSurf.g, Theme.cOnSurf.b, 0.4)
                                                            font.family: Config.labelFont; font.pixelSize: 12
                                                        }
                                                    }
                                                }

                                                RowLayout {
                                                    Layout.fillWidth: true; spacing: 8
                                                    Text { text: "Pass"; color: Theme.cOnSurf; font.family: Config.labelFont; font.pixelSize: 12; Layout.preferredWidth: 58 }
                                                    Rectangle {
                                                        Layout.fillWidth: true; height: 30; radius: 7
                                                        color: Qt.rgba(Theme.cOnSecondary.r, Theme.cOnSecondary.g, Theme.cOnSecondary.b, 0.85)
                                                        border.width: 1
                                                        border.color: vpnPassTI.activeFocus
                                                            ? Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.6)
                                                            : Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.2)
                                                        TextInput {
                                                            id: vpnPassTI
                                                            anchors { left: parent.left; right: vpnReveal.left; top: parent.top; bottom: parent.bottom; margins: 8 }
                                                            color: Theme.cPrimary
                                                            selectionColor: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.10)
                                                            echoMode: vpnTab.revealPass ? TextInput.Normal : TextInput.Password
                                                            font.family: Config.labelFont; font.pixelSize: 12
                                                            verticalAlignment: TextInput.AlignVCenter; clip: true
                                                        }
                                                        Text {
                                                            visible: vpnPassTI.text.length === 0 && !vpnPassTI.activeFocus
                                                            anchors { left: parent.left; leftMargin: 8; verticalCenter: parent.verticalCenter }
                                                            text: "Password"; color: Qt.rgba(Theme.cOnSurf.r, Theme.cOnSurf.g, Theme.cOnSurf.b, 0.4)
                                                            font.family: Config.labelFont; font.pixelSize: 12
                                                        }
                                                        Rectangle {
                                                            id: vpnReveal
                                                            anchors { right: parent.right; rightMargin: 4; verticalCenter: parent.verticalCenter }
                                                            width: 22; height: 22; radius: 5
                                                            color: vpnRevealMa.containsMouse ? Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.12) : "transparent"
                                                            Text {
                                                                anchors.centerIn: parent
                                                                text: vpnTab.revealPass ? "\u{F06D0}" : "\u{F06D1}"
                                                                color: Theme.cOnSurf; font.family: Config.fontFamily; font.pixelSize: 12
                                                            }
                                                            MouseArea {
                                                                id: vpnRevealMa; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                                                                onClicked: vpnTab.revealPass = !vpnTab.revealPass
                                                            }
                                                        }
                                                    }
                                                }

                                                RowLayout {
                                                    Layout.fillWidth: true; spacing: 6
                                                    CCPillBtn {
                                                        text: vpnTab.busy ? "Working..." : "Sign In"
                                                        active: !vpnTab.signedIn
                                                        onClicked: {
                                                            if (!vpnTab.busy && vpnUserTI.text.trim() !== "" && vpnPassTI.text !== "") {
                                                                vpnLoginProc.signIn(vpnUserTI.text.trim(), vpnPassTI.text)
                                                            }
                                                        }
                                                    }
                                                    CCPillBtn {
                                                        text: "Sign Out"
                                                        enabled: vpnTab.cliInstalled && vpnTab.signedIn && !vpnTab.busy
                                                        opacity: enabled ? 1.0 : 0.45
                                                        onClicked: if (!vpnTab.busy && vpnTab.signedIn) vpnActionProc.runCmd("protonvpn signout")
                                                    }
                                                }
                                            }
                                        }

                                        // Connection card
                                        Rectangle {
                                            Layout.fillWidth: true
                                            implicitHeight: vpnConnCol.implicitHeight + 20
                                            radius: 10
                                            color: Qt.rgba(Theme.cOnSecondary.r, Theme.cOnSecondary.g, Theme.cOnSecondary.b, 0.32)
                                            border.width: 1
                                            border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.12)

                                            ColumnLayout {
                                                id: vpnConnCol
                                                anchors { left: parent.left; right: parent.right; top: parent.top; margins: 10 }
                                                spacing: 8

                                                RowLayout {
                                                    Layout.fillWidth: true; spacing: 8
                                                    Text { text: "Server"; color: Theme.cOnSurf; font.family: Config.labelFont; font.pixelSize: 12; Layout.preferredWidth: 58 }
                                                    Rectangle {
                                                        Layout.fillWidth: true; height: 30; radius: 7
                                                        color: Qt.rgba(Theme.cOnSecondary.r, Theme.cOnSecondary.g, Theme.cOnSecondary.b, 0.85)
                                                        border.width: 1
                                                        border.color: vpnCountryTI.activeFocus
                                                            ? Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.6)
                                                            : Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.2)
                                                        TextInput {
                                                            id: vpnCountryTI
                                                            anchors { fill: parent; margins: 8 }
                                                            color: Theme.cPrimary
                                                            selectionColor: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.10)
                                                            font.family: Config.labelFont; font.pixelSize: 12
                                                            verticalAlignment: TextInput.AlignVCenter; clip: true
                                                        }
                                                        Text {
                                                            visible: vpnCountryTI.text.length === 0 && !vpnCountryTI.activeFocus
                                                            anchors { left: parent.left; leftMargin: 8; verticalCenter: parent.verticalCenter }
                                                            text: "Fastest (or country code e.g. US, CH)"; color: Qt.rgba(Theme.cOnSurf.r, Theme.cOnSurf.g, Theme.cOnSurf.b, 0.4)
                                                            font.family: Config.labelFont; font.pixelSize: 12
                                                        }
                                                    }
                                                }

                                                RowLayout {
                                                    Layout.fillWidth: true; spacing: 6
                                                    CCPillBtn {
                                                        text: "Connect"
                                                        active: !vpnTab.connected
                                                        enabled: vpnTab.cliInstalled && vpnTab.signedIn && !vpnTab.busy
                                                        opacity: enabled ? 1.0 : 0.45
                                                        onClicked: {
                                                            if (vpnTab.busy || !vpnTab.signedIn) return
                                                            const c = vpnCountryTI.text.trim().replace(/'/g, "'\\''")
                                                            vpnActionProc.runCmd(c ? ("protonvpn connect --country '" + c + "'") : "protonvpn connect")
                                                        }
                                                    }
                                                    CCPillBtn {
                                                        text: "Disconnect"
                                                        active: vpnTab.connected
                                                        enabled: vpnTab.cliInstalled && vpnTab.connected && !vpnTab.busy
                                                        opacity: enabled ? 1.0 : 0.45
                                                        onClicked: if (!vpnTab.busy && vpnTab.connected) vpnActionProc.runCmd("protonvpn disconnect")
                                                    }
                                                }

                                                Text {
                                                    Layout.fillWidth: true
                                                    wrapMode: Text.Wrap
                                                    text: vpnTab.statusText
                                                    color: Qt.rgba(Theme.cOnSurf.r, Theme.cOnSurf.g, Theme.cOnSurf.b, 0.68)
                                                    font.family: Config.labelFont
                                                    font.pixelSize: 11
                                                }
                                            }
                                        }

                                        Item { Layout.preferredHeight: 10 }
                                    }
                                }
                            }
                        }
                    }
                    // ── TAB 10: User ───────────────────────────────────────
                    // Reached only via the sidebar username chip. Manages *other*
                    // accounts through scripts/user-manager.py, which the CC runs
                    // via a narrow NOPASSWD sudoers rule on the script itself, so
                    // no password prompt (and no focus-stealing polkit dialog that
                    // would tear down this Loader-gated CC). The current user is
                    // always protected from deletion.
                    Item {
                        id: userTab
                        property var    users: []
                        property bool   showAdd: false
                        property string status: ""
                        property bool   statusOk: true
                        property int    _returnTo: 1
                        property string pendingDelete: ""
                        property string passFor: ""
                        property string addType: "standard"

                        function refresh() { if (!userListProc.running) userListProc.running = true }
                        function note(msg, ok) { userTab.status = msg; userTab.statusOk = ok }

                        // GNOME/Calamares-style: one "Account name" field drives
                        // both the GECOS display name and a derived login name.
                        function deriveUser(display) {
                            var u = display.toLowerCase().replace(/\s+/g, "").replace(/[^a-z0-9_-]/g, "")
                            if (!u) u = "user"
                            if (!/^[a-z_]/.test(u)) u = "u" + u
                            return u
                        }

                        // Mutations run the helper through a narrow NOPASSWD sudoers
                        // rule on the script itself (see install.sh), so no password
                        // field is needed here. The *new* user's password is passed
                        // via HC_PASS (env_keep'd across sudo), never in argv.
                        function doAdd(name, full, type, pass) {
                            userMutateProc.command = ["sudo", "-n", scriptDir + "/user-manager.py", "add", name, full, type]
                            userMutateProc.environment = pass ? { "HC_PASS": pass } : ({})
                            userMutateProc._kind = "add:" + name
                            userMutateProc.running = true
                        }
                        function doSetpass(name, pass) {
                            userMutateProc.command = ["sudo", "-n", scriptDir + "/user-manager.py", "setpass", name]
                            userMutateProc.environment = { "HC_PASS": pass }
                            userMutateProc._kind = "setpass:" + name
                            userTab.passFor = ""
                            userMutateProc.running = true
                        }
                        function doDelete(name, rmhome) {
                            userMutateProc.command = ["sudo", "-n", scriptDir + "/user-manager.py", "delete", name, rmhome ? "true" : "false"]
                            userMutateProc.environment = ({})
                            userMutateProc._kind = "delete:" + name
                            userTab.pendingDelete = ""
                            userMutateProc.running = true
                        }

                        // Refresh whenever the tab is entered.
                        Connections {
                            target: mainStack
                            function onCurrentIndexChanged() {
                                if (mainStack.currentIndex === 10) {
                                    userTab.pendingDelete = ""
                                    userTab.passFor = ""
                                    userTab.refresh()
                                }
                            }
                        }

                        // ── list reader (NDJSON, one user per line) ──
                        Process {
                            id: userListProc
                            command: ["python3", scriptDir + "/user-manager.py", "list"]
                            running: false
                            property var _rows: []
                            stdout: SplitParser {
                                splitMarker: "\n"
                                onRead: function (l) {
                                    if (!l.trim()) return
                                    try { userListProc._rows.push(JSON.parse(l)) } catch (e) {}
                                }
                            }
                            onExited: { userTab.users = userListProc._rows; userListProc._rows = [] }
                        }

                        // ── mutation runner (add / setpass / delete) ──
                        Process {
                            id: userMutateProc
                            property string _kind: ""
                            property var _out: []
                            running: false
                            command: ["true"]
                            stdout: SplitParser {
                                splitMarker: "\n"
                                onRead: function (l) { if (l.trim()) userMutateProc._out.push(l.trim()) }
                            }
                            onExited: {
                                var res = {}
                                for (var i = 0; i < userMutateProc._out.length; i++) {
                                    try { res = JSON.parse(userMutateProc._out[i]); break } catch (e) {}
                                }
                                userMutateProc._out = []
                                var who = userMutateProc._kind.split(":")[1] || ""
                                if (res.ok) {
                                    if (userMutateProc._kind.indexOf("add") === 0)
                                        userTab.note("Created '" + (res.created || who) + "'" + (res.password_set ? " with password." : " (no password set)."), true)
                                    else if (userMutateProc._kind.indexOf("setpass") === 0)
                                        userTab.note("Password updated for '" + who + "'.", true)
                                    else if (userMutateProc._kind.indexOf("delete") === 0)
                                        userTab.note("Deleted '" + who + "'.", true)
                                    userTab.showAdd = false
                                    userTab.refresh()
                                } else {
                                    userTab.note(res.error || "Operation failed.", false)
                                }
                            }
                        }

                        CCScrollPane {
                            anchors.fill: parent
                            ColumnLayout {
                                Layout.fillWidth: true
                                Layout.margins: 14
                                spacing: 8

                                // ── Header: back + title + add ──
                                RowLayout {
                                    Layout.fillWidth: true
                                    spacing: 8
                                    Rectangle {
                                        width: 30; height: 30; radius: 8
                                        color: backMa.containsMouse
                                            ? Qt.rgba(Theme.cOnSecondary.r, Theme.cOnSecondary.g, Theme.cOnSecondary.b, 0.6)
                                            : Qt.rgba(Theme.cOnSecondary.r, Theme.cOnSecondary.g, Theme.cOnSecondary.b, 0.3)
                                        Behavior on color { ColorAnimation { duration: 120 } }
                                        Text {
                                            anchors.centerIn: parent
                                            text: "\uf060"   // nf-fa-arrow_left
                                            font.family: Config.fontFamily; font.pixelSize: 14
                                            color: Theme.cOnSurf
                                        }
                                        MouseArea {
                                            id: backMa
                                            anchors.fill: parent; hoverEnabled: true
                                            cursorShape: Qt.PointingHandCursor
                                            onClicked: mainStack.currentIndex = userTab._returnTo
                                        }
                                    }
                                    Text {
                                        Layout.fillWidth: true
                                        text: "  Users"
                                        color: Theme.cOnSurf
                                        font.family: Config.labelFont; font.pixelSize: 17; font.weight: Font.Bold
                                        verticalAlignment: Text.AlignVCenter
                                    }
                                    CCPillBtn {
                                        text: "  \uf067  Add user"   // nf-fa-plus
                                        onClicked: { userTab.showAdd = !userTab.showAdd; userTab.status = ""; if (userTab.showAdd) { addAdminToggle.value = false; userTab.addType = "standard" } }
                                    }
                                }

                                // ── status line ──
                                Text {
                                    visible: userTab.status !== ""
                                    Layout.fillWidth: true
                                    text: userTab.status
                                    wrapMode: Text.WordWrap
                                    color: userTab.statusOk ? Theme.cPrimary : "#e7766f"
                                    font.family: Config.labelFont; font.pixelSize: 12
                                }

                                // ── Add-user form ──
                                Rectangle {
                                    visible: userTab.showAdd
                                    Layout.fillWidth: true
                                    radius: 12
                                    color: Qt.rgba(Theme.cOnSecondary.r, Theme.cOnSecondary.g, Theme.cOnSecondary.b, 0.18)
                                    border.width: 1
                                    border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.2)
                                    height: addForm.implicitHeight + 24

                                    ColumnLayout {
                                        id: addForm
                                        anchors { left: parent.left; right: parent.right; top: parent.top; margins: 12 }
                                        spacing: 8
                                        Text { text: "New account"; color: Theme.cOnSurf; opacity: 0.85
                                            font.family: Config.labelFont; font.pixelSize: 13; font.weight: Font.Bold }

                                        RowLayout { Layout.fillWidth: true; spacing: 8
                                            Text { text: "Account name"; Layout.preferredWidth: 80; color: Theme.cOnSurf; opacity: 0.8; font.family: Config.labelFont; font.pixelSize: 12 }
                                            Rectangle { Layout.fillWidth: true; height: 28; radius: 7
                                                color: Qt.rgba(Theme.cOnSecondary.r, Theme.cOnSecondary.g, Theme.cOnSecondary.b, 0.85)
                                                border.width: 1; border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.2)
                                                TextInput { id: addNameTI; anchors { fill: parent; margins: 6 }
                                                    selectionColor: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.10)
                                                    color: Theme.cPrimary; font.family: Config.labelFont; font.pixelSize: 12
                                                    verticalAlignment: TextInput.AlignVCenter; clip: true
                                                    onTextChanged: loginHint.text = text.trim() ? "login: " + userTab.deriveUser(text.trim()) : "" } } }
                                        Text { id: loginHint; Layout.leftMargin: 88; text: ""; color: Theme.cOnSurf; opacity: 0.5
                                            font.family: Config.labelFont; font.pixelSize: 10; font.italic: true }
                                        RowLayout { Layout.fillWidth: true; spacing: 8
                                            Text { text: "Password"; Layout.preferredWidth: 80; color: Theme.cOnSurf; opacity: 0.8; font.family: Config.labelFont; font.pixelSize: 12 }
                                            Rectangle { Layout.fillWidth: true; height: 28; radius: 7
                                                color: Qt.rgba(Theme.cOnSecondary.r, Theme.cOnSecondary.g, Theme.cOnSecondary.b, 0.85)
                                                border.width: 1; border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.2)
                                                TextInput { id: addPassTI; anchors { fill: parent; margins: 6 }
                                                    selectionColor: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.10)
                                                    echoMode: TextInput.Password
                                                    color: Theme.cPrimary; font.family: Config.labelFont; font.pixelSize: 12
                                                    verticalAlignment: TextInput.AlignVCenter; clip: true } } }
                                        RowLayout { Layout.fillWidth: true; spacing: 8
                                            Text { text: "Confirm"; Layout.preferredWidth: 80; color: Theme.cOnSurf; opacity: 0.8; font.family: Config.labelFont; font.pixelSize: 12 }
                                            Rectangle { Layout.fillWidth: true; height: 28; radius: 7
                                                color: Qt.rgba(Theme.cOnSecondary.r, Theme.cOnSecondary.g, Theme.cOnSecondary.b, 0.85)
                                                border.width: 1; border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.2)
                                                TextInput { id: addPass2TI; anchors { fill: parent; margins: 6 }
                                                    selectionColor: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.10)
                                                    echoMode: TextInput.Password
                                                    color: Theme.cPrimary; font.family: Config.labelFont; font.pixelSize: 12
                                                    verticalAlignment: TextInput.AlignVCenter; clip: true } } }

                                        CCToggle {
                                            id: addAdminToggle
                                            label: "Set as admin?"
                                            value: false
                                            onToggled: function (v) { userTab.addType = v ? "admin" : "standard" }
                                        }

                                        RowLayout {
                                            Layout.topMargin: 2; spacing: 8
                                            Item { Layout.fillWidth: true }
                                            CCPillBtn { text: "Cancel"; onClicked: { userTab.showAdd = false; userTab.status = "" } }
                                            CCPillBtn {
                                                text: "Create"; active: true
                                                onClicked: {
                                                    var acct = addNameTI.text.trim()
                                                    if (!acct) { userTab.note("Enter an account name.", false); return }
                                                    if (addPassTI.text !== addPass2TI.text) { userTab.note("Passwords do not match.", false); return }
                                                    var uname = userTab.deriveUser(acct)
                                                    userTab.doAdd(uname, acct, userTab.addType, addPassTI.text)
                                                    userTab.note("Creating '" + uname + "'…", true)
                                                    addNameTI.text = ""; addPassTI.text = ""; addPass2TI.text = ""; loginHint.text = ""
                                                    addAdminToggle.value = false; userTab.addType = "standard"
                                                }
                                            }
                                        }
                                    }
                                }

                                // ── user rows ──
                                Repeater {
                                    model: userTab.users
                                    delegate: Rectangle {
                                        required property var modelData
                                        Layout.fillWidth: true
                                        radius: 12
                                        color: Qt.rgba(Theme.cOnSecondary.r, Theme.cOnSecondary.g, Theme.cOnSecondary.b, 0.15)
                                        border.width: 1
                                        border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.12)
                                        height: ucol.implicitHeight + 20

                                        ColumnLayout {
                                            id: ucol
                                            anchors { left: parent.left; right: parent.right; top: parent.top; margins: 10 }
                                            spacing: 8

                                            RowLayout {
                                                Layout.fillWidth: true; spacing: 10
                                                Rectangle {
                                                    width: 40; height: 40; radius: 20; clip: true
                                                    color: Qt.rgba(Theme.cInversePrimary.r, Theme.cInversePrimary.g, Theme.cInversePrimary.b, 0.3)
                                                    Text { anchors.centerIn: parent; text: "\uf2bd"
                                                        font.family: Config.fontFamily; font.pixelSize: 18; color: Theme.cWc5 }
                                                    Image { anchors.fill: parent
                                                        source: (modelData.icon && modelData.icon !== "") ? "file://" + modelData.icon : ""
                                                        fillMode: Image.PreserveAspectCrop; smooth: true; visible: status === Image.Ready }
                                                }
                                                ColumnLayout {
                                                    Layout.fillWidth: true; spacing: 1
                                                    RowLayout { spacing: 6
                                                        Text { text: modelData.name; color: Theme.cOnSurf
                                                            font.family: Config.labelFont; font.pixelSize: 14; font.weight: Font.Bold }
                                                        Rectangle { visible: modelData.current; radius: 6
                                                            color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.25)
                                                            height: 16; width: lblYou.implicitWidth + 10
                                                            Text { id: lblYou; anchors.centerIn: parent; text: "you"
                                                                color: Theme.cOnSurf; font.family: Config.labelFont; font.pixelSize: 10 } }
                                                    }
                                                    Text { text: (modelData.real && modelData.real !== "" ? modelData.real + "  ·  " : "") + modelData.type
                                                        color: Theme.cOnSurf; opacity: 0.6
                                                        font.family: Config.labelFont; font.pixelSize: 11 }
                                                }
                                                CCPillBtn { text: "  \uf084  Password"   // allowed on the current user too (changing your own password does not end your session)
                                                    onClicked: { userTab.passFor = (userTab.passFor === modelData.name) ? "" : modelData.name; userTab.pendingDelete = "" } }
                                                CCPillBtn { visible: !modelData.current; text: "  \uf1f8  Delete"
                                                    onClicked: { userTab.pendingDelete = (userTab.pendingDelete === modelData.name) ? "" : modelData.name; userTab.passFor = "" } }
                                            }

                                            // password sub-row
                                            RowLayout {
                                                visible: userTab.passFor === modelData.name
                                                Layout.fillWidth: true; spacing: 8
                                                Rectangle { Layout.fillWidth: true; height: 28; radius: 7
                                                    color: Qt.rgba(Theme.cOnSecondary.r, Theme.cOnSecondary.g, Theme.cOnSecondary.b, 0.85)
                                                    border.width: 1; border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.2)
                                                    TextInput { id: passSetTI; anchors { fill: parent; margins: 6 }
                                                        selectionColor: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.10)
                                                        echoMode: TextInput.Password
                                                        color: Theme.cPrimary; font.family: Config.labelFont; font.pixelSize: 12
                                                        verticalAlignment: TextInput.AlignVCenter; clip: true } }
                                                CCPillBtn { text: "Save"; active: true
                                                    onClicked: { if (passSetTI.text.length < 1) { userTab.note("Enter a password first.", false); return }
                                                        userTab.doSetpass(modelData.name, passSetTI.text); userTab.note("Setting password for '" + modelData.name + "'…", true)
                                                        passSetTI.text = "" } }
                                                CCPillBtn { text: "Cancel"; onClicked: userTab.passFor = "" }
                                            }

                                            // delete confirm sub-row
                                            RowLayout {
                                                visible: userTab.pendingDelete === modelData.name
                                                Layout.fillWidth: true; spacing: 8
                                                Text { Layout.fillWidth: true; text: "Delete '" + modelData.name + "'?"
                                                    wrapMode: Text.WordWrap; color: "#e7766f"
                                                    font.family: Config.labelFont; font.pixelSize: 12 }
                                                CCPillBtn { text: "Delete"; onClicked: userTab.doDelete(modelData.name, false) }
                                                CCPillBtn { text: "Delete + home"; onClicked: userTab.doDelete(modelData.name, true) }
                                                CCPillBtn { text: "Cancel"; onClicked: userTab.pendingDelete = "" }
                                            }
                                        }
                                    }
                                }

                                Text {
                                    visible: userTab.users.length === 0
                                    Layout.fillWidth: true
                                    text: "Loading accounts…"
                                    color: Theme.cOnSurf; opacity: 0.5
                                    font.family: Config.labelFont; font.pixelSize: 12
                                }

                                // Loaded, but only the signed-in account exists.
                                Text {
                                    visible: userTab.users.length > 0 && !userTab.users.some(function (u) { return !u.current })
                                    Layout.fillWidth: true
                                    text: "No additional accounts yet — tap \"Add user\" to create one. You can also change your own password from your row above."
                                    wrapMode: Text.WordWrap
                                    color: Theme.cOnSurf; opacity: 0.55
                                    font.family: Config.labelFont; font.pixelSize: 12
                                }

                                Item { height: 10 }
                            }
                        }
                    }
                    // ── TAB 11: Lockscreen ────────────────────────────────
                    Item {
                        id: lockscreenTabRoot

                        property var themes: []
                        property string currentTheme: ""
                        property string applying: ""
                        property string statusText: ""

                        function reload() {
                            if (_lsListProc.running) _lsListProc.running = false
                            Qt.callLater(function() { _lsListProc.running = true })
                        }
                        function apply(name) {
                            if (!name || _lsApplyProc.running) return
                            currentTheme = name   // optimistic: move the highlight the instant you click
                            statusText = "Applied " + name + "."   // applies instantly — no "Applying…" transient
                            _lsApplyProc._target = name
                            _lsApplyProc.command = [scriptDir + "/hyprcandy-lockscreens.sh", "apply", name]
                            _lsApplyProc.running = true
                        }
                        function preview(name) {
                            if (!name) return
                            _lsPreviewProc.command = ["bash", "-c",
                                "setsid env CANDYLOCK_PREVIEW=1 qs -p \"$HOME/.config/quickshell/lockscreens/" + name + "\" </dev/null >/dev/null 2>&1 &"]
                            _lsPreviewProc.running = true
                        }

                        Process { id: _lsPreviewProc; running: false; onExited: running = false }

                        Process {
                            id: _lsListProc
                            command: [scriptDir + "/hyprcandy-lockscreens.sh", "list"]
                            running: false
                            property var _buf: []
                            stdout: SplitParser { splitMarker: "\n"; onRead: function(l){ const t=l.trim(); if(t) _lsListProc._buf.push(t) } }
                            onRunningChanged: if (running) _buf = []
                            onExited: {
                                const parsed = []; let cur = ""
                                for (const line of _buf) {
                                    const q = line.split("|"); if (q.length < 3) continue
                                    const row = { name: q[0], label: q[1], current: q[2] === "true" }
                                    if (row.current) cur = row.name
                                    parsed.push(row)
                                }
                                lockscreenTabRoot.themes = parsed
                                lockscreenTabRoot.currentTheme = cur
                                if (parsed.length === 0)
                                    lockscreenTabRoot.statusText = "No lockscreen themes found under ~/.config/quickshell/lockscreens."
                                else if (lockscreenTabRoot.statusText.indexOf("Applied ") !== 0)
                                    lockscreenTabRoot.statusText = "Select a lockscreen theme. Takes effect the next time the screen locks."
                            }
                        }

                        Process {
                            id: _lsApplyProc
                            running: false
                            property string _target: ""
                            onExited: function(code) {
                                running = false
                                if (code === 0) {
                                    currentTheme = _target
                                    statusText = "Applied " + _target + "."
                                    // Flip the highlight synchronously so the tab
                                    // updates in-session without waiting on the async
                                    // list re-read (which can miss when the screen locks).
                                    const next = []
                                    for (const t of themes)
                                        next.push({ name: t.name, label: t.label, current: (t.name === _target) })
                                    themes = next
                                } else statusText = "Failed to apply " + _target + "."
                                applying = ""
                                reload()
                            }
                        }

                        ColumnLayout {
                            anchors { fill: parent; margins: 8 }
                            spacing: 8
                            RowLayout {
                                Layout.fillWidth: true
                                spacing: 8
                                Text {
                                    Layout.fillWidth: true
                                    text: "Lockscreen Theme"
                                    color: Theme.cOnSurf
                                    font.family: Config.labelFont; font.pixelSize: 15; font.weight: Font.DemiBold
                                }
                                CCPillBtn {
                                    text: "\u{F0208} Preview"
                                    onClicked: lockscreenTabRoot.preview(lockscreenTabRoot.currentTheme)
                                }
                            }
                            Text {
                                Layout.fillWidth: true
                                text: lockscreenTabRoot.statusText
                                color: Qt.rgba(Theme.cOnSurf.r, Theme.cOnSurf.g, Theme.cOnSurf.b, 0.6)
                                font.family: Config.labelFont; font.pixelSize: 11
                                wrapMode: Text.WordWrap
                            }
                            Repeater {
                                model: lockscreenTabRoot.themes
                                delegate: Rectangle {
                                    required property var modelData
                                    required property int index
                                    Layout.fillWidth: true
                                    height: 46; radius: 9
                                    color: modelData.name === lockscreenTabRoot.currentTheme
                                        ? (hov.containsMouse
                                            ? Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.14)
                                            : Qt.rgba(Theme.cOnSecondary.r, Theme.cOnSecondary.g, Theme.cOnSecondary.b, 0.35))
                                        : (hov.containsMouse
                                            ? Qt.rgba(Theme.cInversePrimary.r, Theme.cInversePrimary.g, Theme.cInversePrimary.b, 0.22)
                                            : (index % 2 === 0
                                                ? Qt.rgba(Theme.cInversePrimary.r, Theme.cInversePrimary.g, Theme.cInversePrimary.b, 0.10)
                                                : "transparent"))
                                    border.width: modelData.name === lockscreenTabRoot.currentTheme ? 2 : 0
                                    border.color: Theme.cPrimary
                                    Behavior on color { ColorAnimation { duration: 100 } }
                                    RowLayout {
                                        anchors { fill: parent; leftMargin: 10; rightMargin: 10 }
                                        spacing: 8
                                        Rectangle {
                                            height: 26
                                            implicitWidth: _lsNameLbl.implicitWidth + 16
                                            radius: 7
                                            color: modelData.name === lockscreenTabRoot.currentTheme
                                                ? Qt.rgba(Theme.cInversePrimary.r, Theme.cInversePrimary.g, Theme.cInversePrimary.b, 0.50)
                                                : Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.14)
                                            border.width: 1
                                            border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.30)
                                            Text {
                                                id: _lsNameLbl
                                                anchors.centerIn: parent
                                                text: modelData.label
                                                color: Theme.cOnSurf
                                                font.family: Config.labelFont; font.pixelSize: 11; font.weight: Font.Medium
                                            }
                                        }
                                        Item { Layout.fillWidth: true }
                                        Text {
                                            visible: modelData.name === lockscreenTabRoot.currentTheme
                                            text: "Active"
                                            color: Theme.cPrimary
                                            font.family: Config.labelFont; font.pixelSize: 11; font.weight: Font.DemiBold
                                        }
                                        Text {
                                            visible: lockscreenTabRoot.applying === modelData.name
                                            text: "…"
                                            color: Theme.cOnSurf
                                            font.family: Config.labelFont; font.pixelSize: 13
                                        }
                                    }
                                    MouseArea {
                                        id: hov
                                        anchors.fill: parent; hoverEnabled: true
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: lockscreenTabRoot.apply(modelData.name)
                                    }
                                }
                            }
                            Item { Layout.fillHeight: true }
                        }

                        Component.onCompleted: reload()
                    }

                }
            }
        }
        }
    // ═══════════════════════════════════════════════════════════════
    //  Wallpaper Picker Overlay
    //  Opens ABOVE the control center when the user icon is clicked.
    //  Left sidebar for directory navigation; ImageMagick thumbnails;
    //  single-click any image to set as user icon.
    // ═══════════════════════════════════════════════════════════════════════
    Rectangle {
        id: wpPickerOverlay
        // Positioned 1px inset inside the control center panel so borders never clip/escape
        anchors { fill: panel; margins: 1 }
        z: 10
        visible: false
        radius: 20
        color: Qt.rgba(Theme.cOnSecondary.r, Theme.cOnSecondary.g,
                       Theme.cOnSecondary.b, 0.97)
        border.width: 1
        border.color: Qt.rgba(Theme.cOutVar.r, Theme.cOutVar.g, Theme.cOutVar.b, 0.40)
        clip: true
        scale: visible ? 1.0 : 0.94
        transformOrigin: Item.Top
        opacity: visible ? 1.0 : 0.0
        Behavior on scale   { NumberAnimation { duration: 160; easing.type: Easing.OutCubic } }
        Behavior on opacity { NumberAnimation { duration: 140 } }

        // Block all mouse/wheel events from reaching the CC panel behind this overlay.
        // Without this, scroll and drag gestures on the picker pass through to whatever
        // slider happens to sit at the same screen position, silently changing settings.
        MouseArea {
            anchors.fill: parent
            enabled: wpPickerOverlay.visible
            // Accept all buttons + wheel so nothing leaks through
            acceptedButtons: Qt.AllButtons
            onWheel: function(e) { e.accepted = true }
        }

        function open() {
            visible = true
            if (wpSettings.wallpaperDir) {
                _wpSidebarPath = _parentOf(wpSettings.wallpaperDir)
                // The CC-launch preload (Component.onCompleted) already scanned
                // this dir; only re-scan when the dir changed or nothing is warm
                // yet, so opening reuses the preloaded listing instead of discarding it.
                if (_wpCurrentDir !== wpSettings.wallpaperDir || _wallpapers.length === 0) {
                    _wpCurrentDir  = wpSettings.wallpaperDir
                    _wpDoScan()
                }
            } else {
                // First-time desktop: no folder chosen yet -> seed the picker with the
                // default Wallhaven folder so the gallery is populated out of the box
                // (the scan persists it as wallpaperDir, until the user picks another).
                _wpSidebarPath = _parentOf(_wpDefaultDir)
                _wpCurrentDir  = _wpDefaultDir
                _wpDoScan()
            }
            if (_wpSidebarOpen) _wpScanSidebarDirs(_wpSidebarPath)
            Qt.callLater(function() { wpSearchInput.forceActiveFocus() })
        }
        function close() { closeLightbox(); visible = false }

        // Pre-warm on CC launch. The CC is Loader-gated on ControlCenterState
        // .visible, so this fires every open. Scan the persisted icon folder and
        // kick the thumbnail pipeline so tiles are ready before the user opens
        // the gallery (mirrors open()'s dir resolution without making it visible).
        Component.onCompleted: {
            // Do not pre-scan or decode thumbnails at bar boot; open() scans
            // lazily on demand so ControlCenterPopup preload stays lightweight.
        }

        // ── Lightbox preview (right-click a tile; local-folder coverflow) ─────
        // Architecture ported from quickshell/wallpaper/shell.qml's local-folder
        // lightbox: dim scrim + role-based coverflow (prev / focus / next slide
        // and scale), ← / → / ↑ / ↓ cycle, Esc dismiss, Enter or the button sets
        // the focused image as the user icon (via the crop overlay).
        property string _lbPath: ""
        property int    _lbIdx:  -1
        function openLightbox(index) {
            if (index < 0 || index >= _filtered.length) return
            _lbIdx      = index
            _lbPath     = _filtered[index]
            _focusedIdx = index
        }
        function closeLightbox() { _lbPath = ""; _lbIdx = -1 }
        function cycleLightbox(delta) {
            const n = _filtered.length
            if (_lbPath === "" || n === 0) return
            let i = _lbIdx
            if (i < 0) i = _filtered.indexOf(_lbPath)
            i = (((i + delta) % n) + n) % n   // circular wrap last <-> first
            _lbIdx      = i
            _lbPath     = _filtered[i]
            _focusedIdx = i
        }
        function lbApply() {
            if (_lbPath === "") return
            const p = _lbPath
            closeLightbox()
            avatarCropOverlay.openWith(p)
            close()
        }

        function _parentOf(p) {
            if (!p) return Quickshell.env("HOME")
            const s = p.endsWith("/") ? p.slice(0, -1) : p
            const idx = s.lastIndexOf("/")
            return idx > 0 ? s.substring(0, idx) : "/"
        }
        function _pathHash(p) {
            let h = 5381
            for (let i = 0; i < p.length; i++)
                h = ((h << 5) + h + p.charCodeAt(i)) >>> 0
            return ('00000000' + h.toString(16)).slice(-8)
        }

        // ── State ─────────────────────────────────────────────────────────────
        property var    _wallpapers:    []
        property var    _filtered:      []
        property bool   _wpSidebarOpen: false
        property string _wpSidebarPath: Quickshell.env("HOME") + "/Pictures"
        property var    _wpSidebarDirs: []
        property string _wpSidebarFilter: ""
        property bool   _wpSidebarEditing: false
        readonly property var _wpSidebarFiltered: {
            const q = _wpSidebarFilter.trim().toLowerCase()
            if (!q) return _wpSidebarDirs
            return _wpSidebarDirs.filter(function(d) {
                return d.split('/').pop().toLowerCase().indexOf(q) >= 0
            })
        }
        property string _wpCurrentDir:  ""
        // First-time default wallpaper / user-icon source folder. Used until the user
        // picks a specific image dir (after which wpSettings.wallpaperDir takes over).
        readonly property string _wpDefaultDir: Quickshell.env("HOME") + "/Pictures/Wallhaven"
        property string _wpSearchText:  ""
        // Thumb pipeline
        signal thumbReady(string origPath, string thumbSrc)
        property var  _thumbQueue:   []
        property bool _thumbRunning: false
        property int  _focusedIdx:   -1

        function moveFocus(delta) {
            const n = _filtered.length
            if (!n) return
            if (_focusedIdx < 0) _focusedIdx = delta > 0 ? 0 : n - 1
            else _focusedIdx = ((_focusedIdx + delta) % n + n) % n
            const cols = Math.max(1, wpGrid.columns)
            const row = Math.floor(_focusedIdx / cols)
            const itemH = wpGrid.cellH + wpGrid.spacing
            const yTop = row * itemH
            const yBot = yTop + itemH + 8
            if (yTop < wpGridFlickable.contentY)
                wpGridFlickable.contentY = Math.max(0, yTop - 6)
            else if (yBot > wpGridFlickable.contentY + wpGridFlickable.height)
                wpGridFlickable.contentY = Math.min(Math.max(0, wpGridFlickable.contentHeight - wpGridFlickable.height), yBot - wpGridFlickable.height)
        }
        function activateFocused() {
            if (_focusedIdx < 0 || _focusedIdx >= _filtered.length) return
            avatarCropOverlay.openWith(_filtered[_focusedIdx])
            wpPickerOverlay.close()
        }

        // ── Settings persistence ──────────────────────────────────────────────
        Settings {
            id: wpSettings
            category: "cc-wp-picker-v1"
            property string wallpaperDir: ""
        }

        // ── Directory scan ────────────────────────────────────────────────────
        function _wpDoScan() {
            if (!_wpCurrentDir) return
            wpSettings.wallpaperDir = _wpCurrentDir
            _wallpapers = []
            _filtered = []
            _thumbQueue = []
            _thumbRunning = false
            if (wpScanProc.running) wpScanProc.running = false
            Qt.callLater(function() { wpScanProc.running = true })
        }

        function _wpApplyFilter() {
            const q = _wpSearchText.trim().toLowerCase()
            _filtered = q
                ? _wallpapers.filter(function(p) {
                      return p.split('/').pop().toLowerCase().includes(q)
                  })
                : _wallpapers.slice()
            if (_focusedIdx >= _filtered.length)
                _focusedIdx = Math.max(0, _filtered.length - 1)
            Qt.callLater(wpPickerOverlay._thumbDrain)
        }

        // Watch for search text changes
        on_WpSearchTextChanged: {
            if (_wallpapers.length > 0) _wpApplyFilter()
        }

        Process {
            id: wpScanProc
            property var _buf: []
            command: wpPickerOverlay._wpCurrentDir ? [
                "bash", "-c",
                "find \"$1\" -maxdepth 1 -type f " +
                "\\( -iname '*.jpg' -o -iname '*.jpeg' -o -iname '*.png' " +
                "-o -iname '*.webp' -o -iname '*.gif' -o -iname '*.bmp' \\) -print | sort",
                "--", wpPickerOverlay._wpCurrentDir
            ] : ["bash", "-c", "exit 0"]
            stdout: SplitParser {
                splitMarker: "\n"
                onRead: function(l) {
                    const t = l.trim()
                    if (t) wpScanProc._buf.push(t)
                }
            }
            onRunningChanged: if (running) _buf = []
            onExited: function() {
                wpPickerOverlay._wallpapers = _buf.slice()
                wpPickerOverlay._wpApplyFilter()
            }
        }

        // ── Delete a local image, then rescan the folder ──────────────────────
        // Mirrors wallpaper/shell.qml: the hover badge calls this, rm runs, and
        // on success we drop the lightbox if it was previewing this file and
        // rescan so the grid rebuilds from disk.
        function deleteImage(path) {
            if (!path) return
            wpDeleteProc._path = path
            if (wpDeleteProc.running) wpDeleteProc.running = false
            Qt.callLater(function() { wpDeleteProc.running = true })
        }
        Process {
            id: wpDeleteProc
            property string _path: ""
            command: ["bash", "-c", "rm -f -- \"$1\"", "--", _path]
            onExited: function() {
                if (wpPickerOverlay._lbPath === _path) wpPickerOverlay.closeLightbox()
                wpPickerOverlay._wpDoScan()
            }
        }

        // ── Sidebar directory listing ─────────────────────────────────────────
        function _wpScanSidebarDirs(path) {
            wpSidebarProc._path = path
            if (wpSidebarProc.running) wpSidebarProc.running = false
            Qt.callLater(function() { wpSidebarProc.running = true })
        }
        on_WpSidebarOpenChanged: {
            if (_wpSidebarOpen) _wpScanSidebarDirs(_wpSidebarPath)
        }

        Process {
            id: wpSidebarProc
            property string _path: ""
            property var    _buf:  []
            command: _path ? [
                "bash", "-c",
                "find \"$1\" -maxdepth 1 -mindepth 1 -type d -not -name '.*' -print | sort",
                "--", _path
            ] : ["bash", "-c", "exit 0"]
            stdout: SplitParser {
                splitMarker: "\n"
                onRead: function(l) {
                    const t = l.trim()
                    if (t) wpSidebarProc._buf.push(t)
                }
            }
            onRunningChanged: if (running) _buf = []
            onExited: function() { wpPickerOverlay._wpSidebarDirs = _buf.slice() }
        }

        // ── Thumbnail pipeline (native Qt Image — instant, no ImageMagick) ───
        function thumbRequest(path) {
            if (!path) return
            const src = path.startsWith("file://") ? path : ("file://" + path)
            Qt.callLater(function() { wpPickerOverlay.thumbReady(path, src) })
        }
        function _thumbDrain() {}

        Process {
            id: wpThumbProc
            property string _origPath: ""
            property string _dst:      ""
            property string _cmd:      "true"
            command: ["bash", "-c", wpThumbProc._cmd]
        }

        // ── Sidebar overlay (left-slide) ──────────────────────────────────────
        Rectangle {
            id: wpSidebar
            anchors { top: parent.top; bottom: parent.bottom; left: parent.left }
            width:  wpPickerOverlay._wpSidebarOpen ? 240 : 0
            radius: 20; clip: true
            color:  Qt.rgba(Theme.cBackground.r, Theme.cBackground.g, Theme.cBackground.b, 0.97)
            z: 20
            Behavior on width { NumberAnimation { duration: 220; easing.type: Easing.OutCubic } }

            ColumnLayout {
                anchors { fill: parent; margins: 10 }
                spacing: 5
                visible: wpPickerOverlay._wpSidebarOpen

                // Up button + editable folder-search pill + close button (outside pill)
                RowLayout {
                    Layout.fillWidth: true
                    spacing: 6

                    Rectangle {
                        width: 26; height: 26; radius: 13
                        color: wpSbUpHov.containsMouse
                            ? Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.2)
                            : "transparent"
                        Behavior on color { ColorAnimation { duration: 120 } }
                        Text {
                            anchors.fill: parent
                            horizontalAlignment: Text.AlignHCenter
                            verticalAlignment: Text.AlignVCenter
                            text: "󰁞"; color: Theme.cPrimary
                            font.pixelSize: 14; font.family: Config.fontFamily
                        }
                        MouseArea {
                            id: wpSbUpHov
                            anchors.fill: parent; hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: {
                                wpPickerOverlay._wpSidebarFilter = ""
                                wpPickerOverlay._wpSidebarEditing = false
                                const up = wpPickerOverlay._parentOf(wpPickerOverlay._wpSidebarPath)
                                wpPickerOverlay._wpSidebarPath = up
                                wpPickerOverlay._wpScanSidebarDirs(up)
                            }
                        }
                    }

                    Rectangle {
                        Layout.fillWidth: true; height: 32; radius: 10
                        color: Qt.rgba(Theme.cSurfHi.r, Theme.cSurfHi.g, Theme.cSurfHi.b, 0.65)
                        border.width: wpPickerOverlay._wpSidebarEditing ? 1 : 0
                        border.color: Theme.cPrimary

                        Text {
                            anchors { fill: parent; leftMargin: 8; rightMargin: 8 }
                            visible: !wpPickerOverlay._wpSidebarEditing && wpPickerOverlay._wpSidebarFilter === ""
                            text: wpPickerOverlay._wpSidebarPath.split('/').pop() || "/"
                            color: Theme.cOnSurf; font.pixelSize: 12
                            font.family: Config.labelFont; elide: Text.ElideRight
                            verticalAlignment: Text.AlignVCenter
                        }
                        TextInput {
                            id: wpSbFilterIn
                            anchors { fill: parent; leftMargin: 8; rightMargin: 8 }
                            visible: wpPickerOverlay._wpSidebarEditing || wpPickerOverlay._wpSidebarFilter !== ""
                            color: Theme.cOnSurf; font.pixelSize: 12
                            font.family: Config.labelFont
                            verticalAlignment: TextInput.AlignVCenter
                            selectByMouse: true
                            clip: true
                            text: wpPickerOverlay._wpSidebarFilter
                            onTextChanged: wpPickerOverlay._wpSidebarFilter = text
                            Keys.onEscapePressed: {
                                wpPickerOverlay._wpSidebarFilter = ""
                                wpPickerOverlay._wpSidebarEditing = false
                                wpSbFilterIn.focus = false
                            }
                        }
                        MouseArea {
                            anchors.fill: parent
                            visible: !wpPickerOverlay._wpSidebarEditing
                            cursorShape: Qt.IBeamCursor
                            onClicked: {
                                wpPickerOverlay._wpSidebarEditing = true
                                wpSbFilterIn.forceActiveFocus()
                            }
                        }
                    }

                    Rectangle {
                        width: 26; height: 26; radius: 13
                        color: wpSbCloseHov.containsMouse
                            ? Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.2)
                            : "transparent"
                        Behavior on color { ColorAnimation { duration: 120 } }
                        Text {
                            anchors.fill: parent
                            horizontalAlignment: Text.AlignHCenter
                            verticalAlignment: Text.AlignVCenter
                            text: "\u{F0156}"
                            color: Theme.cPrimary
                            font.pixelSize: 14; font.family: Config.fontFamily
                        }
                        MouseArea {
                            id: wpSbCloseHov
                            anchors.fill: parent; hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: {
                                wpPickerOverlay._wpSidebarFilter = ""
                                wpPickerOverlay._wpSidebarEditing = false
                                wpPickerOverlay._wpSidebarOpen = false
                            }
                        }
                    }
                }

                // Directory list
                Flickable {
                    id: wpSidebarFlickable
                    Layout.fillWidth: true; Layout.fillHeight: true
                    contentHeight: wpSidebarCol.implicitHeight
                    clip: true; boundsBehavior: Flickable.StopAtBounds
                    ScrollBar.vertical: ScrollBar {
                        id: wpSidebarScroll
                        policy: (wpSidebarFlickable.contentHeight > wpSidebarFlickable.height) ? ScrollBar.AlwaysOn : ScrollBar.AlwaysOff
                        visible: wpSidebarFlickable.contentHeight > wpSidebarFlickable.height
                        width: 6
                        padding: 1
                        contentItem: Rectangle {
                            implicitWidth: 4
                            radius: 2
                            color: wpSidebarScroll.pressed ? Theme.cPrimary
                                 : (wpSidebarScroll.hovered ? Qt.lighter(Theme.cPrimary, 1.2)
                                 : Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.45))
                            Behavior on color { ColorAnimation { duration: 150 } }
                        }
                        background: Rectangle { color: "transparent" }
                    }
                    Column {
                        id: wpSidebarCol
                        width: parent.width; spacing: 2
                        Repeater {
                            model: wpPickerOverlay._wpSidebarFiltered
                            delegate: Rectangle {
                                required property string modelData
                                width: wpSidebarCol.width; height: 30; radius: 8
                                color: dirHov.containsMouse
                                    ? Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.18)
                                    : "transparent"
                                Behavior on color { ColorAnimation { duration: 100 } }
                                RowLayout {
                                    anchors { fill: parent; leftMargin: 8; rightMargin: 6 }
                                    spacing: 5
                                    Text {
                                        text: "󰉋"; color: Theme.cPrimary
                                        font.pixelSize: 13; font.family: Config.fontFamily
                                    }
                                    Text {
                                        Layout.fillWidth: true
                                        text: modelData.split('/').pop()
                                        color: Theme.cOnSurf; font.pixelSize: 12
                                        font.family: Config.labelFont; elide: Text.ElideRight
                                    }
                                    Text {
                                        text: "󰁔"; color: Theme.cOnSurfVar
                                        font.pixelSize: 12; font.family: Config.fontFamily
                                    }
                                }
                                MouseArea {
                                    id: dirHov; anchors.fill: parent; hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: {
                                        wpPickerOverlay._wpSidebarPath = modelData
                                        wpPickerOverlay._wpScanSidebarDirs(modelData)
                                    }
                                    onDoubleClicked: {
                                        wpPickerOverlay._wpCurrentDir = modelData
                                        wpPickerOverlay._wpDoScan()
                                        wpPickerOverlay._wpSidebarOpen = false
                                    }
                                }
                            }
                        }
                    }
                }

                // "Use this folder" button
                Rectangle {
                    Layout.fillWidth: true; height: 32; radius: 10
                    color: useFolderHov.containsMouse
                        ? Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.25)
                        : Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.12)
                    Behavior on color { ColorAnimation { duration: 100 } }
                    Text {
                        anchors.centerIn: parent
                        text: "Use this folder"
                        color: Theme.cPrimary; font.pixelSize: 12
                        font.family: Config.labelFont; font.weight: Font.Medium
                    }
                    MouseArea {
                        id: useFolderHov; anchors.fill: parent; hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: {
                            wpPickerOverlay._wpCurrentDir = wpPickerOverlay._wpSidebarPath
                            wpPickerOverlay._wpDoScan()
                            wpPickerOverlay._wpSidebarOpen = false
                        }
                    }
                }
            }
        }

        // ── Main content area (slides right when sidebar opens) ───────────────
        Item {
            anchors.fill: parent
            property real contentLeft: wpPickerOverlay._wpSidebarOpen ? wpSidebar.width : 0
            Behavior on contentLeft { NumberAnimation { duration: 220; easing.type: Easing.OutCubic } }

            ColumnLayout {
                anchors {
                    top: parent.top; bottom: parent.bottom
                    left: parent.left; right: parent.right
                    leftMargin: parent.contentLeft + 14
                    topMargin: 14; bottomMargin: 14; rightMargin: 14
                }
                spacing: 8

                // Header row with search
                RowLayout {
                    Layout.fillWidth: true; spacing: 8
                    // Folder toggle
                    Rectangle {
                        width: 110; height: 30; radius: 999
                        color: wpPickerOverlay._wpSidebarOpen
                            ? Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.18)
                            : (wpFolderHov.containsMouse
                                ? Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.12)
                                : Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.07))
                        border.color: wpPickerOverlay._wpSidebarOpen ? Theme.cPrimary : "transparent"
                        border.width: wpPickerOverlay._wpSidebarOpen ? 1 : 0
                        Behavior on color { ColorAnimation { duration: 130 } }
                        MouseArea {
                            id: wpFolderHov; anchors.fill: parent; hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: {
                                wpPickerOverlay._wpSidebarOpen = !wpPickerOverlay._wpSidebarOpen
                                if (wpPickerOverlay._wpSidebarOpen)
                                    wpPickerOverlay._wpScanSidebarDirs(wpPickerOverlay._wpSidebarPath)
                            }
                        }
                        RowLayout {
                            anchors.centerIn: parent; spacing: 5
                            Text {
                                text: "󰉋"
                                color: wpPickerOverlay._wpSidebarOpen
                                    ? Theme.cPrimary
                                    : Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.7)
                                font.pixelSize: 13; font.family: Config.fontFamily
                            }
                            Text {
                                text: "Folder"
                                color: wpPickerOverlay._wpSidebarOpen
                                    ? Theme.cPrimary
                                    : Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.7)
                                font.pixelSize: 12; font.family: Config.labelFont
                                font.weight: Font.Medium
                            }
                        }
                    }
                    // Search bar
                    Rectangle {
                        Layout.fillWidth: true
                        height: 30; radius: 20
                        color: Qt.rgba(Theme.cInversePrimary.r, Theme.cInversePrimary.g,
                                       Theme.cInversePrimary.b, 0.12)
                        border.width: 1
                        border.color: wpSearchInput.activeFocus
                            ? Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.55)
                            : Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.18)
                        Behavior on border.color { ColorAnimation { duration: 150 } }
                        RowLayout {
                            anchors.fill: parent
                            anchors.leftMargin: 10
                            anchors.rightMargin: 8
                            spacing: 6
                            Text {
                                text: "󰍉"
                                color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.5)
                                font.pixelSize: 13; font.family: Config.fontFamily
                            }
                            TextInput {
                                selectionColor: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.10)
                                id: wpSearchInput
                                Layout.fillWidth: true
                                color: Theme.cPrimary
                                font.family: Config.labelFont
                                font.pixelSize: 12
                                verticalAlignment: TextInput.AlignVCenter
                                clip: true
                                text: wpPickerOverlay._wpSearchText
                                onTextChanged: wpPickerOverlay._wpSearchText = text
                                Keys.onEscapePressed: {
                                    wpPickerOverlay._wpSearchText = ""
                                    wpSearchInput.deselect()
                                    wpPickerOverlay.close()
                                }
                                Keys.onLeftPressed:  function(e) { wpPickerOverlay.moveFocus(-1); e.accepted = true }
                                Keys.onRightPressed: function(e) { wpPickerOverlay.moveFocus(+1); e.accepted = true }
                                Keys.onUpPressed:    function(e) { wpPickerOverlay.moveFocus(-wpGrid.columns); e.accepted = true }
                                Keys.onDownPressed:  function(e) { wpPickerOverlay.moveFocus(+wpGrid.columns); e.accepted = true }
                                Keys.onReturnPressed: function(e) { wpPickerOverlay.activateFocused(); e.accepted = true }
                                Keys.onEnterPressed:  function(e) { wpPickerOverlay.activateFocused(); e.accepted = true }
                                focus: true
                            }
                            Text {
                                visible: wpPickerOverlay._wpSearchText !== ""
                                text: "󰅖"
                                color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.4)
                                font.pixelSize: 14; font.family: Config.fontFamily
                                MouseArea {
                                    anchors.fill: parent
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: {
                                        wpPickerOverlay._wpSearchText = ""
                                        wpSearchInput.forceActiveFocus()
                                    }
                                }
                            }
                        }
                        MouseArea {
                            anchors.fill: parent
                            onClicked: wpSearchInput.forceActiveFocus()
                        }
                    }
                    // Close button
                    Rectangle {
                        width: 26; height: 26; radius: 13
                        color: wpCloseHov.containsMouse
                            ? Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.15)
                            : Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.07)
                        Text {
                            anchors.centerIn: parent; text: "󰅙"
                            font.family: Config.fontFamily; font.pixelSize: 14
                            color: Theme.cPrimary
                        }
                        MouseArea {
                            id: wpCloseHov; anchors.fill: parent; hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: wpPickerOverlay.close()
                        }
                        Behavior on color { ColorAnimation { duration: 120 } }
                    }
                }

                // Separator
                Rectangle {
                    Layout.fillWidth: true; height: 1
                    color: Qt.rgba(Theme.cOutVar.r, Theme.cOutVar.g, Theme.cOutVar.b, 0.25)
                }

                // Hint when no folder selected
                Text {
                    visible: wpPickerOverlay._wpCurrentDir === ""
                    text: "Open  Folder  to choose an image directory. Click an image to set it as your user icon, or right-click to preview."
                    color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.55)
                    font.family: Config.labelFont; font.pixelSize: 12
                    wrapMode: Text.Wrap; Layout.fillWidth: true
                }

                // Thumbnail grid with clean scrollbar
                Flickable {
                    id: wpGridFlickable
                    Layout.fillWidth: true; Layout.fillHeight: true
                    contentWidth: width
                    contentHeight: wpGrid.implicitHeight + 12
                    clip: true; boundsBehavior: Flickable.StopAtBounds
                    ScrollBar.vertical: ScrollBar {
                        id: wpGridScroll
                        policy: (wpGridFlickable.contentHeight > wpGridFlickable.height) ? ScrollBar.AlwaysOn : ScrollBar.AlwaysOff
                        visible: wpGridFlickable.contentHeight > wpGridFlickable.height
                        width: 6
                        padding: 1
                        contentItem: Rectangle {
                            implicitWidth: 4
                            radius: 2
                            color: wpGridScroll.pressed ? Theme.cPrimary
                                 : (wpGridScroll.hovered ? Qt.lighter(Theme.cPrimary, 1.2)
                                 : Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.45))
                            Behavior on color { ColorAnimation { duration: 150 } }
                        }
                        background: Rectangle { color: "transparent" }
                    }
                    Grid {
                        id: wpGrid
                        width: parent.width - 16
                        columns: Math.max(2, Math.floor((width + 10) / 160))
                        spacing: 10
                        readonly property real cellH: ((width - spacing * (columns - 1)) / columns) * 0.625
                        anchors { left: parent.left; leftMargin: 8; top: parent.top; topMargin: 8 }

                        Repeater {
                            model: wpPickerOverlay._filtered
                            delegate: Item {
                                id: wpThumbItem
                                required property string modelData
                                required property int    index
                                width:  (wpGrid.width - wpGrid.spacing * (wpGrid.columns - 1)) / wpGrid.columns
                                height: width * 0.625
                                property string thumbSrc: ""
                                property bool _isFocused: index === wpPickerOverlay._focusedIdx

                                Component.onCompleted: wpPickerOverlay.thumbRequest(modelData)
                                Connections {
                                    target: wpPickerOverlay
                                    function onThumbReady(origPath, src) {
                                        if (origPath === wpThumbItem.modelData)
                                            wpThumbItem.thumbSrc = src
                                    }
                                }

                                // Floating popup effect on hover or keyboard focus (matches wallpaper/shell.qml)
                                Behavior on scale {
                                    NumberAnimation { duration: 150; easing.type: Easing.OutCubic }
                                }
                                scale: (wpThumbItem._isFocused || wpItemHov.containsMouse) ? 1.07 : 1.0
                                z: (wpThumbItem._isFocused || wpItemHov.containsMouse) ? 10 : 0

                                Rectangle {
                                    id: wpThumbCard
                                    anchors.fill: parent; radius: 12
                                    color: Qt.rgba(Theme.cOnSecondary.r, Theme.cOnSecondary.g,
                                   			Theme.cOnSecondary.b, 0.50)
                                    clip: true

                                    // Native Qt scaled thumbnail (decodes at 320x200 — never full 4K)
                                    Image {
                                        id: wpThumbRaw
                                        anchors.fill: parent
                                        anchors.margins: 1
                                        source: wpPickerOverlay.visible ? wpThumbItem.thumbSrc : ""
                                        sourceSize.width: 320
                                        sourceSize.height: 200
                                        fillMode: Image.PreserveAspectCrop
                                        smooth: true; mipmap: false; asynchronous: true
                                        cache: false
                                        visible: wpPickerOverlay.visible && status === Image.Ready && wpThumbItem.thumbSrc !== ""
                                    }
                                    // Four explicit corner cutout wedges (no Canvas.loadImage, no evenodd,
                                    // no drawImage opacity:0 bug — crisp rounded corners on software & GL).
                                    Canvas {
                                        id: wpThumbCorners
                                        anchors.fill: parent
                                        anchors.margins: 1
                                        antialiasing: true
                                        visible: wpThumbRaw.visible
                                        property color cornerColor: wpPickerOverlay.color
                                        onCornerColorChanged: if (visible) Qt.callLater(requestPaint)
                                        onVisibleChanged: if (visible) Qt.callLater(requestPaint)
                                        onWidthChanged: if (visible) Qt.callLater(requestPaint)
                                        onHeightChanged: if (visible) Qt.callLater(requestPaint)
                                        onPaint: {
                                            const ctx = getContext("2d")
                                            ctx.reset()
                                            ctx.clearRect(0, 0, width, height)
                                            if (width <= 0 || height <= 0) return
                                            const r = Math.min(11, width / 2, height / 2)
                                            ctx.fillStyle = cornerColor
                                            // Top-left corner wedge
                                            ctx.beginPath()
                                            ctx.moveTo(0, 0)
                                            ctx.lineTo(r, 0)
                                            ctx.quadraticCurveTo(0, 0, 0, r)
                                            ctx.closePath()
                                            ctx.fill()
                                            // Top-right corner wedge
                                            ctx.beginPath()
                                            ctx.moveTo(width, 0)
                                            ctx.lineTo(width - r, 0)
                                            ctx.quadraticCurveTo(width, 0, width, r)
                                            ctx.closePath()
                                            ctx.fill()
                                            // Bottom-right corner wedge
                                            ctx.beginPath()
                                            ctx.moveTo(width, height)
                                            ctx.lineTo(width, height - r)
                                            ctx.quadraticCurveTo(width, height, width - r, height)
                                            ctx.closePath()
                                            ctx.fill()
                                            // Bottom-left corner wedge
                                            ctx.beginPath()
                                            ctx.moveTo(0, height)
                                            ctx.lineTo(r, height)
                                            ctx.quadraticCurveTo(0, height, 0, height - r)
                                            ctx.closePath()
                                            ctx.fill()
                                        }
                                    }
                                    // Placeholder while loading
                                    Rectangle {
                                        anchors.fill: parent
                                        radius: 12
                                        color: Qt.rgba(Theme.cInversePrimary.r, Theme.cInversePrimary.g,
                                                   Theme.cInversePrimary.b, 0.18)
                                        visible: !wpThumbRaw.visible
                                        Text {
                                            anchors.centerIn: parent
                                            text: "󰋩"
                                            color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g,
                                                           Theme.cPrimary.b, 0.3)
                                            font.pixelSize: 22; font.family: Config.fontFamily
                                        }
                                    }
                                }

                                // Inset filename pill (matches clipboard image cards)
                                Rectangle {
                                    anchors {
                                        left: wpThumbCard.left
                                        right: wpThumbCard.right
                                        bottom: wpThumbCard.bottom
                                        margins: 6
                                    }
                                    height: 22
                                    radius: 11
                                    z: 2
                                    visible: wpItemHov.containsMouse || wpThumbItem._isFocused
                                    color: Qt.rgba(0, 0, 0, 0.56)
                                    border.width: 1
                                    border.color: Qt.rgba(1, 1, 1, 0.10)
                                    Row {
                                        anchors { fill: parent; leftMargin: 8; rightMargin: 8 }
                                        spacing: 5
                                        Text {
                                            text: "\u{F02E9}"
                                            font.family: Theme.fontFamily
                                            font.pixelSize: 10
                                            color: Theme.cPrimary
                                            anchors.verticalCenter: parent.verticalCenter
                                        }
                                        Text {
                                            width: parent.width - 16
                                            text: wpThumbItem.modelData.split('/').pop()
                                            color: "#f2f4f8"
                                            font.pixelSize: 10
                                            elide: Text.ElideRight
                                            anchors.verticalCenter: parent.verticalCenter
                                        }
                                    }
                                }
                                // Delete badge — top-left (matches clipboard tab parity)
                                Rectangle {
                                    anchors {
                                        top:    wpThumbCard.top
                                        left:   wpThumbCard.left
                                        topMargin:   6
                                        leftMargin:  6
                                    }
                                    width: 22; height: 22; radius: 11
                                    color: wpDelArea.containsMouse
                                        ? Qt.lighter(Theme.cSecondary, 1.18) : Theme.cSecondary
                                    visible: wpItemHov.containsMouse || wpThumbItem._isFocused || wpDelArea.containsMouse || wpExpArea.containsMouse
                                    z: 20
                                    Text {
                                        anchors.fill: parent
                                        horizontalAlignment: Text.AlignHCenter
                                        verticalAlignment: Text.AlignVCenter
                                        text: "\u{F0A7A}"
                                        color: Theme.cOnSecondary
                                        font.pixelSize: 11; font.family: "Symbols Nerd Font Mono"
                                    }
                                    MouseArea {
                                        id: wpDelArea
                                        anchors.fill: parent
                                        hoverEnabled: true
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: wpPickerOverlay.deleteImage(wpThumbItem.modelData)
                                    }
                                }
                                // Preview/expand badge — top-right (matches clipboard tab parity)
                                Rectangle {
                                    anchors {
                                        top:    wpThumbCard.top
                                        right:  wpThumbCard.right
                                        topMargin:   6
                                        rightMargin: 6
                                    }
                                    width: 22; height: 22; radius: 11
                                    color: wpExpArea.containsMouse
                                        ? Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.88)
                                        : Qt.rgba(0, 0, 0, 0.55)
                                    border.width: 1
                                    border.color: wpExpArea.containsMouse
                                        ? Theme.cPrimary : Qt.rgba(1, 1, 1, 0.22)
                                    visible: wpItemHov.containsMouse || wpThumbItem._isFocused || wpExpArea.containsMouse || wpDelArea.containsMouse
                                    z: 20
                                    Text {
                                        anchors.fill: parent
                                        horizontalAlignment: Text.AlignHCenter
                                        verticalAlignment: Text.AlignVCenter
                                        text: "\u{F0E96}"
                                        color: wpExpArea.containsMouse ? Theme.cOnPrimary : "#ffffff"
                                        font.pixelSize: 11; font.family: Theme.fontFamily
                                    }
                                    MouseArea {
                                        id: wpExpArea
                                        anchors.fill: parent
                                        hoverEnabled: true
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: wpPickerOverlay.openLightbox(wpThumbItem.index)
                                    }
                                }

                                MouseArea {
                                    id: wpItemHov; anchors.fill: parent; hoverEnabled: true
                                    acceptedButtons: Qt.LeftButton | Qt.RightButton
                                    cursorShape: Qt.PointingHandCursor
                                    onEntered: wpPickerOverlay._focusedIdx = wpThumbItem.index
                                    onClicked: function(mouse) {
                                        if (mouse.button === Qt.RightButton) {
                                            // Preview full image in the coverflow lightbox.
                                            wpPickerOverlay.openLightbox(wpThumbItem.index)
                                        } else {
                                            // Open the avatar crop overlay instead of applying
                                            // directly, so the user can pan/position the image.
                                            avatarCropOverlay.openWith(wpThumbItem.modelData)
                                            wpPickerOverlay.close()
                                        }
                                    }
                                }
                            }
                        }
                    }

                    // Empty / loading state
                    Item {
                        anchors.fill: parent
                        visible: wpPickerOverlay._wallpapers.length === 0
                        Column {
                            anchors.centerIn: parent; spacing: 10
                            Text {
                                anchors.horizontalCenter: parent.horizontalCenter
                                text: wpScanProc.running ? "󰑪"
                                    : wpPickerOverlay._wpCurrentDir ? "󰋩" : "󰉋"
                                color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.35)
                                font.pixelSize: 44; font.family: Config.fontFamily
                                RotationAnimator on rotation {
                                    from: 0; to: 360; duration: 1000; loops: Animation.Infinite
                                    running: wpScanProc.running
                                }
                            }
                            Text {
                                anchors.horizontalCenter: parent.horizontalCenter
                                text: wpScanProc.running ? "Scanning…"
                                    : wpPickerOverlay._wpCurrentDir ? "No images found"
                                    : "Open a folder to browse images"
                                color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.45)
                                font.pixelSize: 13; font.family: Config.labelFont
                            }
                        }
                    }
                }
            }
        }

        // ── Lightbox preview (right-click a tile) ─────────────────────────────
        // Local-folder coverflow ported from quickshell/wallpaper/shell.qml: a
        // scrim dims the picker, a role-based stage slides + scales the nearby
        // images between prev / focus / next, and the focused image sizes the box
        // from its own decoded sourceSize (no grow-into-place). Rounded corners
        // use a MultiEffect mask since QtQuick clip ignores radius.
        Rectangle {
            id: wpLightbox
            anchors.fill: parent
            visible: wpPickerOverlay._lbPath !== ""
            color: Qt.rgba(0, 0, 0, 0.74)
            radius: 20
            z: 999

            focus: visible
            onVisibleChanged: if (visible) wpLightbox.forceActiveFocus()
                              else wpSearchInput.forceActiveFocus()
            Keys.onLeftPressed:   function(e) { wpPickerOverlay.cycleLightbox(-1); e.accepted = true }
            Keys.onRightPressed:  function(e) { wpPickerOverlay.cycleLightbox(+1); e.accepted = true }
            Keys.onUpPressed:     function(e) { wpPickerOverlay.cycleLightbox(-1); e.accepted = true }
            Keys.onDownPressed:   function(e) { wpPickerOverlay.cycleLightbox(+1); e.accepted = true }
            Keys.onEscapePressed: function(e) { wpPickerOverlay.closeLightbox(); e.accepted = true }
            Keys.onReturnPressed: function(e) { wpPickerOverlay.lbApply(); e.accepted = true }

            // Scrim: click-away dismisses. hoverEnabled:false lets the grid tiles
            // beneath keep receiving hover.
            MouseArea {
                anchors.fill: parent
                hoverEnabled: false
                onClicked: wpPickerOverlay.closeLightbox()
            }

            Column {
                id: wpLbCol
                anchors.centerIn: parent
                spacing: 12

                property real availW: wpLightbox.width  - 120
                property real availH: wpLightbox.height - 180
                property real iw: wpLbStage.focusCell && wpLbStage.focusCell.srcW > 0 ? wpLbStage.focusCell.srcW : 16
                property real ih: wpLbStage.focusCell && wpLbStage.focusCell.srcH > 0 ? wpLbStage.focusCell.srcH : 16
                property real fit:   Math.min(availW / iw, availH / ih, 1)
                property real boxW:  Math.max(220, Math.min(availW, iw * fit))
                property real boxH:  Math.max(160, Math.min(availH, ih * fit))
                property real stageW: wpLightbox.width - 40

                Item {
                    id: wpLbStage
                    width:  wpLbCol.stageW
                    height: wpLbCol.boxH
                    clip: true
                    Behavior on height { NumberAnimation { duration: 200; easing.type: Easing.OutCubic } }

                    readonly property real nbW: Math.max(0, (wpLbStage.width - wpLbCol.boxW) / 2 + 60)
                    readonly property int focusIdx: {
                        const i = wpPickerOverlay._filtered.indexOf(wpPickerOverlay._lbPath)
                        return i >= 0 ? i : 0
                    }
                    property Item focusCell: null

                    Repeater {
                        model: wpPickerOverlay._lbPath !== "" ? wpPickerOverlay._filtered : []
                        delegate: Item {
                            id: wpCarCell
                            required property int    index
                            required property string modelData

                            // Role relative to the focused image, wrapped so the
                            // coverflow cycles circularly (last sits left of first).
                            readonly property int role: {
                                const n = wpPickerOverlay._filtered.length
                                let r = index - wpLbStage.focusIdx
                                if (n > 2) {
                                    if (r >  n / 2) r -= n
                                    if (r < -n / 2) r += n
                                }
                                return r
                            }
                            readonly property bool near: Math.abs(role) <= 2
                            readonly property real srcW: wpCarImg.sourceSize.width
                            readonly property real srcH: wpCarImg.sourceSize.height
                            onRoleChanged: if (role === 0) wpLbStage.focusCell = wpCarCell
                            Component.onCompleted: if (role === 0) wpLbStage.focusCell = wpCarCell

                            x: role === 0 ? (wpLbStage.width - wpLbCol.boxW) / 2
                               : role === -1 ? 0
                               : role === 1 ? wpLbStage.width - wpLbStage.nbW
                               : role < -1 ? -wpLbStage.nbW
                               : wpLbStage.width
                            width: role === 0 ? wpLbCol.boxW : wpLbStage.nbW
                            y: (wpLbStage.height - height) / 2
                            height: role === 0 ? wpLbCol.boxH : wpLbCol.boxH * 0.8
                            z: role === 0 ? 10 : 1
                            visible: near

                            Behavior on x      { NumberAnimation { duration: 260; easing.type: Easing.OutCubic } }
                            Behavior on width  { NumberAnimation { duration: 260; easing.type: Easing.OutCubic } }
                            Behavior on height { NumberAnimation { duration: 260; easing.type: Easing.OutCubic } }

                            Image {
                                id: wpCarImg
                                anchors.fill: parent
                                source: wpCarCell.near ? "file://" + wpCarCell.modelData : ""
                                fillMode: Image.PreserveAspectCrop
                                asynchronous: true
                                cache: true
                                smooth: true
                                layer.enabled: wpCarCell.near
                                layer.effect: MultiEffect {
                                    maskEnabled: true
                                    maskSource: wpCarMask
                                    maskThresholdMin: 0.5
                                    maskSpreadAtMin: 1.0
                                }
                            }
                            Item {
                                id: wpCarMask
                                anchors.fill: parent
                                opacity: 0
                                layer.enabled: true
                                Rectangle {
                                    anchors.fill: parent
                                    radius: 18
                                    color: "white"
                                }
                            }
                        }
                    }

                    // Click the focused image to dismiss too.
                    MouseArea {
                        anchors.centerIn: parent
                        width: wpLbCol.boxW
                        height: wpLbCol.boxH
                        cursorShape: Qt.PointingHandCursor
                        onClicked: wpPickerOverlay.closeLightbox()
                    }
                }

                RowLayout {
                    width: wpLbStage.width
                    spacing: 10
                    Text {
                        Layout.fillWidth: true
                        text: wpPickerOverlay._lbPath.split("/").pop()
                        color: "#ffffff"
                        font.pixelSize: 13
                        font.family: Config.labelFont
                        elide: Text.ElideRight
                    }
                    Rectangle {
                        Layout.preferredWidth: wpLbApplyText.implicitWidth + 28
                        Layout.preferredHeight: 32
                        radius: 16
                        color: wpLbApplyArea.containsMouse
                            ? Qt.lighter(Theme.cPrimary, 1.12) : Theme.cPrimary
                        Behavior on color { ColorAnimation { duration: 120 } }
                        Text {
                            id: wpLbApplyText
                            anchors.centerIn: parent
                            text: "Set as icon"
                            color: Theme.cOnPrimary
                            font.pixelSize: 12
                            font.family: Config.labelFont
                        }
                        MouseArea {
                            id: wpLbApplyArea
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: wpPickerOverlay.lbApply()
                        }
                    }
                }
            }
        }

        // FocusScope for keyboard navigation and search management
        FocusScope {
            visible: wpPickerOverlay.visible
            Keys.onEscapePressed: wpPickerOverlay.close()
        }
    }

    // ═══════════════════════════════════════════════════════════════════════
    //  CC / Dock custom-icon gallery
    //  Grid of images from ~/Pictures/Icons. Picking one sets
    //  Config.ccCustomIconPath (and the custom mode) which the bar CC module
    //  and the dock start button both render. Opens from Bar:Icons → Control
    //  Center → Icon Mode = Custom.
    // ═══════════════════════════════════════════════════════════════════════
    Rectangle {
        id: ccIconGalleryOverlay
        anchors { fill: panel; margins: 1 }
        z: 12
        visible: false
        radius: 20
        clip: true
        color: Qt.rgba(Theme.cOnSecondary.r, Theme.cOnSecondary.g,
                       Theme.cOnSecondary.b, 0.97)
        border.width: 1
        border.color: Qt.rgba(Theme.cOutVar.r, Theme.cOutVar.g, Theme.cOutVar.b, 0.40)
        scale: visible ? 1.0 : 0.94
        transformOrigin: Item.Top
        opacity: visible ? 1.0 : 0.0
        Behavior on scale   { NumberAnimation { duration: 160; easing.type: Easing.OutCubic } }
        Behavior on opacity { NumberAnimation { duration: 140 } }

        readonly property string dir: Quickshell.env("HOME") + "/Pictures/Icons"
        property var  images:   []
        property bool scanning: false
        property string searchText: ""
        // Per-tab search so switching Folder ⇄ Iconify never carries the query over.
        property string folderSearch: ""
        property string iconSearch:   ""
        readonly property var filtered: {
            const q = searchText.trim().toLowerCase()
            return q ? images.filter(function(p) { return p.split('/').pop().toLowerCase().includes(q) })
                     : images
        }

        // ── Tab state: local folder vs. remote Iconify search ────────────────
        property string activeTab: "folder"   // "folder" | "iconify"

        // ── Iconify state ─────────────────────────────────────────────────────
        // Free, keyless API (https://api.iconify.design). Search returns a list
        // of "prefix:name" ids; each id renders as an SVG via iconUrl().
        property var  iconResults: []
        property bool iconLoading: false
        property string iconError: ""

        // Convert a Theme colour to a lowercase 6-digit hex (no '#') for the
        // Iconify ?color= param, so downloaded/saved SVGs bake in cOnSecondary.
        function _hex(c) {
            const h = function(n) { return ("0" + Math.round(n * 255).toString(16)).slice(-2) }
            return h(c.r) + h(c.g) + h(c.b)
        }
        function iconUrl(id, size) {
            if (!id) return ""
            const i = id.indexOf(":")
            const prefix = id.slice(0, i), name = id.slice(i + 1)
            let url = "https://api.iconify.design/" + prefix + "/" + name
                    + ".svg?color=%23" + _hex(Theme.cOnSecondary)
            if (size) url += "&width=" + size
            return url
        }

        // ── Batched Iconify fetch queue ───────────────────────────────────────
        // The public API is Cloudflare rate-limited, and fetching every result
        // as its own /{prefix}/{name}.svg request fires ~96 parallel calls that
        // get throttled past the first handful. Instead we group results by
        // icon-set prefix and pull each set in ONE bulk JSON call
        // (/{prefix}.json?icons=a,b,c), then assemble the SVGs locally — turning
        // ~96 requests into a handful. A small worker pool + watchdog keeps a
        // hung/failed batch from stalling the rest.
        property var iconSources: []        // per-index data-URI ("" = pending)
        property var  _icQueue: []          // pending batch tasks {prefix, items, attempt}
        property var  _icInflight: []       // in-flight {id, task, gen, attempt, t0, done}
        property int  _icActive: 0          // in-flight request count
        property int  _icGen: 0             // generation; ignores stale callbacks
        property int  _icReqSeq: 0          // monotonic request id
        readonly property int _icMax: 3     // max parallel batch requests
        readonly property int _icChunk: 50  // max icons per bulk request

        function _setIconSource(i, uri) {
            const arr = ccIconGalleryOverlay.iconSources.slice(0)
            while (arr.length <= i) arr.push("")
            arr[i] = uri
            ccIconGalleryOverlay.iconSources = arr
        }
        function _startIconQueue() {
            const g = ccIconGalleryOverlay
            g._icGen++                       // invalidate any in-flight from the last search
            g.iconSources = []
            g._icInflight = []               // reset tracker + counter together so stale
            g._icActive = 0                  // completions become harmless no-ops
            // group result indices by icon-set prefix
            const byPrefix = {}
            for (let i = 0; i < g.iconResults.length; i++) {
                const id = g.iconResults[i]
                const c = id.indexOf(":")
                const prefix = id.slice(0, c), name = id.slice(c + 1)
                if (!byPrefix[prefix]) byPrefix[prefix] = []
                byPrefix[prefix].push({ name: name, i: i })
            }
            const q = []
            const keys = Object.keys(byPrefix)
            for (let p = 0; p < keys.length; p++) {
                const items = byPrefix[keys[p]]
                for (let s = 0; s < items.length; s += g._icChunk)
                    q.push({ prefix: keys[p], items: items.slice(s, s + g._icChunk), attempt: 0 })
            }
            g._icQueue = q
            g._pumpIcons()
        }
        function _pumpIcons() {
            const g = ccIconGalleryOverlay
            while (g._icActive < g._icMax && g._icQueue.length > 0) {
                const task = g._icQueue.shift()
                g._loadBatch(task, g._icGen, task.attempt)
            }
        }
        function _loadBatch(task, gen, attempt) {
            const g = ccIconGalleryOverlay
            const id = ++g._icReqSeq
            g._icInflight.push({ id: id, task: task, gen: gen, attempt: attempt, t0: Date.now(), done: false })
            g._icActive++
            let names = ""
            for (let m = 0; m < task.items.length; m++)
                names += (m ? "," : "") + task.items[m].name
            const xhr = new XMLHttpRequest()
            xhr.open("GET", "https://api.iconify.design/" + task.prefix
                     + ".json?icons=" + encodeURIComponent(names))
            xhr.onreadystatechange = function() {
                if (xhr.readyState === XMLHttpRequest.DONE)
                    g._finishIconReq(id, xhr)
            }
            try { xhr.send() } catch (e) { g._finishIconReq(id, null) }
        }
        // Single completion path: frees the worker slot exactly once and always
        // re-pumps, so a thrown error or a watchdog timeout can never leave the
        // queue wedged with fewer than _icMax usable slots.
        function _finishIconReq(id, xhr) {
            const g = ccIconGalleryOverlay
            const arr = g._icInflight
            let idx = -1
            for (let k = 0; k < arr.length; k++) { if (arr[k].id === id) { idx = k; break } }
            if (idx < 0 || arr[idx].done) return
            const rec = arr[idx]
            rec.done = true
            arr.splice(idx, 1)
            g._icActive--
            let loaded = false
            if (xhr && xhr.status === 200 && xhr.responseText) {
                try {
                    const data = JSON.parse(xhr.responseText)
                    const defs = data.icons || {}
                    const aliases = data.aliases || {}
                    const baseW = data.width || 16, baseH = data.height || 16
                    const hex = g._hex(Theme.cOnSecondary)
                    const items = rec.task.items
                    for (let m = 0; m < items.length; m++) {
                        let d = defs[items[m].name]
                        if (!d && aliases[items[m].name])
                            d = defs[aliases[items[m].name].parent]
                        if (!d || !d.body) continue
                        const w = d.width || baseW, h = d.height || baseH
                        const svg = "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"96\" height=\"96\" "
                                + "viewBox=\"0 0 " + w + " " + h + "\" style=\"color:#" + hex + "\">"
                                + d.body + "</svg>"
                        g._setIconSource(items[m].i,
                                "data:image/svg+xml;charset=utf-8," + encodeURIComponent(svg))
                        loaded = true
                    }
                } catch (e) { loaded = false }
            }
            // Retry a fully-failed batch (throttle/hang), not a partial one.
            if (!loaded && rec.gen === g._icGen && rec.attempt < 5)
                g._icQueue.push({ prefix: rec.task.prefix, items: rec.task.items, attempt: rec.attempt + 1 })
            g._pumpIcons()
        }

        // Watchdog: Quickshell's XMLHttpRequest has no timeout/abort, so a
        // request that never reaches DONE would otherwise pin a worker slot
        // forever and stall every tile behind it. Force-fail anything older
        // than 9s so its slot frees up and it can be retried.
        Timer {
            id: ccIconWatchdog
            interval: 1500
            repeat: true
            running: ccIconGalleryOverlay._icActive > 0
            onTriggered: {
                const g = ccIconGalleryOverlay
                const now = Date.now()
                const arr = g._icInflight
                for (let k = arr.length - 1; k >= 0; k--) {
                    const rec = arr[k]
                    if (rec && !rec.done && rec.t0 && (now - rec.t0) > 9000)
                        g._finishIconReq(rec.id, null)
                }
            }
        }

        function fetchIcons(q) {
            const query = (q !== undefined ? q : searchText).trim()
            if (!query) { iconResults = []; iconSources = []; _icQueue = []; iconError = ""; iconLoading = false; return }
            iconLoading = true
            iconError = ""
            const url = "https://api.iconify.design/search?query="
                    + encodeURIComponent(query) + "&limit=96"
            if (typeof XMLHttpRequest === "undefined") {
                iconLoading = false
                iconError = "Network requests unavailable."
                return
            }
            const xhr = new XMLHttpRequest()
            xhr.open("GET", url)
            xhr.onreadystatechange = function() {
                if (xhr.readyState !== XMLHttpRequest.DONE) return
                ccIconGalleryOverlay.iconLoading = false
                if (xhr.status === 200) {
                    try {
                        const json = JSON.parse(xhr.responseText)
                        ccIconGalleryOverlay.iconResults = json.icons || []
                        ccIconGalleryOverlay._startIconQueue()
                        if (ccIconGalleryOverlay.iconResults.length === 0)
                            ccIconGalleryOverlay.iconError = "No icons found for \u201C" + query + "\u201D."
                    } catch (e) {
                        ccIconGalleryOverlay.iconError = "Failed to parse Iconify results."
                    }
                } else {
                    ccIconGalleryOverlay.iconError = "Iconify request failed (" + xhr.status + ")."
                }
            }
            xhr.send()
        }

        // Debounced search while typing in the Iconify tab.
        Timer {
            id: ccIconDebounce
            interval: 350
            repeat: false
            onTriggered: ccIconGalleryOverlay.fetchIcons()
        }
        onSearchTextChanged: {
            if (activeTab === "iconify") ccIconDebounce.restart()
        }

        // ── Download an Iconify SVG into ~/Pictures/Icons and apply it ────────
        property string iconDownloading: ""   // id currently being fetched
        function downloadAndApply(id) {
            if (!id) return
            const fname = id.replace(":", "-") + ".svg"
            ccIconDownloadProc._url  = iconUrl(id, 256)
            ccIconDownloadProc._dest = dir + "/" + fname
            ccIconDownloadProc._id   = id
            iconDownloading = id
            ccIconDownloadProc.running = true
        }
        Process {
            id: ccIconDownloadProc
            property string _url: ""
            property string _dest: ""
            property string _id: ""
            command: _url && _dest
                ? ["bash", "-c", "mkdir -p \"$2\"; curl -fsSL --max-time 20 \"$1\" -o \"$3\"",
                   "--", _url, ccIconGalleryOverlay.dir, _dest]
                : ["bash", "-c", "exit 1"]
            onExited: function(code) {
                if (code === 0) {
                    Config.ccCustomIconPath = _dest
                    Config.ccIconMode = "custom"
                    ccIconGalleryOverlay.closeLightbox()
                    ccIconGalleryOverlay._scan()   // surface the new file in the Folder tab
                } else {
                    ccIconGalleryOverlay.iconError = "Download failed."
                }
                ccIconGalleryOverlay.iconDownloading = ""
            }
        }

        // ── Lightbox preview (right-click a tile; mirrors wallpaper/shell.qml) ─
        property string lbKind: ""    // "" | "folder" | "iconify"
        property int    lbIndex: -1
        readonly property bool lbOpen: lbKind !== ""
        readonly property var  lbList: lbKind === "iconify" ? iconResults : filtered
        readonly property string lbRef: (lbOpen && lbIndex >= 0 && lbIndex < lbList.length)
                                        ? lbList[lbIndex] : ""
        readonly property string lbName: lbKind === "iconify"
                                         ? lbRef : (lbRef ? lbRef.split('/').pop() : "")
        readonly property string lbSource: !lbOpen ? ""
                                 : (lbKind === "iconify" ? iconUrl(lbRef, 256)
                                                         : "file://" + lbRef)

        function openLightbox(kind, index) { lbKind = kind; lbIndex = index }
        function closeLightbox() { lbKind = ""; lbIndex = -1 }
        function cycleLightbox(delta) {
            const n = lbList.length
            if (!lbOpen || n === 0) return
            lbIndex = (lbIndex + delta + n) % n
        }
        function lbApply() {
            if (!lbOpen) return
            if (lbKind === "iconify") downloadAndApply(lbRef)
            else { Config.ccCustomIconPath = lbRef; Config.ccIconMode = "custom"; closeLightbox() }
        }

        // Block clicks/wheel from leaking to the CC panel behind.
        MouseArea {
            anchors.fill: parent
            enabled: ccIconGalleryOverlay.visible
            acceptedButtons: Qt.AllButtons
            onWheel: function(e) { e.accepted = true }
        }

        function open()  {
            searchText = ""; folderSearch = ""; iconSearch = ""; activeTab = "folder"
            _focusedIdx = -1; closeLightbox(); visible = true
            if (images.length === 0) _scan()
            Qt.callLater(function() { ccGalSearch.forceActiveFocus() })
        }
        function close() { closeLightbox(); visible = false }

        property int _focusedIdx: -1
        function moveFocus(delta) {
            const list = activeTab === "folder" ? filtered : iconResults
            const n = list.length
            if (!n) return
            if (_focusedIdx < 0) _focusedIdx = delta > 0 ? 0 : n - 1
            else _focusedIdx = ((_focusedIdx + delta) % n + n) % n
            const grid = activeTab === "folder" ? ccGalGrid : ccIconGrid
            const flick = activeTab === "folder" ? ccGalFlickable : ccIconFlickable
            const cols = Math.max(1, grid.columns)
            const row = Math.floor(_focusedIdx / cols)
            const itemH = 92 + 12
            const yTop = row * itemH
            const yBot = yTop + itemH + 12
            if (yTop < flick.contentY)
                flick.contentY = Math.max(0, yTop - 6)
            else if (yBot > flick.contentY + flick.height)
                flick.contentY = Math.min(Math.max(0, flick.contentHeight - flick.height), yBot - flick.height)
        }
        function activateFocused() {
            if (activeTab === "folder") {
                if (_focusedIdx < 0 || _focusedIdx >= filtered.length) return
                Config.ccCustomIconPath = filtered[_focusedIdx]
                Config.ccIconMode = "custom"
                close()
            } else {
                if (_focusedIdx < 0 || _focusedIdx >= iconResults.length) return
                downloadAndApply(iconResults[_focusedIdx])
            }
        }

        // Pre-scan the local icon folder on CC launch (the CC is Loader-gated on
        // ControlCenterState.visible, so this fires every open) so the Folder tab
        // is populated before the gallery is shown. Iconify stays on-demand since
        // it needs a search query.
        Component.onCompleted: { if (LicenseState.activated) _scan() }

        function _scan() {
            images = []
            scanning = true
            if (ccIconScanProc.running) ccIconScanProc.running = false
            Qt.callLater(function() { ccIconScanProc.running = true })
        }

        Process {
            id: ccIconScanProc
            property var _buf: []
            command: ["bash", "-c",
                "find \"$1\" -maxdepth 1 -type f " +
                "\\( -iname '*.png' -o -iname '*.svg' -o -iname '*.jpg' " +
                "-o -iname '*.jpeg' -o -iname '*.webp' -o -iname '*.gif' " +
                "-o -iname '*.bmp' \\) -print 2>/dev/null | sort",
                "--", ccIconGalleryOverlay.dir]
            stdout: SplitParser {
                splitMarker: "\n"
                onRead: function(l) { const t = l.trim(); if (t) ccIconScanProc._buf.push(t) }
            }
            onRunningChanged: if (running) _buf = []
            onExited: {
                ccIconGalleryOverlay.images = _buf.slice()
                ccIconGalleryOverlay.scanning = false
            }
        }

        // ── Delete a local icon, then rescan the folder ───────────────────────
        // Mirrors wallpaper/shell.qml: the hover badge calls this, rm runs, and on
        // success we drop the lightbox if it was previewing this file, reset to the
        // glyph mode if it was the active CC icon, and rescan ~/Pictures/Icons.
        function deleteImage(path) {
            if (!path) return
            ccIconDeleteProc._path = path
            if (ccIconDeleteProc.running) ccIconDeleteProc.running = false
            Qt.callLater(function() { ccIconDeleteProc.running = true })
        }
        Process {
            id: ccIconDeleteProc
            property string _path: ""
            command: ["bash", "-c", "rm -f -- \"$1\"", "--", _path]
            onExited: function() {
                if (ccIconGalleryOverlay.lbKind === "folder" && ccIconGalleryOverlay.lbRef === _path)
                    ccIconGalleryOverlay.closeLightbox()
                if (Config.ccCustomIconPath === _path) {
                    Config.ccCustomIconPath = ""
                    Config.ccIconMode = "glyph"
                }
                ccIconGalleryOverlay._scan()
            }
        }

        ColumnLayout {
            anchors { fill: parent; margins: 16 }
            spacing: 12

            RowLayout {
                Layout.fillWidth: true; spacing: 8
                // Folder | Iconify source toggle (styled like the CC mode pills)
                Rectangle {
                    Layout.preferredWidth: 150; Layout.preferredHeight: 30
                    Layout.alignment: Qt.AlignVCenter
                    radius: 15
                    color: Qt.rgba(Theme.cInversePrimary.r, Theme.cInversePrimary.g,
                                   Theme.cInversePrimary.b, 0.12)
                    border.width: 1
                    border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.18)
                    Row {
                        id: ccGalTabRow
                        anchors { fill: parent; margins: 2 }
                        spacing: 2
                        Repeater {
                            model: ["folder", "iconify"]
                            delegate: Rectangle {
                                required property string modelData
                                readonly property bool sel: ccIconGalleryOverlay.activeTab === modelData
                                width: (ccGalTabRow.width - 2) / 2
                                height: ccGalTabRow.height
                                radius: 13
                                color: sel ? Qt.rgba(Theme.cSurfaceTint.r, Theme.cSurfaceTint.g,
                                                     Theme.cSurfaceTint.b, 0.85)
                                           : (tabMa.containsMouse
                                              ? Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.10)
                                              : "transparent")
                                Behavior on color { ColorAnimation { duration: 120 } }
                                Text {
                                    anchors.centerIn: parent
                                    text: modelData === "folder" ? "Folder" : "Iconify"
                                    color: sel ? Theme.cOnSecondary : Theme.cOnSurfVar
                                    font.family: Config.labelFont; font.pixelSize: 12
                                    font.weight: sel ? Font.DemiBold : Font.Normal
                                }
                                MouseArea {
                                    id: tabMa
                                    anchors.fill: parent; hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: {
                                        const g = ccIconGalleryOverlay
                                        // stash the query under the tab we're leaving,
                                        // then restore the entering tab's own query
                                        if (g.activeTab === "folder") g.folderSearch = g.searchText
                                        else g.iconSearch = g.searchText
                                        g.activeTab = modelData
                                        g._focusedIdx = -1
                                        g.searchText = (modelData === "folder") ? g.folderSearch : g.iconSearch
                                        ccGalSearch.forceActiveFocus()
                                    }
                                }
                            }
                        }
                    }
                }
                // Search bar (styled like the wallpaper picker)
                Rectangle {
                    Layout.fillWidth: true
                    height: 30; radius: 20
                    color: Qt.rgba(Theme.cInversePrimary.r, Theme.cInversePrimary.g,
                                   Theme.cInversePrimary.b, 0.12)
                    border.width: 1
                    border.color: ccGalSearch.activeFocus
                        ? Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.55)
                        : Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.18)
                    Behavior on border.color { ColorAnimation { duration: 150 } }
                    RowLayout {
                        anchors { fill: parent; leftMargin: 10; rightMargin: 8 }
                        spacing: 6
                        Text {
                            text: "\u{F0349}"
                            color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.5)
                            font.pixelSize: 13; font.family: Config.fontFamily
                        }
                        TextInput {
                            id: ccGalSearch
                            Layout.fillWidth: true
                            color: Theme.cPrimary
                            font.family: Config.labelFont
                            font.pixelSize: 12
                            verticalAlignment: TextInput.AlignVCenter
                            clip: true
                            selectionColor: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.10)
                            text: ccIconGalleryOverlay.searchText
                            onTextChanged: ccIconGalleryOverlay.searchText = text
                            Keys.onEscapePressed: {
                                if (ccIconGalleryOverlay.searchText !== "") {
                                    ccIconGalleryOverlay.searchText = ""
                                    ccGalSearch.deselect()
                                } else {
                                    ccIconGalleryOverlay.close()
                                }
                            }
                            Keys.onLeftPressed:  function(e) { ccIconGalleryOverlay.moveFocus(-1); e.accepted = true }
                            Keys.onRightPressed: function(e) { ccIconGalleryOverlay.moveFocus(+1); e.accepted = true }
                            Keys.onUpPressed:    function(e) { ccIconGalleryOverlay.moveFocus(-(ccIconGalleryOverlay.activeTab === "folder" ? ccGalGrid.columns : ccIconGrid.columns)); e.accepted = true }
                            Keys.onDownPressed:  function(e) { ccIconGalleryOverlay.moveFocus(+(ccIconGalleryOverlay.activeTab === "folder" ? ccGalGrid.columns : ccIconGrid.columns)); e.accepted = true }
                            Keys.onReturnPressed: function(e) { ccIconGalleryOverlay.activateFocused(); e.accepted = true }
                            Keys.onEnterPressed:  function(e) { ccIconGalleryOverlay.activateFocused(); e.accepted = true }
                            focus: true
                        }
                    }
                    MouseArea {
                        anchors.fill: parent
                        onClicked: ccGalSearch.forceActiveFocus()
                    }
                }
                // Close button (themed like the wallpaper picker)
                Rectangle {
                    width: 26; height: 26; radius: 13
                    color: ccGalCloseMa.containsMouse
                        ? Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.15)
                        : Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.07)
                    Text {
                        anchors.centerIn: parent; text: "\u{F0159}"
                        font.family: Config.fontFamily; font.pixelSize: 14
                        color: Theme.cPrimary
                    }
                    MouseArea {
                        id: ccGalCloseMa; anchors.fill: parent; hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: ccIconGalleryOverlay.close()
                    }
                    Behavior on color { ColorAnimation { duration: 120 } }
                }
            }

            Text {
                Layout.alignment: Qt.AlignHCenter
                Layout.topMargin: 24
                readonly property bool folderTab: ccIconGalleryOverlay.activeTab === "folder"
                readonly property bool fEmpty: ccIconGalleryOverlay.filtered.length === 0
                                               && !ccIconGalleryOverlay.scanning
                readonly property bool iEmpty: ccIconGalleryOverlay.activeTab === "iconify"
                                               && ccIconGalleryOverlay.iconResults.length === 0
                visible: folderTab ? fEmpty : iEmpty
                text: {
                    if (folderTab)
                        return ccIconGalleryOverlay.images.length === 0
                             ? "No images found.\nAdd PNG / SVG / JPG files to ~/Pictures/Icons."
                             : "No icons match your search."
                    if (ccIconGalleryOverlay.iconLoading) return "Searching Iconify\u2026"
                    if (ccIconGalleryOverlay.iconError)   return ccIconGalleryOverlay.iconError
                    if (ccIconGalleryOverlay.searchText.trim() === "")
                        return "Search 200k+ open-source icons.\nType a keyword \u00B7 right-click to preview."
                    return "No icons found."
                }
                horizontalAlignment: Text.AlignHCenter
                color: Theme.cOnSurfVar
                font.family: Config.fontFamily
                font.pixelSize: 13
            }

            Flickable {
                id: ccGalFlickable
                visible: ccIconGalleryOverlay.activeTab === "folder"
                Layout.fillWidth: true
                Layout.fillHeight: true
                contentHeight: ccGalGrid.implicitHeight + 12
                boundsBehavior: Flickable.StopAtBounds
                clip: true

                ScrollBar.vertical: ScrollBar {
                    id: ccGalScroll
                    policy: (ccGalFlickable.contentHeight > ccGalFlickable.height) ? ScrollBar.AlwaysOn : ScrollBar.AlwaysOff
                    visible: ccGalFlickable.contentHeight > ccGalFlickable.height
                    width: 6
                    padding: 1
                    contentItem: Rectangle {
                        implicitWidth: 4
                        radius: 2
                        color: ccGalScroll.pressed ? Theme.cPrimary
                             : (ccGalScroll.hovered ? Qt.lighter(Theme.cPrimary, 1.2)
                             : Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.45))
                        Behavior on color { ColorAnimation { duration: 150 } }
                    }
                    background: Rectangle { color: "transparent" }
                }

                Grid {
                    id: ccGalGrid
                    x: 8; y: 8
                    width: parent.width - 16
                    columns: Math.max(2, Math.floor((width + 12) / (92 + 12)))
                    spacing: 12

                    Repeater {
                        model: ccIconGalleryOverlay.filtered
                        delegate: Item {
                            id: ccGalCell
                            required property string modelData
                            required property int index
                            readonly property bool selected: Config.ccCustomIconPath === modelData
                            readonly property bool isFocused: index === ccIconGalleryOverlay._focusedIdx
                            width: 92; height: 92
                            scale: (ccGalCell.isFocused || galCellMa.containsMouse) ? 1.08 : 1.0
                            z: (ccGalCell.isFocused || galCellMa.containsMouse) ? 10 : 0
                            Behavior on scale { NumberAnimation { duration: 150; easing.type: Easing.OutCubic } }

                            // Card (rounded; clips the image to the radius)
                            Rectangle {
                                id: ccGalCard
                                anchors.fill: parent
                                radius: 12
                                clip: true
                                color: galCellMa.containsMouse
                                       ? Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.5)
                                       : Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.35)
                                border.width: ccGalCell.selected ? 2 : 1
                                border.color: ccGalCell.selected ? Theme.cSurfaceTint
                                        : Qt.rgba(Theme.cOutVar.r, Theme.cOutVar.g, Theme.cOutVar.b, 0.3)

                                Image {
                                    anchors { fill: parent; margins: 10 }
                                    source: "file://" + ccGalCell.modelData
                                    sourceSize.width: 144
                                    sourceSize.height: 144
                                    fillMode: Image.PreserveAspectFit
                                    smooth: true
                                    mipmap: true
                                    asynchronous: true
                                }
                            }

                            // Inset filename pill (matches clipboard image cards)
                            Rectangle {
                                anchors { left: ccGalCard.left; right: ccGalCard.right; bottom: ccGalCard.bottom; margins: 4 }
                                height: 20
                                radius: 10
                                z: 2
                                visible: galCellMa.containsMouse || ccGalExpArea.containsMouse || ccGalDelArea.containsMouse
                                color: Qt.rgba(0, 0, 0, 0.56)
                                border.width: 1
                                border.color: Qt.rgba(1, 1, 1, 0.10)
                                Text {
                                    anchors { fill: parent; leftMargin: 7; rightMargin: 7 }
                                    text: ccGalCell.modelData.split('/').pop()
                                    color: "#f2f4f8"; font.pixelSize: 10
                                    elide: Text.ElideRight; verticalAlignment: Text.AlignVCenter
                                    horizontalAlignment: Text.AlignHCenter
                                }
                            }

                            // Delete badge — top-left (matches clipboard tab parity)
                            Rectangle {
                                anchors {
                                    top:    ccGalCard.top
                                    left:   ccGalCard.left
                                    topMargin:   4
                                    leftMargin:  4
                                }
                                width: 20; height: 20; radius: 10
                                color: ccGalDelArea.containsMouse
                                    ? Qt.lighter(Theme.cSecondary, 1.18) : Theme.cSecondary
                                visible: galCellMa.containsMouse || ccGalDelArea.containsMouse || ccGalExpArea.containsMouse
                                z: 20
                                Text {
                                    anchors.fill: parent
                                    horizontalAlignment: Text.AlignHCenter
                                    verticalAlignment: Text.AlignVCenter
                                    text: "\u{F0A7A}"
                                    color: Theme.cOnSecondary
                                    font.pixelSize: 11; font.family: "Symbols Nerd Font Mono"
                                }
                                MouseArea {
                                    id: ccGalDelArea
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: ccIconGalleryOverlay.deleteImage(ccGalCell.modelData)
                                }
                            }

                            // Preview/expand badge — top-right (matches clipboard tab parity)
                            Rectangle {
                                anchors {
                                    top:    ccGalCard.top
                                    right:  ccGalCard.right
                                    topMargin:   4
                                    rightMargin: 4
                                }
                                width: 20; height: 20; radius: 10
                                color: ccGalExpArea.containsMouse
                                    ? Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.88)
                                    : Qt.rgba(0, 0, 0, 0.55)
                                border.width: 1
                                border.color: ccGalExpArea.containsMouse
                                    ? Theme.cPrimary : Qt.rgba(1, 1, 1, 0.22)
                                visible: galCellMa.containsMouse || ccGalDelArea.containsMouse || ccGalExpArea.containsMouse
                                z: 20
                                Text {
                                    anchors.fill: parent
                                    horizontalAlignment: Text.AlignHCenter
                                    verticalAlignment: Text.AlignVCenter
                                    text: "\u{F0E96}"
                                    color: ccGalExpArea.containsMouse ? Theme.cOnPrimary : "#ffffff"
                                    font.pixelSize: 10; font.family: Theme.fontFamily
                                }
                                MouseArea {
                                    id: ccGalExpArea
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: ccIconGalleryOverlay.openLightbox("folder", ccGalCell.index)
                                }
                            }

                            MouseArea {
                                id: galCellMa
                                anchors.fill: parent
                                hoverEnabled: true
                                acceptedButtons: Qt.LeftButton | Qt.RightButton
                                cursorShape: Qt.PointingHandCursor
                                onEntered: ccIconGalleryOverlay._focusedIdx = ccGalCell.index
                                onClicked: function(mouse) {
                                    if (mouse.button === Qt.RightButton) {
                                        ccIconGalleryOverlay.openLightbox("folder", ccGalCell.index)
                                    } else {
                                        Config.ccCustomIconPath = ccGalCell.modelData
                                        Config.ccIconMode = "custom"
                                        ccIconGalleryOverlay.close()
                                    }
                                }
                            }
                        }
                    }
                }
            }

            // ── Iconify results grid ──────────────────────────────────────
            Flickable {
                id: ccIconFlickable
                visible: ccIconGalleryOverlay.activeTab === "iconify"
                Layout.fillWidth: true
                Layout.fillHeight: true
                contentHeight: ccIconGrid.implicitHeight + 12
                boundsBehavior: Flickable.StopAtBounds
                clip: true

                ScrollBar.vertical: ScrollBar {
                    id: ccIconScroll
                    policy: (ccIconFlickable.contentHeight > ccIconFlickable.height) ? ScrollBar.AlwaysOn : ScrollBar.AlwaysOff
                    visible: ccIconFlickable.contentHeight > ccIconFlickable.height
                    width: 6
                    padding: 1
                    contentItem: Rectangle {
                        implicitWidth: 4
                        radius: 2
                        color: ccIconScroll.pressed ? Theme.cPrimary
                             : (ccIconScroll.hovered ? Qt.lighter(Theme.cPrimary, 1.2)
                             : Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.45))
                        Behavior on color { ColorAnimation { duration: 150 } }
                    }
                    background: Rectangle { color: "transparent" }
                }

                Grid {
                    id: ccIconGrid
                    x: 8; y: 8
                    width: parent.width - 16
                    columns: Math.max(2, Math.floor((width + 12) / (92 + 12)))
                    spacing: 12

                    Repeater {
                        model: ccIconGalleryOverlay.iconResults
                        delegate: Item {
                            id: ccIconCell
                            required property string modelData
                            required property int index
                            readonly property bool busy: ccIconGalleryOverlay.iconDownloading === modelData
                            readonly property bool isFocused: index === ccIconGalleryOverlay._focusedIdx
                            width: 92; height: 92
                            scale: (ccIconCell.isFocused || iconCellMa.containsMouse) ? 1.08 : 1.0
                            z: (ccIconCell.isFocused || iconCellMa.containsMouse) ? 10 : 0
                            Behavior on scale { NumberAnimation { duration: 150; easing.type: Easing.OutCubic } }

                            // Card uses cSurfaceTint — the exact background the bar CC
                            // island paints behind a cOnSecondary glyph — so the tinted
                            // icon previews with the same contrast it has on the bar.
                            Rectangle {
                                id: ccIconCard
                                anchors.fill: parent
                                radius: 12
                                clip: true
                                color: Theme.cSurfaceTint
                                border.width: (iconCellMa.containsMouse || ccIconCell.isFocused || ccIconCell.busy) ? 2 : 1
                                border.color: ccIconCell.isFocused ? Theme.cSurfaceTint
                                        : (iconCellMa.containsMouse || ccIconCell.busy) ? Theme.cPrimary
                                        : Qt.rgba(Theme.cOutVar.r, Theme.cOutVar.g, Theme.cOutVar.b, 0.3)
                                Behavior on border.color { ColorAnimation { duration: 120 } }

                                Image {
                                    anchors { fill: parent; margins: 24 }
                                    source: ccIconGalleryOverlay.iconSources[ccIconCell.index]
                                    sourceSize.width: 96
                                    sourceSize.height: 96
                                    fillMode: Image.PreserveAspectFit
                                    smooth: true
                                    asynchronous: true
                                    cache: true
                                }

                                // Busy overlay while the SVG downloads to ~/Pictures/Icons
                                Rectangle {
                                    anchors.fill: parent
                                    radius: 12
                                    color: Qt.rgba(0, 0, 0, 0.35)
                                    visible: ccIconCell.busy
                                    Text {
                                        anchors.centerIn: parent
                                        text: "\u2026"
                                        color: "#ffffff"; font.pixelSize: 22; font.bold: true
                                    }
                                }
                            }

                            // Preview/expand badge — top-right (matches clipboard tab parity)
                            Rectangle {
                                anchors {
                                    top:    ccIconCard.top
                                    right:  ccIconCard.right
                                    topMargin:   4
                                    rightMargin: 4
                                }
                                width: 20; height: 20; radius: 10
                                color: ccIconExpArea.containsMouse
                                    ? Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.88)
                                    : Qt.rgba(0, 0, 0, 0.55)
                                border.width: 1
                                border.color: ccIconExpArea.containsMouse
                                    ? Theme.cPrimary : Qt.rgba(1, 1, 1, 0.22)
                                visible: iconCellMa.containsMouse || ccIconExpArea.containsMouse
                                z: 20
                                Text {
                                    anchors.fill: parent
                                    horizontalAlignment: Text.AlignHCenter
                                    verticalAlignment: Text.AlignVCenter
                                    text: "\u{F0E96}"
                                    color: ccIconExpArea.containsMouse ? Theme.cOnPrimary : "#ffffff"
                                    font.pixelSize: 10; font.family: Theme.fontFamily
                                }
                                MouseArea {
                                    id: ccIconExpArea
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: ccIconGalleryOverlay.openLightbox("iconify", ccIconCell.index)
                                }
                            }

                            // Name bar (inset pill)
                            Rectangle {
                                anchors { left: ccIconCard.left; right: ccIconCard.right; bottom: ccIconCard.bottom; margins: 4 }
                                height: 20
                                radius: 10
                                z: 2
                                visible: iconCellMa.containsMouse || ccIconExpArea.containsMouse
                                color: Qt.rgba(0, 0, 0, 0.56)
                                border.width: 1
                                border.color: Qt.rgba(1, 1, 1, 0.10)
                                Text {
                                    anchors { fill: parent; leftMargin: 7; rightMargin: 7 }
                                    text: ccIconCell.modelData
                                    color: "#f2f4f8"; font.pixelSize: 10
                                    elide: Text.ElideRight; verticalAlignment: Text.AlignVCenter
                                    horizontalAlignment: Text.AlignHCenter
                                }
                            }

                            MouseArea {
                                id: iconCellMa
                                anchors.fill: parent
                                hoverEnabled: true
                                acceptedButtons: Qt.LeftButton | Qt.RightButton
                                cursorShape: Qt.PointingHandCursor
                                onEntered: ccIconGalleryOverlay._focusedIdx = ccIconCell.index
                                onClicked: function(mouse) {
                                    if (mouse.button === Qt.RightButton)
                                        ccIconGalleryOverlay.openLightbox("iconify", ccIconCell.index)
                                    else
                                        ccIconGalleryOverlay.downloadAndApply(ccIconCell.modelData)
                                }
                            }
                        }
                    }
                }
            }
        }
        
        // ── Lightbox preview (right-click a tile; mirrors wallpaper/shell.qml) ─
        Rectangle {
            id: ccIconLightbox
            anchors.fill: parent
            visible: ccIconGalleryOverlay.lbOpen
            z: 30
            radius: 20
            color: Qt.rgba(0, 0, 0, 0.74)

            focus: visible
            onVisibleChanged: if (visible) ccIconLightbox.forceActiveFocus()
                              else ccGalSearch.forceActiveFocus()
            Keys.onLeftPressed:   function(e) { ccIconGalleryOverlay.cycleLightbox(-1); e.accepted = true }
            Keys.onRightPressed:  function(e) { ccIconGalleryOverlay.cycleLightbox(+1); e.accepted = true }
            Keys.onUpPressed:     function(e) { ccIconGalleryOverlay.cycleLightbox(-1); e.accepted = true }
            Keys.onDownPressed:   function(e) { ccIconGalleryOverlay.cycleLightbox(+1); e.accepted = true }
            Keys.onEscapePressed: function(e) { ccIconGalleryOverlay.closeLightbox(); e.accepted = true }
            Keys.onReturnPressed: function(e) { ccIconGalleryOverlay.lbApply(); e.accepted = true }
            Keys.onEnterPressed:  function(e) { ccIconGalleryOverlay.lbApply(); e.accepted = true }

            // Scrim click-away dismisses (hoverEnabled false so it never eats cell hover)
            MouseArea {
                anchors.fill: parent
                hoverEnabled: false
                onClicked: ccIconGalleryOverlay.closeLightbox()
            }

            Column {
                anchors.centerIn: parent
                spacing: 16

                Rectangle {
                    anchors.horizontalCenter: parent.horizontalCenter
                    width: 240; height: 240; radius: 18
                    color: Theme.cSurfaceTint
                    border.width: 1
                    border.color: Qt.rgba(Theme.cOutVar.r, Theme.cOutVar.g, Theme.cOutVar.b, 0.4)
                    Image {
                        anchors { fill: parent; margins: 48 }
                        source: ccIconGalleryOverlay.lbSource
                        sourceSize.width: 320
                        sourceSize.height: 320
                        fillMode: Image.PreserveAspectFit
                        smooth: true
                        asynchronous: true
                    }
                }
                Text {
                    anchors.horizontalCenter: parent.horizontalCenter
                    width: 320
                    text: ccIconGalleryOverlay.lbName
                    color: "#ffffff"; font.family: Config.fontFamily; font.pixelSize: 14
                    elide: Text.ElideMiddle
                    horizontalAlignment: Text.AlignHCenter
                }
                Text {
                    anchors.horizontalCenter: parent.horizontalCenter
                    text: (ccIconGalleryOverlay.lbKind === "iconify" ? "Enter to download & apply"
                                                                      : "Enter to apply")
                          + "  \u00B7  \u2190 \u2192 cycle  \u00B7  Esc close"
                    color: Qt.rgba(1, 1, 1, 0.55)
                    font.family: Config.fontFamily; font.pixelSize: 11
                }
            }
        }
    }

    // ═══════════════════════════════════════════════════════════════════════
    //  Avatar Crop Overlay
    //  Opens ABOVE the control center (z:11) after the user picks an image
    //  in the wallpaper picker.  Displays the full image inside a Flickable
    //  so the user can drag to pan, with a fixed circular 96×96 "aperture"
    //  that shows exactly what will become the avatar.
    //  "Set as avatar" computes the NorthWest-gravity offsets that reproduce
    //  the visible crop position and passes them to set-user-icon.sh.
    // ═══════════════════════════════════════════════════════════════════════
    Rectangle {
        id: avatarCropOverlay
        anchors.fill: panel
        z: 11
        visible: false
        radius: 20
        color: Qt.rgba(Theme.cOnSecondary.r, Theme.cOnSecondary.g,
                       Theme.cOnSecondary.b, 0.97)
        border.width: 1
        border.color: Qt.rgba(Theme.cOutVar.r, Theme.cOutVar.g,
                              Theme.cOutVar.b, 0.40)
        clip: true

        scale: visible ? 1.0 : 0.94
        transformOrigin: Item.Top
        opacity: visible ? 1.0 : 0.0
        Behavior on scale   { NumberAnimation { duration: 160; easing.type: Easing.OutCubic } }
        Behavior on opacity { NumberAnimation { duration: 140 } }

        // Block all mouse/wheel events from reaching the CC panel behind this overlay.
        MouseArea {
            anchors.fill: parent
            enabled: avatarCropOverlay.visible
            acceptedButtons: Qt.AllButtons
            onWheel: function(e) { e.accepted = true }
        }

        // ── Internal state ──────────────────────────────────────────────
        property string _srcPath: ""   // absolute path of source image
        property real   _imgNatW: 1    // natural (original) image dimensions
        property real   _imgNatH: 1
        // Scale factor applied by -resize 96x96^ (covers 96 px on shorter axis)
        // We mirror this in QML: the Flickable content is rendered at _scaledW × _scaledH
        // so that one display pixel = one ImageMagick pixel after the resize step.
        // The aperture is always 96×96 display px, matching the output size exactly.
        readonly property int   _aperture: 240          // display size of circular viewport
        readonly property real  _scaleFactor: {
            // Same maths as IM -resize 96x96^ : scale so the smaller dimension = 96
            // but we render bigger for a comfortable preview, so we use _aperture instead.
            if (_imgNatW <= 0 || _imgNatH <= 0) return 1
            return _aperture / Math.min(_imgNatW, _imgNatH)
        }
        readonly property real  _scaledW: _imgNatW * _scaleFactor
        readonly property real  _scaledH: _imgNatH * _scaleFactor

        // ── API ─────────────────────────────────────────────────────────
        function openWith(path) {
            _srcPath = path
            visible  = true
            // Reset pan to centre (mirrors IM -gravity center -extent 96x96)
            Qt.callLater(function() {
                // Centre the flickable so the middle of the image is inside
                // the aperture at startup — matches the old "centre crop" default.
                const maxX = Math.max(0, _scaledW - _aperture)
                const maxY = Math.max(0, _scaledH - _aperture)
                cropFlick.contentX = maxX / 2
                cropFlick.contentY = maxY / 2
            })
        }
        function _close() { visible = false; _srcPath = "" }

        // ── Probe image dimensions when src changes ─────────────────────
        // We use a hidden Image to read naturalWidth/naturalHeight.
        Image {
            id: _dimProbe
            source: avatarCropOverlay._srcPath
                ? ("file://" + avatarCropOverlay._srcPath)
                : ""
            visible: false
            fillMode: Image.Pad
            asynchronous: true
            cache: false
            onStatusChanged: {
                if (status === Image.Ready) {
                    avatarCropOverlay._imgNatW = sourceSize.width  || 1
                    avatarCropOverlay._imgNatH = sourceSize.height || 1
                }
            }
        }

        // ── Layout ──────────────────────────────────────────────────────
        ColumnLayout {
            anchors { fill: parent; margins: 16 }
            spacing: 12

            // ── Header ─────────────────────────────────────────────────
            RowLayout {
                Layout.fillWidth: true; spacing: 8
                Text {
                    text: "Crop Avatar"
                    color: Theme.cPrimary
                    font.family: Config.labelFont
                    font.pixelSize: 16; font.weight: Font.Bold
                }
                Item { Layout.fillWidth: true }
                // Close / cancel
                Rectangle {
                    width: 28; height: 28; radius: 14
                    color: _cropCloseHov.containsMouse
                        ? Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.15)
                        : Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.07)
                    Text {
                        anchors.centerIn: parent; text: "󰅙"
                        font.family: Config.fontFamily; font.pixelSize: 15
                        color: Theme.cPrimary
                    }
                    MouseArea {
                        id: _cropCloseHov; anchors.fill: parent; hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: avatarCropOverlay._close()
                    }
                    Behavior on color { ColorAnimation { duration: 120 } }
                }
            }

            // Hint
            Text {
                Layout.fillWidth: true
                text: "Drag the image to frame your avatar. The circle shows what will be saved."
                color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.55)
                font.family: Config.labelFont; font.pixelSize: 11
                wrapMode: Text.Wrap
            }

            // Separator
            Rectangle {
                Layout.fillWidth: true; height: 1
                color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g,
                               Theme.cPrimary.b, 0.18)
            }

            // ── Crop viewport — centred ─────────────────────────────────
            Item {
                Layout.fillWidth: true
                Layout.fillHeight: true

                // Flickable sits behind the aperture mask
                Flickable {
                    id: cropFlick
                    anchors.centerIn: parent
                    // Viewport is exactly aperture × aperture; clip hides what's outside
                    width:  avatarCropOverlay._aperture
                    height: avatarCropOverlay._aperture
                    clip: true

                    contentWidth:  avatarCropOverlay._scaledW
                    contentHeight: avatarCropOverlay._scaledH

                    // Clamp panning so the aperture never shows outside the image
                    boundsBehavior: Flickable.StopAtBounds
                    flickDeceleration: 3000

                    // The full image scaled to _scaledW × _scaledH
                    Image {
                        id: _cropImg
                        width:  avatarCropOverlay._scaledW
                        height: avatarCropOverlay._scaledH
                        source: avatarCropOverlay._srcPath
                            ? ("file://" + avatarCropOverlay._srcPath)
                            : ""
                        fillMode: Image.Stretch   // already sized explicitly
                        smooth: true; mipmap: true; asynchronous: true; cache: false
                    }
                }

                // ── Circular aperture mask (drawn over the Flickable) ───
                // Outer dim — darkens everything outside the circle
                Canvas {
                    id: _apertureCanvas
                    anchors.centerIn: parent
                    width:  avatarCropOverlay._aperture + 4   // tiny bleed for antialiasing
                    height: avatarCropOverlay._aperture + 4
                    // Redraws whenever theme changes
                    property color dimColor: Qt.rgba(0, 0, 0, 0.52)
                    onPaint: {
                        const ctx = getContext("2d")
                        const cx  = width  / 2
                        const cy  = height / 2
                        const r   = avatarCropOverlay._aperture / 2
                        ctx.clearRect(0, 0, width, height)
                        // Fill everything
                        ctx.fillStyle = Qt.rgba(0, 0, 0, 0.52)
                        ctx.fillRect(0, 0, width, height)
                        // Cut out the circle (destination-out)
                        ctx.globalCompositeOperation = "destination-out"
                        ctx.beginPath()
                        ctx.arc(cx, cy, r, 0, Math.PI * 2)
                        ctx.fill()
                        ctx.globalCompositeOperation = "source-over"
                    }
                    onDimColorChanged: requestPaint()
                }

                // Circle border ring drawn on top
                Rectangle {
                    anchors.centerIn: parent
                    width:  avatarCropOverlay._aperture
                    height: avatarCropOverlay._aperture
                    radius: avatarCropOverlay._aperture / 2
                    color: "transparent"
                    border.width: 2
                    border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g,
                                         Theme.cPrimary.b, 0.75)
                }

                // Crosshair centre guides (subtle)
                Rectangle {
                    anchors.centerIn: parent
                    width: avatarCropOverlay._aperture; height: 1
                    color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g,
                                   Theme.cPrimary.b, 0.15)
                }
                Rectangle {
                    anchors.centerIn: parent
                    width: 1; height: avatarCropOverlay._aperture
                    color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g,
                                   Theme.cPrimary.b, 0.15)
                }
            }

            // ── Confirm button ──────────────────────────────────────────
            RowLayout {
                Layout.fillWidth: true; spacing: 10
                Item { Layout.fillWidth: true }
                // Reset to centre button (secondary action)
                Rectangle {
                    height: 36
                    implicitWidth: _resetLbl.implicitWidth + 22; radius: 10
                    color: _resetHov.containsMouse
                        ? Qt.rgba(Theme.cInversePrimary.r, Theme.cInversePrimary.g,
                                  Theme.cInversePrimary.b, 0.38)
                        : Qt.rgba(Theme.cInversePrimary.r, Theme.cInversePrimary.g,
                                  Theme.cInversePrimary.b, 0.16)
                    border.width: 1
                    border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g,
                                          Theme.cPrimary.b, 0.28)
                    Behavior on color { ColorAnimation { duration: 120 } }
                    Text {
                        id: _resetLbl; anchors.centerIn: parent
                        text: "󰒔  Reset"; color: Theme.cPrimary
                        font.family: Config.labelFont; font.pixelSize: 12
                    }
                    MouseArea {
                        id: _resetHov; anchors.fill: parent; hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: {
                            const maxX = Math.max(0, avatarCropOverlay._scaledW - avatarCropOverlay._aperture)
                            const maxY = Math.max(0, avatarCropOverlay._scaledH - avatarCropOverlay._aperture)
                            cropFlick.contentX = maxX / 2
                            cropFlick.contentY = maxY / 2
                        }
                    }
                }
                // Primary confirm button
                Rectangle {
                    height: 36
                    implicitWidth: _setLbl.implicitWidth + 28; radius: 10
                    color: _setHov.containsMouse
                        ? Qt.rgba(Theme.cInversePrimary.r, Theme.cInversePrimary.g,
                                  Theme.cInversePrimary.b, 0.82)
                        : Qt.rgba(Theme.cInversePrimary.r, Theme.cInversePrimary.g,
                                  Theme.cInversePrimary.b, 0.55)
                    border.width: 1
                    border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g,
                                          Theme.cPrimary.b, 0.55)
                    Behavior on color { ColorAnimation { duration: 120 } }
                    Text {
                        id: _setLbl; anchors.centerIn: parent
                        text: "󰀄  Set as avatar"; color: Theme.cPrimary
                        font.family: Config.labelFont; font.pixelSize: 13
                        font.weight: Font.Medium
                    }
                    MouseArea {
                        id: _setHov; anchors.fill: parent; hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: {
                            // Compute NorthWest pixel offsets in the IM-resized image.
                            // cropFlick.contentX/Y are display pixels in our _scaledW×_scaledH
                            // coordinate space.  Divide by _scaleFactor to get the pixel
                            // position in the IM-resized 96×96^ image (same scale IM uses),
                            // then multiply back to the native IM output coordinate.
                            // IM -resize 96x96^ produces an image where min(w,h)=96;
                            // our _scaleFactor = _aperture / min(natW, natH) with _aperture=240.
                            // So the IM scale is 96 / min(natW, natH) = _scaleFactor * (96/_aperture).
                            const imScale = 96.0 / Math.min(
                                avatarCropOverlay._imgNatW,
                                avatarCropOverlay._imgNatH)
                            // Convert display-pixel pan → IM-output-pixel offset
                            const xOff = Math.round(cropFlick.contentX / avatarCropOverlay._scaleFactor * imScale)
                            const yOff = Math.round(cropFlick.contentY / avatarCropOverlay._scaleFactor * imScale)
                            _wpAsIcon.command = [
                                scriptDir + "/set-user-icon.sh",
                                avatarCropOverlay._srcPath,
                                xOff.toString(),
                                yOff.toString()
                            ]
                            _wpAsIcon.running = true
                            avatarCropOverlay._close()
                        }
                    }
                }
                Item { Layout.fillWidth: true }
            }
        }

        // Keyboard dismiss
        FocusScope {
            visible: avatarCropOverlay.visible
            Keys.onEscapePressed: avatarCropOverlay._close()
        }
    }

    // ═══════════════════════════════════════════════════════════════════════
    //  Processes
    // ═══════════════════════════════════════════════════════════════════════
    Process {
        id: userNameProc
        command: ["bash", "-c", "id -un"]
        running: true
        stdout: SplitParser {
            splitMarker: "\n"
            onRead: function(l) { if (l.trim()) userNameText.text = l.trim() }
        }
    }

    Process {
        id: userIconPicker
        command: ["bash", "-c",
            "mkdir -p \"$HOME/.config/hyprcandy\" && " +
            "f=$(zenity --file-selection --file-filter='Images | *.png *.jpg *.jpeg *.webp' 2>/dev/null) && " +
            "[ -n \"$f\" ] && " +
            "magick \"$f\" -resize 96x96^ -gravity center -extent 96x96 " +
            "  \\( +clone -alpha extract -fill black -colorize 100 " +
            "     -fill white -draw 'circle 48,48 48,0' \\) " +
            "  -alpha off -compose CopyOpacity -composite -strip " +
            "  \"$HOME/.config/hyprcandy/user-icon.png\""]
        running: false
        onExited: {
            userImg.source = ""
            userImg.source = "file://" + Quickshell.env("HOME") + "/.config/hyprcandy/user-icon.png?" + Date.now()
        }
    }

    Process {
        id: _wpApply
        running: false
    }

    Process {
        id: _wpAsIcon
        running: false
        onExited: {
            // Refresh CC user icon display
            userImg.source = ""
            userImg.source = "file://" + Quickshell.env("HOME") + "/.config/hyprcandy/user-icon.png?" + Date.now()
        }
    }

    // ═══════════════════════════════════════════════════════════════════════
    //  Reusable components
    // ═══════════════════════════════════════════════════════════════════════

    // ── Scrollable pane — invisible scrollbar ────────────────────────────
    component CCScrollPane: Flickable {
        // scrollable=false turns this into a plain clipped container (no drag,
        // no scrollbar, no bottom scroll-buffer) for tabs whose content already
        // fits the pane — keeps the shared edge-to-edge padding without scrolling.
        property bool scrollable: true
        Layout.fillWidth: true
        Layout.fillHeight: true
        contentWidth: width
        contentHeight: _scrollContent.implicitHeight + (scrollable ? 20 : 0)
        interactive: scrollable
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        // Invisible scrollbar so it doesn't block slider values
        ScrollBar.vertical: ScrollBar {
            policy: scrollable ? ScrollBar.AsNeeded : ScrollBar.AlwaysOff
            contentItem: Rectangle {
                implicitWidth: 0
                color: "transparent"
            }
            background: Rectangle { color: "transparent" }
        }
        default property alias scrollContent: _scrollContent.data
        ColumnLayout {
            id: _scrollContent
            // Fill the (already card-inset) viewport edge-to-edge; the tab's own
            // Layout.margins supply the breathing room, so no extra asymmetric
            // inset here (the old left:4 / width-10 / top:10 caused uneven edges).
            width: parent.width
            anchors { left: parent.left; top: parent.top }
            spacing: 0
        }
    }

    // ── Section heading ──────────────────────────────────────────────────
    // ── Fastfetch-style info row (icon + label + value) ───────────────────
    // ── Bento-style stat card with optional progress bar ───────────────────
    component SysStatCard: Rectangle {
        id: _card
        property string glyph: ""
        property string title: ""
        property string value: ""
        property real   progress: -1   // -1 = no bar shown

        Layout.fillWidth: true
        Layout.preferredHeight: 78
        radius: 14
        color: Qt.rgba(Theme.cOnSecondary.r, Theme.cOnSecondary.g, Theme.cOnSecondary.b, 0.65)
        border.width: 1
        border.color: Qt.rgba(Theme.cOutVar.r, Theme.cOutVar.g, Theme.cOutVar.b, 0.35)

        ColumnLayout {
            anchors.fill: parent
            anchors.margins: 12
            spacing: 4

            RowLayout {
                Layout.fillWidth: true
                spacing: 8
                Text {
                    text: _card.glyph
                    font.family: Config.fontFamily
                    font.pixelSize: 16
                    color: Theme.cWc4
                }
                Text {
                    text: _card.title
                    font.family: Config.labelFont
                    font.pixelSize: 11
                    font.weight: Font.DemiBold
                    color: Qt.rgba(Theme.cOnSurf.r, Theme.cOnSurf.g, Theme.cOnSurf.b, 0.55)
                    Layout.fillWidth: true
                }
            }

            Text {
                text: _card.value
                font.family: Config.labelFont
                font.pixelSize: 12
                font.weight: Font.Medium
                color: Theme.cOnSurf
                elide: Text.ElideRight
                Layout.fillWidth: true
                Layout.topMargin: 2
            }

            Item { Layout.fillHeight: true }

            // Progress bar — only rendered when progress >= 0
            Rectangle {
                visible: _card.progress >= 0
                Layout.fillWidth: true
                Layout.preferredHeight: 4
                radius: 2
                color: Qt.rgba(Theme.cOnSurf.r, Theme.cOnSurf.g, Theme.cOnSurf.b, 0.10)
                Rectangle {
                    anchors { left: parent.left; top: parent.top; bottom: parent.bottom }
                    width: parent.width * Math.max(0, Math.min(1, _card.progress))
                    radius: 2
                    color: _card.progress > 0.85 ? Theme.cTertiary : Theme.cPrimary
                    Behavior on width { NumberAnimation { duration: 400; easing.type: Easing.OutCubic } }
                }
            }
        }
    }

    // ── Small chip — glyph + label + value, used for secondary facts ───────
    component SysChip: Rectangle {
        id: _chip
        property string glyph: ""
        property string label: ""
        property string value: ""
        // Chips are passive facts — no whole-chip hover/click. The only
        // interactive affordance is the optional inline "change" toggle
        // (currently just the Shell chip), which emits changeRequested().
        property bool showChange: false
        signal changeRequested()

        implicitWidth: _chipRow.implicitWidth + 24
        implicitHeight: 34
        radius: 99
        color: Qt.rgba(Theme.cOnSecondary.r, Theme.cOnSecondary.g, Theme.cOnSecondary.b, 0.35)
        border.width: 1
        border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.12)

        RowLayout {
            id: _chipRow
            anchors.centerIn: parent
            spacing: 7
            Text {
                text: _chip.glyph
                font.family: Config.fontFamily
                font.pixelSize: 13
                color: Theme.cWc5
            }
            Text {
                text: _chip.label + ":"
                font.family: Config.labelFont
                font.pixelSize: 11
                font.weight: Font.DemiBold
                color: Qt.rgba(Theme.cOnSurf.r, Theme.cOnSurf.g, Theme.cOnSurf.b, 0.55)
            }
            Text {
                text: _chip.value
                font.family: Config.labelFont
                font.pixelSize: 11
                color: Theme.cOnSurf
            }
            // Inline "change" toggle — sits right after the value. cSurfaceTint
            // bg / cOnSecondary text at rest, swapping to cOnSecondary bg /
            // cSurfaceTint text on hover. Clicking runs the shell-switch script.
            Rectangle {
                visible: _chip.showChange
                Layout.preferredWidth: _changeLbl.implicitWidth + 18
                Layout.preferredHeight: 22
                radius: 99
                color: _changeMa.containsMouse ? Theme.cOnSecondary : Theme.cSurfaceTint
                Behavior on color { ColorAnimation { duration: 120 } }
                Text {
                    id: _changeLbl
                    anchors.centerIn: parent
                    text: "change"
                    font.family: Config.labelFont
                    font.pixelSize: 11
                    font.weight: Font.DemiBold
                    color: _changeMa.containsMouse ? Theme.cSurfaceTint : Theme.cOnSecondary
                    Behavior on color { ColorAnimation { duration: 120 } }
                }
                MouseArea {
                    id: _changeMa
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: _chip.changeRequested()
                }
            }
        }
    }

    component CCSection: RowLayout {
        id: _ccsec
        property alias text: _sh.text
        // Optional trailing action pill (e.g. "Apply"). Empty -> hidden, so
        // every existing CCSection call site is unaffected.
        property string actionText: ""
        signal actionClicked()
        Layout.fillWidth: true
        Layout.topMargin: 12
        Layout.bottomMargin: 4
        Text {
            id: _sh
            color: Theme.cOnSurf
            opacity: 0.85
            font.family: Config.labelFont
            font.pixelSize: 15
            font.weight: Font.Bold
            font.letterSpacing: 0.5
        }
        Rectangle {
            Layout.fillWidth: true; height: 2
            color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.16)
        }
        CCPillBtn {
            visible: _ccsec.actionText !== ""
            text: _ccsec.actionText
            onClicked: _ccsec.actionClicked()
        }
    }

    // ── Slider — exact match to startmenu SliderBg ───────────────────────
    //   Trough: 14px tall, innerH=8px, rounded border outline
    //   Fill:   inversePrimary→onPrimary gradient (horizontal)
    //   Thumb:  󰟃 dot-circle glyph
    component CCSlider: RowLayout {
        id: _ccsl
        property alias label: _lbl.text
        property int   labelWidth: 100   // caption column; 100 keeps call sites unchanged
        property real  from:      0
        property real  to:        1
        property real  stepSize:  1
        property real  value:     0
        property int   decimals:  0
        signal moved(real v)

        Layout.fillWidth: true
        spacing: 8

        Text {
            id: _lbl
            Layout.preferredWidth: _ccsl.labelWidth
            color: Theme.cOnSurf
            font.family: Config.labelFont; font.pixelSize: 13
            elide: Text.ElideRight
        }

        // Trough item — matches startmenu SliderBg exactly
        Item {
            id: _trough
            Layout.fillWidth: true
            height: 22

            readonly property int tH: 14
            readonly property int pad: 3
            readonly property int iH: tH - pad * 2
            readonly property real norm: _ccsl.to > _ccsl.from
                ? Math.max(0, Math.min(1, (_ccsl.value - _ccsl.from) / (_ccsl.to - _ccsl.from)))
                : 0

            Item {
                y: (_trough.height - _trough.tH) / 2
                width: parent.width; height: _trough.tH

                // Trough background
                Rectangle {
                    anchors.fill: parent; radius: _trough.tH / 2
                    color: Qt.rgba(Theme.cScrim.r, Theme.cScrim.g, Theme.cScrim.b, 0.3)
                    border.width: 1
                    border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.55)
                }

                // Gradient fill — clip to filled portion
                Item {
                    x: _trough.pad; y: _trough.pad
                    width:  Math.max(0, (parent.width - _trough.pad * 2) * _trough.norm)
                    height: _trough.iH
                    clip: true
                    Rectangle {
                        width:  parent.parent.width - _trough.pad * 2
                        height: _trough.iH
                        radius: _trough.iH / 2
                        gradient: Gradient {
                            orientation: Gradient.Horizontal
                            GradientStop { position: 0.0; color: Theme.cInversePrimary }
                            GradientStop { position: 1.0; color: Theme.cOnSecondary }
                        }
                    }
                }

                // Dot-glyph thumb (󰟃) — matches startmenu
                Text {
                    text: "󰟃"
                    font.family: "Symbols Nerd Font Mono"
                    font.pixelSize: _trough.iH + 5
                    color: Theme.cPrimary
                    style: Text.Outline; styleColor: Qt.rgba(0,0,0,0.25)
                    x: {
                        const tw = parent.width - _trough.pad * 2
                        const cx = _trough.pad + tw * _trough.norm - implicitWidth / 2
                        return Math.max(_trough.pad - implicitWidth/2 + 1,
                               Math.min(parent.width - _trough.pad - implicitWidth/2 - 1, cx))
                    }
                    y: (_trough.tH - implicitHeight) / 2
                }
            }

            MouseArea {
                anchors.fill: parent
                hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                preventStealing: true
                function _calc(mx) {
                    const n = Math.max(0, Math.min(1, mx / width))
                    const raw = _ccsl.from + n * (_ccsl.to - _ccsl.from)
                    const stepped = _ccsl.stepSize > 0
                        ? Math.round(raw / _ccsl.stepSize) * _ccsl.stepSize : raw
                    return Math.max(_ccsl.from, Math.min(_ccsl.to, stepped))
                }
                onPressed:         function(m) { const v=_calc(m.x); _ccsl.value=v; _ccsl.moved(v) }
                onPositionChanged: function(m) { if(pressed){const v=_calc(m.x); _ccsl.value=v; _ccsl.moved(v)} }
                onWheel:           function(e) {
                    const dir = e.angleDelta.y > 0 ? 1 : -1
                    const step = _ccsl.stepSize > 0 ? _ccsl.stepSize : (_ccsl.to - _ccsl.from) * 0.02
                    const v = Math.max(_ccsl.from, Math.min(_ccsl.to, _ccsl.value + step * dir))
                    _ccsl.value = v; _ccsl.moved(v)
                }
            }
        }

        // Value readout — fixed width so slider doesn't jump
        Text {
            Layout.preferredWidth: 40
            text: _ccsl.decimals > 0
                ? _ccsl.value.toFixed(_ccsl.decimals)
                : Math.round(_ccsl.value).toString()
            color: Theme.cOnSurf
            font.family: Config.labelFont; font.pixelSize: 12
            horizontalAlignment: Text.AlignRight
        }
    }

    // ── Toggle ───────────────────────────────────────────────────────────
    component CCToggle: RowLayout {
        id: _tog
        property alias label: _tl.text
        property int   labelWidth: 130   // caption column; already the historic width
        property bool  value: false
        property bool  _animate: false   // only slide/fade on user click, not async preload
        signal toggled(bool v)

        Layout.fillWidth: true; spacing: 8

        Text {
            id: _tl
            Layout.preferredWidth: _tog.labelWidth
            color: Theme.cOnSurf
            font.family: Config.labelFont; font.pixelSize: 13
            elide: Text.ElideRight
        }

        Item { Layout.fillWidth: true }

        // iOS-style pill toggle
        Rectangle {
            id: _pill
            width: 46; height: 26; radius: 13
            color: value
                ? Qt.rgba(Theme.cInversePrimary.r, Theme.cInversePrimary.g,
                      Theme.cInversePrimary.b, 0.82)
                : Qt.rgba(Theme.cScrim.r, Theme.cScrim.g, Theme.cScrim.b, 0.3)
            border.width: 1
            border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g,
                                  Theme.cPrimary.b, value ? 0.6 : 0.6)

            Rectangle {
                width: 20; height: 20; radius: 10
                color: value ? Theme.cPrimary : Theme.cPrimary
                anchors.verticalCenter: parent.verticalCenter
                x: value ? parent.width - width - 3 : 3
                Behavior on x { enabled: _tog._animate; NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }
                Behavior on color { enabled: _tog._animate; ColorAnimation { duration: 150 } }
            }

            MouseArea {
                anchors.fill: parent; cursorShape: Qt.PointingHandCursor
                onClicked: { _tog._animate = true; value = !value; toggled(value) }
            }
            Behavior on color { enabled: _tog._animate; ColorAnimation { duration: 150 } }
        }
    }

    // ── Segmented control ────────────────────────────────────────────────
    component CCSegmented: RowLayout {
        id: _sgRoot
        property alias label: _sgl.text
        property var   options: []
        property string current: ""
        // Caption column width — 100 by default so existing call sites are
        // unchanged; the Input tab widens it to line up with its other rows.
        property int   labelWidth: 100
        // Option-caption font size. Dense pickers (Input tab) drop it a point so
        // long captions still fit inside the cells they are actually given.
        property int   cellFontSize: 12
        // Fixed-width settings rows (Input tab) set this: the strip then takes
        // exactly the room the row has left, capped at the measured need. A plain
        // preferred width would keep the ideal size and spill past the card —
        // RowLayout never shrinks an item below its preferred width.
        property bool  fillField: false
        signal picked(string v)

        // Accept plain strings or {key,label} records: key is the emitted/compared
        // value, label is display-only (defaults to key). Keeps every existing
        // string-array call site working while allowing frontend relabeling.
        function _keyOf(o) { return (o && typeof o === "object") ? String(o.key ?? o.label ?? "") : String(o) }
        function _labelOf(o) { return (o && typeof o === "object") ? String(o.label ?? o.key ?? "") : String(o) }

        // Uniform cell width: the widest caption in this control wins, with a
        // floor at the historic 88px budget, so short one-word options look
        // exactly as before while long ones ("Out-of-bounds", "2 fingers") get
        // wider cells. If the row has less room than the ideal strip, every cell
        // still shares the available width equally — captions never run into a
        // neighbour, they just get the tightest fit the row allows.
        // NB QML's FontMetrics method is advanceWidth(); horizontalAdvance() is
        // the C++ name and throws here, which would leave _cellW at 0 and
        // collapse the whole strip, hence the isFinite guard as well.
        FontMetrics {
            id: _sgfm
            font.family: Config.labelFont
            font.pixelSize: _sgRoot.cellFontSize
        }
        readonly property real _cellW: {
            let w = 0
            for (const o of options) w = Math.max(w, _sgfm.advanceWidth(_sgRoot._labelOf(o)))
            return Math.max(88, (isFinite(w) ? w : 0) + 22)
        }

        Layout.fillWidth: true; spacing: 8

        Text {
            id: _sgl
            // Locked width: without an explicit minimum the layout could shave a
            // short caption below labelWidth and hand the difference to the strip,
            // leaving each row's picker starting at a different x.
            Layout.preferredWidth: _sgRoot.labelWidth
            Layout.minimumWidth: _sgRoot.labelWidth
            color: Theme.cOnSurf
            font.family: Config.labelFont; font.pixelSize: 13
            elide: Text.ElideRight
        }

        Rectangle {
            id: _sgStrip
            readonly property real _need: Math.min(460, options.length * _sgRoot._cellW)
            Layout.preferredWidth: _need
            Layout.fillWidth: _sgRoot.fillField
            Layout.maximumWidth: _sgRoot.fillField ? _need : Number.POSITIVE_INFINITY
            height: 28; radius: 9
            color: Qt.rgba(Theme.cInversePrimary.r, Theme.cInversePrimary.g, Theme.cInversePrimary.b, 0.55)
            border.width: 1
            border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g,
                                  Theme.cPrimary.b, 0.18)

            Row {
                anchors.fill: parent; anchors.margins: 2; spacing: 2
                Repeater {
                    model: options
                    delegate: Rectangle {
                        required property var modelData
                        readonly property string _key: _sgRoot._keyOf(modelData)
                        readonly property string _label: _sgRoot._labelOf(modelData)
                        property bool _isCurrent: _sgRoot.current === _key
                        width: (parent.width - (options.length - 1) * 2) / options.length
                        height: parent.height; radius: 7
                        color: _isCurrent
                            ? Qt.rgba(Theme.cSurfaceTint.r, Theme.cSurfaceTint.g,
                                      Theme.cSurfaceTint.b, 0.8)
                            : "transparent"
                        border.width: _isCurrent ? 1 : 0
                        border.color: Qt.rgba(Theme.cInversePrimary.r, Theme.cInversePrimary.g,
                                              Theme.cInversePrimary.b, 0.45)

                        Text {
                            anchors.centerIn: parent
                            width: parent.width - 4
                            text: _label; color: _isCurrent ? Theme.cOnSecondary : Theme.cPrimary
                            font.family: Config.labelFont; font.pixelSize: _sgRoot.cellFontSize
                            font.weight: _isCurrent === true ? 600 : 400
                            horizontalAlignment: Text.AlignHCenter
                            elide: Text.ElideRight
                        }
                        MouseArea {
                            anchors.fill: parent; cursorShape: Qt.PointingHandCursor
                            onClicked: _sgRoot.picked(_key)
                        }
                        Behavior on color { ColorAnimation { duration: 120 } }
                    }
                }
            }
        }
    }

    // ── Pill button ──────────────────────────────────────────────────────
    component CCPillBtn: Rectangle {
        id: _pb
        property alias text: _pbt.text
        property bool  active: false
        signal clicked()

        implicitWidth: _pbt.implicitWidth + 22
        implicitHeight: 30; radius: 99
        color: active
            ? (pbma.containsMouse
            	? Qt.rgba(Theme.cOnSecondary.r, Theme.cOnSecondary.g,
                          Theme.cOnSecondary.b, 0.85)
                : Qt.rgba(Theme.cSurfaceTint.r, Theme.cSurfaceTint.g,
                          Theme.cSurfaceTint.b, 0.8))
            : (pbma.containsMouse
                ? Qt.rgba(Theme.cSurfaceTint.r, Theme.cSurfaceTint.g,
                          Theme.cSurfaceTint.b, 0.55)
                : Qt.rgba(Theme.cInversePrimary.r, Theme.cInversePrimary.g,
                          Theme.cInversePrimary.b, 0.65))
        border.width: 1
	border.color: active 
	    ? Qt.rgba(Theme.cInversePrimary.r, Theme.cInversePrimary.g, Theme.cInversePrimary.b, pbma.containsMouse ? 0.55 : 0.2) 
	    : Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, pbma.containsMouse ? 0.55 : 0.2)
	Behavior on color     { ColorAnimation { duration: 120 } }
	Behavior on border.color { ColorAnimation { duration: 120 } }

        Text {
            id: _pbt; anchors.centerIn: parent
            color: active 
                ? (pbma.containsMouse ? Theme.cPrimary : Theme.cOnSecondary)
                : (pbma.containsMouse ? Theme.cOnSecondary : Theme.cPrimary)
            font.family: Config.labelFont; font.pixelSize: 12
        }
        MouseArea {
            id: pbma; anchors.fill: parent
            hoverEnabled: true; cursorShape: Qt.PointingHandCursor
            onClicked: _pb.clicked()
        }
    }

    // ── Icon / glyph text entry ──────────────────────────────────────────
    component CCIconEntry: RowLayout {
        property alias label: _iel.text
        property string value: ""
        signal applied(string v)

        Layout.fillWidth: true; spacing: 8

        Text {
            id: _iel
            Layout.preferredWidth: 100
            color: Theme.cOnSurf
            font.family: Config.labelFont; font.pixelSize: 13
            elide: Text.ElideRight
        }
        Text {
            text: value !== "" ? value : "—"
            font.family: Config.fontFamily; font.pixelSize: 18
            color: Theme.cPrimary; Layout.preferredWidth: 24
            horizontalAlignment: Text.AlignHCenter
        }
        Rectangle {
            Layout.preferredWidth: 40; height: 28; radius: 7
            color: Qt.rgba(Theme.cOnSecondary.r, Theme.cOnSecondary.g, Theme.cOnSecondary.b, 0.85)
            border.width: 1
            border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.2)
            TextInput {
                selectionColor: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.10)
                anchors { fill: parent; margins: 6 }
                text: value; color: Theme.cPrimary
                font.family: Config.labelFont; font.pixelSize: 12
                verticalAlignment: TextInput.AlignVCenter; clip: true
                onAccepted: applied(text)
                onEditingFinished: applied(text)
            }
        }
    }

    // ── Text entry row ───────────────────────────────────────────────────
    component CCEntryRow: RowLayout {
        id: _cerRoot
        property alias label: _erl.text
        property string value: ""
        // Field width — defaults to 100 so every existing call site is unchanged.
        property int fieldWidth: 100
        // Caption column width — 100 by default, widened by the Input tab.
        property int labelWidth: 100
        signal applied(string val)
        // Re-sync the TextInput whenever the backing property is updated
        // by an async process reader (QML breaks text: binding on user interaction)
        onValueChanged: _cerInput.text = value

        Layout.fillWidth: true; spacing: 8

        Text {
            id: _erl
            Layout.preferredWidth: _cerRoot.labelWidth
            color: Theme.cOnSurf
            font.family: Config.labelFont; font.pixelSize: 13
            elide: Text.ElideRight
        }
        Rectangle {
            Layout.preferredWidth: _cerRoot.fieldWidth; height: 28; radius: 7
            color: Qt.rgba(Theme.cOnSecondary.r, Theme.cOnSecondary.g, Theme.cOnSecondary.b, 0.85)
            border.width: 1
            border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.2)
            TextInput {
                id: _cerInput
                anchors { fill: parent; margins: 6 }
                text: value
                color: Theme.cPrimary
                font.family: Config.labelFont; font.pixelSize: 12
                verticalAlignment: TextInput.AlignVCenter; clip: true
                // Text-selection highlight (ctrl+A / drag) — cPrimary @ 0.15.
                selectionColor: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.10)
                selectedTextColor: Theme.cPrimary
                onAccepted: applied(text)
            }
        }
    }

    // ── Color picker (matugen palette swatches) ──────────────────────────
    component CCColorPicker: ColumnLayout {
        id: _cpRoot
        property alias label:        _cpl.text
        property color currentColor: Theme.cPrimary
        property bool  pickerEnabled: true
        signal colorPicked(color picked)

        Layout.fillWidth: true; spacing: 4
        opacity: pickerEnabled ? 1.0 : 0.4

        RowLayout {
            Layout.fillWidth: true
            Text {
                id: _cpl; Layout.preferredWidth: 100
                color: Theme.cPrimary
                font.family: Config.labelFont; font.pixelSize: 13
            }
            Rectangle {
                width: 24; height: 16; radius: 5
                color: _cpRoot.currentColor
                border.width: 1
                border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g,
                                      Theme.cPrimary.b, 0.4)
            }
            Text {
                text: _cpRoot.currentColor.toString().toUpperCase()
                color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g,
                               Theme.cPrimary.b, 0.55)
                font.family: Config.labelFont; font.pixelSize: 10
            }
        }

        Flow {
            Layout.fillWidth: true; spacing: 5
            Repeater {
                model: [
                    Theme.cPrimary, Theme.cInversePrimary, Theme.cPrimaryContainer,
                    Theme.cSecondary, Theme.cTertiary, Theme.cTertiaryContainer,
                    Theme.cOnPrimary, Theme.cOnSecondary, Theme.cOnSurf,
                    Theme.cSurfLow, Theme.cSurfMid, Theme.cSurfHi,
                    Theme.cErr, Theme.cOutVar, Theme.cScrim
                ]
                delegate: Rectangle {
                    required property color modelData
                    width: 22; height: 22; radius: 5
                    color: modelData
                    border.width: _cpRoot.currentColor.toString() === modelData.toString() ? 2 : 0
                    border.color: Theme.cPrimary
                    MouseArea {
                        anchors.fill: parent; cursorShape: Qt.PointingHandCursor
                        onClicked: {
                            if (_cpRoot.pickerEnabled) {
                                _cpRoot.currentColor = modelData
                                _cpRoot.colorPicked(modelData)
                            }
                        }
                    }
                }
            }
        }
    }

    // Input option row — renders one Hyprland input option with the control that
    // suits its kind (text entry, toggle, slider or segmented picker). Labels and
    // bounds come from the Input tab's row model; the helper script clamps again
    // on write, so a control here cannot produce a value Hyprland rejects.
    component InputRow: RowLayout {
        id: _ir
        property string optKey: ""
        property string title: ""
        property string kind: "entry"     // entry | toggle | slider | seg
        property real   from: 0
        property real   to: 1
        property real   step: 1
        property int    decimals: 0
        property var    options: []
        // Shared caption column for every control kind in this row, so toggles,
        // sliders, pickers and entries all line up down the Input tab.
        property int    labelW: 132
        property string text: ""
        property bool   flag: false
        property real   number: 0
        property string choice: ""
        signal committed(string key, string value)

        Layout.fillWidth: true
        spacing: 0

        // CCToggle and CCSlider write their own value on interaction, which drops
        // the binding to the page model — push the model back on every change.
        onFlagChanged: _irToggle.value = flag
        onNumberChanged: _irSlider.value = number

        CCEntryRow {
            visible: _ir.kind === "entry"
            label: _ir.title
            value: _ir.text
            labelWidth: _ir.labelW
            fieldWidth: 150        // keymap strings (kb_options, scroll_points) run long
            onApplied: function (v) { _ir.committed(_ir.optKey, v.trim()) }
        }
        CCToggle {
            id: _irToggle
            visible: _ir.kind === "toggle"
            label: _ir.title
            labelWidth: _ir.labelW
            value: _ir.flag
            onToggled: function (v) { _ir.committed(_ir.optKey, v ? "true" : "false") }
        }
        CCSlider {
            id: _irSlider
            visible: _ir.kind === "slider"
            label: _ir.title
            labelWidth: _ir.labelW
            from: _ir.from; to: _ir.to; stepSize: _ir.step; decimals: _ir.decimals
            value: _ir.number
            onMoved: function (v) {
                _ir.committed(_ir.optKey,
                    _ir.decimals > 0 ? v.toFixed(_ir.decimals) : Math.round(v).toString())
            }
        }
        CCSegmented {
            visible: _ir.kind === "seg"
            label: _ir.title
            labelWidth: _ir.labelW
            cellFontSize: 11
            fillField: true
            options: _ir.options
            current: _ir.choice
            onPicked: function (v) { _ir.committed(_ir.optKey, v) }
        }
    }
}
}
