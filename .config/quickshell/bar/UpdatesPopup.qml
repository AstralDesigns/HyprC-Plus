import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Wayland
import Quickshell.Io

PanelWindow {
    id: win
    // ── Deferred-destroy animation pattern ──────────────────────────────
    property bool _stateVisible: UpdatesPopupState.visible
    Timer { id: _updExitDelay; interval: 220; repeat: false }
    visible: (_stateVisible || _updExitDelay.running) && !((Config.barMode === "fixed" && Config.fixedFusedPanels) && FusedPopups.fullscreen)
    color: "transparent"
    // Was unset, i.e. whatever layer PanelWindow defaults to. It publishes a
    // fused shape ("updates", right), so it has to sit on the fused family's
    // layer like every other panel — an implicit default here would silently
    // fall behind the backdrop the moment that layer moves.
    WlrLayershell.layer: FusedPopups.surfaceLayer

    readonly property bool _barAtBottom: Config.barPosition === "bottom"
    readonly property bool _fused: Config.barMode === "fixed" && Config.fixedFusedPanels
    readonly property real _barGap: _fused
        ? (Config.shellArmThickness + Config.moduleHeight + Config.barPad + FusedPopups.barEdgeGap)
        : Config.barMode === "fixed"
            ? (Config.shellArmThickness + Config.moduleHeight + Config.barPad + 4)
            : ((Config.barMode === "shell" ? (Config.shellArmThickness + Config.outerMarginTop) : Config.outerMarginTop) + Config.barHeight + 4)
    readonly property real _barGapBot: _fused
        ? (Config.shellArmThickness + Config.moduleHeight + Config.barPad + FusedPopups.barEdgeGap)
        : Config.barMode === "fixed"
            ? (Config.shellArmThickness + Config.moduleHeight + Config.barPad + 4)
            : ((Config.barMode === "shell" ? (Config.shellArmThickness + Config.outerMarginBottom) : Config.outerMarginBottom) + Config.barHeight + 4)
    readonly property real _panelMargin: (Config.barMode === "shell" || Config.barMode === "fixed") ? Config.popupSideMargin : Config.popupSideMargin * 2

    // StartMenu-style backdrop: full width, single bar-edge anchor, tall enough
    // to reach the far screen edge so the z:-1 backdrop catches a click anywhere.
    // A single vertical anchor (not top+bottom) keeps the surface a constant
    // height so it never stretches when the bar position toggles. The card is
    // pinned to the bar-side edge below.
    anchors { top: !_barAtBottom; bottom: _barAtBottom; left: true; right: true }
    margins {
        top:    _barAtBottom ? 0 : _barGap
        bottom: _barAtBottom ? _barGapBot : 0
    }
    implicitWidth: 320
    exclusionMode: ExclusionMode.Ignore
    implicitHeight: (screen ? screen.height : 1080)

    // ── HC store bootstrap, on network ──────────────────────────────────────
    // ~/.HCUpdates is the HyprC-Plus clone the update flow reads from, and it is
    // no longer shipped: the ISO used to rsync the maintainer's own mirror into
    // /etc/skel, which is how a damaged or stale store could reach every
    // machine. A device with no store just clones it from origin the moment a
    // link appears, so fresh live sessions, machines installed before the store
    // existed and a folder someone deleted all heal the same way. This is what
    // creates the store on a running desktop - an apply through Candy_Update.sh may
    // clone it too, and now does so in full - which is why hc-update-check.sh
    // stopped advertising it as a setup task: a scan that finds no store now says
    // nothing and waits for the clone, then requestRescan() below gets the normal
    // availability read without anyone starting an update.
    //
    // Full clone, not --depth 1: a shallow store keeps .git/shallow, sees only
    // commits past the boundary (measured here: 289 of 1314) and can fail a later
    // pull, which is what the probe's one-shot unshallow exists to undo.
    //
    // Gated with the bound-timer idiom from WeatherPopupState.qml:219 rather than
    // an edge detector: NetworkState.netType stays "offline" until its first nmcli
    // poll lands, so `running` cannot start without a link and every false -> true
    // flip restarts it. Boot-online, a reconnect and a manual toggle are then one
    // path. 15s because a clone that fails for link reasons (DNS not settled,
    // captive portal) retries on that beat until the store exists. A ~/.HCUpdates
    // that is there but isn't a repo - someone cleared its contents and left the
    // folder - can't be cloned into, so it is moved aside under a unique name
    // instead of blocking every later attempt. Nothing here deletes user data.
    readonly property bool _hcOnline: NetworkState.netType !== "offline"
    property bool _hcStoreWanted: true

    Timer {
        id: _hcStoreTimer
        interval: 15000
        repeat: true
        triggeredOnStart: true
        running: win._hcStoreWanted && win._hcOnline
        onTriggered: if (!_hcStoreCloneProc.running) _hcStoreCloneProc.running = true
    }

    Process {
        id: _hcStoreCloneProc
        command: ["bash", "-c",
            'S="$HOME/.HCUpdates"; [ -d "$S/.git" ] || { [ -e "$S" ] && mv "$S" "$S.stale-$(date +%s%N)"; git clone https://github.com/AstralDesigns/HyprC-Plus.git "$S"; }; ' +
            '[ -d "$S/.git" ] && echo ready']
        running: false
        stdout: StdioCollector {
            onStreamFinished: {
                if (text.trim() === "ready") {
                    win._hcStoreWanted = false
                    // That note is the probe's verdict, so ask it again rather
                    // than waiting out the next scan interval.
                    UpdatesPopupState.requestRescan()
                }
                _hcStoreCloneProc.running = false
            }
        }
        onExited: running = false
    }

    // ── Tracks whether Candy_Update.sh is alive in the OS, even across QS reloads ──
    property bool _hcScriptRunning: false
    // True while any phase of the HC update is active: launcher, script, agent build, hcproxy setup, state cleanup, recolor, or probe
    readonly property bool _hcBusy: _hcUpdateProc.running || _hcScriptRunning || _hcProxySetupProc.running || _hcStateClearProc.running || _hcReColorProc.running || _hcSentinelCheckProc.running

    // On every QS load (including reloads mid-update), probe the sentinel files
    // and process table so recovery and state transitions happen seamlessly.
    Component.onCompleted: _hcSentinelCheckProc.running = true
    on_StateVisibleChanged: {
        if (_stateVisible) {
            _dbSyncProbe.running = false
            _dbSyncProbe.running = true
        } else {
            _updExitDelay.restart()
        }
    }

    // Probe pacman database health ("ready"|"locked"|"syncing"|"empty").
    // The classification lives in hc-pacman-db.sh, not here, because the old
    // inline test decided "busy" by trying to take /run/hyprcandy-pacman-sync.lock
    // itself — and /run is 0755 root:root, so an unprivileged flock can never
    // open that file (rc 66), `! flock` was always true and the popup stayed
    // gated on every host including ones with five healthy sync dbs.
    // Fail-open mapping: anything unrecognised (script missing, no output, a
    // future token) means "ready", so no probe failure can ever strand the popup.
    Process {
        id: _dbSyncProbe
        command: ["bash", Config.scriptsDir + "/hc-pacman-db.sh"]
        running: false
        stdout: StdioCollector {
            onStreamFinished: {
                const t = text.trim().split("\n")[0].trim()
                UpdatesPopupState.dbState =
                    (t === "locked" || t === "syncing" || t === "empty") ? t : "ready"
                _dbSyncProbe.running = false
            }
        }
        // A probe that never exits must not hold the gate open either.
        onExited: _dbSyncProbe.running = false
    }
    Timer {
        interval: 2000; repeat: true
        running: win._stateVisible && (UpdatesPopupState.updateBlocked || UpdatesPopupState.dbNeedsSync)
        onTriggered: {
            if (!_dbSyncProbe.running) _dbSyncProbe.running = true
        }
    }

    MouseArea {
        anchors.fill: parent
        z: -1
        onClicked: UpdatesPopupState.close()
    }

    Rectangle {
        id: popRect
        anchors {
            right:  parent.right
            rightMargin:  win._panelMargin + 125
        }
        y: _barAtBottom ? (parent.height - height) : 0

        // Uniform gap, applied twice: once between the UI and the OnSecondary
        // card edge, once between the card edge and the blurred panel window.
        property real pad: 10

        width:  Math.max(240, col.implicitWidth + pad * 4)
        height: col.implicitHeight + pad * 4

        color: win._fused ? "transparent" : (Config.barRectBgStyle === "gradient" ? "transparent" : Theme.blurBackground)
        topLeftRadius:     (win._fused && !win._barAtBottom) ? Config.shellInnerRadius : 20
        topRightRadius:    (win._fused && !win._barAtBottom) ? Config.shellInnerRadius : 20
        bottomLeftRadius:  (win._fused && win._barAtBottom)  ? Config.shellInnerRadius : 20
        bottomRightRadius: (win._fused && win._barAtBottom)  ? Config.shellInnerRadius : 20
        border.width: win._fused ? 0 : Config.barBorderWidth

        Rectangle {
            anchors { fill: parent; margins: parent.border.width }
            radius: 20
            visible: !win._fused && Config.barRectBgStyle === "gradient"
            z: -1
            gradient: Gradient {
                orientation: Gradient.Vertical
                GradientStop { position: 0.0; color: Theme.cScrim }
                GradientStop { position: 0.5; color: Theme.cInversePrimary }
                GradientStop { position: 1.0; color: Theme.cScrim }
            }
        }

        // Publish off the *state*, not the window: the window stays mapped for
        // the 220 ms exit animation, so following its visibility left the
        // painted backdrop up long after the content had started fading out.
        function _syncFused() {
            const on = win._fused && win._stateVisible
            const sw = win.screen ? win.screen.width : 0
            if (on && sw <= 0) return   // unmapped: wait for onScreenChanged
            const sx = Math.round(sw - (win._panelMargin + 125) - width)
            FusedPopups.set("updates", "right", on, sx, width, height)
        }
        onWidthChanged: _syncFused()
        onHeightChanged: _syncFused()
        Connections {
            target: win
            function onVisibleChanged() { popRect._syncFused() }
            function on_StateVisibleChanged() { popRect._syncFused() }
            function onScreenChanged() { popRect._syncFused() }
            function on_FusedChanged() { popRect._syncFused() }
        }
        Connections {
            target: UpdatesPopupState
            function onHcHasUpdatesChanged() { popRect._syncFused() }
            function onStatusNoteChanged() { popRect._syncFused() }
        }
        Connections {
            target: FusedPopups
            function onClosedByFusion(id) { if (id === "updates") UpdatesPopupState.close() }
        }
        transform: Translate {
            y: win._fused ? (1.0 - popRect._fuseProg) * (win._barAtBottom ? 12 : -12) : 0
        }
        Component.onCompleted: _syncFused()
        Component.onDestruction: FusedPopups.set("updates", "right", false, 0, 0, 0)
        border.color: Qt.rgba(Config.barBorderColor.r, Config.barBorderColor.g,
                      Config.barBorderColor.b, Config.barBorderAlpha)

        // Fused: opacity and slide read the backdrop's own progress, so the two
        // are one clock rather than a 160ms fade and a 200ms slide that happen
        // to be aimed at the same state change. Scale is pinned while fused —
        // the shell never shrinks, so a 0.92→1.0 pop has nothing to match.
        readonly property real _fuseProg: win._fused ? FusedPopups.shapeProgress("updates") : 1.0
        opacity: win._fused ? popRect._fuseProg : (win._stateVisible ? 1.0 : 0.0)
        scale:   win._fused ? 1.0 : (win._stateVisible ? 1.0 : 0.92)
        transformOrigin: win._barAtBottom ? Item.BottomRight : Item.TopRight
        Behavior on opacity { enabled: !win._fused; NumberAnimation { duration: 200; easing.type: Easing.OutCubic } }
        Behavior on scale   { enabled: !win._fused; NumberAnimation { duration: 200; easing.type: Easing.OutCubic } }

        // Inner OnSecondary card: fills the blurred backdrop minus `pad`, and the
        // UI Column is laid out inside it with the same `pad` inset. The fill is
        // translucent (50 % alpha) so the blurred panel tone shows through.
        Rectangle {
            id: card
            anchors { fill: parent; margins: popRect.pad }
            radius: 14
            color: Qt.rgba(Theme.cOnSecondary.r, Theme.cOnSecondary.g,
                           Theme.cOnSecondary.b, 0.35)
            border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g,
                                  Theme.cPrimary.b, 0.2)
            clip: true

            Column {
                id: col
                anchors {
                    top: parent.top; left: parent.left; right: parent.right
                    topMargin: popRect.pad; bottomMargin: popRect.pad
                    leftMargin: popRect.pad; rightMargin: popRect.pad
                }
                spacing: 8

            // ════════════════════════════════════════════════════════════════
            // Section separator
            // ════════════════════════════════════════════════════════════════
            Rectangle {
                width: parent.width; height: 1
                color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.16)
            }
            
            // ════════════════════════════════════════════════════════════════
            // SECTION 1 — System Updates
            // ════════════════════════════════════════════════════════════════

            Row {
                spacing: 6
                anchors.horizontalCenter: parent.horizontalCenter
                Text {
                    text: UpdatesPopupState.hasUpdates ? "󰏖" : "󰏗"
                    color: UpdatesPopupState.hasUpdates ? Theme.cOnSurf : Theme.cSurfaceTint
                    font.family:    Config.fontFamily
                    font.pixelSize: Config.fontSize + 2
                    anchors.verticalCenter: parent.verticalCenter
                }
                Text {
                    text: UpdatesPopupState.hasUpdates ? "Updates Available" : "OS Is Up To Date"
                    color: Theme. cOnSurf
                    font.family:    Config.labelFont
                    font.pixelSize: Config.labelFontSize + 1
                    font.weight:    Font.Medium
                    anchors.verticalCenter: parent.verticalCenter
                }
                // Re-run arrow: shown when the OS is up to date, forces the system-update installer
                Text {
                    id: sysRerunBtn
                    visible: !UpdatesPopupState.hasUpdates && !_sysUpdateProc.running && !UpdatesPopupState.updateBlocked
                    text: "\u{F01DA}"   // re-run arrow (matches HC idle arrow)
                    color: sysRerunHover.containsMouse
                        ? Qt.rgba(Theme.cSurfaceTint.r, Theme.cSurfaceTint.g, Theme.cSurfaceTint.b, 0.75)
                        : Qt.rgba(Theme.cSurfaceTint.r, Theme.cSurfaceTint.g, Theme.cSurfaceTint.b, 0.35)
                    font.family:    Config.fontFamily
                    font.pixelSize: Config.fontSize + 2
                    anchors.verticalCenter: parent.verticalCenter
                    Behavior on color { ColorAnimation { duration: 120 } }
                    MouseArea {
                        id: sysRerunHover
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape:  Qt.PointingHandCursor
                        onClicked: if (!_sysUpdateProc.running && !UpdatesPopupState.updateBlocked) _sysUpdateProc.running = true
                    }
                }
            }

            Text {
                width: parent.width
                visible: UpdatesPopupState.updateBlocked && !_sysUpdateProc.running && !_hcBusy
                text: UpdatesPopupState.dbState === "syncing"
                    ? "Syncing package database… updates gated until complete."
                    : UpdatesPopupState.dbState === "locked"
                    ? "A pacman transaction is running… updates gated until it finishes."
                    : "Scanning for updates…"
                color: Theme.cOnSurfVar
                font.family: Config.labelFont
                font.pixelSize: Config.labelFontSize - 1
                horizontalAlignment: Text.AlignHCenter
                wrapMode: Text.WordWrap
            }

            // ── Why the card is empty ───────────────────────────────────────────
            // Offline and watchdog notes published by the scan owner. Kept out of
            // UpdatesPopupState.text deliberately: `text` is the package list that
            // renders whenever hasUpdates is true, so a status sentence written
            // there would replace real counts with a sentence.
            Text {
                width: parent.width
                visible: UpdatesPopupState.statusNote !== "" && !UpdatesPopupState.updateBlocked
                text: UpdatesPopupState.statusNote
                color: Theme.cOnSurfVar
                font.family: Config.labelFont
                font.pixelSize: Config.labelFontSize - 1
                horizontalAlignment: Text.AlignHCenter
                wrapMode: Text.WordWrap
            }

            // ── Database is missing and nothing is fixing it ──────────────────
            // A fresh install ships no /var/lib/pacman/sync at all, so the very
            // first scan legitimately sees zero updates. That is not a state to
            // gate on forever — the dispatcher's silent `pacman -Sy` can simply
            // fail (unreachable mirrors), and the user needs a button, not a
            // spinner. Runs the same root helper the ISO dispatcher uses.
            Rectangle {
                width:  parent.width
                height: 36
                radius: 10
                visible: (UpdatesPopupState.dbNeedsSync || UpdatesPopupState.dbSyncRunning)
                    && !_sysUpdateProc.running && !_hcBusy
                color: dbSyncHover.containsMouse
                    ? Qt.rgba(Theme.cInversePrimary.r, Theme.cInversePrimary.g, Theme.cInversePrimary.b, 0.35)
                    : Qt.rgba(Theme.cWc5.r, Theme.cWc5.g, Theme.cWc5.b, 0.35)
                border.width: 1
            	border.color: Qt.rgba(Theme.cScrim.r, Theme.cScrim.g, Theme.cScrim.b, 0.85)
                clip: true
                Behavior on color  { ColorAnimation   { duration: 120 } }
                Text {
                    anchors.centerIn: parent
                    text: UpdatesPopupState.dbSyncRunning
                        ? "󰑓  Syncing package db…"
                        : "Sync missing package db"
                    color: Theme.cSurfaceTint
                    font.family:    Config.labelFont
                    font.pixelSize: 13
                }
                MouseArea {
                    id: dbSyncHover
                    anchors.fill: parent
                    hoverEnabled: true
                    enabled: !UpdatesPopupState.dbSyncRunning
                    cursorShape:  enabled ? Qt.PointingHandCursor : Qt.BusyCursor
                    onClicked: if (!UpdatesPopupState.dbSyncRunning) _dbSyncProc.running = true
                }
            }

            Rectangle {
                width: parent.width; height: 1
                color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.16)
            }

            Text {
                width: parent.width
                visible: UpdatesPopupState.hasUpdates
                // Trim trailing + collapse blank-line runs from the checker's tooltip
                // so stray newlines can't inflate the card (Column height = sum of children).
                text: (UpdatesPopupState.text || "").replace(/\s+$/g, "").replace(/\n{2,}/g, "\n")
                color: Theme.cOnSurfVar
                font.family:    Config.labelFont
                font.pixelSize: Config.labelFontSize
                wrapMode: Text.WordWrap
                lineHeight: 1.4
                maximumLineCount: 8
                elide: Text.ElideRight
            }

            Rectangle {
                width:  parent.width
                height: 36
                radius: 10
                color: sysUpdateHover.containsMouse
                    ? Qt.rgba(Theme.cInversePrimary.r, Theme.cInversePrimary.g, Theme.cInversePrimary.b, 0.35)
                    : Qt.rgba(Theme.cWc5.r, Theme.cWc5.g, Theme.cWc5.b, 0.35)
                border.width: 1
        	border.color: Qt.rgba(Theme.cScrim.r, Theme.cScrim.g, Theme.cScrim.b, 0.85)
                visible: UpdatesPopupState.hasUpdates
                opacity: UpdatesPopupState.updateBlocked && !_sysUpdateProc.running ? 0.45 : 1.0
                clip: true
                Behavior on color  { ColorAnimation   { duration: 120 } }
                Text {
                    anchors.centerIn: parent
                    text:  _sysUpdateProc.running ? "󰑓  Running …" : (UpdatesPopupState.updateBlocked ? "󰑓  Syncing …" : "󰇚 System Updates")
                    color: Theme.cSurfaceTint
                    font.family:    Config.labelFont
                    font.pixelSize: 13
                }
                MouseArea {
                    id: sysUpdateHover
                    anchors.fill: parent
                    hoverEnabled: true
                    enabled: !_sysUpdateProc.running && !UpdatesPopupState.updateBlocked
                    cursorShape:  enabled ? Qt.PointingHandCursor : Qt.BusyCursor
                    onClicked:    if (!_sysUpdateProc.running && !UpdatesPopupState.updateBlocked) _sysUpdateProc.running = true
                }
            }

            // ════════════════════════════════════════════════════════════════
            // Section separator
            // ════════════════════════════════════════════════════════════════
            Rectangle {
                width: parent.width; height: 1
                color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.16)
            }

            // ════════════════════════════════════════════════════════════════
            // SECTION 2 — HyprCandy Plus Updates
            // ════════════════════════════════════════════════════════════════

            Row {
                spacing: 6
                anchors.horizontalCenter: parent.horizontalCenter
                Text {
                    text: (UpdatesPopupState.hcHasUpdates || _hcBusy) ? "󰏖" : "󰏗"
                    color: (UpdatesPopupState.hcHasUpdates || _hcBusy) ? Theme.cOnSurf : Theme.cSurfaceTint
                    font.family:    Config.fontFamily
                    font.pixelSize: Config.fontSize + 2
                    anchors.verticalCenter: parent.verticalCenter
                }
                Text {
                    text: (UpdatesPopupState.hcHasUpdates || _hcBusy) ? "HC Updates Available" : "HC Is Up To Date"
                    color: (UpdatesPopupState.hcHasUpdates || _hcBusy) ? Theme. cOnSurf : Theme. cOnSurf
                    font.family:    Config.labelFont
                    font.pixelSize: Config.labelFontSize + 1
                    font.weight:    Font.Medium
                    anchors.verticalCenter: parent.verticalCenter
                }
                // Re-run button: shown only when HC is "up to date" and not currently updating
                Text {
                    id: hcRerunBtn
                    visible: !UpdatesPopupState.hcHasUpdates && !_hcBusy && !UpdatesPopupState.updateBlocked
                    text: _hcBusy ? "󰑓" : "󰇚"
                    color: hcRerunHover.containsMouse
                        ? Qt.rgba(Theme.cSurfaceTint.r, Theme.cSurfaceTint.g, Theme.cSurfaceTint.b, 0.75)
                        : Qt.rgba(Theme.cSurfaceTint.r, Theme.cSurfaceTint.g, Theme.cSurfaceTint.b, 0.35)
                    font.family:    Config.fontFamily
                    font.pixelSize: Config.fontSize + 2
                    anchors.verticalCenter: parent.verticalCenter
                    Behavior on color { ColorAnimation { duration: 120 } }
                    MouseArea {
                        id: hcRerunHover
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape:  Qt.PointingHandCursor
                        onClicked: {
                            if (!_hcBusy && !UpdatesPopupState.updateBlocked)
                                _hcUpdateProc.running = true
                        }
                    }
                }
            }

            Rectangle {
                width: parent.width; height: 1
                color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.16)
            }

            Text {
                width: parent.width
                visible: UpdatesPopupState.hcHasUpdates || _hcBusy
                text: {
                    var raw = (UpdatesPopupState.hcHasUpdates && UpdatesPopupState.hcTooltip)
                        ? UpdatesPopupState.hcTooltip
                        : (_hcBusy ? "Applying updates and workspace setup…" : "")
                    return raw.replace(/\s+$/g, "").replace(/\n{2,}/g, "\n")
                }
                color: Theme.cOnSurfVar
                font.family:    Config.labelFont
                font.pixelSize: Config.labelFontSize
                wrapMode: Text.WordWrap
                lineHeight: 1.4
                maximumLineCount: 8
                elide: Text.ElideRight
            }

            Rectangle {
                width:  parent.width
                height: 36
                radius: 10
                color: hcUpdateHover.containsMouse
                    ? Qt.rgba(Theme.cInversePrimary.r, Theme.cInversePrimary.g, Theme.cInversePrimary.b, 0.35)
                    : Qt.rgba(Theme.cWc6.r, Theme.cWc6.g, Theme.cWc6.b, 0.35)
                border.width: 1
        	border.color: Qt.rgba(Theme.cScrim.r, Theme.cScrim.g, Theme.cScrim.b, 0.85)
                visible: UpdatesPopupState.hcHasUpdates || _hcBusy
                opacity: UpdatesPopupState.updateBlocked && !_hcBusy ? 0.45 : 1.0
                clip: true
                Behavior on color  { ColorAnimation   { duration: 120 } }
                Text {
                    anchors.centerIn: parent
                    // Show "Running" whenever any phase of update or workspace setup is active
                    text:  _hcBusy ? "󰑓  Running …" : (UpdatesPopupState.updateBlocked ? "󰑓  Syncing …" : "󰇚 HC Updates")
                    color: Theme.cSurfaceTint
                    font.family:    Config.labelFont
                    font.pixelSize: 13
                }
                MouseArea {
                    id: hcUpdateHover
                    anchors.fill: parent
                    hoverEnabled: true
                    enabled: !_hcBusy && !UpdatesPopupState.updateBlocked
                    cursorShape:  enabled ? Qt.PointingHandCursor : Qt.BusyCursor
                    onClicked: {
                        if (!_hcBusy && !UpdatesPopupState.updateBlocked)
                            _hcUpdateProc.running = true
                    }
                }
            }

            // ════════════════════════════════════════════════════════════
            // Section separator
            // ════════════════════════════════════════════════════════════
            Rectangle {
                width: parent.width; height: 1
                color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.16)
            }

            // ════════════════════════════════════════════════════════════
            // SECTION 3 — Clear Package Cache
            // ════════════════════════════════════════════════════════════

            Row {
                spacing: 6
                anchors.horizontalCenter: parent.horizontalCenter
                Text {
                    text: "\u{ED6E}"   // nf broom (broom_ball)
                    color: Theme.cOnSurf
                    font.family:    Config.fontFamily
                    font.pixelSize: Config.fontSize + 2
                    anchors.verticalCenter: parent.verticalCenter
                }
                Text {
                    text: "Clear Pacman Cache"
                    color: Theme.cOnSurf
                    font.family:    Config.labelFont
                    font.pixelSize: Config.labelFontSize + 1
                    font.weight:    Font.Medium
                    anchors.verticalCenter: parent.verticalCenter
                }
            }

            // ════════════════════════════════════════════════════════════
            // Section separator
            // ════════════════════════════════════════════════════════════
            Rectangle {
                width: parent.width; height: 1
                color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.16)
            }

            Text {
                width: parent.width
                text: "Frees disk space. Redownload a package if you ever need to downgrade it. (Optional)"
                color: Theme.cOnSurfVar
                font.family:    Config.labelFont
                font.pixelSize: Config.labelFontSize
                wrapMode: Text.WordWrap
                lineHeight: 1.4
                horizontalAlignment: Text.AlignHCenter
            }

            Rectangle {
                width:  parent.width
                height: 36
                radius: 10
                color: cacheCleanHover.containsMouse
                    ? Qt.rgba(Theme.cInversePrimary.r, Theme.cInversePrimary.g, Theme.cInversePrimary.b, 0.35)
                    : Qt.rgba(Theme.cWc7.r, Theme.cWc7.g, Theme.cWc7.b, 0.35)
                border.width: 1
            	border.color: Qt.rgba(Theme.cScrim.r, Theme.cScrim.g, Theme.cScrim.b, 0.85)
                clip: true
                Behavior on color  { ColorAnimation   { duration: 120 } }
                Text {
                    anchors.centerIn: parent
                    text: _cacheCleanProc.running ? "󰑓  Clearing …" : "\u{ED6E}  Clear Cache"
                    color: Theme.cSurfaceTint
                    font.family:    Config.labelFont
                    font.pixelSize: 13
                }
                MouseArea {
                    id: cacheCleanHover
                    anchors.fill: parent
                    hoverEnabled: true
                    enabled: !_cacheCleanProc.running && !_sysUpdateProc.running && !_hcBusy && !UpdatesPopupState.updateBlocked
                    cursorShape:  enabled ? Qt.PointingHandCursor : Qt.BusyCursor
                    onClicked: if (enabled) _cacheCleanProc.running = true
                }
            }
            } // Column col
        } // Rectangle card
    } // Rectangle popRect

    // ── Manual pacman database sync ───────────────────────────────────────────
    // Runs the same helper the ISO network dispatcher runs, so there is one
    // implementation of "get the sync databases" and one sentinel format.
    // Elevation order mirrors what the image actually ships:
    //   pkexec-wrapper  live ISO — polkit can never authenticate the empty-password
    //                   live user, so the image routes elevation through sudo
    //                   (NOPASSWD %wheel, baked g_wheel);
    //   pkexec          installed host with hyprpolkitagent (what the HC chain uses);
    //   sudo -n         last resort, never a prompt the popup cannot show.
    // The ISO's root-owned /usr/local/lib/hyprcandy/pacman-sync.sh is preferred
    // over the stowed user-side copy: same code, but not a user-writable file
    // being handed to root. Output goes to a log because a sync on a bad mirror
    // set takes minutes and would otherwise look like nothing happened.
    Process {
        id: _dbSyncProc
        command: [
            "bash", "-c",
            "{ " +
            "helper=/usr/local/lib/hyprcandy/pacman-sync.sh; " +
            "[ -x \"$helper\" ] || helper=\"" + Config.scriptsDir + "/hc-pacman-sync-root.sh\"; " +
            "if command -v pkexec-wrapper >/dev/null 2>&1; then pkexec-wrapper bash \"$helper\"; " +
            "elif command -v pkexec >/dev/null 2>&1; then pkexec bash \"$helper\"; " +
            "else sudo -n bash \"$helper\"; fi " +
            "; } > /tmp/hc-pacman-sync.log 2>&1"
        ]
        running: false
        onRunningChanged: if (running) UpdatesPopupState.dbSyncRunning = true
        onExited: {
            running = false
            UpdatesPopupState.dbSyncRunning = false
            // Re-read the real state instead of assuming success, then rescan.
            if (!_dbSyncProbe.running) _dbSyncProbe.running = true
            UpdatesPopupState.requestRescan()
        }
    }

    // ── System update process ─────────────────────────────────────────────────
    // Launches system-update.sh in a kitty as the USER. The script is now fully
    // non-interactive (the cache-clear and reboot prompts are gone), so the run
    // streams and the window closes itself on completion. Privilege comes from the
    // image's baked NOPASSWD %wheel, which paru's internal `sudo pacman` uses
    // silently — no polkit dialog. onExited closes the popup and rescans.
    Process {
        id: _sysUpdateProc
        command: [
            "kitty",
            "--class", "floating-installer",
            "--title", "   System Update",
            "-e", "bash", "-ic",
            Quickshell.env("HOME") + "/.config/hyprcandy/scripts/system-update.sh run"
        ]
        running: false
        onExited: {
            running = false
            UpdatesPopupState.close()
            // Immediate rescan so icon/popup reflect post-update state
            UpdatesPopupState.requestRescan()
        }
    }

    // ── Clear package cache process ────────────────────────────────────────
    // One-shot, elevated cache purge launched straight from the popup (no kitty):
    // pkexec shows the polkit dialog, `pacman -Scc --noconfirm` empties
    // /var/cache/pacman/pkg. The button drives its own Clear→Running→Clear cycle
    // off _cacheCleanProc.running; output goes to a log so a bad state is debuggable.
    Process {
        id: _cacheCleanProc
        command: ["bash", "-c", "pkexec pacman -Scc --noconfirm > /tmp/hc-cache-clean.log 2>&1"]
        running: false
        onExited: {
            running = false
            UpdatesPopupState.requestRescan()
        }
    }

    // ── HC update launcher ────────────────────────────────────────────────────
    // Runs in a visible kitty so the whole HC+ update streams live: the
    // self-healing store refresh (mkdir/touch sentinel, clone ~/.HCUpdates on
    // demand, tolerate a failed `pull`), the fresh candyinstall clone, then
    // `pkexec bash Candy_Update.sh`. The pre-root steps still run as the USER so
    // the store dir stays user-owned (a root-owned ~/.HCUpdates poisons every
    // later user-side `git pull`); only Candy_Update.sh elevates.
    // Completion is driven by the pgrep + sentinel path below (which survives a
    // Quickshell reload), not by the window: the kitty wrapper's own cmdline
    // contains "candyinstall/Candy_Update.sh", so pgrep tracks the whole chain
    // from spawn to finish. No log redirect anymore — the terminal is the log.
    Process {
        id: _hcUpdateProc
        command: [
            "kitty",
            "--class", "floating-installer",
            "--title", "   HC+ Update",
            "-e", "bash", "-ic",
            "mkdir -p \"" + Quickshell.env("HOME") + "/.config/hyprcandy\" && " +
            "touch \"" + Quickshell.env("HOME") + "/.config/hyprcandy/.hc-update-sentinel\" \"" +
                         Quickshell.env("HOME") + "/.config/hyprcandy/.hc-agent-build-pending\" && " +
            "echo ':: Fetching latest updates…' && " +
            "( [ -d ~/.HCUpdates/.git ] || git clone --quiet https://github.com/AstralDesigns/HyprC-Plus.git ~/.HCUpdates ) >/dev/null 2>&1 && " +
            "git -C ~/.HCUpdates pull >/dev/null 2>&1 ; " +
            "rm -rf ~/.hyprcandy/candyinstall && " +
            "git clone --quiet https://github.com/AstralDesigns/candyinstall.git ~/.hyprcandy/candyinstall >/dev/null 2>&1 && " +
            "cd ~/.hyprcandy/candyinstall && " +
            "chmod +x Candy_Update.sh && " +
            "echo ':: Starting sync…' && " +
            "pkexec bash ~/.hyprcandy/candyinstall/Candy_Update.sh"
        ]
        running: false
        onRunningChanged: {
            if (running) {
                _hcScriptRunning = true
                _hcPollTimer.start()
            }
        }
        onExited: (code) => {
            running = false
            _hcScriptRunning = false
            if (code === 0) {
                // No agent-app rebuild anymore (the release ships a prebuilt
                // dist): drop straight into the hcproxy refresh, with recolor in
                // parallel. The pgrep/sentinel path below mirrors this for the
                // reload case.
                if (!_hcProxySetupProc.running)
                    _hcProxySetupProc.running = true
                if (!_hcReColorProc.running)
                    _hcReColorProc.running = true
            }
        }
    }

    // ── Sentinel probe — runs first on Component.onCompleted ─────────────────
    // Checks if an update was initiated and has pending build/cleanup work.
    // If a sentinel exists, pre-arms _hcScriptRunning = true before kicking off
    // the pgrep check. This guarantees that if Candy_Update.sh already finished
    // before or during reload, pgrep exiting non-zero will immediately transition
    // into the agent build and cleanup chain.
    Process {
        id: _hcSentinelCheckProc
        command: [
            "bash", "-c",
            "test -f \"" + Quickshell.env("HOME") + "/.config/hyprcandy/.hc-update-sentinel\" || " +
            "test -f \"" + Quickshell.env("HOME") + "/.config/hyprcandy/.hc-agent-build-pending\""
        ]
        running: false
        onExited: (code) => {
            running = false
            if (code === 0) {
                _hcScriptRunning = true
            }
            if (!_hcPgrepProc.running)
                _hcPgrepProc.running = true
        }
    }

    // ── pgrep probe — detects Candy_Update.sh in the OS process table ─────────
    // Exit code 0 → script is alive; 1 → script has finished.
    // This fires on Component.onCompleted (reload recovery) and on every
    // _hcPollTimer tick while _hcScriptRunning is true.
    Process {
        id: _hcPgrepProc
        command: ["pgrep", "-f", "candyinstall/Candy_Update"]
        running: false
        onExited: (code) => {
            running = false
            if (code === 0) {
                // Still running — keep the "Running …" state alive.
                _hcScriptRunning = true
            } else {
                // Only clear state if script was previously running or sentinel was detected
                if (_hcScriptRunning) {
                    _hcScriptRunning = false
                    // Mirror _hcUpdateProc.onExited: no agent build anymore
                    // (prebuilt dist shipped), so go straight to the hcproxy
                    // refresh with recolor alongside.
                    if (!_hcProxySetupProc.running)
                        _hcProxySetupProc.running = true
                    if (!_hcReColorProc.running)
                        _hcReColorProc.running = true
                }
            }
        }
    }

    // ── Poll timer — re-checks pgrep every 3 s while the script is running ────
    // Stops automatically once _hcScriptRunning flips to false.
    Timer {
        id: _hcPollTimer
        interval: 1000
        repeat:   true
        running:  _hcScriptRunning
        onTriggered: {
            // Don't stack concurrent pgrep calls
            if (!_hcPgrepProc.running)
                _hcPgrepProc.running = true
        }
    }

    // (The agent-app build step was removed: HyprCandy+ now ships a prebuilt
    //  agent-app dist, so no npm build runs after an update — Candy_Update.sh
    //  rsync-merges the dist straight into ~/.hyprcandy.)

    // ── hcproxy setup/refresh — runs after the HC update, before cleanup ─────
    // Candy_Update.sh overwrites quickshell (incl. the launcher's proxy flag)
    // but knows nothing about hcproxy. 'setup' performs the FULL first-time
    // install on devices that predate hcproxy (no unit + no ~/.mitmproxy —
    // deps via pkexec auth dialog, like the updater) and degrades to
    // 'repair' (idempotent unit + flag refresh) once hcproxy exists. Sends
    // its own "setup in progress" notify — completion notice stays with
    // the cleanup proc's notify.sh.
    // (No agent build step precedes it anymore — the prebuilt dist ships in the release.)
    Process {
        id: _hcProxySetupProc
        command: [
            "bash", "-c",
            "exec bash \"" + Quickshell.env("HOME") + "/.config/quickshell/bar/scripts/webproxy/hcproxy\" setup"
        ]
        running: false
        onExited: {
            running = false
            if (!_hcStateClearProc.running)
                _hcStateClearProc.running = true
        }
    }

    // ── HC state file cleanup process (runs after agent build completes) ─────
    // Removes sentinel/state files and fires notify.sh
    Process {
        id: _hcStateClearProc
        command: [
            "bash", "-c",
            "bash \"" + Quickshell.env("HOME") + "/.config/hypr/scripts/notify.sh\"; " +
            "rm -f \"" + Quickshell.env("HOME") + "/.config/hyprcandy/.hc-update-sentinel\" \"" +
                         Quickshell.env("HOME") + "/.config/hyprcandy/.hc-agent-build-pending\" \"" +
                         Quickshell.env("HOME") + "/.config/hyprcandy/hc-update-state\"; " +
            // The update clone is a directory (git clone, fetched by the pre-update
            // rm -rf in _hcUpdateProc), so -f alone leaves it standing. Guarded on
            // $HOME in the shell, not interpolated here, so an empty HOME can never
            // aim -rf at /.hyprcandy. ~/.candyinstall is the dev checkout and stays.
            "[ -n \"$HOME\" ] && rm -rf \"$HOME/.hyprcandy/candyinstall\" || true"
        ]
        running: false
        onExited: {
            running = false
            // End of the HC+ chain — hide the popup (mirrors the System Updates
            // proc closing on kitty exit) and rescan for post-update state.
            UpdatesPopupState.close()
            UpdatesPopupState.requestRescan()
        }
    }

    // ── Sentinel writer — marks that an HC update was launched ──────────────
    // Written before the QS reload so the post-reload pgrep check knows a
    // completed update needs cleanup, even though _hcScriptRunning resets.
    Process {
        id: _hcSentinelProc
        command: [
            "bash", "-c",
            "touch \"" + Quickshell.env("HOME") + "/.config/hyprcandy/.hc-update-sentinel\" \"" +
                         Quickshell.env("HOME") + "/.config/hyprcandy/.hc-agent-build-pending\""
        ]
        running: false
        onExited: running = false
    }

    // ── Post-update color regeneration ───────────────────────────────────────
    // Runs wallpaper_integration.sh as the real user immediately after the
    // update script completes, in parallel with the agent build → hcproxy
    // setup → cleanup chain (no handoff happens from here).
    // QS is already running in the user session so HOME, WAYLAND_DISPLAY and
    // DBUS_SESSION_BUS_ADDRESS are all correct — no pkexec env juggling needed.
    Process {
        id: _hcReColorProc
        command: [Quickshell.env("HOME") + "/.config/hyprcandy/hooks/wallpaper_integration.sh"]
        running: false
        onExited: running = false
    }
}
