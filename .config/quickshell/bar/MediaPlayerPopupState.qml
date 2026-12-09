pragma Singleton

import QtQuick

QtObject {
    property bool visible:       false
    // Mutual exclusion in every bar mode, not only fused (FusedPopups.closeOtherPanels).
    // A pinned media widget coexists, so widgetVisible never announces.
    onVisibleChanged: if (visible) FusedPopups.closeOtherPanels("media")
    property bool widgetVisible: false
    property int  widgetX:       120
    property int  widgetY:       160

    function toggle()       { visible       = !visible }
    function close()        { visible       = false }
    function toggleWidget() { widgetVisible = !widgetVisible }
    function closeWidget()  { widgetVisible = false }
}
