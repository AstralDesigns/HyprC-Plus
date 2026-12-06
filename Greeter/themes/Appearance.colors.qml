pragma Singleton
import QtQuick

QtObject {
    property bool darkmode: true
    property color m3sourceColor: "#4b656f"
    property color m3primary: "#a9c5cf"
    property color m3onPrimary: "#09161a"
    property color m3primaryContainer: "#3e545c"
    property color m3onPrimaryContainer: "#ffffff"
    property color m3onPrimaryFixedVariant: "#23363d"
    property color m3secondary: "#b8c2c7"
    property color m3secondaryFixed: "#d7e1e6"
    property color m3onSecondary: "#111618"
    property color m3onSecondaryTransparent: Qt.rgba(
        Qt.color("#111618").r,
        Qt.color("#111618").g,
        Qt.color("#111618").b,
        0.4)
    property color m3secondaryContainer: "#444c4f"
    property color m3onSecondaryContainer: "#ffffff"
    property color m3background: "#111618"
    property color m3onBackground: "#e0dfe0"
    property color m3surface: "#000000"
    property color m3surfaceTint: "#a9c5cf"
    property color m3surfaceContainerLow: "#050505"
    property color m3surfaceContainer: "#0b0b0c"
    property color m3surfaceContainerHigh: "#161717"
    property color m3surfaceContainerHighest: "#222323"
    property color m3onSurface: "#e0dfe0"
    property color m3surfaceVariant: "#303536"
    property color m3onSurfaceVariant: "#bcc1c4"
    property color m3inversePrimary: "#374c54"
    property color m3inverseSurface: "#e0dfe0"
    property color m3inverseOnSurface: "#1a1b1b"
    property color m3outline: "#818688"
    property color m3outlineVariant: "#474b4d"
    property color m3shadow: "#000000"
    property color m3primaryFixed:           "#c8e3ef"
    property color m3primaryFixedDim:         "#a9c5cf"
    property color m3onPrimaryFixed:          "#000101"
    property color m3tertiary: "#e0b89d"
    property color m3onTertiary: "#1c1108"
    property color m3tertiaryContainer: "#644a38"
    property color m3onTertiaryContainer: "#ffffff"
    property color m3tertiaryFixed: "#fbd8c3"
    property color m3tertiaryFixedDim: "#e0b89d"
}
