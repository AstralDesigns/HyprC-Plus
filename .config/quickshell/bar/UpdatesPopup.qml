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

    // ── Tracks whether the shared kitty updater is alive, even across QS reloads ──
    property bool _updateRunning: false
    property int  _launchGraceTicks: 0
    // True while any phase of an update is active: kitty run, hcproxy setup,
    // state cleanup, recolor, post-update check, or reload sentinel probe
    readonly property bool _hcBusy: _updateRunning || _postUpdateCheckProc.running || _hcProxySetupProc.running || _hcStateClearProc.running || _hcReColorProc.running || _hcSentinelCheckProc.running
    readonly property bool _updateBusy: _hcBusy

    // ── hc-hyprbars background resync on a Hyprland upgrade ─────────────────
    // hc-hyprbars.so links Hyprland's internal C++ ABI, so a Hyprland package bump
    // invalidates it and the bar must be rebuilt. Detection compares the *installed*
    // Hyprland version (package DB, falling back to the installed headers), never
    // `hyprctl version`: the running compositor keeps reporting its old commit until
    // restart, so only the package side reveals an upgrade the session hasn't picked
    // up yet. The pre-update version is stashed to a file when the updater kitty is
    // launched (it survives the Quickshell hot-reload Candy_Update.sh's rsync
    // triggers) and read+removed exactly once on completion, so an HC-only run
    // (version unchanged) is a silent no-op and one update can never double-fire.
    //
    // We only ever run build.sh (plain compile) — never --install/--uninstall against
    // the live session, which has crashed Hyprland into safe mode twice on 0.57.2. The
    // rebuilt .so lands on disk for the *next* login, hence the "safe to restart"
    // completion notification. HC_HYPRBARS_SKIP_CONFIG=1 + nice mirror the systemd
    // sync unit so a personal config can never veto the rebuild and a compile on a
    // laptop never steals CPU from the user; flock shares the lock with that unit.
    readonly property string _hlVerFp:
        "pacman -Q hyprland 2>/dev/null || pkg-config --modversion hyprland 2>/dev/null || hyprctl version 2>/dev/null | head -1"
    // Only used on the hc-ok path: gates the resync until cleanup+notify AND recolor
    // have both finished (the sync must not race the rest of the HC update tail).
    property bool _hbCleanupDone: false
    property bool _hbRecolorDone: false
    property bool _hbSyncFired: false

    function _stashHlVersion() {
        Quickshell.execDetached(["bash", "-c",
            "mkdir -p \"$HOME/.config/hyprcandy\"; " +
            "V=\"$(" + win._hlVerFp + ")\"; " +
            "[ -n \"$V\" ] && printf '%s' \"$V\" > \"$HOME/.config/hyprcandy/.hc-hyprbar-syncref\""])
    }

    // Self-contained + detached so a Quickshell reload mid-compile can't kill it, and
    // the notifications fire from inside the script because nothing here outlives it.
    function _syncHyprbarsIfUpgraded() {
        Quickshell.execDetached(["bash", "-c",
            "REF=\"$HOME/.config/hyprcandy/.hc-hyprbar-syncref\"; " +
            "OLD=\"$(cat \"$REF\" 2>/dev/null)\"; rm -f \"$REF\"; " +
            "NOW=\"$(" + win._hlVerFp + ")\"; " +
            "[ -n \"$OLD\" ] && [ \"$OLD\" != \"$NOW\" ] || exit 0; " +
            "D=\"$HOME/.config/quickshell/bar/hc-hyprbars\"; [ -f \"$D/build.sh\" ] || exit 0; " +
            "export HC_HYPRBARS_SKIP_CONFIG=1; " +
            "notify-send \"Hyprland version change\" \"Syncing HC window bars...\"; " +
            "L=\"${XDG_RUNTIME_DIR:-/tmp}/hc-hyprbars-sync.lock\"; " +
            "if flock \"$L\" nice -n 15 bash \"$D/build.sh\" > /tmp/hc-hyprbars-sync.log 2>&1; then " +
            "notify-send \"HC window bars synced\" \"Hyprland was updated — safe to restart to load the new bars.\"; " +
            "else notify-send \"HC window bars sync failed\" \"See /tmp/hc-hyprbars-sync.log\"; fi"])
    }

    // hc-ok tail: fire the resync once cleanup+notify AND recolor are both done, at
    // most once (the _hbSyncFired latch plus the ref-file removal guard reloads).
    function _maybeSyncHyprbarsAfterHc() {
        if (win._hbCleanupDone && win._hbRecolorDone && !win._hbSyncFired) {
            win._hbSyncFired = true
            win._syncHyprbarsIfUpgraded()
        }
    }

    // Launch OS and/or HC updates inside a single detached kitty terminal so a
    // Quickshell hot-reload triggered by Candy_Update.sh's rsync can never kill
    // the active updater mid-run (which used to fire an older notify.sh before
    // Candy_Update.sh finished writing the new one and leave hc-update-state stuck).
    function _launchUpdates(runSys, runHc) {
        if (_updateBusy || UpdatesPopupState.updateBlocked) return
        if (!runSys && !runHc) return

        const home = Quickshell.env("HOME")
        const hcDir = home + "/.config/hyprcandy"
        const sysScript = hcDir + "/scripts/system-update.sh"
        const storeDir = home + "/.HCUpdates"
        const candyDir = home + "/.hyprcandy/candyinstall"
        const candyScript = candyDir + "/Candy_Update.sh"
        const sentSys = hcDir + "/.hc-sys-update-sentinel"
        const sentHc  = hcDir + "/.hc-update-sentinel"
        const sentAg  = hcDir + "/.hc-agent-build-pending"
        const okHc    = hcDir + "/.hc-update-ok"

        let title = "   System Update"
        let script = ""

        if (runSys && runHc) {
            title = "   System & HC Update"
            script =
                "rm -f \"" + okHc + "\" \"" + sentSys + "\" && " +
                "mkdir -p \"" + hcDir + "\" && " +
                "touch \"" + sentHc + "\" \"" + sentAg + "\" && " +
                "echo ':: Fetching latest HC updates…' && " +
                "( [ -d \"" + storeDir + "/.git\" ] || git clone --quiet https://github.com/AstralDesigns/HyprC-Plus.git \"" + storeDir + "\" ) >/dev/null 2>&1 && " +
                "git -C \"" + storeDir + "\" pull >/dev/null 2>&1 ; " +
                "if rm -rf \"" + candyDir + "\" && " +
                "git clone --quiet https://github.com/AstralDesigns/candyinstall.git \"" + candyDir + "\" >/dev/null 2>&1 && " +
                "chmod +x \"" + candyScript + "\" && " +
                "echo ':: Starting system & HC update…' && " +
                "pkexec bash -c '\"$1\" run-noexit && bash \"$2\"' _ \"" + sysScript + "\" \"" + candyScript + "\"; then " +
                "touch \"" + okHc + "\"; else " +
                "rm -f \"" + sentHc + "\" \"" + sentAg + "\" \"" + okHc + "\"; fi"
        } else if (runSys) {
            title = "   System Update"
            script =
                "rm -f \"" + okHc + "\" && " +
                "mkdir -p \"" + hcDir + "\" && " +
                "touch \"" + sentSys + "\" && " +
                "pkexec \"" + sysScript + "\" run ; " +
                "rm -f \"" + sentSys + "\""
        } else {
            title = "   HC Update"
            script =
                "rm -f \"" + okHc + "\" \"" + sentSys + "\" && " +
                "mkdir -p \"" + hcDir + "\" && " +
                "touch \"" + sentHc + "\" \"" + sentAg + "\" && " +
                "echo ':: Fetching latest HC updates…' && " +
                "( [ -d \"" + storeDir + "/.git\" ] || git clone --quiet https://github.com/AstralDesigns/HyprC-Plus.git \"" + storeDir + "\" ) >/dev/null 2>&1 && " +
                "git -C \"" + storeDir + "\" pull >/dev/null 2>&1 ; " +
                "if rm -rf \"" + candyDir + "\" && " +
                "git clone --quiet https://github.com/AstralDesigns/candyinstall.git \"" + candyDir + "\" >/dev/null 2>&1 && " +
                "chmod +x \"" + candyScript + "\" && " +
                "echo ':: Starting sync…' && " +
                "pkexec bash \"" + candyScript + "\"; then " +
                "touch \"" + okHc + "\"; else " +
                "rm -f \"" + sentHc + "\" \"" + sentAg + "\" \"" + okHc + "\"; fi"
        }

        // Snapshot the installed Hyprland version before the updater can change it,
        // so completion can tell a real Hyprland upgrade from an HC-only run.
        win._stashHlVersion()
        _updateRunning = true
        _launchGraceTicks = 2
        Quickshell.execDetached([
            "kitty",
            "--class", "floating-installer",
            "--title", title,
            "-e", "bash", "-ic", script
        ])
        _hcPollTimer.start()
    }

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
            function onHasUpdatesChanged() { popRect._syncFused() }
            function onHcHasUpdatesChanged() { popRect._syncFused() }
            function onAnyUpdatesChanged() { popRect._syncFused() }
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
            // SECTION 1 — Updates (merged OS + HyprCandy Plus)
            // ════════════════════════════════════════════════════════════════

            Row {
                spacing: 6
                anchors.horizontalCenter: parent.horizontalCenter
                Text {
                    text: (UpdatesPopupState.anyUpdates || _updateBusy) ? "󰏖" : "󰏗"
                    color: (UpdatesPopupState.anyUpdates || _updateBusy) ? Theme.cOnSurf : Theme.cSurfaceTint
                    font.family:    Config.fontFamily
                    font.pixelSize: Config.fontSize + 2
                    anchors.verticalCenter: parent.verticalCenter
                }
                Text {
                    text: (UpdatesPopupState.anyUpdates || _updateBusy) ? "Updates Available" : "Up To Date"
                    color: Theme.cOnSurf
                    font.family:    Config.labelFont
                    font.pixelSize: Config.labelFontSize + 1
                    font.weight:    Font.Medium
                    anchors.verticalCenter: parent.verticalCenter
                }
                // Re-run button: shown when up to date, manually runs OS + HC sync
                Text {
                    id: updRerunBtn
                    visible: !UpdatesPopupState.anyUpdates && !_updateBusy && !UpdatesPopupState.updateBlocked
                    text: "\u{F01DA}"
                    color: updRerunHover.containsMouse
                        ? Qt.rgba(Theme.cSurfaceTint.r, Theme.cSurfaceTint.g, Theme.cSurfaceTint.b, 0.75)
                        : Qt.rgba(Theme.cSurfaceTint.r, Theme.cSurfaceTint.g, Theme.cSurfaceTint.b, 0.35)
                    font.family:    Config.fontFamily
                    font.pixelSize: Config.fontSize + 2
                    anchors.verticalCenter: parent.verticalCenter
                    Behavior on color { ColorAnimation { duration: 120 } }
                    MouseArea {
                        id: updRerunHover
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape:  Qt.PointingHandCursor
                        onClicked: win._launchUpdates(true, true)
                    }
                }
            }

            Text {
                width: parent.width
                visible: UpdatesPopupState.updateBlocked && !_updateBusy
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
                    && !_updateBusy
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

            Text {
                width: parent.width
                visible: UpdatesPopupState.hcHasUpdates || (_updateBusy && !UpdatesPopupState.hasUpdates)
                text: {
                    var raw = (UpdatesPopupState.hcHasUpdates && UpdatesPopupState.hcTooltip)
                        ? UpdatesPopupState.hcTooltip
                        : (_updateBusy ? "Applying updates and workspace setup…" : "")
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
                color: updBtnHover.containsMouse
                    ? Qt.rgba(Theme.cInversePrimary.r, Theme.cInversePrimary.g, Theme.cInversePrimary.b, 0.35)
                    : Qt.rgba(Theme.cWc5.r, Theme.cWc5.g, Theme.cWc5.b, 0.35)
                border.width: 1
                border.color: Qt.rgba(Theme.cScrim.r, Theme.cScrim.g, Theme.cScrim.b, 0.85)
                visible: UpdatesPopupState.anyUpdates || _updateBusy
                opacity: UpdatesPopupState.updateBlocked && !_updateBusy ? 0.45 : 1.0
                clip: true
                Behavior on color  { ColorAnimation   { duration: 120 } }
                Text {
                    anchors.centerIn: parent
                    text: _updateBusy ? "󰑓  Running …" : (UpdatesPopupState.updateBlocked ? "󰑓  Syncing …" : "󰇚 Update")
                    color: Theme.cSurfaceTint
                    font.family:    Config.labelFont
                    font.pixelSize: 13
                }
                MouseArea {
                    id: updBtnHover
                    anchors.fill: parent
                    hoverEnabled: true
                    enabled: !_updateBusy && !UpdatesPopupState.updateBlocked
                    cursorShape:  enabled ? Qt.PointingHandCursor : Qt.BusyCursor
                    onClicked: win._launchUpdates(UpdatesPopupState.hasUpdates, UpdatesPopupState.hcHasUpdates)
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
                    enabled: !_cacheCleanProc.running && !_updateBusy && !UpdatesPopupState.updateBlocked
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

    // ── Sentinel probe — runs first on Component.onCompleted ─────────────────
    // Checks if an OS, HC, or combined update left sentinel/completion markers
    // across a Quickshell hot-reload so monitoring and post-update cleanup resume.
    Process {
        id: _hcSentinelCheckProc
        command: [
            "bash", "-c",
            "test -f \"$HOME/.config/hyprcandy/.hc-update-sentinel\" || " +
            "test -f \"$HOME/.config/hyprcandy/.hc-agent-build-pending\" || " +
            "test -f \"$HOME/.config/hyprcandy/.hc-sys-update-sentinel\" || " +
            "test -f \"$HOME/.config/hyprcandy/.hc-update-ok\""
        ]
        running: false
        onExited: (code) => {
            running = false
            if (code === 0) {
                _updateRunning = true
            }
            if (!_hcPgrepProc.running)
                _hcPgrepProc.running = true
        }
    }

    // ── pgrep probe — tracks the detached updater kitty window ───────────────
    // Matches OS-only ("system-update.sh run"), HC-only ("candyinstall/Candy_Update"),
    // and combined runs (both tokens). Does NOT match hourly background scans.
    Process {
        id: _hcPgrepProc
        command: ["pgrep", "-f", "candyinstall/Candy_Update|system-update\\.sh\"? run"]
        running: false
        onExited: (code) => {
            running = false
            if (code === 0) {
                _updateRunning = true
                _launchGraceTicks = 0
                if (!_hcPollTimer.running) _hcPollTimer.start()
            } else if (_updateRunning) {
                if (_launchGraceTicks > 0) {
                    _launchGraceTicks--
                    return
                }
                _updateRunning = false
                if (!_postUpdateCheckProc.running)
                    _postUpdateCheckProc.running = true
            }
        }
    }

    // ── Post-update verdict probe — single source of truth after kitty exits ─
    // "hc-ok"    : Candy_Update.sh exited 0 (alone or chained after OS upgrade)
    // "sys-done" : OS-only system-update.sh run finished
    // "hc-fail"  : HC/combined update failed or was cancelled (keeps hc-update-state)
    Process {
        id: _postUpdateCheckProc
        command: [
            "bash", "-c",
            "OK=\"$HOME/.config/hyprcandy/.hc-update-ok\"; " +
            "SYS=\"$HOME/.config/hyprcandy/.hc-sys-update-sentinel\"; " +
            "if [ -f \"$OK\" ]; then echo hc-ok; " +
            "elif [ -f \"$SYS\" ]; then rm -f \"$SYS\"; echo sys-done; " +
            "else rm -f \"$HOME/.config/hyprcandy/.hc-update-sentinel\" \"$HOME/.config/hyprcandy/.hc-agent-build-pending\"; echo hc-fail; fi"
        ]
        running: false
        stdout: StdioCollector {
            onStreamFinished: {
                const verdict = text.trim()
                if (verdict === "hc-ok") {
                    // Defer the resync to the end of the HC tail (cleanup+recolor).
                    win._hbCleanupDone = false
                    win._hbRecolorDone = false
                    win._hbSyncFired = false
                    if (!_hcProxySetupProc.running && !_hcStateClearProc.running)
                        _hcProxySetupProc.running = true
                    if (!_hcReColorProc.running)
                        _hcReColorProc.running = true
                } else {
                    // sys-done / hc-fail: kitty is already closed and no HC chain runs,
                    // so resync straight away. _syncHyprbarsIfUpgraded self-gates on the
                    // stored version bump, so a no-upgrade or HC-only run is a no-op.
                    win._syncHyprbarsIfUpgraded()
                    if (verdict === "sys-done") {
                        UpdatesPopupState.close()
                        UpdatesPopupState.requestRescan()
                    } else {
                        UpdatesPopupState.requestRescan()
                    }
                }
            }
        }
        onExited: running = false
    }

    // ── Poll timer — re-checks pgrep every 1 s while the updater runs ────────
    // Stops automatically once _updateRunning flips to false.
    Timer {
        id: _hcPollTimer
        interval: 1000
        repeat:   true
        running:  _updateRunning
        onTriggered: {
            if (!_hcPgrepProc.running)
                _hcPgrepProc.running = true
        }
    }

    // ── hcproxy setup/refresh — runs after HC update, before state cleanup ──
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

    // ── HC state file cleanup process (runs after hcproxy setup completes) ───
    // Removes sentinel/state files and clone BEFORE firing notify.sh so even a
    // reload or slow notification can never leave hc-update-state stuck on disk.
    Process {
        id: _hcStateClearProc
        command: [
            "bash", "-c",
            "rm -f \"$HOME/.config/hyprcandy/.hc-update-sentinel\" " +
                  "\"$HOME/.config/hyprcandy/.hc-agent-build-pending\" " +
                  "\"$HOME/.config/hyprcandy/.hc-update-ok\" " +
                  "\"$HOME/.config/hyprcandy/.hc-sys-update-sentinel\" " +
                  "\"$HOME/.config/hyprcandy/hc-update-state\"; " +
            "[ -n \"$HOME\" ] && rm -rf \"$HOME/.hyprcandy/candyinstall\" || true; " +
            "bash \"$HOME/.config/hypr/scripts/notify.sh\" || true"
        ]
        running: false
        onExited: {
            running = false
            UpdatesPopupState.clearHCState()
            UpdatesPopupState.close()
            UpdatesPopupState.requestRescan()
            // cleanup+notify done — resync only once recolor finishes too.
            win._hbCleanupDone = true
            win._maybeSyncHyprbarsAfterHc()
        }
    }

    // ── Post-update color regeneration ───────────────────────────────────────
    // Runs wallpaper_integration.sh as the real user immediately after the
    // HC update completes, in parallel with hcproxy setup → cleanup.
    Process {
        id: _hcReColorProc
        command: [Quickshell.env("HOME") + "/.config/hyprcandy/hooks/wallpaper_integration.sh"]
        running: false
        onExited: {
            running = false
            // recolor done — resync only once the cleanup/notify tail finishes too.
            win._hbRecolorDone = true
            win._maybeSyncHyprbarsAfterHc()
        }
    }
}
