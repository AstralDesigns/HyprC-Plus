pragma Singleton
import QtQuick

QtObject {
    property bool darkmode: true
    property color m3sourceColor: "#242a25"
    property color m3primary: "#ffffff"
    property color m3onPrimary: "#040404"
    property color m3primaryContainer: "#cfcfcf"
    property color m3onPrimaryContainer: "#000000"
    property color m3onPrimaryFixedVariant: "#ffffff"
    property color m3secondary: "#c0c0c0"
    property color m3secondaryFixed: "#c0c0c0"
    property color m3onSecondary: "#040404"
    property color m3onSecondaryTransparent: Qt.rgba(
        Qt.color("#040404").r,
        Qt.color("#040404").g,
        Qt.color("#040404").b,
        0.4)
    property color m3secondaryContainer: "#4a4a4a"
    property color m3onSecondaryContainer: "#ffffff"
    property color m3background: "#040404"
    property color m3onBackground: "#dfdfdf"
    property color m3surface: "#000000"
    property color m3surfaceTint: "#c0c0c0"
    property color m3surfaceContainerLow: "#050505"
    property color m3surfaceContainer: "#0b0b0b"
    property color m3surfaceContainerHigh: "#161616"
    property color m3surfaceContainerHighest: "#232323"
    property color m3onSurface: "#dfdfdf"
    property color m3surfaceVariant: "#343434"
    property color m3onSurfaceVariant: "#c0c0c0"
    property color m3inversePrimary: "#494949"
    property color m3inverseSurface: "#dfdfdf"
    property color m3inverseOnSurface: "#1b1b1b"
    property color m3outline: "#868686"
    property color m3outlineVariant: "#4a4a4a"
    property color m3shadow: "#000000"
    property color m3primaryFixed:           "#666666"
    property color m3primaryFixedDim:         "#4a4a4a"
    property color m3onPrimaryFixed:          "#ffffff"
    property color m3tertiary: "#dfdfdf"
    property color m3onTertiary: "#040404"
    property color m3tertiaryContainer: "#868686"
    property color m3onTertiaryContainer: "#000000"
    property color m3tertiaryFixed: "#666666"
    property color m3tertiaryFixedDim: "#4a4a4a"
}
