import QtQuick
import QtQuick.Layouts
import QtQuick.Effects
import Quickshell.Io
import ".."

// ── Media island ─────────────────────────────────────────────────────────────
//  Shows: thumb/disc glyph + prev/⏯/next controls
//  Thumb area is always thumbSize wide when active — placeholder spinning disc
//  shown when no art, image when art is available. No collapse on art changes.
//  All playerctl state lives in MediaPlayerState singleton.
//  Left-click thumb  → toggle MediaPlayerPopup (top-layer popup)
//  Right-click thumb → toggle detached draggable widget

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
        implicitWidth:  mediaRow.implicitWidth + Config.mediaPadLeft + Config.mediaPadRight + Config.modulePadH
        implicitHeight: Config.moduleHeight

        Row {
            id: mediaRow
            anchors.centerIn: parent
            spacing: 0

            // ── Active media area: thumb/disc + controls (hidden when stopped) ─
            Item {
                id: activeMedia
                // Animate width only on active↔inactive transitions, not on art changes
                implicitWidth: MediaPlayerState.active
                    ? (discContainer.implicitWidth + Config.modPadH + ctlRow.implicitWidth + Config.modPadH)
                    : (discContainer.implicitWidth + Config.modPadH + ctlRow.implicitWidth + Config.modPadH) //0
                implicitHeight: Config.moduleHeight
                clip: true
                Behavior on implicitWidth { NumberAnimation { duration: 200; easing.type: Easing.InOutQuad } }

                Row {
                    id: activeRow
                    anchors.centerIn: parent
                    spacing: Config.modPadH

                    // ── Thumb / placeholder disc — always thumbSize, never collapses ──
                    Item {
                        id: discContainer
                        implicitWidth:  MediaPlayerState.thumbSize
                        implicitHeight: MediaPlayerState.thumbSize
                        anchors.verticalCenter: parent.verticalCenter
                        // Circular crop on-GPU (no pre-baked ImageMagick PNG) so the
                        // spinning thumb always samples full-res art and stays crisp.
                        // Mask is applied to the Image child, NOT this rotating container
                        // (a layer.effect on the RotationAnimator target freezes the spin).
                        Rectangle {
                            id: discMask
                            anchors.fill: parent
                            radius: width / 2
                            color: "white"
                            opacity: 0
                            layer.enabled: true
                        }

                        // Placeholder: spinning music-note glyph (visible when no art)
                        Text {
                            id: discGlyph
                            visible: MediaPlayerState.artUrl === "" || artImage.status !== Image.Ready
                            anchors.centerIn: parent
                            text: "󰀥" // 󰀥 󰎆 󰎍 󰺕 󱥸 󱨧
                            color: Theme.cWc9
                            opacity: 0.8
                            font.family: Config.fontFamily
                            font.pixelSize: MediaPlayerState.thumbSize - 2
                        }

                        RotationAnimator {
                            id: discAnim
                            target: discContainer
                            from: 0; to: 360
                            duration: 8000; loops: Animation.Infinite
                            running: MediaPlayerState.playing && discContainer.visible && artImage.status === Image.Ready
                        }

                        onVisibleChanged: {
                            if (visible && MediaPlayerState.playing)
                                discAnim.restart()
                        }

                        // Album art image (fades in over placeholder)
                        Image {
                            id: artImage
                            anchors.fill: parent
                            layer.enabled: true
                            layer.effect: MultiEffect {
                                maskEnabled:      true
                                maskSource:       discMask
                                maskThresholdMin: 0.5
                                maskSpreadAtMin:  1.0
                            }
                            visible: MediaPlayerState.artUrl !== ""
                            // Native decode of the ORIGINAL art at 2x the thumb
                            // (Qt image loading, no magick/curl); cached + mipmapped
                            // so hide/reshow and rotation stay sharp.
                            source: {
                                const u = MediaPlayerState.artUrl || ""
                                if (!u) return ""
                                if (u.startsWith("/")) return "file://" + u
                                return u
                            }
                            sourceSize: Qt.size(MediaPlayerState.thumbSize * 2, MediaPlayerState.thumbSize * 2)
                            fillMode: Image.PreserveAspectCrop
                            smooth: true; mipmap: true; asynchronous: true
                            opacity: status === Image.Ready ? 1.0 : 0.0
                            Behavior on opacity { NumberAnimation { duration: 120 } }
                        }
                        Rectangle {
                            anchors.fill: parent
                            radius: width / 2
                            color: "transparent"
                            border.width: 1
                            border.color: Theme.cInversePrimary
                        }
                	opacity: discMa.containsMouse ? 0.7 : 1.0
                	Behavior on opacity { NumberAnimation { duration: 80 } }
                	MouseArea {
                    	    id: discMa; anchors.fill: parent; hoverEnabled: true
                    	    acceptedButtons: Qt.LeftButton | Qt.RightButton
                    	    // Anchor to non-rotating activeMedia (mapFromItem honours rotation).
                    	    onEntered: {
                    	        if (!Config.tipMedia) return
                    	        var tip = "Left-click: Player\nRight-click: Widget"
                    	        // mediaPlayers keeps Paused sources too (only stopped-and-
                    	        // cleared ones are dropped), so the count stays >1 when a
                    	        // second source is merely paused. Show the live (i/n) hint
                    	        // in that case; otherwise a minimal placeholder so the
                    	        // scroll gesture is still discoverable.
                    	        var n = MediaPlayerState.mediaPlayers.length
                    	        if (n > 1)
                    	            tip += "\nScroll: Switch source (" + (MediaPlayerState.activePlayerIndex + 1) + "/" + n + ")"
                    	        else
                    	            tip += "\nScroll up/down to switch between\nmedia sources when multiple are open"
                    	        BarTipState.show(tip, activeMedia)
                    	    }
                    	    onExited: BarTipState.hide(activeMedia)
                    	    cursorShape: Qt.PointingHandCursor
                    	    onClicked: function(ev) {
                    	        if (ev.button === Qt.RightButton) {
                    	            MediaPlayerPopupState.toggleWidget()
                    	        } else {
                    	            MediaPlayerPopupState.toggle()
                    	        }
                    	    }
                    	    onWheel: function(e) {
                    	        if (e.angleDelta.y < 0) {
                    	            MediaPlayerState.nextSource()
                    	        } else if (e.angleDelta.y > 0) {
                    	            MediaPlayerState.prevSource()
                    	        }
                    	    }
                	}
                    }

                    // ── Prev / Play-Pause / Next controls ─────────────────────
                    Row {
                        id: ctlRow
                        spacing: 1
                        anchors.verticalCenter: parent.verticalCenter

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
        }
    }
}
