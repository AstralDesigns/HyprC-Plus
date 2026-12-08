
pragma Singleton

import QtQuick

QtObject {
    property bool visible: false

    // Fused panels mode: the control centre is painted into the same shell path
    // as the bar and the island panels, so a panel on the opposite side (start
    // menu, media, notifications, updates…) crowds it on narrow laptop screens.
    // Closing from the state covers every entry point — bar module, keybind,
    // dock menu, IPC — and runs before the Loader-gated popup even exists, so
    // the outgoing panels start retiring on the same frame. FusedPopups owns
    // the popup list and self-gates, so other bar modes keep multi-panel
    // behaviour and this stays in step with the reverse direction (any other
    // panel closing the CC) for parity.
    onVisibleChanged: if (visible) FusedPopups.closeOtherPanels("cc")

    function toggle() {
        visible = !visible
    }

    function close() {
        visible = false
    }
}
