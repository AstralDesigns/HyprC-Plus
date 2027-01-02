// ═══════════════════════════════════════════════════════════════════════════
//  Config.qml — Single source of truth for all bar behaviour and appearance.
//  Edit here; future control-center UI will write these values at runtime.
//  PERSISTENCE: All values are saved to ~/.config/hyprcandy/qs_bar_config.json
//  and loaded on startup. Fresh installs use defaults below.
// ═══════════════════════════════════════════════════════════════════════════

import QtCore
import QtQuick
import Quickshell.Io
pragma Singleton

QtObject {
    // ═══════════════════════════════════════════════════════════════════════
    //  TAB 1 · General
    // ═══════════════════════════════════════════════════════════════════════
    // "top" | "bottom" | "left" | "right"
    // derived strip
    // px — side margin for the left/right tri islands (split from outerMarginSide)
    // px
    // "glass" | "gradient" — outer bar/tri rect fill
    // px — gap between all top-level items
    // px — gap between modules within a group
    // ═══════════════════════════════════════════════════════════════════════
    //  TAB 2 · Icons
    // ═══════════════════════════════════════════════════════════════════════
    // px - weather bar module icon (was infoGlyphSize+2)
    // px
    // Nerd-font clock icon size in ClockPopup
    // px — between glyph icon and label
    // ═══════════════════════════════════════════════════════════════════════
    //  TAB 3 · Workspaces
    // ═══════════════════════════════════════════════════════════════════════
    // ws 1
    // ws 2
    // ws 3
    // ws 4
    // ws 5
    // ws 6  — empty → inherits wsDotPersistent automatically
    // ws 7
    // ws 8
    // ws 9
    // ws 10
    // px
    // px — bottom inside each ws button
    // ═══════════════════════════════════════════════════════════════════════
    //  TAB 4 · Media
    // ═══════════════════════════════════════════════════════════════════════
    // mediaGlyphSize is defined in Tab 2 Icons
    // px
    // ═══════════════════════════════════════════════════════════════════════
    //  System Tray
    // ═══════════════════════════════════════════════════════════════════════
    // ═══════════════════════════════════════════════════════════════════════
    //  TAB 5 · Cava
    // ═══════════════════════════════════════════════════════════════════════
    //"dots":     "⣀⣄⣤⣦⣶⣷⣿⣿",
    //"bars":     "▁▂▃▄▅▆▇█",
    // symmetric envelope + translucent fill
    // filled silhouette (wave line + fill)
    // vertical bars rising from the floor
    // LED dot-matrix columns
    // smooth curves vs straight segments
    // ── Cava color ───────────────────────────────────────────────────────
    //  Single color: cavaGlyphColor
    //  Gradient (cavaGradientEnabled): cavaGradientStartColor → cavaGradientEndColor
    //  Color mode ("matugen" | "custom") and selected variable name are stored
    //  here in Config so the live Theme bindings are active from bar startup —
    //  not waiting for the CC to open.  The computed color properties below
    //  re-evaluate automatically whenever Theme updates (wallpaper change).
    // ═══════════════════════════════════════════════════════════════════════
    //  Application Launcher (GJS dock app launcher)
    // ═══════════════════════════════════════════════════════════════════════
    //  Values are written to ~/.config/hyprcandy/launcher-config.state
    //  and read by the GJS launcher on startup.
    // ═══════════════════════════════════════════════════════════════════════
    //  TAB 6 · Background
    // ═══════════════════════════════════════════════════════════════════════
    //  Per-type island background color and opacity.
    //  opacity = -1 → fall back to global moduleBgOpacity.
    //  opacity = 0  → fully transparent (glass only in bar mode).
    //  opacity = 1  → full color.
    // ═══════════════════════════════════════════════════════════════════════
    //  Module visibility
    // ═══════════════════════════════════════════════════════════════════════
    // ═══════════════════════════════════════════════════════════════════════
    //  Behaviour / intervals
    // ═══════════════════════════════════════════════════════════════════════
    // Shell module strip auto-hide (separate from the full-bar auto-hide)
    // shellModuleAutoHide / shellModuleAutoHideDelay live above with the shell geometry props
    // show/hide desktop icon layer
    // rounding = 20
    // ═══════════════════════════════════════════════════════════════════════
    //  Runtime paths
    // ═══════════════════════════════════════════════════════════════════════
    // ═══════════════════════════════════════════════════════════════════════
    //  Legacy aliases — keep all existing modules compiling unchanged
    // ═══════════════════════════════════════════════════════════════════════

    id: cfg

    // ── Settings persistence helper ────────────────────────────────────────
    property Settings _settings

    _settings: Settings {
        category: "qs-bar-config-v1"
    }
    // Signature of the last state flushed to disk (see _persistSig).

    property string _lastSig: ""
    // Live signature of all persisted values: QML re-evaluates this binding
    // whenever any dependency (a CC slider/toggle value) changes, giving a
    // save-on-write trigger with NO background polling interval.
    property string _persistSigLive: _persistSig()
    // Save-on-write: each persisted edit (re)starts a short debounce so slider
    // drags coalesce into one flush ~200ms after the last movement; idle
    // sessions never touch the disk. The change guard keeps remote loads and
    // our own flush echoes from writing back. CC edits reach the detached
    // launcher's FileView near-instantly (the old 5s tick averaged ~3s lag).
    property Timer _saveTimer

    _saveTimer: Timer {
        interval: 200
        repeat: false
        onTriggered: {
            var sig = cfg._persistSig();
            if (sig !== cfg._lastSig) {
                cfg._lastSig = sig;
                cfg._saveSettings();
            }
        }
    }
    on_PersistSigLiveChanged: _saveTimer.restart()

    // ── Cross-process live reload ──────────────────────────────────────
    // The launcher runs in its own qs process and instantiates this same
    // singleton; QSettings has no change notification, so watch the backing
    // file and pull external writes (CC sliders in the bar process) into this
    // instance — border width/color and popup backgrounds stay synced live.
    // Self-writes are counted and skipped so our own flush echo never
    // clobbers pending in-memory edits.
    property int _selfWrites: 0
    // Quickshell's Settings.fileName stays undefined (the QSettings path is
    // resolved internally from Qt.application org/name set in onCompleted),
    // so watching fileName left this FileView on an empty path and CC edits
    // made in the bar process never reached the detached launcher. Watch the
    // resolved ini path explicitly instead.
    property string _settingsPath: StandardPaths.writableLocation(StandardPaths.ConfigLocation).toString().replace(/^file:\/\//, "") + "/hyprcandy/hyprcandy-bar.conf"
    property FileView _settingsWatch: FileView {
        path: cfg._settingsPath
        watchChanges: true
        printErrors: false
        onFileChanged: reload()
        onLoaded: {
            if (cfg._selfWrites > 0) { cfg._selfWrites--; return }
            // Pending unsaved local edits win over a remote flush: applying
            // disk now would clobber them (and our own later flush would then
            // propagate the stale values back).
            if (cfg._persistSig() !== cfg._lastSig) return
            cfg._settings.sync()
            cfg._loadSettings()
            // Re-baseline so the applied remote values don't read as local
            // edits (which would block the next remote update and echo a
            // redundant flush back to disk).
            cfg._lastSig = cfg._persistSig()
        }
    }

    // ── Media equalizer (EasyEffects) persistence ────────────────────────
    property var eqGains: [0, 0, 0, 0, 0, 0, 0, 0, 0, 0]
    // 10 band gains, dB
    property string eqPreset: "Flat"
    property bool eqExpanded
    // ── Bar mode & position ──────────────────────────────────────────────
    //  "bar"    — blurBackground fill + border on whole bar; islands are
    //             transparent pill outlines only (no gradient fill).
    //  "island" — no whole-bar fill; islands have gradient fill + border.
    //  "tri"    — three separate bar-background rects (left / center / right),
    //             each styled like "bar" mode but physically split. Internal
    //             module layout is unchanged; edit options are shared with bar mode.
    //  "shell" — 4-sided frame around screen edges, painted by the shellFrame
    //            Canvas inside Bar.qml itself (not a separate window).
    //            Left/right islands float inside the hollow. Center island is
    //            pinned to and protrudes inward from the active arm.
    //  "fixed" — Same 4-sided shell frame, but left/right islands are also
    //            integrated into and protrude from the active shell arm like
    //            the center island (using Shell Pad + Inner Radii only).
    property string barMode
    // "bar" | "island" | "tri" | "shell" | "fixed"
    property string barPosition
    // ── Bar geometry ─────────────────────────────────────────────────────
    //  barPad       = uniform inset on every side of the bar ("bar") and of the
    //                 3 islands ("tri"/"shell"). Replaces the old Bar Height pad
    //                 + the Edge Pad L/R sliders. "island" mode keeps its own
    //                 edge spacing and is driven only by the derived strip.
    //  moduleHeight = visual island/pill height
    //  barHeight    = reserved screen strip (PanelWindow exclusion zone),
    //                 DERIVED = moduleHeight + 2*barPad. All consumers (popups,
    //                 reserved zone, island heights) keep reading barHeight.
    property int barPad
    // px — per-side padding ("Bar Pad" slider)
    property int moduleHeight
    // px — visual island/pill height
    readonly property int barHeight: moduleHeight + 2 * barPad
    //  Outer margins from screen edges:
    // Widget-local — Top/Bottom sliders always match visual edge; values swap on top↔bottom flip.
    property int outerMarginTop
    // px — gap from screen top (when bar at top)
    property int outerMarginBottom
    // px — gap from screen bottom (when bar at bottom)
    property int fixedMarginTop: 0
    // px — gap above fixed bar (when bar at bottom)
    property int fixedMarginBottom: 6
    // px — gap below fixed bar (when bar at top)
    property bool fixedFusedPanels: false
    // fuse compatible popups directly to shell arms & islands in fixed mode
    property int outerMarginSide
    // px — gap from left & right screen edges — used by "bar" & "island" modes
    property int triModuleSideMargin
    //  Resolved side margin for the active bar mode — popups (and the tri/shell
    //  islands themselves) should read this instead of outerMarginSide directly,
    //  so both track whichever mode is active off the SAME module-margin value
    //  (no separate popup-only slider). In shell mode the island content edge is
    //  offset by the frame arm (shellArmThickness) PLUS the module side margin, so
    //  popups add the arm term too, keeping them aligned to the island edge.
    readonly property real popupSideMargin: barMode === "tri" ? triModuleSideMargin : barMode === "shell" ? shellArmThickness + shellModuleSideMargin : barMode === "fixed" ? shellArmThickness : outerMarginSide
    //  Far-edge padding: extra inset from the barBg L/R edges to the first/last
    //  module group. Adds inner breathing room in "bar" mode.
    property int barEdgePaddingLeft
    // px
    property int barEdgePaddingRight
    // ── Radii ────────────────────────────────────────────────────────────
    // Widget-local corners — sliders always match visual TL/TR/BL/BR.
    // On top↔bottom flip, values swap vertically so screen-edge rounding carries over.
    property int barTopLeftRadius
    property int barTopRightRadius
    property int barBottomLeftRadius
    property int barBottomRightRadius
    readonly property int barRadius: barTopLeftRadius
    // tri mode — outer corners share bar TL/BL (left) and TR/BR (right); inner corners independent
    property int triLeftTopRightRadius
    property int triLeftBottomRightRadius
    property int triCenterTopLeftRadius
    property int triCenterTopRightRadius
    property int triCenterBottomLeftRadius
    property int triCenterBottomRightRadius
    property int triRightTopLeftRadius
    property int triRightBottomLeftRadius
    // ── Shell mode properties ─────────────────────────────────────────────
    property int shellArmThickness
    // px — frame arm width on all 4 sides
    property int shellInnerRadius
    // px — inner corner radius (all 4)
    property int shellCenterJunctionRadius
    // px — island junction corner radius
    property int shellModuleSideMargin
    // px — side margin for the module strip in shell mode
    property bool shellModuleAutoHide
    property int shellModuleAutoHideDelay // seconds
    property string _lastBarPosition: ""
    property bool _cornerSwapReady: false
    property int islandRadius // px — island pill corner radius
    // ── Island border ────────────────────────────────────────────────────
    property int islandBorder
    // px — 0 to remove
    property real islandBorderAlpha
    // 0–1
    property string islandBorderVar
    // matugen variable
    property string islandBorderMode
    // "matugen" | "wallust"
    property string islandBorderWallustVar
    // wallust color0–color15
    readonly property color islandBorderColor: islandBorderMode === "wallust" ? _wallustThemeColor(islandBorderWallustVar) : _cavaThemeColor(islandBorderVar)
    // island border gradient: a second colour + angle, rendered by the
    //  GradientBorder Canvas overlay when <prefix>BorderGradient is on.
    property bool islandBorderGradient
    property string islandBorderSecondVar
    property string islandBorderSecondMode
    property string islandBorderSecondWallustVar
    readonly property color islandBorderColor2: islandBorderSecondMode === "wallust" ? _wallustThemeColor(islandBorderSecondWallustVar) : _cavaThemeColor(islandBorderSecondVar)
    property real islandBorderAngle
    // ── Per-island border on/off toggles — each gates whether that
    //  island draws the border; all share the global islandBorder width
    //  (Island B-W) and islandBorderAlpha (Island B-α) above.
    property bool borderWs
    property bool borderClockDate
    property bool borderWeatherBat
    property bool borderLeftGroup
    property bool borderRightGroup
    property bool borderStartMenu
    property bool borderMedia
    property bool borderCava
    property bool borderDistro
    property bool borderStartTrash
    // ── Bar-module hover tooltips — each gates whether that module shows its
    //  hover tooltip (driven by BarTipState). The tooltip text lives in the
    //  module itself; these toggles only turn the popup on/off per module.
    property bool tipPowerProfiles
    property bool tipOverview
    property bool tipWeb
    property bool tipPower
    property bool tipSystemTray
    property bool tipNotifications
    property bool tipMedia
    property bool tipWeather
    property bool tipBattery
    property bool tipClock
    property bool tipDate
    property bool tipWallpaper
    property bool tipUpdates
    property bool tipControlCenter
    property bool tipIdleInhibitor
    // ── Main bar border (bar mode only) ──────────────────────────────────
    property int barBorderWidth
    // px — 0 to hide
    property real barBorderAlpha
    // opacity
    property string barBorderVar
    // matugen variable
    property string barBorderMode
    // "matugen" | "wallust"
    property string barBorderWallustVar
    // wallust color0–color15
    readonly property color barBorderColor: barBorderMode === "wallust" ? _wallustThemeColor(barBorderWallustVar) : _cavaThemeColor(barBorderVar)
    // bar border gradient: a second colour + angle, rendered by the
    //  GradientBorder Canvas overlay when <prefix>BorderGradient is on.
    property bool barBorderGradient
    property string barBorderSecondVar
    property string barBorderSecondMode
    property string barBorderSecondWallustVar
    readonly property color barBorderColor2: barBorderSecondMode === "wallust" ? _wallustThemeColor(barBorderSecondWallustVar) : _cavaThemeColor(barBorderSecondVar)
    property real barBorderAngle
    // ── Island background opacity ─────────────────────────────────────────
    //  moduleBgOpacity  — flat tint alpha in bar mode (also used by islandBgOpacityBar)
    //  islandBgOpacityIsland — gradient alpha in island mode
    property string islandBgStyle
    // "flat" | "gradient" — island pill fill style
    property string barRectBgStyle
    property real moduleBgOpacity // 0.0 transparent → 1.0 opaque
    property real islandBgOpacityIsland
    property real islandBgAlpha: 0.7 // legacy alias
    readonly property real islandBgOpacityBar: moduleBgOpacity
    // ── Island spacing ────────────────────────────────────────────────────
    property int islandSpacing
    // ── Module spacing & padding ─────────────────────────────────────────
    //  THREE-TIER MODEL
    //  islandSpacing  → between top-level groups / standalone islands
    //  groupedSpacing → between modules inside one island
    //  wsSpacing      → between workspace buttons (0 = truly no gap)
    //  modPadH/V      → per-side padding inside each module container
    property int modPadH
    // px — per-side H padding in each module
    property int modPadV
    // px — per-side V padding in each module
    property int groupedSpacing
    // ── Fonts ────────────────────────────────────────────────────────────
    readonly property string fontFamily: "Symbols Nerd Font Mono"
    readonly property string labelFont: "JetBrainsMono Nerd Font"
    readonly property string styleFont: "C059"
    readonly property int fontWeight: Font.Normal
    // ── Glyph / icon sizes ───────────────────────────────────────────────
    //  glyphSize      — generic NF glyphs, cava bars, misc icons
    //  infoGlyphSize  — icon glyph before clock, date, weather text
    //  wsGlyphSize    — workspace button icons (set separately in Tab 3)
    //  mediaGlyphSize — media player toggle button icon (󰝚)
    property int glyphSize
    // px
    property int infoGlyphSize
    // px — clock / date / weather icon
    property int mediaGlyphSize
    // px — media player toggle glyph
    property int weatherIconSize
    //  Text (label) sizes:
    //  infoFontSize  — time, date, weather value, battery %
    //  labelFontSize — active-window title, short labels
    property int infoFontSize
    // px
    property int mediaInfoFontSize
    // px — kept for compat (unused in bar media module)
    property int labelFontSize
    //  Convenience aliases (keep older modules unchanged):
    readonly property int fontSize: glyphSize
    readonly property int mediaFontSize: mediaInfoFontSize
    // ── Palette colors ───────────────────────────────────────────────────
    readonly property color glyphColor: Qt.rgba(Theme.cSurfaceTint.r, Theme.cSurfaceTint.g, Theme.cSurfaceTint.b, 1)
    // Theme.cWc12 //
    readonly property color textColor: Qt.rgba(Theme.cOnSurf.r, Theme.cOnSurf.g, Theme.cOnSurf.b, 1)
    readonly property color activeColor: Config.glyphColor
    readonly property color dimColor: Theme.cOnSurfVar
    // ── Per-module color overrides ───────────────────────────────────────
    property color batteryIconColor: Config.glyphColor
    property color batteryTextColor: Config.textColor
    property color batteryChargingColor: Config.glyphColor
    property color batteryLowColor: Theme.cErr
    property color clockIconColor: Config.glyphColor
    property color clockTextColor: Config.textColor
    property color rightGroupColor: Config.glyphColor
    // ── Clock popup sizing ────────────────────────────────────────────────
    property int clockTextSize
    // C059 Bold Italic time font size in ClockPopup
    property int clockIconSize
    // ── World clock cities ────────────────────────────────────────────────
    // Each entry: { city: "Display Name", timezone: "IANA/Timezone" }
    // Managed via CC → Bar → Clock sub-tab. Unbounded — add as many as needed.
    property var clockWorldCities: [{
        "city": "London",
        "timezone": "Europe/London"
    }, {
        "city": "New York",
        "timezone": "America/New_York"
    }, {
        "city": "Tokyo",
        "timezone": "Asia/Tokyo"
    }, {
        "city": "Dubai",
        "timezone": "Asia/Dubai"
    }]
    property color dateIconColor: Config.glyphColor
    property color dateTextColor: Config.textColor
    property color mediaGlyphColor: Config.glyphColor
    property color discGlyphColor: Theme.cSurfaceTint
    property color mediabtGlyphColor: Qt.rgba(Theme.cInversePrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.8)
    property color powerGlyphColor: Qt.rgba(Theme.cOnSecondary.r, Theme.cOnSecondary.g, Theme.cOnSecondary.b, 1)
    property color windowTextColor: Theme.cInverseSurface
    property real ccGlyphOpacity
    readonly property color ccGlyphColor: Qt.rgba(Theme.cWc13.r, Theme.cWc13.g, Theme.cWc13.b, ccGlyphOpacity)
    // ── Battery radial indicator ─────────────────────────────────────────
    property bool batteryRadialVisible
    property int batteryRadialSize // px diameter
    property int batteryRadialWidth // px stroke
    // ── Control-center / startmenu glyphs ────────────────────────────────
    property string ccGlyph
    // nf-linux-hyprland
    property bool ccUseDistroIcon
    // legacy (superseded by ccIconMode); kept for migration
    property string ccIconMode
    // "glyph" | "distro" | "custom" — CC button + dock start icon source
    property string ccCustomIconPath
    // absolute path to a user image (custom mode)
    property string powerGlyph: ""
    // nf-fa-chevron_circle_down
    property bool ccTransparentBg: true
    // ── Icon-text gap ─────────────────────────────────────────────────────
    readonly property int iconTextGap: 2
    // ── Bar Monitor Display ───────────────────────────────────────────────
    // Selected monitor indices for bar display (defaults to main monitor [0] when multiple exist)
    property var barMonitors: [0]
    // ── Icon mode ────────────────────────────────────────────────────────
    //  "dot"    — wsDotActive / wsDotPersistent / wsDotEmpty per state
    //  "number" — workspace number as text
    //  "icon"   — wsIcons array; falls back to state dots on empty entry
    property string wsIconMode
    property string wsDotActive
    property string wsDotPersistent
    property string wsDotEmpty
    property var wsIcons: ["", "", "", "", "", "", "", "", "", ""]
    property var wsSpecialIcons: ({
        "magic": "󰜮",
        "zellij": "󰆍",
        "lock": "󰌾"
    })
    // ── Workspace colors ─────────────────────────────────────────────────
    //  Colors are readonly so their Theme.cPrimary binding is never broken.
    //  Sliders write to the opacity properties; colors always follow the live theme.
    property real wsActiveOpacity
    property real wsPersistentOpacity
    property real wsEmptyOpacity
    readonly property color wsActiveColor: Qt.rgba(Theme.cOnSecondary.r, Theme.cOnSecondary.g, Theme.cOnSecondary.b, wsActiveOpacity)
    readonly property color wsPersistentColor: Qt.rgba(Theme.cSurfaceTint.r, Theme.cSurfaceTint.g, Theme.cSurfaceTint.b, wsPersistentOpacity)
    readonly property color wsEmptyColor: Qt.rgba(Theme.cWc13.r, Theme.cWc13.g, Theme.cWc13.b, wsEmptyOpacity)
    // ── Workspace icon size ───────────────────────────────────────────────
    //  wsGlyphSize controls the font size of workspace button icons.
    //  Set independently from the global glyphSize so ws icons can be
    //  larger/smaller than other glyphs without affecting the whole bar.
    property int wsGlyphSize
    // ── Workspace spacing & padding ───────────────────────────────────────
    //  wsSpacing = gap between buttons; 0 = truly no gap (button sized to glyph)
    //  Renderers read wsEffectiveSpacing instead (see the separators group below).
    property int wsSpacing
    // px — between workspace buttons
    property int wsMarginLeft
    // px — gap from bar-left edge to first ws
    property int wsMarginRight
    // px — gap from bar-right edge to last ws
    property int wsPadLeft
    // px — left inside each ws button
    property int wsPadRight
    // px — right inside each ws button
    property int wsPadTop
    // px — top inside each ws button
    property int wsPadBottom
    // ── Workspace separators ─────────────────────────────────────────────
    property bool wsSeparators
    // show glyph separator between buttons
    property string wsSeparatorGlyph
    property real wsSeparatorOpacity
    readonly property color wsSeparatorColor: Qt.rgba(Theme.cSurfaceTint.r, Theme.cSurfaceTint.g, Theme.cSurfaceTint.b, wsSeparatorOpacity)
    property int wsSeparatorSize // px — font size of the separator glyph
    property int wsSeparatorPadLeft // px — space between left ws button and separator
    property int wsSeparatorPadRight // px — space between separator and right ws button
    //  wsEffectiveSpacing — resolved gap (use this in Workspaces.qml).
    //  The separator glyph *is* the gap, so spacing is forced to true zero while
    //  separators are shown. wsSpacing itself is never overwritten: hiding the
    //  separators resumes the user's spacing with nothing to restore.
    readonly property int wsEffectiveSpacing: wsSeparators ? 0 : wsSpacing
    property int mediaThumbSize // px — album art thumb (auto-hides when no art)
    property int mediaCtlSize // px — prev / play-pause / next glyph size
    property string mediaToggleGlyph: "󰽲" // nf-md-music_note — GJS toggle button glyph
    //  Media island content-area padding (disc + controls + text group):
    property int mediaPadLeft
    // px
    property int mediaPadRight
    // px
    property int mediaPadTop
    // px
    property int mediaPadBottom
    property int trayIconSz // px — icon image size
    property int trayItemPadH // px — horizontal padding inside each tray slot
    property int trayItemPadV: 2 // px — vertical padding inside each tray slot
    property int trayItemSpacing // px — gap between tray icons
    property int cavaWidth // ASCII bar count (number of columns rendered by cava)
    property real cavaBarSpacing // px — letter-spacing between bars (0 = no gap; fine increments)
    //  cavaStyle selects a preset — either an ASCII glyph ramp (cavaStyleMap)
    //  or a Canvas paint style (cavaPaintMap). Set to "" to use cavaBars.
    //  ASCII presets are amplitude RAMPS (index 0 = quiet -> last = loud); one
    //  glyph is picked per band, so the string must grow monotonically in
    //  density/height. Paint presets are drawn live by bar/scripts/cavapaint.js.
    property string cavaStyle
    // ASCII presets removed — only Canvas paint styles remain. Kept as an empty
    // map for backwards compatibility with any external QML readers.
    readonly property var cavaStyleMap: ({})
    //  Canvas paint styles - keys are the picker labels, values the onPaint
    //  id handled by cavapaint.js. All drawn live from the same per-band
    //  signal: envelope, silhouette, bars and a dot-matrix.
    readonly property var cavaPaintMap: ({
        "mirror": "mirror",
        "area": "area",
        "columns": "bars",
        "matrix": "dots"
    })
    //  true when the selected cavaStyle is a Canvas paint style (else ascii)
    readonly property bool cavaIsPaint: typeof cavaPaintMap[cavaStyle] !== "undefined"
    //  cavaBars — raw string; used when cavaStyle === ""
    property string cavaBars: "⣀⣄⣤⣦⣶⣷⣿"
    //  Paint renderer params (shared by every Canvas style)
    property int cavaWaveThickness
    // px - stroke width / dot size scale
    property bool cavaWaveSmooth
    //  cavaEffectiveBars — resolved bars string (use this in Cava.qml)
    readonly property string cavaEffectiveBars: {
        if (cavaStyle !== "" && typeof cavaStyleMap[cavaStyle] !== "undefined")
            return cavaStyleMap[cavaStyle];

        return cavaBars;
    }
    property bool cavaTransparentWhenInactive
    property real cavaActiveOpacity
    property real cavaInactiveOpacity
    // cavaAutoHide: when true and showCava is enabled, cava auto-hides when no
    //   media is detected and auto-shows when media starts playing.
    //   When showCava is false, auto-hide is disabled and cava stays hidden.
    property bool cavaAutoHide
    // Mode + selected variable for each color slot ("matugen" | "custom" | "pywal")
    property string cavaStartMode
    property string cavaEndMode
    property string cavaStartVar // selected matugen variable
    property string cavaEndVar // selected matugen variable
    property string cavaStartPywalVar // selected pywal variable
    property string cavaEndPywalVar // selected pywal variable
    property string cavaStartWallustVar // selected wallust variable
    property string cavaEndWallustVar // selected wallust variable
    // Computed color properties — reactive to mode/var changes AND Theme updates.
    // matugen mode: references Theme.cXxx via _cavaThemeColor() — fully reactive.
    // pywal mode: references Theme.walColors via _cavaPywalColor() — reactive on wallpaper.
    // custom mode: static color stored directly (set by CC picker or hex entry).
    property color cavaGlyphColor: cavaStartMode === "matugen" ? _cavaThemeColor(cavaStartVar) : cavaStartMode === "pywal" ? _cavaPywalColor(cavaStartPywalVar) : cavaStartMode === "wallust" ? _wallustThemeColor(cavaStartWallustVar) : _cavaGlyphCustomColor
    property color _cavaGlyphCustomColor // overwritten by CC custom pick
    property bool cavaGradientEnabled
    property color cavaGradientStartColor: cavaStartMode === "matugen" ? _cavaThemeColor(cavaStartVar) : cavaStartMode === "pywal" ? _cavaPywalColor(cavaStartPywalVar) : cavaStartMode === "wallust" ? _wallustThemeColor(cavaStartWallustVar) : _cavaStartCustomColor
    property color _cavaStartCustomColor // overwritten by CC custom pick
    property color cavaGradientEndColor: cavaEndMode === "matugen" ? _cavaThemeColor(cavaEndVar) : cavaEndMode === "pywal" ? _cavaPywalColor(cavaEndPywalVar) : cavaEndMode === "wallust" ? _wallustThemeColor(cavaEndWallustVar) : _cavaEndCustomColor
    property color _cavaEndCustomColor // overwritten by CC custom pick
    // Fraction of glyph height at which start→end color splits (0.0–1.0, default 0.5)
    property real cavaGradientSplit
    // ── Persist cava color settings to [cc-cava-colors-v1] in hyprcandy-bar.conf ──
    // Mirrors the same pattern used by the border scripts. Runs after load completes
    // (guarded by _cavaConfWriteReady) so initial property-setting doesn't trigger writes.
    property bool _cavaConfWriteReady: false
    property Timer _cavaConfWriteReadyTimer

    _cavaConfWriteReadyTimer: Timer {
        interval: 500
        repeat: false
        running: true
        onTriggered: cfg._cavaConfWriteReady = true
    }

    property var _cavaConfWriter

    _cavaConfWriter: Process {
        running: false
        onExited: running = false
    }

    property real launcherSearchWidth
    property int launcherIconSize
    property int launcherTextFontSize
    property int launcherFixedTileWidth
    property int launcherFixedTileHeight
    property int launcherFrameWidth
    property int launcherFrameHeight
    property int launcherFrameWidthVert
    property int launcherFrameHeightVert
    property int launcherBorderRadius
    property int launcherBorderWidth
    property int launcherSearchRadius
    property int launcherListRadius
    property int launcherInnerBorderWidth
    property int launcherInnerPadding
    // Productivity popup (websearch + workspace) — detached web-shell.qml. Not
    // dock-tied like the launcher, so it carries its own size (drag-resized on
    // all four sides) plus border/padding knobs mirroring the launcher's.
    property int prodWidth: 1100
    property int prodHeight: 760
    property int prodBorderRadius: 16
    property int prodInnerRadius: 12
    property int prodBorderWidth: 1
    property int prodInnerPadding: 12
    property color wsBgColor: Theme.cOnSecondary
    property real wsBgOpacity
    property color groupedBgColor: Theme.cOnSecondary
    property real groupedBgOpacity
    property color ungroupedBgColor: Theme.cOnSecondary
    property real ungroupedBgOpacity
    // Split from ungrouped — Clock & Date island / Weather & Battery islands
    property real clockDateBgOpacity
    property real weatherBatBgOpacity
    // Split from grouped — left app-group island / right app-group island
    property real leftGroupBgOpacity
    property real rightGroupBgOpacity
    property color trayBgColor: Theme.cOnSecondary
    property real trayBgOpacity
    property color startMenuBgColor: Theme.cSurfaceTint
    property real startMenuBgOpacity
    property color mediaBgColor: Theme.cOnSecondary
    property real mediaBgOpacity
    property color cavaBgColor: Theme.cOnSecondary
    property real cavaBgOpacity
    property color distroBgColor: Theme.cOnSecondary
    property real distroBgOpacity
    property color activeWindowBgColor: Theme.cOnSecondary
    property real activeWindowBgOpacity
    property int activeWindowMinWidth // px — kept even when title is empty
    property bool showClock
    property bool showDate
    property bool showWorkspaces
    property bool showCava
    property bool showWeather
    property bool showBattery
    property bool showMediaPlayer
    property bool showIdleInhibitor
    property bool showUpdates
    property bool showPowerProfiles
    property bool showOverview
    property bool showWeb
    property bool showNotifications
    property bool showWallpaper
    property bool showTray
    property bool showBluetooth
    property bool showWindow
    property bool showDistro
    // ═══════════════════════════════════════════════════════════════════════
    //  Bar auto-hide  (source of truth for QS bar; also written to
    //  hyprcandy-bar.conf so the GJS dock process can read the same file)
    // ═══════════════════════════════════════════════════════════════════════
    property bool barAutoHide
    property int barAutoHideDelay // seconds
    property bool triLeftAutoHide
    property int triLeftAutoHideDelay
    property bool triCenterAutoHide
    property int triCenterAutoHideDelay
    property bool triRightAutoHide
    property int triRightAutoHideDelay
    // ═══════════════════════════════════════════════════════════════════════
    //  Dock (qs-native dock window) — appearance + behaviour.
    //  These are now the single source of truth for the dock: the GJS dock's
    //  config.js @HCD sed/respawn plumbing is retired. Values persist in
    //  [qs-bar-config-v1] of ~/.config/hyprcandy/hyprcandy-bar.conf.
    // ═══════════════════════════════════════════════════════════════════════
    property bool dockAutoHide
    property int dockAutoHideDelay // seconds
    property int dockMargin // px — screen-edge gap
    property int dockIconSize // px — app icon size
    property int dockStartIconSize // px - start badge glyph (legacy, unused)
    property int dockTrashIconSize // px - trash badge glyph (legacy, unused)
    // Start/trash badge glyph size as a multiplier of dockIconSize (0.5–1.5).
    property real dockStartIconScale
    // × dockIconSize
    property real dockTrashIconScale
    // × dockIconSize
    property int dockButtonSpacing
    // px — gap between dock buttons
    property int dockInnerPadding
    // px — padding inside dock rect
    property int dockPadding
    // px — legacy extra padding
    property int dockRadius
    // px — default corner radius
    property int dockTopLeftRadius
    property int dockTopRightRadius
    property int dockBottomLeftRadius
    property int dockBottomRightRadius
    property int dockBorderWidth // px — dock rect border
    property real dockBorderAlpha // 0–1
    property string dockBorderColorVar // matugen var, $ optional
    property string dockBackgroundStyle // "glass" | "gradient"
    property string dockPosition // bottom|left|right|top
    property string dockStartIcon // glyph override (empty → 󰚾)
    property string dockLayer // "top" | "overlay"
    property bool dockReserveSpace // exclusive zone on/off
    property bool dockVisible // shown / user-hidden (replaces legacy dock.state)
    // Resolved border color — accepts "on_secondary" or "$on_secondary".
    readonly property color dockBorderColor: _cavaThemeColor(dockBorderColorVar.startsWith("$") ? dockBorderColorVar : "$" + dockBorderColorVar)
    // ── Desktop icon layer ───────────────────────────────────────────────
    property int desktopIconSize
    // px — app icon size
    property int desktopLabelSize
    // pt — label font size
    property int desktopLabelRadius
    // px — label background corner radius
    property bool desktopVisible
    // ═══════════════════════════════════════════════════════════════════════
    //  Hyprland compositor defaults  (from hyprviz.conf)
    //  These are used as slider starting values until the user has saved
    //  independent values into hyprcandy-bar.conf [hyprland] section.
    // ═══════════════════════════════════════════════════════════════════════
    readonly property real hyprDefaultOpacity: 0.9
    // active_opacity / inactive_opacity
    readonly property int hyprDefaultBlurSize: 2
    // blur { size = 2 }
    readonly property int hyprDefaultBlurPasses: 4
    // blur { passes = 4 }
    readonly property int hyprDefaultGapsIn: 4
    // gaps_in = 4
    readonly property int hyprDefaultGapsOut: 9
    // gaps_out = 9
    readonly property int hyprDefaultBorderW: 3
    // border_size = 3
    readonly property int hyprDefaultBorderR: 20
    readonly property bool wsScrollSwitch: true
    readonly property int weatherInterval: 300 // seconds
    property int wsCount // persistent workspace slots (1–10)
    readonly property int hoverDuration: 300 // ms — hover animation
    // StandardPaths returns a file:// URI — strip the scheme so the value is
    // usable as a plain path in Process argv (python3/sh receive it raw).
    readonly property string home: StandardPaths.writableLocation(StandardPaths.HomeLocation).toString().replace(/^file:\/\//, "")
    readonly property string barDir: home + "/.config/quickshell/bar"
    readonly property string scriptsDir: home + "/.config/hyprcandy/scripts"
    readonly property string hyprScripts: home + "/.config/hypr/scripts"
    readonly property string candyDir: home + "/.hyprcandy"
    readonly property string cavaScript: barDir + "/cava.py"
    // Aliases used by older module references:
    readonly property string candyBarDir: barDir
    readonly property string candyHyprScripts: hyprScripts
    readonly property int outerMarginEdge: outerMarginTop
    readonly property int modulePadLeft: modPadH
    readonly property int modulePadRight: modPadH
    readonly property int modulePadTop: modPadV
    readonly property int modulePadBottom: modPadV
    readonly property int moduleSpacing: groupedSpacing
    readonly property int btnPadLeft: modPadH
    readonly property int btnPadRight: modPadH
    readonly property int btnPadTop: modPadV
    readonly property int btnPadBottom: modPadV
    readonly property int moduleHPad: modPadH
    readonly property int moduleVPad: modPadV
    readonly property int modulePadH: modPadH * 2
    readonly property int modulePadV: modPadV * 2
    readonly property int islandMarginH: 0
    readonly property int islandMarginV: 0
    readonly property int trayIconSize: 24
    readonly property int traySpacing: 2
    readonly property int mediaThumbSz: mediaThumbSize
    readonly property int wsGlyphSz: wsGlyphSize

    // QSettings INI backend stores booleans as "true"/"false" strings.
    // On read they come back as strings — coerce them to proper bools.
    function _toBool(v) {
        if (v === true || v === 1)
            return true;

        if (v === false || v === 0)
            return false;

        if (typeof v === "string") {
            const s = v.toLowerCase().trim();
            if (s === "true" || s === "1" || s === "yes")
                return true;

            if (s === "false" || s === "0" || s === "no")
                return false;

        }
        return !!v; // fallback
    }

    function _loadSettings() {
        // The shipped config is the single source of truth: every key is read
        // directly (no presence guards, no legacy fallbacks). Only type coercion
        // is applied (the INI backend stores bools/numbers as strings).
        var v;
        // Tab 1: General
        v = _settings.value("barMode");
        barMode = v;
        v = _settings.value("barPosition");
        barPosition = v;
        v = _settings.value("moduleHeight");
        moduleHeight = v;
        v = _settings.value("barPad");
        barPad = Math.round(+v);
        v = _settings.value("outerMarginTop");
        outerMarginTop = v;
        v = _settings.value("outerMarginBottom");
        outerMarginBottom = v;
        v = _settings.value("fixedMarginTop");
        fixedMarginTop = (v !== undefined && v !== null && v !== "") ? parseInt(v) : (barPosition === "bottom" ? parseInt(outerMarginTop) || 0 : 0);
        v = _settings.value("fixedMarginBottom");
        fixedMarginBottom = (v !== undefined && v !== null && v !== "") ? parseInt(v) : (barPosition === "top" ? parseInt(outerMarginBottom) || 0 : 0);
        v = _settings.value("fixedFusedPanels");
        fixedFusedPanels = (v !== undefined && v !== null && v !== "") ? _toBool(v) : false;
        v = _settings.value("outerMarginSide");
        outerMarginSide = v;
        v = _settings.value("triModuleSideMargin");
        triModuleSideMargin = parseInt(v);
        v = _settings.value("barEdgePaddingLeft");
        barEdgePaddingLeft = v;
        v = _settings.value("barEdgePaddingRight");
        barEdgePaddingRight = v;
        // Corner radii — each reads its own key.
        v = _settings.value("barTopLeftRadius");
        barTopLeftRadius = parseInt(v);
        v = _settings.value("barTopRightRadius");
        barTopRightRadius = parseInt(v);
        v = _settings.value("barBottomLeftRadius");
        barBottomLeftRadius = parseInt(v);
        v = _settings.value("barBottomRightRadius");
        barBottomRightRadius = parseInt(v);
        v = _settings.value("triLeftTopRightRadius");
        triLeftTopRightRadius = parseInt(v);
        v = _settings.value("triLeftBottomRightRadius");
        triLeftBottomRightRadius = parseInt(v);
        v = _settings.value("triCenterTopLeftRadius");
        triCenterTopLeftRadius = parseInt(v);
        v = _settings.value("triCenterTopRightRadius");
        triCenterTopRightRadius = parseInt(v);
        v = _settings.value("triCenterBottomLeftRadius");
        triCenterBottomLeftRadius = parseInt(v);
        v = _settings.value("triCenterBottomRightRadius");
        triCenterBottomRightRadius = parseInt(v);
        v = _settings.value("triRightTopLeftRadius");
        triRightTopLeftRadius = parseInt(v);
        v = _settings.value("triRightBottomLeftRadius");
        triRightBottomLeftRadius = parseInt(v);
        v = _settings.value("shellArmThickness");
        shellArmThickness = parseInt(v);
        v = _settings.value("shellInnerRadius");
        shellInnerRadius = parseInt(v);
        v = _settings.value("shellModuleSideMargin");
        shellModuleSideMargin = parseInt(v);
        v = _settings.value("shellModuleAutoHide");
        shellModuleAutoHide = _toBool(v);
        v = _settings.value("shellModuleAutoHideDelay");
        shellModuleAutoHideDelay = parseInt(v);
        v = _settings.value("shellCenterJunctionRadius");
        shellCenterJunctionRadius = parseInt(v);
        v = _settings.value("islandRadius");
        islandRadius = v;
        v = _settings.value("islandBorder");
        islandBorder = v;
        v = _settings.value("islandBorderAlpha");
        islandBorderAlpha = v;
        v = _settings.value("borderWs");
        borderWs = _toBool(v);
        v = _settings.value("borderClockDate");
        borderClockDate = _toBool(v);
        v = _settings.value("borderWeatherBat");
        borderWeatherBat = _toBool(v);
        v = _settings.value("borderLeftGroup");
        borderLeftGroup = _toBool(v);
        v = _settings.value("borderRightGroup");
        borderRightGroup = _toBool(v);
        v = _settings.value("borderStartMenu");
        borderStartMenu = _toBool(v);
        v = _settings.value("borderMedia");
        borderMedia = _toBool(v);
        v = _settings.value("borderCava");
        borderCava = _toBool(v);
        v = _settings.value("borderDistro");
        borderDistro = _toBool(v);
        v = _settings.value("borderStartTrash");
        borderStartTrash = _toBool(v);
        v = _settings.value("tipPowerProfiles");
        tipPowerProfiles = _toBool(v);
        v = _settings.value("tipOverview");
        tipOverview = _toBool(v);
        v = _settings.value("tipWeb");
        tipWeb = _toBool(v);
        v = _settings.value("tipPower");
        tipPower = _toBool(v);
        v = _settings.value("tipSystemTray");
        tipSystemTray = _toBool(v);
        v = _settings.value("tipNotifications");
        tipNotifications = _toBool(v);
        v = _settings.value("tipMedia");
        tipMedia = _toBool(v);
        v = _settings.value("tipWeather");
        tipWeather = _toBool(v);
        v = _settings.value("tipBattery");
        tipBattery = _toBool(v);
        v = _settings.value("tipClock");
        tipClock = _toBool(v);
        v = _settings.value("tipDate");
        tipDate = _toBool(v);
        v = _settings.value("tipWallpaper");
        tipWallpaper = _toBool(v);
        v = _settings.value("tipUpdates");
        tipUpdates = _toBool(v);
        v = _settings.value("tipControlCenter");
        tipControlCenter = _toBool(v);
        v = _settings.value("tipIdleInhibitor");
        tipIdleInhibitor = _toBool(v);
        v = _settings.value("islandBorderVar");
        islandBorderVar = v;
        v = _settings.value("islandBorderMode");
        islandBorderMode = v;
        v = _settings.value("islandBorderWallustVar");
        islandBorderWallustVar = v;
        v = _settings.value("islandBorderGradient");
        islandBorderGradient = _toBool(v);
        v = _settings.value("islandBorderSecondVar");
        islandBorderSecondVar = v;
        v = _settings.value("islandBorderSecondMode");
        islandBorderSecondMode = v;
        v = _settings.value("islandBorderSecondWallustVar");
        islandBorderSecondWallustVar = v;
        v = _settings.value("islandBorderAngle");
        islandBorderAngle = parseFloat(v);
        v = _settings.value("barBorderWidth");
        barBorderWidth = v;
        v = _settings.value("barBorderAlpha");
        barBorderAlpha = v;
        v = _settings.value("barBorderVar");
        barBorderVar = v;
        v = _settings.value("barBorderMode");
        barBorderMode = v;
        v = _settings.value("barBorderWallustVar");
        barBorderWallustVar = v;
        v = _settings.value("barBorderGradient");
        barBorderGradient = _toBool(v);
        v = _settings.value("barBorderSecondVar");
        barBorderSecondVar = v;
        v = _settings.value("barBorderSecondMode");
        barBorderSecondMode = v;
        v = _settings.value("barBorderSecondWallustVar");
        barBorderSecondWallustVar = v;
        v = _settings.value("barBorderAngle");
        barBorderAngle = parseFloat(v);
        v = _settings.value("islandBgStyle");
        islandBgStyle = v;
        v = _settings.value("barRectBgStyle");
        barRectBgStyle = v;
        v = _settings.value("moduleBgOpacity");
        moduleBgOpacity = v;
        v = _settings.value("islandBgOpacityIsland");
        islandBgOpacityIsland = v;
        v = _settings.value("islandSpacing");
        islandSpacing = v;
        v = _settings.value("modPadH");
        modPadH = v;
        v = _settings.value("modPadV");
        modPadV = v;
        v = _settings.value("groupedSpacing");
        groupedSpacing = v;
        v = _settings.value("glyphSize");
        glyphSize = v;
        v = _settings.value("infoGlyphSize");
        infoGlyphSize = v;
        v = _settings.value("mediaGlyphSize");
        mediaGlyphSize = v;
        v = _settings.value("weatherIconSize");
        weatherIconSize = v;
        v = _settings.value("infoFontSize");
        infoFontSize = v;
        v = _settings.value("labelFontSize");
        labelFontSize = v;
        v = _settings.value("mediaCtlSize");
        mediaCtlSize = v;
        v = _settings.value("mediaThumbSize");
        mediaThumbSize = v;
        v = _settings.value("batteryRadialVisible");
        batteryRadialVisible = _toBool(v);
        v = _settings.value("batteryRadialSize");
        batteryRadialSize = v;
        v = _settings.value("batteryRadialWidth");
        batteryRadialWidth = v;
        v = _settings.value("trayIconSz");
        trayIconSz = v;
        v = _settings.value("trayItemPadH");
        trayItemPadH = v;
        v = _settings.value("trayItemSpacing");
        trayItemSpacing = v;
        v = _settings.value("ccGlyph");
        ccGlyph = v;
        v = _settings.value("ccUseDistroIcon");
        ccUseDistroIcon = _toBool(v);
        v = _settings.value("ccIconMode");
        ccIconMode = (v === undefined || v === null) ? "" : v;
        v = _settings.value("ccCustomIconPath");
        ccCustomIconPath = (v === undefined || v === null) ? "" : v;
        // Migrate the old boolean toggle into the 3-way mode when no mode saved yet.
        if (ccIconMode !== "glyph" && ccIconMode !== "distro" && ccIconMode !== "custom")
            ccIconMode = ccUseDistroIcon ? "distro" : "glyph";

        v = _settings.value("ccGlyphColorA");
        ccGlyphOpacity = Math.min(1, Math.max(0, parseFloat(v)));
        v = _settings.value("wsCount");
        wsCount = Math.min(10, Math.max(1, parseInt(v)));
        v = _settings.value("barMonitors");
        try {
            const parsed = typeof v === "string" ? JSON.parse(v) : v;
            if (Array.isArray(parsed) && parsed.length > 0)
                barMonitors = parsed;

        } catch (e) {
            barMonitors = [0];
        }
        v = _settings.value("wsIconMode");
        wsIconMode = v;
        v = _settings.value("wsGlyphSize");
        wsGlyphSize = v;
        v = _settings.value("wsSpacing");
        wsSpacing = v;
        v = _settings.value("wsMarginLeft");
        wsMarginLeft = v;
        v = _settings.value("wsMarginRight");
        wsMarginRight = v;
        v = _settings.value("wsPadLeft");
        wsPadLeft = v;
        v = _settings.value("wsPadRight");
        wsPadRight = v;
        v = _settings.value("wsPadTop");
        wsPadTop = v;
        v = _settings.value("wsPadBottom");
        wsPadBottom = v;
        v = _settings.value("wsSeparators");
        wsSeparators = _toBool(v);
        v = _settings.value("wsSeparatorSize");
        wsSeparatorSize = v;
        v = _settings.value("wsSeparatorPadLeft");
        wsSeparatorPadLeft = v;
        v = _settings.value("wsSeparatorPadRight");
        wsSeparatorPadRight = v;
        v = _settings.value("wsSeparatorGlyph");
        wsSeparatorGlyph = v;
        v = _settings.value("wsDotActive");
        wsDotActive = v;
        v = _settings.value("wsDotPersistent");
        wsDotPersistent = v;
        v = _settings.value("wsDotEmpty");
        wsDotEmpty = v;
        v = _settings.value("wsIcons");
        try {
            wsIcons = JSON.parse(v);
        } catch (e) {
        }
        v = _settings.value("wsActiveOpacity");
        wsActiveOpacity = v;
        v = _settings.value("wsPersistentOpacity");
        wsPersistentOpacity = v;
        v = _settings.value("wsEmptyOpacity");
        wsEmptyOpacity = v;
        v = _settings.value("wsSeparatorOpacity");
        wsSeparatorOpacity = v;
        v = _settings.value("mediaInfoFontSize");
        mediaInfoFontSize = v;
        v = _settings.value("mediaPadLeft");
        mediaPadLeft = v;
        v = _settings.value("mediaPadRight");
        mediaPadRight = v;
        v = _settings.value("mediaPadTop");
        mediaPadTop = v;
        v = _settings.value("mediaPadBottom");
        mediaPadBottom = v;
        v = _settings.value("cavaWidth");
        cavaWidth = v;
        v = _settings.value("cavaBarSpacing");
        cavaBarSpacing = v;
        v = _settings.value("cavaStyle");
        cavaStyle = (v && typeof cavaPaintMap[v] !== "undefined") ? v : "mirror";
        v = _settings.value("cavaWaveThickness");
        cavaWaveThickness = v;
        v = _settings.value("cavaWaveSmooth");
        cavaWaveSmooth = _toBool(v);
        v = _settings.value("cavaTransparentWhenInactive");
        cavaTransparentWhenInactive = _toBool(v);
        v = _settings.value("eqGains");
        try {
            eqGains = JSON.parse(v);
        } catch (e) {
        }
        v = _settings.value("eqPreset");
        eqPreset = v || "Flat";
        v = _settings.value("eqExpanded");
        eqExpanded = _toBool(v);
        v = _settings.value("cavaActiveOpacity");
        cavaActiveOpacity = v;
        v = _settings.value("cavaInactiveOpacity");
        cavaInactiveOpacity = v;
        v = _settings.value("cavaAutoHide");
        cavaAutoHide = _toBool(v);
        v = _settings.value("cavaGradientEnabled");
        cavaGradientEnabled = _toBool(v);
        v = _settings.value("cavaGradientSplit");
        cavaGradientSplit = parseFloat(v);
        v = _settings.value("cavaStartMode");
        cavaStartMode = v;
        v = _settings.value("cavaEndMode");
        cavaEndMode = v;
        v = _settings.value("cavaStartVar");
        cavaStartVar = v;
        v = _settings.value("cavaEndVar");
        cavaEndVar = v;
        v = _settings.value("cavaStartPywalVar");
        cavaStartPywalVar = v;
        v = _settings.value("cavaEndPywalVar");
        cavaEndPywalVar = v;
        v = _settings.value("cavaStartWallustVar");
        cavaStartWallustVar = v;
        v = _settings.value("cavaEndWallustVar");
        cavaEndWallustVar = v;
        v = _settings.value("cavaStartCustomColor");
        _cavaStartCustomColor = v;
        v = _settings.value("cavaEndCustomColor");
        _cavaEndCustomColor = v;
        v = _settings.value("cavaGlyphCustomColor");
        _cavaGlyphCustomColor = v;
        v = _settings.value("wsBgOpacity");
        wsBgOpacity = Math.max(0, parseFloat(v));
        v = _settings.value("groupedBgOpacity");
        groupedBgOpacity = Math.max(0, parseFloat(v));
        v = _settings.value("ungroupedBgOpacity");
        ungroupedBgOpacity = Math.max(0, parseFloat(v));
        v = _settings.value("clockDateBgOpacity");
        clockDateBgOpacity = Math.max(0, parseFloat(v));
        v = _settings.value("weatherBatBgOpacity");
        weatherBatBgOpacity = Math.max(0, parseFloat(v));
        v = _settings.value("leftGroupBgOpacity");
        leftGroupBgOpacity = Math.max(0, parseFloat(v));
        v = _settings.value("rightGroupBgOpacity");
        rightGroupBgOpacity = Math.max(0, parseFloat(v));
        v = _settings.value("trayBgOpacity");
        trayBgOpacity = Math.max(0, parseFloat(v));
        v = _settings.value("startMenuBgOpacity");
        startMenuBgOpacity = Math.max(0, parseFloat(v));
        v = _settings.value("mediaBgOpacity");
        mediaBgOpacity = Math.max(0, parseFloat(v));
        v = _settings.value("cavaBgOpacity");
        cavaBgOpacity = Math.max(0, parseFloat(v));
        v = _settings.value("distroBgOpacity");
        distroBgOpacity = Math.max(0, parseFloat(v));
        v = _settings.value("activeWindowBgOpacity");
        activeWindowBgOpacity = v;
        v = _settings.value("activeWindowMinWidth");
        activeWindowMinWidth = v;
        v = _settings.value("showClock");
        showClock = _toBool(v);
        v = _settings.value("showDate");
        showDate = _toBool(v);
        v = _settings.value("showWorkspaces");
        showWorkspaces = _toBool(v);
        v = _settings.value("showCava");
        showCava = _toBool(v);
        v = _settings.value("showWeather");
        showWeather = _toBool(v);
        v = _settings.value("showBattery");
        showBattery = _toBool(v);
        v = _settings.value("showMediaPlayer");
        showMediaPlayer = _toBool(v);
        v = _settings.value("showIdleInhibitor");
        showIdleInhibitor = _toBool(v);
        v = _settings.value("showUpdates");
        showUpdates = _toBool(v);
        v = _settings.value("showPowerProfiles");
        showPowerProfiles = _toBool(v);
        v = _settings.value("showOverview");
        showOverview = _toBool(v);
        // Default the web popup button ON: _toBool(undefined) is false, so an
        // unset key would hide it on a fresh profile. Once toggled it persists.
        v = _settings.value("showWeb");
        showWeb = (v === undefined || v === null || v === "") ? true : _toBool(v);
        v = _settings.value("showNotifications");
        showNotifications = _toBool(v);
        v = _settings.value("showWallpaper");
        showWallpaper = _toBool(v);
        v = _settings.value("showTray");
        showTray = _toBool(v);
        v = _settings.value("showBluetooth");
        showBluetooth = _toBool(v);
        //v = _settings.value("showWindow"); showWindow = v
        v = _settings.value("showDistro");
        showDistro = _toBool(v);
        // ── Launcher (App-launcher) ───────────────────────────────────
        v = _settings.value("launcherSearchWidth");
        launcherSearchWidth = v;
        v = _settings.value("launcherIconSize");
        launcherIconSize = v;
        v = _settings.value("launcherTextFontSize");
        launcherTextFontSize = v;
        v = _settings.value("launcherFixedTileWidth");
        launcherFixedTileWidth = v;
        v = _settings.value("launcherFixedTileHeight");
        launcherFixedTileHeight = v;
        v = _settings.value("launcherFrameWidth");
        launcherFrameWidth = v;
        v = _settings.value("launcherFrameHeight");
        launcherFrameHeight = v;
        v = _settings.value("launcherFrameWidthVert");
        launcherFrameWidthVert = v;
        v = _settings.value("launcherFrameHeightVert");
        launcherFrameHeightVert = v;
        v = _settings.value("launcherBorderRadius");
        launcherBorderRadius = v;
        v = _settings.value("launcherBorderWidth");
        launcherBorderWidth = v;
        v = _settings.value("launcherSearchRadius");
        launcherSearchRadius = v;
        v = _settings.value("launcherListRadius");
        launcherListRadius = v;
        v = _settings.value("launcherInnerBorderWidth");
        launcherInnerBorderWidth = v;
        v = _settings.value("launcherInnerPadding");
        launcherInnerPadding = v;
        // Productivity popup: default on unset (a fresh profile has no keys).
        v = _settings.value("prodWidth");
        prodWidth = (v === undefined || v === null || v === "") ? 1100 : parseInt(v, 10);
        v = _settings.value("prodHeight");
        prodHeight = (v === undefined || v === null || v === "") ? 760 : parseInt(v, 10);
        v = _settings.value("prodBorderRadius");
        prodBorderRadius = (v === undefined || v === null || v === "") ? 16 : parseInt(v, 10);
        v = _settings.value("prodInnerRadius");
        prodInnerRadius = (v === undefined || v === null || v === "") ? 12 : parseInt(v, 10);
        v = _settings.value("prodBorderWidth");
        prodBorderWidth = (v === undefined || v === null || v === "") ? 1 : parseInt(v, 10);
        v = _settings.value("prodInnerPadding");
        prodInnerPadding = (v === undefined || v === null || v === "") ? 12 : parseInt(v, 10);
        // Bar autohide + dock runtime state
        v = _settings.value("barAutoHide");
        barAutoHide = _toBool(v);
        v = _settings.value("barAutoHideDelay");
        barAutoHideDelay = parseInt(v);
        v = _settings.value("triLeftAutoHide");
        triLeftAutoHide = _toBool(v);
        v = _settings.value("triLeftAutoHideDelay");
        triLeftAutoHideDelay = parseInt(v);
        v = _settings.value("triCenterAutoHide");
        triCenterAutoHide = _toBool(v);
        v = _settings.value("triCenterAutoHideDelay");
        triCenterAutoHideDelay = parseInt(v);
        v = _settings.value("triRightAutoHide");
        triRightAutoHide = _toBool(v);
        v = _settings.value("triRightAutoHideDelay");
        triRightAutoHideDelay = parseInt(v);
        v = _settings.value("dockAutoHide");
        dockAutoHide = _toBool(v);
        v = _settings.value("dockAutoHideDelay");
        dockAutoHideDelay = parseInt(v);
        v = _settings.value("dockMargin");
        dockMargin = parseInt(v);
        // ── Dock appearance (qs-native dock — source of truth, replaces GJS config.js) ──
        v = _settings.value("dockIconSize");
        dockIconSize = parseInt(v);
        v = _settings.value("dockStartIconSize");
        dockStartIconSize = parseInt(v);
        v = _settings.value("dockTrashIconSize");
        dockTrashIconSize = parseInt(v);
        // New multiplier keys — default when an older conf predates them.
        v = _settings.value("dockStartIconScale");
        dockStartIconScale = (v === undefined || v === null || v === "") ? 0.85 : Math.min(1.5, Math.max(0.5, parseFloat(v)));
        v = _settings.value("dockTrashIconScale");
        dockTrashIconScale = (v === undefined || v === null || v === "") ? 0.7 : Math.min(1.5, Math.max(0.5, parseFloat(v)));
        v = _settings.value("dockButtonSpacing");
        dockButtonSpacing = parseInt(v);
        v = _settings.value("dockInnerPadding");
        dockInnerPadding = parseInt(v);
        v = _settings.value("dockPadding");
        dockPadding = parseInt(v);
        v = _settings.value("dockRadius");
        dockRadius = parseInt(v);
        v = _settings.value("dockTopLeftRadius");
        dockTopLeftRadius = parseInt(v);
        v = _settings.value("dockTopRightRadius");
        dockTopRightRadius = parseInt(v);
        v = _settings.value("dockBottomLeftRadius");
        dockBottomLeftRadius = parseInt(v);
        v = _settings.value("dockBottomRightRadius");
        dockBottomRightRadius = parseInt(v);
        v = _settings.value("dockBorderWidth");
        dockBorderWidth = parseInt(v);
        v = _settings.value("dockBorderAlpha");
        dockBorderAlpha = v;
        v = _settings.value("dockBorderColorVar");
        dockBorderColorVar = v;
        v = _settings.value("dockBackgroundStyle");
        dockBackgroundStyle = v;
        v = _settings.value("dockPosition");
        dockPosition = v;
        v = _settings.value("dockStartIcon");
        dockStartIcon = v;
        v = _settings.value("dockLayer");
        dockLayer = v;
        v = _settings.value("dockReserveSpace");
        dockReserveSpace = _toBool(v);
        // dockVisible is special: shell.qml gates the dock Loader on it, so an
        // ABSENT key (fresh install / not-yet-migrated device) must read as
        // visible. _toBool(null) would otherwise yield false and destroy the
        // DockWindow + its reveal hotspot with no way back. An explicit stored
        // value (true OR false) still wins, keeping the INI authoritative.
        v = _settings.value("dockVisible", true);
        dockVisible = _toBool(v);
        v = _settings.value("desktopIconSize");
        desktopIconSize = parseInt(v);
        v = _settings.value("desktopLabelSize");
        desktopLabelSize = parseInt(v);
        v = _settings.value("desktopLabelRadius");
        desktopLabelRadius = parseInt(v);
        v = _settings.value("desktopVisible");
        desktopVisible = _toBool(v);
        v = _settings.value("clockTextSize");
        clockTextSize = parseInt(v);
        v = _settings.value("clockIconSize");
        clockIconSize = parseInt(v);
        v = _settings.value("clockWorldCities");
        try {
            clockWorldCities = JSON.parse(v);
        } catch (e) {
        }
    }

    // ── Persisted key/value pairs (single source of truth for save + dirty-check) ──
    // Order/keys mirror _loadSettings(). Aliases (a config key sourced from a
    // differently-named property) and JSON-encoded lists are intentional.
    function _persistPairs() {
        // ["showWindow", showWindow],  // intentionally not persisted

        return [["barMode", barMode], ["barPosition", barPosition], ["barPad", barPad], ["moduleHeight", moduleHeight], ["outerMarginTop", outerMarginTop], ["outerMarginBottom", outerMarginBottom], ["fixedMarginTop", fixedMarginTop], ["fixedMarginBottom", fixedMarginBottom], ["fixedFusedPanels", fixedFusedPanels], ["outerMarginSide", outerMarginSide], ["triModuleSideMargin", triModuleSideMargin], ["barEdgePaddingLeft", barEdgePaddingLeft], ["barEdgePaddingRight", barEdgePaddingRight], ["barTopLeftRadius", barTopLeftRadius], ["barTopRightRadius", barTopRightRadius], ["barBottomLeftRadius", barBottomLeftRadius], ["barBottomRightRadius", barBottomRightRadius], ["triLeftTopRightRadius", triLeftTopRightRadius], ["triLeftBottomRightRadius", triLeftBottomRightRadius], ["triLeftTopLeftRadius", barTopLeftRadius], ["triLeftBottomLeftRadius", barBottomLeftRadius], ["triCenterTopLeftRadius", triCenterTopLeftRadius], ["triCenterTopRightRadius", triCenterTopRightRadius], ["triCenterBottomLeftRadius", triCenterBottomLeftRadius], ["triCenterBottomRightRadius", triCenterBottomRightRadius], ["triRightTopLeftRadius", triRightTopLeftRadius], ["triRightBottomLeftRadius", triRightBottomLeftRadius], ["triRightTopRightRadius", barTopRightRadius], ["triRightBottomRightRadius", barBottomRightRadius], ["shellArmThickness", shellArmThickness], ["shellInnerRadius", shellInnerRadius], ["shellCenterJunctionRadius", shellCenterJunctionRadius], ["shellModuleSideMargin", shellModuleSideMargin], ["shellModuleAutoHide", shellModuleAutoHide], ["shellModuleAutoHideDelay", shellModuleAutoHideDelay], ["islandRadius", islandRadius], ["islandBorder", islandBorder], ["islandBorderAlpha", islandBorderAlpha], ["borderWs", borderWs], ["borderClockDate", borderClockDate], ["borderWeatherBat", borderWeatherBat], ["borderLeftGroup", borderLeftGroup], ["borderRightGroup", borderRightGroup], ["borderStartMenu", borderStartMenu], ["borderMedia", borderMedia], ["borderCava", borderCava], ["borderDistro", borderDistro], ["borderStartTrash", borderStartTrash], ["tipPowerProfiles", tipPowerProfiles], ["tipOverview", tipOverview], ["tipWeb", tipWeb], ["tipPower", tipPower], ["tipSystemTray", tipSystemTray], ["tipNotifications", tipNotifications], ["tipMedia", tipMedia], ["tipWeather", tipWeather], ["tipBattery", tipBattery], ["tipClock", tipClock], ["tipDate", tipDate], ["tipWallpaper", tipWallpaper], ["tipUpdates", tipUpdates], ["tipControlCenter", tipControlCenter], ["tipIdleInhibitor", tipIdleInhibitor], ["islandBorderVar", islandBorderVar], ["islandBorderMode", islandBorderMode], ["islandBorderWallustVar", islandBorderWallustVar], ["islandBorderGradient", islandBorderGradient], ["islandBorderSecondVar", islandBorderSecondVar], ["islandBorderSecondMode", islandBorderSecondMode], ["islandBorderSecondWallustVar", islandBorderSecondWallustVar], ["islandBorderAngle", islandBorderAngle], ["barBorderWidth", barBorderWidth], ["barBorderAlpha", barBorderAlpha], ["barBorderVar", barBorderVar], ["barBorderMode", barBorderMode], ["barBorderWallustVar", barBorderWallustVar], ["barBorderGradient", barBorderGradient], ["barBorderSecondVar", barBorderSecondVar], ["barBorderSecondMode", barBorderSecondMode], ["barBorderSecondWallustVar", barBorderSecondWallustVar], ["barBorderAngle", barBorderAngle], ["islandBgStyle", islandBgStyle], ["barRectBgStyle", barRectBgStyle], ["moduleBgOpacity", moduleBgOpacity], ["islandBgOpacityIsland", islandBgOpacityIsland], ["islandSpacing", islandSpacing], ["modPadH", modPadH], ["modPadV", modPadV], ["groupedSpacing", groupedSpacing], ["glyphSize", glyphSize], ["infoGlyphSize", infoGlyphSize], ["mediaGlyphSize", mediaGlyphSize], ["weatherIconSize", weatherIconSize], ["infoFontSize", infoFontSize], ["labelFontSize", labelFontSize], ["mediaCtlSize", mediaCtlSize], ["mediaThumbSize", mediaThumbSize], ["batteryRadialVisible", batteryRadialVisible], ["batteryRadialSize", batteryRadialSize], ["batteryRadialWidth", batteryRadialWidth], ["trayIconSz", trayIconSz], ["trayItemPadH", trayItemPadH], ["trayItemSpacing", trayItemSpacing], ["ccGlyph", ccGlyph], ["ccUseDistroIcon", ccUseDistroIcon], ["ccIconMode", ccIconMode], ["ccCustomIconPath", ccCustomIconPath], ["ccGlyphColorA", ccGlyphOpacity], ["wsCount", wsCount], ["barMonitors", JSON.stringify(barMonitors)], ["wsIconMode", wsIconMode], ["wsGlyphSize", wsGlyphSize], ["wsSpacing", wsSpacing], ["wsMarginLeft", wsMarginLeft], ["wsMarginRight", wsMarginRight], ["wsPadLeft", wsPadLeft], ["wsPadRight", wsPadRight], ["wsPadTop", wsPadTop], ["wsPadBottom", wsPadBottom], ["wsSeparators", wsSeparators], ["wsSeparatorSize", wsSeparatorSize], ["wsSeparatorPadLeft", wsSeparatorPadLeft], ["wsSeparatorPadRight", wsSeparatorPadRight], ["wsSeparatorGlyph", wsSeparatorGlyph], ["wsDotActive", wsDotActive], ["wsDotPersistent", wsDotPersistent], ["wsDotEmpty", wsDotEmpty], ["wsIcons", JSON.stringify(wsIcons)], ["wsActiveOpacity", wsActiveOpacity], ["wsPersistentOpacity", wsPersistentOpacity], ["wsEmptyOpacity", wsEmptyOpacity], ["wsSeparatorOpacity", wsSeparatorOpacity], ["mediaInfoFontSize", mediaInfoFontSize], ["mediaPadLeft", mediaPadLeft], ["mediaPadRight", mediaPadRight], ["mediaPadTop", mediaPadTop], ["mediaPadBottom", mediaPadBottom], ["cavaWidth", cavaWidth], ["cavaBarSpacing", cavaBarSpacing], ["cavaStyle", cavaStyle], ["cavaWaveThickness", cavaWaveThickness], ["cavaWaveSmooth", cavaWaveSmooth], ["cavaTransparentWhenInactive", cavaTransparentWhenInactive], ["eqGains", JSON.stringify(eqGains)], ["eqPreset", eqPreset], ["eqExpanded", eqExpanded], ["cavaActiveOpacity", cavaActiveOpacity], ["cavaInactiveOpacity", cavaInactiveOpacity], ["cavaAutoHide", cavaAutoHide], ["cavaGradientEnabled", cavaGradientEnabled], ["cavaGradientSplit", cavaGradientSplit], ["cavaStartMode", cavaStartMode], ["cavaEndMode", cavaEndMode], ["cavaStartVar", cavaStartVar], ["cavaEndVar", cavaEndVar], ["cavaStartPywalVar", cavaStartPywalVar], ["cavaEndPywalVar", cavaEndPywalVar], ["cavaStartWallustVar", cavaStartWallustVar], ["cavaEndWallustVar", cavaEndWallustVar], ["cavaStartCustomColor", _cavaStartCustomColor], ["cavaEndCustomColor", _cavaEndCustomColor], ["cavaGlyphCustomColor", _cavaGlyphCustomColor], ["wsBgOpacity", wsBgOpacity], ["groupedBgOpacity", groupedBgOpacity], ["ungroupedBgOpacity", ungroupedBgOpacity], ["clockDateBgOpacity", clockDateBgOpacity], ["weatherBatBgOpacity", weatherBatBgOpacity], ["leftGroupBgOpacity", leftGroupBgOpacity], ["rightGroupBgOpacity", rightGroupBgOpacity], ["trayBgOpacity", trayBgOpacity], ["startMenuBgOpacity", startMenuBgOpacity], ["mediaBgOpacity", mediaBgOpacity], ["cavaBgOpacity", cavaBgOpacity], ["distroBgOpacity", distroBgOpacity], ["activeWindowBgOpacity", activeWindowBgOpacity], ["activeWindowMinWidth", activeWindowMinWidth], ["showClock", showClock], ["showDate", showDate], ["showWorkspaces", showWorkspaces], ["showCava", showCava], ["showWeather", showWeather], ["showBattery", showBattery], ["showMediaPlayer", showMediaPlayer], ["showIdleInhibitor", showIdleInhibitor], ["showUpdates", showUpdates], ["showPowerProfiles", showPowerProfiles], ["showOverview", showOverview], ["showWeb", showWeb], ["showNotifications", showNotifications], ["showWallpaper", showWallpaper], ["showTray", showTray], ["showBluetooth", showBluetooth], ["showDistro", showDistro], ["launcherSearchWidth", launcherSearchWidth], ["launcherIconSize", launcherIconSize], ["launcherTextFontSize", launcherTextFontSize], ["launcherFixedTileWidth", launcherFixedTileWidth], ["launcherFixedTileHeight", launcherFixedTileHeight], ["launcherFrameWidth", launcherFrameWidth], ["launcherFrameHeight", launcherFrameHeight], ["launcherFrameWidthVert", launcherFrameWidthVert], ["launcherFrameHeightVert", launcherFrameHeightVert], ["launcherBorderRadius", launcherBorderRadius], ["launcherBorderWidth", launcherBorderWidth], ["launcherSearchRadius", launcherSearchRadius], ["launcherListRadius", launcherListRadius], ["launcherInnerBorderWidth", launcherInnerBorderWidth], ["launcherInnerPadding", launcherInnerPadding], ["prodWidth", prodWidth], ["prodHeight", prodHeight], ["prodBorderRadius", prodBorderRadius], ["prodInnerRadius", prodInnerRadius], ["prodBorderWidth", prodBorderWidth], ["prodInnerPadding", prodInnerPadding], ["barAutoHide", barAutoHide], ["barAutoHideDelay", barAutoHideDelay], ["triLeftAutoHide", triLeftAutoHide], ["triLeftAutoHideDelay", triLeftAutoHideDelay], ["triCenterAutoHide", triCenterAutoHide], ["triCenterAutoHideDelay", triCenterAutoHideDelay], ["triRightAutoHide", triRightAutoHide], ["triRightAutoHideDelay", triRightAutoHideDelay], ["dockAutoHide", dockAutoHide], ["dockAutoHideDelay", dockAutoHideDelay], ["dockMargin", dockMargin], ["dockIconSize", dockIconSize], ["dockStartIconSize", dockStartIconSize], ["dockTrashIconSize", dockTrashIconSize], ["dockStartIconScale", dockStartIconScale], ["dockTrashIconScale", dockTrashIconScale], ["dockButtonSpacing", dockButtonSpacing], ["dockInnerPadding", dockInnerPadding], ["dockPadding", dockPadding], ["dockRadius", dockRadius], ["dockTopLeftRadius", dockTopLeftRadius], ["dockTopRightRadius", dockTopRightRadius], ["dockBottomLeftRadius", dockBottomLeftRadius], ["dockBottomRightRadius", dockBottomRightRadius], ["dockBorderWidth", dockBorderWidth], ["dockBorderAlpha", dockBorderAlpha], ["dockBorderColorVar", dockBorderColorVar], ["dockBackgroundStyle", dockBackgroundStyle], ["dockPosition", dockPosition], ["dockStartIcon", dockStartIcon], ["dockLayer", dockLayer], ["dockReserveSpace", dockReserveSpace], ["dockVisible", dockVisible], ["desktopIconSize", desktopIconSize], ["desktopLabelSize", desktopLabelSize], ["desktopLabelRadius", desktopLabelRadius], ["desktopVisible", desktopVisible], ["clockTextSize", clockTextSize], ["clockIconSize", clockIconSize], ["clockWorldCities", JSON.stringify(clockWorldCities)]];
    }

    // Serialize all persisted values into the QSettings backend.
    function _saveSettings() {
        _selfWrites++;
        var p = _persistPairs();
        for (var i = 0; i < p.length; i++) _settings.setValue(p[i][0], p[i][1])
    }

    // Change-detector: signature of current persisted state. The periodic save
    // only touches disk when this changes (no idle re-writes of identical bytes).
    // String-coercion is used (not JSON.stringify) so QML color values fold to a
    // stable "#hex" and list values (already JSON-encoded above) compare by value.
    function _persistSig() {
        var p = _persistPairs(), s = "";
        for (var i = 0; i < p.length; i++) s += p[i][0] + "\u0000" + p[i][1] + "\u0001"
        return s;
    }

    function _swapBarCornersVertical() {
        const tl = barTopLeftRadius, tr = barTopRightRadius;
        const bl = barBottomLeftRadius, br = barBottomRightRadius;
        barTopLeftRadius = bl;
        barTopRightRadius = br;
        barBottomLeftRadius = tl;
        barBottomRightRadius = tr;
        const ctl = triCenterTopLeftRadius, ctr = triCenterTopRightRadius;
        const cbl = triCenterBottomLeftRadius, cbr = triCenterBottomRightRadius;
        triCenterTopLeftRadius = cbl;
        triCenterTopRightRadius = cbr;
        triCenterBottomLeftRadius = ctl;
        triCenterBottomRightRadius = ctr;
        const ltr = triLeftTopRightRadius, lbr = triLeftBottomRightRadius;
        triLeftTopRightRadius = lbr;
        triLeftBottomRightRadius = ltr;
        const rtl = triRightTopLeftRadius, rbl = triRightBottomLeftRadius;
        triRightTopLeftRadius = rbl;
        triRightBottomLeftRadius = rtl;
    }

    // Resolve a matugen "$varname" → the live Theme.cXxx color.
    function _cavaThemeColor(varName) {
        switch (varName) {
        case "$source_color":
            return Theme.cSourceColor;
        case "$primary":
            return Theme.cPrimary;
        case "$on_primary":
            return Theme.cOnPrimary;
        case "$primary_container":
            return Theme.cPrimaryContainer;
        case "$on_primary_container":
            return Theme.cOnPrimaryContainer;
        case "$primary_fixed":
            return Theme.cPrimaryFixed;
        case "$primary_fixed_dim":
            return Theme.cPrimaryFixedDim;
        case "$inverse_primary":
            return Theme.cInversePrimary;
        case "$secondary":
            return Theme.cSecondary;
        case "$on_secondary":
            return Theme.cOnSecondary;
        case "$secondary_container":
            return Theme.cSecondaryContainer;
        case "$secondary_fixed_dim":
            return Theme.cPrimaryFixedDim;
        case "$tertiary":
            return Theme.cTertiary;
        case "$on_tertiary":
            return Theme.cOnSurf;
        case "$tertiary_container":
            return Theme.cTertiaryContainer;
        case "$tertiary_fixed_dim":
            return Theme.cTertiary;
        case "$background":
            return Theme.cBackground;
        case "$on_background":
            return Theme.cOnBackground;
        case "$surface":
            return Theme.cSurface;
        case "$surface_variant":
            return Theme.cSurfVariant;
        case "$surface_container":
            return Theme.cSurfMid;
        case "$surface_container_low":
            return Theme.cSurfLow;
        case "$surface_container_high":
            return Theme.cSurfHi;
        case "$on_surface":
            return Theme.cOnSurf;
        case "$on_surface_variant":
            return Theme.cOnSurfVar;
        case "$inverse_surface":
            return Theme.cInverseSurface;
        case "$outline":
            return Theme.cOutline;
        case "$outline_variant":
            return Theme.cOutVar;
        case "$error":
            return Theme.cErr;
        case "$scrim":
            return Theme.cScrim;
        case "$shadow":
            return Theme.cShadow;
        default:
            return Theme.cPrimary;
        }
    }

    // Resolve a wallust "$colorN" → the live Theme.cWcN color.
    function _wallustThemeColor(varName) {
        switch (varName) {
        case "$color0":
            return Theme.cWc0;
        case "$color1":
            return Theme.cWc1;
        case "$color2":
            return Theme.cWc2;
        case "$color3":
            return Theme.cWc3;
        case "$color4":
            return Theme.cWc4;
        case "$color5":
            return Theme.cWc5;
        case "$color6":
            return Theme.cWc6;
        case "$color7":
            return Theme.cWc7;
        case "$color8":
            return Theme.cWc8;
        case "$color9":
            return Theme.cWc9;
        case "$color10":
            return Theme.cWc10;
        case "$color11":
            return Theme.cWc11;
        case "$color12":
            return Theme.cWc12;
        case "$color13":
            return Theme.cWc13;
        case "$color14":
            return Theme.cWc14;
        case "$color15":
            return Theme.cWc15;
        default:
            return Theme.cWc7;
        }
    }

    // Resolve a pywal "$varname" → color from Theme.walColors map.
    function _cavaPywalColor(varName) {
        if (typeof Theme.walColors === "object" && Theme.walColors !== null) {
            const key = varName.replace(/^\$/, "");
            const val = Theme.walColors[key];
            if (val)
                return val;

        }
        return Theme.cPrimary;
    }

    // Shared bash helper — ensures [cc-cava-colors-v1] section and all 6 keys exist,
    // then overwrites them atomically.
    function _writeCavaColorConf() {
        if (!_cavaConfWriteReady)
            return ;

        const sMode = cavaStartMode;
        const eMode = cavaEndMode;
        const sVar = sMode === "pywal" ? cavaStartPywalVar : cavaStartVar;
        const eVar = eMode === "pywal" ? cavaEndPywalVar : cavaEndVar;
        const gMode = sMode;
        const gVar = sVar;
        // Atomic awk+printf rewrite so $-prefixed var names are never expanded by bash
        const f = "$HOME/.config/hyprcandy/hyprcandy-bar.conf";
        const sec = "cc-cava-colors-v1";
        const cmd = ["bash", "-c", `f="${f}"; sec="${sec}"; ` + `mkdir -p "$(dirname "$f")"; [ -f "$f" ] || touch "$f"; ` + `awk -v s="[$sec]" '/^\\[/{in_s=($0==s)} !in_s{print}' "$f" > "$f.tmp" && mv "$f.tmp" "$f"; ` + `printf '[%s]\\nstartMode=%s\\nstartVar=%s\\nendMode=%s\\nendVar=%s\\nglyphMode=%s\\nglyphVar=%s\\n' ` + `'${sec}' '${sMode}' '${sVar}' '${eMode}' '${eVar}' '${gMode}' '${gVar}' >> "$f"`];
        _cavaConfWriter.command = cmd;
        _cavaConfWriter.running = true;
    }

    function _saveLauncherConfig() {
        const state = {
            "searchWidthFraction": launcherSearchWidth,
            "iconSize": launcherIconSize,
            "textFontSize": launcherTextFontSize,
            "fixedTileWidth": launcherFixedTileWidth,
            "fixedTileHeight": launcherFixedTileHeight,
            "frameWidth": launcherFrameWidth,
            "frameHeight": launcherFrameHeight,
            "frameWidthVert": launcherFrameWidthVert,
            "frameHeightVert": launcherFrameHeightVert,
            "borderRadius": launcherBorderRadius,
            "borderWidth": launcherBorderWidth,
            "searchRadius": launcherSearchRadius,
            "listRadius": launcherListRadius,
            "innerBorderWidth": launcherInnerBorderWidth,
            "innerPadding": launcherInnerPadding
        };
        try {
            const path = Qt.resolvedUrl("file://" + HOME + "/.config/hyprcandy/launcher-config.state").toString().replace("file://", "");
            // Use a Process to write — Qt Quick Settings won't write arbitrary JSON
            _launcherConfigProc.command = ["bash", "-c", 'mkdir -p "$HOME/.config/hyprcandy" && ' + 'echo \'' + JSON.stringify(state) + '\' > "$HOME/.config/hyprcandy/launcher-config.state"'];
            _launcherConfigProc.running = true;
        } catch (e) {
            console.error("Failed to save launcher config:", e);
        }
    }

    // ── Set application identifiers for Settings ───────────────────────────
    Component.onCompleted: {
        Qt.application.name = "hyprcandy-bar";
        Qt.application.organization = "hyprcandy";
        Qt.application.organizationDomain = "hyprcandy.local";
        // Load persisted values after properties are initialized
        _loadSettings();
        // Baseline the change-detector so the periodic save doesn't rewrite the
        // just-loaded state (and never writes identical bytes back).
        _lastSig = _persistSig();
        _lastBarPosition = barPosition;
        _cornerSwapReady = true;
    }
    // Persist on graceful quit / hot-reload teardown, closing the <5s window
    // between a change and the next periodic flush.
    Component.onDestruction: _saveSettings()
    onBarPositionChanged: {
        if (!_cornerSwapReady)
            return ;

        const prev = _lastBarPosition;
        if ((prev === "top" && barPosition === "bottom") || (prev === "bottom" && barPosition === "top")) {
            _swapBarCornersVertical();
            const mt = outerMarginTop, mb = outerMarginBottom;
            outerMarginTop = mb;
            outerMarginBottom = mt;
            const fmt = fixedMarginTop, fmb = fixedMarginBottom;
            fixedMarginTop = fmb;
            fixedMarginBottom = fmt;
        }
        _lastBarPosition = barPosition;
    }
    // Watchers — fire _writeCavaColorConf whenever any relevant property changes
    onCavaStartModeChanged: Qt.callLater(_writeCavaColorConf)
    onCavaEndModeChanged: Qt.callLater(_writeCavaColorConf)
    onCavaStartVarChanged: Qt.callLater(_writeCavaColorConf)
    onCavaEndVarChanged: Qt.callLater(_writeCavaColorConf)
    onCavaStartPywalVarChanged: Qt.callLater(_writeCavaColorConf)
    onCavaEndPywalVarChanged: Qt.callLater(_writeCavaColorConf)
}
