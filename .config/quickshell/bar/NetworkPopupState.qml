pragma Singleton

import QtQuick

// State singleton for the network dropdown.
//
// Fused-mode parity: same arrangement as VolumePopupState — the dropdown isn't
// painted into the shell, so it opts into the exclusivity itself. Inert outside
// fixed+fused mode because FusedPopups self-gates.
QtObject {
    id: root

    property bool visible: false

    onVisibleChanged: if (visible) FusedPopups.closeOtherPanels("network")

    readonly property var _fuseListener: Connections {
        target: FusedPopups
        function onClosedByFusion(id) { if (id === "network") root.close() }
    }

    function toggle() {
        visible = !visible;
    }

    function close() {
        visible = false;
    }
}
