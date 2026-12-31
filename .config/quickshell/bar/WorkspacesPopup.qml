import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Wayland
import Quickshell.Hyprland
import Quickshell.Io

PanelWindow {
    id: win
    color: "transparent"
    visible: WorkspacesPopupState.visible

    WlrLayershell.layer:    WlrLayer.Overlay
    WlrLayershell.namespace: "quickshell"

    readonly property bool _barAtBottom:  Config.barPosition === "bottom"
    readonly property real _barGap: Config.barMode === "fixed"
        ? (Config.shellArmThickness + Config.moduleHeight + Config.barPad + 4)
        : ((Config.barMode === "shell" ? (Config.shellArmThickness + Config.outerMarginTop) : Config.outerMarginTop) + Config.barHeight + 4)
    readonly property real _barGapBot: Config.barMode === "fixed"
        ? (Config.shellArmThickness + Config.moduleHeight + Config.barPad + 4)
        : ((Config.barMode === "shell" ? (Config.shellArmThickness + Config.outerMarginBottom) : Config.outerMarginBottom) + Config.barHeight + 4)
    readonly property real _panelMargin: Config.barMode === "fixed"
        ? Config.shellArmThickness
        : Config.barMode === "shell"
            ? (Config.shellArmThickness + Config.shellModuleSideMargin)
            : Config.outerMarginSide

    readonly property real _calcLeft: WorkspacesPopupState.hoveredWsX >= 0
        ? Math.max(_panelMargin, _panelMargin + WorkspacesPopupState.hoveredWsX + (WorkspacesPopupState.hoveredWsWidth / 2) - (implicitWidth / 2))
        : _panelMargin

    // Keep workspace 1 (and any popup whose centered X would cross the left
    // shell arm) clear of the left frame arm in fixed/fused and shell modes.
    readonly property real _leftMargin: Config.barMode === "fixed"
        ? Math.max(Config.shellArmThickness + 4, (_calcLeft - Config.shellArmThickness) + 1)
        : Config.barMode === "shell"
            ? Math.max(Config.shellArmThickness + 4, _calcLeft)
            : _calcLeft

    anchors { top: !_barAtBottom; bottom: _barAtBottom; left: true }
    margins {
        top:    _barAtBottom ? 0 : _barGap
        bottom: _barAtBottom ? _barGapBot : 0
        left:   win._leftMargin
    }

    implicitHeight: 32
    implicitWidth:  popupRect.implicitWidth
    exclusionMode: ExclusionMode.Ignore

    MouseArea {
        anchors.fill: parent
        z: -1
        onClicked: WorkspacesPopupState.close()
    }

    Rectangle {
        id: popupRect
        anchors.fill: parent
        y: 0

        implicitHeight: 32
        implicitWidth:  Math.max(24, wsAppRow.implicitWidth + 14)

        radius: Math.min(22, implicitHeight / 2)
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

        HoverHandler {
            onHoveredChanged: {
                if (hovered) WorkspacesPopupState.keepOpen()
                else WorkspacesPopupState.leaveWorkspace()
            }
        }

        Row {
            id: wsAppRow
            anchors.centerIn: parent
            spacing: 6

            readonly property var _wsWindows: WorkspacesPopupState.windowsForWorkspace(WorkspacesPopupState.hoveredWorkspaceId)

            Text {
                visible: wsAppRow._wsWindows.length === 0
                text: "󰝾"
                color: Theme.cOnSurfVar
                font.family: Config.fontFamily
                font.pixelSize: 16
            }

            Repeater {
                model: wsAppRow._wsWindows

                delegate: Item {
                    id: tile
                    required property var modelData

                    width:  20
                    height: 20

                    readonly property string _cls:  modelData["initialClass"] || modelData["class"] || ""

                    // Same lookup the overview module uses (OverviewWindow.qml):
                    // Quickshell's own native heuristic .desktop matcher, rather
                    // than a hand-rolled JS scan — faster, and avoids the
                    // synchronous-scan cost that caused issues when reused
                    // across DesktopPinnedState/DesktopLayer.
                    readonly property var    _entry: DesktopEntries.heuristicLookup(_cls)
                    readonly property string _icon:  (_entry && _entry.icon) || _cls

                    property string _resolvedIcon: ""

                    Process {
                        id: iconResolver
                        property string _buf: ""
                        command: ["python3", Config.barDir + "/tray-icon-resolve.py", tile._icon]
                        running: tile._icon !== ""
                        stdout: SplitParser {
                            splitMarker: "\n"
                            onRead: function(line) { iconResolver._buf += line }
                        }
                        onExited: {
                            const p = _buf.trim()
                            if (p) tile._resolvedIcon = p
                        }
                    }

                    // Re-resolve if the underlying window class changes for this
                    // delegate (e.g. Repeater reusing an item across model updates).
                    onModelDataChanged: {
                        _resolvedIcon = ""
                        iconResolver._buf = ""
                        iconResolver.running = false
                        iconResolver.running = tile._icon !== ""
                    }

                    readonly property string _iconSrc: {
                        const r = _resolvedIcon
                        if (r !== "") {
                            if (r.startsWith("file://") || r.startsWith("image://")) return r
                            if (r.startsWith("/")) return "file://" + r
                            return Quickshell.iconPath(r, "image-missing")
                        }
                        if (_icon.startsWith("file://") || _icon.startsWith("image://")) return _icon
                        if (_icon.startsWith("/")) return "file://" + _icon
                        return Quickshell.iconPath(_icon, "image-missing")
                    }

                    Image {
                        id: tileIcon
                        anchors.centerIn: parent
                        source: tile._iconSrc
                        width: 20
                        height: 20
                        smooth: true
                        mipmap: true
                        fillMode: Image.PreserveAspectFit
                        opacity: status === Image.Ready ? 1.0 : 0.0
                        Behavior on opacity { NumberAnimation { duration: 150 } }
                    }

                    // No icon found on any resolution path — nf-md-ghost_outline
                    // fallback glyph, matching the DesktopLayer convention.
                    Text {
                        anchors.centerIn: parent
                        visible: tileIcon.status !== Image.Ready
                        text: "\u{F165D}"
                        font.family: Config.fontFamily
                        font.pixelSize: 14
                        color: Theme.cOnSurfVar
                    }

                    MouseArea {
                        id: tileHover
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: {
                            if (tile.modelData.address) {
                                Hyprland.dispatch("hl.dsp.focus({ window = 'address:" + tile.modelData.address + "' })")
                                WorkspacesPopupState.close()
                            }
                        }
                        onEntered: {
                            // Absolute screen x of this tile's center: win's own
                            // resolved left position (_calcLeft) + tile's offset
                            // within win's surface, mirroring the mapToItem(null,...)
                            // idiom Workspaces.qml uses to position WorkspacesPopup itself.
                            const p = tile.mapToItem(null, tile.width / 2, 0)
                            WorkspacesPopupState.showTileTooltip(
                                (tile.modelData.title || tile.modelData.initialTitle || "Unknown")
                                + "\n[" + tile._cls + "]",
                                win._leftMargin + p.x
                            )
                        }
                        onExited: WorkspacesPopupState.hideTileTooltip()
                    }
                }
            }
        }
    }
}
