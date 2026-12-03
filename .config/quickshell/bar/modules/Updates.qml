import QtQuick
import QtQuick.Layouts
import Quickshell.Io
import ".."

// Combined updates indicator — system packages + HyprCandy Plus dotfiles.
// Shows 󰏗 when everything is up-to-date, 󰏖 (OnSurfVar colour) when any
// updates are pending.  Click opens UpdatesPopup with two sections.
Item {
    id: root
    Layout.alignment: Qt.AlignVCenter
    implicitWidth:  updIcon.implicitWidth + Config.moduleHPad * 2 
    implicitHeight: Config.moduleHeight

    // ── System update state ───────────────────────────────────────────────────
    property string _text:       "󰏗"
    property string _tooltip:    "Checking for updates…"
    property bool   _hasUpdates: false
    property bool   _checking:   false
    property string _sysBuffer:  ""

    // ── HC update state ───────────────────────────────────────────────────────
    property bool   _hcHasUpdates: false
    property bool   _hcChecking:   false
    property string _hcBuffer:     ""

    readonly property bool _anyUpdates: _hasUpdates || UpdatesPopupState.hcHasUpdates
    readonly property bool _anyChecking: _checking   || _hcChecking
    readonly property bool _online: NetworkState.netType !== "offline"
    property bool _wasOnline: NetworkState.netType !== "offline"

    on_CheckingChanged: UpdatesPopupState.sysChecking = _checking

    // ── Gaming detection ────────────────────────────────────────────────────────
    // Process/executable name fragments for common Linux gaming launchers,
    // compatibility layers, and overlays. Matched with `pgrep -f` (regex, OR'd).
    // Add more here as needed — kept as a single property for easy tuning.
    readonly property var _gamingPatterns: [
        "steam", "steamwebhelper", "lutris", "heroic", "Heroic",
        "faugus", "legendary", "bottles", "minigalaxy", "playonlinux",
        "gamescope", "gamemoderun", "gamemoded", "mangohud",
        "wine64-preloader", "wineserver", "proton", "retroarch"
    ]

    // ── Trigger a fresh scan of both checks — skipped offline or while gaming ──
    function rescan() {
        if (!root._online) {
            if (!root._hasUpdates && root._tooltip === "Checking for updates…")
                root._tooltip = "Offline — update check paused"
            return
        }
        if (_gamingCheckProc.running) return
        // Flip the "checking" flags immediately so the spinner animation
        // covers the gaming-detection step too, not just the real checks.
        root._checking   = true
        root._hcChecking = true
        _gamingCheckProc.running = true
    }

    // Actually kicks off the two check processes (called once we know the
    // user isn't gaming).
    function _rescanNow() {
        root._hcBuffer  = ""
        root._sysBuffer = ""
        if (!checkProc.running)   checkProc.running   = true
        if (!hcCheckProc.running) hcCheckProc.running = true
    }

    // Exit code 0 → a gaming pattern matched, so skip the scan entirely.
    // Non-zero → clear to proceed.
    Process {
        id: _gamingCheckProc
        command: ["pgrep", "-x", root._gamingPatterns.join("|")]
        running: false
        onExited: (code) => {
            running = false
            if (code === 0) {
                // Gaming detected — abort, drop the spinner we optimistically started.
                root._checking   = false
                root._hcChecking = false
                return
            }
            root._rescanNow()
        }
    }

    // ── System update check ───────────────────────────────────────────────────
    Process {
        id: checkProc
        command: [Config.scriptsDir + "/system-update.sh"]

        onRunningChanged: {
            root._checking = running
            if (running) root._sysBuffer = ""
        }

        stdout: SplitParser {
            splitMarker: "\n"
            onRead: function(l) {
                const t = l.trim()
                if (t) root._sysBuffer = t
            }
        }

        onExited: {
            const t = root._sysBuffer.trim()
            if (!t) return
            try {
                const d = JSON.parse(t)
                root._text       = d.text    || "󰏗"
                root._tooltip    = d.tooltip || "System is up to date"
                root._hasUpdates = !!(d.text && d.text !== "󰏗")
            } catch(e) {
                root._text       = t
                root._tooltip    = t
                root._hasUpdates = false
            }
        }
    }

    // ── HC update check ───────────────────────────────────────────────────────
    Process {
        id: hcCheckProc
        command: [Config.scriptsDir + "/hc-update-check.sh"]

        onRunningChanged: root._hcChecking = running

        stdout: SplitParser {
            splitMarker: "\n"
            onRead: function(l) {
                const t = l.trim()
                if (t) root._hcBuffer = t
            }
        }

        onExited: {
            const t = root._hcBuffer.trim()
            if (!t) return
            try {
                const d = JSON.parse(t)
                const hasUp = !!d.hasUpdates
                const noSt  = !!d.noStore
                const tip   = d.tooltip || ""
                root._hcHasUpdates = hasUp
                UpdatesPopupState.updateHC(hasUp, tip, noSt)
            } catch(e) {
                // leave previous state
            }
            root._hcBuffer = ""
        }
    }

    // ── Startup delay (avoids singleton race on bar init) ─────────────────────
    Timer {
        id: startupDelay
        interval: 1500; running: root._online; repeat: false
        onTriggered: root.rescan()
    }

    // ── Network connect trigger (auto-scan when Wi-Fi/Ethernet comes up) ─────
    Timer {
        id: netConnectDelay
        interval: 2500; running: false; repeat: false
        onTriggered: if (root._online) root.rescan()
    }
    Connections {
        target: NetworkState
        function onNetTypeChanged() {
            const nowOnline = NetworkState.netType !== "offline"
            if (nowOnline && !root._wasOnline) netConnectDelay.restart()
            else if (!nowOnline && !root._hasUpdates) root._tooltip = "Offline — update check paused"
            root._wasOnline = nowOnline
        }
    }

    // ── Hourly poll (paused while offline) ────────────────────────────────────
    Timer {
        interval: 3600000; running: root._online; repeat: true
        onTriggered: root.rescan()
    }

    // ── Icon ──────────────────────────────────────────────────────────────────
    Text {
        id: updIcon
        property real _rot: 0
        anchors.centerIn: parent
        text:  root._anyChecking ? "\u{F1978}"
                                 : (root._anyUpdates ? "󰏖" : "󰏗")
        color: root._anyChecking ? Config.rightGroupColor
             : root._anyUpdates  ? Theme.cPrimary
             :                     Config.rightGroupColor
        font.family:    Config.fontFamily
        font.pixelSize: Config.fontSize
        font.weight:    Config.fontWeight
        rotation: _rot
        NumberAnimation on _rot {
            running: root._anyChecking
            from: 0; to: 360; duration: 1200; loops: Animation.Infinite
            easing.type: Easing.Linear
        }
        Connections {
            target: root
            function on_AnyCheckingChanged() { if (!root._anyChecking) updIcon._rot = 0 }
        }
        Behavior on color { ColorAnimation { duration: 150 } }
    }

    Rectangle {
        id: updBadge
        visible: root._anyUpdates
        anchors { top: updIcon.top; right: updIcon.right; topMargin: -3; rightMargin: -6 }
        width: badgeLabel.implicitWidth + 4
        height: 10; radius: 5
        color: Theme.cPrimary

        Text {
            id: badgeLabel
            anchors.centerIn: parent
            text: "󰇚"
            color: Theme.cOnPrimary
            font.family:    Config.fontFamily
            font.pixelSize: 7
            font.weight: Font.Bold
        }
    }

    opacity: ma.containsMouse ? 0.7 : 1.0
    Behavior on opacity { NumberAnimation { duration: 80 } }

    MouseArea {
        id: ma
        anchors.fill: parent
        hoverEnabled: true
        cursorShape:  Qt.PointingHandCursor
        acceptedButtons: Qt.LeftButton | Qt.RightButton
        onEntered: if (Config.tipUpdates) BarTipState.show("Left-click: Updates", parent)
        onExited: BarTipState.hide(parent)
        onClicked: function(mouse) {
            const cx = root.mapToItem(null, root.width / 2, 0).x
            UpdatesPopupState.toggle(cx, root._tooltip, root._hasUpdates)
        }
    }

    // ── Expose rescan so UpdatesPopup can call it after updates complete ──────
    // (UpdatesPopup reaches this via the singleton — see UpdatesPopupState)
    Connections {
        target: UpdatesPopupState
        function onRescanRequested() { root.rescan() }
    }
}
