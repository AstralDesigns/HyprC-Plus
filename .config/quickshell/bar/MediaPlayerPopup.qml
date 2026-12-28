pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts
import QtQuick.Effects
import Quickshell
import Quickshell.Wayland
import Quickshell.Io
import Quickshell.Hyprland

// ── Media Player Popup + Widget ────────────────────────────────────────────
//  Self-contained: owns its own playerctl, art, position, seek and radial cava
//  processes. UI ported directly from candylock/shell.qml media card with
//  Theme.c* color palette for consistent styling across bar widgets.
//
//  Deliberately no volume control: the start-menu slider (StartMenuState) and
//  the media keybinds already own @DEFAULT_SINK@, so a second slider here only
//  duplicated them while adding a pactl poll every 2s for as long as the popup
//  or widget was on screen.
//
//  Left-click bar module  → top-layer popup (tracks left-island/bar left
//  margin + top/bottom position, mirrors ClockPopup's popup behavior).
//  Right-click bar module → bottom-layer draggable widget (replaces the old
//  GJS floating media player).

Item {
    id: scope

    readonly property bool _active: MediaPlayerPopupState.visible || MediaPlayerPopupState.widgetVisible
    // Cava is popup-only (widget omits the visualizer), so gate it on the popup.
    readonly property bool _cavaWanted: scope._anyPlaying && MediaPlayerPopupState.visible

    property var  mediaPlayers:       []
    property int  activePlayerIndex:  0
    readonly property var activePlayer: (mediaPlayers.length > 0 && activePlayerIndex < mediaPlayers.length)
        ? mediaPlayers[activePlayerIndex]
        : null

    function selectPlayer(idx) {
        if (idx < 0 || idx >= scope.mediaPlayers.length) return
        scope.activePlayerIndex = idx
        const name = scope.mediaPlayers[idx]?.name || ""
        if (name && MediaPlayerState.mediaPlayers.length > 0) {
            const barIdx = MediaPlayerState.mediaPlayers.findIndex(p => p.name === name)
            if (barIdx >= 0 && MediaPlayerState.activePlayerIndex !== barIdx) {
                MediaPlayerState.activePlayerIndex = barIdx
            }
        }
    }

    function _syncFromBarState() {
        const src = MediaPlayerState.mediaSource
        if (!src || scope.mediaPlayers.length === 0) return
        const idx = scope.mediaPlayers.findIndex(p => p.name === src)
        if (idx >= 0 && scope.activePlayerIndex !== idx) {
            scope.activePlayerIndex = idx
        }
    }

    function _seedFromBarState() {
        const barList = MediaPlayerState.mediaPlayers
        if (!barList || barList.length === 0) return
        let list = scope.mediaPlayers.slice()
        let changed = false
        for (let i = 0; i < barList.length; i++) {
            const bp = barList[i]
            if (!bp || !bp.name) continue
            const existingIdx = list.findIndex(p => p.name === bp.name)
            if (existingIdx < 0) {
                list.push({
                    name: bp.name,
                    status: bp.status || "Paused",
                    artUrl: bp.artUrl || "",
                    title: bp.title || "",
                    artist: bp.artist || "",
                    shuffle: "off",
                    loop: "none",
                    position: 0,
                    duration: 0,
                    _posTimestamp: 0,
                    circularArtPath: bp.artPath || ""
                })
                changed = true
            }
        }
        if (changed) scope.mediaPlayers = list
    }

    Component.onCompleted: {
        scope._seedFromBarState()
        scope._syncFromBarState()
    }

    Connections {
        target: MediaPlayerState
        function onActivePlayerIndexChanged() { scope._syncFromBarState() }
        function onMediaPlayersChanged() {
            scope._seedFromBarState()
            // Reconcile players dropped by MediaPlayerState (closed browser tab/player)
            const valid = {}
            for (let i = 0; i < MediaPlayerState.mediaPlayers.length; i++) {
                valid[MediaPlayerState.mediaPlayers[i].name] = true
            }
            const filtered = scope.mediaPlayers.filter(p => !!valid[p.name])
            if (filtered.length !== scope.mediaPlayers.length) {
                scope.mediaPlayers = filtered
                if (scope.activePlayerIndex >= scope.mediaPlayers.length) {
                    scope.activePlayerIndex = Math.max(0, scope.mediaPlayers.length - 1)
                }
            }
            scope._syncFromBarState()
        }
    }

    property string mediaSource:        activePlayer ? activePlayer.name   : ""
    property string mediaStatus:        activePlayer ? activePlayer.status : "Stopped"
    property string mediaTitle:         activePlayer ? (activePlayer.title || "No media") : "No media"
    property string mediaArtist:        activePlayer ? activePlayer.artist : ""
    property string mediaArtUrl:        activePlayer ? activePlayer.artUrl : ""
    property string mediaShuffleStatus: activePlayer ? activePlayer.shuffle : "off"
    property string mediaLoopStatus:    activePlayer ? activePlayer.loop : "none"
    property real   mediaPosition:      activePlayer
        ? (_playing && _posTimestamp > 0 ? _interpPos : activePlayer.position) : 0
    // Smooth between MPRIS polls without rebuilding mediaPlayers (see tick below).
    property real   _interpPos:         0
    property real   mediaDuration:      activePlayer ? activePlayer.duration : 0
    property real   _posTimestamp:      activePlayer ? activePlayer._posTimestamp : 0

    property string _cavaRaw:           ""

    readonly property bool _playing: mediaStatus === "Playing"
    readonly property bool _anyPlaying: _playing || mediaPlayers.some(p => p.status === "Playing")

    // ── MPRIS Metadata Watcher ────────────────────────────────────────────
    Process {
        id: pctlProc
        command: ["playerctl", "-F", "-a", "metadata", "--format",
            "{{playerName}}\t{{status}}\t{{mpris:artUrl}}\t{{xesam:title}}\t{{xesam:artist}}\t{{shuffle}}\t{{loop}}"]
        running: scope._active
        stdout: SplitParser {
            splitMarker: "\n"
            onRead: function(line) {
                const p = line.split("\t")
                if (p.length < 1) return
                const name      = p[0].trim()
                if (!name) return
                const status    = (p.length > 1 ? p[1].trim() : "") || "Stopped"
                const url       = p.length > 2 ? p[2].trim() : ""
                const title     = p.length > 3 ? p[3].trim() : ""
                const artist    = p.length > 4 ? p[4].trim() : ""
                // playerctl prints shuffle as true/false; normalise to on/off
                // so the active-ring test (=== "on") matches like loop does.
                const shuffle   = ((p.length > 5 ? p[5].trim() : "off").toLowerCase() === "true") ? "on" : "off"
                const loop      = (p.length > 6 ? p[6].trim() : "none").toLowerCase()

                let list = scope.mediaPlayers.slice()
                let idx = list.findIndex(item => item.name === name)

                if (status === "Stopped" && !title && !artist) {
                    if (idx >= 0) {
                        list.splice(idx, 1)
                        scope.mediaPlayers = list
                        if (scope.activePlayerIndex >= scope.mediaPlayers.length) {
                            scope.activePlayerIndex = Math.max(0, scope.mediaPlayers.length - 1)
                        }
                    }
                    return
                }

                let item = idx >= 0 ? Object.assign({}, list[idx]) : {
                    name: name,
                    status: "Stopped",
                    artUrl: "",
                    title: "",
                    artist: "",
                    shuffle: "off",
                    loop: "none",
                    position: 0,
                    duration: 0,
                    _posTimestamp: 0,
                    circularArtPath: ""
                }

                const titleChanged = item.title !== title
                const urlChanged   = item.artUrl !== url

                item.status  = status
                item.artUrl  = url
                item.title   = title
                item.artist  = artist
                item.shuffle = shuffle
                item.loop    = loop

                if (titleChanged || urlChanged) {
                    item.position = 0
                    item.duration = 0
                    item._posTimestamp = 0
                    item.circularArtPath = ""
                }

                if (idx >= 0) {
                    list[idx] = item
                } else {
                    list.push(item)
                }

                scope.mediaPlayers = list
                if (scope.activePlayerIndex >= scope.mediaPlayers.length) {
                    scope.activePlayerIndex = Math.max(0, scope.mediaPlayers.length - 1)
                }
                scope._syncFromBarState()
            }
        }
        onExited: pctlRestartTimer.restart()
    }
    Timer {
        id: pctlRestartTimer; interval: 3000; repeat: false
        onTriggered: if (scope._active && !pctlProc.running) pctlProc.running = true
    }

    // ── Track Position & Duration Polling ────────────────────────────────
    Process {
        id: posProc
        property string _raw: ""
        command: ["bash", "-c",
            "P='" + (scope.mediaSource ? scope.mediaSource.replace(/'/g, "'\\''") : "") + "'; " +
            "if [ -n \"$P\" ]; then " +
            "  printf '%s|%s\\n' \"$(playerctl -p \"$P\" position 2>/dev/null)\" \"$(playerctl -p \"$P\" metadata mpris:length 2>/dev/null)\"; " +
            "else " +
            "  printf '%s|%s\\n' \"$(playerctl position 2>/dev/null)\" \"$(playerctl metadata mpris:length 2>/dev/null)\"; " +
            "fi"]
        stdout: SplitParser {
            splitMarker: "\n"
            onRead: function(l) { if (l.trim()) posProc._raw = l.trim() }
        }
        onRunningChanged: if (running) _raw = ""
        onExited: function() {
            const parts = _raw.split("|")
            if (parts.length >= 2 && scope.activePlayer) {
                const pos = parseFloat(parts[0])
                const dur = parseFloat(parts[1]) / 1000000.0
                let list = scope.mediaPlayers.slice()
                let idx = scope.activePlayerIndex
                if (idx >= 0 && idx < list.length) {
                    let item = Object.assign({}, list[idx])
                    if (!isNaN(pos) && pos >= 0) {
                        item.position = pos
                        item._posTimestamp = Date.now()
                        scope._interpPos = pos
                    }
                    if (!isNaN(dur) && dur > 0) item.duration = dur
                    list[idx] = item
                    scope.mediaPlayers = list
                }
            }
            _raw = ""
        }
    }
    Timer {
        interval: 2000; repeat: true
        running: scope._playing && scope._active
        onTriggered: if (!posProc.running) posProc.running = true
        Component.onCompleted: if (scope._active) posProc.running = true
    }
    // Interpolate between the (now 2s) MPRIS polls by advancing a single real.
    // Previously this rebuilt the whole mediaPlayers array 5x/s, re-evaluating
    // every binding on it; a lone real keeps the progress bar smooth at a
    // fraction of the CPU.
    Timer {
        interval: 200; repeat: true
        running: scope._playing && scope.mediaDuration > 0 && scope._posTimestamp > 0
        onTriggered: {
            const base    = scope.activePlayer ? scope.activePlayer.position : 0
            const elapsed = (Date.now() - scope._posTimestamp) / 1000.0
            scope._interpPos = Math.max(0, Math.min(base + elapsed, scope.mediaDuration))
        }
    }

    // ── Seek Control ──────────────────────────────────────────────────────
    Process {
        id: seekProc
        property string _cmd: "true"
        command: ["bash", "-c", seekProc._cmd]
        function seek(secs) {
            const target = scope.mediaSource ? ("-p '" + scope.mediaSource.replace(/'/g, "'\\''") + "' ") : ""
            _cmd = "playerctl " + target + "position " + secs.toFixed(1)
            if (running) running = false
            running = true
        }
    }

    // ── Playerctl Action Handler ──────────────────────────────────────────
    Process {
        id: ctlProc
        property string _c: "true"
        command: ["bash", "-c", ctlProc._c]
    }
    function playerAction(cmd) {
        let argv
        // Same transport path the bar module (MediaPlayerState.ctl) uses — it
        // drives QtWebEngine/Chromium fine: {{playerName}} reports the short
        // "chromium" and CanPlay/CanPause go true once media is loaded.
        const target = scope.mediaSource ? ("-p '" + scope.mediaSource.replace(/'/g, "'\\''") + "' ") : ""
        if (cmd === "shuffle") {
            argv = "playerctl " + target + "shuffle toggle"
        } else if (cmd === "loop") {
            const order = ["none", "track", "playlist"]
            const names = ["None", "Track", "Playlist"]
            const cur   = Math.max(0, order.indexOf(scope.mediaLoopStatus))
            argv = "playerctl " + target + "loop " + names[(cur + 1) % 3]
        } else {
            argv = "playerctl " + target + cmd
        }

        if (cmd === "play-pause" && scope.activePlayer) {
            let list = scope.mediaPlayers.slice()
            let idx = scope.activePlayerIndex
            if (idx >= 0 && idx < list.length) {
                let item = Object.assign({}, list[idx])
                item.status = item.status === "Playing" ? "Paused" : "Playing"
                list[idx] = item
                scope.mediaPlayers = list
            }
        }

        ctlProc._c = argv
        if (ctlProc.running) ctlProc.running = false
        ctlProc.running = true
    }

    // ── Radial Cava Visualizer ────────────────────────────────────────────
    Process {
        id: cavaProc
        property string _cfgPath: "/tmp/qs-mp-widget-cava.ini"
        command: {
            const bars  = 24
            const maxR  = 7
            const lines = [
                "[general]", "bars = " + bars, "framerate = 15", "",
                "[output]", "method = raw", "raw_target = /dev/stdout",
                "data_format = ascii", "ascii_max_range = " + maxR, "channels = mono"
            ]
            const args = lines.map(l => "'" + l.replace(/'/g,"'\\''") + "'").join(" ")
            return ["bash", "-c",
                "printf '%s\\n' " + args + " > " + _cfgPath + " && cava -p " + _cfgPath]
        }
        running: false
        stdout: SplitParser {
            splitMarker: "\n"
            onRead: function(line) {
                const t = line.trim()
                if (t && !t.startsWith("[")) scope._cavaRaw = t
            }
        }
        onExited: cavaRestartTimer.restart()
    }
    Timer { id: cavaRestartTimer; interval: 2000; repeat: false
        onTriggered: if (scope._cavaWanted && !cavaProc.running) cavaProc.running = true }

    Connections {
        target: scope
        function on_PlayingChanged() {
            if (scope._playing && !posProc.running) posProc.running = true
        }
        // Shared popup+widget processes: playerctl metadata.
        function on_ActiveChanged() {
            if (scope._active) {
                if (!pctlProc.running) pctlProc.running = true
            } else {
                pctlProc.running = false
            }
        }
        // Cava runs only while the popup is open and something is playing.
        function on_CavaWantedChanged() {
            if (scope._cavaWanted) {
                if (!cavaProc.running) cavaProc.running = true
            } else {
                cavaProc.running = false
                scope._cavaRaw = ""
            }
        }
    }

    // ── Equalizer (EasyEffects) ─────────────────────────────────────────────
    // 10-band UI driving the 10-band EasyEffects output preset (full range —
    // EasyEffects only supports 10/12/15/30 bands). Gains + active preset
    // persist through Config; edits are debounced, written to
    // ~/.local/share/easyeffects/output/QS-EQ.json (EE 8 data dir) and
    // reloaded via `easyeffects -l QS-EQ` (service auto-started if needed).
    readonly property var  eqFreqs:   [62, 125, 250, 500, 1000, 2000, 4000, 7000, 11000, 15000]
    readonly property var  eqFreqLbl: ["62", "125", "250", "500", "1k", "2k", "4k", "7k", "11k", "15k"]
    readonly property real eqMin:     -12
    readonly property real eqMax:      12
    readonly property var  eqPresets: ({
        "Flat":   [0, 0, 0, 0, 0, 0, 0, 0, 0, 0],
        "Bass":   [7, 6, 4, 1, 0, 0, 0, 0, -1, -2],
        "Treble": [0, 0, 0, 1, 3, 5, 6, 7, 7, 6],
        "Cinema": [6, 4, 0, -2, 1, 3, 4, 5, 4, 3],
        "Vocal":  [-2, 0, 3, 5, 4, 1, -1, -1, -2, -2],
        "Rock":   [5, 3, -1, -1, 2, 4, 5, 4, 3, 2],
        "Pop":    [-1, 2, 4, 4, 2, 0, -1, -1, -1, -1]
    })

    function _eqGains() {
        let g = Config.eqGains
        if (!Array.isArray(g) || g.length !== 10) g = [0, 0, 0, 0, 0, 0, 0, 0, 0, 0]
        return g.slice()
    }
    function setEqGain(i, v) {
        let g = _eqGains()
        g[i] = Math.max(scope.eqMin, Math.min(scope.eqMax, Math.round(v * 2) / 2))
        Config.eqGains  = g
        Config.eqPreset = "Custom"
        eqApplyTimer.restart()
    }
    function applyEqPreset(name) {
        if (!scope.eqPresets[name]) return
        Config.eqGains  = scope.eqPresets[name].slice()
        Config.eqPreset = name
        eqApplyTimer.restart()
    }

    function _eqPresetJson() {
        const g     = _eqGains()
        const freqs = scope.eqFreqs
        const gains = g
        const bands = {}
        for (let i = 0; i < 10; i++) {
            bands["band" + i] = {
                frequency: freqs[i], gain: gains[i], mode: "RLC (BT)",
                mute: false, q: 4.36, slope: "x1", solo: false,
                type: "Bell", width: 4.0
            }
        }
        const eq = {
            balance: 0.0, bypass: false, decramp: "x2", "input-gain": 0.0,
            left: bands, right: bands, mode: "Stereo", "num-bands": 10,
            "output-gain": 0.0, "pitch-left": 1.0, "pitch-right": 1.0,
            "split-channels": false
        }
        // EE 8 load_blocklist() does json["output"]["blocklist"] with .at() —
        // the key MUST exist as a string array or loading fails with
        // "Wrong format in excluded apps list".
        return JSON.stringify({ output: { "equalizer#0": eq,
                                          blocklist: [],
                                          plugins_order: ["equalizer#0"] } }, null, 2)
    }
    function applyEq() {
        const json = _eqPresetJson().replace(/'/g, "'\\''")
        // Headless apply: never let `easyeffects -l` cold-start the full GUI
        // (which flashes a window then drops to the tray). If no service is
        // running, start it with --service-mode --hide-window and wait until
        // the process is actually up, THEN forward the preset load to it.
        eqProc._cmd =
            "mkdir -p \"$HOME/.local/share/easyeffects/output\"; " +
            "printf \'%s\' '" + json + "' > \"$HOME/.local/share/easyeffects/output/QS-EQ.json\"; " +
            "if ! pgrep -x easyeffects >/dev/null 2>&1; then " +
            "easyeffects --service-mode --hide-window >/dev/null 2>&1 & " +
            "for i in $(seq 1 20); do pgrep -x easyeffects >/dev/null 2>&1 && break; sleep 0.25; done; " +
            "fi; " +
            "easyeffects -l QS-EQ >/dev/null 2>&1"
        if (eqProc.running) eqProc.running = false
        eqProc.running = true
    }

    Process {
        id: eqProc
        property string _cmd: "true"
        command: ["bash", "-c", eqProc._cmd]
    }
    Timer { id: eqApplyTimer; interval: 450; repeat: false; onTriggered: scope.applyEq() }

    // ── EQ vertical band slider ─────────────────────────────────────────────
    component EqBandSlider: Item {
        id: band
        required property real gain
        required property string label
        signal gainEdited(real g)
        readonly property real lo: -12
        readonly property real hi:  12
        readonly property real trackH: 120
        width: 34
        height: trackH + 18
        readonly property real norm:  (gain - lo) / (hi - lo)
        readonly property real knobY: trackH * (1 - norm)

        Rectangle {
            x: band.width / 2 - 3; width: 6; height: band.trackH; radius: 3
            color: Qt.rgba(Theme.cScrim.r, Theme.cScrim.g, Theme.cScrim.b, 0.5)
            border.width: 1
            border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.4)
        }
        Rectangle {
            x: 0; width: band.width; height: 1; y: band.trackH / 2
            color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.30)
        }
        Rectangle {
            x: band.width / 2 - 3; width: 6; radius: 3
            y: Math.min(band.trackH / 2, band.knobY)
            height: Math.abs(band.trackH / 2 - band.knobY)
            color: Theme.cPrimary
        }
        Rectangle {
            width: 18; height: 10; radius: 5
            x: band.width / 2 - 9; y: band.knobY - 5
            color: Theme.cOnSecondary
            border.width: 1; border.color: Theme.cPrimary
        }
        Text {
            anchors { top: parent.top; topMargin: band.trackH + 2
                      horizontalCenter: parent.horizontalCenter }
            text: band.label
            font.pixelSize: 9; font.family: Config.labelFont
            color: Qt.rgba(Theme.cOnSurf.r, Theme.cOnSurf.g, Theme.cOnSurf.b, 0.7)
        }
        MouseArea {
            anchors.fill: parent; anchors.margins: -4
            cursorShape: Qt.PointingHandCursor; preventStealing: true
            function toGain(my) {
                const n = 1 - Math.max(0, Math.min(1, my / band.trackH))
                return band.lo + n * (band.hi - band.lo)
            }
            onPressed:         function(m) { band.gainEdited(toGain(m.y)) }
            onPositionChanged: function(m) { if (pressed) band.gainEdited(toGain(m.y)) }
            onWheel: function(e) {
                band.gainEdited(band.gain + (e.angleDelta.y > 0 ? 1 : -1))
                e.accepted = true
            }
        }
    }

    // ── EQ preset pill button ───────────────────────────────────────────────
    component EqPill: Rectangle {
        id: pill
        required property string label
        required property bool active
        signal picked()
        width: pillText.implicitWidth + 20; height: 26; radius: 99
        color: active ? Theme.cSurfaceTint
             : pillMa.containsMouse
               ? Qt.rgba(Theme.cOnSecondary.r, Theme.cOnSecondary.g, Theme.cOnSecondary.b, 0.65)
               : Qt.rgba(Theme.cOnSecondary.r, Theme.cOnSecondary.g, Theme.cOnSecondary.b, 0.5)
        border.width: 0
        border.color: "transparent"
        Behavior on color { ColorAnimation { duration: 140 } }
        Text {
            id: pillText
            anchors.centerIn: parent
            text: pill.label
            font.pixelSize: 11; font.bold: pill.active
            color: pill.active ? Theme.cOnSecondary : Theme.cPrimary
        }
        MouseArea {
            id: pillMa
            anchors.fill: parent; hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onClicked: pill.picked()
        }
    }

    // ── Media Player Card (shared UI for popup + widget) ─────────────────
    component MediaPlayerCard: Item {
        required property var root
        property bool popupMode: false

        id: mediaCard
        // Widget hugs content (popup keeps the disc column + equalizer).
        implicitWidth:  popupMode ? 450 : (80 + controlsRow.implicitWidth)
        implicitHeight: Math.max(mediaCardRow.implicitHeight
                                 + (popupMode ? eqColumn.height + 12 : 31),
                                 popupMode ? 198 : 0)
        width:  implicitWidth
        height: implicitHeight
        // Fused mode: mpPanel's onHeightChanged below is what publishes this
        // card's geometry to Bar.qml, which paints the visible backdrop from it.
        // The equalizer therefore toggles its height instantly while fused (see
        // eqBody) and is revealed by this animation + clip, so the backdrop
        // moves on every frame of the expansion — the CalendarPopup contract.
        // With the animation left on eqBody, the card only follows it through
        // eqColumn.height -> implicitHeight, which costs layout-polish stages
        // and leaves the fused shape trailing, then settling after eqBody ends.
        Behavior on height { enabled: mediaCardMask._fused; NumberAnimation { duration: 240; easing.type: Easing.OutCubic } }
        clip: true

        layer.enabled: !mediaCardMask._sw
        layer.effect: mediaCardMask._sw ? null : mediaCardMaskEffect
        Component {
            id: mediaCardMaskEffect
            MultiEffect {
                maskEnabled:      true
                maskSource:       mediaCardMask
                maskThresholdMin: 0.5
                maskSpreadAtMin:  1.0
            }
        }

        Rectangle {
            id: mediaCardMask
            readonly property bool _sw: GraphicsInfo.api === GraphicsInfo.Software
            anchors.fill: parent
            readonly property bool _fused: popupMode && Config.barMode === "fixed" && Config.fixedFusedPanels
            topLeftRadius:     _fused ? 0 : 20
            topRightRadius:    (_fused && Config.barPosition !== "bottom") ? Config.shellInnerRadius : 20
            bottomLeftRadius:  _fused ? 0 : 20
            bottomRightRadius: (_fused && Config.barPosition === "bottom") ? Config.shellInnerRadius : 20
            color: "white"
            opacity: 0
            layer.enabled: !_sw
        }

        // Base card background
        Rectangle {
            anchors.fill: parent
            topLeftRadius:     mediaCardMask.topLeftRadius
            topRightRadius:    mediaCardMask.topRightRadius
            bottomLeftRadius:  mediaCardMask.bottomLeftRadius
            bottomRightRadius: mediaCardMask.bottomRightRadius
            color: mediaCardMask._fused ? "transparent" : (Config.barRectBgStyle === "gradient" ? "transparent" : Theme.blurBackground)
            Rectangle {
                anchors.fill: parent
                radius: 20
                visible: !mediaCardMask._fused && Config.barRectBgStyle === "gradient"
                gradient: Gradient {
                    orientation: Gradient.Vertical
                    GradientStop { position: 0.0; color: Theme.cScrim }
                    GradientStop { position: 0.5; color: Theme.cInversePrimary }
                    GradientStop { position: 1.0; color: Theme.cScrim }
                }
            }
        }

        // Blurred album art background + 0.15 InversePrimary tint (margins 12, radius 16)
        Item {
            id: bgArtWrap
            anchors.fill: parent
            anchors.margins: 12
            visible: bgArtImg.status === Image.Ready && root.mediaArtUrl !== ""
            opacity: visible ? 1.0 : 0.0
            Behavior on opacity { NumberAnimation { duration: 300 } }

            layer.enabled: !mediaCardMask._sw
            layer.effect: mediaCardMask._sw ? null : innerArtMaskEffect
            Component {
                id: innerArtMaskEffect
                MultiEffect {
                    maskEnabled:      true
                    maskSource:       innerArtMask
                    maskThresholdMin: 0.5
                    maskSpreadAtMin:  1.0
                }
            }

            Rectangle {
                id: innerArtMask
                anchors.fill: parent
                radius: 16
                color: "white"
                opacity: 0
                layer.enabled: !mediaCardMask._sw
            }

            Item {
                anchors.fill: parent
                layer.enabled: bgArtImg.visible && !mediaCardMask._sw
                layer.effect: mediaCardMask._sw ? null : bgArtBlurEffect
                Component {
                    id: bgArtBlurEffect
                    MultiEffect {
                        blurEnabled: true
                        blur: 0.35
                        blurMax: 32
                    }
                }

                Image {
                    id: bgArtImg
                    anchors.fill: parent
                    source: {
                        const u = root.mediaArtUrl || ""
                        if (!u) return ""
                        if (u.startsWith("/")) return "file://" + u
                        return u
                    }
                    fillMode: Image.PreserveAspectCrop
                    smooth: true
                    // Heavily blurred backdrop: cap the decode so a huge cover
                    // doesn't cost a full-res decode + texture upload.
                    sourceSize: Qt.size(512, 512)
                    visible: root.mediaArtUrl !== ""
                    opacity: mediaCardMask._sw ? 0.0 : 1.0
                }
            }

            // Software-renderer rounded static backdrop thumbnail (both popup & widget)
            Canvas {
                id: swBgArtCanvas
                anchors.fill: parent
                visible: mediaCardMask._sw && bgArtImg.status === Image.Ready && root.mediaArtUrl !== ""
                function _repaint() {
                    if (visible) Qt.callLater(requestPaint)
                }
                onVisibleChanged: _repaint()
                onWidthChanged: _repaint()
                onHeightChanged: _repaint()
                Connections {
                    target: bgArtImg
                    function onStatusChanged() { swBgArtCanvas._repaint() }
                    function onSourceChanged() { swBgArtCanvas._repaint() }
                }
                Connections {
                    target: root
                    function onMediaArtUrlChanged() { swBgArtCanvas._repaint() }
                }
                onPaint: {
                    const ctx = getContext("2d")
                    ctx.reset()
                    if (bgArtImg.status !== Image.Ready || width <= 0 || height <= 0) return
                    const r = Math.min(16, width / 2, height / 2)
                    ctx.beginPath()
                    ctx.moveTo(r, 0)
                    ctx.lineTo(width - r, 0)
                    ctx.quadraticCurveTo(width, 0, width, r)
                    ctx.lineTo(width, height - r)
                    ctx.quadraticCurveTo(width, height, width - r, height)
                    ctx.lineTo(r, height)
                    ctx.quadraticCurveTo(0, height, 0, height - r)
                    ctx.lineTo(0, r)
                    ctx.quadraticCurveTo(0, 0, r, 0)
                    ctx.closePath()
                    ctx.clip()
                    // PreserveAspectCrop math
                    const iw = bgArtImg.sourceSize.width || bgArtImg.implicitWidth || width
                    const ih = bgArtImg.sourceSize.height || bgArtImg.implicitHeight || height
                    const scale = Math.max(width / iw, height / ih)
                    const dw = iw * scale
                    const dh = ih * scale
                    ctx.globalAlpha = 0.42
                    ctx.drawImage(bgArtImg, (width - dw) / 2, (height - dh) / 2, dw, dh)
                }
            }

            Rectangle {
                anchors.fill: parent
                radius: 16
                //visible: !mediaCardMask._fused
                color: Qt.rgba(Theme.cInversePrimary.r, Theme.cInversePrimary.g, Theme.cInversePrimary.b, 0.3)
            }
        }

        // Card Border
        Rectangle {
            anchors.fill: parent
            topLeftRadius:     mediaCardMask.topLeftRadius
            topRightRadius:    mediaCardMask.topRightRadius
            bottomLeftRadius:  mediaCardMask.bottomLeftRadius
            bottomRightRadius: mediaCardMask.bottomRightRadius
            color: "transparent"
            border.width: mediaCardMask._fused ? 0 : Config.barBorderWidth
            border.color: Qt.rgba(Config.barBorderColor.r, Config.barBorderColor.g,
                                  Config.barBorderColor.b, Config.barBorderAlpha)
        }

        // Top Glass Sheen
        Rectangle {
            anchors { top: parent.top; left: parent.left; right: parent.right }
            height: 40; radius: 40; color: "transparent"
            visible: !mediaCardMask._fused
            gradient: Gradient {
                GradientStop { position: 0.0; color: Qt.rgba(1, 1, 1, 0.06) }
                GradientStop { position: 1.0; color: Qt.rgba(1, 1, 1, 0.00) }
            }
        }

        RowLayout {
            id: mediaCardRow
            anchors { left: parent.left; right: parent.right; top: parent.top; margins: 14 }
            spacing: 12

            // ── Left Sidebar Pill (Minimized Indicators & Tab Switcher) ───
            Rectangle {
                id: sidebarPill
                Layout.alignment: Qt.AlignVCenter
                implicitWidth: 14
                implicitHeight: Math.max(14, 14 + (root.mediaPlayers.length - 1) * 12)
                radius: 7
                color: Qt.rgba(Theme.cOnSecondary.r, Theme.cOnSecondary.g, Theme.cOnSecondary.b, 0.7)
                border.width: 1
                border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.25)
                Behavior on implicitHeight { NumberAnimation { duration: 200; easing.type: Easing.InOutQuad } }

                MouseArea {
                    anchors.fill: parent
                    z: -1
                    preventStealing: true
                    onWheel: function(e) {
                        const count = Math.max(1, root.mediaPlayers.length)
                        if (count <= 1) return
                        if (e.angleDelta.y < 0) {
                            root.selectPlayer((root.activePlayerIndex + 1) % count)
                        } else if (e.angleDelta.y > 0) {
                            root.selectPlayer((root.activePlayerIndex - 1 + count) % count)
                        }
                    }
                }

                ColumnLayout {
                    anchors.centerIn: parent
                    spacing: 4

                    Repeater {
                        model: root.mediaPlayers.length > 0 ? root.mediaPlayers.length : 1
                        delegate: Item {
                            required property int index
                            width: 10; height: 8
                            readonly property var pObj: index < root.mediaPlayers.length ? root.mediaPlayers[index] : null
                            readonly property bool isActive: index === root.activePlayerIndex

                            Rectangle {
                                anchors.centerIn: parent
                                width: parent.isActive ? 6 : 4
                                height: parent.isActive ? 6 : 4
                                radius: width / 2
                                color: parent.isActive
                                    ? Theme.cPrimary
                                    : Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.35)
                                Behavior on width { NumberAnimation { duration: 150 } }
                                Behavior on height { NumberAnimation { duration: 150 } }
                                Behavior on color { ColorAnimation { duration: 150 } }
                            }

                            MouseArea {
                                anchors.fill: parent
                                anchors.margins: -3
                                cursorShape: Qt.PointingHandCursor
                                onClicked: root.selectPlayer(index)
                            }
                        }
                    }
                }
            }

            // ── Left Column: Title, Artist, Seek Bar, Controls ──
            ColumnLayout {
                id: leftCol
                // Widget caps to the controls-row width; popup stretches.
                Layout.fillWidth: mediaCard.popupMode
                Layout.maximumWidth: mediaCard.popupMode ? 16777215
                                                          : controlsRow.implicitWidth
                spacing: 6

                // Title
                Text {
                    Layout.fillWidth: true
                    text: root.mediaTitle !== "" ? root.mediaTitle : "No media"
                    color: Theme.cOnSurf
                    font.pixelSize: 13; font.weight: Font.DemiBold
                    elide: Text.ElideRight
                }

                // Artist
                Text {
                    Layout.fillWidth: true
                    text: root.mediaArtist
                    color: Theme.cOnSurf
                    font.pixelSize: 11; elide: Text.ElideRight
                    visible: text !== ""
                }

                // ── Seek Bar ──────────────────────────────────────────
                Item {
                    id: seekBarItem
                    Layout.fillWidth: true
                    height: 28
                    visible: root.mediaDuration > 0

                    property bool _drag:     false
                    property real _dragNorm: 0
                    readonly property real _norm: root.mediaDuration > 0
                        ? (_drag ? _dragNorm
                                 : Math.max(0, Math.min(1, root.mediaPosition / root.mediaDuration)))
                        : 0

                    function _fmt(s) {
                        const m  = Math.floor(s / 60)
                        const ss = Math.floor(s % 60)
                        return m + ":" + (ss < 10 ? "0" : "") + ss
                    }

                    Text {
                        anchors.left: parent.left; anchors.top: parent.top
                        text: seekBarItem._fmt(
                            seekBarItem._drag
                                ? seekBarItem._dragNorm * root.mediaDuration
                                : root.mediaPosition)
                        color: Theme.cOnSurf; font.pixelSize: 9
                    }
                    Text {
                        anchors.right: parent.right; anchors.top: parent.top
                        text: seekBarItem._fmt(root.mediaDuration)
                        color: Theme.cOnSurf; font.pixelSize: 9
                    }

                    Item {
                        id: trough
                        anchors.bottom: parent.bottom
                        anchors.left: parent.left; anchors.right: parent.right
                        height: 14

                        Rectangle {
                            anchors.fill: parent; radius: 99
                            color: Qt.rgba(Theme.cScrim.r, Theme.cScrim.g, Theme.cScrim.b, 0.4)
                            border.width: 1
                            border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.45)
                        }

                        Item {
                            x: 3; y: 3
                            width:  Math.max(0, (trough.width - 6) * seekBarItem._norm)
                            height: 8; clip: true
                            Rectangle {
                                width: trough.width - 6; height: 8; radius: 4
                                gradient: Gradient {
                                    orientation: Gradient.Horizontal
                                    GradientStop { position: 0.0; color: Theme.cInversePrimary }
                                    GradientStop { position: 1.0; color: Theme.cOnSecondary }
                                }
                            }
                        }

                        Text {
                            text: "󰟃"
                            font.family: "Symbols Nerd Font Mono"; font.pixelSize: 13
                            color: Theme.cPrimary
                            style: Text.Outline; styleColor: Qt.rgba(0,0,0,0.25)
                            x: {
                                const tw = trough.width - 6
                                const cx = 3 + tw * seekBarItem._norm - implicitWidth / 2
                                return Math.max(1, Math.min(trough.width - implicitWidth - 1, cx))
                            }
                            y: (trough.height - implicitHeight) / 2
                        }

                        MouseArea {
                            anchors.fill: parent
                            hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                            preventStealing: true
                            function _n(mx) { return Math.max(0, Math.min(1, mx / trough.width)) }
                            onPressed:         function(m) { seekBarItem._drag = true;  seekBarItem._dragNorm = _n(m.x) }
                            onPositionChanged: function(m) { if (pressed) seekBarItem._dragNorm = _n(m.x) }
                            onReleased:        function(m) {
                                seekBarItem._dragNorm = _n(m.x)
                                seekBarItem._drag = false
                                seekProc.seek(_n(m.x) * root.mediaDuration)
                            }
                            onWheel: function(e) {
                                const d = (e.angleDelta.y > 0 ? 1 : -1) * 5
                                seekProc.seek(Math.max(0, Math.min(root.mediaDuration, root.mediaPosition + d)))
                            }
                        }
                    }
                }

                // ── Playback Controls ─────────────────────────────────
                RowLayout {
                    id: controlsRow
                    spacing: 6

                    Repeater {
                        model: [
                            { i: "󰒞", c: "shuffle",
                              a: root.mediaShuffleStatus === "on" },
                            { i: "󰒮", c: "previous",   a: false },
                            { i: root.mediaStatus === "Playing" ? "󰏤" : "󰐊",
                              c: "play-pause",  a: false },
                            { i: "󰒭", c: "next",        a: false },
                            { i: root.mediaLoopStatus === "track"    ? "󰑘"
                                 : (root.mediaLoopStatus === "playlist" ? "󰑖" : "󰑗"),
                              c: "loop",
                              a: root.mediaLoopStatus !== "none" }
                        ]
                        delegate: Rectangle {
                            required property var modelData
                            required property int index
                            width: 30; height: 30; radius: width / 2
                            readonly property bool isCenter: index === 2
                            readonly property bool isActive: modelData.a
                            // Material You icon buttons: centre = SurfaceTint fill with an
                            // OnSecondary glyph, others = OnSecondary fill with a SurfaceTint
                            // glyph. Hover dims fill+glyph to 0.75, press snaps back to 1.0;
                            // only the play/pause glyph itself swaps with playback state.
                            readonly property real _alpha: bma.pressed ? 1.0 : (bma.containsMouse ? 0.75 : 1.0)
                            color: isCenter
                                ? Qt.rgba(Theme.cSurfaceTint.r, Theme.cSurfaceTint.g, Theme.cSurfaceTint.b, _alpha)
                                : Qt.rgba(Theme.cOnSecondary.r, Theme.cOnSecondary.g, Theme.cOnSecondary.b, _alpha)
                            // Active shuffle/loop keeps a tint ring so state stays readable.
                            border.width: isActive ? 2 : 0
                            border.color: Theme.cSurfaceTint
                            Behavior on color { ColorAnimation { duration: 100 } }
                            Text {
                                anchors.centerIn: parent
                                text: modelData.i
                                // Uniform glyph size ~3/4 of the old 14px transport icons.
                                font.pixelSize: 11; font.family: "Symbols Nerd Font Mono"
                                color: isCenter
                                    ? Qt.rgba(Theme.cOnSecondary.r, Theme.cOnSecondary.g, Theme.cOnSecondary.b, parent._alpha)
                                    : Qt.rgba(Theme.cSurfaceTint.r, Theme.cSurfaceTint.g, Theme.cSurfaceTint.b, parent._alpha)
                                Behavior on color { ColorAnimation { duration: 100 } }
                            }
                            MouseArea {
                                id: bma; anchors.fill: parent; hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: root.playerAction(modelData.c)
                            }
                        }
                    }
                }
            }

            // ── Right Column: Radial Cava + Spinning Album Disc (popup only) ─
            Item {
                visible: mediaCard.popupMode
                width: 170; height: 170
                Layout.alignment: Qt.AlignVCenter

                Canvas {
                    id: radialCava
                    anchors.fill: parent
                    visible: root._anyPlaying
                    property var _bars:     []
                    property int _barCount: 24

                    onVisibleChanged: if (visible) requestPaint()
                    onWidthChanged: if (visible) requestPaint()

                    Connections {
                        target: scope
                        function on_CavaRawChanged() {
                            if (!root._cavaRaw || !radialCava.visible) return
                            const vals = root._cavaRaw.split(";")
                            radialCava._bars = []
                            for (let i = 0; i < radialCava._barCount; i++) {
                                const v = parseInt(vals[i % vals.length])
                                radialCava._bars.push(isNaN(v) ? 0 : v / 7.0)
                            }
                            radialCava.requestPaint()
                        }
                    }

                    onPaint: {
                        const ctx    = getContext("2d")
                        ctx.reset()
                        const cx = width / 2, cy = height / 2
                        const innerR  = 52
                        const maxBarH = 28

                        for (let i = 0; i < _barCount; i++) {
                            const amp = _bars[i] || 0
                            if (amp < 0.01) continue
                            const angle = (i / _barCount) * Math.PI * 2 - Math.PI / 2
                            const barH  = 2 + amp * (maxBarH - 2)
                            ctx.beginPath()
                            ctx.strokeStyle = Qt.rgba(
                                Theme.cWc9.r, Theme.cWc9.g, Theme.cWc9.b, 1.0).toString()
                            ctx.lineWidth = 5.5
                            ctx.lineCap   = "butt"
                            ctx.moveTo(cx + Math.cos(angle) * innerR,
                                       cy + Math.sin(angle) * innerR)
                            ctx.lineTo(cx + Math.cos(angle) * (innerR + barH),
                                       cy + Math.sin(angle) * (innerR + barH))
                            ctx.stroke()
                        }
                    }
                }

                Rectangle {
                    id: artDisc
                    anchors.centerIn: parent
                    width: 92; height: 92; radius: 99
                    color: Theme.cSurfHi
                    antialiasing: true
                    layer.enabled: !mediaCardMask._sw
                    layer.smooth:  true
                    // Phase-synced with the bar island disc and the pinned
                    // widget: all read the single MediaPlayerState spin driver
                    // (16s/rev spin, snappy 0.5s ease-out settle to 0° on pause).
                    rotation: MediaPlayerState.discAngle
                    // Circular crop done on-GPU (same mask pattern as the card)
                    // instead of a pre-baked ImageMagick PNG, so the disc always
                    // samples the full-res art and stays crisp across hide/show.
                    Rectangle {
                        id: discMask
                        anchors.fill: parent
                        radius: 46
                        color: "white"
                        opacity: 0
                        layer.enabled: !mediaCardMask._sw
                    }

                    Image {
                        id: artImg
                        anchors.fill: parent
                        // Mask lives on the STATIC image, not the rotating disc:
                        // a layer.effect on the RotationAnimator target freezes it.
                        layer.enabled: !mediaCardMask._sw
                        layer.effect: mediaCardMask._sw ? null : popupArtMaskEffect
                        Component {
                            id: popupArtMaskEffect
                            MultiEffect {
                                maskEnabled:      true
                                maskSource:       discMask
                                maskThresholdMin: 0.5
                                maskSpreadAtMin:  1.0
                            }
                        }
                        // Decode the ORIGINAL art natively at 2x the 92px disc
                        // (Qt image loading, no magick/curl). sourceSize + mipmap
                        // keep the rotating disc sharp; caching the texture means
                        // hide/reshow reuses it instead of re-decoding softer.
                        readonly property string _resolvedUrl: {
                            const u = root.mediaArtUrl || ""
                            if (!u) return ""
                            if (u.startsWith("/") || u.startsWith("file://")) return u.startsWith("file://") ? u : "file://" + u
                            return u
                        }
                        source: _resolvedUrl
                        sourceSize: Qt.size(184, 184)
                        fillMode: Image.PreserveAspectCrop
                        smooth: true; mipmap: true
                        visible: !mediaCardMask._sw && root.mediaArtUrl !== "" && status === Image.Ready
                    }
                    // Software-renderer circular album art fallback (loads directly via Canvas.loadImage
                    // so it never depends on a hidden/opacity-0 Image item). Keep visible while an
                    // art URL is present so Qt initializes the Canvas backend and fires onImageLoaded.
                    Canvas {
                        id: swPopupArtCanvas
                        anchors.fill: parent
                        visible: mediaCardMask._sw && artImg._resolvedUrl !== ""
                        property string _src: ""
                        property bool _ready: false
                        function _sync() {
                            const u = artImg._resolvedUrl
                            if (!mediaCardMask._sw || !u) { _src = ""; _ready = false; return }
                            if (_src !== u) {
                                _src = u
                                _ready = isImageLoaded(u)
                                if (!_ready) loadImage(u)
                            } else if (!_ready && isImageLoaded(u)) {
                                _ready = true
                            }
                            if (_ready) Qt.callLater(requestPaint)
                        }
                        Component.onCompleted: _sync()
                        onAvailableChanged: if (available) _sync()
                        onVisibleChanged: if (visible) _sync()
                        onWidthChanged: _sync()
                        onHeightChanged: _sync()
                        Connections {
                            target: mediaCard
                            function onVisibleChanged() {
                                if (mediaCard.visible) swPopupArtCanvas._sync()
                            }
                        }
                        Connections {
                            target: root
                            function onPopupVisibleChanged() {
                                if (root.popupVisible) swPopupArtCanvas._sync()
                            }
                        }
                        onImageLoaded: {
                            if (_src && isImageLoaded(_src)) {
                                _ready = true
                                Qt.callLater(requestPaint)
                            }
                        }
                        Connections {
                            target: artImg
                            function on_ResolvedUrlChanged() { swPopupArtCanvas._sync() }
                        }
                        onPaint: {
                            const ctx = getContext("2d")
                            ctx.reset()
                            if (!_src || !isImageLoaded(_src) || width <= 0 || height <= 0) return
                            const r = Math.min(width, height) / 2
                            ctx.beginPath()
                            ctx.arc(width / 2, height / 2, r, 0, Math.PI * 2)
                            ctx.closePath()
                            ctx.clip()
                            ctx.drawImage(_src, 0, 0, width, height)
                        }
                    }
                    Text {
                        anchors.centerIn: parent; visible: mediaCardMask._sw ? (artImg._resolvedUrl === "" || !swPopupArtCanvas._ready) : !artImg.visible
                        text: "󰫔"; font.pixelSize:90; font.family:"Symbols Nerd Font Mono"
                        color: Theme.cScrim; opacity: 1.0
                    }
                    Rectangle {
                        anchors.fill: parent
                        radius: width / 2
                        color: "transparent"
                        border.width: 1
                        border.color: Theme.cWc11
                    }
                }
            }
        }

        // ── Equalizer section (popup only) ──────────────────────────────
        Column {
            id: eqColumn
            anchors {
                left: parent.left; right: parent.right
                top: mediaCardRow.bottom
                topMargin: -15
                leftMargin: 16; rightMargin: 16
            }
            spacing: 8
            visible: mediaCard.popupMode

            // "Equalizer · <preset>" as a compact segmented-style pill; the whole
            // pill is the expand/collapse toggle (chevron glyph removed). The x:24
            // wrapper keeps it aligned with the control buttons even though the
            // column margin is 16 now (widened for the 10-band slider container).
            Item {
                width: parent.width; height: eqToggle.height
                Rectangle {
                    id: eqToggle
                    x: 24
                    width: eqHeaderRow.implicitWidth + 22
                    height: 24; radius: 99
                    color: Qt.rgba(Theme.cOnSecondary.r, Theme.cOnSecondary.g, Theme.cOnSecondary.b, 0.5)
                    Row {
                        id: eqHeaderRow
                        anchors.centerIn: parent
                        spacing: 6
                        Text {
                            anchors.verticalCenter: parent.verticalCenter
                            text: "Equalizer"
                            font.pixelSize: 12; font.weight: Font.DemiBold
                            color: Theme.cOnSurf
                        }
                        Text {
                            anchors.verticalCenter: parent.verticalCenter
                            text: "\u00b7 " + Config.eqPreset
                            font.pixelSize: 11; color: Theme.cPrimary
                        }
                    }
                    MouseArea {
                        anchors.fill: parent
                        cursorShape: Qt.PointingHandCursor
                        onClicked: Config.eqExpanded = !Config.eqExpanded
                    }
                }
            }

            Column {
                id: eqBody
                width: parent.width
                spacing: 10
                // Smooth reveal: animate height + opacity (clipped) instead of
                // toggling visibility, mirroring the history panel expansion.
                height: Config.eqExpanded ? implicitHeight : 0
                Behavior on height  { enabled: !mediaCardMask._fused; NumberAnimation { duration: 240; easing.type: Easing.OutCubic } }
                Behavior on opacity { NumberAnimation { duration: 200 } }
                opacity: Config.eqExpanded ? 1.0 : 0.0
                clip: true

                Item {
                    width: parent.width; height: eqTrack.height + 24
                    Rectangle {
                        anchors.centerIn: eqTrack
                        width:  eqTrack.width + 24
                        height: eqTrack.height + 24
                        radius: 14
                        color: Qt.rgba(Theme.cOnSecondary.r, Theme.cOnSecondary.g, Theme.cOnSecondary.b, 0.25)
                    }
                    Item {
                        id: eqTrack
                        anchors.centerIn: parent
                        width:  10 * 34 + 9 * 6
                        height: 138
                        Canvas {
                            id: eqCurve
                            anchors { left: parent.left; right: parent.right; top: parent.top }
                            height: 120
                            onPaint: {
                                const ctx = getContext("2d")
                                ctx.reset()
                                function rgba(c, a) {
                                    return "rgba(" + Math.round(c.r * 255) + "," +
                                           Math.round(c.g * 255) + "," +
                                           Math.round(c.b * 255) + "," + a + ")"
                                }
                                const g = root._eqGains(), n = g.length
                                const step = eqTrack.width / n
                                const xs = [], ys = []
                                for (let i = 0; i < n; i++) {
                                    xs.push(step * (i + 0.5))
                                    const norm = (g[i] - root.eqMin) / (root.eqMax - root.eqMin)
                                    ys.push(120 * (1 - norm))
                                }
                                const grad = ctx.createLinearGradient(0, 0, eqTrack.width, 0)
                                grad.addColorStop(0, rgba(Theme.cInversePrimary, 1))
                                grad.addColorStop(1, rgba(Theme.cOnSecondary, 1))
                                ctx.strokeStyle = grad
                                ctx.lineWidth = 2; ctx.lineJoin = "round"; ctx.lineCap = "round"
                                ctx.beginPath(); ctx.moveTo(xs[0], ys[0])
                                for (let i = 1; i < n - 1; i++) {
                                    const xc = (xs[i] + xs[i + 1]) / 2
                                    const yc = (ys[i] + ys[i + 1]) / 2
                                    ctx.quadraticCurveTo(xs[i], ys[i], xc, yc)
                                }
                                ctx.lineTo(xs[n - 1], ys[n - 1])
                                ctx.stroke()
                            }
                            Connections {
                                target: Config
                                function onEqGainsChanged() { if (eqCurve.visible) eqCurve.requestPaint() }
                            }
                        }
                        Row {
                            anchors.fill: parent
                            spacing: 6
                            Repeater {
                                model: 10
                                EqBandSlider {
                                    required property int index
                                    gain:  Config.eqGains[index] || 0
                                    label: root.eqFreqLbl[index]
                                    onGainEdited: function(g) { root.setEqGain(index, g) }
                                }
                            }
                        }
                    }
                }

                Row {
                    anchors.horizontalCenter: parent.horizontalCenter
                    spacing: 4
                    Repeater {
                        model: ["Flat", "Bass", "Treble", "Cinema", "Vocal", "Rock", "Pop"]
                        EqPill {
                            required property var modelData
                            label:  modelData
                            active: Config.eqPreset === modelData
                            onPicked: root.applyEqPreset(modelData)
                        }
                    }
                }
            }
        }
    }

    // ── Top-Layer Popup Surface ─────────────────────────────────────────
    //  Anchored to the left, tracking the same left margin as the bar/
    //  left-island's leftmost module (mirrors WorkspacesPopup's left-margin
    //  logic) and the same top/bottom gap logic as ClockPopup/other bar
    //  popups (mirrors Config.barPosition — "top" or "bottom").
    PanelWindow {
        id: mpPopup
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
        // Same ladder as the other island popups (Notifications/StartMenu/
        // Weather/SystemMonitor): flush to the shell arm when fused, 4px off it
        // in plain fixed. Config.popupSideMargin is exactly shellArmThickness
        // in fixed mode, so falling back to it here left the card flush.
        readonly property real _leftMargin: _fused ? Config.shellArmThickness : Config.barMode === "fixed" ? (Config.shellArmThickness + 4) : Config.popupSideMargin

        anchors { top: !_barAtBottom; bottom: _barAtBottom; left: true; right: true }
        margins {
            top:    _barAtBottom ? 0 : _barGap
            bottom: _barAtBottom ? _barGapBot : 0
        }

        // Full-screen backdrop (StartMenu/Calendar style): the surface spans the
        // whole monitor so the z:-1 MouseArea catches a click anywhere outside the
        // card. Exactly one of top/bottom is anchored, so the height stays
        // constant and never resizes per-frame; the card positions itself inside.
        implicitWidth:  (screen ? screen.width  : 1920)
        implicitHeight: (screen ? screen.height : 1080)
        exclusionMode: ExclusionMode.Ignore
        WlrLayershell.layer: FusedPopups.surfaceLayer
        WlrLayershell.namespace: "quickshell"
        WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
        color: "transparent"
        visible: MediaPlayerPopupState.visible && !((Config.barMode === "fixed" && Config.fixedFusedPanels) && FusedPopups.fullscreen)

        Connections {
            target: (typeof HyprlandFocusedClient !== "undefined") ? HyprlandFocusedClient : null
            ignoreUnknownSignals: true
            function onAddressChanged() {
                if (HyprlandFocusedClient.address !== "")
                    MediaPlayerPopupState.close()
            }
        }

        MouseArea { anchors.fill: parent; z: -1; onClicked: MediaPlayerPopupState.close() }

        MediaPlayerCard {
            id: mpPanel
            root: scope
            popupMode: true
            anchors {
                left: parent.left; leftMargin: mpPopup._leftMargin
                top:    !mpPopup._barAtBottom ? parent.top    : undefined
                bottom:  mpPopup._barAtBottom ? parent.bottom : undefined
            }
            // Cascade open: the Loader recreates this window on every open, so
            // animate opacity/scale on creation (same pattern as notif toasts).
            // Fused mode takes the other route (StartMenuPopup parity) and reads
            // the backdrop's own progress: these three animations each start on a
            // different frame — layout settle, surface map, teardown — and that
            // one- or two-frame spread is precisely the drift being reported.
            readonly property real _fuseProg: mpPopup._fused
                ? FusedPopups.shapeProgress("media") : 1.0
            transformOrigin: mpPopup._barAtBottom ? Item.BottomLeft : Item.TopLeft
            opacity: mpPopup._fused ? mpPanel._fuseProg : 1.0
            NumberAnimation on opacity { from: 0; to: 1; duration: 220; easing.type: Easing.OutCubic; running: !mpPopup._fused }
            NumberAnimation on scale   { from: 0.92; to: 1; duration: 220; easing.type: Easing.OutCubic; running: !mpPopup._fused }
            transform: Translate {
                id: mpSlide
                y: mpPopup._fused
                    ? (1.0 - mpPanel._fuseProg) * (mpPopup._barAtBottom ? 12 : -12)
                    : 0
            }

            function _syncFused() {
                const on = mpPopup._fused && MediaPlayerPopupState.visible
                FusedPopups.set("media", "left", on, mpPopup._leftMargin, width, height)
            }
            onWidthChanged: _syncFused()
            onHeightChanged: _syncFused()
            Connections {
                target: mpPopup
                function on_FusedChanged() { mpPanel._syncFused() }
            }
            Connections {
                target: MediaPlayerPopupState
                function onVisibleChanged() { mpPanel._syncFused() }
            }
            Connections {
                target: FusedPopups
                function onClosedByFusion(id) { if (id === "media") MediaPlayerPopupState.close() }
            }
            Component.onCompleted: _syncFused()
            Component.onDestruction: FusedPopups.set("media", "left", false, 0, 0, 0)
        }
    }

    // ── Overlay-Layer Draggable Widget Surface ─────────────────────────────
    PinnedWidgetWindow {
        id: mediaWidget
        active: MediaPlayerPopupState.widgetVisible
        widgetNamespace: "quickshell"
        
        WlrLayershell.layer: WlrLayer.Overlay

        onActiveChanged: {
            if (active) {
                mediaWidget.posX = MediaPlayerPopupState.widgetX
                mediaWidget.posY = MediaPlayerPopupState.widgetY
            }
            // process lifecycle handled centrally by the on_ActiveChanged Connections above
        }
        onPositionCommitted: function(x, y) {
            MediaPlayerPopupState.widgetX = Math.round(x)
            MediaPlayerPopupState.widgetY = Math.round(y)
        }

        // Widget Card Body
        MediaPlayerCard { root: scope }
    }
}
