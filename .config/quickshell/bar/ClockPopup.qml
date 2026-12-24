pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Wayland
import Quickshell.Hyprland

// Left-click bar module → top-layer popup. Right-click → bottom-layer draggable widget.
Item {
    id: scope

    readonly property bool _active: ClockPopupState.visible || ClockPopupState.widgetVisible

    property var _now: new Date()
    property string _secStr: Qt.formatDateTime(_now, "ss")
    //property string _dateStr: Qt.formatDateTime(_now, "dddd, MMMM d")
    property bool _colonVisible: _now.getMilliseconds() < 500

    property string _greeting: {
        const h = _now.getHours()
        if (h >= 5 && h < 12) return "Good Morning!"
        if (h >= 12 && h < 17) return "Good Afternoon!"
        if (h >= 17 && h < 22) return "Good Evening!"
        return "Good Night!"
    }

    // 1 Hz tick — enough for digital + analog; avoids 20 FPS canvas repaints.
    Timer {
        interval: 1000
        running: scope._active
        repeat: true
        onTriggered: {
            scope._now = new Date()
            scope._colonVisible = !scope._colonVisible
        }
    }

    component ClockPanel: Rectangle {
        required property var root
        property bool popupMode: false
        readonly property bool _fused: popupMode && Config.barMode === "fixed" && Config.fixedFusedPanels
        implicitWidth: 380
        implicitHeight: 150
        topLeftRadius:     (_fused && Config.barPosition !== "bottom") ? Config.shellInnerRadius : 20
        topRightRadius:    (_fused && Config.barPosition !== "bottom") ? Config.shellInnerRadius : 20
        bottomLeftRadius:  (_fused && Config.barPosition === "bottom") ? Config.shellInnerRadius : 20
        bottomRightRadius: (_fused && Config.barPosition === "bottom") ? Config.shellInnerRadius : 20
        clip: true
        color: _fused ? "transparent" : (Config.barRectBgStyle === "gradient" ? "transparent" : Theme.blurBackground)
        border.width: _fused ? 0 : Config.barBorderWidth
        border.color: Qt.rgba(Config.barBorderColor.r, Config.barBorderColor.g,
                      Config.barBorderColor.b, Config.barBorderAlpha)

        Rectangle {
            anchors { fill: parent; margins: parent.border.width }
            radius: 20
            visible: !parent._fused && Config.barRectBgStyle === "gradient"
            z: -1
            gradient: Gradient {
                orientation: Gradient.Vertical
                GradientStop { position: 0.0; color: Theme.cScrim }
                GradientStop { position: 0.5; color: Theme.cInversePrimary }
                GradientStop { position: 1.0; color: Theme.cScrim }
            }
        }

        Rectangle {
            anchors { top: parent.top; left: parent.left; right: parent.right }
            height: 35
            radius: 35
            visible: !parent._fused
            color: "transparent"
            gradient: Gradient {
                GradientStop { position: 0.0; color: Qt.rgba(1, 1, 1, 0.06) }
                GradientStop { position: 1.0; color: Qt.rgba(1, 1, 1, 0.00) }
            }
        }

        // Inner OnSecondary card (UpdatesPopup parity): translucent 50% fill
        // inset 6px from the blurred panel so the panel tone shows through.
        // Declared before the content RowLayout so the content paints on top.
        Rectangle {
            anchors { fill: parent; margins: 10 }
            radius: 14
            color: Qt.rgba(Theme.cOnSecondary.r, Theme.cOnSecondary.g,
                           Theme.cOnSecondary.b, 0.35)
            border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g,
                                  Theme.cPrimary.b, 0.2)
        }

        RowLayout {
            anchors.fill: parent
            anchors.margins: 18
            spacing: 20

            ColumnLayout {
                Layout.fillWidth: true
                Layout.alignment: Qt.AlignVCenter
                spacing: 6

                Text {
                    text: root._greeting
                    color: Theme.cSurfaceTint
                    font.family: Config.labelFont
                    font.pixelSize: 13
                    font.weight: Font.Medium
                }

                Row {
                    spacing: 2
                    Text {
                        text: Qt.formatDateTime(root._now, "HH")
                        color: Theme.cWc13
                        font.family: "C059"
                        font.italic: true
                        font.weight: Font.Bold
                        font.pixelSize: 58
                        anchors.verticalCenter: parent.verticalCenter
                    }
                    Text {
                        text: ":"
                        color: Theme.cSurfaceTint
                        font.family: "C059"
                        font.italic: true
                        font.weight: Font.Bold
                        font.pixelSize: 38
                        opacity: root._colonVisible ? 1.0 : 0.2
                        anchors.verticalCenter: parent.verticalCenter
                    }
                    Text {
                        text: Qt.formatDateTime(root._now, "mm")
                        color:Theme.cWc10
                        font.family: "C059"
                        font.italic: true
                        font.weight: Font.Bold
                        font.pixelSize: 58
                        anchors.verticalCenter: parent.verticalCenter
                    }
                    Item { width: 8; height: 1 }
                    Rectangle {
                        width: 32
                        height: 22
                        radius: 6
                        color: Qt.rgba(Theme.cSurfaceTint.r, Theme.cSurfaceTint.g, Theme.cSurfaceTint.b, 0.55)
                        border.width: 1
                        border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.40)
                        anchors.verticalCenter: parent.verticalCenter
                        Text {
                            anchors.centerIn: parent
                            text: root._secStr
                            color: Theme.cOnSecondary
                            font.family: Config.labelFont
                            font.pixelSize: 11
                            font.weight: Font.Bold
                        }
                    }
                }

                //Text {
                    //text: root._dateStr
                    //color: Theme.cOnSurf
                    //font.family: Config.labelFont
                    //font.pixelSize: 12
                //}
            }

            Item {
                width: 110
                height: 110
                Layout.alignment: Qt.AlignVCenter

                Rectangle {
                    anchors.fill: parent
                    radius: 99
                    color: Qt.rgba(Theme.cSurfaceTint.r, Theme.cSurfaceTint.g,
			   	   Theme.cSurfaceTint.b, 0.45)
                    border.width: 1
                    border.color: Qt.rgba(Theme.cScrim.r, Theme.cScrim.g, Theme.cScrim.b, 0.45)
                }

                Canvas {
                    anchors.fill: parent
                    antialiasing: true
                    property var time: root._now
                    onTimeChanged: requestPaint()
                    onPaint: {
                        const ctx = getContext("2d")
                        ctx.reset()
                        ctx.clearRect(0, 0, width, height)
                        const cx = width / 2
                        const cy = height / 2
                        const r = width / 2 - 4
                        ctx.lineWidth = 1.5
                        ctx.strokeStyle = Qt.rgba(Theme.cWc3.r, Theme.cWc3.g, Theme.cWc3.b, 0.80).toString()
                        ctx.beginPath()
                        ctx.arc(cx, cy, r, 0, 2 * Math.PI)
                        ctx.stroke()
                        ctx.fillStyle = Qt.rgba(Theme.cOnSecondary.r, Theme.cOnSecondary.g, Theme.cOnSecondary.b, 1).toString()
                        for (let i = 0; i < 12; i++) {
                            const angle = (i * 30) * Math.PI / 180
                            const mx = cx + (r - 6) * Math.sin(angle)
                            const my = cy - (r - 6) * Math.cos(angle)
                            ctx.beginPath()
                            const mRadius = (i % 3 === 0) ? 2.5 : 1.2
                            ctx.arc(mx, my, mRadius, 0, 2 * Math.PI)
                            ctx.fill()
                        }
                        const ms = time.getMilliseconds()
                        const sec = time.getSeconds() + ms / 1000.0
                        const min = time.getMinutes() + sec / 60.0
                        const hr = (time.getHours() % 12) + min / 60.0
                        const secAngle = (sec * 6) * Math.PI / 180
                        const minAngle = (min * 6) * Math.PI / 180
                        const hrAngle = (hr * 30) * Math.PI / 180
                        ctx.save()
                        ctx.translate(cx, cy)
                        ctx.rotate(hrAngle)
                        ctx.lineWidth = 4.0
                        ctx.lineCap = "round"
                        ctx.strokeStyle = Theme.cWc6.toString()
                        ctx.beginPath()
                        ctx.moveTo(0, 8)
                        ctx.lineTo(0, -(r - 18))
                        ctx.stroke()
                        ctx.restore()
                        ctx.save()
                        ctx.translate(cx, cy)
                        ctx.rotate(minAngle)
                        ctx.lineWidth = 2.5
                        ctx.lineCap = "round"
                        ctx.strokeStyle = Theme.cInversePrimary.toString()
                        ctx.beginPath()
                        ctx.moveTo(0, 10)
                        ctx.lineTo(0, -(r - 10))
                        ctx.stroke()
                        ctx.restore()
                        ctx.save()
                        ctx.translate(cx, cy)
                        ctx.rotate(secAngle)
                        ctx.lineCap = "round"
                        ctx.strokeStyle = Qt.rgba(Theme.cWc3.r, Theme.cWc3.g, Theme.cWc3.b, 0.00).toString()
                        ctx.beginPath()
                        ctx.moveTo(0, 12)
                        ctx.lineTo(0, -(r - 6))
                        ctx.stroke()
                        ctx.fillStyle = Theme.cOnSecondary.toString()
                        ctx.beginPath()
                        ctx.arc(0, -(r - 16), 3, 0, 2 * Math.PI)
                        ctx.fill()
                        ctx.restore()
                        ctx.fillStyle = Theme.cWc9.toString()
                        ctx.beginPath()
                        ctx.arc(cx, cy, 4, 0, 2 * Math.PI)
                        ctx.fill()
                        ctx.fillStyle = Theme.cWc6.toString()
                        ctx.beginPath()
                        ctx.arc(cx, cy, 1.5, 0, 2 * Math.PI)
                        ctx.fill()
                    }
                }
            }
        }
    }

    component ClockWidgetPanel: Rectangle {
        id: cwp
        required property var root
        implicitWidth: 156
        implicitHeight: 156
        radius: 99
        color: Theme.blurBackground
        border.width: Config.barBorderWidth
        border.color: Qt.rgba(Config.barBorderColor.r, Config.barBorderColor.g,
                              Config.barBorderColor.b, Config.barBorderAlpha)

        // Inner analogue clock background card
        Rectangle {
            id: cwpInnerBg
            anchors.centerIn: parent
            width: 110
            height: 110
            radius: 99
            color: Qt.rgba(Theme.cSurfaceTint.r, Theme.cSurfaceTint.g,
			   Theme.cSurfaceTint.b, 0.45)
            border.width: 1
            border.color: Qt.rgba(Theme.cScrim.r, Theme.cScrim.g, Theme.cScrim.b, 0.45)
        }

        // ── Hour digits inside the inner circle ───────────────────────────
        // Rendered above the background but BELOW the canvas (hands are on canvas).
        // The two digits are split above/below the center pivot dot.
        // ── Hour digits inside the inner circle ── horizontal split ──────
        // Digit 1 left of center pivot, Digit 2 right of center pivot.
        // The pivot dot (drawn in canvas z:2) sits between them naturally.
        Item {
            id: cwpHourDigits
            anchors.centerIn: parent
            width: 76
            height: 46
            z: 1   // above background rect, below canvas (z:2)

            readonly property string _hr24: Qt.formatDateTime(cwp.root._now, "HH")
            readonly property string _d1:   _hr24.length >= 2 ? _hr24.charAt(0) : "0"
            readonly property string _d2:   _hr24.length >= 2 ? _hr24.charAt(1) : _hr24

            // First digit — left of center pivot
            Text {
                id: cwpHrLeft
                anchors.right: parent.horizontalCenter
                anchors.rightMargin: 4
                anchors.verticalCenter: parent.verticalCenter
                text: cwpHourDigits._d1
                color: Theme.cInversePrimary
                font.family: "C059"
                font.italic: true
                font.weight: Font.Bold
                font.pixelSize: 38
                horizontalAlignment: Text.AlignRight
            }

            // Second digit — right of center pivot
            Text {
                id: cwpHrRight
                anchors.left: parent.horizontalCenter
                anchors.leftMargin: 4
                anchors.verticalCenter: parent.verticalCenter
                text: cwpHourDigits._d2
                color: Theme.cInversePrimary
                font.family: "C059"
                font.italic: true
                font.weight: Font.Bold
                font.pixelSize: 38
                horizontalAlignment: Text.AlignLeft
            }
        }

        Canvas {
            anchors.fill: parent
            antialiasing: true
            z: 2  // above the hour digit overlay
            property var time: cwp.root._now
            onTimeChanged: requestPaint()

            onPaint: {
                const ctx = getContext("2d")
                ctx.reset()
                ctx.clearRect(0, 0, width, height)
                const cx = width / 2
                const cy = height / 2
                const r = 51

                // Inner clock dial outline
                ctx.lineWidth = 1.5
                ctx.strokeStyle = Qt.rgba(Theme.cWc3.r, Theme.cWc3.g, Theme.cWc3.b, 0.80).toString()
                ctx.beginPath()
                ctx.arc(cx, cy, r, 0, 2 * Math.PI)
                ctx.stroke()

                // Hour markers (12 dots)
                ctx.fillStyle = Qt.rgba(Theme.cOnSecondary.r, Theme.cOnSecondary.g, Theme.cOnSecondary.b, 1).toString()
                for (let i = 0; i < 12; i++) {
                    const angle = (i * 30) * Math.PI / 180
                    const mx = cx + (r - 6) * Math.sin(angle)
                    const my = cy - (r - 6) * Math.cos(angle)
                    ctx.beginPath()
                    const mRadius = (i % 3 === 0) ? 2.5 : 1.2
                    ctx.arc(mx, my, mRadius, 0, 2 * Math.PI)
                    ctx.fill()
                }

                // Time angles (without second hand)
                const ms = time.getMilliseconds()
                const sec = time.getSeconds() + ms / 1000.0
                const min = time.getMinutes() + sec / 60.0
                const hr = (time.getHours() % 12) + min / 60.0
                const minAngle = (min * 6) * Math.PI / 180
                const hrAngle = (hr * 30) * Math.PI / 180

                // Hour hand
                ctx.save()
                ctx.translate(cx, cy)
                ctx.rotate(hrAngle)
                ctx.lineWidth = 4.0
                ctx.lineCap = "round"
                ctx.strokeStyle = Theme.cWc6.toString()
                ctx.beginPath()
                ctx.moveTo(0, 8)
                ctx.lineTo(0, -(r - 18))
                ctx.stroke()
                ctx.restore()

                // Minute hand
                ctx.save()
                ctx.translate(cx, cy)
                ctx.rotate(minAngle)
                ctx.lineWidth = 2.5
                ctx.lineCap = "round"
                ctx.strokeStyle = Theme.cInversePrimary.toString()
                ctx.beginPath()
                ctx.moveTo(0, 10)
                ctx.lineTo(0, -(r - 10))
                ctx.stroke()
                ctx.restore()

                // Circulating inner seconds dot
                const secAngle = (sec * 6) * Math.PI / 180
                ctx.save()
                ctx.translate(cx, cy)
                ctx.rotate(secAngle)
                ctx.fillStyle = Theme.cOnSecondary.toString()
                ctx.beginPath()
                ctx.arc(0, -(r - 16), 3, 0, 2 * Math.PI)
                ctx.fill()
                ctx.restore()

                // Center pivot cap
                ctx.fillStyle = Theme.cWc9.toString()
                ctx.beginPath()
                ctx.arc(cx, cy, 4, 0, 2 * Math.PI)
                ctx.fill()
                ctx.fillStyle = Theme.cWc6.toString()
                ctx.beginPath()
                ctx.arc(cx, cy, 1.5, 0, 2 * Math.PI)
                ctx.fill()

                // Minute text only in the outer blur region (beyond the inner dial)
                const minText = Qt.formatDateTime(time, "mm")
                // Outer ring spans r=51 (inner dial edge) to r=78 (widget edge).
                // Midpoint ≈ 65 — centers the minute text in the blurred ring region.
                const rMin = 65
                const minX = cx + rMin * Math.sin(minAngle)
                const minY = cy - rMin * Math.cos(minAngle)

                // Small circular container behind the minute text.
                // The circle stays centered on (minX, minY); the text is then
                // nudged so its actual ink (not just the em advance) sits on
                // that same center, giving even padding on all four sides.
                ctx.font = "bold 11px monospace"
                ctx.textAlign = "center"
                ctx.textBaseline = "middle"

                let tx = minX
                let ty = minY
                const metrics = ctx.measureText(minText)
                if (metrics && typeof metrics.actualBoundingBoxLeft === "number") {
                    tx = minX - (metrics.actualBoundingBoxRight - metrics.actualBoundingBoxLeft) / 2
                    ty = minY + (metrics.actualBoundingBoxAscent - metrics.actualBoundingBoxDescent) / 2
                } else {
                    // Qt Canvas without ink metrics: small visual-center nudge
                    // (digits render slightly high/right under "middle").
                    tx = minX - 0.5
                    ty = minY + 1
                }

                ctx.fillStyle = Qt.rgba(Theme.cSurfaceTint.r, Theme.cSurfaceTint.g, Theme.cSurfaceTint.b, 0.65).toString()
                ctx.beginPath()
                ctx.arc(minX, minY, 8, 0, 2 * Math.PI)
                ctx.fill()

                ctx.fillStyle = Theme.cOnSecondary.toString()
                ctx.fillText(minText, tx, ty)
            }
        }
    }

    PanelWindow {
        id: clkPopup
        readonly property bool _barAtBottom: Config.barPosition === "bottom"
        readonly property bool _fused: Config.barMode === "fixed" && Config.fixedFusedPanels
        readonly property real _barGap: _fused
            ? (Config.shellArmThickness + Config.moduleHeight + Config.barPad + FusedPopups.barEdgeGap)
            : Config.barMode === "fixed"
                ? (Config.shellArmThickness + Config.moduleHeight + Config.barPad + 4)
                : ((Config.barMode === "shell" ? (Config.shellArmThickness + Config.outerMarginTop - 8) : Config.outerMarginTop + 4) + Config.barHeight)
        readonly property real _barGapBot: _fused
            ? (Config.shellArmThickness + Config.moduleHeight + Config.barPad + FusedPopups.barEdgeGap)
            : Config.barMode === "fixed"
                ? (Config.shellArmThickness + Config.moduleHeight + Config.barPad + 4)
                : ((Config.barMode === "shell" ? (Config.shellArmThickness + Config.outerMarginBottom - 8) : Config.outerMarginBottom + 4) + Config.barHeight)

        // ── Deferred-destroy animation pattern ──────────────────────────────
        // Surface stays alive during exit animation so the panel can animate
        // out; only destroyed (visible=false) after the Timer fires.
        property bool _stateVisible: ClockPopupState.visible
        Timer { id: _clkExitDelay; interval: 220; repeat: false }
        visible: (_stateVisible || _clkExitDelay.running) && !((Config.barMode === "fixed" && Config.fixedFusedPanels) && FusedPopups.fullscreen)
        on_StateVisibleChanged: { if (!_stateVisible) _clkExitDelay.restart() }

        // StartMenu-style backdrop: full width, anchored to the bar edge only,
        // and tall enough to reach the far screen edge so the z:-1 backdrop
        // catches a click anywhere on the desktop. A single vertical anchor
        // (not top+bottom) avoids the full-height surface stretching when the
        // bar position toggles.
        anchors { top: !_barAtBottom; bottom: _barAtBottom; left: true; right: true }
        margins {
            top:    _barAtBottom ? 0 : _barGap
            bottom: _barAtBottom ? _barGapBot : 0
        }

        implicitWidth: clkPanel.implicitWidth + 8
        implicitHeight: (screen ? screen.height : 1080)
        exclusionMode: ExclusionMode.Ignore
        WlrLayershell.layer: FusedPopups.surfaceLayer
        WlrLayershell.namespace: "quickshell:clock-popup"
        WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
        color: "transparent"

        Connections {
            target: (typeof HyprlandFocusedClient !== "undefined") ? HyprlandFocusedClient : null
            ignoreUnknownSignals: true
            function onAddressChanged() {
                if (HyprlandFocusedClient.address !== "")
                    ClockPopupState.close()
            }
        }

        MouseArea { anchors.fill: parent; z: -1; onClicked: ClockPopupState.close() }

        ClockPanel {
            id: clkPanel
            root: scope
            popupMode: true
            anchors {
                horizontalCenter: parent.horizontalCenter
            }
            y: clkPopup._barAtBottom ? (parent.height - height) : 0
            // Fused: opacity and slide read the backdrop's own progress, so the
            // card can't lead or lag the shape it sits in (a 160ms fade beside a
            // 200ms slide drifts apart by four frames at the tail).
            readonly property real _fuseProg: clkPanel._fused ? FusedPopups.shapeProgress("clock") : 1.0
            opacity: clkPanel._fused ? clkPanel._fuseProg : (clkPopup._stateVisible ? 1.0 : 0.0)
            scale:   clkPanel._fused ? 1.0 : (clkPopup._stateVisible ? 1.0 : 0.92)
            transformOrigin: clkPopup._barAtBottom ? Item.Bottom : Item.Top
            Behavior on opacity { enabled: !clkPanel._fused; NumberAnimation { duration: 200; easing.type: Easing.OutCubic } }
            Behavior on scale   { enabled: !clkPanel._fused; NumberAnimation { duration: 200; easing.type: Easing.OutCubic } }
            transform: Translate {
                y: clkPanel._fused ? (1.0 - clkPanel._fuseProg) * (clkPopup._barAtBottom ? 12 : -12) : 0
            }

            // Publish off the *state*, not the window: the window stays mapped
            // for the 220 ms exit animation, so following its visibility left
            // the painted backdrop up after the content had started fading out.
            function _syncFused() {
                const on = clkPopup._fused && clkPopup._stateVisible
                const sw = clkPopup.screen ? clkPopup.screen.width : 0
                if (on && sw <= 0) return   // unmapped: wait for onScreenChanged
                const sx = Math.round((sw - width) / 2)
                FusedPopups.set("clock", "center", on, sx, width, height)
            }
            onWidthChanged: _syncFused()
            onHeightChanged: _syncFused()
            Connections {
                target: clkPopup
                function onVisibleChanged() { clkPanel._syncFused() }
                function on_StateVisibleChanged() { clkPanel._syncFused() }
                function onScreenChanged() { clkPanel._syncFused() }
                function on_FusedChanged() { clkPanel._syncFused() }
            }
            Connections {
                target: FusedPopups
                function onClosedByFusion(id) { if (id === "clock") ClockPopupState.close() }
            }
            Component.onCompleted: _syncFused()
            Component.onDestruction: FusedPopups.set("clock", "center", false, 0, 0, 0)
        }
    }

    PinnedWidgetWindow {
        id: clockWidget
        active: ClockPopupState.widgetVisible
        widgetNamespace: "quickshell:clock-widget"
        onActiveChanged: {
            if (active) {
                clockWidget.posX = ClockPopupState.widgetX
                clockWidget.posY = ClockPopupState.widgetY
            }
        }
        onPositionCommitted: function(x, y) {
            ClockPopupState.widgetX = Math.round(x)
            ClockPopupState.widgetY = Math.round(y)
        }

        ClockWidgetPanel { root: scope }
    }
}
