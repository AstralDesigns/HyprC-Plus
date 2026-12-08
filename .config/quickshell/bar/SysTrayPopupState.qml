pragma Singleton

import QtQuick

// State singleton for the system-tray dropdown popup.
// The tray toggle button in the grouped island calls toggle(anchorX).
// SysTrayPopup.qml reads this to know when/where to render.
//
// Fused-mode parity: like the volume/network dropdowns this isn't painted into
// the shell, so it opts into the exclusivity itself — claim on open, step aside
// when an island panel claims. FusedPopups self-gates, so it's inert outside
// fixed+fused mode.
QtObject {
    id: root

    property bool visible:  false
    property int  anchorX:  0   // screen-space X of the toggle button centre

    onVisibleChanged: if (visible) FusedPopups.closeOtherPanels("systray")

    readonly property var _fuseListener: Connections {
        target: FusedPopups
        function onClosedByFusion(id) { if (id === "systray") root.close() }
    }

    function open(x)         { anchorX = x; visible = true  }
    function close()         { visible = false               }
    function toggle(x)       { visible ? close() : open(x)  }
}
