import QtQuick
import QtQuick.Layouts
import ".."

// ── Media controls island ────────────────────────────────────────────────────
//  Shows: prev/next + play-pause controls in their own module pill.
//  The spinning disc lives in modules/MediaDisc.qml (separate "mediadisc"
//  island) so Config.mediaThumbSize can grow without constraining this pill.
//  All playerctl state lives in MediaPlayerState singleton.

Item {
    id: root
    Layout.alignment: Qt.AlignVCenter
    implicitWidth:  padContainer.implicitWidth
    implicitHeight: Config.moduleHeight

    property real mediaMaxW: -1

    // ── Padding container ─────────────────────────────────────────────────────
    Item {
        id: padContainer
        anchors.centerIn: parent
        implicitWidth:  ctlRow.implicitWidth + Config.mediaPadLeft + Config.mediaPadRight + Config.modulePadH
        implicitHeight: Config.moduleHeight

        // ── Prev / Play-Pause / Next controls ─────────────────────────────────
        Row {
            id: ctlRow
            anchors.centerIn: parent
            spacing: 1

            Repeater {
                model: [
                    { glyph: "󰒮", cmd: "previous"   },
                    { glyphplay: MediaPlayerState.playing ? "󰏤" : "󰐊", cmd: "play-pause" },
                    { glyph: "󰒭", cmd: "next"       }
                ]
                delegate: Item {
                    required property var modelData
                    implicitWidth:  ctlGlyph.implicitWidth + Config.modPadH
                    implicitHeight: Config.moduleHeight
                    anchors.verticalCenter: parent ? parent.verticalCenter : undefined

                    Text {
                        id: ctlGlyph
                        anchors.centerIn: parent
                        text: modelData.glyphplay !== undefined
                            ? modelData.glyphplay
                            : (modelData.glyph || "")
                        color: modelData.glyphplay !== undefined
                            ? (ctlMa.containsMouse ? Config.textColor : Theme.cWc13)
                            : (ctlMa.containsMouse ? Config.textColor : Theme.cWc10)
                        opacity: 0.8
                        font.family:    Config.fontFamily
                        font.pixelSize: Config.mediaGlyphSize
                        font.weight:    Config.fontWeight
                        Behavior on color { ColorAnimation { duration: 80 } }
                    }

                    opacity: ctlMa.containsMouse ? 0.7 : 1.0
                    Behavior on opacity { NumberAnimation { duration: 80 } }

                    MouseArea {
                        id: ctlMa; anchors.fill: parent; hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: MediaPlayerState.ctl(modelData.cmd)
                    }
                }
            }
        }
    }
}