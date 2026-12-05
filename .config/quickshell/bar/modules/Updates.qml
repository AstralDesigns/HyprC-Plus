import QtQuick
import QtQuick.Layouts
import ".."

// Combined updates indicator — system packages + HyprCandy Plus dotfiles.
// Shows 󰏗 when everything is up-to-date, 󰏖 (OnSurfVar colour) when any
// updates are pending.  Click opens UpdatesPopup with two sections.
//
// This is a VIEW. It owns no Process and no Timer: Bar.qml instantiates this
// module three times (L398 / L1694 / L2064 — island, bar and tri layout
// branches), and `visible:` gates painting, never object creation, so every
// object below would have run a full scan of its own. The scans live in
// UpdatesPopupState, which is a singleton and therefore runs exactly once; the
// properties bound here are what that one scan publishes.
Item {
    id: root
    Layout.alignment: Qt.AlignVCenter
    implicitWidth:  updIcon.implicitWidth + Config.moduleHPad * 2 
    implicitHeight: Config.moduleHeight

    readonly property bool _anyChecking: UpdatesPopupState.sysChecking || UpdatesPopupState.hcChecking
    readonly property bool _anyUpdates:  UpdatesPopupState.hasUpdates   || UpdatesPopupState.hcHasUpdates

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
        Behavior on color { ColorAnimation { duration: 150 } }
    }
    // Park the glyph upright once the scan ends: NumberAnimation on _rot stops
    // without writing a final value back, so the icon would otherwise freeze at
    // whatever angle the spinner happened to reach.
    on_AnyCheckingChanged: if (!root._anyChecking) updIcon._rot = 0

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
        // No tooltip/hasUpdates snapshot is passed any more: the popup binds to
        // UpdatesPopupState.text / .hasUpdates directly, so a scan that finishes
        // while the card is open repaints it. The old toggle(cx, tooltip, has)
        // copied click-time data into the singleton, which meant the popup could
        // only ever show the result of the scan that ran *before* it opened.
        onClicked: function(mouse) {
            UpdatesPopupState.toggle(root.mapToItem(null, root.width / 2, 0).x)
        }
    }
}
