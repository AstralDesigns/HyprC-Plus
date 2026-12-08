pragma Singleton

import QtQuick

// State singleton for the volume dropdown.
//
// Fused-mode parity: the dropdown hangs off the tray island, so it competes for
// the same strip of screen as the island panels. It doesn't publish a fused slot
// (it isn't painted into the shell), so it has to opt into the exclusivity
// itself: claim on open, step aside when another panel claims. FusedPopups
// self-gates both directions, so this is inert outside fixed+fused mode.
QtObject {
    id: root

    property bool visible: false

    onVisibleChanged: if (visible) FusedPopups.closeOtherPanels("volume")

    readonly property var _fuseListener: Connections {
        target: FusedPopups
        function onClosedByFusion(id) { if (id === "volume") root.close() }
    }

    function toggle() {
        visible = !visible;
    }

    function close() {
        visible = false;
    }
}
