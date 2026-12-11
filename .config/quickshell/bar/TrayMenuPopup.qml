import QtQuick
import Quickshell
import Quickshell.Wayland
import Quickshell.DBusMenu

// Styled tray context menu popup.
// Appears as a layer-shell Overlay strip just below the top bar.
// Content is positioned at TrayMenuState.anchorX horizontally.
PanelWindow {
    id: win
    color: "transparent"
    // Driven entirely by TrayMenuState.open()/close(); instantiated on demand
    // by a Loader in shell.qml keyed to the same flag.
    visible: TrayMenuState.visible

    // ── QsMenuOpener: provides .children (UntypedObjectModel of QsMenuEntry) ───
    QsMenuOpener {
        id: menuOpener
        menu: TrayMenuState.menu
    }

    // ── Sub-menu opener: bound to whichever hasChildren entry is hovered ─────
    QsMenuOpener {
        id: subMenuOpener
        menu: null   // set dynamically when a hasChildren row is hovered
    }

    // ── Layer shell config — mirrors StartMenuPopup positioning ───────────
    // Anchored to top/bottom based on bar position, right edge tracking bar
    // side margin. Adjust x by +/- pixels after to align under the tray icon.
    readonly property bool  _barAtBottom: Config.barPosition === "bottom"
    readonly property real  _panelMargin: Config.outerMarginSide * 2
    readonly property real  _trayH: 28 + Config.outerMarginTop * 2
    property real _barGap:    (Config.barMode === "shell" ? (Config.shellArmThickness + Config.outerMarginTop + Config.barHeight) : Config.barMode === "fixed" ? (Config.shellArmThickness + Config.moduleHeight + Config.barPad) : (Config.outerMarginTop + Config.barHeight)) + 2 + _trayH
    property real _barGapBot: (Config.barMode === "shell" ? (Config.shellArmThickness + Config.outerMarginBottom + Config.barHeight) : Config.barMode === "fixed" ? (Config.shellArmThickness + Config.moduleHeight + Config.barPad) : (Config.outerMarginBottom + Config.barHeight)) + 2 + _trayH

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

    exclusionMode: ExclusionMode.Ignore

    // Full-screen-height surface (mirrors SysTrayPopup) so a submenu anchored
    // lower down never spills past the surface's input region. The old
    // max(main,sub)+8 sizing ignored the submenu's _subAnchorY offset, so the
    // lower rows of a leftward submenu (easyeffects presets, etc.) rendered
    // outside the surface: hover reached the top rows but button presses on
    // the overflowed ones were dropped. The transparent backdrop still handles
    // dismiss, so the extra surface area is invisible and harmless.
    implicitHeight: (screen ? screen.height : 1080)

    // ── Dismiss on click outside ───────────────────────────────────────────
    MouseArea {
        anchors.fill: parent
        z: -1
        onClicked: {
            subMenuOpener.menu = null
            TrayMenuState.close()
        }
    }

    // ── Sub-popover rectangle (opens to the LEFT of the main menu) ─────────
    // Tray is on the right side of the bar, so the sub-menu expands leftward
    // to stay on screen for both top and bottom bar positions.
    Rectangle {
        id: subPopRect

        visible: subMenuOpener.menu !== null && subMenuOpener.children.count > 0
        // Top-aligned with the hovered row, then clamped inside the surface so
        // every submenu row stays within the clickable input region (a tall
        // submenu near the bar edge would otherwise spill off-screen).
        readonly property real _clampedY: Math.min(
            Math.max(8, menuRect.y + _subAnchorY),
            Math.max(8, win.height - implicitHeight - 8)
        )
        y: _clampedY

        // Open to the left of the main menu; clamp so it never goes off the left edge
        readonly property real _rawX: menuRect.x - implicitWidth - 6
        readonly property real _clampedX: Math.max(8, _rawX)
        x: _clampedX
        Component.onCompleted: x = Qt.binding(() => _clampedX)

        property real _subAnchorY: 0   // set by the hovered main-menu row

        implicitWidth:  Math.max(140, subMenuCol.implicitWidth + 24)
        implicitHeight: subMenuCol.implicitHeight + 20

        color:        Theme.cOnSecondary
        radius:       20
        border.width: 1
        border.color: Qt.rgba(Theme.cOutVar.r, Theme.cOutVar.g, Theme.cOutVar.b, 0.3)

        Column {
            id: subMenuCol
            anchors {
                fill:         parent
                topMargin:    10
                bottomMargin: 10
                leftMargin:   12
                rightMargin:  12
            }
            spacing: 2

            Repeater {
                model: subMenuOpener.children

                delegate: Item {
                    id: subEntryRoot
                    required property var modelData
                    required property int index

                    implicitWidth: modelData.isSeparator ? 60 : (subItemLabel.implicitWidth + 16 + (subEntryRoot.modelData.icon ? 22 : 0) + (subEntryRoot.modelData.buttonType !== QsMenuButtonType.None ? 20 : 0))
                    width: subMenuCol.width   // fill the sub-card so highlight is symmetric
                    height: modelData.isSeparator ? 9 : 30

                    Rectangle {
                        visible:          subEntryRoot.modelData.isSeparator
                        anchors.centerIn: parent
                        width:  parent.width - 8
                        height: 1
                        color:  Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.35)
                    }

                    Rectangle {
                        visible:      !subEntryRoot.modelData.isSeparator
                        anchors.fill: parent
                        radius:       8
                        opacity:      subEntryRoot.modelData.enabled ? 1.0 : 0.4
                        color:        subItemHover.containsMouse
                            ? Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.1)
                            : "transparent"
                        Behavior on color { ColorAnimation { duration: 80 } }

                        Rectangle {
                            id: subCheckBox
                            visible: subEntryRoot.modelData.buttonType !== QsMenuButtonType.None
                            anchors.left: parent.left
                            anchors.leftMargin: 8
                            anchors.verticalCenter: parent.verticalCenter
                            width: 14; height: 14
                            radius: subEntryRoot.modelData.buttonType === QsMenuButtonType.RadioButton ? 7 : 4
                            color: subEntryRoot.modelData.checkState === Qt.Checked ? Theme.cSurfaceTint : "transparent"
                            border.width: 1
                            border.color: subEntryRoot.modelData.checkState === Qt.Checked
                                ? Theme.cSurfaceTint
                                : Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.45)
                            Text {
                                visible: subEntryRoot.modelData.checkState === Qt.Checked
                                anchors.centerIn: parent
                                text: subEntryRoot.modelData.buttonType === QsMenuButtonType.RadioButton ? "●" : "\u{F00C}"
                                color: Theme.cOnSecondary
                                font.family: Config.fontFamily
                                font.pixelSize: subEntryRoot.modelData.buttonType === QsMenuButtonType.RadioButton ? 7 : 9
                            }
                        }

                        Image {
                            id: subItemIcon
                            visible: !subCheckBox.visible && (subEntryRoot.modelData.icon || "") !== ""
                            anchors.left: parent.left
                            anchors.leftMargin: 8
                            anchors.verticalCenter: parent.verticalCenter
                            width: 16; height: 16
                            source: subEntryRoot.modelData.icon || ""
                            fillMode: Image.PreserveAspectFit
                            smooth: true
                        }

                        Text {
                            id: subItemLabel
                            anchors.verticalCenter: parent.verticalCenter
                            anchors.left:           subCheckBox.visible ? subCheckBox.right : (subItemIcon.visible ? subItemIcon.right : parent.left)
                            anchors.leftMargin:     (subCheckBox.visible || subItemIcon.visible) ? 6 : 8
                            anchors.right:          parent.right
                            anchors.rightMargin:    4
                            text:           subEntryRoot.modelData.text
                            color:          Theme.cPrimary
                            font.family:    Config.labelFont
                            font.pixelSize: Config.labelFontSize
                            elide:          Text.ElideRight
                        }

                        MouseArea {
                            id: subItemHover
                            anchors.fill: parent
                            hoverEnabled: true
                            enabled:      subEntryRoot.modelData.enabled
                            onClicked: {
                                subEntryRoot.modelData.triggered()
                                subMenuOpener.menu = null
                                Qt.callLater(function() { TrayMenuState.close() })
                            }
                        }
                    }
                }
            }
        }
    }

    // ── Main popup rectangle ───────────────────────────────────────────────
    Rectangle {
        id: menuRect

        // Clamp so the menu stays on-screen horizontally.
        // Use win.width (real PanelWindow width = screen width) not implicitWidth (=0).
        x: Math.min(
               Math.max(8, TrayMenuState.anchorX - (implicitWidth / 2)),
               Math.max(8, win.width - implicitWidth - 8)
           )
        y: win._barAtBottom ? (win.height - implicitHeight - 4) : 4

        implicitWidth:  Math.max(160, menuCol.implicitWidth + 24)
        implicitHeight: menuCol.implicitHeight + 20

        color:        Theme.cOnSecondary
        radius:       20
        border.width: 1
        border.color: Qt.rgba(Theme.cOutVar.r, Theme.cOutVar.g, Theme.cOutVar.b, 0.3)

        // ── Menu items ───────────────────────────────────────────────────
        Column {
            id: menuCol
            anchors {
                fill:         parent
                topMargin:    10
                bottomMargin: 10
                leftMargin:   12
                rightMargin:  12
            }
            spacing: 2

            // QsMenuOpener.children is UntypedObjectModel of QsMenuEntry.
            // QsMenuEntry properties: text, isSeparator, enabled, hasChildren,
            // icon, checkState, buttonType.  sendTriggered() fires the DBus event.
            Repeater {
                model: menuOpener.children

                delegate: Item {
                    id: entryRoot
                    required property var modelData
                    required property int index

                    implicitWidth: modelData.isSeparator
                        ? 60
                        : (itemLabel.implicitWidth + 16
                           + ((entryRoot.modelData.icon || "") !== "" ? 22 : 0)
                           + (entryRoot.modelData.buttonType !== QsMenuButtonType.None ? 20 : 0)
                           + (modelData.hasChildren ? 24 : 0))
                    // Stretch the row to the full inner width so the hover
                    // highlight reaches the right edge with the same 12px
                    // padding the menuCol already applies on the left. implicitWidth
                    // still drives the card's own sizing (Column ignores width).
                    width: menuCol.width
                    height: modelData.isSeparator ? 9 : 30

                    // ── Separator ───────────────────────────────────────────────────
                    Rectangle {
                        visible:          entryRoot.modelData.isSeparator
                        anchors.centerIn: parent
                        width:  parent.width - 8
                        height: 1
                        color:  Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g,
                                        Theme.cPrimary.b, 0.35)
                    }

                    // ── Menu item ───────────────────────────────────────────────────
                    Rectangle {
                        id: itemBg
                        visible:      !entryRoot.modelData.isSeparator
                        anchors.fill: parent
                        radius:       8
                        opacity:      entryRoot.modelData.enabled ? 1.0 : 0.4
                        color:        itemHover.containsMouse
                            ? Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g,
                                      Theme.cPrimary.b, 0.1)
                            : "transparent"
                        Behavior on color { ColorAnimation { duration: 80 } }

                        Rectangle {
                            id: itemCheckBox
                            visible: entryRoot.modelData.buttonType !== QsMenuButtonType.None
                            anchors.left: parent.left
                            anchors.leftMargin: 8
                            anchors.verticalCenter: parent.verticalCenter
                            width: 14; height: 14
                            radius: entryRoot.modelData.buttonType === QsMenuButtonType.RadioButton ? 7 : 4
                            color: entryRoot.modelData.checkState === Qt.Checked ? Theme.cSurfaceTint : "transparent"
                            border.width: 1
                            border.color: entryRoot.modelData.checkState === Qt.Checked
                                ? Theme.cSurfaceTint
                                : Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.45)
                            Text {
                                visible: entryRoot.modelData.checkState === Qt.Checked
                                anchors.centerIn: parent
                                text: entryRoot.modelData.buttonType === QsMenuButtonType.RadioButton ? "●" : "\u{F00C}"
                                color: Theme.cOnSecondary
                                font.family: Config.fontFamily
                                font.pixelSize: entryRoot.modelData.buttonType === QsMenuButtonType.RadioButton ? 7 : 9
                            }
                        }

                        Image {
                            id: itemIcon
                            visible: !itemCheckBox.visible && (entryRoot.modelData.icon || "") !== ""
                            anchors.left: parent.left
                            anchors.leftMargin: 8
                            anchors.verticalCenter: parent.verticalCenter
                            width: 16; height: 16
                            source: entryRoot.modelData.icon || ""
                            fillMode: Image.PreserveAspectFit
                            smooth: true
                        }

                        Text {
                            id: itemLabel
                            anchors.verticalCenter: parent.verticalCenter
                            anchors.left:        itemCheckBox.visible ? itemCheckBox.right : (itemIcon.visible ? itemIcon.right : parent.left)
                            anchors.leftMargin:  (itemCheckBox.visible || itemIcon.visible) ? 6 : 8
                            anchors.right:       arrowTxt.visible ? arrowTxt.left : parent.right
                            anchors.rightMargin: 4
                            text:           entryRoot.modelData.text
                            color:          Theme.cPrimary
                            font.family:    Config.labelFont
                            font.pixelSize: Config.labelFontSize
                            elide:          Text.ElideRight
                        }

                        Text {
                            id: arrowTxt
                            visible:               entryRoot.modelData.hasChildren ?? false
                            anchors.right:         parent.right
                            anchors.rightMargin:   8
                            anchors.verticalCenter: parent.verticalCenter
                            text:           "›"
                            color:          Theme.cOnSurfVar
                            font.pixelSize: Config.labelFontSize + 2
                        }

                        MouseArea {
                            id: itemHover
                            anchors.fill: parent
                            hoverEnabled: true
                            enabled:      entryRoot.modelData.enabled
                            onEntered: {
                                if (entryRoot.modelData.hasChildren) {
                                    // Ask the app to publish this submenu's layout
                                    // (the public `opened` signal is connected to the
                                    // private sendOpened slot), then point the sub-opener
                                    // at the hovered entry itself. A QsMenuEntry IS a
                                    // QsMenuHandle (menu() returns itself), so its own
                                    // children are the submenu. `menuHandle` is the
                                    // DBusMenu ROOT (a plain QObject, not a handle).
                                    entryRoot.modelData.opened()
                                    subMenuOpener.menu = entryRoot.modelData
                                    subPopRect._subAnchorY = entryRoot.mapToItem(menuRect, 0, 0).y
                                } else {
                                    subMenuOpener.menu = null
                                }
                            }
                            onClicked: {
                                if (!entryRoot.modelData.hasChildren) {
                                    entryRoot.modelData.triggered()
                                    Qt.callLater(function() { TrayMenuState.close() })
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
