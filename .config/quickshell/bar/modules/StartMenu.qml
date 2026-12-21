import QtQuick
import QtQuick.Layouts
import Quickshell.Io
import ".."

Item {
    id: root
    Layout.alignment: Qt.AlignVCenter
    implicitWidth: Config.moduleHeight
    implicitHeight: Config.moduleHeight

    // This button sits at the trailing (right) edge, so nudge its tooltip left by
    // the active mode's side margin to keep the popup off the screen edge.
    readonly property real _tipMargin: Config.barMode === "shell" ? Config.popupSideMargin * 3 : Config.popupSideMargin * 2

    Process {
        id: smProc
        command: [Config.scriptsDir + "/startmenu.sh"]
        running: false
    }

    // Recording indicator — same horizontal err→primary gradient and 500ms
    // pulse rate as the record button in StartMenuPopup.qml. A filled circle
    // sits behind the power glyph while a capture is running; the glyph itself
    // breathes (0.3↔1.0) on the identical clock so the bar reads as "recording"
    // at a glance even with the start menu closed.
    Rectangle {
        anchors.centerIn: parent
        width: parent.width - 2; height: parent.height - 2
        radius: width / 2
        visible: StartMenuState.isRecording
        border.width: 1
        border.color: Qt.rgba(Theme.cErr.r, Theme.cErr.g, Theme.cErr.b, 0.85)
        gradient: Gradient {
            orientation: Gradient.Horizontal
            GradientStop { position: 0.0; color: Qt.rgba(Theme.cErr.r, Theme.cErr.g, Theme.cErr.b, 0.85) }
            GradientStop { position: 1.0; color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.70) }
        }
    }

    // Single power glyph; every StartMenu visibility change (button toggle open/
    // close, backdrop click, or Esc) spins it a further 180° in the same direction.
    Text {
        id: powerText
        property real _spin: 0
        anchors.centerIn: parent
        text: ""
        color: StartMenuState.isRecording ? Theme.cOnPrim : Config.powerGlyphColor
        font.family: Config.fontFamily
        font.pixelSize: Config.fontSize
        transformOrigin: Item.Center
        rotation: _spin
        Behavior on rotation { NumberAnimation { duration: 300; easing.type: Easing.OutCubic } }

        // Breathes on the record button's clock while recording; snaps back to
        // full opacity the moment the capture ends.
        SequentialAnimation {
            id: recPulse
            running: StartMenuState.isRecording
            loops: Animation.Infinite
            NumberAnimation { target: powerText; property: "opacity"; to: 0.3; duration: 500 }
            NumberAnimation { target: powerText; property: "opacity"; to: 1.0; duration: 500 }
            onStopped: powerText.opacity = 1.0
        }

        Connections {
            target: StartMenuState
            function onMenuVisibleChanged() { powerText._spin += 180 }
        }
    }

    opacity: ma.containsMouse ? 0.7 : 1.0
    Behavior on opacity { NumberAnimation { duration: 80 } }

    MouseArea {
        id: ma
        anchors.fill: parent
        hoverEnabled: true
        cursorShape: Qt.PointingHandCursor
        onEntered: if (Config.tipPower) BarTipState.show("Left-click: Start menu", parent, -root._tipMargin)
        onExited: BarTipState.hide(parent)
        onClicked: {
            if (!smProc.running) smProc.running = true
        }
    }
}
