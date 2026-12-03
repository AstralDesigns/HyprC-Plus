import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Hyprland
import ".."

Item {
    id: root

    // Set true when used inside a vertical sidebar bar
    property bool vertical: false

    Layout.alignment: Qt.AlignVCenter
    implicitWidth:  vertical ? Config.moduleHeight : wsRow.implicitWidth + Config.modPadH * 2
    implicitHeight: vertical ? wsCol.implicitHeight + Config.modPadH : Config.moduleHeight

    // ── Helpers ─────────────────────────────────────────────────────────────
    function _wsIcon(id, name, isEmpty) {
        if (Config.wsSpecialIcons.hasOwnProperty(name)) return Config.wsSpecialIcons[name]
        switch (Config.wsIconMode) {
            case "number": return String(id)
            case "icon": {
                const idx = id - 1
                // ws 1-5: use active/persistent/empty state icons; ws 6+: use wsIcons entry
                if (idx >= 0 && idx < Config.wsIcons.length && Config.wsIcons[idx] !== "")
                    return Config.wsIcons[idx]
                // fall through to state-based
            }
            // "dot" and fallback:
            default:
                return isEmpty ? Config.wsDotEmpty : Config.wsDotActive
        }
    }

    // State-based icon — active state always wins, then empty, then custom/persistent.
    // Checking active FIRST prevents the duplicate active dot when ws 6+ exists.
    function _wsStateIcon(ws) {
        const active = ws.id === (Hyprland.focusedMonitor?.activeWorkspace?.id ?? -999)
        if (active)      return Config.wsDotActive
        if (ws.isEmpty)  return Config.wsDotEmpty
        if (Config.wsIconMode !== "icon") return Config.wsDotPersistent
        const idx = ws.id - 1
        if (idx >= 0 && idx < Config.wsIcons.length && Config.wsIcons[idx] !== "")
            return Config.wsIcons[idx]   // persistent: custom icon
        return Config.wsDotPersistent
    }

    // ── Reactive workspace model ─────────────────────────────────────────────
    // Always shows Config.wsCount (5) persistent slots; extra workspaces appear 1-by-1.
    // isEmpty:true slots are dimmed (cOnSurfVar); active = cPrimary; occupied = cOnSurf
    readonly property var _wsModel: {
        const _dep  = Hyprland.workspaces?.values?.length         // reactivity: ws list changes
        const _dep2 = Hyprland.focusedMonitor?.activeWorkspace?.id // reactivity: focus changes
        const realMap = {}
        const specialList = []
        if (Hyprland.workspaces) {
            for (let i = 0; i < Hyprland.workspaces.values.length; i++) {
                const w = Hyprland.workspaces.values[i]
                if (w.id > 0) realMap[w.id] = { id: w.id, name: w.name, isEmpty: false, special: false }
                else if (w.id < 0) specialList.push({ id: w.id, name: w.name, isEmpty: false, special: true })
            }
        }
        let result = []
        for (let i = 1; i <= Config.wsCount; i++) {
            result.push(realMap[i] || { id: i, name: String(i), isEmpty: true, special: false })
            delete realMap[i]
        }
        const extraIds = Object.keys(realMap).map(Number).sort((a, b) => a - b)
        for (const id of extraIds) result.push(realMap[id])
        return result
    }


    function _wsColor(ws) {
        const active = ws.id === (Hyprland.focusedMonitor?.activeWorkspace?.id ?? -999)
        if (active)      return Config.wsActiveColor
        if (ws.isEmpty)  return Config.wsEmptyColor
        return Config.wsPersistentColor
    }

    function _wsOpacity(ws) {
        const active = ws.id === (Hyprland.focusedMonitor?.activeWorkspace?.id ?? -999)
        if (active)      return Config.wsActiveOpacity
        if (ws.isEmpty)  return Config.wsEmptyOpacity
        return Config.wsPersistentOpacity
    }


    // ── Horizontal layout ────────────────────────────────────────────────────
    Row {
        id: wsRow
        visible: !root.vertical
        anchors.centerIn: parent
        spacing: 0

        // Regular + persistent workspaces
        Repeater {
            model: root._wsModel
            delegate: Item {
                id: wsBtn
                required property var modelData
                required property int index
                readonly property int _slot:    modelData.id
                readonly property string _name: modelData.name
                readonly property bool _isActive: _slot === (Hyprland.focusedMonitor?.activeWorkspace?.id ?? -999)
                readonly property int _padL: index > 0 ? Config.wsSpacing : 0
                readonly property int _padR: index < root._wsModel.length - 1 ? Config.wsSpacing : 0

                width: Math.max(Config.moduleHeight, Config.wsIconMode === "number" ? 18 : 22) + _padL + _padR
                height: Config.moduleHeight

                Rectangle {
                    id: wsCircBg
                    x: wsBtn._padL + (wsBtn.width - wsBtn._padL - wsBtn._padR - width) / 2
                    anchors.verticalCenter: parent.verticalCenter
                    width: Math.min(wsBtn.width - wsBtn._padL - wsBtn._padR, parent.height)
                    height: width
                    radius: width / 2
                    clip: true

                    Rectangle {
                        anchors.fill: parent
                        radius: parent.radius
                        visible: Config.islandBgStyle !== "gradient"
                        color: wsBtn._isActive ? Theme.cSurfaceTint : Config.wsBgColor
                        opacity: wsBtn._isActive ? 1.0 : (Config.wsBgOpacity > 0 ? Config.wsBgOpacity : 1.0)
                        Behavior on color { ColorAnimation { duration: Config.hoverDuration } }
                    }

                    Rectangle {
                        anchors.fill: parent
                        radius: parent.radius
                        visible: Config.islandBgStyle === "gradient"
                        opacity: wsBtn._isActive ? 1.0 : (Config.wsBgOpacity > 0 ? Config.wsBgOpacity : 1.0)
                        gradient: Gradient {
                            orientation: Gradient.Vertical
                            GradientStop { position: 0.0; color: Theme.cInversePrimary }
                            GradientStop { position: 0.35; color: wsBtn._isActive ? Theme.cSurfaceTint : Theme.cOnSecondary }
                            GradientStop { position: 0.7; color: wsBtn._isActive ? Theme.cSurfaceTint : Theme.cOnSecondary }
                            GradientStop { position: 1.0; color: Theme.cInversePrimary }
                        }
                    }
                }

                Rectangle {
                    anchors.centerIn: parent
                    width: wsCircBg.width
                    height: wsCircBg.height
                    radius: width / 2
                    color: "transparent"
                    border.width: Config.islandBorder
                    border.color: Qt.rgba(Config.islandBorderColor.r, Config.islandBorderColor.g,
                                          Config.islandBorderColor.b, Config.islandBorderAlpha)
                    visible: Config.islandBorder > 0 && Config.islandBorderAlpha > 0
                }

                Text {
                    anchors.centerIn: parent
                    text: root._wsStateIcon(parent.modelData)
                    color: root._wsColor(parent.modelData)
                    opacity: root._wsOpacity(parent.modelData)
                    font.family: Config.fontFamily
                    font.pixelSize: Config.wsIconMode === "number" ? Config.labelFontSize : Config.glyphSize
                    font.weight: Config.fontWeight
                    Behavior on color { ColorAnimation { duration: Config.hoverDuration } }
                }

                MouseArea {
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onEntered: WorkspacesPopupState.hoverWorkspace(parent._slot)
                    onExited: WorkspacesPopupState.leaveWorkspace(parent._slot)
                    onClicked: Hyprland.dispatch("workspace " + parent._slot)
                    onWheel: function(ev) {
                        if (!Config.wsScrollSwitch) return
                        Hyprland.dispatch(ev.angleDelta.y > 0 ? "workspace -1" : "workspace +1")
                    }
                }
            }
        }

    }

    // ── Vertical layout (sidebar) ────────────────────────────────────────────
    Column {
        id: wsCol
        visible: root.vertical
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.top: parent.top
        anchors.topMargin: Config.moduleVPad
        spacing: 2

        Repeater {
            model: root._wsModel
            delegate: Item {
                id: vWsBtn
                required property var modelData
                readonly property int _slot: modelData.id
                readonly property bool _isActive: _slot === (Hyprland.focusedMonitor?.activeWorkspace?.id ?? -999)
                width: Config.barHeight; height: 26

                Rectangle {
                    id: vWsCircBg
                    anchors.centerIn: parent
                    width: Math.min(24, Config.moduleHeight)
                    height: width
                    radius: width / 2
                    clip: true

                    Rectangle {
                        anchors.fill: parent
                        radius: parent.radius
                        visible: Config.islandBgStyle !== "gradient"
                        color: vWsBtn._isActive ? Theme.cSurfaceTint : Config.wsBgColor
                        opacity: vWsBtn._isActive ? 1.0 : (Config.wsBgOpacity > 0 ? Config.wsBgOpacity : 1.0)
                        Behavior on color { ColorAnimation { duration: Config.hoverDuration } }
                    }

                    Rectangle {
                        anchors.fill: parent
                        radius: parent.radius
                        visible: Config.islandBgStyle === "gradient"
                        opacity: vWsBtn._isActive ? 1.0 : (Config.wsBgOpacity > 0 ? Config.wsBgOpacity : 1.0)
                        gradient: Gradient {
                            orientation: Gradient.Vertical
                            GradientStop { position: 0.0; color: Theme.cInversePrimary }
                            GradientStop { position: 0.35; color: vWsBtn._isActive ? Theme.cSurfaceTint : Theme.cOnSecondary }
                            GradientStop { position: 0.7; color: vWsBtn._isActive ? Theme.cSurfaceTint : Theme.cOnSecondary }
                            GradientStop { position: 1.0; color: Theme.cInversePrimary }
                        }
                    }
                }

                Rectangle {
                    anchors.centerIn: parent
                    width: vWsCircBg.width
                    height: vWsCircBg.height
                    radius: width / 2
                    color: "transparent"
                    border.width: Config.islandBorder
                    border.color: Qt.rgba(Config.islandBorderColor.r, Config.islandBorderColor.g,
                                          Config.islandBorderColor.b, Config.islandBorderAlpha)
                    visible: Config.islandBorder > 0 && Config.islandBorderAlpha > 0
                }

                Text {
                    anchors.centerIn: parent
                    text: root._wsIcon(parent.modelData.id, parent.modelData.name)
                    color: root._wsColor(parent.modelData)
                    opacity: root._wsOpacity(parent.modelData)
                    font.family: Config.fontFamily
                    font.pixelSize: Config.fontSize
                    Behavior on color { ColorAnimation { duration: Config.hoverDuration } }
                }

                MouseArea {
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onEntered: WorkspacesPopupState.hoverWorkspace(parent.modelData.id)
                    onExited: WorkspacesPopupState.leaveWorkspace(parent.modelData.id)
                    onClicked: Hyprland.dispatch("workspace " + parent.modelData.id)
                }
            }
        }
    }
}
