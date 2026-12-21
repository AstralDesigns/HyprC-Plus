pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts
import QtQuick.Controls
import QtQuick.Effects
import Quickshell
import Quickshell.Wayland
import Quickshell.Hyprland

// ═══════════════════════════════════════════════════════════════════════════
//  StartMenuPopup — start menu / system controls panel for the bar process.
//  Reads Config directly for position, margins, radius.
//  StartMenuState provides all system state (brightness, volume, network, BT).
// ═══════════════════════════════════════════════════════════════════════════

PanelWindow {
    id: startMenuPanel
    // ── Deferred-destroy animation pattern ──────────────────────────────
    property bool _stateVisible: StartMenuState.menuVisible
    Timer { id: _menuExitDelay; interval: 220; repeat: false }
    visible: (_stateVisible || _menuExitDelay.running) && !((Config.barMode === "fixed" && Config.fixedFusedPanels) && FusedPopups.fullscreen)
    on_StateVisibleChanged: { if (!_stateVisible) _menuExitDelay.restart() }
    exclusionMode: ExclusionMode.Ignore
    WlrLayershell.namespace: "quickshell:startmenu"
    WlrLayershell.layer: FusedPopups.surfaceLayer
    WlrLayershell.keyboardFocus: WlrKeyboardFocus.OnDemand

    readonly property bool  _barAtBottom: Config.barPosition === "bottom"
    readonly property bool  _fused: Config.barMode === "fixed" && Config.fixedFusedPanels
    readonly property real  _panelMargin: _fused ? Config.shellArmThickness : Config.barMode === "fixed" ? (Config.shellArmThickness + 4) : Config.barMode === "shell" ? Config.popupSideMargin : Config.popupSideMargin * 2
    readonly property real  _panelRadius: Config.barMode === "island" ? Config.islandRadius : Config.barRadius
    property real _barGap: _fused
        ? (Config.shellArmThickness + Config.moduleHeight + Config.barPad + FusedPopups.barEdgeGap)
        : Config.barMode === "fixed"
            ? (Config.shellArmThickness + Config.moduleHeight + Config.barPad + 4)
            : ((Config.barMode === "shell" ? (Config.shellArmThickness + Config.outerMarginTop) : Config.outerMarginTop) + Config.barHeight + 4)
    property real _barGapBot: _fused
        ? (Config.shellArmThickness + Config.moduleHeight + Config.barPad + FusedPopups.barEdgeGap)
        : Config.barMode === "fixed"
            ? (Config.shellArmThickness + Config.moduleHeight + Config.barPad + 4)
            : ((Config.barMode === "shell" ? (Config.shellArmThickness + Config.outerMarginBottom) : Config.outerMarginBottom) + Config.barHeight + 4)

    anchors {
        top:    !_barAtBottom
        bottom:  _barAtBottom
        left:    true
        right:   true
    }
    margins {
        top:    _barAtBottom ? 0 : _barGap
        bottom: _barAtBottom ? _barGapBot : 0
        right:  _panelMargin
    }
    implicitHeight: (screen ? screen.height : 1080)
    implicitWidth: 348
    color: "transparent"

    // Click-outside dismiss (StartMenu-style full-width backdrop). The card
    // (panelRect) paints on top (z >= 0) and is opaque, so clicks on its
    // controls are never intercepted by this backdrop — only clicks in the
    // empty area around the card close the menu. Escape / the start toggle
    // remain as additional dismiss paths.
    MouseArea {
        anchors.fill: parent
        z: -1
        onClicked: StartMenuState.menuVisible = false
    }

    Rectangle {
        id: panelRect
        anchors {
            right: parent.right
        }
        // Vertical placement via explicit y, not top/bottom anchors: a stale
        // conditional anchor is what stretched the card to backdrop height on
        // repeated in-place bar-position toggles. y reproduces the exact same
        // edges (parent.top => 0, parent.bottom => parent.height - height) and
        // re-evaluates reactively, so it can never double-anchor.
        y: _barAtBottom ? (parent.height - height) : 0
        width: 340
        height: Math.min(mainCol.implicitHeight + 18, 690)
        // Fused mode: Bar.qml paints this panel's backdrop from the
        // FusedPopups slot published in _syncFused() below, which only runs on
        // heightChanged. So the shape can only animate as fast as panelRect
        // itself animates. The expandable sections are therefore toggled
        // instantly while fused (their Behaviors are gated off) and revealed by
        // this animation + clip — the same contract CalendarPopup and the
        // notifications history panel use. Leaving the animation on the
        // sections instead makes the fused shape trail them by the
        // layout-polish stages between _animH and mainCol.implicitHeight and
        // settle only after they finish.
        Behavior on height { enabled: startMenuPanel._fused; NumberAnimation { duration: 220; easing.type: Easing.OutCubic } }
        clip: true
        color: startMenuPanel._fused ? "transparent" : (Config.barRectBgStyle === "gradient" ? "transparent" : Theme.blurBackground)
        //radius: startMenuPanel._panelRadius
        topLeftRadius:     (startMenuPanel._fused && !startMenuPanel._barAtBottom) ? Config.shellInnerRadius : 20
        topRightRadius:    startMenuPanel._fused ? 0 : 20
        bottomLeftRadius:  (startMenuPanel._fused && startMenuPanel._barAtBottom)  ? Config.shellInnerRadius : 20
        bottomRightRadius: startMenuPanel._fused ? 0 : 20
        focus: true
        border.width: startMenuPanel._fused ? 0 : Config.barBorderWidth
        border.color: Qt.rgba(Config.barBorderColor.r, Config.barBorderColor.g,
                      Config.barBorderColor.b, Config.barBorderAlpha)

        Rectangle {
            anchors { fill: parent; margins: parent.border.width }
            radius: 20
            visible: !startMenuPanel._fused && Config.barRectBgStyle === "gradient"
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
            const on = startMenuPanel._fused && startMenuPanel._stateVisible
            const sw = startMenuPanel.screen ? startMenuPanel.screen.width : 0
            if (on && sw <= 0) return   // unmapped: wait for onScreenChanged
            const sx = Math.round(sw - startMenuPanel._panelMargin - width)
            FusedPopups.set("start", "right", on, sx, width, height)
        }
        onWidthChanged: _syncFused()
        onHeightChanged: _syncFused()
        Connections {
            target: startMenuPanel
            function onVisibleChanged() { panelRect._syncFused() }
            function on_StateVisibleChanged() { panelRect._syncFused() }
            function onScreenChanged() { panelRect._syncFused() }
            function on_FusedChanged() { panelRect._syncFused() }
        }
        Connections {
            target: FusedPopups
            function onClosedByFusion(id) { if (id === "start") StartMenuState.menuVisible = false }
        }
        Component.onCompleted: _syncFused()
        Component.onDestruction: FusedPopups.set("start", "right", false, 0, 0, 0)
        // Fused: the card is driven by the backdrop's own progress instead of a
        // private fade, so the two can't be a frame apart at either end — no
        // opacity Behavior here, and the slide shares the same number.
        readonly property real _fuseProg: startMenuPanel._fused
            ? FusedPopups.shapeProgress("start") : 1.0
        opacity: startMenuPanel._fused ? panelRect._fuseProg
                                       : (startMenuPanel._stateVisible ? 1.0 : 0.0)
        scale: startMenuPanel._fused ? 1.0 : (startMenuPanel._stateVisible ? 1.0 : 0.92)
        transformOrigin: startMenuPanel._barAtBottom ? Item.BottomRight : Item.TopRight
        transform: Translate {
            y: startMenuPanel._fused
                ? (1.0 - panelRect._fuseProg) * (startMenuPanel._barAtBottom ? 12 : -12)
                : 0
        }
        Behavior on opacity { enabled: !startMenuPanel._fused; NumberAnimation { duration: 200; easing.type: Easing.OutCubic } }
        Behavior on scale   { NumberAnimation { duration: 200; easing.type: Easing.OutCubic } }
        Keys.onEscapePressed: StartMenuState.menuVisible = false
        Connections { target: StartMenuState; function onMenuVisibleChanged() { if (StartMenuState.menuVisible) panelRect.forceActiveFocus() } }

        // Inner OnSecondary card (UpdatesPopup parity), 10% alpha. Sits
        // behind the content stack and starts just right of the sidebar
        // (this pane is anchored left: sidebar.right), inset from the
        // pane edges to echo the sidebar card's 14px margins.
        Rectangle {
            anchors { fill: parent; margins: 10 }
            radius: 14
            color: Qt.rgba(Theme.cOnSecondary.r, Theme.cOnSecondary.g,
                           Theme.cOnSecondary.b, 0.35)
            border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g,
                                  Theme.cPrimary.b, 0.2)
        }

        ColumnLayout {
            id: mainCol
            anchors { top: parent.top; left: parent.left; right: parent.right; margins: 16 }
            spacing: 10
            
            Rectangle {
                Layout.fillWidth: true; height: 88; radius: 12; clip: true
                color: Qt.rgba(Theme.cSurfaceTint.r, Theme.cSurfaceTint.g, Theme.cSurfaceTint.b, 0.8)
                border.width: 2
        	border.color: Qt.rgba(Theme.cScrim.r, Theme.cScrim.g, Theme.cScrim.b, 0.85)
            	// ── Row 1: user + power ────────────────────────────────────
            	RowLayout { 
            	   anchors {
		        left: parent.left; right: parent.right
			verticalCenter: parent.verticalCenter
			margins: 8
                   }
            	   Layout.fillWidth: true; spacing: 4
                   Rectangle { width: 70; height: 70; radius: 99; color: Theme.cSurfHi
                    	Image { id: smAvatar; anchors.fill: parent; fillMode: Image.PreserveAspectCrop
                            source: StartMenuState._userIconPath ? "file://" + StartMenuState._userIconPath : ""
                            smooth: true; mipmap: true; visible: StartMenuState._userIconPath !== "" }
                    	Text { anchors.centerIn: parent; visible: !smAvatar.visible; text: "󰀄"
                        	font.pixelSize: 20; font.family: Config.fontFamily; color: Theme.cOnSurfVar }
                   }
                    ColumnLayout { Layout.fillWidth: true; spacing: 1
                    	Text { text: Quickshell.env("USER"); color: Theme.cOnSecondary; font.pixelSize: 20; font.family: Config.styleFont; font.weight: Font.Bold; font.italic: true }
                    	Text { text: Qt.formatDate(StartMenuState._now, "ddd d MMM") + " · " + Qt.formatTime(StartMenuState._now, "hh:mm"); color: Theme.cOnSecondary; font.pixelSize: 13 }
                    }
                    // Recorder
                    Rectangle {
			width: 30; height: 30; radius: 15
			color: StartMenuState.isRecording ? Qt.rgba(Theme.cInversePrimary.r, Theme.cInversePrimary.g, Theme.cInversePrimary.b, 0.25)
                            : rrh.containsMouse ? Qt.rgba(Theme.cInversePrimary.r, Theme.cInversePrimary.g, Theme.cInversePrimary.b, 0.6)
                            : Qt.rgba(Theme.cSurfHi.r, Theme.cSurfHi.g, Theme.cSurfHi.b, 0.6)
			border.width: 1
			border.color: StartMenuState.isRecording ? Qt.rgba(Theme.cErr.r, Theme.cErr.g, Theme.cErr.b, 0.85)
                        	: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.55)
			Behavior on color { ColorAnimation { duration: 100 } }
                    	    Rectangle { anchors.fill: parent; radius: parent.radius; visible: StartMenuState.isRecording
                        	gradient: Gradient {
                            	orientation: Gradient.Horizontal
                            	GradientStop { position: 0.0; color: Qt.rgba(Theme.cErr.r, Theme.cErr.g, Theme.cErr.b, 0.85) }
                            	GradientStop { position: 1.0; color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.70) }
                        	}
                    	    }
                            Text { anchors.centerIn: parent; text: "󰑋"; font.pixelSize: 15; font.family: Config.fontFamily
                        	color: StartMenuState.isRecording ? Theme.cOnPrim : Theme.cOnSurfVar
                        	Behavior on color { ColorAnimation { duration: 100 } }
                        	SequentialAnimation on opacity { running: StartMenuState.isRecording; loops: Animation.Infinite
                            	NumberAnimation { to: 0.3; duration: 500 }
                            	NumberAnimation { to: 1.0; duration: 500 }
                        	}
                    	    }
                    	    MouseArea { id: rrh; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                        	onClicked: StartMenuState.toggleRecorder() }
                     }
                     // Screenshot
                     Rectangle {
                    	width: 30; height: 30; radius: 15
                    	color: ssh.containsMouse ? Qt.rgba(Theme.cInversePrimary.r, Theme.cInversePrimary.g, Theme.cInversePrimary.b, 0.6)
                        		: Qt.rgba(Theme.cSurfHi.r, Theme.cSurfHi.g, Theme.cSurfHi.b, 0.6)
                    	border.width: 1; border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.55)
                    	Behavior on color { ColorAnimation { duration: 100 } }
                    	Text { anchors.centerIn: parent; text: "󰹑"; font.pixelSize: 15; font.family: Config.fontFamily; color: Theme.cOnSurfVar }
                    	MouseArea { id: ssh; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                        	onClicked: { StartMenuState.close(); ScreenshotPopupState.toggle() } }
                    }
            	}
            }

            Rectangle { Layout.fillWidth: true; height: 1; color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.16) }

            // ── Brightness ────────────────────────────────────────────
            Rectangle {
                Layout.fillWidth: true; height: 25; radius: 99; clip: true
                color: Qt.rgba(Theme.cSurfaceTint.r, Theme.cSurfaceTint.g, Theme.cSurfaceTint.b, 0.8)
                border.width: 1
        	border.color: Qt.rgba(Theme.cScrim.r, Theme.cScrim.g, Theme.cScrim.b, 0.85)
            	RowLayout { Layout.fillWidth: true; spacing: 10
                	Text { text: " 󰃟"; font.pixelSize: 17; font.family: Config.fontFamily; color: Theme.cOnSecondary }
                	//Text { text: "Brightness"; color: Theme.cPrimary; font.pixelSize: 11; Layout.preferredWidth: 72 }
                	SliderBg {
                    		Layout.fillWidth: true; Layout.fillHeight: true; width: 218; height: 20
                    		// 1% floor and 1% steps: 0 is dpms off, and a black screen you cannot drag back
                    		// from is not a brightness setting. Volume keeps the component defaults.
                    		from: 0.01; to: 1; step: 0.01
                    		value: StartMenuState.backlightValue
                    		onMoved: function(v) { StartMenuState.backlightValue = v; StartMenuState.setBacklight(v) }
                    		gradA: Theme.cInversePrimary; gradB: Theme.cOnSecondary; track: Theme.cScrim
                	}
                	Text { text: Math.round(StartMenuState.backlightValue * 100) + "%"; color: Theme.cOnSecondary
                    		font.pixelSize: 12; Layout.preferredWidth: 30; horizontalAlignment: Text.AlignRight }
                }
            }

            // ── Volume ────────────────────────────────────────────────
            Rectangle {
                    Layout.fillWidth: true; height: 25; radius: 99; clip: true
                    color: Qt.rgba(Theme.cSurfaceTint.r, Theme.cSurfaceTint.g, Theme.cSurfaceTint.b, 0.8)
                    border.width: 1
        	    border.color: Qt.rgba(Theme.cScrim.r, Theme.cScrim.g, Theme.cScrim.b, 0.85)
                    RowLayout { Layout.fillWidth: true; spacing: 10
                	Text {
                        	text: StartMenuState.volumeMuted ? " 󰖁" : " 󰕾";font.pixelSize: 17; font.family: Config.fontFamily; color: Theme.cOnSecondary
                        	MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: StartMenuState.toggleMute() }
                	}
                
                	//Text { text: "Volume"; color: Theme.cPrimary; font.pixelSize: 11; Layout.preferredWidth: 72 }
                	SliderBg {
                    		Layout.fillWidth: true; Layout.fillHeight: true; width: 218; height: 20
                    		value: StartMenuState.volumeValue
                    		onMoved: function(v) { StartMenuState.volumeValue = v; StartMenuState.setVolume(v) }
                    		gradA: Theme.cInversePrimary; gradB: Theme.cOnSecondary; track: Theme.cScrim
                	}
                	Text { text: Math.round(StartMenuState.volumeValue * 100) + "%"; color: Theme.cOnSecondary
                    	font.pixelSize: 12; Layout.preferredWidth: 30; horizontalAlignment: Text.AlignRight }
              	  }
            }

            // ── Microphone (always visible) ────────────────────────────
            Rectangle {
                    Layout.fillWidth: true; clip: true
                    radius: micInputsRow.height > 0 ? 12 : 99
                    Behavior on radius { NumberAnimation { duration: 150 } }
                    implicitHeight: micCol.implicitHeight + (micInputsRow.height > 0 ? 4 : 0)
                    color: Qt.rgba(Theme.cSurfaceTint.r, Theme.cSurfaceTint.g, Theme.cSurfaceTint.b, 0.8)
                    border.width: 1
                    border.color: Qt.rgba(Theme.cScrim.r, Theme.cScrim.g, Theme.cScrim.b, 0.85)

                    Column {
                        id: micCol
                        anchors { left: parent.left; right: parent.right }
                        topPadding: 2
                        bottomPadding: micInputsRow.height > 0 ? 4 : 2
                        spacing: 2

                        // Slider row
                        RowLayout {
                            Layout.fillWidth: true; spacing: 10

                            // Mute/unmute microphone toggle with direct pulsating alert when mic is active
                            Text {
                                id: micIconText
                                text: StartMenuState.micMuted ? " 󰍭" : " 󰍬"
                                font.pixelSize: 17; font.family: Config.fontFamily
                                color: StartMenuState.micActive ? Theme.cErr : Theme.cOnSecondary
                                Behavior on color { enabled: !StartMenuState.micActive; ColorAnimation { duration: 150 } }

                                SequentialAnimation on opacity {
                                    running: StartMenuState.micActive
                                    loops: Animation.Infinite
                                    NumberAnimation { to: 0.35; duration: 500; easing.type: Easing.InOutSine }
                                    NumberAnimation { to: 1.0;  duration: 500; easing.type: Easing.InOutSine }
                                }

                                MouseArea {
                                    anchors.fill: parent
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: StartMenuState.toggleMicMute()
                                }
                            }

                            SliderBg {
                                Layout.fillWidth: true; Layout.fillHeight: true; width: 218; height: 20
                                value: StartMenuState.micValue
                                onMoved: function(v) { StartMenuState.micValue = v; StartMenuState.setMic(v) }
                                gradA: Theme.cInversePrimary; gradB: Theme.cOnSecondary; track: Theme.cScrim
                            }
                            Text { text: Math.round(StartMenuState.micValue * 100) + "%"; color: Theme.cOnSecondary
                                font.pixelSize: 12; Layout.preferredWidth: 30; horizontalAlignment: Text.AlignRight }
                        }

                        // ── Audio inputs row (visible when >1 inputs or active recording with mic) ────
                        Item {
                            id: micInputsRow
                            // Block-body properties don't re-bind in QML; use a pure expression instead.
                            // Use recordingAudioMode (stable for the session) not audioMode (reset to "mic" after launch).
                            // Suppress entirely when recorder is running without mic; otherwise show
                            // when mic is active or >1 inputs exist to switch between.
                            readonly property bool _shouldShow:
                                !(RecorderPopupState.isRecording && RecorderPopupState.recordingAudioMode !== "mic") &&
                                ((StartMenuState.micInputs && StartMenuState.micInputs.length > 1) ||
                                 StartMenuState.micActive ||
                                 (RecorderPopupState.isRecording && RecorderPopupState.recordingAudioMode === "mic"))
                            width: parent.width
                            height: _shouldShow && StartMenuState.micInputs && StartMenuState.micInputs.length > 0 ? 28 : 0
                            visible: height > 0
                            clip: true
                            Behavior on height { enabled: !startMenuPanel._fused; NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }

                            // Rounded viewport (radius 99): Item.clip only ever
                            // cuts rectangles, so the capsule comes from a GPU
                            // mask — same idiom as the history flickable. The
                            // mask must be a SIBLING of the Flickable (a child
                            // would scroll with the content).
                            Rectangle {
                                id: micInputsFlickMask
                                anchors.fill: micInputsFlick
                                radius: 99
                                color: "white"
                                opacity: 0
                                layer.enabled: true
                            }
                            Flickable {
                                id: micInputsFlick
                                anchors {
                                    left: parent.left; right: parent.right
                                    top: parent.top; bottom: parent.bottom
                                    leftMargin: 8; rightMargin: 8
                                }
                                contentWidth: Math.max(width, micInputsInner.implicitWidth)
                                contentHeight: height
                                clip: true
                                layer.enabled: true
                                layer.effect: MultiEffect {
                                    maskEnabled: true; maskSource: micInputsFlickMask
                                    maskThresholdMin: 0.5; maskSpreadAtMin: 1.0
                                }
                                boundsBehavior: Flickable.StopAtBounds
                                flickableDirection: Flickable.HorizontalFlick

                                // Map vertical wheel to horizontal scroll
                                MouseArea {
                                    anchors.fill: parent
                                    propagateComposedEvents: true
                                    onWheel: function(e) {
                                        const delta = e.angleDelta.y !== 0 ? e.angleDelta.y : e.angleDelta.x
                                        const step = 60
                                        micInputsFlick.contentX = Math.max(0,
                                            Math.min(micInputsFlick.contentWidth - micInputsFlick.width,
                                                micInputsFlick.contentX - delta / 120 * step))
                                    }
                                    onClicked: function(e) { e.accepted = false }
                                }

                                Row {
                                    id: micInputsInner
                                    height: micInputsFlick.height
                                    spacing: 6
                                    topPadding: 2; bottomPadding: 2

                                    Repeater {
                                        model: StartMenuState.micInputs
                                        delegate: Rectangle {
                                            required property var modelData
                                            height: parent.height - 4
                                            anchors.verticalCenter: parent.verticalCenter
                                            radius: 99
                                            implicitWidth: micInpLbl.implicitWidth + 18
                                            color: micInpMA.containsMouse
                                                ? Qt.rgba(Theme.cOnSecondary.r, Theme.cOnSecondary.g, Theme.cOnSecondary.b, 0.5)
                                                : Qt.rgba(Theme.cOnSecondary.r, Theme.cOnSecondary.g, Theme.cOnSecondary.b, 0.85)
                                            border.width: 1
                                            border.color: modelData.isDefault
                                                ? Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.75)
                                                : Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.40)
                                            Behavior on color { ColorAnimation { duration: 100 } }
                                            Behavior on border.color { ColorAnimation { duration: 100 } }

                                            Text {
                                                id: micInpLbl
                                                anchors.centerIn: parent
                                                text: modelData.label || modelData.name
                                                font.pixelSize: 9
                                                font.family: Config.labelFont
                                                elide: Text.ElideRight
                                                maximumLineCount: 1
                                                color: Theme.cPrimary
                                            }

                                            MouseArea {
                                                id: micInpMA
                                                anchors.fill: parent
                                                hoverEnabled: true
                                                cursorShape: modelData.isDefault ? Qt.ArrowCursor : Qt.PointingHandCursor
                                                onClicked: {
                                                    if (!modelData.isDefault) StartMenuState.setMicInput(modelData.name)
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
            }

            // ── Night light ──────────────────────────────────────────────
            Rectangle { Layout.fillWidth: true; height: 1; color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.16) }

            RowLayout {
                Layout.fillWidth: true; height: 25; spacing: 8
                Text {
                	text: "󰖔"; font.pixelSize: 17; font.family: Config.fontFamily; color: Theme.cSurfaceTint
                }
                Text {
                	text: "Night light"; color: Theme.cOnSurf; font.family: Config.labelFont; font.pixelSize: 12
                	Layout.fillWidth: true
                }
                // iOS-style pill toggle
                Rectangle {
                    	id: _nlPill
                    	width: 40; height: 22; radius: 99
                    	color: StartMenuState.nightLightOn
                        	? Qt.rgba(Theme.cInversePrimary.r, Theme.cInversePrimary.g, Theme.cInversePrimary.b, 0.82)
                        	: Qt.rgba(Theme.cScrim.r, Theme.cScrim.g, Theme.cScrim.b, 0.3)
                    	border.width: 1
                    	border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.6)
                    	Behavior on color { ColorAnimation { duration: 150 } }

                    	Rectangle {
                        	width: 16; height: 16; radius: 99
                        	color: StartMenuState.nightLightOn ? Theme.cPrimary : Theme.cPrimary
                        	anchors.verticalCenter: parent.verticalCenter
                        	x: StartMenuState.nightLightOn ? parent.width - width - 3 : 3
                        	Behavior on x { NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }
                        	Behavior on color { ColorAnimation { duration: 150 } }
                    	}

                    	MouseArea {
                        	anchors.fill: parent; cursorShape: Qt.PointingHandCursor
                        	onClicked: StartMenuState.toggleNightLight()
                    	}
                }
            }

            Rectangle { Layout.fillWidth: true; height: 1; color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.16) }

            // ── Network + Bluetooth ────────────────────────────────────
            ColumnLayout { Layout.fillWidth: true; spacing: 4
                // Header row
                RowLayout { Layout.fillWidth: true; spacing: 8
                    // Network icon — wifi: borderless toggle like BT; ethernet/none: static glyph
                    Text {
                        font.pixelSize: 15; font.family: Config.fontFamily
                        text: !StartMenuState.netIsWifi && !StartMenuState.netIsEthernet ? "󰤭"
                            : StartMenuState.netIsEthernet ? "󰈀"
                            : StartMenuState.netRadioEnabled ? "󰤨" : "󰤮"
                        color: StartMenuState.netIsWifi
                            ? (StartMenuState.netRadioEnabled ? Theme.cSurfaceTint : Theme.cOnSurf)
                            : (StartMenuState.networkStatus === "connected" ? Qt.rgba(Theme.cPrimaryContainer.r, Theme.cSourceColor.g, Theme.cSourceColor.b, 1.00) : Theme.cOnSurf)
                        Behavior on color { ColorAnimation { duration: 150 } }
                        MouseArea {
                            anchors.fill: parent; hoverEnabled: true
                            cursorShape: StartMenuState.netIsWifi ? Qt.PointingHandCursor : Qt.ArrowCursor
                            enabled: StartMenuState.netIsWifi
                            onClicked: StartMenuState.toggleNetRadio()
                        }
                    }
                    // Status text only — SSID is visible in the list with its own indicators
                    Text {
                        Layout.fillWidth: true
                        text: StartMenuState.networkStatus || (StartMenuState.netRadioEnabled ? "No network" : "Wi-Fi off")
                        color: Theme.cOnSurf; font.pixelSize: 11; opacity: 0.75
                        elide: Text.ElideRight
                    }
                    // Hotspot toggle — shares the active uplink via a virtual AP
                    // (hotspot-toggle.sh) without dropping this device's own link.
                    Rectangle {
                        id: hsBtn
                        width: 24; height: 24; radius: 99
                        // Live tip text; shared OnSecondary/Primary tooltip surface.
                        readonly property string tipText: StartMenuState.hotspotBusy
                            ? "Hotspot — switching…"
                            : (StartMenuState.hotspotOn
                                ? ("Hotspot ON — " + StartMenuState.hotspotClients
                                     + (StartMenuState.hotspotClients === 1 ? " device" : " devices")
                                     + " · click to turn off")
                                : "Hotspot OFF — click to turn on")
                        onTipTextChanged: if (hsH.containsMouse) BarTipState.refresh(hsBtn.tipText, hsBtn)
                        color: hsH.containsMouse ? Qt.rgba(Theme.cOnSecondary.r, Theme.cOnSecondary.g, Theme.cOnSecondary.b, 0.65) : Qt.rgba(Theme.cOnSecondary.r, Theme.cOnSecondary.g, Theme.cOnSecondary.b, 0.35)
                        border.width: 1
                        border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, StartMenuState.hotspotOn ? 0.9 : 0.55)
                        Behavior on color { ColorAnimation { duration: 100 } }
                        Behavior on border.color { ColorAnimation { duration: 150 } }
                        Text {
                            anchors.centerIn: parent; text: "\u{F1EB}"; font.pixelSize: 13; font.family: Config.fontFamily
                            color: StartMenuState.hotspotOn ? Theme.cPrimary : Theme.cSurfaceTint
                            opacity: StartMenuState.hotspotBusy ? 0.4 : 1.0
                            Behavior on color { ColorAnimation { duration: 120 } }
                        }
                        MouseArea { id: hsH; anchors.fill: parent; hoverEnabled: true
                            cursorShape: StartMenuState.hotspotBusy ? Qt.ArrowCursor : Qt.PointingHandCursor
                            enabled: !StartMenuState.hotspotBusy
                            onEntered: { StartMenuState.pollHotspotClients(); BarTipState.show(hsBtn.tipText, hsBtn, 0, 10) }
                            onExited: BarTipState.hide(hsBtn)
                            onClicked: StartMenuState.toggleHotspot() }
                        // Keep the tip current if the state flips while hovered
                        // (e.g. right after a click, before the pointer moves).
                        Connections { target: StartMenuState
                            function onHotspotOnChanged() { if (hsH.containsMouse) BarTipState.refresh(hsBtn.tipText, hsBtn) }
                            function onHotspotBusyChanged() { if (hsH.containsMouse) BarTipState.refresh(hsBtn.tipText, hsBtn) }
                            function onHotspotClientsChanged() { if (hsH.containsMouse) BarTipState.refresh(hsBtn.tipText, hsBtn) }
                        }
                    }
                    // Rescan button — triggers nmcli dev wifi rescan then refreshes list.
                    // Only visible while the Wi-Fi section is expanded.
                    Rectangle {
                        width: 24; height: 24; radius: 99
                        visible: StartMenuState.networkExpanded
                        color: rescanH.containsMouse
                            ? Qt.rgba(Theme.cOnSecondary.r, Theme.cOnSecondary.g, Theme.cOnSecondary.b, 0.65) : Qt.rgba(Theme.cOnSecondary.r, Theme.cOnSecondary.g, Theme.cOnSecondary.b, 0.35)
                        border.width: 1
                        border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b,
                                              StartMenuState.netScanProcRunning ? 0.25 : 0.50)
                        Behavior on color { ColorAnimation { duration: 100 } }
                        Text {
                            anchors.centerIn: parent
                            text: "󰑐"
                            font.pixelSize: 13; font.family: Config.fontFamily
                            color: StartMenuState.netScanProcRunning ? Theme.cOnSurfVar : Theme.cPrimary
                            Behavior on color { ColorAnimation { duration: 120 } }
                            RotationAnimator on rotation {
                                running: StartMenuState.netScanProcRunning
                                from: 0; to: 360; duration: 900; loops: Animation.Infinite
                            }
                        }
                        MouseArea {
                            id: rescanH; anchors.fill: parent; hoverEnabled: true
                            cursorShape: StartMenuState.netScanProcRunning ? Qt.ArrowCursor : Qt.PointingHandCursor
                            enabled: !StartMenuState.netScanProcRunning
                            onClicked: {
                                StartMenuState.startNetScan()
                            }
                        }
                    }
                    // Advanced network settings — launches nm-connection-editor.
                    // Always visible, like the expand/minimize toggle.
                    Rectangle {
                        width: 24; height: 24; radius: 99
                        color: netSettingsH.containsMouse ? Qt.rgba(Theme.cOnSecondary.r, Theme.cOnSecondary.g, Theme.cOnSecondary.b, 0.65) : Qt.rgba(Theme.cOnSecondary.r, Theme.cOnSecondary.g, Theme.cOnSecondary.b, 0.35)
                        border.width: 1; border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.55)
                        Behavior on color { ColorAnimation { duration: 100 } }
                        Text { anchors.centerIn: parent; text: "󰒓"
                            font.pixelSize: 13; font.family: Config.fontFamily; color: Theme.cSurfaceTint }
                        MouseArea { id: netSettingsH; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                            onClicked: Quickshell.execDetached(["nm-connection-editor"])
                        }
                    }
                    // Expand/minimize the Wi-Fi network list — always visible,
                    // always the last control before the BT separator.
                    Rectangle {
                        width: 24; height: 24; radius: 99
                        color: nxh.containsMouse ? Qt.rgba(Theme.cOnSecondary.r, Theme.cOnSecondary.g, Theme.cOnSecondary.b, 0.65) : Qt.rgba(Theme.cOnSecondary.r, Theme.cOnSecondary.g, Theme.cOnSecondary.b, 0.35)
                        border.width: 1; border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.55)
                        Behavior on color { ColorAnimation { duration: 100 } }
                        Text { anchors.centerIn: parent; text: StartMenuState.networkExpanded ? "󰁆" : "󰁄"
                            font.pixelSize: 13; font.family: Config.fontFamily; color: Theme.cSurfaceTint }
                        MouseArea { id: nxh; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                            onClicked: {
                                StartMenuState.networkExpanded = !StartMenuState.networkExpanded
                                if (StartMenuState.networkExpanded) StartMenuState.startNetScan()
                            }
                        }
                    }
                    Rectangle { width: 1; height: 20; color: Qt.rgba(Theme.cOutVar.r, Theme.cOutVar.g, Theme.cOutVar.b, 0.4) }
                    Text {
                        font.pixelSize: 15; font.family: Config.fontFamily
                        text: StartMenuState.btPowered ? "󰂱" : "󰂲"
                        color: StartMenuState.btPowered ? Theme.cSurfaceTint : Theme.cOnSurf
                        Behavior on color { ColorAnimation { duration: 150 } }
                        MouseArea { anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                            onClicked: StartMenuState.toggleBtPower() }
                    }
                    Rectangle {
                        width: 24; height: 24; radius: 99
                        color: bxh.containsMouse ? Qt.rgba(Theme.cOnSecondary.r, Theme.cOnSecondary.g, Theme.cOnSecondary.b, 0.65) : Qt.rgba(Theme.cOnSecondary.r, Theme.cOnSecondary.g, Theme.cOnSecondary.b, 0.35)
                        border.width: 1; border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.55)
                        Behavior on color { ColorAnimation { duration: 100 } }
                        Text { anchors.centerIn: parent; text: StartMenuState.btExpanded ? "󰁆" : "󰁄"
                            font.pixelSize: 13; font.family: Config.fontFamily; color: Theme.cSurfaceTint }
                        MouseArea { id: bxh; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                            onClicked: {
                                StartMenuState.btExpanded = !StartMenuState.btExpanded
                                if (StartMenuState.btExpanded) StartMenuState.startBtStatus()
                            }
                        }
                    }
                }

                // Wifi network list — caps at 3 rows when both net & BT are expanded, 6 rows when alone,
                // then becomes scrollable with a minimal scrollbar.
                Item {
                    id: netListWrap
                    Layout.fillWidth: true
                    clip: true
                    // 34px row + 2px spacing per entry; cap at 3 rows when both expanded, else 6.
                    readonly property real _rowH: 36
                    readonly property int  _maxRows: (StartMenuState.networkExpanded && StartMenuState.btExpanded) ? 3 : 6
                    readonly property real _maxHeight: _rowH * _maxRows
                    readonly property real _targetH: StartMenuState.networkExpanded ? Math.min(netListCol.implicitHeight, _maxHeight) : 0
                    property real _animH: 0
                    Binding on _animH { value: netListWrap._targetH }
                    Behavior on _animH { enabled: !startMenuPanel._fused; NumberAnimation { duration: 220; easing.type: Easing.OutCubic } }
                    implicitHeight: _animH
                    Layout.preferredHeight: _animH
                    height: _animH
                    visible: _animH > 0.5 || StartMenuState.networkExpanded
                    opacity: Math.min(1.0, _targetH > 0 ? (_animH / _targetH) : 0.0)

                    Flickable {
                        id: netListFlick
                        anchors.fill: parent
                        contentWidth: width
                        contentHeight: netListCol.implicitHeight
                        clip: true
                        boundsBehavior: Flickable.StopAtBounds
                        ScrollBar.vertical: ScrollBar {
                            policy: (StartMenuState.networkList && StartMenuState.networkList.length > netListWrap._maxRows) ? ScrollBar.AsNeeded : ScrollBar.AlwaysOff
                            visible: (StartMenuState.networkList && StartMenuState.networkList.length > netListWrap._maxRows) && size < 1.0
                            contentItem: Rectangle {
                                implicitWidth: 3
                                color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.15)
                                radius: 2
                            }
                            background: Rectangle { color: "transparent" }
                        }

                        Column {
                            id: netListCol
                            width: netListFlick.width; spacing: 2

                    Repeater {
                        model: StartMenuState.networkList
                        delegate: Column {
                            id: netDelegate
                            required property var modelData
                            // _showPass is derived from State so it survives networkList refreshes.
                            readonly property bool _showPass:
                                StartMenuState.netPasswordSSID === modelData.ssid
                            width: parent.width; spacing: 2

                            Rectangle {
                                id: netRow
                                width: parent.width; height: 34; radius: 8
                                color: rowHover.containsMouse
                                    ? Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.10)
                                    : Qt.rgba(Theme.cSurfHi.r, Theme.cSurfHi.g, Theme.cSurfHi.b, 0.5)
                                Behavior on color { ColorAnimation { duration: 100 } }
                                border.width: netDelegate.modelData.active ? 1 : 0
                                border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.5)

                                MouseArea {
                                    id: rowHover
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: netDelegate.modelData.active
                                        ? Qt.ArrowCursor : Qt.PointingHandCursor
                                    // Wired rows: surface the negotiated link speed in a
                                    // floating tooltip (standard OnSecondary bg / cPrimary text, r10)
                                    // since the SSID label truncates an inline value.
                                    onEntered: {
                                        if (netDelegate.modelData.isEthernet && netDelegate.modelData.active
                                                && StartMenuState.netLinkSpeedStr !== "")
                                            BarTipState.show("Wired link speed: " + StartMenuState.netLinkSpeedStr,
                                                netRow, 0, 10)
                                    }
                                    onExited: BarTipState.hide(netRow)
                                    onClicked: function(mouse) {
                                        if (netDelegate.modelData.active) return
                                        if (StartMenuState.netConnecting_ &&
                                            StartMenuState.netConnectTarget === netDelegate.modelData.ssid) return
                                        if (netDelegate.modelData.saved || !netDelegate.modelData.secure)
                                            StartMenuState.connectNetwork(netDelegate.modelData.ssid, "")
                                        else
                                            StartMenuState.netPasswordSSID =
                                                netDelegate._showPass ? "" : netDelegate.modelData.ssid
                                    }
                                }

                                // Inline row: signal + SSID + indicators + action buttons
                                RowLayout {
                                    anchors {
                                        left: parent.left; right: parent.right
                                        verticalCenter: parent.verticalCenter
                                        leftMargin: 8; rightMargin: 6
                                    }
                                    spacing: 6

                                    Text {
                                        text: netDelegate.modelData.isEthernet ? "󰈀"
                                            : netDelegate.modelData.signal > 70 ? "󰤨"
                                            : netDelegate.modelData.signal > 40 ? "󰤥"
                                            : netDelegate.modelData.signal > 20 ? "󰤢" : "󰤟"
                                        font.pixelSize: 12; font.family: Config.fontFamily
                                        color: netDelegate.modelData.active ? Theme.cWc4 : Theme.cOnSurfVar
                                        Behavior on color { ColorAnimation { duration: 150 } }
                                    }
                                    Text {
                                        Layout.fillWidth: true
                                        text: netDelegate.modelData.ssid
                                        color: netDelegate.modelData.active ? Theme.cPrimary : Theme.cOnSurf
                                        font.pixelSize: 11; font.weight: netDelegate.modelData.active ? Font.Medium : Font.Normal
                                        elide: Text.ElideRight
                                        Behavior on color { ColorAnimation { duration: 150 } }
                                    }
                                    // Band pills (Wi-Fi only) — one per band the SSID is seen on,
                                    // so a dual-band network reads as two badges (2.4G + 5G).
                                    Repeater {
                                        model: netDelegate.modelData.isEthernet ? [] : (netDelegate.modelData.bands || [])
                                        Rectangle {
                                            required property string modelData
                                            Layout.alignment: Qt.AlignVCenter
                                            height: 14; radius: 4
                                            implicitWidth: bandLbl.implicitWidth + 8
                                            color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.15)
                                            border.width: 1
                                            border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.35)
                                            Text {
                                                id: bandLbl; anchors.centerIn: parent
                                                text: modelData
                                                font.pixelSize: 8; font.family: Config.labelFont; color: Theme.cPrimary
                                            }
                                        }
                                    }
                                    // Enterprise (802-1X) badge
                                    Rectangle {
                                        visible: !!netDelegate.modelData.enterprise
                                        Layout.alignment: Qt.AlignVCenter
                                        height: 14; radius: 4
                                        implicitWidth: entLbl.implicitWidth + 8
                                        color: Qt.rgba(Theme.cOnSurfVar.r, Theme.cOnSurfVar.g, Theme.cOnSurfVar.b, 0.12)
                                        border.width: 1
                                        border.color: Qt.rgba(Theme.cOnSurfVar.r, Theme.cOnSurfVar.g, Theme.cOnSurfVar.b, 0.30)
                                        Text {
                                            id: entLbl; anchors.centerIn: parent
                                            text: "802.1X"
                                            font.pixelSize: 8; font.family: Config.labelFont; color: Theme.cOnSurfVar
                                        }
                                    }
                                    // Wired link speed is surfaced via a hover tooltip on the
                                    // row (see rowHover.onEntered) — the SSID often truncates
                                    // the inline label, so it lives in the floating tip instead.
                                    // Lock icon (secured + not active)
                                    Text {
                                        text: "󰒃"; font.pixelSize: 10; font.family: Config.fontFamily
                                        color: Theme.cOnSurfVar; opacity: 0.5
                                        visible: netDelegate.modelData.secure && !netDelegate.modelData.active
                                    }
                                    // Connecting spinner
                                    Text {
                                        text: "󰒖"; font.pixelSize: 11; font.family: Config.fontFamily
                                        color: Theme.cPrimary
                                        visible: StartMenuState.netConnecting_ &&
                                                 StartMenuState.netConnectTarget === netDelegate.modelData.ssid
                                        RotationAnimator on rotation {
                                            from: 0; to: 360; duration: 800; loops: Animation.Infinite
                                            running: StartMenuState.netConnecting_ &&
                                                     StartMenuState.netConnectTarget === netDelegate.modelData.ssid
                                        }
                                    }
                                    // Just-connected checkmark
                                    Text {
                                        text: "󰄬"; font.pixelSize: 12; font.family: Config.fontFamily
                                        color: Theme.cPrimary
                                        visible: StartMenuState.netConnectedSSID === netDelegate.modelData.ssid
                                        opacity: StartMenuState.netConnectedSSID === netDelegate.modelData.ssid ? 1.0 : 0.0
                                        Behavior on opacity { NumberAnimation { duration: 400 } }
                                    }
                                    // Network traffic data rates for active connection (vertically stacked)
                                    Column {
                                        visible: netDelegate.modelData.active
                                        Layout.alignment: Qt.AlignVCenter
                                        spacing: 0
                                        Row {
                                            spacing: 3
                                            Text { text: "󰁅"; color: Theme.cPrimary; font.pixelSize: 7; font.family: Config.fontFamily; anchors.verticalCenter: parent.verticalCenter }
                                            Text { text: StartMenuState.netRxRateStr; color: Theme.cOnSurfVar; font.pixelSize: 7; font.family: Config.labelFont; anchors.verticalCenter: parent.verticalCenter }
                                        }
                                        Row {
                                            spacing: 3
                                            Text { text: "󰁝"; color: Theme.cPrimary; font.pixelSize: 7; font.family: Config.fontFamily; anchors.verticalCenter: parent.verticalCenter }
                                            Text { text: StartMenuState.netTxRateStr; color: Theme.cOnSurfVar; font.pixelSize: 7; font.family: Config.labelFont; anchors.verticalCenter: parent.verticalCenter }
                                        }
                                    }
                                    // Open captive-portal login page (active + portal detected)
                                    Rectangle {
                                        visible: netDelegate.modelData.active && StartMenuState.netPortalDetected
                                        Layout.alignment: Qt.AlignVCenter
                                        height: 20; radius: 5
                                        implicitWidth: visible ? plLbl.implicitWidth + 14 : 0
                                        color: plMA.containsMouse
                                            ? Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.18)
                                            : "transparent"
                                        border.width: 1
                                        border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b,
                                                              plMA.containsMouse ? 0.55 : 0.28)
                                        Behavior on color        { ColorAnimation { duration: 100 } }
                                        Behavior on border.color { ColorAnimation { duration: 100 } }
                                        Text {
                                            id: plLbl; anchors.centerIn: parent
                                            text: "󰖡 Login"; font.pixelSize: 9
                                            font.family: Config.labelFont
                                            color: plMA.containsMouse ? Theme.cPrimary : Theme.cOnSurfVar
                                            Behavior on color { ColorAnimation { duration: 100 } }
                                        }
                                        MouseArea {
                                            id: plMA; anchors.fill: parent; hoverEnabled: true
                                            cursorShape: Qt.PointingHandCursor
                                            onClicked: StartMenuState.openPortalPage()
                                        }
                                    }
                                    // Disconnect — active network only
                                    Rectangle {
                                        visible: netDelegate.modelData.active
                                        height: 20; radius: 5
                                        implicitWidth: visible ? dcLbl.implicitWidth + 14 : 0
                                        color: dcMA.containsMouse
                                            ? Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.18)
                                            : "transparent"
                                        border.width: 1
                                        border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b,
                                                              dcMA.containsMouse ? 0.55 : 0.28)
                                        Behavior on color        { ColorAnimation { duration: 100 } }
                                        Behavior on border.color { ColorAnimation { duration: 100 } }
                                        Text {
                                            id: dcLbl; anchors.centerIn: parent
                                            text: "Disconnect"; font.pixelSize: 9
                                            font.family: Config.labelFont
                                            color: dcMA.containsMouse ? Theme.cPrimary : Theme.cOnSurfVar
                                            Behavior on color { ColorAnimation { duration: 100 } }
                                        }
                                        MouseArea {
                                            id: dcMA; anchors.fill: parent; hoverEnabled: true
                                            cursorShape: Qt.PointingHandCursor
                                            onClicked: {
                                                StartMenuState.disconnectNetwork()
                                                StartMenuState.netPasswordSSID = ""
                                            }
                                        }
                                    }
                                    // Forget — any saved network (connected or not)
                                    Rectangle {
                                        visible: netDelegate.modelData.saved
                                        height: 20; radius: 5
                                        implicitWidth: visible ? fgLbl.implicitWidth + 14 : 0
                                        color: fgMA.containsMouse
                                            ? Qt.rgba(Theme.cErr.r, Theme.cErr.g, Theme.cErr.b, 0.16)
                                            : "transparent"
                                        border.width: 1
                                        border.color: Qt.rgba(Theme.cErr.r, Theme.cErr.g, Theme.cErr.b,
                                                              fgMA.containsMouse ? 0.55 : 0.28)
                                        Behavior on color        { ColorAnimation { duration: 100 } }
                                        Behavior on border.color { ColorAnimation { duration: 100 } }
                                        Text {
                                            id: fgLbl; anchors.centerIn: parent
                                            text: "Forget"; font.pixelSize: 9
                                            font.family: Config.labelFont
                                            color: fgMA.containsMouse ? Theme.cErr : Theme.cOnSurfVar
                                            Behavior on color { ColorAnimation { duration: 100 } }
                                        }
                                        MouseArea {
                                            id: fgMA; anchors.fill: parent; hoverEnabled: true
                                            cursorShape: Qt.PointingHandCursor
                                            onClicked: {
                                                StartMenuState.forgetNetwork(netDelegate.modelData.ssid)
                                                // netPasswordSSID cleared inside forgetNetwork()
                                            }
                                        }
                                    }
                                }
                            }

                            // ── Credential entry (secure / enterprise networks) ────────
                            Column {
                                visible: netDelegate._showPass; width: parent.width; spacing: 4

                                // Identity (username) row — shown only for 802-1X enterprise APs
                                Row {
                                    visible: !!netDelegate.modelData.enterprise
                                    width: parent.width; spacing: 4
                                    Rectangle {
                                        width: parent.width - 34 - 4; height: 30; radius: 8
                                        color: Qt.rgba(Theme.cSurfHi.r, Theme.cSurfHi.g, Theme.cSurfHi.b, 0.7)
                                        border.width: 1; border.color: Qt.rgba(Theme.cOutVar.r, Theme.cOutVar.g, Theme.cOutVar.b, 0.5)
                                        RowLayout { anchors.fill: parent; anchors.leftMargin: 8; anchors.rightMargin: 8; spacing: 4
                                            Text { text: "󰀄"; font.pixelSize: 12; font.family: Config.fontFamily; color: Theme.cOnSurfVar; Layout.alignment: Qt.AlignVCenter }
                                            TextInput {
                                                id: idIn; Layout.fillWidth: true
                                                color: Theme.cOnSurf; font.pixelSize: 11
                                                text: StartMenuState.netIdentityText
                                                onTextChanged: StartMenuState.netIdentityText = text
                                            }
                                            Text {
                                                text: "Username / Identity"
                                                color: Qt.rgba(Theme.cOnSurfVar.r, Theme.cOnSurfVar.g, Theme.cOnSurfVar.b, 0.5)
                                                font.pixelSize: 11; font.italic: true
                                                Layout.alignment: Qt.AlignVCenter
                                                visible: idIn.text === "" && !idIn.activeFocus
                                            }
                                        }
                                    }
                                    Rectangle { width: 34; height: 30; color: "transparent" }
                                }

                                // Password row (all secure networks)
                                Row {
                                    width: parent.width; spacing: 4
                                    Rectangle {
                                        width: parent.width - 34 - 4; height: 30; radius: 8
                                        color: Qt.rgba(Theme.cSurfHi.r, Theme.cSurfHi.g, Theme.cSurfHi.b, 0.7)
                                        border.width: 1; border.color: Qt.rgba(Theme.cOutVar.r, Theme.cOutVar.g, Theme.cOutVar.b, 0.5)
                                        RowLayout { anchors.fill: parent; anchors.leftMargin: 8; anchors.rightMargin: 8; spacing: 4
                                            TextInput {
                                                id: pwIn; Layout.fillWidth: true
                                                echoMode: StartMenuState.netPasswordVisible ? TextInput.Normal : TextInput.Password
                                                color: Theme.cOnSurf; font.pixelSize: 11
                                                // Bind to State so typed text survives networkList refreshes.
                                                text: StartMenuState.netPasswordText
                                                onTextChanged: StartMenuState.netPasswordText = text
                                                onAccepted: {
                                                    StartMenuState.connectNetwork(netDelegate.modelData.ssid, text,
                                                        netDelegate.modelData.enterprise ? StartMenuState.netIdentityText : "")
                                                    StartMenuState.netPasswordSSID = ""
                                                }
                                            }
                                            Text {
                                                text: pwIn.text === "" ? "Password" : ""
                                                color: Qt.rgba(Theme.cOnSurfVar.r, Theme.cOnSurfVar.g, Theme.cOnSurfVar.b, 0.5)
                                                font.pixelSize: 11; font.italic: true
                                                Layout.alignment: Qt.AlignVCenter
                                                visible: pwIn.text === "" && !pwIn.activeFocus
                                            }
                                            Text {
                                                text: StartMenuState.netPasswordVisible ? "󰈉" : "󰈈"
                                                font.pixelSize: 12; font.family: Config.fontFamily; color: Theme.cOnSurfVar
                                                MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor
                                                    onClicked: StartMenuState.netPasswordVisible = !StartMenuState.netPasswordVisible }
                                            }
                                        }
                                    }
                                    Rectangle {
                                        width: 30; height: 30; radius: 8; color: Theme.cPrimary
                                        Text { anchors.centerIn: parent; text: "󰌑"; font.pixelSize: 12; font.family: Config.fontFamily; color: Theme.cOnPrim }
                                        MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: {
                                            StartMenuState.connectNetwork(netDelegate.modelData.ssid, StartMenuState.netPasswordText,
                                                netDelegate.modelData.enterprise ? StartMenuState.netIdentityText : "")
                                            StartMenuState.netPasswordSSID = ""
                                        }}
                                    }
                                }
                            }
                        }
                    }

                    Text {
                        visible: StartMenuState.networkList.length === 0 && !StartMenuState.netScanProcRunning
                        text: "No networks found"; color: Theme.cOnSurfVar; font.pixelSize: 11; font.italic: true; leftPadding: 12
                    }
                    } // netListCol
                    } // netListFlick
                }

                // Bluetooth panel (expanded)
                Item {
                    id: btSectionWrap
                    Layout.fillWidth: true
                    clip: true
                    readonly property real _rowH: 36
                    readonly property int  _maxRows: (StartMenuState.networkExpanded && StartMenuState.btExpanded) ? 3 : 6
                    readonly property real _maxHeight: _rowH * _maxRows
                    readonly property real _btListH: (StartMenuState.btPowered && StartMenuState.btDevices.length > 0)
                        ? Math.min(btListCol.implicitHeight, _maxHeight)
                        : (StartMenuState.btPowered ? 0 : 26)
                    readonly property real _targetH: StartMenuState.btExpanded ? (btToolbar.implicitHeight + 4 + _btListH) : 0
                    property real _animH: 0
                    Binding on _animH { value: btSectionWrap._targetH }
                    Behavior on _animH { enabled: !startMenuPanel._fused; NumberAnimation { duration: 220; easing.type: Easing.OutCubic } }
                    implicitHeight: _animH
                    Layout.preferredHeight: _animH
                    height: _animH
                    visible: _animH > 0.5 || StartMenuState.btExpanded
                    opacity: Math.min(1.0, _targetH > 0 ? (_animH / _targetH) : 0.0)

                    Column {
                        id: btCol
                        anchors.top: parent.top
                        anchors.left: parent.left
                        anchors.right: parent.right
                        spacing: 2

                        // Toolbar: Discoverable + Scan + Receive
                        Row {
                            id: btToolbar
                            width: parent.width; spacing: 6
                            Rectangle {
                                height: 26; radius: 8; width: 96
                                color: StartMenuState.btDiscoverable
                                    ? Qt.rgba(Theme.cOnSecondary.r, Theme.cOnSecondary.g, Theme.cOnSecondary.b, 0.2)
                                    : Qt.rgba(Theme.cOnSecondary.r, Theme.cOnSecondary.g, Theme.cOnSecondary.b, 0.6)
                                border.width: 1; border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.45)
                                Behavior on color { ColorAnimation { duration: 120 } }
                                RowLayout { anchors.centerIn: parent; spacing: 4
                                    Text { text: "󰂯"; font.pixelSize: 11; font.family: Config.fontFamily
                                        color: StartMenuState.btDiscoverable ? Theme.cPrimary : Theme.cOnSurf }
                                    Text { text: StartMenuState.btDiscoverable ? "Visible" : "Hidden"; font.pixelSize: 9; color: Config.wsPersistentColor }
                                }
                                MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor
                                    onClicked: StartMenuState.btPowered ? StartMenuState.toggleBtDiscoverable() : StartMenuState.toggleBtPower() }
                            }
                            Rectangle {
                                height: 26; radius: 8; width: 82
                                color: StartMenuState.btScanning
                                    ? Qt.rgba(Theme.cOnSecondary.r, Theme.cOnSecondary.g, Theme.cOnSecondary.b, 0.20)
                                    : Qt.rgba(Theme.cOnSecondary.r, Theme.cOnSecondary.g, Theme.cOnSecondary.b, 0.6)
                                border.width: 1; border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.45)
                                Behavior on color { ColorAnimation { duration: 120 } }
                                RowLayout { anchors.centerIn: parent; spacing: 4
                                    Text {
                                        text: "󰑪"; font.pixelSize: 11; font.family: Config.fontFamily
                                        color: StartMenuState.btScanning ? Theme.cPrimary : Theme.cOnSurf
                                        RotationAnimator on rotation { from: 0; to: 360; duration: 1000; loops: Animation.Infinite
                                            running: StartMenuState.btScanning }
                                    }
                                    Text { text: StartMenuState.btScanning ? "Scanning…" : "Scan"; font.pixelSize: 10; color: Config.wsPersistentColor }
                                }
                                MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor
                                    onClicked: StartMenuState.btPowered ? StartMenuState.toggleBtScan() : StartMenuState.toggleBtPower() }
                            }
                            Rectangle {
                                height: 26; radius: 8; width: 110
                                color: NotificationsState.btReceiving
                                    ? Qt.rgba(Theme.cOnSecondary.r, Theme.cOnSecondary.g, Theme.cOnSecondary.b, 0.20)
                                    : Qt.rgba(Theme.cOnSecondary.r, Theme.cOnSecondary.g, Theme.cOnSecondary.b, 0.6)
                                border.width: 1; border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.45)
                                Behavior on color { ColorAnimation { duration: 120 } }
                                RowLayout { anchors.centerIn: parent; spacing: 4
                                    Text { text: "󰶫"; font.pixelSize: 11; font.family: Config.fontFamily
                                        color: NotificationsState.btReceiving ? Theme.cPrimary : Theme.cOnSurf }
                                    Text { text: NotificationsState.btReceiving ? "Receiving…" : "Receive Files"
                                        font.pixelSize: 10; color: Config.wsPersistentColor }
                                }
                                MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor
                                    onClicked: NotificationsState.btToggleReceive() }
                            }
                        }

                        Text {
                            visible: !StartMenuState.btPowered
                            text: "Bluetooth is off"; color: Theme.cOnSurfVar; font.pixelSize: 11; font.italic: true; leftPadding: 4; topPadding: 4
                        }

                        // Device list — caps at 3 rows when both net & BT are expanded, 6 rows when alone
                        Item {
                            id: btListWrap
                            visible: StartMenuState.btPowered && StartMenuState.btDevices.length > 0
                            width: parent.width
                            height: Math.min(btListCol.implicitHeight, btSectionWrap._maxHeight)
                            clip: true

                            Flickable {
                                id: btListFlick
                                anchors.fill: parent
                                contentWidth: width
                                contentHeight: btListCol.implicitHeight
                                clip: true
                                boundsBehavior: Flickable.StopAtBounds
                                ScrollBar.vertical: ScrollBar {
                                    policy: (StartMenuState.btDevices && StartMenuState.btDevices.length > btSectionWrap._maxRows) ? ScrollBar.AsNeeded : ScrollBar.AlwaysOff
                                    visible: (StartMenuState.btDevices && StartMenuState.btDevices.length > btSectionWrap._maxRows) && size < 1.0
                                    contentItem: Rectangle {
                                        implicitWidth: 3
                                        color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.15)
                                        radius: 2
                                    }
                                    background: Rectangle { color: "transparent" }
                                }

                                Column {
                                    id: btListCol
                                    width: btListFlick.width; spacing: 2

                                Repeater {
                                    model: StartMenuState.btDevices
                                    delegate: Column {
                                        id: btDelegate
                                        required property var modelData
                                        required property int index
                                        width: parent.width; spacing: 2

                                        Rectangle {
                                            id: btDevRow
                                            width: parent.width; height: 34; radius: 8
                                            color: bth.containsMouse
                                                ? Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.10)
                                                : Qt.rgba(Theme.cSurfHi.r, Theme.cSurfHi.g, Theme.cSurfHi.b, 0.5)
                                            Behavior on color { ColorAnimation { duration: 100 } }
                                            border.width: btDelegate.modelData.connected ? 1 : 0
                                            border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.5)

                                            RowLayout { anchors.fill: parent; anchors.leftMargin: 8; anchors.rightMargin: 8; spacing: 6
                                                Text {
                                                    font.pixelSize: 13; font.family: Config.fontFamily
                                                    color: btDelegate.modelData.connected ? Theme.cWc4 : Theme.cOnSurfVar
                                                    text: {
                                                        const ic = (btDelegate.modelData.icon || "").toLowerCase()
                                                        if (ic === "audio-headset" || ic === "audio-headphones" || ic === "audio-headset-gateway") return "󰋎"
                                                        if (ic === "audio-card" || ic.includes("speaker")) return "󰓃"
                                                        if (ic === "input-keyboard") return "󰌌"
                                                        if (ic === "input-mouse") return "󰍽"
                                                        if (ic === "input-gaming") return "󰊗"
                                                        if (ic === "phone") return "󰏲"
                                                        if (ic === "computer") return "󰇄"
                                                        if (ic.includes("watch") || ic.includes("wearable")) return "󰓹"
                                                        if (ic === "printer") return "󰐪"
                                                        if (ic === "camera-photo") return "󰄀"
                                                        if (ic === "camera-video") return "󰕧"
                                                        if (ic === "modem" || ic === "network-wireless") return "󰤨"
                                                        return "󰂯"
                                                    }
                                                }
                                                Text { Layout.fillWidth: true; text: btDelegate.modelData.name
                                                    color: Theme.cOnSurf; font.pixelSize: 11; elide: Text.ElideRight }
                                                Text { text: "󰒖"; font.pixelSize: 11; font.family: Config.fontFamily; color: Theme.cPrimary
                                                    visible: StartMenuState.btConnecting === btDelegate.modelData.mac
                                                    RotationAnimator on rotation { from: 0; to: 360; duration: 800; loops: Animation.Infinite
                                                        running: StartMenuState.btConnecting === btDelegate.modelData.mac } }
                                                Text { text: "󰄬"; font.pixelSize: 12; font.family: Config.fontFamily; color: Theme.cPrimary
                                                    visible: StartMenuState.btConnectedMac === btDelegate.modelData.mac
                                                    opacity: StartMenuState.btConnectedMac === btDelegate.modelData.mac ? 1.0 : 0.0
                                                    Behavior on opacity { NumberAnimation { duration: 400 } } }
                                                Text {
                                                    text: StartMenuState.btExpandedMac === btDelegate.modelData.mac ? "󰅀" : "󰅂"
                                                    font.pixelSize: 11; font.family: Config.fontFamily; color: Theme.cOnSurfVar
                                                    MouseArea { anchors.fill: parent; anchors.margins: -6; cursorShape: Qt.PointingHandCursor
                                                        onClicked: function(e) {
                                                            e.accepted = true
                                                            const m = btDelegate.modelData.mac
                                                            if (StartMenuState.btExpandedMac === m) StartMenuState.btExpandedMac = ""
                                                            else { StartMenuState.btExpandedMac = m; StartMenuState.btQueryProfile(m) }
                                                        }
                                                    }
                                                }
                                            }
                                            MouseArea { id: bth; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; z: -1
                                                onClicked: {
                                                    if (StartMenuState.btConnecting !== "") return
                                                    if (btDelegate.modelData.connected) StartMenuState.btDisconnect(btDelegate.modelData.mac)
                                                    else StartMenuState.btConnect(btDelegate.modelData.mac)
                                                }
                                            }
                                        }

                                        // Options panel
                                        Rectangle {
                                            visible: StartMenuState.btExpandedMac === btDelegate.modelData.mac
                                            width: parent.width
                                            height: visible ? optCol.implicitHeight + 12 : 0
                                            radius: 8
                                            color: Qt.rgba(Theme.cSurfHi.r, Theme.cSurfHi.g, Theme.cSurfHi.b, 0.35)
                                            border.width: 1; border.color: Qt.rgba(Theme.cOutVar.r, Theme.cOutVar.g, Theme.cOutVar.b, 0.3)
                                            clip: true

                                            Column {
                                                id: optCol
                                                anchors { left: parent.left; right: parent.right; top: parent.top; margins: 6 }
                                                spacing: 6

                                                RowLayout {
                                                    width: parent.width; spacing: 4
                                                    visible: StartMenuState.btHasAudioCard[btDelegate.modelData.mac] === true
                                                    Text { text: "Profile:"; font.pixelSize: 10; color: Theme.cOnSurfVar; Layout.preferredWidth: 40 }
                                                    ProfilePill { pLabel: "A2DP";    pProfile: "a2dp-sink";        pMac: btDelegate.modelData.mac }
                                                    ProfilePill { pLabel: "HSP/HFP"; pProfile: "headset-head-unit"; pMac: btDelegate.modelData.mac }
                                                    ProfilePill { pLabel: "Off";     pProfile: "off";               pMac: btDelegate.modelData.mac }
                                                    Item { Layout.fillWidth: true }
                                                }

                                                RowLayout {
                                                    width: parent.width; spacing: 4
                                                    Rectangle {
                                                        height: 22; radius: 99; implicitWidth: sdLbl.implicitWidth + 20
                                                        visible: btDelegate.modelData.connected &&
                                                                 StartMenuState.btHasAudioCard[btDelegate.modelData.mac] === true
                                                        color: sdh.containsMouse ? Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.22)
                                                            : Qt.rgba(Theme.cSurfHi.r, Theme.cSurfHi.g, Theme.cSurfHi.b, 0.8)
                                                        border.width: 1; border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.50)
                                                        Behavior on color { ColorAnimation { duration: 100 } }
                                                        RowLayout { id: sdLbl; anchors.centerIn: parent; spacing: 4
                                                            Text { text: "󰓃"; font.pixelSize: 11; font.family: Config.fontFamily; color: Theme.cPrimary }
                                                            Text { text: "Default Output"; font.pixelSize: 10; color: Theme.cOnSurf }
                                                        }
                                                        MouseArea { id: sdh; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                                                            onClicked: StartMenuState.btSetDefaultSink(btDelegate.modelData.mac) }
                                                    }
                                                    Rectangle {
                                                        id: trustRect; height: 22; radius: 99; implicitWidth: trLbl.implicitWidth + 20
                                                        property bool _isTrusted: StartMenuState.btIsTrusted(btDelegate.modelData.mac)
                                                        visible: {
                                                            const ic = (btDelegate.modelData.icon || "").toLowerCase()
                                                            return ic === "phone" || ic === "computer" || ic === "printer" ||
                                                                   ic.includes("watch") || ic.includes("wearable")
                                                        }
                                                        color: trh.containsMouse
                                                            ? (trustRect._isTrusted ? Qt.rgba(Theme.cErr.r, Theme.cErr.g, Theme.cErr.b, 0.18)
                                                                : Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.20))
                                                            : Qt.rgba(Theme.cSurfHi.r, Theme.cSurfHi.g, Theme.cSurfHi.b, 0.8)
                                                        border.width: 1
                                                        border.color: trustRect._isTrusted
                                                            ? Qt.rgba(Theme.cErr.r, Theme.cErr.g, Theme.cErr.b, 0.5)
                                                            : Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.45)
                                                        Behavior on color { ColorAnimation { duration: 100 } }
                                                        RowLayout { id: trLbl; anchors.centerIn: parent; spacing: 4
                                                            Text {
                                                                text: trustRect._isTrusted ? "󱈘" : "󱖡" //󰒃 󰒄
                                                                font.pixelSize: 11; font.family: Config.fontFamily
                                                                color: trustRect._isTrusted ? Theme.cErr : Theme.cPrimary
                                                            }
                                                            //Text { text: trustRect._isTrusted ? "Untrust" : "Trust"
                                                                //font.pixelSize: 10; color: trustRect._isTrusted ? Theme.cErr : Theme.cOnSurf }
                                                        }
                                                        MouseArea { id: trh; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                                                            onClicked: StartMenuState.btSetTrust(btDelegate.modelData.mac, !trustRect._isTrusted) }
                                                    }
                                                    Rectangle {
                                                        height: 22; radius: 99; implicitWidth: sfLbl.implicitWidth + 20
                                                        visible: {
                                                            const ic = (btDelegate.modelData.icon || "").toLowerCase()
                                                            return ic === "phone" || ic === "computer" || ic === "printer" ||
                                                                   ic.includes("watch") || ic.includes("wearable")
                                                        }
                                                        color: sfh.containsMouse ? Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.20)
                                                            : Qt.rgba(Theme.cSurfHi.r, Theme.cSurfHi.g, Theme.cSurfHi.b, 0.8)
                                                        border.width: 1; border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.45)
                                                        Behavior on color { ColorAnimation { duration: 100 } }
                                                        RowLayout { id: sfLbl; anchors.centerIn: parent; spacing: 4
                                                            Text { text: "󰏢"; font.pixelSize: 11; font.family: Config.fontFamily; color: Theme.cOnSurfVar }
                                                            //Text { text: "Send File"; font.pixelSize: 10; color: Theme.cOnSurfVar }
                                                        }
                                                        MouseArea { id: sfh; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                                                            onClicked: StartMenuState.btSendFile(btDelegate.modelData.mac) }
                                                    }
                                                    Item { Layout.fillWidth: true }
                                                    Rectangle {
                                                        height: 22; radius: 99; implicitWidth: rpLbl.implicitWidth + 20
                                                        color: rph.containsMouse ? Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.22)
                                                            : Qt.rgba(Theme.cSurfHi.r, Theme.cSurfHi.g, Theme.cSurfHi.b, 0.8)
                                                        border.width: 1; border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.45)
                                                        Behavior on color { ColorAnimation { duration: 100 } }
                                                        RowLayout { id: rpLbl; anchors.centerIn: parent; spacing: 4
                                                            Text { text: "󰑓"; font.pixelSize: 11; font.family: Config.fontFamily; color: Theme.cOnSurfVar }
                                                            Text { text: "Fix"; font.pixelSize: 10; color: Theme.cOnSurfVar }
                                                        }
                                                        MouseArea { id: rph; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                                                            onClicked: StartMenuState.btRepair(btDelegate.modelData.mac) }
                                                    }
                                                    Rectangle {
                                                        height: 22; radius: 99; implicitWidth: fgLbl.implicitWidth + 20
                                                        color: fgh.containsMouse ? Qt.rgba(Theme.cErr.r, Theme.cErr.g, Theme.cErr.b, 0.18)
                                                            : Qt.rgba(Theme.cSurfHi.r, Theme.cSurfHi.g, Theme.cSurfHi.b, 0.8)
                                                        border.width: 1; border.color: Qt.rgba(Theme.cErr.r, Theme.cErr.g, Theme.cErr.b, 0.45)
                                                        Behavior on color { ColorAnimation { duration: 100 } }
                                                        RowLayout { id: fgLbl; anchors.centerIn: parent; spacing: 4
                                                            Text { text: "󰆴"; font.pixelSize: 11; font.family: Config.fontFamily; color: Theme.cErr; opacity: 0.8 }
                                                            //Text { text: "Forget"; font.pixelSize: 10; color: Theme.cErr; opacity: 0.8 }
                                                        }
                                                        MouseArea { id: fgh; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                                                            onClicked: StartMenuState.btForget(btDelegate.modelData.mac) }
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }

                    Text {
                        visible: StartMenuState.btPowered && StartMenuState.btDevices.length === 0
                        text: "No paired devices — use Scan to discover"; color: Theme.cOnSurfVar
                        font.pixelSize: 11; font.italic: true; leftPadding: 4; topPadding: 4
                    }
                }
            }
            }

            Rectangle { Layout.fillWidth: true; height: 1; color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.16) }

            // ── Power / actions pill ──────────────────────────────────
            Rectangle {
                Layout.alignment: Qt.AlignHCenter
                implicitWidth: pwrRow.implicitWidth + 12
                implicitHeight: 52
                radius: 99
                color: Qt.rgba(Theme.cSurfaceTint.r, Theme.cSurfaceTint.g, Theme.cSurfaceTint.b, 0.75)
                border.width: 1
                border.color: Theme.cScrim
                Row {
                    id: pwrRow
                    anchors.centerIn: parent
                    spacing: 4
                    Repeater {
                        model: [
                            { i: "󰳌", c: Theme.cWc13, cmd: Quickshell.env("HOME") + "/.config/hypr/scripts/power.sh lock",    show: true,     isLogout: false },
                            { i: "󰒲", c: Theme.cSurfaceTint, cmd: Quickshell.env("HOME") + "/.config/hypr/scripts/power.sh suspend", show: true,     isLogout: false },
                            { i: "󰈉", c: Theme.cWc11, cmd: Quickshell.env("HOME") + "/.config/hypr/scripts/power.sh hibernate", show: StartMenuState.hibernateAvailable, isLogout: false },
                            { i: "󰑙", c: Theme.cWc11, cmd: Quickshell.env("HOME") + "/.config/hypr/scripts/power.sh reboot",  show: true,     isLogout: false },
                            { i: "󰐥", c: Theme.cSurfaceTint, cmd: Quickshell.env("HOME") + "/.config/hypr/scripts/power.sh shutdown",show: true,     isLogout: false },
                            { i: "󰗼", c: Theme.cWc13, cmd: "",                                                                 show: true,     isLogout: true }
                        ].filter(item => item.show)
                        delegate: Item {
                            required property var modelData
                            width: 44; height: 44
                            Rectangle {
                                anchors.fill: parent; anchors.topMargin: 2; anchors.bottomMargin: 2
                                radius: 99
                                color: ph.containsMouse
                                    ? Theme.cOnSecondary
                                    : Qt.rgba(Theme.cOnSecondary.r, Theme.cOnSecondary.g, Theme.cOnSecondary.b, 0.90)
                                border.width: 1
                                border.color: ph.containsMouse
                                    ? Qt.rgba(modelData.c.r, modelData.c.g, modelData.c.b, 0.65)
                                    : "transparent"
                                Behavior on color { ColorAnimation { duration: 130 } }
                                Behavior on border.color { ColorAnimation { duration: 130 } }
                            }
                            Text {
                                anchors.centerIn: parent
                                text: modelData.i
                                font.family: "Symbols Nerd Font Mono"
                                font.pixelSize: 18
                                color: modelData.c
                            }
                            MouseArea {
                                id: ph
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: {
                                    StartMenuState.menuVisible = false
                                    if (modelData.isLogout) {
                                        StartMenuState.logout()
                                    } else {
                                        StartMenuState.runPowerCmd(modelData.cmd)
                                    }
                                }
                            }
                        }
                    }
                }
            }

            Item { height: 4 }
        }
    }

    // ── ProfilePill component ─────────────────────────────────────────────────
    component ProfilePill: Rectangle {
        id: pill
        required property string pLabel
        required property string pProfile
        required property string pMac
        property bool isActive: (StartMenuState.btActiveProfile[pMac] || "").indexOf(pProfile) >= 0
        height: 24; radius: 99; width: pillLbl.implicitWidth + 20
        color: isActive ? Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.25)
            : Qt.rgba(Theme.cSurfHi.r, Theme.cSurfHi.g, Theme.cSurfHi.b, 0.8)
        border.width: 1
        border.color: isActive ? Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.7)
            : Qt.rgba(Theme.cOutVar.r, Theme.cOutVar.g, Theme.cOutVar.b, 0.4)
        Behavior on color { ColorAnimation { duration: 100 } }
        Text { id: pillLbl; anchors.centerIn: parent; text: pill.pLabel; font.pixelSize: 10
            color: pill.isActive ? Theme.cPrimary : Theme.cOnSurfVar }
        MouseArea { anchors.fill: parent; anchors.margins: -1; cursorShape: Qt.PointingHandCursor
            onClicked: StartMenuState.btSetProfile(pill.pMac, pill.pProfile) }
    }

    // ── SliderBg component ────────────────────────────────────────────────────
    component SliderBg: Item {
        id: sl
        property real value: 0.0
        // Range and granularity, in the same 0..1 units as `value`. Defaults are the whole
        // track in 2% wheel steps; an instance may raise the floor (backlight) or coarsen it.
        property real from: 0.0
        property real to:   1.0
        property real step: 0.0
        property color gradA: Theme.cInversePrimary
        property color gradB: Theme.cOnSecondary
        property color track: Theme.scrim
        property color accent: Theme.cOnSecondary
        signal moved(real v)

        function bound(v) {
            const x = Math.max(sl.from, Math.min(sl.to, v))
            return sl.step > 0 ? sl.from + Math.round((x - sl.from) / sl.step) * sl.step : x
        }

        readonly property int trackH: 14
        readonly property int pad:    3
        readonly property int innerH: trackH - pad * 2

        Item {
            y: (parent.height - sl.trackH) / 2; width: parent.width; height: sl.trackH
            Rectangle {
                anchors.fill: parent; radius: sl.trackH / 2
                color: Qt.rgba(sl.track.r, sl.track.g, sl.track.b, 0.4)
                border.width: 1; border.color: Qt.rgba(sl.accent.r, sl.accent.g, sl.accent.b, 1.0)
            }
            Item {
                x: sl.pad; y: sl.pad
                width: Math.max(0, (parent.width - sl.pad * 2) * sl.value); height: sl.innerH; clip: true
                Rectangle {
                    width: parent.parent.width - sl.pad * 2; height: sl.innerH; radius: sl.innerH / 2
                    gradient: Gradient { orientation: Gradient.Horizontal
                        GradientStop { position: 0.0; color: sl.gradA }
                        GradientStop { position: 1.0; color: sl.gradB }
                    }
                }
            }
            Text {
                text: "󰟃\u2009"; font.family: "Symbols Nerd Font Mono"; font.pixelSize: sl.innerH + 5
                color: Theme.cPrimary; style: Text.Outline; styleColor: Qt.rgba(0, 0, 0, 0.25)
                x: { const tw = parent.width - sl.pad * 2; const cx = sl.pad + tw * sl.value - implicitWidth / 2
                     return Math.max(sl.pad - implicitWidth/2 + 1, Math.min(parent.width - sl.pad - implicitWidth/2 - 1, cx)) }
                y: (sl.trackH - implicitHeight) / 1.25
            }
        }
        MouseArea {
            anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; preventStealing: true
            onPressed:         function(m) { const v = sl.bound(m.x/width); sl.value = v; sl.moved(v) }
            onPositionChanged: function(m) { if (pressed) { const v = sl.bound(m.x/width); sl.value = v; sl.moved(v) } }
            onWheel:           function(e) { const s = sl.step > 0 ? sl.step : 0.02; const v = sl.bound(sl.value + (e.angleDelta.y > 0 ? s : -s)); sl.value = v; sl.moved(v) }
        }
    }
}
