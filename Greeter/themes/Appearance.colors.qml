pragma Singleton
import QtQuick

QtObject {
    property bool darkmode: true
    property color m3sourceColor: "#2d4349"
    property color m3primary: "#adc5cb"
    property color m3onPrimary: "#0b1518"
    property color m3primaryContainer: "#3b4d52"
    property color m3onPrimaryContainer: "#ffffff"
    property color m3onPrimaryFixedVariant: "#25353a"
    property color m3secondary: "#b9c2c5"
    property color m3secondaryFixed: "#d8e1e4"
    property color m3onSecondary: "#121617"
    property color m3onSecondaryTransparent: Qt.rgba(
        Qt.color("#121617").r,
        Qt.color("#121617").g,
        Qt.color("#121617").b,
        0.4)
    property color m3secondaryContainer: "#444c4e"
    property color m3onSecondaryContainer: "#ffffff"
    property color m3background: "#121617"
    property color m3onBackground: "#e0dfdf"
    property color m3surface: "#000000"
    property color m3surfaceTint: "#adc5cb"
    property color m3surfaceContainerLow: "#050505"
    property color m3surfaceContainer: "#0b0b0c"
    property color m3surfaceContainerHigh: "#171717"
    property color m3surfaceContainerHighest: "#232323"
    property color m3onSurface: "#e0dfdf"
    property color m3surfaceVariant: "#303536"
    property color m3onSurfaceVariant: "#bcc1c3"
    property color m3inversePrimary: "#3a4c51"
    property color m3inverseSurface: "#e0dfdf"
    property color m3inverseOnSurface: "#1b1b1c"
    property color m3outline: "#818688"
    property color m3outlineVariant: "#474b4d"
    property color m3shadow: "#000000"
    property color m3primaryFixed:           "#cbe3ea"
    property color m3primaryFixedDim:         "#adc5cb"
    property color m3onPrimaryFixed:          "#000202"
    property color m3tertiary: "#dabaa0"
    property color m3onTertiary: "#1a1109"
    property color m3tertiaryContainer: "#5a4535"
    property color m3onTertiaryContainer: "#ffffff"
    property color m3tertiaryFixed: "#fbd8bf"
    property color m3tertiaryFixedDim: "#dabaa0"
}
