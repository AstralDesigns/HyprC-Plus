pragma Singleton

import QtQuick

QtObject {
    property bool visible: false
    // Island panels are mutually exclusive in every bar mode, not only fused
    // (see FusedPopups.closeOtherPanels). Announcing here rather than from the
    // popup wins a frame on the window's own visibility change.
    onVisibleChanged: if (visible) FusedPopups.closeOtherPanels("cal")

    function toggle() {
        visible = !visible
    }

    function close() {
        visible = false
    }
}
