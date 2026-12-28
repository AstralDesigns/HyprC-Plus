import QtQuick
import QtQuick.Layouts
import QtQuick.Effects
import ".."

// ── Media disc island ────────────────────────────────────────────────────────
//  The spinning album-art disc lives in its OWN pill (Bar.qml bgType
//  "mediadisc"), separate from the controls pill, so Config.mediaThumbSize
//  can grow without squeezing against a shared module background.
//  Spins while playing (art or glyph); on pause the disc glides from its
//  live angle back to 0° at the spin's own speed, so motion stays continuous.
//  All playerctl state lives in MediaPlayerState singleton.
//  Left-click  → toggle MediaPlayerPopup (top-layer popup)
//  Right-click → toggle detached draggable widget
//  Scroll      → switch between media sources

Item {
    id: root
    Layout.alignment: Qt.AlignVCenter
    implicitWidth:  discContainer.implicitWidth + 4
    implicitHeight: discContainer.implicitHeight + 4

    Item {
        id: discContainer
        anchors.centerIn: parent
        implicitWidth:  MediaPlayerState.thumbSize
        implicitHeight: MediaPlayerState.thumbSize
        readonly property bool _sw: GraphicsInfo.api === GraphicsInfo.Software
        // Phase-synced with the popup card and pinned widget: every disc in
        // this process reads the single spin driver in MediaPlayerState
        // (16s/rev spin, snappy 0.5s ease-out settle to 0° on pause).
        rotation: MediaPlayerState.discAngle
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
            layer.enabled: !discContainer._sw
        }

        // Placeholder: music-note glyph (visible when no art; spins with disc)
        Text {
            id: discGlyph
            visible: MediaPlayerState.artUrl === "" || artImage.status !== Image.Ready
            anchors.centerIn: parent
            text: "󰎆" //󰀥  󰀥  󰎍 󰺕 󱥸 󱨧
            color: Theme.cWc9
            opacity: 0.8
            font.family: Config.fontFamily
            font.pixelSize: MediaPlayerState.thumbSize - 2
        }

        // Album art image (GPU path; software path uses swArtCanvas.loadImage directly)
        Image {
            id: artImage
            anchors.fill: parent
            layer.enabled: !discContainer._sw
            layer.effect: discContainer._sw ? null : discArtMaskEffect
            Component {
                id: discArtMaskEffect
                MultiEffect {
                    maskEnabled:      true
                    maskSource:       discMask
                    maskThresholdMin: 0.5
                    maskSpreadAtMin:  1.0
                }
            }
            visible: !discContainer._sw && MediaPlayerState.artUrl !== ""
            readonly property string _resolvedUrl: {
                const u = MediaPlayerState.artUrl || ""
                if (!u) return ""
                if (u.startsWith("/")) return "file://" + u
                return u
            }
            // Native decode of the ORIGINAL art at 2x the thumb
            // (Qt image loading, no magick/curl); cached + mipmapped
            // so hide/reshow and rotation stay sharp.
            source: _resolvedUrl
            sourceSize: Qt.size(MediaPlayerState.thumbSize * 2, MediaPlayerState.thumbSize * 2)
            fillMode: Image.PreserveAspectCrop
            smooth: true; mipmap: true; asynchronous: true
            opacity: status === Image.Ready ? 1.0 : 0.0
            Behavior on opacity { enabled: !discContainer._sw; NumberAnimation { duration: 120 } }
        }
        // Software-renderer circular album art fallback (loads directly via Canvas.loadImage
        // so it never depends on a hidden/opacity-0 Image item in the software scene graph)
        Canvas {
            id: swArtCanvas
            anchors.fill: parent
            visible: discContainer._sw && artImage._resolvedUrl !== ""
            property string _src: ""
            property bool _ready: false
            function _sync() {
                const u = artImage._resolvedUrl
                if (!discContainer._sw || !u) { _src = ""; _ready = false; return }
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
            onImageLoaded: {
                if (_src && isImageLoaded(_src)) {
                    _ready = true
                    Qt.callLater(requestPaint)
                }
            }
            Connections {
                target: artImage
                function on_ResolvedUrlChanged() { swArtCanvas._sync() }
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
            // Anchor to the non-rotating root (mapFromItem honours rotation).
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
                BarTipState.show(tip, root)
            }
            onExited: BarTipState.hide(root)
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
}