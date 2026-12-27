pragma Singleton
import QtQuick
import QtCore
import Quickshell
import Quickshell.Io

// ── IconThemeState — live icon-theme watcher & batch resolver ────────────────
// Watches ~/.config/qt6ct/qt6ct.conf for `icon_theme=` changes so
// DesktopLayer, DockWindow, and LauncherWindow can refresh icons in place
// without being torn down and recreated (preserving the WebEngineView and
// avoiding desktop/dock flicker).
QtObject {
    id: root

    property string theme: ""
    // Incremented ONLY when `theme` actually changes after the initial seed.
    property int epoch: 0
    // Incremented whenever a batch of resolved icon paths lands in `cache`.
    property int revision: 0
    property var _cache: ({})
    property var _pending: ({})
    property var _inFlight: []

    readonly property FileView _qt6ctWatch: FileView {
        path: StandardPaths.writableLocation(StandardPaths.HomeLocation).toString().replace(/^file:\/\//, "")
              + "/.config/qt6ct/qt6ct.conf"
        watchChanges: true
        onFileChanged: reload()
        onLoaded: {
            const match = text().match(/^icon_theme\s*=\s*(.+)$/m)
            const t = match ? match[1].trim() : ""
            if (t === "") return
            if (root.theme === "") {
                // Seed at startup — no refresh needed; Qt already booted with it.
                root.theme = t
                return
            }
            if (t === root.theme) return
            root.theme = t
            root._cache = ({})
            root._pending = ({})
            root.epoch++
            root.revision++
        }
        Component.onCompleted: reload()
    }

    readonly property Timer _batchTimer: Timer {
        interval: 25
        repeat: false
        onTriggered: root._flushPending()
    }

    readonly property Process _resolveProc: Process {
        running: false
        stdinEnabled: true
        stdout: StdioCollector {
            onStreamFinished: {
                const next = Object.assign({}, root._cache)
                let changed = false
                const lines = text.split("\n")
                for (let i = 0; i < lines.length; i++) {
                    const line = lines[i]
                    if (!line) continue
                    const tab = line.indexOf("\t")
                    if (tab < 0) continue
                    const name = line.slice(0, tab)
                    const path = line.slice(tab + 1).trim()
                    if (next[name] !== path) {
                        next[name] = path
                        changed = true
                    }
                }
                root._cache = next
                if (changed) root.revision++
            }
        }
        onExited: {
            running = false
            root._inFlight = []
            if (Object.keys(root._pending).length > 0)
                root._batchTimer.restart()
        }
    }

    function _flushPending() {
        if (root._resolveProc.running || root.theme === "") return
        const names = Object.keys(root._pending)
        if (names.length === 0) return
        root._pending = ({})
        root._inFlight = names
        root._resolveProc.command = [
            "python3",
            Quickshell.env("HOME") + "/.config/quickshell/bar/scripts/icon-theme-resolve.py",
            root.theme
        ]
        root._resolveProc.running = true
        root._resolveProc.write(names.join("\n") + "\n__END__\n")
    }

    // Returns a resolved "file:///..." (or image://) URL for `name` under the
    // active icon theme, "" if not found yet (or missing). Calling this inside
    // a QML binding also subscribes it to `epoch` and `revision` indirectly if
    // the caller reads them.
    function iconPath(name) {
        const key = String(name || "").trim()
        if (!key) return ""
        if (key.startsWith("file://") || key.startsWith("image://")) return key
        if (key.startsWith("/")) return "file://" + key
        if (Object.prototype.hasOwnProperty.call(root._cache, key)) {
            const hit = root._cache[key]
            if (!hit) return ""
            if (hit.startsWith("file://") || hit.startsWith("image://")) return hit
            return "file://" + hit
        }
        if (root.theme !== "" && !root._pending[key] && root._inFlight.indexOf(key) < 0) {
            root._pending[key] = true
            root._batchTimer.restart()
        }
        return ""
    }
}
