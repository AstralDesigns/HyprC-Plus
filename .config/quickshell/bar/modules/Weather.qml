import QtQuick
import QtQuick.Layouts
import Quickshell.Io
import ".."

// ─────────────────────────────────────────────────────────────────────────────
//  Weather bar module
//
//  Display is bound directly to WeatherPopupState properties so the bar and
//  popup always show the same data. This timer is the primary driver of
//  WeatherPopupState.refresh(). The singleton adds two things this interval
//  cannot do on its own: it skips the WAN calls entirely while offline (serving
//  the disk cache instead of burning curl's timeouts every tick), and it kicks a
//  fetch as soon as NetworkState reports a link — so reconnecting does not wait
//  out this interval, and a boot where the first tick lands before nmcli answers
//  still gets data seconds later instead of a full interval stale.
// ─────────────────────────────────────────────────────────────────────────────
Item {
    id: root
    Layout.alignment: Qt.AlignVCenter
    implicitWidth:  row.implicitWidth + Config.moduleHPad * 2
    implicitHeight: Config.moduleHeight

    // ── Drive the shared fetch pipeline on the bar's configured interval ──
    Timer {
        interval: Config.weatherInterval * 1000
        running: Config.showWeather; repeat: true; triggeredOnStart: true
        onTriggered: WeatherPopupState.refresh()
    }

    Row {
        id: row
        anchors.centerIn: parent
        spacing: Config.iconTextGap

        Text {
            text: WeatherPopupState.icon
            color: Qt.rgba(Theme.cInversePrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 1.00)
            font.family: Config.fontFamily
            font.pixelSize: Config.weatherIconSize
            font.weight: Config.fontWeight
            anchors.verticalCenter: parent.verticalCenter
        }
        Text {
            // Show temp from the shared state; fall back to placeholder while
            // the very first fetch is in flight (temp starts as "--")
            text: WeatherPopupState.temp === "--" ? "-- °C" : WeatherPopupState.temp
            color: Config.textColor
            font.family: Config.labelFont
            font.pixelSize: Config.infoFontSize
            font.weight: Config.fontWeight
            anchors.verticalCenter: parent.verticalCenter
        }
    }

    opacity: ma.containsMouse ? 0.7 : 1.0
    Behavior on opacity { NumberAnimation { duration: 80 } }

    MouseArea {
        id: ma
        anchors.fill: parent
        hoverEnabled: true
        cursorShape: Qt.PointingHandCursor
        acceptedButtons: Qt.LeftButton | Qt.RightButton
        onEntered: if (Config.tipWeather) BarTipState.show("Left-click: Forecast\nRight-click: Widget\nScroll: °C / °F", parent)
        onExited: BarTipState.hide(parent)
        onClicked: function(ev) {
            if (ev.button === Qt.RightButton)
                WeatherPopupState.toggleWidget()
            else
                WeatherPopupState.toggle()
        }
        onWheel: function(ev) {
            // Route through toggleUnit() so the conversion is instant from
            // _lastRaw — same path as the popup's °C/°F button.
            // Scroll up = °C, scroll down = °F; only toggle if not already
            // in the requested unit so double-scrolling doesn't flip back.
            if (ev.angleDelta.y > 0) {
                if (!WeatherPopupState._metric) WeatherPopupState.toggleUnit()
            } else {
                if (WeatherPopupState._metric)  WeatherPopupState.toggleUnit()
            }
        }
    }
}
