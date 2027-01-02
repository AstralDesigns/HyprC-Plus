pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts
import QtQuick.Controls
import QtQuick.Shapes
import Quickshell
import Quickshell.Wayland
import Quickshell.Hyprland
import Quickshell.Io
import "."
import "modules" as Modules

PanelWindow {
    id: bar

    // ── Position helpers ────────────────────────────────────────────────────
    readonly property bool _isHorizontal: Config.barPosition === "top" || Config.barPosition === "bottom"
    readonly property bool _isTop:        Config.barPosition === "top"
    readonly property bool _isBottom:     Config.barPosition === "bottom"
    readonly property bool _isLeft:       Config.barPosition === "left"
    readonly property bool _isRight:      Config.barPosition === "right"

    readonly property bool _shellMode:   Config.barMode === "shell" || Config.barMode === "fixed"
    readonly property bool _fixedMode:   Config.barMode === "fixed"

    // Fullscreen step-aside: while a fullscreen window owns the focused workspace the
    // shell hides and the app gets the screen. It began as a fused-only fix — that
    // family lifts to Overlay, which sits above fullscreen, and there is no layer both
    // above the launcher and below it — but bar, shell, island and tri want the same
    // behaviour, so the gate is the fullscreen window alone, not the mode. The hide is
    // driven by _fsHidden: folded into updateBarVisibility() (the authoritative
    // imperative path) AND the root `visible` binding, so it holds both before and after
    // that function first clobbers the binding. _fullscreen is what the auto-hide
    // hotspots and hide timers consult, so nothing arms or re-hides over a fullscreen app.
    readonly property bool _fullscreen: FusedPopups.fullscreen
    // A dedicated flag (not a _manualHidden toggle) so it never fights the user's own
    // hide; it re-runs updateBarVisibility() whenever it flips.
    readonly property bool _fsHidden: _fullscreen
    on_FsHiddenChanged: updateBarVisibility()
    // Shell mode: the edge that actually houses the modules (top or bottom,
    // matching Config.barPosition) is sized to fit the module strip — i.e.
    // barHeight, floored at moduleHeight in case barHeight was set too small
    // — instead of the decorative shellArmThickness used by the other 3
    // edges. Shared by shellFrame (Canvas below) and barBg so they can never
    // disagree on how thick the active edge is.
    readonly property real _shellActiveThickness: Math.max(Config.barHeight, Config.moduleHeight)

    // Per-edge insets for the hollow — single source of truth shared by the
    // shellFrame Canvas (visuals) and the shellMask Region (click-through).
    readonly property real _shellLeftT:   Config.shellArmThickness
    readonly property real _shellRightT:  Config.shellArmThickness
    readonly property real _shellTopT:    Config.shellArmThickness
    readonly property real _shellBottomT: Config.shellArmThickness

    readonly property HyprlandMonitor _monitor: Hyprland.monitorFor(bar.screen)

    // Shell mode: the PanelWindow spans the full monitor so the shell frame
    // Canvas (below) can paint all 4 arms; the module strip (barBg) sits
    // flush inside whichever arm is active.
    anchors {
        top:    _shellMode || _isTop    || (_isLeft || _isRight)
        bottom: _shellMode || _isBottom || (_isLeft || _isRight)
        left:   _shellMode || _isLeft   || (_isTop  || _isBottom)
        right:  _shellMode || _isRight  || (_isTop  || _isBottom)
    }
    margins {
        top:    _shellMode ? 0 : (_isTop    ? Config.outerMarginTop    : 0)
        bottom: _shellMode ? 0 : (_isBottom ? Config.outerMarginBottom : 0)
        left:   _shellMode ? 0 : (_isLeft   ? Config.outerMarginTop    : (_isHorizontal ? Config.outerMarginSide : 0))
        right:  _shellMode ? 0 : (_isRight  ? Config.outerMarginBottom : (_isHorizontal ? Config.outerMarginSide : 0))
    }

    implicitWidth:  _shellMode ? 0 : (_isHorizontal ? 0 : Config.barHeight)
    implicitHeight: _shellMode ? 0 : (_isHorizontal ? Config.barHeight : 0)

    readonly property int _screenIndex: {
        for (let i = 0; i < Quickshell.screens.length; i++) {
            if (Quickshell.screens[i] === bar.screen || (bar.screen && Quickshell.screens[i].name === bar.screen.name))
                return i
        }
        return 0
    }
    readonly property bool _barMonitorActive: {
        if (Quickshell.screens.length <= 1) return true
        const list = Config.barMonitors || [0]
        return list.indexOf(_screenIndex) !== -1 || (bar.screen && list.indexOf(bar.screen.name) !== -1)
    }
    visible: _barMonitorActive && !_fsHidden

    exclusionMode: _shellMode ? ExclusionMode.Ignore : ExclusionMode.Auto
    exclusiveZone: _shellMode
                   ? -1
                   : Config.barHeight + (_isTop ? Config.outerMarginBottom : _isBottom ? Config.outerMarginTop : 0)
    WlrLayershell.layer: (Config.barMode === "fixed" && Config.fixedFusedPanels) ? FusedPopups.surfaceLayer : WlrLayer.Top
    WlrLayershell.exclusionMode: _shellMode ? ExclusionMode.Ignore : ExclusionMode.Auto

    // Reserve the island's full height only while it is actually shown:
    // shellCenter stays .visible while auto-hidden (opacity-0 fade), so keying
    // on .visible alone kept a barHeight-tall exclusive zone reserved even
    // when only the thin hotspot was active. _shown tracks the ah state.
    readonly property real _shellActiveResHeight: _fixedMode
        ? (((fixedLeft.visible && fixedLeft._shown) || (shellCenter.visible && shellCenter._shown) || (fixedRight.visible && fixedRight._shown))
            ? (Config.shellArmThickness + Config.moduleHeight + Config.barPad + Config.fixedMarginBottom)
            : Config.shellArmThickness)
        : ((shellCenter.visible && shellCenter._shown)
            ? (Config.barHeight + Config.outerMarginBottom)
            : Config.shellArmThickness)
    readonly property real _shellActiveResHeightBot: _fixedMode
        ? (((fixedLeft.visible && fixedLeft._shown) || (shellCenter.visible && shellCenter._shown) || (fixedRight.visible && fixedRight._shown))
            ? (Config.shellArmThickness + Config.moduleHeight + Config.barPad + Config.fixedMarginTop)
            : Config.shellArmThickness)
        : ((shellCenter.visible && shellCenter._shown)
            ? (Config.barHeight + Config.outerMarginTop)
            : Config.shellArmThickness)

    // Shell mode edge reservations (provides Hyprland exclusive zones & reserved area for all 4 shell arms)
    PanelWindow {
        id: shellResTop
        visible: bar.visible && bar._shellMode && bar._shellTopT > 0
        screen: bar.screen
        WlrLayershell.layer: WlrLayer.Bottom
        WlrLayershell.namespace: "quickshell:shell-res-top"
        exclusionMode: ExclusionMode.Normal
        exclusiveZone: bar._isTop ? bar._shellActiveResHeight : Config.shellArmThickness
        color: "transparent"
        mask: Region {}
        anchors { top: true; left: true; right: true }
        implicitHeight: bar._isTop ? bar._shellActiveResHeight : Config.shellArmThickness
    }
    PanelWindow {
        id: shellResBottom
        visible: bar.visible && bar._shellMode && bar._shellBottomT > 0
        screen: bar.screen
        WlrLayershell.layer: WlrLayer.Bottom
        WlrLayershell.namespace: "quickshell:shell-res-bottom"
        exclusionMode: ExclusionMode.Normal
        exclusiveZone: bar._isBottom ? bar._shellActiveResHeightBot : Config.shellArmThickness
        color: "transparent"
        mask: Region {}
        anchors { bottom: true; left: true; right: true }
        implicitHeight: bar._isBottom ? bar._shellActiveResHeightBot : Config.shellArmThickness
    }
    PanelWindow {
        id: shellResLeft
        visible: bar.visible && bar._shellMode && bar._shellLeftT > 0
        screen: bar.screen
        WlrLayershell.layer: WlrLayer.Bottom
        WlrLayershell.namespace: "quickshell:shell-res-left"
        exclusionMode: ExclusionMode.Normal
        exclusiveZone: bar._shellLeftT
        color: "transparent"
        mask: Region {}
        anchors { left: true; top: true; bottom: true }
        implicitWidth: bar._shellLeftT
    }
    PanelWindow {
        id: shellResRight
        visible: bar.visible && bar._shellMode && bar._shellRightT > 0
        screen: bar.screen
        WlrLayershell.layer: WlrLayer.Bottom
        WlrLayershell.namespace: "quickshell:shell-res-right"
        exclusionMode: ExclusionMode.Normal
        exclusiveZone: bar._shellRightT
        color: "transparent"
        mask: Region {}
        anchors { right: true; top: true; bottom: true }
        implicitWidth: bar._shellRightT
    }

    // ── Shell mode Left Island (WlrLayer.Top) ────────────────────────────────
    // In shell mode triLeft/triRight live here on WlrLayer.Top instead of
    // inside the Bottom-layer bar PanelWindow, so they appear above all other
    // surfaces and popups can open over app windows without z-fighting.
    PanelWindow {
        id: shellLeftPW
        visible: bar.visible && Config.barMode === "shell" && bar._isHorizontal
                 && (!bar._triLeftAhHidden || bar._triLeftPinned)
        screen: bar.screen
        WlrLayershell.layer:          WlrLayer.Top
        WlrLayershell.namespace:       "quickshell"
        WlrLayershell.exclusionMode:   ExclusionMode.Ignore
        exclusionMode:                 ExclusionMode.Ignore
        exclusiveZone:                 0
        color:                   "transparent"

        anchors { top: bar._isTop; bottom: bar._isBottom; left: true }
        margins {
            top:  bar._isTop    ? (Config.shellArmThickness + Config.outerMarginTop)    : 0
            bottom: bar._isBottom ? (Config.shellArmThickness + Config.outerMarginBottom) : 0
            left: Config.shellArmThickness + Config.shellModuleSideMargin
        }
        implicitHeight: Config.barHeight
        implicitWidth:  shellLeftIslandRow.implicitWidth
                        + Config.barPad * 2

        HoverHandler {
            id: shellLeftHover
            // Opacity-0 island windows still take hover; gate so only the
            // thin hotspot strip can reveal while auto-hidden.
            enabled: !bar._triLeftAhHidden
            onHoveredChanged: {
                if (!bar._triLeftAhEnabled) return
                if (hovered) {
                    triLeftHideTimer.stop()
                    if (bar._triLeftAhHidden) bar._triLeftAhHidden = false
                } else {
                    if (!bar._triLeftPinned) triLeftHideTimer.restart()
                }
            }
        }

        // Right-click on empty island surface → bar menu. This is its own
        // Top-layer surface, so translate the click to screen coords (the
        // bar window spans the monitor in shell mode, where these islands
        // live) via the anchor/margin math.
        MouseArea {
            anchors.fill: parent
            z: -1
            acceptedButtons: Qt.RightButton
            onClicked: function(mouse) {
                const rx = shellLeftPW.margins.left
                const ry = bar._isBottom ? (bar.screen.height - shellLeftPW.margins.bottom - shellLeftPW.height)
                                         : shellLeftPW.margins.top
                bar._openBarMenu(rx + mouse.x, ry + mouse.y, rx, ry,
                                 shellLeftPW.width, shellLeftPW.height)
            }
        }

        // ── Animate in/out like tri left: opacity + slide from left edge ───────
        readonly property bool _shown: !bar._triLeftAhHidden || bar._triLeftPinned

        Rectangle {
            anchors.fill: parent
            topLeftRadius:     Config.barTopLeftRadius
            topRightRadius:    Config.triLeftTopRightRadius
            bottomLeftRadius:  Config.barBottomLeftRadius
            bottomRightRadius: Config.triLeftBottomRightRadius
            color:         Theme.blurBackground
            border.width:  Config.barBorderWidth
            border.color:  Qt.rgba(Config.barBorderColor.r,
                                   Config.barBorderColor.g,
                                   Config.barBorderColor.b,
                                   Config.barBorderAlpha)
            Behavior on color { ColorAnimation { duration: Config.hoverDuration } }

            opacity: shellLeftPW._shown ? 1.0 : 0.0
            Behavior on opacity { NumberAnimation { duration: 200; easing.type: Easing.OutCubic } }
            transform: Translate {
                x: shellLeftPW._shown ? 0 : -10
                Behavior on x { NumberAnimation { duration: 200; easing.type: Easing.OutCubic } }
            }

            Rectangle {
                anchors {
                    fill: parent
                    // Sit inside the parent's border ring so the border stays
                    // visible over the gradient fill — gradient mode keeps the
                    // user's border width + alpha just like glass.
                    margins: parent.border.width
                }
                topLeftRadius:     parent.topLeftRadius
                topRightRadius:    parent.topRightRadius
                bottomLeftRadius:  parent.bottomLeftRadius
                bottomRightRadius: parent.bottomRightRadius
                visible: Config.barRectBgStyle === "gradient"
                opacity: 1.0
                gradient: Gradient {
                    orientation: Gradient.Vertical
                    GradientStop { position: 0.0; color: Theme.cScrim }
                    GradientStop { position: 0.5; color: Theme.cInversePrimary }
                    GradientStop { position: 1.0; color: Theme.cScrim }
                }
            }

            Row {
                id: shellLeftIslandRow
                anchors {
                    left:           parent.left
                    leftMargin:     Config.barPad
                    verticalCenter: parent.verticalCenter
                }
                spacing: Config.islandSpacing

                Island { bgType: "workspace"; visible_: Config.showWorkspaces; Modules.Workspaces {} }
                Island {
                    bgType: "mediadisc"
                    visible_: Config.showMediaPlayer
                    Modules.MediaDisc {}
                }
                Island {
                    bgType: "media"
                    visible_: Config.showMediaPlayer
                    Modules.MediaPlayer {}
                }
                Island {
                    bgType: "leftgroup"
                    visible_: Config.showNotifications || Config.showWallpaper || Config.showOverview || Config.showWeb
                    Modules.Notifications { visible: Config.showNotifications }
                    Modules.WallpaperBtn  { visible: Config.showWallpaper }
                    Modules.OverviewBtn   { visible: Config.showOverview }
                    Modules.WebBtn        { visible: Config.showWeb }
                }
            }
        }
    }

    // ── Shell mode Right Island (WlrLayer.Top) ───────────────────────────────
    PanelWindow {
        id: shellRightPW
        visible: bar.visible && Config.barMode === "shell" && bar._isHorizontal
                 && (!bar._triRightAhHidden || bar._triRightPinned)
        screen: bar.screen
        WlrLayershell.layer:          WlrLayer.Top
        WlrLayershell.namespace:       "quickshell"
        WlrLayershell.exclusionMode:   ExclusionMode.Ignore
        exclusionMode:                 ExclusionMode.Ignore
        exclusiveZone:                 0
        color:                   "transparent"

        anchors { top: bar._isTop; bottom: bar._isBottom; right: true }
        margins {
            top:    bar._isTop    ? (Config.shellArmThickness + Config.outerMarginTop)    : 0
            bottom: bar._isBottom ? (Config.shellArmThickness + Config.outerMarginBottom) : 0
            right:  Config.shellArmThickness + Config.shellModuleSideMargin
        }
        implicitHeight: Config.barHeight
        implicitWidth:  shellRightIslandRow.implicitWidth
                        + Config.barPad * 2

        HoverHandler {
            id: shellRightHover
            // Opacity-0 island windows still take hover; gate so only the
            // thin hotspot strip can reveal while auto-hidden.
            enabled: !bar._triRightAhHidden
            onHoveredChanged: {
                if (!bar._triRightAhEnabled) return
                if (hovered) {
                    triRightHideTimer.stop()
                    if (bar._triRightAhHidden) bar._triRightAhHidden = false
                } else {
                    if (!bar._triRightPinned) triRightHideTimer.restart()
                }
            }
        }

        // Right-click on empty island surface → bar menu (screen coords via
        // the anchor/margin math; right-anchored window origin).
        MouseArea {
            anchors.fill: parent
            z: -1
            acceptedButtons: Qt.RightButton
            onClicked: function(mouse) {
                const rx = bar.screen.width - shellRightPW.margins.right - shellRightPW.width
                const ry = bar._isBottom ? (bar.screen.height - shellRightPW.margins.bottom - shellRightPW.height)
                                         : shellRightPW.margins.top
                bar._openBarMenu(rx + mouse.x, ry + mouse.y, rx, ry,
                                 shellRightPW.width, shellRightPW.height)
            }
        }

        // ── Animate in/out like tri right: opacity + slide from right edge ──────
        readonly property bool _shown: !bar._triRightAhHidden || bar._triRightPinned

        Rectangle {
            anchors.fill: parent
            topLeftRadius:     Config.triRightTopLeftRadius
            topRightRadius:    Config.barTopRightRadius
            bottomLeftRadius:  Config.triRightBottomLeftRadius
            bottomRightRadius: Config.barBottomRightRadius
            color:         Theme.blurBackground
            border.width:  Config.barBorderWidth
            border.color:  Qt.rgba(Config.barBorderColor.r,
                                   Config.barBorderColor.g,
                                   Config.barBorderColor.b,
                                   Config.barBorderAlpha)
            Behavior on color { ColorAnimation { duration: Config.hoverDuration } }

            opacity: shellRightPW._shown ? 1.0 : 0.0
            Behavior on opacity { NumberAnimation { duration: 200; easing.type: Easing.OutCubic } }
            transform: Translate {
                x: shellRightPW._shown ? 0 : 10
                Behavior on x { NumberAnimation { duration: 200; easing.type: Easing.OutCubic } }
            }

            Rectangle {
                anchors {
                    fill: parent
                    // Sit inside the parent's border ring so the border stays
                    // visible over the gradient fill — gradient mode keeps the
                    // user's border width + alpha just like glass.
                    margins: parent.border.width
                }
                topLeftRadius:     parent.topLeftRadius
                topRightRadius:    parent.topRightRadius
                bottomLeftRadius:  parent.bottomLeftRadius
                bottomRightRadius: parent.bottomRightRadius
                visible: Config.barRectBgStyle === "gradient"
                opacity: 1.0
                gradient: Gradient {
                    orientation: Gradient.Vertical
                    GradientStop { position: 0.0; color: Theme.cScrim }
                    GradientStop { position: 0.5; color: Theme.cInversePrimary }
                    GradientStop { position: 1.0; color: Theme.cScrim }
                }
            }

            Row {
                id: shellRightIslandRow
                anchors {
                    right:          parent.right
                    rightMargin:    Config.barPad
                    verticalCenter: parent.verticalCenter
                }
                spacing: Config.islandSpacing
                layoutDirection: Qt.RightToLeft

                Island { bgType: "startmenu"; Modules.StartMenu {} }
                Island {
                    bgType: "weatherbat"
                    visible_: Config.showBattery || Config.showWeather
                    Modules.Weather { visible: Config.showWeather }
                    Modules.Battery { visible: Config.showBattery }
                }
                Island {
                    bgType: "rightgroup"
                    visible_: Config.showUpdates || Config.showPowerProfiles || Config.showIdleInhibitor || Config.showTray
                    Modules.Updates       { visible: Config.showUpdates }
                    Modules.IdleInhibitor { visible: Config.showIdleInhibitor }
                    Modules.PowerProfiles { visible: Config.showPowerProfiles }
                    Modules.SystemTray { visible: Config.showTray; rootWindow: shellRightPW }
                }
                Island { bgType: "activewindow"; visible_: Config.showWindow; Modules.ActiveWindow {} }
            }
        }
    }


    // Shell mode spans the whole monitor, but only the arms and active modules should actually
    // be "there" as far as other layer-shell surfaces / windows / input are concerned.
    mask: bar._shellMode ? shellMask : null
    Region {
        id: shellMask
        x: 0
        y: 0
        width:  bar.width
        height: bar.height

        // Hollow cutout — area inside the 4 shell arms
        Region {
            x:      bar._shellLeftT
            y:      bar._shellTopT
            width:  bar.width  - bar._shellLeftT - bar._shellRightT
            height: bar.height - bar._shellTopT  - bar._shellBottomT
            intersection: Intersection.Subtract
        }

        // Add back input region for Shell Center Protrusion when visible.
        // shellCenter.x/y are relative to barLayout (which sits inside barBg),
        // so we must add barBg's own position within the bar PanelWindow to get
        // window-root coordinates — critical for bottom-positioned shell mode
        // where barBg.y = bar.height - _shellActiveThickness (not 0).
        // (Note: shellLeftPW and shellRightPW live on their own WlrLayer.Top
        // PanelWindows, so their input regions are handled by their own surfaces).
        Region {
            x:      barBg.x + shellCenter.x
            y:      barBg.y + shellCenter.y
            width:  shellCenter.visible ? shellCenter.width : 0
            height: shellCenter.visible ? shellCenter.height : 0
        }
        Region {
            x:      barBg.x + fixedLeft.x
            y:      barBg.y + fixedLeft.y
            width:  (bar._fixedMode && fixedLeft.visible) ? fixedLeft.width : 0
            height: (bar._fixedMode && fixedLeft.visible) ? fixedLeft.height : 0
        }
        Region {
            x:      barBg.x + fixedRight.x
            y:      barBg.y + fixedRight.y
            width:  (bar._fixedMode && fixedRight.visible) ? fixedRight.width : 0
            height: (bar._fixedMode && fixedRight.visible) ? fixedRight.height : 0
        }
    }

    // ── Auto-hide — reads ~/.config/hyprcandy/hyprcandy-bar.conf ───────────
    //
    // When [bar] autohide=true:
    //   • A HoverHandler on this PanelWindow tracks pointer presence.
    //   • While the pointer is ON the bar the hide timer is stopped/reset.
    //   • When the pointer LEAVES the hide timer starts; on expiry the bar
    //     hides (visible = false) and the thin hotspot PanelWindow appears.
    //   • The hotspot is a 2 px strip at the same edge, WlrLayer.Top,
    //     exclusiveZone -1 (no screen reservation). Its HoverHandler fires
    //     on pointer entry and restores the bar.
    //   • Fullscreen guard: if the focused window on this monitor is
    //     fullscreen the bar stays hidden and the hotspot stays invisible
    //     too (nothing should pull focus away from a fullscreen app).

    // ── Bar auto-hide — driven directly by Config.barAutoHide ─────────────
    //  Config.qml is the source of truth.  The CC writes Config.barAutoHide
    //  and Config.barAutoHideDelay; no file-watching or bash processes needed.
    //  Config._settings persists the values across Quickshell restarts.
    property bool _ahEnabled:  false
    property int  _ahDelaySec: 5
    property bool _ahHidden:   false

    // Guard: bar stays visible while any panel is open.
    readonly property bool anyPanelOpen: ControlCenterState.visible
                                       || NotificationsState.historyVisible
                                       || StartMenuState.menuVisible
                                       || SysTrayPopupState.visible
                                       || UpdatesPopupState.visible
                                       || ClockPopupState.visible
                                       || WeatherPopupState.visible
                                       || SystemMonitorPopupState.visible
                                       || CalendarPopupState.visible
                                       || WorkspacesPopupState.visible
                                       || MediaPlayerPopupState.visible
                                       || bar._barMenuVisible

    // Tri AH: only pin the segment that owns the open popup. CC pins all three.
    readonly property bool _triLeftPinned: NotificationsState.historyVisible
                                         || WorkspacesPopupState.visible
                                         || MediaPlayerPopupState.visible
    readonly property bool _triRightPinned: StartMenuState.menuVisible
                                          || SysTrayPopupState.visible
                                          || UpdatesPopupState.visible
                                          || WeatherPopupState.visible
                                          || SystemMonitorPopupState.visible
    readonly property bool _triCenterPinned: ControlCenterState.visible
                                           || ClockPopupState.visible
                                           || CalendarPopupState.visible

    function _syncTriAhPins() {
        if (bar._triLeftPinned) {
            triLeftHideTimer.stop()
        } else if (bar._triLeftAhEnabled && !bar._triLeftAhHidden && !triLeftHover.hovered) {
            triLeftHideTimer.restart()
        }
        if (bar._triCenterPinned) {
            triCenterHideTimer.stop()
        } else if (bar._triCenterAhEnabled && !bar._triCenterAhHidden && !triCenterHover.hovered) {
            triCenterHideTimer.restart()
        }
        if (bar._triRightPinned) {
            triRightHideTimer.stop()
        } else if (bar._triRightAhEnabled && !bar._triRightAhHidden && !triRightHover.hovered) {
            triRightHideTimer.restart()
        }
        updateBarVisibility()
    }

    on_TriLeftPinnedChanged:   _syncTriAhPins()
    on_TriRightPinnedChanged:  _syncTriAhPins()
    on_TriCenterPinnedChanged: _syncTriAhPins()

    onAnyPanelOpenChanged: {
        if (bar._ahEnabled) {
            if (bar.anyPanelOpen) {
                _ahHideTimer.stop()
                if (bar._ahHidden) { bar._ahHidden = false; bar.visible = !bar._altHidden && !bar._manualHidden && !bar._fsHidden }
            } else {
                _ahHideTimer.restart()
            }
        }
        // Shell module AH: pin modules while any panel is open
        if (bar._shellModAhEnabled) {
            if (bar.anyPanelOpen) {
                _shellModHideTimer.stop()
                if (bar._shellModHidden) bar._shellModHidden = false
            } else {
                _shellModHideTimer.restart()
            }
        }
        _syncTriAhPins()
    }

    // Sync from Config on startup and react to live changes from CC
    Connections {
        target: Config
        function onBarModeChanged() {
            bar._ahEnabled = Config.barAutoHide && Config.barMode !== "tri" && !bar._shellMode
            if (!bar._ahEnabled) {
                _ahHideTimer.stop()
                if (bar._ahHidden) { bar._ahHidden = false }
            } else {
                if (!bar._ahHidden && !bar.anyPanelOpen) _ahHideTimer.restart()
            }
            // Shell module AH: only active in shell mode
            bar._shellModAhEnabled = Config.shellModuleAutoHide && Config.barMode === "shell"
            if (!bar._shellModAhEnabled) {
                _shellModHideTimer.stop()
                bar._shellModHidden = false
            } else {
                if (!bar._shellModHidden && !bar.anyPanelOpen) _shellModHideTimer.restart()
            }
            // Force-refresh the shell-mode vertical-position bindings on every
            // re-entry into shell mode. These two are plain arithmetic bindings
            // ("y: cond ? 0 : (parent.height - height)"), not anchors — after a
            // shell → bar/island/tri → shell round-trip they can be left stuck
            // on a stale evaluation (the actual bug this call works around).
            // Re-installing the binding via Qt.binding() guarantees a clean
            // re-evaluation against the current bar._isTop/_isBottom instead of
            // whatever the binding happened to freeze on.
            if (bar._shellMode) {
                barBg.y = Qt.binding(function() {
                    return barBg._shellHorizontal ? (bar._isBottom ? (barBg.parent.height - barBg.height) : 0) : 0
                })
                shellCenter.y = Qt.binding(function() {
                    // Must mirror the declarative binding at shellCenter (arm-hug
                    // geometry): offset off the active edge by Shell Pad so the
                    // island stays flush with the arm's inner border in top and
                    // bottom positions after a mode round-trip.
                    return bar._isTop ? Config.shellArmThickness
                                      : (shellCenter.parent.height - shellCenter.height - Config.shellArmThickness)
                })
                fixedLeft.y = Qt.binding(function() {
                    return bar._isTop ? Config.shellArmThickness
                                      : (fixedLeft.parent.height - fixedLeft.height - Config.shellArmThickness)
                })
                fixedRight.y = Qt.binding(function() {
                    return bar._isTop ? Config.shellArmThickness
                                      : (fixedRight.parent.height - fixedRight.height - Config.shellArmThickness)
                })
            }
            updateBarVisibility()
        }
        function onBarAutoHideChanged() {
            bar._ahEnabled = Config.barAutoHide && Config.barMode !== "tri" && !bar._shellMode
            if (bar._ahEnabled) {
                if (!bar._ahHidden && !bar.anyPanelOpen) _ahHideTimer.restart()
            } else {
                _ahHideTimer.stop()
                if (bar._ahHidden) { bar._ahHidden = false }
            }
            updateBarVisibility()
        }
        function onBarAutoHideDelayChanged() {
            bar._ahDelaySec = Config.barAutoHideDelay
        }
        function onShellModuleAutoHideChanged() {
            bar._shellModAhEnabled = Config.shellModuleAutoHide && Config.barMode === "shell"
            if (bar._shellModAhEnabled) {
                if (!bar._shellModHidden && !bar.anyPanelOpen) _shellModHideTimer.restart()
            } else {
                _shellModHideTimer.stop()
                bar._shellModHidden = false
            }
        }
        function onShellModuleAutoHideDelayChanged() {
            bar._shellModDelaySec = Config.shellModuleAutoHideDelay
        }
    }
    Component.onCompleted: {
        bar._ahEnabled  = Config.barAutoHide && Config.barMode !== "tri" && !bar._shellMode
        bar._ahDelaySec = Config.barAutoHideDelay
        if (bar._ahEnabled) _ahHideTimer.restart()
        bar._shellModAhEnabled = Config.shellModuleAutoHide && Config.barMode === "shell"
        bar._shellModDelaySec  = Config.shellModuleAutoHideDelay
        if (bar._shellModAhEnabled) _shellModHideTimer.restart()
        barStateTimer.start()
        updateBarVisibility()
    }

    on_AhHiddenChanged: updateBarVisibility()

    // ── Bar exit-animation delay timer ───────────────────────────────────
    // The bar surface is kept alive for 230ms after _ahHidden goes true so the
    // fade+slide exit animation can finish before the surface is destroyed.
    Timer {
        id: _ahAnimExitTimer
        interval: 230; repeat: false
        onTriggered: { if (bar._ahHidden) bar.visible = false }
    }

    // ALT+1 (bar.sh → toggleVisibility) user intent flag: hides the bar AND
    // its hotspots completely — without it, auto-hide timers re-reveal the
    // surface (updateBarVisibility) or re-arm the hotspot edge.
    property bool _altHidden: false
    on_AltHiddenChanged: updateBarVisibility()

    // One-shot manual hide ("Hide bar" row in the right-click menu): unmaps
    // the surface but keeps the shell loaded so the edge hotspot can reveal
    // it again — no re-hide timer (dock _manualHidden parity). Unlike
    // _altHidden this leaves the hotspot armed.
    property bool _manualHidden: false
    on_ManualHiddenChanged: updateBarVisibility()

    function updateBarVisibility() {
        if (Config.barMode === "tri") {
            const leftVisible   = !Config.triLeftAutoHide   || !_triLeftAhHidden   || _triLeftPinned
            const centerVisible = !Config.triCenterAutoHide || !_triCenterAhHidden || _triCenterPinned
            const rightVisible  = !Config.triRightAutoHide  || !_triRightAhHidden  || _triRightPinned
            // Tri hotspots live in their own Top-layer windows, so the bar
            // surface may stay hidden while islands are auto-hidden — the
            // hotspots reveal it again (previously bar.visible=false here
            // also killed every hotspot, making the bar unreachable without
            // ALT+1 once all three islands hid).
            bar.visible = !bar._altHidden && !bar._manualHidden && !bar._fsHidden && (leftVisible || centerVisible || rightVisible)
        } else if (bar._shellMode) {
            bar.visible = !bar._altHidden && !bar._manualHidden && !bar._fsHidden
        } else {
            if (!bar._ahHidden) {
                // Showing: make visible immediately so animation can play
                bar.visible = !bar._altHidden && !bar._manualHidden && !bar._fsHidden
            } else {
                // Hiding: keep visible during exit animation, destroy after
                _ahAnimExitTimer.restart()
            }
        }
    }

    // ── Tri, Shell & Fixed Left Auto-Hide ──
    property bool _triLeftAhEnabled: Config.triLeftAutoHide && (Config.barMode === "tri" || bar._shellMode)
    property int  _triLeftAhDelaySec: Config.triLeftAutoHideDelay
    property bool _triLeftAhHidden: false

    on_TriLeftAhHiddenChanged: {
        updateBarVisibility()
        if (bar._shellMode) {
            shellFrame.requestPaint()
            Qt.callLater(shellFrame.requestPaint)
        }
    }

    on_TriLeftAhEnabledChanged: {
        if (_triLeftAhEnabled) {
            if (!_triLeftAhHidden && !bar._triLeftPinned) triLeftHideTimer.restart()
        } else {
            triLeftHideTimer.stop()
            _triLeftAhHidden = false
        }
    }
    on_TriLeftAhDelaySecChanged: {
        if (_triLeftAhEnabled && !_triLeftAhHidden && !bar._triLeftPinned) triLeftHideTimer.restart()
    }

    Timer {
        id: triLeftHideTimer
        interval: bar._triLeftAhDelaySec * 1000
        repeat: false
        onTriggered: {
            if (bar._fullscreen) return
            bar._triLeftAhHidden = true
        }
    }

    // ── Tri, Shell & Fixed Center Auto-Hide ──
    property bool _triCenterAhEnabled: Config.triCenterAutoHide && (Config.barMode === "tri" || bar._shellMode)
    property int  _triCenterAhDelaySec: Config.triCenterAutoHideDelay
    property bool _triCenterAhHidden: false

    on_TriCenterAhHiddenChanged: {
        updateBarVisibility()
        if (bar._shellMode) {
            shellFrame.requestPaint()
            Qt.callLater(shellFrame.requestPaint)
        }
    }

    on_TriCenterAhEnabledChanged: {
        if (_triCenterAhEnabled) {
            if (!_triCenterAhHidden && !bar._triCenterPinned) triCenterHideTimer.restart()
        } else {
            triCenterHideTimer.stop()
            _triCenterAhHidden = false
        }
    }
    on_TriCenterAhDelaySecChanged: {
        if (_triCenterAhEnabled && !_triCenterAhHidden && !bar._triCenterPinned) triCenterHideTimer.restart()
    }

    Timer {
        id: triCenterHideTimer
        interval: bar._triCenterAhDelaySec * 1000
        repeat: false
        onTriggered: {
            if (bar._fullscreen) return
            bar._triCenterAhHidden = true
        }
    }

    // ── Tri, Shell & Fixed Right Auto-Hide ──
    property bool _triRightAhEnabled: Config.triRightAutoHide && (Config.barMode === "tri" || bar._shellMode)
    property int  _triRightAhDelaySec: Config.triRightAutoHideDelay
    property bool _triRightAhHidden: false

    on_TriRightAhHiddenChanged: {
        updateBarVisibility()
        if (bar._shellMode) {
            shellFrame.requestPaint()
            Qt.callLater(shellFrame.requestPaint)
        }
    }

    on_TriRightAhEnabledChanged: {
        if (_triRightAhEnabled) {
            if (!_triRightAhHidden && !bar._triRightPinned) triRightHideTimer.restart()
        } else {
            triRightHideTimer.stop()
            _triRightAhHidden = false
        }
    }
    on_TriRightAhDelaySecChanged: {
        if (_triRightAhEnabled && !_triRightAhHidden && !bar._triRightPinned) triRightHideTimer.restart()
    }

    Timer {
        id: triRightHideTimer
        interval: bar._triRightAhDelaySec * 1000
        repeat: false
        onTriggered: {
            if (bar._fullscreen) return
            bar._triRightAhHidden = true
        }
    }

    // ── Shell-module Auto-Hide ──
    // In shell mode only: the module strip (barBg) fades out via opacity.
    // The PanelWindow itself stays visible so the shell-frame arms remain.
    property bool _shellModAhEnabled: false
    property int  _shellModDelaySec:  5
    property bool _shellModHidden:    false

    on_ShellModHiddenChanged: {
        // Opacity + slide is now handled declaratively on barBg/barLayout via
        // their opacity bindings and the Translate transform on barBg.
        // Trigger the shellFrame repaint for the center-island tab shape.
        if (Config.barMode === "shell") shellFrame.requestPaint()
    }

    on_ShellModAhEnabledChanged: {
        if (!bar._shellModAhEnabled) {
            _shellModHideTimer.stop()
            bar._shellModHidden = false
        } else {
            if (!bar._shellModHidden && !bar.anyPanelOpen) _shellModHideTimer.restart()
        }
    }

    Timer {
        id: _shellModHideTimer
        interval: bar._shellModDelaySec * 1000
        repeat: false
        running: false
        onTriggered: {
            if (!bar._shellModAhEnabled) return
            if (bar._fullscreen) return
            bar._shellModHidden = true
        }
    }

    // Hide timer — fires after the pointer has been outside the bar
    // for _ahDelaySec seconds.
    Timer {
        id: _ahHideTimer
        interval:  bar._ahDelaySec * 1000
        repeat:    false
        running:   false
        onTriggered: {
            // Do not hide if the focused window on this monitor is fullscreen
            if (bar._fullscreen) return
            bar._ahHidden = true
            // visible = false is handled by _ahAnimExitTimer after animation completes
        }
    }

    // HoverHandler on the bar itself.
    // onHoveredChanged fires synchronously when the pointer enters or leaves.
    HoverHandler {
        id: _barHover
        onHoveredChanged: {
            if (!bar._ahEnabled) return
            if (hovered) {
                // Pointer entered — cancel pending hide, ensure bar visible
                _ahHideTimer.stop()
                _ahAnimExitTimer.stop()
                if (bar._ahHidden) {
                    bar._ahHidden = false
                    bar.visible   = true
                }
            } else {
                // Pointer left — start the hide countdown only when no panels are open
                if (!bar.anyPanelOpen) _ahHideTimer.restart()
            }
        }
    }

    // Hotspot window — 2 px strip anchored to the same screen edge as the
    // bar, always on WlrLayer.Top, zero exclusive zone.  Only visible when
    // the bar is auto-hidden AND the focused window is not fullscreen.
    PanelWindow {
        id: _ahHotspot

        readonly property bool _fullscreen: bar._fullscreen

        visible: !bar._altHidden && ((bar._ahEnabled && bar._ahHidden) || bar._manualHidden) && !_fullscreen

        WlrLayershell.layer:     WlrLayer.Top
        WlrLayershell.namespace: "quickshell:bar-autohide-hotspot"
        exclusionMode:           ExclusionMode.Ignore
        exclusiveZone:           0
        color:                   "transparent"

        // Mirror the bar's edge anchoring exactly
        anchors {
            top:    bar._isTop    || (bar._isLeft || bar._isRight)
            bottom: bar._isBottom || (bar._isLeft || bar._isRight)
            left:   bar._isLeft   || (bar._isTop  || bar._isBottom)
            right:  bar._isRight  || (bar._isTop  || bar._isBottom)
        }

        // 2 px thick in the perpendicular axis, full-width along the edge
        implicitWidth:  bar._isHorizontal ? 0 : 2
        implicitHeight: bar._isHorizontal ? 2 : 0

        HoverHandler {
            onHoveredChanged: {
                if (!hovered) return
                if (bar._manualHidden) {
                    // Manual hide is one-shot: reveal and stay put — the
                    // re-hide timer belongs to auto-hide only.
                    bar._manualHidden = false
                    bar.visible = true
                } else if (bar._ahEnabled) {
                    bar._ahHidden = false
                    bar.visible   = true
                    _ahHideTimer.stop()
                }
            }
        }
    }

    // ── Bar right-click menu ─────────────────────────────────────────────
    // DockWindow.qml menu parity: separate Overlay surface (layer surfaces
    // get no outside-click, so dismissal is hover-exit timed), single
    // one-shot Hide/Show bar row.
    property bool _barMenuVisible: false
    property real _menuMX: 0        // click point, bar-window coords
    property real _menuMY: 0
    // Screen rect of the right-clicked area (shell mode: arm band, center
    // protrusion, or Top-layer island). Non-positive size = fall back to the
    // bar-strip rect, which is what the non-shell modes hang the menu off.
    property real _menuRX: 0
    property real _menuRY: 0
    property real _menuRW: 0
    property real _menuRH: 0

    function _openBarMenu(mx, my, rx, ry, rw, rh) {
        bar._menuMX = mx
        bar._menuMY = my
        bar._menuRX = rx
        bar._menuRY = ry
        bar._menuRW = rw
        bar._menuRH = rh
        bar._barMenuVisible = true
        barMenuDismissTimer.restart()
    }

    // Shell mode: resolve the clicked region so the menu sits tight against
    // it (same snugness the other modes get from the strip rect). The bar
    // window spans the monitor, so window coords are screen coords.
    function _openBarMenuAt(mx, my) {
        if (bar._shellMode) {
            const scr = bar.screen
            const cx = barBg.x + shellCenter.x
            const cy = barBg.y + shellCenter.y
            if (shellCenter.visible && shellCenter._shown
                && mx >= cx && mx < cx + shellCenter.width
                && my >= cy && my < cy + shellCenter.height) {
                bar._openBarMenu(mx, my, cx, cy, shellCenter.width, shellCenter.height)
                return
            }
            const dT = my, dB = scr.height - my, dL = mx, dR = scr.width - mx
            if (dT <= dB && dT <= dL && dT <= dR) {
                // Band = the drawn arm (shellArmThickness), same as the mask
                // hollow inset — NOT _shellActiveThickness, which reaches
                // down to the island bottoms and pushed the menu too deep.
                bar._openBarMenu(mx, my, 0, 0, scr.width, bar._shellTopT)
            } else if (dB < dT && dB <= dL && dB <= dR) {
                bar._openBarMenu(mx, my, 0, scr.height - bar._shellBottomT, scr.width, bar._shellBottomT)
            } else if (dL <= dR) {
                bar._openBarMenu(mx, my, 0, 0, bar._shellLeftT, scr.height)
            } else {
                const t = bar._shellRightT
                bar._openBarMenu(mx, my, scr.width - t, 0, t, scr.height)
            }
            return
        }
        bar._openBarMenu(mx, my, -1, -1, -1, -1)
    }
    function _hideBarMenu() { bar._barMenuVisible = false }

    // Menu row noun per bar mode (Hide/Show <noun>).
    readonly property string _menuNoun: Config.barMode === "tri"    ? "Tri-Islands"
                                      : Config.barMode === "shell"  ? "Shell"
                                      : Config.barMode === "fixed"  ? "Fixed"
                                      : Config.barMode === "island" ? "Islands"
                                                                    : "Bar"

    Timer {
        id: barMenuDismissTimer
        interval: 400
        repeat: false
        onTriggered: {
            if (!bar._barMenuVisible) return
            // Keep-alive: the menu, the bar window, or either shell island
            // window (separate surfaces — _barHover never fires there).
            if (barMenuHover.hovered || _barHover.hovered
                || shellLeftHover.hovered || shellRightHover.hovered)
                barMenuDismissTimer.restart()
            else bar._hideBarMenu()
        }
    }

    PanelWindow {
        id: barMenuWin
        screen: bar.screen
        visible: bar._barMenuVisible && bar.visible
        color: "transparent"

        WlrLayershell.namespace: "hyprcandy-bar-menu"
        WlrLayershell.layer: WlrLayer.Overlay
        WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
        exclusionMode: ExclusionMode.Ignore
        exclusiveZone: 0

        // Screen origin of the bar window — PanelWindow.x/y are not reliably
        // populated for auto-positioned surfaces, so derive from the same
        // anchor/margin math the compositor uses (dock originX parity). In
        // shell mode the window spans the monitor; the visible strip is the
        // active arm, so origin/extent come from the arm thickness instead.
        readonly property real barX: bar._shellMode
            ? (bar._isRight ? screen.width - bar._shellActiveThickness : 0)
            : (bar._isRight ? (screen.width  - bar.width  - bar.margins.right) : bar.margins.left)
        readonly property real barY: bar._shellMode
            ? (bar._isBottom ? screen.height - bar._shellActiveThickness : 0)
            : (bar._isBottom ? (screen.height - bar.height - bar.margins.bottom) : bar.margins.top)
        readonly property real absX: barX + bar._menuMX
        readonly property real absY: barY + bar._menuMY
        readonly property real stripW: bar._shellMode ? bar._shellActiveThickness : bar.width
        readonly property real stripH: bar._shellMode ? bar._shellActiveThickness : bar.height

        // Which edge the menu hangs off. In bar/island/tri modes it's the
        // bar's anchored edge; in shell mode the window spans the monitor,
        // so respect the region that was actually right-clicked (active arm,
        // decorative arm, center protrusion, or a Top-layer island) by
        // picking the screen edge nearest the click point.
        readonly property real dTop: bar._menuMY
        readonly property real dBot: screen.height - bar._menuMY
        readonly property real dLft: bar._menuMX
        readonly property real dRgt: screen.width - bar._menuMX
        readonly property bool sTop: bar._shellMode ? (dTop <= dBot && dTop <= dLft && dTop <= dRgt) : bar._isTop
        readonly property bool sBot: bar._shellMode ? (!sTop && dBot <= dLft && dBot <= dRgt) : bar._isBottom
        readonly property bool sLft: bar._shellMode ? (!sTop && !sBot && dLft <= dRgt) : bar._isLeft
        readonly property bool sRgt: bar._shellMode ? (!sTop && !sBot && !sLft) : bar._isRight

        implicitWidth: barMenuCard.implicitWidth
        implicitHeight: barMenuCard.implicitHeight
        anchors { top: true; left: true }
        // Screen rect to hang off: the right-clicked area's own rect (shell
        // mode / islands) or the bar strip (all other modes). PanelWindow
        // width/height are stale until the map lands — size the margins off
        // the card's implicit size (evaluated now).
        readonly property real rx: bar._menuRW > 0 ? bar._menuRX : barMenuWin.barX
        readonly property real ry: bar._menuRH > 0 ? bar._menuRY : barMenuWin.barY
        readonly property real rr: bar._menuRW > 0 ? (bar._menuRX + bar._menuRW)
                                                   : (barMenuWin.barX + barMenuWin.stripW)
        readonly property real rb: bar._menuRH > 0 ? (bar._menuRY + bar._menuRH)
                                                   : (barMenuWin.barY + barMenuWin.stripH)
        margins {
            left: Math.round(barMenuWin.sLft ? Math.min(screen.width - barMenuCard.implicitWidth - 4,
                                                        barMenuWin.rr + 6)
                       : barMenuWin.sRgt ? Math.max(4, barMenuWin.rx - barMenuCard.implicitWidth - 6)
                       : Math.max(4, Math.min(barMenuWin.absX - barMenuCard.implicitWidth / 2,
                                              screen.width - barMenuCard.implicitWidth - 4)))
            top: Math.round(barMenuWin.sTop ? barMenuWin.rb + 6
                       : barMenuWin.sBot ? Math.max(4, barMenuWin.ry - barMenuCard.implicitHeight - 6)
                       : Math.max(4, Math.min(barMenuWin.absY - barMenuCard.implicitHeight / 2,
                                              screen.height - barMenuCard.implicitHeight - 4)))
        }

        Rectangle {
            id: barMenuCard
            width: implicitWidth
            height: implicitHeight
            implicitWidth: 180
            implicitHeight: barMenuCol.implicitHeight + 16
            color: Theme.cOnSecondary
            radius: 12
            border.width: 1
            border.color: Qt.rgba(Theme.cSecondary.r, Theme.cSecondary.g,
                                  Theme.cSecondary.b, 0.5)

            HoverHandler {
                id: barMenuHover
                onHoveredChanged: {
                    if (hovered) barMenuDismissTimer.stop()
                    else if (bar._barMenuVisible) barMenuDismissTimer.restart()
                }
            }

            Column {
                id: barMenuCol
                x: 8; y: 8
                width: barMenuCard.width - 16
                spacing: 4

                // Bar position section (matches DockWindow right-click popup)
                Text {
                    width: parent.width
                    text: "Bar Position"
                    font.pixelSize: 10
                    color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.6)
                    horizontalAlignment: Text.AlignHCenter
                    topPadding: 2; bottomPadding: 2
                }
                Grid {
                    width: parent.width
                    columns: 2
                    spacing: 4
                    Repeater {
                        model: ["top", "bottom"]
                        delegate: Rectangle {
                            required property var modelData
                            readonly property bool _active: Config.barPosition === modelData
                            width: (barMenuCol.width - 4) / 2
                            height: 26
                            radius: 13
                            color: _barPosMa.containsMouse || _active
                                   ? Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b,
                                             _active ? 0.30 : 0.15)
                                   : "transparent"
                            border.width: 1
                            border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g,
                                                  Theme.cPrimary.b, 0.25)
                            Text {
                                anchors.centerIn: parent
                                text: modelData.charAt(0).toUpperCase() + modelData.slice(1)
                                font.pixelSize: 10
                                color: Theme.cPrimary
                            }
                            MouseArea {
                                id: _barPosMa
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: {
                                    bar._hideBarMenu()
                                    Config.barPosition = modelData
                                }
                            }
                        }
                    }
                }
                Rectangle {
                    width: parent.width
                    height: 1
                    color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.2)
                }

                // One-shot manual hide: unmaps the bar, edge hotspot reveals
                // it again (no re-hide timer — auto-hide stays in the CC).
                BarMenuBtn {
                    label: bar._manualHidden ? "\u{F0208} Show " + bar._menuNoun
                                             : "\u{F0701} Hide " + bar._menuNoun
                    onTriggered: {
                        bar._hideBarMenu()
                        bar._manualHidden = !bar._manualHidden
                    }
                }
            }
        }
    }

    // Right-click on empty bar surface (all modes) → the menu above. Sits at
    // z:-1 so modules keep their own click handlers; accepts only the right
    // button. In shell mode the window mask already restricts input to the
    // arms, so desktop clicks are untouched.
    MouseArea {
        anchors.fill: parent
        z: -1
        acceptedButtons: Qt.RightButton
        onClicked: function(mouse) { bar._openBarMenuAt(mouse.x, mouse.y) }
    }

    // ── Bar state file ──────────────────────────────────────────────────
    // Written to ~/.config/hyprcandy/qs_bar_state.json at startup and on
    // geometry changes so startmenu/notifications can track bar geometry.
    // Passing dest+content as argv eliminates bash/JSON quoting issues.
    // Mirrors startmenu brightnessctl pattern: command is a binding that reads
    // _dest/_json properties; setting them before running=true is the reliable pattern.
    Process {
        id: barStateProc
        property string _dest: Config.home + "/.config/hyprcandy/qs_bar_state.json"
        property string _json: ""
        command: ["python3", "-c",
                  "import sys; open(sys.argv[1],'w').write(sys.argv[2])",
                  barStateProc._dest,
                  barStateProc._json]
    }
    Timer {
        id: barStateTimer
        interval: 300; repeat: false
        onTriggered: bar._doWriteBarState()
    }

    function _writeBarState() { barStateTimer.restart() }

    function _doWriteBarState() {
        if (barStateProc.running) return
        barStateProc._json = JSON.stringify({
            position:          Config.barPosition,
            barHeight:         Config.barHeight,
            exclusiveZone:     Config.barHeight + Config.outerMarginTop + Config.outerMarginBottom,
            outerMarginTop:    Config.outerMarginTop,
            outerMarginBottom: Config.outerMarginBottom,
            outerMarginSide:   Config.outerMarginSide
        })
        barStateProc.running = true
    }

    Connections {
        target: Config
        function onBarPositionChanged()      { bar._writeBarState() }
        function onBarHeightChanged()        { bar._writeBarState() }
        function onOuterMarginTopChanged()   { bar._writeBarState() }
        function onOuterMarginBottomChanged(){ bar._writeBarState() }
        function onOuterMarginSideChanged()  { bar._writeBarState() }
    }

    // ── Bar background ──────────────────────────────────────────────────────
    // Always transparent — background drawn by barBg Rectangle below.
    color: "transparent"

    // ── Shell mode frame ─────────────────────────────────────────────────────
    // "shell" is a bar STYLE, same as "bar"/"island"/"tri" — not a second
    // window. This used to be a separate ShellLayer.qml PanelWindow, which
    // meant it needed its own WlrLayershell.layer/exclusionMode kept in sync
    // by hand, and its stacking relative to the modules was up to the
    // compositor (two same-layer surfaces). Now it's a plain Canvas inside
    // THIS PanelWindow, so it always shares this window's layer, exclusionMode,
    // and exclusiveZone with zero chance of drift, and — because it's declared
    // before barBg/barLayout below — it always paints behind the modules.
    //
    // It draws a picture-frame border around the whole monitor. The edge
    // that houses the modules (top or bottom, matching Config.barPosition)
    // is inset by bar._shellActiveThickness (barHeight/moduleHeight) so the
    // hollow starts right below/above the module strip; the other 3 edges
    // (the two sides, and whichever of top/bottom ISN'T active) are inset
    // by the purely decorative Config.shellArmThickness instead.
    Canvas {
        id: shellFrame
        anchors.fill: parent
        visible: bar._shellMode
        z: -1
        renderTarget: Canvas.FramebufferObject
        renderStrategy: Canvas.Immediate

        readonly property real  _leftT:   bar._shellLeftT
        readonly property real  _rightT:  bar._shellRightT
        readonly property real  _topT:    bar._shellTopT
        readonly property real  _bottomT: bar._shellBottomT
        readonly property int   _ri:     Config.shellInnerRadius
        readonly property int   _bh:     Config.barHeight
        readonly property int   _mh:     Config.moduleHeight
        readonly property int   _bw:     Config.barBorderWidth
        readonly property color _fill:   Theme.blurBackground
        // Shell-mode gradient fill (mirrors the bar/tri gradient stops) driven by
        // the same Config.barRectBgStyle toggle. The center-island tab is carved
        // from this one path, so a single gradient paints the arms AND the island.
        readonly property bool  _gradient: Config.barRectBgStyle === "gradient"
        readonly property color _gradEdge: Theme.cInversePrimary
        readonly property color _gradMid:  Theme.cScrim
        readonly property color _border: Qt.rgba(Config.barBorderColor.r,
                                                  Config.barBorderColor.g,
                                                  Config.barBorderColor.b,
                                                  Config.barBorderAlpha)

        // Mirror bar position so a barPosition change in the CC triggers
        // requestPaint() — _shellHollowPath uses isTop/isBot to decide which
        // edge gets the center-island protrusion tab.
        readonly property bool _isTop: bar._isTop
        readonly property bool _isBot: bar._isBottom
        readonly property bool _isFixed: bar._fixedMode
        readonly property bool _leftShown:   !bar._triLeftAhHidden   || bar._triLeftPinned
        readonly property bool _centerShown: !bar._triCenterAhHidden || bar._triCenterPinned
        readonly property bool _rightShown:  !bar._triRightAhHidden  || bar._triRightPinned
        readonly property int  _fusedRev:    FusedPopups.rev
        readonly property bool _fusedOn:     bar._fixedMode && Config.fixedFusedPanels

        onWidthChanged:    requestPaint()
        onHeightChanged:   requestPaint()
        on_LeftTChanged:   requestPaint()
        on_RightTChanged:  requestPaint()
        on_TopTChanged:    requestPaint()
        on_BottomTChanged: requestPaint()
        on_RiChanged:      requestPaint()
        on_BhChanged:      requestPaint()
        on_MhChanged:      requestPaint()
        on_BwChanged:      requestPaint()
        on_FillChanged:    requestPaint()
        on_BorderChanged:  requestPaint()
        on_GradientChanged: requestPaint()
        on_GradEdgeChanged: requestPaint()
        on_GradMidChanged:  requestPaint()
        onVisibleChanged:  if (visible) requestPaint()
        on_IsTopChanged:   requestPaint()
        on_IsBotChanged:   requestPaint()
        on_IsFixedChanged: requestPaint()
        on_LeftShownChanged:   requestPaint()
        on_CenterShownChanged: requestPaint()
        on_RightShownChanged:  requestPaint()
        on_FusedRevChanged:    requestPaint()
        on_FusedOnChanged:     requestPaint()

        onPaint: {
            const ctx = getContext("2d")
            // Smooth the fused junction / island curves. Antialiasing is a
            // per-Canvas Context2D hint (there is no shell.qml-wide flag), so
            // it is set here on the shell frame's own context.
            ctx.antialiasing = true
            ctx.reset()
            ctx.clearRect(0, 0, width, height)

            const W  = width
            const H  = height
            const ri = _ri
            const bw = _bw

            // ── Pass 1: fill — outer rect minus rounded inner (hollow) rect ──
            if (_gradient) {
                const grad = ctx.createLinearGradient(0, 0, 0, H)
                grad.addColorStop(0.0, _gradEdge.toString())
                grad.addColorStop(0.05, _gradMid.toString())
                grad.addColorStop(0.1, _gradMid.toString())
                grad.addColorStop(0.15, _gradMid.toString())
                grad.addColorStop(0.2, _gradMid.toString())
                grad.addColorStop(0.25, _gradMid.toString())
                grad.addColorStop(0.3, _gradMid.toString())
                grad.addColorStop(0.35, _gradMid.toString())
                grad.addColorStop(0.4, _gradMid.toString())
                grad.addColorStop(0.45, _gradMid.toString())
                grad.addColorStop(0.5, _gradMid.toString())
                grad.addColorStop(0.55, _gradMid.toString())
                grad.addColorStop(0.6, _gradMid.toString())
                grad.addColorStop(0.65, _gradMid.toString())
                grad.addColorStop(0.7, _gradMid.toString())
                grad.addColorStop(0.75, _gradMid.toString())
                grad.addColorStop(0.8, _gradMid.toString())
                grad.addColorStop(0.85, _gradMid.toString())
                grad.addColorStop(0.9, _gradMid.toString())
                grad.addColorStop(0.95, _gradMid.toString())
                grad.addColorStop(1.0, _gradEdge.toString())
                ctx.fillStyle = grad
            } else {
                ctx.fillStyle = _fill.toString()
            }
            ctx.beginPath()
            ctx.rect(0, 0, W, H)
            _shellHollowPath(ctx, W, H, ri, false)
            ctx.closePath()
            ctx.fillRule = "evenodd"
            ctx.fill()

            // ── Pass 2: inner-edge border only ──
            if (bw > 0) {
                ctx.strokeStyle = _border.toString()
                ctx.lineWidth   = bw
                ctx.lineJoin    = "round"
                ctx.beginPath()
                _shellHollowPath(ctx, W, H, ri, true)
                ctx.stroke()
            }
        }

        function _shellHollowPath(ctx, W, H, r, cw) {
            const armT = Config.shellArmThickness
            r = Math.min(r, (W - 2 * armT) / 2, (H - 2 * armT) / 2)

            const isFixed = bar._fixedMode
            const fusedOn = isFixed && Config.fixedFusedPanels
            const pL = fusedOn ? FusedPopups.activeFor("left")   : null
            const pC = fusedOn ? FusedPopups.activeFor("center") : null
            const pR = fusedOn ? FusedPopups.activeFor("right")  : null

            const centerActive = (!bar._triCenterAhHidden || bar._triCenterPinned) && (Config.showClock || Config.showDate || Config.showCava || Config.showDistro)
            const centerH = centerActive ? (armT + Config.moduleHeight + Config.barPad) : armT
            const cWidth = centerActive ? (shellCenterRow.implicitWidth + Config.barPad * 2) : 0
            const cX1 = (W - cWidth) / 2
            const cX2 = (W + cWidth) / 2
            const _tabD = Math.max(0, centerH - armT)
            const rt = Math.min(r, _tabD * 0.66, cWidth / 2)
            const fa = rt * 0.78
            const fv = rt * 0.5

            const leftActive = isFixed && (!bar._triLeftAhHidden || bar._triLeftPinned) && fixedLeftRow.implicitWidth > 0
            const leftH = leftActive ? (armT + Config.moduleHeight + Config.barPad) : armT
            const lWidth = leftActive ? (fixedLeftRow.implicitWidth + Config.barPad * 2) : 0
            const lX2 = armT + lWidth
            const rtL = leftActive ? Math.min(r, Math.max(0, leftH - armT) * 0.66, lWidth / 2) : 0
            const faL = rtL * 0.78
            const fvL = rtL * 0.5
            // True circular radius for the outer frame-arm corner meeting the left island.
            const rArmL = leftActive ? Math.min(r, Math.max(0, lWidth - rtL)) : 0

            const rightActive = isFixed && (!bar._triRightAhHidden || bar._triRightPinned) && fixedRightRow.implicitWidth > 0
            const rightH = rightActive ? (armT + Config.moduleHeight + Config.barPad) : armT
            const rWidth = rightActive ? (fixedRightRow.implicitWidth + Config.barPad * 2) : 0
            const rX1 = W - armT - rWidth
            const rtR = rightActive ? Math.min(r, Math.max(0, rightH - armT) * 0.66, rWidth / 2) : 0
            const faR = rtR * 0.78
            const fvR = rtR * 0.5
            // True circular radius for the outer frame-arm corner meeting the right island.
            const rArmR = rightActive ? Math.min(r, Math.max(0, rWidth - rtR)) : 0

            const isTop = bar._isTop
            const isBot = bar._isBottom

            // Bar-edge gap: fused panels sit this many px clear of the island's
            // bar-facing edge.  The junction flares stretch across it so the
            // shell stays one continuous shape; only the straight seam opens.
            // Padded baselines are shadowed inside each hasP* block below so
            // the panel's painted near edge shifts with its window margin.
            const gap = (isTop || isBot) ? FusedPopups.barEdgeGap : 0
            const leftHP = leftH + gap
            const centerHP = centerH + gap
            const rightHP = rightH + gap

            function pRadii(p) {
                const pr = Math.min(r, p.h * 0.45, p.w * 0.45)
                return { rt: pr, fa: pr * 0.78, fv: pr * 0.5 }
            }
            function stepRadii(dx, pH, baseRt) {
                const adx = Math.abs(dx)
                if (adx <= 6) return { flush: true, rt: 0, fa: 0, fv: 0 }
                const pr = Math.min(baseRt, adx * 0.48, pH * 0.45)
                return { flush: false, rt: pr, fa: pr * 0.78, fv: pr * 0.5 }
            }

            const hasPL = isFixed && fusedOn && leftActive && pL && pL.w > 0 && pL.h > 0
            const hasPC = isFixed && fusedOn && centerActive && pC && pC.w > 0 && pC.h > 0
            const hasPR = isFixed && fusedOn && rightActive && pR && pR.w > 0 && pR.h > 0

            const pLC = hasPL ? pRadii(pL) : null
            const pCC = hasPC ? pRadii(pC) : null
            const pRC = hasPR ? pRadii(pR) : null

            if (cw) {
                if (isTop && leftActive) {
                    ctx.moveTo(lX2 + faL, armT)
                } else {
                    ctx.moveTo(armT + r, armT)
                }
                if (isTop && centerH > armT && cWidth > 0) {
                    ctx.lineTo(cX1 - fa, armT)
                    ctx.quadraticCurveTo(cX1, armT, cX1, armT + fv)
                    if (hasPC) {
                        const centerH = centerHP
                        const px1 = pC.x, px2 = pC.x + pC.w, py = centerH + pC.h
                        if (px1 < cX1 - 2) {
                            ctx.lineTo(cX1, centerH - pCC.fv)
                            ctx.quadraticCurveTo(cX1, centerH, cX1 - pCC.fa, centerH)
                            ctx.lineTo(px1 + pCC.rt, centerH)
                            ctx.arcTo(px1, centerH, px1, centerH + pCC.rt, pCC.rt)
                        } else if (px1 > cX1 + 2) {
                            ctx.lineTo(cX1, centerH - rt)
                            ctx.arcTo(cX1, centerH, cX1 + rt, centerH, rt)
                            ctx.lineTo(px1 - pCC.fa, centerH)
                            ctx.quadraticCurveTo(px1, centerH, px1, centerH + pCC.fv)
                        }
                        ctx.lineTo(px1, py - pCC.rt)
                        ctx.arcTo(px1, py, px1 + pCC.rt, py, pCC.rt)
                        ctx.lineTo(px2 - pCC.rt, py)
                        ctx.arcTo(px2, py, px2, py - pCC.rt, pCC.rt)
                        if (px2 > cX2 + 2) {
                            ctx.lineTo(px2, centerH + pCC.rt)
                            ctx.arcTo(px2, centerH, px2 - pCC.rt, centerH, pCC.rt)
                            ctx.lineTo(cX2 + pCC.fa, centerH)
                            ctx.quadraticCurveTo(cX2, centerH, cX2, centerH - pCC.fv)
                        } else if (px2 < cX2 - 2) {
                            ctx.lineTo(px2, centerH + pCC.fv)
                            ctx.quadraticCurveTo(px2, centerH, px2 + pCC.fa, centerH)
                            ctx.lineTo(cX2 - rt, centerH)
                            ctx.arcTo(cX2, centerH, cX2, centerH - rt, rt)
                        }
                    } else {
                        ctx.lineTo(cX1, centerH - rt)
                        ctx.arcTo(cX1, centerH, cX1 + rt, centerH, rt)
                        ctx.lineTo(cX2 - rt, centerH)
                        ctx.arcTo(cX2, centerH, cX2, centerH - rt, rt)
                    }
                    ctx.lineTo(cX2, armT + fv)
                    ctx.quadraticCurveTo(cX2, armT, cX2 + fa, armT)
                }
                if (isTop && rightActive) {
                    ctx.lineTo(rX1 - faR, armT)
                    ctx.quadraticCurveTo(rX1, armT, rX1, armT + fvR)
                    if (hasPR) {
                        const rightH = rightHP
                        const px1 = pR.x, px2 = pR.x + pR.w, py = rightH + pR.h
                        const touchesArm = px2 >= W - armT - 2
                        const sL = stepRadii(px1 - rX1, pR.h, r)
                        const effX1 = sL.flush ? rX1 : px1
                        if (!sL.flush && px1 < rX1) {
                            ctx.lineTo(rX1, rightH - sL.fv)
                            ctx.quadraticCurveTo(rX1, rightH, rX1 - sL.fa, rightH)
                            ctx.lineTo(effX1 + sL.rt, rightH)
                            ctx.arcTo(effX1, rightH, effX1, rightH + sL.rt, sL.rt)
                        } else if (!sL.flush && px1 > rX1) {
                            ctx.lineTo(rX1, rightH - sL.rt)
                            ctx.arcTo(rX1, rightH, rX1 + sL.rt, rightH, sL.rt)
                            ctx.lineTo(effX1 - sL.fa, rightH)
                            ctx.quadraticCurveTo(effX1, rightH, effX1, rightH + sL.fv)
                        }
                        ctx.lineTo(effX1, py - pRC.rt)
                        ctx.arcTo(effX1, py, effX1 + pRC.rt, py, pRC.rt)
                        if (touchesArm) {
                            ctx.lineTo(W - armT - pRC.fa, py)
                            ctx.quadraticCurveTo(W - armT, py, W - armT, py + pRC.fv)
                        } else {
                            ctx.lineTo(px2 - pRC.rt, py)
                            ctx.arcTo(px2, py, px2, py - pRC.rt, pRC.rt)
                            ctx.lineTo(px2, rightH + pRC.fv)
                            ctx.quadraticCurveTo(px2, rightH, px2 + pRC.fa, rightH)
                            ctx.lineTo(W - armT - faR, rightH)
                            ctx.quadraticCurveTo(W - armT, rightH, W - armT, rightH + fvR)
                        }
                    } else {
                        ctx.lineTo(rX1, rightH - rtR)
                        ctx.arcTo(rX1, rightH, rX1 + rtR, rightH, rtR)
                        ctx.lineTo(W - armT - rArmR, rightH)
                        ctx.arcTo(W - armT, rightH, W - armT, rightH + rArmR, rArmR)
                    }
                } else {
                    ctx.lineTo(W - armT - r, armT)
                    ctx.arcTo(W - armT, armT, W - armT, armT + r, r)
                }

                if (isBot && rightActive) {
                    const botRightY = H - rightH
                    const botArmY = H - armT
                    if (hasPR) {
                        const rightH = rightHP
                        const botRightY = H - rightHP
                        const px1 = pR.x, px2 = pR.x + pR.w, py = H - (rightH + pR.h)
                        const touchesArm = px2 >= W - armT - 2
                        const sL = stepRadii(px1 - rX1, pR.h, r)
                        const effX1 = sL.flush ? rX1 : px1
                        if (touchesArm) {
                            ctx.lineTo(W - armT, py - pRC.fv)
                            ctx.quadraticCurveTo(W - armT, py, W - armT - pRC.fa, py)
                        } else {
                            ctx.lineTo(W - armT, botRightY - fvR)
                            ctx.quadraticCurveTo(W - armT, botRightY, W - armT - faR, botRightY)
                            ctx.lineTo(px2 + pRC.fa, botRightY)
                            ctx.quadraticCurveTo(px2, botRightY, px2, botRightY - pRC.fv)
                            ctx.lineTo(px2, py + pRC.rt)
                            ctx.arcTo(px2, py, px2 - pRC.rt, py, pRC.rt)
                        }
                        ctx.lineTo(effX1 + pRC.rt, py)
                        ctx.arcTo(effX1, py, effX1, py + pRC.rt, pRC.rt)
                        if (!sL.flush && px1 < rX1) {
                            ctx.lineTo(effX1, botRightY - sL.rt)
                            ctx.arcTo(effX1, botRightY, effX1 + sL.rt, botRightY, sL.rt)
                            ctx.lineTo(rX1 - sL.fa, botRightY)
                            ctx.quadraticCurveTo(rX1, botRightY, rX1, botRightY + sL.fv)
                        } else if (!sL.flush && px1 > rX1) {
                            ctx.lineTo(effX1, botRightY - sL.fv)
                            ctx.quadraticCurveTo(effX1, botRightY, effX1 - sL.fa, botRightY)
                            ctx.lineTo(rX1 + sL.rt, botRightY)
                            ctx.arcTo(rX1, botRightY, rX1, botRightY + sL.rt, sL.rt)
                        }
                    } else {
                        ctx.lineTo(W - armT, botRightY - rArmR)
                        ctx.arcTo(W - armT, botRightY, W - armT - rArmR, botRightY, rArmR)
                        ctx.lineTo(rX1 + rtR, botRightY)
                        ctx.arcTo(rX1, botRightY, rX1, botRightY + rtR, rtR)
                    }
                    ctx.lineTo(rX1, botArmY - fvR)
                    ctx.quadraticCurveTo(rX1, botArmY, rX1 - faR, botArmY)
                } else {
                    ctx.lineTo(W - armT, H - armT - r)
                    ctx.arcTo(W - armT, H - armT, W - armT - r, H - armT, r)
                }

                if (isBot && centerH > armT && cWidth > 0) {
                    const botTabY = H - centerH
                    const botArmY = H - armT
                    ctx.lineTo(cX2 + fa, botArmY)
                    ctx.quadraticCurveTo(cX2, botArmY, cX2, botArmY - fv)
                    if (hasPC) {
                        const centerH = centerHP
                        const botTabY = H - centerHP
                        const px1 = pC.x, px2 = pC.x + pC.w, py = H - (centerH + pC.h)
                        if (px2 > cX2 + 2) {
                            ctx.lineTo(cX2, botTabY + pCC.fv)
                            ctx.quadraticCurveTo(cX2, botTabY, cX2 + pCC.fa, botTabY)
                            ctx.lineTo(px2 - pCC.rt, botTabY)
                            ctx.arcTo(px2, botTabY, px2, botTabY - pCC.rt, pCC.rt)
                        } else if (px2 < cX2 - 2) {
                            ctx.lineTo(cX2, botTabY + rt)
                            ctx.arcTo(cX2, botTabY, cX2 - rt, botTabY, rt)
                            ctx.lineTo(px2 + pCC.fa, botTabY)
                            ctx.quadraticCurveTo(px2, botTabY, px2, botTabY - pCC.fv)
                        }
                        ctx.lineTo(px2, py + pCC.rt)
                        ctx.arcTo(px2, py, px2 - pCC.rt, py, pCC.rt)
                        ctx.lineTo(px1 + pCC.rt, py)
                        ctx.arcTo(px1, py, px1, py + pCC.rt, pCC.rt)
                        if (px1 < cX1 - 2) {
                            ctx.lineTo(px1, botTabY - pCC.rt)
                            ctx.arcTo(px1, botTabY, px1 + pCC.rt, botTabY, pCC.rt)
                            ctx.lineTo(cX1 - pCC.fa, botTabY)
                            ctx.quadraticCurveTo(cX1, botTabY, cX1, botTabY + pCC.fv)
                        } else if (px1 > cX1 + 2) {
                            ctx.lineTo(px1, botTabY - pCC.fv)
                            ctx.quadraticCurveTo(px1, botTabY, px1 - pCC.fa, botTabY)
                            ctx.lineTo(cX1 + rt, botTabY)
                            ctx.arcTo(cX1, botTabY, cX1, botTabY + rt, rt)
                        }
                    } else {
                        ctx.lineTo(cX2, botTabY + rt)
                        ctx.arcTo(cX2, botTabY, cX2 - rt, botTabY, rt)
                        ctx.lineTo(cX1 + rt, botTabY)
                        ctx.arcTo(cX1, botTabY, cX1, botTabY + rt, rt)
                    }
                    ctx.lineTo(cX1, botArmY - fv)
                    ctx.quadraticCurveTo(cX1, botArmY, cX1 - fa, botArmY)
                }
                if (isBot && leftActive) {
                    const botLeftY = H - leftH
                    const botArmY = H - armT
                    ctx.lineTo(lX2 + faL, botArmY)
                    ctx.quadraticCurveTo(lX2, botArmY, lX2, botArmY - fvL)
                    if (hasPL) {
                        const leftH = leftHP
                        const botLeftY = H - leftHP
                        const px2 = armT + pL.w, py = H - (leftH + pL.h)
                        if (px2 > lX2 + 2) {
                            ctx.lineTo(lX2, botLeftY + pLC.fv)
                            ctx.quadraticCurveTo(lX2, botLeftY, lX2 + pLC.fa, botLeftY)
                            ctx.lineTo(px2 - pLC.rt, botLeftY)
                            ctx.arcTo(px2, botLeftY, px2, botLeftY - pLC.rt, pLC.rt)
                        } else if (px2 < lX2 - 2) {
                            ctx.lineTo(lX2, botLeftY + rtL)
                            ctx.arcTo(lX2, botLeftY, lX2 - rtL, botLeftY, rtL)
                            ctx.lineTo(px2 + pLC.fa, botLeftY)
                            ctx.quadraticCurveTo(px2, botLeftY, px2, botLeftY - pLC.fv)
                        }
                        ctx.lineTo(px2, py + pLC.rt)
                        ctx.arcTo(px2, py, px2 - pLC.rt, py, pLC.rt)
                        ctx.lineTo(armT + pLC.fa, py)
                        ctx.quadraticCurveTo(armT, py, armT, py - pLC.fv)
                    } else {
                        ctx.lineTo(lX2, botLeftY + rtL)
                        ctx.arcTo(lX2, botLeftY, lX2 - rtL, botLeftY, rtL)
                        ctx.lineTo(armT + rArmL, botLeftY)
                        ctx.arcTo(armT, botLeftY, armT, botLeftY - rArmL, rArmL)
                    }
                } else {
                    ctx.lineTo(armT + r, H - armT)
                    ctx.arcTo(armT, H - armT, armT, H - armT - r, r)
                }

                if (isTop && leftActive) {
                    if (hasPL) {
                        const leftH = leftHP
                        const px2 = armT + pL.w, py = leftH + pL.h
                        ctx.lineTo(armT, py + pLC.fv)
                        ctx.quadraticCurveTo(armT, py, armT + pLC.fa, py)
                        ctx.lineTo(px2 - pLC.rt, py)
                        ctx.arcTo(px2, py, px2, py - pLC.rt, pLC.rt)
                        if (px2 > lX2 + 2) {
                            ctx.lineTo(px2, leftH + pLC.rt)
                            ctx.arcTo(px2, leftH, px2 - pLC.rt, leftH, pLC.rt)
                            ctx.lineTo(lX2 + pLC.fa, leftH)
                            ctx.quadraticCurveTo(lX2, leftH, lX2, leftH - pLC.fv)
                        } else if (px2 < lX2 - 2) {
                            ctx.lineTo(px2, leftH + pLC.fv)
                            ctx.quadraticCurveTo(px2, leftH, px2 + pLC.fa, leftH)
                            ctx.lineTo(lX2 - rtL, leftH)
                            ctx.arcTo(lX2, leftH, lX2, leftH - rtL, rtL)
                        }
                    } else {
                        ctx.lineTo(armT, leftH + rArmL)
                        ctx.arcTo(armT, leftH, armT + rArmL, leftH, rArmL)
                        ctx.lineTo(lX2 - rtL, leftH)
                        ctx.arcTo(lX2, leftH, lX2, leftH - rtL, rtL)
                    }
                    ctx.lineTo(lX2, armT + fvL)
                    ctx.quadraticCurveTo(lX2, armT, lX2 + faL, armT)
                } else {
                    ctx.lineTo(armT, armT + r)
                    ctx.arcTo(armT, armT, armT + r, armT, r)
                }
            } else {
                if (isTop && leftActive) {
                    ctx.moveTo(lX2 + faL, armT)
                    ctx.quadraticCurveTo(lX2, armT, lX2, armT + fvL)
                    if (hasPL) {
                        const leftH = leftHP
                        const px2 = armT + pL.w, py = leftH + pL.h
                        if (px2 > lX2 + 2) {
                            ctx.lineTo(lX2, leftH - pLC.fv)
                            ctx.quadraticCurveTo(lX2, leftH, lX2 + pLC.fa, leftH)
                            ctx.lineTo(px2 - pLC.rt, leftH)
                            ctx.arcTo(px2, leftH, px2, leftH + pLC.rt, pLC.rt)
                        } else if (px2 < lX2 - 2) {
                            ctx.lineTo(lX2, leftH - rtL)
                            ctx.arcTo(lX2, leftH, lX2 - rtL, leftH, rtL)
                            ctx.lineTo(px2 + pLC.fa, leftH)
                            ctx.quadraticCurveTo(px2, leftH, px2, leftH + pLC.fv)
                        }
                        ctx.lineTo(px2, py - pLC.rt)
                        ctx.arcTo(px2, py, px2 - pLC.rt, py, pLC.rt)
                        ctx.lineTo(armT + pLC.fa, py)
                        ctx.quadraticCurveTo(armT, py, armT, py + pLC.fv)
                    } else {
                        ctx.lineTo(lX2, leftH - rtL)
                        ctx.arcTo(lX2, leftH, lX2 - rtL, leftH, rtL)
                        ctx.lineTo(armT + rArmL, leftH)
                        ctx.arcTo(armT, leftH, armT, leftH + rArmL, rArmL)
                    }
                } else {
                    ctx.moveTo(armT + r, armT)
                    ctx.arcTo(armT, armT, armT, armT + r, r)
                }

                if (isBot && leftActive) {
                    const botLeftY = H - leftH
                    const botArmY = H - armT
                    if (hasPL) {
                        const leftH = leftHP
                        const botLeftY = H - leftHP
                        const px2 = armT + pL.w, py = H - (leftH + pL.h)
                        ctx.lineTo(armT, py - pLC.fv)
                        ctx.quadraticCurveTo(armT, py, armT + pLC.fa, py)
                        ctx.lineTo(px2 - pLC.rt, py)
                        ctx.arcTo(px2, py, px2, py + pLC.rt, pLC.rt)
                        if (px2 > lX2 + 2) {
                            ctx.lineTo(px2, botLeftY - pLC.rt)
                            ctx.arcTo(px2, botLeftY, px2 - pLC.rt, botLeftY, pLC.rt)
                            ctx.lineTo(lX2 + pLC.fa, botLeftY)
                            ctx.quadraticCurveTo(lX2, botLeftY, lX2, botLeftY + pLC.fv)
                        } else if (px2 < lX2 - 2) {
                            ctx.lineTo(px2, botLeftY - pLC.fv)
                            ctx.quadraticCurveTo(px2, botLeftY, px2 + pLC.fa, botLeftY)
                            ctx.lineTo(lX2 - rtL, botLeftY)
                            ctx.arcTo(lX2, botLeftY, lX2, botLeftY + rtL, rtL)
                        }
                    } else {
                        ctx.lineTo(armT, botLeftY - rArmL)
                        ctx.arcTo(armT, botLeftY, armT + rArmL, botLeftY, rArmL)
                        ctx.lineTo(lX2 - rtL, botLeftY)
                        ctx.arcTo(lX2, botLeftY, lX2, botLeftY + rtL, rtL)
                    }
                    ctx.lineTo(lX2, botArmY - fvL)
                    ctx.quadraticCurveTo(lX2, botArmY, lX2 + faL, botArmY)
                } else {
                    ctx.lineTo(armT, H - armT - r)
                    ctx.arcTo(armT, H - armT, armT + r, H - armT, r)
                }

                if (isBot && centerH > armT && cWidth > 0) {
                    const botTabY = H - centerH
                    const botArmY = H - armT
                    ctx.lineTo(cX1 - fa, botArmY)
                    ctx.quadraticCurveTo(cX1, botArmY, cX1, botArmY - fv)
                    if (hasPC) {
                        const centerH = centerHP
                        const botTabY = H - centerHP
                        const px1 = pC.x, px2 = pC.x + pC.w, py = H - (centerH + pC.h)
                        if (px1 < cX1 - 2) {
                            ctx.lineTo(cX1, botTabY + pCC.fv)
                            ctx.quadraticCurveTo(cX1, botTabY, cX1 - pCC.fa, botTabY)
                            ctx.lineTo(px1 + pCC.rt, botTabY)
                            ctx.arcTo(px1, botTabY, px1, botTabY - pCC.rt, pCC.rt)
                        } else if (px1 > cX1 + 2) {
                            ctx.lineTo(cX1, botTabY + rt)
                            ctx.arcTo(cX1, botTabY, cX1 + rt, botTabY, rt)
                            ctx.lineTo(px1 - pCC.fa, botTabY)
                            ctx.quadraticCurveTo(px1, botTabY, px1, botTabY - pCC.fv)
                        }
                        ctx.lineTo(px1, py + pCC.rt)
                        ctx.arcTo(px1, py, px1 + pCC.rt, py, pCC.rt)
                        ctx.lineTo(px2 - pCC.rt, py)
                        ctx.arcTo(px2, py, px2, py + pCC.rt, pCC.rt)
                        if (px2 > cX2 + 2) {
                            ctx.lineTo(px2, botTabY - pCC.rt)
                            ctx.arcTo(px2, botTabY, px2 - pCC.rt, botTabY, pCC.rt)
                            ctx.lineTo(cX2 + pCC.fa, botTabY)
                            ctx.quadraticCurveTo(cX2, botTabY, cX2, botTabY + pCC.fv)
                        } else if (px2 < cX2 - 2) {
                            ctx.lineTo(px2, botTabY - pCC.fv)
                            ctx.quadraticCurveTo(px2, botTabY, px2 + pCC.fa, botTabY)
                            ctx.lineTo(cX2 - rt, botTabY)
                            ctx.arcTo(cX2, botTabY, cX2, botTabY + rt, rt)
                        }
                    } else {
                        ctx.lineTo(cX1, botTabY + rt)
                        ctx.arcTo(cX1, botTabY, cX1 + rt, botTabY, rt)
                        ctx.lineTo(cX2 - rt, botTabY)
                        ctx.arcTo(cX2, botTabY, cX2, botTabY + rt, rt)
                    }
                    ctx.lineTo(cX2, botArmY - fv)
                    ctx.quadraticCurveTo(cX2, botArmY, cX2 + fa, botArmY)
                }
                if (isBot && rightActive) {
                    const botRightY = H - rightH
                    const botArmY = H - armT
                    ctx.lineTo(rX1 - faR, botArmY)
                    ctx.quadraticCurveTo(rX1, botArmY, rX1, botArmY - fvR)
                    if (hasPR) {
                        const rightH = rightHP
                        const botRightY = H - rightHP
                        const px1 = pR.x, px2 = pR.x + pR.w, py = H - (rightH + pR.h)
                        const touchesArm = px2 >= W - armT - 2
                        const sL = stepRadii(px1 - rX1, pR.h, r)
                        const effX1 = sL.flush ? rX1 : px1
                        if (!sL.flush && px1 < rX1) {
                            ctx.lineTo(rX1, botRightY + sL.fv)
                            ctx.quadraticCurveTo(rX1, botRightY, rX1 - sL.fa, botRightY)
                            ctx.lineTo(effX1 + sL.rt, botRightY)
                            ctx.arcTo(effX1, botRightY, effX1, botRightY - sL.rt, sL.rt)
                        } else if (!sL.flush && px1 > rX1) {
                            ctx.lineTo(rX1, botRightY + sL.rt)
                            ctx.arcTo(rX1, botRightY, rX1 + sL.rt, botRightY, sL.rt)
                            ctx.lineTo(effX1 - sL.fa, botRightY)
                            ctx.quadraticCurveTo(effX1, botRightY, effX1, botRightY - sL.fv)
                        }
                        ctx.lineTo(effX1, py + pRC.rt)
                        ctx.arcTo(effX1, py, effX1 + pRC.rt, py, pRC.rt)
                        if (touchesArm) {
                            ctx.lineTo(W - armT - pRC.fa, py)
                            ctx.quadraticCurveTo(W - armT, py, W - armT, py - pRC.fv)
                        } else {
                            ctx.lineTo(px2 - pRC.rt, py)
                            ctx.arcTo(px2, py, px2, py + pRC.rt, pRC.rt)
                            ctx.lineTo(px2, botRightY - pRC.fv)
                            ctx.quadraticCurveTo(px2, botRightY, px2 + pRC.fa, botRightY)
                            ctx.lineTo(W - armT - faR, botRightY)
                            ctx.quadraticCurveTo(W - armT, botRightY, W - armT, botRightY - fvR)
                        }
                    } else {
                        ctx.lineTo(rX1, botRightY + rtR)
                        ctx.arcTo(rX1, botRightY, rX1 + rtR, botRightY, rtR)
                        ctx.lineTo(W - armT - rArmR, botRightY)
                        ctx.arcTo(W - armT, botRightY, W - armT, botRightY - rArmR, rArmR)
                    }
                } else {
                    ctx.lineTo(W - armT - r, H - armT)
                    ctx.arcTo(W - armT, H - armT, W - armT, H - armT - r, r)
                }

                if (isTop && rightActive) {
                    if (hasPR) {
                        const rightH = rightHP
                        const px1 = pR.x, px2 = pR.x + pR.w, py = rightH + pR.h
                        const touchesArm = px2 >= W - armT - 2
                        const sL = stepRadii(px1 - rX1, pR.h, r)
                        const effX1 = sL.flush ? rX1 : px1
                        if (touchesArm) {
                            ctx.lineTo(W - armT, py + pRC.fv)
                            ctx.quadraticCurveTo(W - armT, py, W - armT - pRC.fa, py)
                        } else {
                            ctx.lineTo(W - armT, rightH + fvR)
                            ctx.quadraticCurveTo(W - armT, rightH, W - armT - faR, rightH)
                            ctx.lineTo(px2 + pRC.fa, rightH)
                            ctx.quadraticCurveTo(px2, rightH, px2, rightH + pRC.fv)
                            ctx.lineTo(px2, py - pRC.rt)
                            ctx.arcTo(px2, py, px2 - pRC.rt, py, pRC.rt)
                        }
                        ctx.lineTo(effX1 + pRC.rt, py)
                        ctx.arcTo(effX1, py, effX1, py - pRC.rt, pRC.rt)
                        if (!sL.flush && px1 < rX1) {
                            ctx.lineTo(effX1, rightH + sL.rt)
                            ctx.arcTo(effX1, rightH, effX1 + sL.rt, rightH, sL.rt)
                            ctx.lineTo(rX1 - sL.fa, rightH)
                            ctx.quadraticCurveTo(rX1, rightH, rX1, rightH - sL.fv)
                        } else if (!sL.flush && px1 > rX1) {
                            ctx.lineTo(effX1, rightH + sL.fv)
                            ctx.quadraticCurveTo(effX1, rightH, effX1 - sL.fa, rightH)
                            ctx.lineTo(rX1 + sL.rt, rightH)
                            ctx.arcTo(rX1, rightH, rX1, rightH - sL.rt, sL.rt)
                        }
                    } else {
                        ctx.lineTo(W - armT, rightH + rArmR)
                        ctx.arcTo(W - armT, rightH, W - armT - rArmR, rightH, rArmR)
                        ctx.lineTo(rX1 + rtR, rightH)
                        ctx.arcTo(rX1, rightH, rX1, rightH - rtR, rtR)
                    }
                    ctx.lineTo(rX1, armT + fvR)
                    ctx.quadraticCurveTo(rX1, armT, rX1 - faR, armT)
                } else {
                    ctx.lineTo(W - armT, armT + r)
                    ctx.arcTo(W - armT, armT, W - armT - r, armT, r)
                }

                if (isTop && centerH > armT && cWidth > 0) {
                    ctx.lineTo(cX2 + fa, armT)
                    ctx.quadraticCurveTo(cX2, armT, cX2, armT + fv)
                    if (hasPC) {
                        const centerH = centerHP
                        const px1 = pC.x, px2 = pC.x + pC.w, py = centerH + pC.h
                        if (px2 > cX2 + 2) {
                            ctx.lineTo(cX2, centerH - pCC.fv)
                            ctx.quadraticCurveTo(cX2, centerH, cX2 + pCC.fa, centerH)
                            ctx.lineTo(px2 - pCC.rt, centerH)
                            ctx.arcTo(px2, centerH, px2, centerH + pCC.rt, pCC.rt)
                        } else if (px2 < cX2 - 2) {
                            ctx.lineTo(cX2, centerH - rt)
                            ctx.arcTo(cX2, centerH, cX2 - rt, centerH, rt)
                            ctx.lineTo(px2 + pCC.fa, centerH)
                            ctx.quadraticCurveTo(px2, centerH, px2, centerH + pCC.fv)
                        }
                        ctx.lineTo(px2, py - pCC.rt)
                        ctx.arcTo(px2, py, px2 - pCC.rt, py, pCC.rt)
                        ctx.lineTo(px1 + pCC.rt, py)
                        ctx.arcTo(px1, py, px1, py - pCC.rt, pCC.rt)
                        if (px1 < cX1 - 2) {
                            ctx.lineTo(px1, centerH + pCC.rt)
                            ctx.arcTo(px1, centerH, px1 + pCC.rt, centerH, pCC.rt)
                            ctx.lineTo(cX1 - pCC.fa, centerH)
                            ctx.quadraticCurveTo(cX1, centerH, cX1, centerH - pCC.fv)
                        } else if (px1 > cX1 + 2) {
                            ctx.lineTo(px1, centerH + pCC.fv)
                            ctx.quadraticCurveTo(px1, centerH, px1 - pCC.fa, centerH)
                            ctx.lineTo(cX1 + rt, centerH)
                            ctx.arcTo(cX1, centerH, cX1, centerH - rt, rt)
                        }
                    } else {
                        ctx.lineTo(cX2, centerH - rt)
                        ctx.arcTo(cX2, centerH, cX2 - rt, centerH, rt)
                        ctx.lineTo(cX1 + rt, centerH)
                        ctx.arcTo(cX1, centerH, cX1, centerH - rt, rt)
                    }
                    ctx.lineTo(cX1, armT + fv)
                    ctx.quadraticCurveTo(cX1, armT, cX1 - fa, armT)
                }
                if (isTop && leftActive) {
                    ctx.lineTo(lX2 + faL, armT)
                } else {
                    ctx.lineTo(armT + r, armT)
                }
            }
        }
    }

    // Bar background rectangle.
    // "bar" mode   → blurBackground fill + border (pair with Hyprland blur layerrule)
    // "island" mode → transparent; islands carry their own gradient fill + border
    // "shell" mode  → transparent, sized to bar._shellActiveThickness (fits the
    //                 modules) and flush against the active screen edge
    //                 (top/bottom) — modules live inside that edge's band
    //                 itself, not as a separate bar inset past it. The other
    //                 3 edges of the frame stay at the decorative
    //                 Config.shellArmThickness (see shellFrame above).
    //                 shellFrame already paints the arm's fill/border; each
    //                 module keeps its own island pill background on top.
    //                 No left/right/center split — every module (leftGroup +
    //                 center group + rightGroup below) lives in this one strip.
    Rectangle {
        id: barBg
        readonly property bool _shellHorizontal: bar._shellMode && bar._isHorizontal
        readonly property bool _shellVertical:   bar._shellMode && !bar._isHorizontal
        anchors {
            left:  _shellHorizontal ? parent.left : (_shellVertical ? (bar._isLeft ? parent.left : undefined) : parent.left)
            right: _shellHorizontal ? parent.right : (_shellVertical ? (bar._isRight ? parent.right : undefined) : parent.right)
            top:    _shellHorizontal ? undefined : parent.top
            bottom: _shellHorizontal ? undefined : parent.bottom
            leftMargin:  bar._isHorizontal ? (Config.barMode === "shell" ? Config.shellModuleSideMargin : bar._fixedMode ? 0 : Config.outerMarginSide) : 0
            rightMargin: bar._isHorizontal ? (Config.barMode === "shell" ? Config.shellModuleSideMargin : bar._fixedMode ? 0 : Config.outerMarginSide) : 0
            topMargin:    0
            bottomMargin: 0
        }
        x: _shellVertical ? (bar._isRight ? (parent.width - width) : 0) : 0
        y: _shellHorizontal ? (bar._isBottom ? (parent.height - height) : 0) : 0

        // Shell mode only anchors one edge, so height/width must be explicit —
        // matches bar._shellActiveThickness so modules sit exactly within the
        // active edge's band (see shellFrame's per-edge insets above).
        height: _shellHorizontal ? bar._shellActiveThickness : undefined
        width:  _shellVertical   ? bar._shellActiveThickness : undefined
        color:        Config.barMode === "bar" ? Theme.blurBackground : "transparent"
        border.color: Config.barMode === "bar"
            ? Qt.rgba(Config.barBorderColor.r, Config.barBorderColor.g,
                      Config.barBorderColor.b, Config.barBorderAlpha)
            : "transparent"
        border.width: Config.barMode === "bar" ? Config.barBorderWidth : 0
        // tri mode uses its own three sub-bar rectangles; barBg is invisible
        visible: Config.barMode !== "tri"
        topLeftRadius:     Config.barTopLeftRadius
        topRightRadius:    Config.barTopRightRadius
        bottomLeftRadius:  Config.barBottomLeftRadius
        bottomRightRadius: Config.barBottomRightRadius
        Behavior on color { ColorAnimation { duration: Config.hoverDuration } }
        Behavior on opacity { NumberAnimation { duration: 220; easing.type: Easing.OutCubic } }

        // Autohide slide: shift toward the anchored edge as bar fades out
        readonly property real _slideAmount: 8
        transform: Translate {
            y: {
                if (!bar._ahHidden && !bar._shellModHidden) return 0
                if (bar._isTop)    return bar._ahHidden ? -barBg._slideAmount
                                       : (bar._shellModHidden ? -barBg._slideAmount : 0)
                if (bar._isBottom) return bar._ahHidden ? barBg._slideAmount
                                       : (bar._shellModHidden ? barBg._slideAmount  : 0)
                return 0
            }
            x: {
                if (!bar._ahHidden) return 0
                if (bar._isLeft)  return -barBg._slideAmount
                if (bar._isRight) return  barBg._slideAmount
                return 0
            }
            Behavior on y { NumberAnimation { duration: 220; easing.type: Easing.OutCubic } }
            Behavior on x { NumberAnimation { duration: 220; easing.type: Easing.OutCubic } }
        }
        // Opacity driven by both autohide and shell-module autohide
        opacity: (bar._ahHidden || bar._shellModHidden) ? 0.0 : 1.0

        // Shell-module auto-hide: reveal modules on hover, restart timer on leave
        HoverHandler {
            enabled: bar._shellModAhEnabled
            onHoveredChanged: {
                if (hovered) {
                    _shellModHideTimer.stop()
                    if (bar._shellModHidden) bar._shellModHidden = false
                } else {
                    if (!bar.anyPanelOpen) _shellModHideTimer.restart()
                }
            }
        }

        // Gradient child — only visible when barRectBgStyle === "gradient" in bar mode
        Rectangle {
            anchors {
                fill: parent
                // Sit inside the parent's border ring so the border stays visible
                // over the gradient fill — gradient mode keeps the user's border
                // width + alpha just like glass.
                margins: parent.border.width
            }
            topLeftRadius:     parent.topLeftRadius
            topRightRadius:    parent.topRightRadius
            bottomLeftRadius:  parent.bottomLeftRadius
            bottomRightRadius: parent.bottomRightRadius
            visible: Config.barMode === "bar" && Config.barRectBgStyle === "gradient"
            opacity: 1.0
            gradient: Gradient {
                orientation: Gradient.Vertical
                GradientStop { position: 0.0; color: Theme.cScrim }
                GradientStop { position: 0.5; color: Theme.cInversePrimary }
                GradientStop { position: 1.0; color: Theme.cScrim }
            }
            Behavior on opacity { NumberAnimation { duration: Config.hoverDuration } }
        }
    }

    // ── Island component ─────────────────────────────────────────────────────
    //  Pill-shaped group container. moduleHeight floats islands inside barHeight:
    //    if moduleHeight < barHeight → natural top/bottom gap within the panel strip.
    //  bgOverride: -1 = use Config opacity settings; ≥0 = force specific opacity.
    component Island: Item {
        id: isl
        default property alias content: innerRow.data
        property bool   visible_:  true
        property real   bgOverride: -1
        property string bgType: ""
        visible: visible_ && innerRow.implicitWidth > 0

        implicitWidth:  innerRow.implicitWidth
        implicitHeight: Config.moduleHeight

        // The disc pill scales with Config.mediaThumbSize: the fill/border
        // overhang (or shrink) vertically via margins so the painted pill is
        // always a thumbSize-sized CIRCLE while the island item itself keeps
        // moduleHeight — rows stay aligned no matter how big the disc grows.
        readonly property real _discOverhang: bgType === "mediadisc"
            ? (Config.moduleHeight - innerRow.implicitHeight) / 2 : 0

        readonly property color _effectiveBgColor: {
            switch (bgType) {
                case "workspace":    return Config.wsBgColor
                case "grouped":      return Config.groupedBgColor
                case "leftgroup":    return Config.groupedBgColor
                case "rightgroup":   return Config.groupedBgColor
                case "ungrouped":    return Config.ungroupedBgColor
                case "clockdate":    return Config.ungroupedBgColor
                case "weatherbat":   return Config.ungroupedBgColor
                case "startmenu":    return Config.startMenuBgColor
                case "media":        return Config.mediaBgColor
                case "mediadisc":    return Config.mediaBgColor
                case "cava":         return Config.cavaBgColor
                case "distro":       return Config.distroBgColor
                case "tray":         return Config.trayBgColor
                case "activewindow": return Config.activeWindowBgColor
                default:             return Theme.cOnSecondary
            }
        }

        readonly property real _effectiveBgOpacity: {
            switch (bgType) {
                case "workspace":    return Config.wsBgOpacity
                case "grouped":      return Config.groupedBgOpacity
                case "leftgroup":    return Config.leftGroupBgOpacity
                case "rightgroup":   return Config.rightGroupBgOpacity
                case "ungrouped":    return Config.ungroupedBgOpacity
                case "clockdate":    return Config.clockDateBgOpacity
                case "weatherbat":   return Config.weatherBatBgOpacity
                case "startmenu":    return Config.startMenuBgOpacity
                case "media":        return Config.mediaBgOpacity
                case "mediadisc":    return Config.mediaBgOpacity
                case "cava":         return Config.cavaBgOpacity
                case "distro":       return Config.distroBgOpacity
                case "tray":         return Config.trayBgOpacity
                case "activewindow": return Config.activeWindowBgOpacity
                default:             return bgOverride > -0.5 ? bgOverride
                    : (Config.barMode === "bar" ? Config.islandBgOpacityBar : Config.islandBgOpacityIsland)
            }
        }

        readonly property real _bgOpacity: _effectiveBgOpacity

        // Per-island border on/off — keyed by bgType so each group's pill
        // border toggles independently (all share islandBorder width + alpha).
        // "workspace" is handled by the border Rectangle below (its ring lives
        // in Workspaces.qml, gated by Config.borderWs).
        readonly property bool _borderOn: {
            switch (bgType) {
                case "clockdate":  return Config.borderClockDate
                case "weatherbat": return Config.borderWeatherBat
                case "leftgroup":  return Config.borderLeftGroup
                case "rightgroup": return Config.borderRightGroup
                case "startmenu":  return Config.borderStartMenu
                case "media":      return Config.borderMedia
                case "mediadisc":  return Config.borderMedia
                case "cava":       return Config.borderCava
                case "distro":     return Config.borderDistro
                default:           return true
            }
        }

        Rectangle {
            id: islFill
            anchors { fill: parent; topMargin: isl._discOverhang; bottomMargin: isl._discOverhang }
            radius: isl.bgType === "mediadisc" ? width / 2 : Config.islandRadius
            color: "transparent"
            clip: true
            z: 0

            Rectangle {
                anchors.fill: parent; radius: parent.radius
                visible: Config.islandBgStyle === "flat" && isl.bgType !== "workspace"
                color: Qt.rgba(isl._effectiveBgColor.r, isl._effectiveBgColor.g,
                               isl._effectiveBgColor.b, isl._bgOpacity)
                Behavior on color { ColorAnimation { duration: Config.hoverDuration } }
            }
            Rectangle {
                anchors.fill: parent; radius: parent.radius
                visible: Config.islandBgStyle === "gradient" && isl.bgType !== "workspace"
                opacity: isl._bgOpacity
                gradient: Gradient {
                    orientation: Gradient.Vertical
                    GradientStop { position: 0.0; color: Theme.cInversePrimary }
                    GradientStop { position: 0.35; color: isl.bgType === "startmenu" ? Theme.cSurfaceTint : Theme.cOnSecondary }
                    GradientStop { position: 0.7; color: isl.bgType === "startmenu" ? Theme.cSurfaceTint : Theme.cOnSecondary }
                    GradientStop { position: 1.0; color: Theme.cInversePrimary }
                }
                Behavior on opacity { NumberAnimation { duration: Config.hoverDuration } }
            }
        }

        Rectangle {
            anchors { fill: parent; topMargin: isl._discOverhang; bottomMargin: isl._discOverhang }
            radius: isl.bgType === "mediadisc" ? width / 2 : Config.islandRadius
            color: "transparent"
            border.width: isl.bgType === "workspace" ? 0 : (isl._borderOn ? Config.islandBorder : 0)
            border.color: Qt.rgba(Config.islandBorderColor.r, Config.islandBorderColor.g,
                                  Config.islandBorderColor.b, Config.islandBorderAlpha)
            z: 1
        }

        Row {
            id: innerRow
            anchors.centerIn: parent
            spacing: Config.groupedSpacing
            z: 2
        }
    }

    // ── Root layout ─────────────────────────────────────────────────────────
    Item {
        id: barLayout
        anchors {
            left:   barBg.left
            right:  barBg.right
            top:    barBg.top
            bottom: barBg.bottom
        }
        Behavior on opacity { NumberAnimation { duration: 220; easing.type: Easing.OutCubic } }
        // Mirror barBg opacity so both fade together
        opacity: (bar._ahHidden || bar._shellModHidden) ? 0.0 : 1.0
        readonly property int _minGap: 4
        property bool _mediaActive: MediaPlayerState.anyPlaying || MediaPlayerState.active
        readonly property real _leftEdge:   Config.barMode === "island" ? (Config.islandSpacing + Config.barEdgePaddingLeft)  : Config.barPad
        readonly property real _rightEdge:  Config.barMode === "island" ? (Config.islandSpacing + Config.barEdgePaddingRight) : Config.barPad
        readonly property real _centerX:    width / 2
        readonly property real _leftMaxRight: _centerX - _minGap
        readonly property real _rightMinLeft: _centerX + _minGap
        readonly property real mediaMaxWidth: {
            const leftRowNaturalW = leftGroup.implicitWidth
            const leftRowX = _leftEdge
            const leftRowRight = leftRowX + leftRowNaturalW
            if (leftRowRight <= _leftMaxRight) return -1
            const budget = _leftMaxRight - leftRowX
            return Math.max(0, budget)
        }
        readonly property real rightMaxWidth: {
            const rightRowNaturalW = rightGroup.implicitWidth
            const rightRowX = width - _rightEdge - rightRowNaturalW
            if (rightRowX >= _rightMinLeft) return -1
            const budget = width - _rightEdge - _rightMinLeft
            return Math.max(0, budget)
        }

        // ── LEFT GROUP ─────────────────────────────────────────────────────────
        Row {
            id: leftGroup
            visible: bar._isHorizontal && Config.barMode !== "tri" && !bar._shellMode
            anchors {
                left: parent.left
                leftMargin: barLayout._leftEdge
                verticalCenter: parent.verticalCenter
            }
            spacing: Config.islandSpacing

            Island { bgType: "workspace"; visible_: Config.showWorkspaces; Modules.Workspaces {} }

            Island {
                bgType: "mediadisc"
                visible_: Config.showMediaPlayer
                Modules.MediaDisc {}
            }
            Island {
                bgType: "media"
                visible_: Config.showMediaPlayer
                Modules.MediaPlayer {
                    id: mp1
                    mediaMaxW: barLayout.mediaMaxWidth
                    property bool mediaActive: MediaPlayerState.active
                }
            }
            
            Island {
                bgType: "leftgroup"
                visible_: Config.showNotifications || Config.showWallpaper || Config.showOverview || Config.showWeb
                Modules.Notifications { visible: Config.showNotifications }
                Modules.WallpaperBtn  { visible: Config.showWallpaper }
                Modules.OverviewBtn   { visible: Config.showOverview }
                Modules.WebBtn        { visible: Config.showWeb }
            }
        }

        // ── CENTER GROUP ───────────────────────────────────────────────────────
        Row {
            visible: bar._isHorizontal && Config.barMode !== "tri" && !bar._shellMode
            anchors.centerIn: parent
            spacing: Config.islandSpacing

            Island { bgType: "cava";     visible_: Config.showCava && (!Config.cavaAutoHide || barLayout._mediaActive); Modules.Cava { id: cavaLeft; side: "left" } }
            Island { bgType: "clockdate"; visible_: Config.showClock; Modules.Clock {} }
            Island {
                bgType: "distro"
                visible_: Config.showDistro
                bgOverride: Config.ccTransparentBg ? 0.0 : -1
                Modules.ControlCenter {}
            }
            Island { bgType: "clockdate"; visible_: Config.showDate;  Modules.DateDisplay {} }
            Island { bgType: "cava";     visible_: Config.showCava && (!Config.cavaAutoHide || barLayout._mediaActive); Modules.Cava { id: cavaRight; side: "right" } }
        }

        // ── RIGHT GROUP ────────────────────────────────────────────────────────
        // ── RIGHT GROUP ────────────────────────────────────────────────────────
        Row {
            id: rightGroup
            visible: bar._isHorizontal && Config.barMode !== "tri" && !bar._shellMode
            anchors {
                right: parent.right
                rightMargin: barLayout._rightEdge
                verticalCenter: parent.verticalCenter
            }
            spacing: Config.islandSpacing
            layoutDirection: Qt.RightToLeft
            Island { bgType: "startmenu"; Modules.StartMenu {} }
            Island {
                bgType: "weatherbat"
                visible_: Config.showBattery || Config.showWeather
                Modules.Weather { visible: Config.showWeather }
                Modules.Battery { visible: Config.showBattery }
            }

            Island {
                bgType: "rightgroup"
                visible_: Config.showUpdates || Config.showPowerProfiles || Config.showIdleInhibitor || Config.showTray
                Modules.Updates       { visible: Config.showUpdates }
                Modules.IdleInhibitor { visible: Config.showIdleInhibitor }
                Modules.PowerProfiles { visible: Config.showPowerProfiles }
                Modules.SystemTray { visible: Config.showTray; rootWindow: bar }
            }
            Island { bgType: "activewindow"; visible_: Config.showWindow; Modules.ActiveWindow {} }
        }

        // ── TRI LEFT BAR (tri mode only — shell mode uses shellLeftPW below) ──
        Rectangle {
            id: triLeft
            visible: bar._isHorizontal && Config.barMode === "tri"
            // Animate hide/show with opacity + slide from the left edge
            readonly property bool _shown: !bar._triLeftAhHidden || bar._triLeftPinned
            opacity: _shown ? 1.0 : 0.0
            Behavior on opacity { NumberAnimation { duration: 200; easing.type: Easing.OutCubic } }
            transform: Translate {
                x: triLeft._shown ? 0 : -10
                Behavior on x { NumberAnimation { duration: 200; easing.type: Easing.OutCubic } }
            }
            anchors {
                left:           parent.left
                leftMargin:     Config.triModuleSideMargin
                verticalCenter: parent.verticalCenter
            }
            height:       Config.barHeight
            implicitWidth: triLeftRow.implicitWidth
                           + Config.barPad * 2
            topLeftRadius:     Config.barTopLeftRadius
            topRightRadius:    Config.triLeftTopRightRadius
            bottomLeftRadius:  Config.barBottomLeftRadius
            bottomRightRadius: Config.triLeftBottomRightRadius
            color:         Theme.blurBackground
            border.width:  Config.barBorderWidth
            border.color:  Qt.rgba(Config.barBorderColor.r,
                                   Config.barBorderColor.g,
                                   Config.barBorderColor.b,
                                   Config.barBorderAlpha)
            clip: false
            Behavior on color { ColorAnimation { duration: Config.hoverDuration } }

            HoverHandler {
                id: triLeftHover
                // Opacity-0 island still takes hover; gate so only the thin
                // hotspot strip can reveal while auto-hidden.
                enabled: !bar._triLeftAhHidden
                onHoveredChanged: {
                    if (!bar._triLeftAhEnabled) return
                    if (hovered) {
                        triLeftHideTimer.stop()
                        if (bar._triLeftAhHidden) {
                            bar._triLeftAhHidden = false
                        }
                    } else {
                        if (!bar._triLeftPinned) triLeftHideTimer.restart()
                    }
                }
            }

            Rectangle {
                anchors {
                    fill: parent
                    // Sit inside the parent's border ring so the border stays
                    // visible over the gradient fill — gradient mode keeps the
                    // user's border width + alpha just like glass.
                    margins: parent.border.width
                }
                topLeftRadius:     parent.topLeftRadius
                topRightRadius:    parent.topRightRadius
                bottomLeftRadius:  parent.bottomLeftRadius
                bottomRightRadius: parent.bottomRightRadius
                visible: Config.barRectBgStyle === "gradient"
                opacity: 1.0
                gradient: Gradient {
                    orientation: Gradient.Vertical
                    GradientStop { position: 0.0; color: Theme.cScrim }
                    GradientStop { position: 0.5; color: Theme.cInversePrimary }
                    GradientStop { position: 1.0; color: Theme.cScrim }
                }
                Behavior on opacity { NumberAnimation { duration: Config.hoverDuration } }
            }

            Row {
                id: triLeftRow
                anchors {
                    left:           parent.left
                    leftMargin:     Config.barPad
                    verticalCenter: parent.verticalCenter
                }
                spacing: Config.islandSpacing

                Island { bgType: "workspace"; visible_: Config.showWorkspaces; Modules.Workspaces {} }
                Island {
                    bgType: "mediadisc"
                    visible_: Config.showMediaPlayer
                    Modules.MediaDisc {}
                }
                Island {
                    bgType: "media"
                    visible_: Config.showMediaPlayer
                    Modules.MediaPlayer {
                        id: mp2
                        mediaMaxW: {
                            const gap = 4
                            const leftRight = triLeft.x + triLeft.width
                            const centerLeft = Config.barMode === "shell" ? shellCenter.x : triCenter.x
                            const available = centerLeft - leftRight - gap
                            if (available >= 0) return -1
                            return Math.max(0, triLeft.width + available - (Config.barPad * 2))
                        }
                    }
                }
                Island {
                    bgType: "leftgroup"
                    visible_: Config.showNotifications || Config.showWallpaper || Config.showOverview || Config.showWeb
                    Modules.Notifications { visible: Config.showNotifications }
                    Modules.WallpaperBtn  { visible: Config.showWallpaper }
                    Modules.OverviewBtn   { visible: Config.showOverview }
                    Modules.WebBtn        { visible: Config.showWeb }
                }
            }
        }

        // ── FIXED LEFT MODULES (fixed mode — integrated into shell arm) ─────
        Item {
            id: fixedLeft
            visible: bar._isHorizontal && bar._fixedMode
            readonly property bool _shown: !bar._triLeftAhHidden || bar._triLeftPinned
            opacity: _shown ? 1.0 : 0.0
            Behavior on opacity { NumberAnimation { duration: 200; easing.type: Easing.OutCubic } }
            transform: Translate {
                y: fixedLeft._shown ? 0 : (bar._isTop ? -10 : 10)
                Behavior on y { NumberAnimation { duration: 200; easing.type: Easing.OutCubic } }
            }
            x: Config.shellArmThickness
            y: bar._isTop ? Config.shellArmThickness : (parent.height - height - Config.shellArmThickness)
            height: Config.moduleHeight + Config.barPad
            implicitWidth: fixedLeftRow.implicitWidth + Config.barPad * 2

            HoverHandler {
                enabled: !bar._triLeftAhHidden
                onHoveredChanged: {
                    if (!bar._triLeftAhEnabled) return
                    if (hovered) {
                        triLeftHideTimer.stop()
                        if (bar._triLeftAhHidden) bar._triLeftAhHidden = false
                    } else {
                        if (!bar._triLeftPinned) triLeftHideTimer.restart()
                    }
                }
            }

            Row {
                id: fixedLeftRow
                anchors {
                    left:       parent.left
                    leftMargin: Config.barPad
                    top:        parent.top
                    topMargin:  bar._isTop ? 0 : Config.barPad
                }
                spacing: Config.islandSpacing
                onImplicitWidthChanged: if (bar._fixedMode) shellFrame.requestPaint()

                Island { bgType: "workspace"; visible_: Config.showWorkspaces; Modules.Workspaces {} }
                Island {
                    bgType: "mediadisc"
                    visible_: Config.showMediaPlayer
                    Modules.MediaDisc {}
                }
                Island {
                    bgType: "media"
                    visible_: Config.showMediaPlayer
                    Modules.MediaPlayer {}
                }
                Island {
                    bgType: "leftgroup"
                    visible_: Config.showNotifications || Config.showWallpaper || Config.showOverview || Config.showWeb
                    Modules.Notifications { visible: Config.showNotifications }
                    Modules.WallpaperBtn  { visible: Config.showWallpaper }
                    Modules.OverviewBtn   { visible: Config.showOverview }
                    Modules.WebBtn        { visible: Config.showWeb }
                }
            }
        }

        // ── SHELL CENTER MODULES ───────────────────────────────────────────
        Item {
            id: shellCenter
            visible: bar._isHorizontal && bar._shellMode
            // Animate hide/show with opacity + vertical slide
            readonly property bool _shown: !bar._triCenterAhHidden || bar._triCenterPinned
            opacity: _shown ? 1.0 : 0.0
            Behavior on opacity { NumberAnimation { duration: 200; easing.type: Easing.OutCubic } }
            transform: Translate {
                y: shellCenter._shown ? 0 : (bar._isTop ? -10 : 10)
                Behavior on y { NumberAnimation { duration: 200; easing.type: Easing.OutCubic } }
            }
            anchors {
                horizontalCenter: parent.horizontalCenter
            }
            y: bar._isTop ? Config.shellArmThickness : (parent.height - height - Config.shellArmThickness)
            // Center island hugs the shell arm: content sits flush with the arm's
            // inner border (edge-side pad = 0), barPad only on the far side + sides.
            // So depth = moduleHeight + ONE barPad (not the full 2*barPad strip),
            // offset off the active edge by Shell Pad. Frame carve matches.
            height: Config.moduleHeight + Config.barPad
            implicitWidth: shellCenterRow.implicitWidth
                           + Config.barPad * 2

            HoverHandler {
                // While auto-hidden the island is only opacity-0 — without
                // this gate its own footprint (island-sized!) still takes
                // hover and reveals it, defeating the thin hotspot strip.
                enabled: !bar._triCenterAhHidden
                onHoveredChanged: {
                    if (!bar._triCenterAhEnabled) return
                    if (hovered) {
                        triCenterHideTimer.stop()
                        if (bar._triCenterAhHidden) bar._triCenterAhHidden = false
                    } else {
                        if (!bar._triCenterPinned) triCenterHideTimer.restart()
                    }
                }
            }

            Row {
                id: shellCenterRow
                anchors {
                    horizontalCenter: parent.horizontalCenter
                    top:        parent.top
                    topMargin:  bar._isTop ? 0 : Config.barPad
                }
                spacing: Config.islandSpacing
                onImplicitWidthChanged: shellFrame.requestPaint()

                Island { bgType: "cava";      visible_: Config.showCava && (!Config.cavaAutoHide || barLayout._mediaActive); Modules.Cava { id: cavaLeftS; side: "left" } }
                Island { bgType: "clockdate"; visible_: Config.showClock; Modules.Clock {} }
                Island {
                    bgType: "distro"
                    visible_: Config.showDistro
                    bgOverride: Config.ccTransparentBg ? 0.0 : -1
                    Modules.ControlCenter {}
                }
                Island { bgType: "clockdate"; visible_: Config.showDate;  Modules.DateDisplay {} }
                Island { bgType: "cava";      visible_: Config.showCava && (!Config.cavaAutoHide || barLayout._mediaActive); Modules.Cava { id: cavaRightS; side: "right" } }
            }
        }

        // ── TRI CENTER BAR ─────────────────────────────────────────────────
        Rectangle {
            id: triCenter
            visible: bar._isHorizontal && Config.barMode === "tri"
            // Animate hide/show with opacity + vertical slide
            readonly property bool _shown: !bar._triCenterAhHidden || bar._triCenterPinned
            opacity: _shown ? 1.0 : 0.0
            Behavior on opacity { NumberAnimation { duration: 200; easing.type: Easing.OutCubic } }
            transform: Translate {
                y: triCenter._shown ? 0 : (bar._isTop ? -10 : 10)
                Behavior on y { NumberAnimation { duration: 200; easing.type: Easing.OutCubic } }
            }
            anchors {
                horizontalCenter: parent.horizontalCenter
                verticalCenter:   parent.verticalCenter
            }
            height: Config.barHeight
            implicitWidth: triCenterRow.implicitWidth
                           + Config.barPad * 2
            topLeftRadius:     Config.triCenterTopLeftRadius
            topRightRadius:    Config.triCenterTopRightRadius
            bottomLeftRadius:  Config.triCenterBottomLeftRadius
            bottomRightRadius: Config.triCenterBottomRightRadius
            color:        Theme.blurBackground
            border.width: Config.barBorderWidth
            border.color: Qt.rgba(Config.barBorderColor.r,
                                   Config.barBorderColor.g,
                                   Config.barBorderColor.b,
                                   Config.barBorderAlpha)
            Behavior on color { ColorAnimation { duration: Config.hoverDuration } }

            HoverHandler {
                id: triCenterHover
                // Same opacity-0 hover leak as shellCenter — the hotspot
                // strip owns reveal while hidden.
                enabled: !bar._triCenterAhHidden
                onHoveredChanged: {
                    if (!bar._triCenterAhEnabled) return
                    if (hovered) {
                        triCenterHideTimer.stop()
                        if (bar._triCenterAhHidden) {
                            bar._triCenterAhHidden = false
                        }
                    } else {
                        if (!bar._triCenterPinned) triCenterHideTimer.restart()
                    }
                }
            }

            Rectangle {
                anchors {
                    fill: parent
                    // Sit inside the parent's border ring so the border stays
                    // visible over the gradient fill — gradient mode keeps the
                    // user's border width + alpha just like glass.
                    margins: parent.border.width
                }
                topLeftRadius:     parent.topLeftRadius
                topRightRadius:    parent.topRightRadius
                bottomLeftRadius:  parent.bottomLeftRadius
                bottomRightRadius: parent.bottomRightRadius
                visible: Config.barRectBgStyle === "gradient"
                opacity: 1.0
                gradient: Gradient {
                    orientation: Gradient.Vertical
                    GradientStop { position: 0.0; color: Theme.cScrim }
                    GradientStop { position: 0.5; color: Theme.cInversePrimary }
                    GradientStop { position: 1.0; color: Theme.cScrim }
                }
                Behavior on opacity { NumberAnimation { duration: Config.hoverDuration } }
            }

            Row {
                id: triCenterRow
                anchors {
                    left:           parent.left
                    leftMargin:     Config.barPad
                    verticalCenter: parent.verticalCenter
                }
                spacing: Config.islandSpacing

                Island { bgType: "cava";      visible_: Config.showCava && (!Config.cavaAutoHide || barLayout._mediaActive); Modules.Cava { id: cavaLeftV; side: "left" } }
                Island { bgType: "clockdate"; visible_: Config.showClock; Modules.Clock {} }
                Island {
                    bgType: "distro"
                    visible_: Config.showDistro
                    bgOverride: Config.ccTransparentBg ? 0.0 : -1
                    Modules.ControlCenter {}
                }
                Island { bgType: "clockdate"; visible_: Config.showDate;  Modules.DateDisplay {} }
                Island { bgType: "cava";      visible_: Config.showCava && (!Config.cavaAutoHide || barLayout._mediaActive); Modules.Cava { id: cavaRightV; side: "right" } }
            }
        }

        // ── FIXED RIGHT MODULES (fixed mode — integrated into shell arm) ────
        Item {
            id: fixedRight
            visible: bar._isHorizontal && bar._fixedMode
            readonly property bool _shown: !bar._triRightAhHidden || bar._triRightPinned
            opacity: _shown ? 1.0 : 0.0
            Behavior on opacity { NumberAnimation { duration: 200; easing.type: Easing.OutCubic } }
            transform: Translate {
                y: fixedRight._shown ? 0 : (bar._isTop ? -10 : 10)
                Behavior on y { NumberAnimation { duration: 200; easing.type: Easing.OutCubic } }
            }
            x: parent.width - width - Config.shellArmThickness
            y: bar._isTop ? Config.shellArmThickness : (parent.height - height - Config.shellArmThickness)
            height: Config.moduleHeight + Config.barPad
            implicitWidth: fixedRightRow.implicitWidth + Config.barPad * 2

            HoverHandler {
                enabled: !bar._triRightAhHidden
                onHoveredChanged: {
                    if (!bar._triRightAhEnabled) return
                    if (hovered) {
                        triRightHideTimer.stop()
                        if (bar._triRightAhHidden) bar._triRightAhHidden = false
                    } else {
                        if (!bar._triRightPinned) triRightHideTimer.restart()
                    }
                }
            }

            Row {
                id: fixedRightRow
                anchors {
                    right:       parent.right
                    rightMargin: Config.barPad
                    top:        parent.top
                    topMargin:  bar._isTop ? 0 : Config.barPad
                }
                spacing: Config.islandSpacing
                layoutDirection: Qt.RightToLeft
                onImplicitWidthChanged: if (bar._fixedMode) shellFrame.requestPaint()

                Island { bgType: "startmenu"; Modules.StartMenu {} }
                Island {
                    bgType: "weatherbat"
                    visible_: Config.showBattery || Config.showWeather
                    Modules.Weather { visible: Config.showWeather }
                    Modules.Battery { visible: Config.showBattery }
                }
                Island {
                    bgType: "rightgroup"
                    visible_: Config.showUpdates || Config.showPowerProfiles || Config.showIdleInhibitor || Config.showTray
                    Modules.Updates       { visible: Config.showUpdates }
                    Modules.IdleInhibitor { visible: Config.showIdleInhibitor }
                    Modules.PowerProfiles { visible: Config.showPowerProfiles }
                    Modules.SystemTray { visible: Config.showTray; rootWindow: bar }
                }
                Island { bgType: "activewindow"; visible_: Config.showWindow; Modules.ActiveWindow {} }
            }
        }

        // ── TRI RIGHT BAR (tri mode only — shell mode uses shellRightPW below) ──
        Rectangle {
            id: triRight
            visible: bar._isHorizontal && Config.barMode === "tri"
            // Animate hide/show with opacity + slide from the right edge
            readonly property bool _shown: !bar._triRightAhHidden || bar._triRightPinned
            opacity: _shown ? 1.0 : 0.0
            Behavior on opacity { NumberAnimation { duration: 200; easing.type: Easing.OutCubic } }
            transform: Translate {
                x: triRight._shown ? 0 : 10
                Behavior on x { NumberAnimation { duration: 200; easing.type: Easing.OutCubic } }
            }
            anchors {
                right:          parent.right
                rightMargin:    Config.triModuleSideMargin
                verticalCenter: parent.verticalCenter
            }
            height:       Config.barHeight
            implicitWidth: triRightRow.implicitWidth
                           + Config.barPad * 2
            topLeftRadius:     Config.triRightTopLeftRadius
            topRightRadius:    Config.barTopRightRadius
            bottomLeftRadius:  Config.triRightBottomLeftRadius
            bottomRightRadius: Config.barBottomRightRadius
            color:         Theme.blurBackground
            border.width:  Config.barBorderWidth
            border.color:  Qt.rgba(Config.barBorderColor.r,
                                   Config.barBorderColor.g,
                                   Config.barBorderColor.b,
                                   Config.barBorderAlpha)
            Behavior on color { ColorAnimation { duration: Config.hoverDuration } }

            HoverHandler {
                id: triRightHover
                // Opacity-0 island still takes hover; gate so only the thin
                // hotspot strip can reveal while auto-hidden.
                enabled: !bar._triRightAhHidden
                onHoveredChanged: {
                    if (!bar._triRightAhEnabled) return
                    if (hovered) {
                        triRightHideTimer.stop()
                        if (bar._triRightAhHidden) {
                            bar._triRightAhHidden = false
                        }
                    } else {
                        if (!bar._triRightPinned) triRightHideTimer.restart()
                    }
                }
            }

            Rectangle {
                anchors {
                    fill: parent
                    // Sit inside the parent's border ring so the border stays
                    // visible over the gradient fill — gradient mode keeps the
                    // user's border width + alpha just like glass.
                    margins: parent.border.width
                }
                topLeftRadius:     parent.topLeftRadius
                topRightRadius:    parent.topRightRadius
                bottomLeftRadius:  parent.bottomLeftRadius
                bottomRightRadius: parent.bottomRightRadius
                visible: Config.barRectBgStyle === "gradient"
                opacity: 1.0
                gradient: Gradient {
                    orientation: Gradient.Vertical
                    GradientStop { position: 0.0; color: Theme.cScrim }
                    GradientStop { position: 0.5; color: Theme.cInversePrimary }
                    GradientStop { position: 1.0; color: Theme.cScrim }
                }
                Behavior on opacity { NumberAnimation { duration: Config.hoverDuration } }
            }

            Row {
                id: triRightRow
                anchors {
                    right:          parent.right
                    rightMargin:    Config.barPad
                    verticalCenter: parent.verticalCenter
                }
                spacing: Config.islandSpacing
                layoutDirection: Qt.RightToLeft

                Island { bgType: "startmenu"; Modules.StartMenu {} }
                Island {
                    bgType: "weatherbat"
                    visible_: Config.showBattery || Config.showWeather
                    Modules.Weather { visible: Config.showWeather }
                    Modules.Battery { visible: Config.showBattery }
                }

                Island {
                    bgType: "rightgroup"
                    visible_: Config.showUpdates || Config.showPowerProfiles || Config.showIdleInhibitor || Config.showTray
                    Modules.Updates       { visible: Config.showUpdates }
                    Modules.IdleInhibitor { visible: Config.showIdleInhibitor }
                    Modules.PowerProfiles { visible: Config.showPowerProfiles }
                    Modules.SystemTray { visible: Config.showTray; rootWindow: bar }
                }
                Island { bgType: "activewindow"; visible_: Config.showWindow; Modules.ActiveWindow {} }
            }
        }

    // ── Hotspots for individual tri & shell panels ──
    PanelWindow {
        id: triLeftHotspot
        readonly property bool _fullscreen: bar._fullscreen
        visible: !bar._altHidden && !bar._manualHidden && (Config.barMode === "tri" || bar._shellMode) && bar._triLeftAhEnabled && bar._triLeftAhHidden && !_fullscreen
        screen: bar.screen

        WlrLayershell.layer:     bar._fixedMode ? WlrLayer.Overlay : WlrLayer.Top
        WlrLayershell.namespace: "quickshell:tri-left-autohide-hotspot"
        exclusionMode:           ExclusionMode.Ignore
        exclusiveZone:           0
        color:                   "transparent"

        anchors {
            top:    bar._isTop
            bottom: bar._isBottom
            left:   true
        }
        margins {
            left: Config.barMode === "shell" ? (Config.shellArmThickness + Config.shellModuleSideMargin)
                : bar._fixedMode ? Config.shellArmThickness
                : barLayout.mapToItem(null, triLeft.x, 0).x
        }
        implicitWidth:  Config.barMode === "shell" ? shellLeftPW.implicitWidth
                      : bar._fixedMode ? fixedLeft.implicitWidth
                      : triLeft.implicitWidth
        implicitHeight: 4

        HoverHandler {
            onHoveredChanged: {
                if (hovered && bar._triLeftAhEnabled) {
                    bar._triLeftAhHidden = false
                    triLeftHideTimer.stop()
                }
            }
        }
    }

    PanelWindow {
        id: triCenterHotspot
        readonly property bool _fullscreen: bar._fullscreen
        visible: !bar._altHidden && !bar._manualHidden && (Config.barMode === "tri" || bar._shellMode) && bar._triCenterAhEnabled && bar._triCenterAhHidden && !_fullscreen
        screen: bar.screen

        // Overlay (not Top): must sit above the Bottom-layer shell arm
        // reservation windows so the thin center strip keeps the hover.
        WlrLayershell.layer:     WlrLayer.Overlay
        WlrLayershell.namespace: "quickshell:tri-center-autohide-hotspot"
        exclusionMode:           ExclusionMode.Ignore
        exclusiveZone:           0
        color:                   "transparent"

        anchors {
            top:    bar._isTop
            bottom: bar._isBottom
            left:   true
        }
        // Screen-relative centering: the center island is always horizontally
        // centered, so derive the strip's margin from the screen width. The
        // old barLayout.mapToItem(...) dependency went stale while the bar
        // surface was unmapped (shell/tri autohide) and sized/positioned the
        // hotspot like the island itself instead of a thin edge strip.
        margins {
            left: Math.max(0, Math.round((screen.width  - implicitWidth) / 2))
        }
        implicitWidth:  bar._shellMode ? shellCenter.implicitWidth : triCenter.implicitWidth
        implicitHeight: 4

        HoverHandler {
            onHoveredChanged: {
                if (hovered && bar._triCenterAhEnabled) {
                    bar._triCenterAhHidden = false
                    triCenterHideTimer.stop()
                }
            }
        }
    }

    PanelWindow {
        id: triRightHotspot
        readonly property bool _fullscreen: bar._fullscreen
        visible: !bar._altHidden && !bar._manualHidden && (Config.barMode === "tri" || bar._shellMode) && bar._triRightAhEnabled && bar._triRightAhHidden && !_fullscreen
        screen: bar.screen

        WlrLayershell.layer:     bar._fixedMode ? WlrLayer.Overlay : WlrLayer.Top
        WlrLayershell.namespace: "quickshell:tri-right-autohide-hotspot"
        exclusionMode:           ExclusionMode.Ignore
        exclusiveZone:           0
        color:                   "transparent"

        anchors {
            top:    bar._isTop
            bottom: bar._isBottom
            left:   true
        }
        margins {
            left: Config.barMode === "shell" ? (bar.width - (Config.shellArmThickness + Config.shellModuleSideMargin) - shellRightPW.implicitWidth)
                : bar._fixedMode ? (bar.width - Config.shellArmThickness - fixedRight.implicitWidth)
                : barLayout.mapToItem(null, triRight.x, 0).x
        }
        implicitWidth:  Config.barMode === "shell" ? shellRightPW.implicitWidth
                      : bar._fixedMode ? fixedRight.implicitWidth
                      : triRight.implicitWidth
        implicitHeight: 4

        HoverHandler {
            onHoveredChanged: {
                if (hovered && bar._triRightAhEnabled) {
                    bar._triRightAhHidden = false
                    triRightHideTimer.stop()
                }
            }
        }
    }

        // ── VERTICAL BAR ──────────────────────────────────────────────────
        Column {
            visible: !bar._isHorizontal
            anchors {
                horizontalCenter: parent.horizontalCenter
                top: parent.top; bottom: parent.bottom
            }
            spacing: Config.islandSpacing
            padding: Config.outerMarginEdge

            Island { bgType: "workspace"; visible_: Config.showWorkspaces; Modules.Workspaces { vertical: true } }
            Item { implicitWidth: 1; implicitHeight: Config.islandSpacing * 2 }
            Island { visible_: Config.showClock; Modules.Clock {} }
            Item { implicitWidth: 1; implicitHeight: Config.islandSpacing * 2 }
            Island { bgType: "startmenu"; Modules.StartMenu {} }
        }
    }

    // Right-click menu row (simplified DockMenuBtn parity: label row with
    // hover tint, click emits triggered).
    component BarMenuBtn: Rectangle {
        id: _bmb
        property string label: ""
        signal triggered()
        width: parent ? parent.width : 180
        height: _bmbLabel.implicitHeight + 9
        radius: 6
        color: _bmbMa.containsMouse
               ? Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.15)
               : "transparent"
        Behavior on color { ColorAnimation { duration: 80 } }
        Text {
            id: _bmbLabel
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.leftMargin: 10
            anchors.rightMargin: 4
            anchors.verticalCenter: parent.verticalCenter
            text: _bmb.label
            font.pixelSize: 11
            color: Theme.cPrimary
            elide: Text.ElideRight
        }
        MouseArea {
            id: _bmbMa
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onClicked: _bmb.triggered()
        }
    }
}
