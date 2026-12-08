import QtQuick
import Quickshell
import Quickshell.Wayland
import Quickshell.Services.SystemTray

PanelWindow {
    id: win
    color: "transparent"
    // ── Deferred-destroy animation pattern ──────────────────────────────
    property bool _stateVisible: SysTrayPopupState.visible
    Timer { id: _stExitDelay; interval: 220; repeat: false }
    visible: _stateVisible || _stExitDelay.running
    on_StateVisibleChanged: { if (!_stateVisible) _stExitDelay.restart() }

    WlrLayershell.namespace: "quickshell:systraypopup"

    readonly property bool _barAtBottom:  Config.barPosition === "bottom"
    readonly property real _barGap: Config.barMode === "fixed"
        ? (Config.shellArmThickness + Config.moduleHeight + Config.barPad + 4)
        : ((Config.barMode === "shell" ? (Config.shellArmThickness + Config.outerMarginTop) : Config.outerMarginTop) + Config.barHeight + 4)
    readonly property real _barGapBot: Config.barMode === "fixed"
        ? (Config.shellArmThickness + Config.moduleHeight + Config.barPad + 4)
        : ((Config.barMode === "shell" ? (Config.shellArmThickness + Config.outerMarginBottom) : Config.outerMarginBottom) + Config.barHeight + 4)
    readonly property real _panelMargin: (Config.barMode === "shell" || Config.barMode === "fixed") ? Config.popupSideMargin + 5 : Config.popupSideMargin * 2

    // StartMenu-style backdrop: full width, single bar-edge anchor, tall enough
    // to reach the far screen edge so the z:-1 backdrop catches a click anywhere.
    // A single vertical anchor (not top+bottom) keeps the surface a constant
    // height so it never stretches when the bar position toggles — the earlier
    // double-anchor left the pill detached (position/border lost) after a
    // top→bottom→top toggle. The pill is pinned to its bar-side corner below.
    anchors { top: !_barAtBottom; bottom: _barAtBottom; left: true; right: true }
    margins {
        top:    _barAtBottom ? 0 : _barGap
        bottom: _barAtBottom ? _barGapBot : 0
    }
    readonly property real _rightOff: _barAtBottom ? _panelMargin + 146 : _panelMargin + 138
    readonly property real _winW: win.width > 0 ? win.width : (screen ? screen.width : 1920)
    readonly property real _calcLeft: SysTrayPopupState.anchorX > 0
        ? Math.max(8, Math.min((_winW - SysTrayPopupState.anchorX) - (popupRect.implicitWidth / 2), _winW - popupRect.implicitWidth - 8))
        : Math.max(8, _winW - popupRect.implicitWidth - _rightOff)
    // _pad drives symmetric padding on all sides, sourced from bar's outerMarginTop
    readonly property real _pad: Config.outerMarginTop
    // Minimum slot = 24px icon + pad on both sides so pill never collapses when empty
    readonly property real _minSlot: 28 + _pad * 2

    implicitHeight: (screen ? screen.height : 1080)
    implicitWidth:  popupRect.implicitWidth
    exclusionMode: ExclusionMode.Ignore

    // Full-surface dismiss — window is transparent so this is invisible
    MouseArea {
        anchors.fill: parent
        z: -1
        onClicked: SysTrayPopupState.close()
    }

    Rectangle {
        id: popupRect
        x: win._calcLeft
        y: win._barAtBottom ? (parent.height - height) : 0
        width:  implicitWidth
        height: implicitHeight

        implicitHeight: win._minSlot
        implicitWidth:  Math.max(win._minSlot, trayRow.implicitWidth + win._pad * 2)

        radius: implicitHeight / 2
        color: Config.barRectBgStyle === "gradient" ? "transparent" : Theme.blurBackground
        border.width: Config.barBorderWidth
        border.color: Qt.rgba(Config.barBorderColor.r, Config.barBorderColor.g,
                      Config.barBorderColor.b, Config.barBorderAlpha)

        Rectangle {
            anchors { fill: parent; margins: parent.border.width }
            radius: parent.radius
            visible: Config.barRectBgStyle === "gradient"
            z: -1
            gradient: Gradient {
                orientation: Gradient.Vertical
                GradientStop { position: 0.0; color: Theme.cScrim }
                GradientStop { position: 0.5; color: Theme.cInversePrimary }
                GradientStop { position: 1.0; color: Theme.cScrim }
            }
        }

        // Animate in/out with opacity + scale
        opacity: win._stateVisible ? 1.0 : 0.0
        scale:   win._stateVisible ? 1.0 : 0.92
        transformOrigin: win._barAtBottom ? Item.Bottom : Item.Top
        Behavior on opacity { NumberAnimation { duration: 200; easing.type: Easing.OutCubic } }
        Behavior on scale   { NumberAnimation { duration: 200; easing.type: Easing.OutCubic } }
        Row {
            id: trayRow
            anchors.centerIn: parent
            spacing: Config.trayItemSpacing

            Repeater {
                model: SystemTray.items

                delegate: Item {
                    id: slot
                    required property SystemTrayItem modelData
                    required property int index

                    width:  Config.trayIconSz
                    height: Config.trayIconSz

                    readonly property string _src: {
                        const ic = slot.modelData.icon || ""
                        if (!ic) return ""
                        if (ic.startsWith("image://") || ic.startsWith("file://")) return ic
                        if (ic.startsWith("/")) return "file://" + ic
                        return ""
                    }

                    Image {
                        anchors.centerIn: parent
                        source:   slot._src
                        width:    24
                        height:   24
                        smooth:   true
                        mipmap:   true
                        fillMode: Image.PreserveAspectFit
                        opacity:  status === Image.Ready ? 1.0 : 0.0
                        Behavior on opacity { NumberAnimation { duration: 150 } }
                    }

                    opacity: slotMouse.containsMouse ? 0.6 : 1.0
                    Behavior on opacity { NumberAnimation { duration: 80 } }

                    QsMenuAnchor {
                        id: menuAnchor
                        menu: slot.modelData.menu
                        anchor.window: win

                        readonly property real _slotSurfaceX:
                            popupRect.x + slot.mapToItem(popupRect, 0, 0).x
                        readonly property rect _anchorRect: Qt.rect(
                            _slotSurfaceX,
                            win._barAtBottom
                                ? popupRect.y + 3
                                : popupRect.y + popupRect.implicitHeight + 3,
                            slot.width,
                            win._barAtBottom
                                ? win.implicitHeight - popupRect.y - 3
                                : 1
                        )
                        anchor.rect: _anchorRect
                    }

                    MouseArea {
                        id: slotMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        acceptedButtons: Qt.LeftButton | Qt.RightButton | Qt.MiddleButton
                        cursorShape: Qt.PointingHandCursor

                        onClicked: function(mouse) {
                            if (mouse.button === Qt.RightButton && slot.modelData.hasMenu) {
                                menuAnchor.open()
                            } else if (mouse.button === Qt.MiddleButton) {
                                slot.modelData.secondaryActivate()
                            } else {
                                slot.modelData.activate()
                            }
                        }
                    }
                }
            }
        }
    }
}
