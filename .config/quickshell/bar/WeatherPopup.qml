pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts
import QtQuick.Controls
import Quickshell
import Quickshell.Wayland
import Quickshell.Hyprland

// Left-click → top-layer popup. Right-click → bottom-layer draggable widget.
Item {
    id: scope

    property real orbitOffset: 0
    property int _wheelPending: 0
    readonly property int _hourCount: Math.max(WeatherPopupState.hrTimes.length, 1)

    Behavior on orbitOffset {
        NumberAnimation { duration: 350; easing.type: Easing.OutQuad }
    }

    Timer {
        id: wheelCoalesce
        interval: 90
        repeat: false
        onTriggered: scope._flushWheelSteps()
    }

    function _flushWheelSteps() {
        if (_wheelPending === 0) return
        orbitOffset = Math.round(orbitOffset) + _wheelPending
        _wheelPending = 0
    }

    function stepHour(delta) {
        _wheelPending += delta
        if (!wheelCoalesce.running) {
            orbitOffset = Math.round(orbitOffset) + _wheelPending
            _wheelPending = 0
        }
        wheelCoalesce.restart()
    }

    function focusHour(targetIndex) {
        const n = _hourCount
        if (n <= 0 || targetIndex < 0 || targetIndex >= n) return
        _wheelPending = 0
        wheelCoalesce.stop()
        const base = Math.round(orbitOffset)
        const current = ((base % n) + n) % n
        let delta = targetIndex - current
        if (delta > n / 2) delta -= n
        else if (delta < -n / 2) delta += n
        if (delta === 0) return
        orbitOffset = base + delta
    }

    Connections {
        target: WeatherPopupState
        function onVisibleChanged() {
            if (WeatherPopupState.visible) {
                scope._wheelPending = 0
                scope.orbitOffset = 0
            }
        }
    }

    component WeatherPanel: Rectangle {
        id: wxPanel
        required property var root
        property bool showClose: true
        property bool popupMode: false
        readonly property bool _fused: popupMode && Config.barMode === "fixed" && Config.fixedFusedPanels

        width: 560
        implicitHeight: wxCol.implicitHeight + 32
        topLeftRadius:     (_fused && Config.barPosition !== "bottom") ? Config.shellInnerRadius : 20
        topRightRadius:    _fused ? 0 : 20
        bottomLeftRadius:  (_fused && Config.barPosition === "bottom") ? Config.shellInnerRadius : 20
        bottomRightRadius: _fused ? 0 : 20
        color: _fused ? "transparent" : (Config.barRectBgStyle === "gradient" ? "transparent" : Theme.blurBackground)
        border.width: _fused ? 0 : Config.barBorderWidth
        border.color: Qt.rgba(Config.barBorderColor.r, Config.barBorderColor.g,
                      Config.barBorderColor.b, Config.barBorderAlpha)

        Rectangle {
            anchors { fill: parent; margins: parent.border.width }
            radius: 20
            visible: !wxPanel._fused && Config.barRectBgStyle === "gradient"
            z: -1
            gradient: Gradient {
                orientation: Gradient.Vertical
                GradientStop { position: 0.0; color: Theme.cScrim }
                GradientStop { position: 0.5; color: Theme.cInversePrimary }
                GradientStop { position: 1.0; color: Theme.cScrim }
            }
        }

        // Fused: the card takes its opacity and its slide from the backdrop's
        // own progress instead of running a private fade and a private slide of
        // two different lengths (easeMs 160 vs 200), which is what let content
        // and shell disagree at either end. Non-fused keeps the old fade.
        readonly property real _fuseProg: wxPanel._fused ? FusedPopups.shapeProgress("weather") : 1.0
        scale: (_fused || !popupMode) ? 1.0 : (WeatherPopupState.visible ? 1.0 : 0.94)
        opacity: wxPanel._fused ? wxPanel._fuseProg
                                : (popupMode ? (WeatherPopupState.visible ? 1.0 : 0.0) : 1.0)
        transformOrigin: popupMode && Config.barPosition === "bottom" ? Item.BottomRight : Item.TopRight
        Behavior on scale   { enabled: popupMode && !wxPanel._fused; NumberAnimation { duration: 200; easing.type: Easing.OutCubic } }
        Behavior on opacity { enabled: popupMode && !wxPanel._fused; NumberAnimation { duration: 200; easing.type: Easing.OutCubic } }
        transform: Translate {
            y: wxPanel._fused
                ? (1.0 - wxPanel._fuseProg) * (Config.barPosition === "bottom" ? 12 : -12) : 0
        }

        MouseArea {
            anchors.fill: parent
            enabled: popupMode
            onClicked: WeatherPopupState.close()
        }

        ColumnLayout {
            id: wxCol
            anchors { top: parent.top; left: parent.left; right: parent.right; margins: 16 }
            spacing: 10

            // ── Header ────────────────────────────────────────────────────
            RowLayout {
                Layout.fillWidth: true; spacing: 6

                Text {
                    text: "󰖐  Weather"
                    color: Theme.cOnSurf
                    font.pixelSize: 13; font.weight: Font.Medium; font.family: Config.fontFamily
                }
                Item { Layout.fillWidth: true }
                Text {
                    text: WeatherPopupState.city ? "󰍎  " + WeatherPopupState.city : ""
                    color: Theme.cOnSurf; font.pixelSize: 12; font.family: Config.labelFont
                    elide: Text.ElideRight; Layout.maximumWidth: 180
                }

                // °C / °F toggle pill
                Rectangle {
                    width: 56; height: 24; radius: 99
                    color: unitHov.containsMouse
                        ? Qt.rgba(Theme.cPrimary.r,  Theme.cPrimary.g,  Theme.cPrimary.b,  0.22)
                        : Qt.rgba(Theme.cSurfHi.r,   Theme.cSurfHi.g,   Theme.cSurfHi.b,   0.55)
                    border.color: Qt.rgba(Theme.cScrim.r, Theme.cScrim.g, Theme.cScrim.b, 0.85)
                    border.width: 1
                    Behavior on color { ColorAnimation { duration: 120 } }
                    Text {
                        anchors.centerIn: parent
                        text: WeatherPopupState._metric ? "°C / °F" : "°F / °C"
                        color: Theme.cPrimary; font.pixelSize: 10; font.weight: Font.Medium
                    }
                    MouseArea {
                        id: unitHov
                        anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                        onClicked: WeatherPopupState.toggleUnit()
                    }
                }
            }

            Rectangle {
                Layout.fillWidth: true; height: 1
                color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.16)
            }

            // ── Current Conditions + Hourly Forecast Orbit ────────────────
            RowLayout {
                Layout.fillWidth: true
                spacing: 16

                // Left Side: Current conditions card
                Rectangle {
                    id: currentCondCard
                    Layout.preferredWidth: 252
                    Layout.maximumWidth: 252
                    Layout.fillHeight: true
                    implicitHeight: 172
                    radius: 20
                    clip: true
                    color: Qt.rgba(Theme.cSurfaceTint.r, Theme.cSurfaceTint.g,
                                               Theme.cSurfaceTint.b, 0.65)
                    border.width: 1
                    border.color: Qt.rgba(Theme.cScrim.r, Theme.cScrim.g, Theme.cScrim.b, 0.85)

                    RowLayout {
                        anchors.fill: parent
                        anchors.margins: 10
                        spacing: 8

                        ColumnLayout {
                            Layout.preferredWidth: 92
                            Layout.maximumWidth: 92
                            Layout.alignment: Qt.AlignVCenter
                            spacing: 2

                            Text {
                                Layout.alignment: Qt.AlignHCenter
                                text: WeatherPopupState.icon
                                color: Theme.cWc6
                                font.pixelSize: 40
                                font.family: Config.fontFamily
                                horizontalAlignment: Text.AlignHCenter
                            }
                            Text {
                                Layout.alignment: Qt.AlignHCenter
                                text: WeatherPopupState.temp
                                color: Theme.cOnSecondary
                                font.pixelSize: 21
                                font.weight: Font.Bold
                                font.family: Config.labelFont
                                horizontalAlignment: Text.AlignHCenter
                            }
                            Text {
                                Layout.fillWidth: true
                                text: WeatherPopupState.condStr
                                color: Theme.cOnSecondary
                                font.pixelSize: 10
                                font.family: Config.labelFont
                                horizontalAlignment: Text.AlignHCenter
                                wrapMode: Text.WordWrap
                                maximumLineCount: 2
                                elide: Text.ElideRight
                            }
                        }

                        GridLayout {
                            columns: 2
                            rowSpacing: 5
                            columnSpacing: 6
                            Layout.fillWidth: true
                            Layout.alignment: Qt.AlignVCenter

                            Repeater {
                                model: [
                                    { glyph: "󰔐", label: "Feels",    val: WeatherPopupState.feels },
                                    { glyph: "󰖌", label: "Humidity", val: WeatherPopupState.hum   },
                                    { glyph: "󰖝", label: "Wind",     val: WeatherPopupState.wind  },
                                    { glyph: "󰖗", label: "Precip",   val: WeatherPopupState.prec  }
                                ]
                                delegate: RowLayout {
                                    required property var modelData
                                    spacing: 3
                                    Layout.maximumWidth: (currentCondCard.width - 122) / 2

                                    Text {
                                        text: modelData.glyph
                                        color: Theme.cInversePrimary
                                        font.pixelSize: 12
                                        font.family: Config.fontFamily
                                    }
                                    ColumnLayout {
                                        spacing: 0
                                        Layout.fillWidth: true
                                        Text {
                                            text: modelData.label
                                            color: Theme.cOnSecondary
                                            font.pixelSize: 9
                                            font.family: Config.labelFont
                                            elide: Text.ElideRight
                                            Layout.fillWidth: true
                                        }
                                        Text {
                                            text: modelData.val
                                            color: Theme.cOnSecondary
                                            font.pixelSize: 10
                                            font.weight: Font.Medium
                                            font.family: Config.labelFont
                                            elide: Text.ElideRight
                                            Layout.fillWidth: true
                                        }
                                    }
                                }
                            }
                        }
                    }
                }

                // Right Side: Hourly forecast tilted circular orbit
                HourlyOrbit {
                    root: wxPanel.root
                    Layout.fillWidth: true
                }
            }

            Rectangle {
                Layout.fillWidth: true; height: 1
                color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.16)
            }

            // ── 7-day forecast ────────────────────────────────────────────
            DayForecastRow { Layout.fillWidth: true }

            Item { height: 4 }
        }
    }

    component HourlyOrbit: Item {
        id: orbitContainer
        required property var root
        implicitHeight: 160
        clip: true

        WheelHandler {
            acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
            onWheel: (event) => {
                if (event.angleDelta.y > 0)
                    root.stepHour(-1)
                else
                    root.stepHour(1)
            }
        }

        Repeater {
            model: WeatherPopupState.hrTimes.length
            delegate: Rectangle {
                id: hrCard
                required property int index

                readonly property real theta: (2 * Math.PI / root._hourCount) * (index - root.orbitOffset)
                readonly property real zRatio: Math.cos(theta)
                readonly property bool isCurrentHour: index === 0
                readonly property bool isOrbitFront: zRatio > 0.96

                width: 58
                height: 78
                radius: 99
                clip: true

                readonly property real cx: orbitContainer.width / 2
                readonly property real cy: orbitContainer.height / 2

                x: cx + 105 * Math.sin(theta) - width / 2
                y: cy + 30 * zRatio - height / 2

                scale: {
                    const baseScale = 0.68 + 0.32 * (zRatio + 1) / 2
                    return baseScale * (isOrbitFront && hrHover.hovered ? 1.15 : (isOrbitFront ? 1.08 : 1.0))
                }
                opacity: 0.20 + 0.80 * (zRatio + 1) / 2
                z: Math.round((zRatio + 1) * 10)

                Behavior on scale { NumberAnimation { duration: 150; easing.type: Easing.OutCubic } }
                Behavior on opacity { NumberAnimation { duration: 150; easing.type: Easing.OutCubic } }

                color: isCurrentHour
                    ? "transparent"
                    : Qt.rgba(Theme.cSurfaceTint.r, Theme.cSurfaceTint.g, Theme.cSurfaceTint.b, 0.65)

                gradient: isCurrentHour ? hrGradient : null

                Gradient {
                    id: hrGradient
                    GradientStop { position: 0.0; color: Theme.cInversePrimary }
                    GradientStop { position: 1.0; color: Theme.cOnSecondary }
                }

                border.width: 1
                border.color: isCurrentHour
                    ? Qt.rgba(Theme.cScrim.r, Theme.cScrim.g, Theme.cScrim.b, 0.85)
                    : isOrbitFront
                        ? Qt.rgba(Theme.cScrim.r, Theme.cScrim.g, Theme.cScrim.b, 0.65)
                        : Qt.rgba(Theme.cOutVar.r, Theme.cOutVar.g, Theme.cOutVar.b, 0.18)

                HoverHandler {
                    id: hrHover
                }

                MouseArea {
                    anchors.fill: parent
                    z: 1
                    cursorShape: Qt.PointingHandCursor
                    onClicked: root.focusHour(index)
                }

                Column {
                    anchors.centerIn: parent
                    spacing: 1
                    Text {
                        text: WeatherPopupState.hrTimes[index] || "--"
                        color: isCurrentHour ? Theme.cSurfaceTint
                            : Theme.cOnSecondary
                        font.pixelSize: 9; font.family: Config.labelFont
                        horizontalAlignment: Text.AlignHCenter
                        anchors.horizontalCenter: parent.horizontalCenter
                    }
                    Text {
                        text: WeatherPopupState.hrIcons[index] || "󰖐"
                        color: isCurrentHour ? Theme.cSurfaceTint
                            : Theme.cOnSecondary
                        font.pixelSize: 18; font.family: Config.fontFamily
                        horizontalAlignment: Text.AlignHCenter
                        anchors.horizontalCenter: parent.horizontalCenter
                    }
                    Text {
                        text: WeatherPopupState.hrTemps[index] || "--"
                        color: isCurrentHour ? Theme.cPrimary : Theme.cOnSecondary
                        font.pixelSize: 9; font.weight: Font.Medium; font.family: Config.labelFont
                        horizontalAlignment: Text.AlignHCenter
                        anchors.horizontalCenter: parent.horizontalCenter
                    }
                    Text {
                        text: WeatherPopupState.hrPrec[index] || "0%"
                        color: isCurrentHour ? Theme.cPrimary : Theme.cOnSecondary
                        font.pixelSize: 8; font.family: Config.labelFont
                        horizontalAlignment: Text.AlignHCenter
                        anchors.horizontalCenter: parent.horizontalCenter
                    }
                }
            }
        }
    }

    component DayForecastRow: RowLayout {
        spacing: 6
        Repeater {
            model: WeatherPopupState.fcDays.length
            delegate: Rectangle {
                id: fcCard
                required property int index
                Layout.fillWidth: true
                implicitHeight: fcCol.implicitHeight + 16
                radius: 12
                clip: true

                // Gradient for current day, Theme.cSurfaceTint for others
                color: index === 0
                    ? "transparent"
                    : Qt.rgba(Theme.cSurfaceTint.r, Theme.cSurfaceTint.g, Theme.cSurfaceTint.b, 0.65)

                gradient: index === 0 ? fcGradient : null

                Gradient {
                    id: fcGradient
                    GradientStop { position: 0.0; color: Theme.cInversePrimary }
                    GradientStop { position: 1.0; color: Theme.cOnSecondary }
                }

                border.width: 1
                border.color: index === 0
                    ? Qt.rgba(Theme.cScrim.r, Theme.cScrim.g, Theme.cScrim.b, 0.85)
                    : Qt.rgba(Theme.cScrim.r, Theme.cScrim.g, Theme.cScrim.b, 0.85)

                Column {
                    id: fcCol
                    anchors.centerIn: parent
                    spacing: 3
                    Text {
                        text: WeatherPopupState.fcDays[index] || "--"
                        color: index === 0 ? Theme.cSurfaceTint : Theme.cOnSecondary
                        font.pixelSize: 11; font.weight: index === 0 ? Font.Bold : Font.Normal
                        font.family: Config.labelFont
                        horizontalAlignment: Text.AlignHCenter
                        anchors.horizontalCenter: parent.horizontalCenter
                    }
                    Text {
                        text: WeatherPopupState.fcIcons[index] || "󰖐"
                        color: index === 0 ? Theme.cSurfaceTint : Theme.cOnSecondary; font.pixelSize: 22; font.family: Config.fontFamily
                        horizontalAlignment: Text.AlignHCenter
                        anchors.horizontalCenter: parent.horizontalCenter
                    }
                    Text {
                        text: WeatherPopupState.fcHi[index] || "--"
                        color: index === 0 ? Theme.cPrimary : Theme.cOnSecondary; font.pixelSize: 10; font.weight: Font.Medium; font.family: Config.labelFont
                        horizontalAlignment: Text.AlignHCenter
                        anchors.horizontalCenter: parent.horizontalCenter
                    }
                    Text {
                        text: WeatherPopupState.fcLo[index] || "--"
                        color: index === 0 ? Theme.cPrimary : Theme.cOnSecondary; font.pixelSize: 10; font.family: Config.labelFont
                        horizontalAlignment: Text.AlignHCenter
                        anchors.horizontalCenter: parent.horizontalCenter
                    }
                }
            }
        }
    }

    // ── Detached widget body: hourly orbital UI only ───────────────────────
    // cOnSecondary@0.35 orbit panel inside a Theme.cPanelBg card ring with
    // the Config bar border/width; the arc is nudged up for even gaps.
    component WeatherWidgetCard: Rectangle {
        id: wxWidget
        required property var root
        readonly property real pad: 10
        // cPanelBg card ring (pad) around the cOnSecondary@0.35 orbit
        // panel; the arc is nudged up 8px so the top gap shrinks and the
        // bottom gap grows for an even inset.
        width: 284 + pad * 2
        implicitHeight: 160 + pad * 2
        radius: 20
        color: Theme.cPanelBg
        border.width: Config.barBorderWidth
        border.color: Qt.rgba(Config.barBorderColor.r, Config.barBorderColor.g,
                              Config.barBorderColor.b, Config.barBorderAlpha)

        Rectangle {
            id: orbitBg
            anchors { fill: parent; margins: wxWidget.pad }
            radius: 14
            color: Qt.rgba(Theme.cOnSecondary.r, Theme.cOnSecondary.g,
                           Theme.cOnSecondary.b, 0.35)

            HourlyOrbit {
                id: orbit
                root: wxWidget.root
                anchors { left: parent.left; right: parent.right
                          top: parent.top; topMargin: -8 }
                height: 160
            }
        }
    }

    PanelWindow {
        id: wxPopup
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
        readonly property real _panelMargin: _fused ? Config.shellArmThickness : Config.barMode === "fixed" ? (Config.shellArmThickness + 4) : Config.barMode === "shell" ? Config.popupSideMargin : Config.popupSideMargin * 2

        // ── Deferred-destroy animation pattern ──────────────────────────────
        property bool _stateVisible: WeatherPopupState.visible
        Timer { id: _wxExitDelay; interval: 220; repeat: false }
        visible: (_stateVisible || _wxExitDelay.running) && !((Config.barMode === "fixed" && Config.fixedFusedPanels) && FusedPopups.fullscreen)
        on_StateVisibleChanged: { if (!_stateVisible) _wxExitDelay.restart() }

        // StartMenu-style backdrop: full width, single bar-edge anchor, tall
        // enough to reach the far screen edge so the z:-1 backdrop catches a
        // click anywhere. Single vertical anchor avoids full-height stretch on
        // bar-position toggle.
        anchors { top: !_barAtBottom; bottom: _barAtBottom; left: true; right: true }
        margins {
            top:    _barAtBottom ? 0 : _barGap
            bottom: _barAtBottom ? _barGapBot : 0
        }

        implicitHeight: (screen ? screen.height : 1080)
        exclusionMode: ExclusionMode.Ignore
        WlrLayershell.layer: FusedPopups.surfaceLayer
        WlrLayershell.namespace: "quickshell:weather-popup"
        WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
        color: "transparent"

        Connections {
            target: (typeof HyprlandFocusedClient !== "undefined") ? HyprlandFocusedClient : null
            ignoreUnknownSignals: true
            function onAddressChanged() {
                if (HyprlandFocusedClient.address !== "")
                    WeatherPopupState.close()
            }
        }

        MouseArea { anchors.fill: parent; z: -1; onClicked: WeatherPopupState.close() }

        WeatherPanel {
            id: wxPanelPopup
            root: scope
            showClose: true
            popupMode: true
            anchors {
                right: parent.right
                rightMargin: wxPopup._panelMargin
            }
            y: wxPopup._barAtBottom ? (parent.height - height) : 0

            // Publish off the *state*, not the window: the window stays mapped
            // for the 220 ms exit animation, so following its visibility left
            // the painted backdrop up after the content had started fading out.
            function _syncFused() {
                const on = wxPopup._fused && wxPopup._stateVisible
                const sw = wxPopup.screen ? wxPopup.screen.width : 0
                if (on && sw <= 0) return   // unmapped: wait for onScreenChanged
                const sx = Math.round(sw - wxPopup._panelMargin - width)
                FusedPopups.set("weather", "right", on, sx, width, height)
            }
            onWidthChanged: _syncFused()
            onHeightChanged: _syncFused()
            Connections {
                target: wxPopup
                function onVisibleChanged() { wxPanelPopup._syncFused() }
                function on_StateVisibleChanged() { wxPanelPopup._syncFused() }
                function onScreenChanged() { wxPanelPopup._syncFused() }
                function on_FusedChanged() { wxPanelPopup._syncFused() }
            }
            Connections {
                target: FusedPopups
                function onClosedByFusion(id) { if (id === "weather") WeatherPopupState.close() }
            }
            Component.onCompleted: _syncFused()
            Component.onDestruction: FusedPopups.set("weather", "right", false, 0, 0, 0)
        }
    }

    PinnedWidgetWindow {
        id: weatherWidget
        active: WeatherPopupState.widgetVisible
        widgetNamespace: "quickshell:weather-widget"
        onActiveChanged: {
            if (active) {
                weatherWidget.posX = WeatherPopupState.widgetX
                weatherWidget.posY = WeatherPopupState.widgetY
            }
        }
        onPositionCommitted: function(x, y) {
            WeatherPopupState.widgetX = Math.round(x)
            WeatherPopupState.widgetY = Math.round(y)
        }

        WeatherWidgetCard {
            root: scope
        }
    }
}
