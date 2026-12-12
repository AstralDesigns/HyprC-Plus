pragma Singleton

import QtQuick

QtObject {
    property bool visible: false

    // UI-parity with the fused island panels: opening the launcher clears any
    // currently-shown transient toasts. The launcher is an unfused fullscreen
    // overlay so it never publishes to FusedPopups (and so never fires
    // closedByFusion on its own); calling the shared helper directly gives the
    // same behaviour without closing the island panels. Prompts and critical
    // notifications are kept, exactly as for the fused panels. Notifications
    // that arrive *after* the launcher is open keep their normal toast flow.
    onVisibleChanged: if (visible) NotificationsState.dismissTransientToasts()

    function toggle() {
        visible = !visible;
    }

    function close() {
        visible = false;
    }
}
