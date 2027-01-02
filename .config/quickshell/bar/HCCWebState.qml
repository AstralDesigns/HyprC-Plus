pragma Singleton

import QtQuick
import QtCore
import Quickshell
import Quickshell.Io

// ═══════════════════════════════════════════════════════════════════════════
//  HCCWebState.qml — web popup (websearch + workspace) visibility + tab.
//
//  Mirrors HCCLauncherState.qml exactly, but for the SECOND detached process
//  (bar/web-shell.qml → WebPopup.qml). Splitting web/agent into its own process
//  lets Chromium's resident floor be reclaimed (Qt.quit on idle) without ever
//  rebooting the launcher. Both the bar process (left-island WebBtn, keybinds,
//  the launcher's "search the web" handoff) and the web popup process instantiate
//  this singleton; a watched runtime JSON keeps visible/tab/query identical
//  across them. open() revives a dead/cold popup with `qs -n` (no-duplicate).
//
//  The `query` field is the launcher→web handoff: the launcher writes a search
//  string via openWithQuery(q), the popup consumes it (navigates SearXNG) and it
//  is cleared on the next publish so a reopen does not re-run a stale query.
// ═══════════════════════════════════════════════════════════════════════════

QtObject {
    id: root

    readonly property string _home: StandardPaths.writableLocation(StandardPaths.HomeLocation).toString().replace(/^file:\/\//, "")
    readonly property string _runtimeDir: Quickshell.env("XDG_RUNTIME_DIR") || "/tmp"
    readonly property string _tabSelectPath: _runtimeDir + "/hyprcandy-web-tab"
    readonly property string _statePath: _home + "/.cache/hyprcandy/web.state"

    property bool visible: false
    property string lastTab: "websearch"
    property string activeTab: "websearch"
    // Launcher→web search handoff. Empty unless an openWithQuery() is pending;
    // the popup reads + clears it once it has navigated.
    property string query: ""

    readonly property var tabs: ["websearch", "agent"]

    signal opened
    signal closed
    // Fired when a fresh query handoff is published (the popup navigates on it).
    signal queryRequested(string q)

    function toggle() { visible ? close() : open("") }

    // tab: "" → honor tab-file/lastTab; explicit id → override all but the
    // tab-select file (external requests win).
    function open(tab: string) {
        // Revive the detached web popup if it died (idle-reclaim / crash): every
        // opener (bar WebBtn, keybinds, launcher handoff) routes here, so the
        // button keeps working with no bar reload. -n exits immediately when an
        // instance is already running.
        Quickshell.execDetached(["qs", "-n", "-p",
            Quickshell.env("HOME") + "/.config/quickshell/bar/web-shell.qml"])
        let t = (tab && tab.length && tabs.indexOf(tab) !== -1) ? tab : (lastTab || "websearch")
        activeTab = t
        visible = true
        _writeState()
        opened()
        _publish()
        _tabFileView.reload()
    }

    // Open the web popup and hand it a search string (launcher web-search row).
    function openWithQuery(q: string) {
        query = String(q || "")
        open("websearch")
        if (query.length) queryRequested(query)
    }

    function close() {
        if (!visible) return
        visible = false
        _writeState()
        closed()
        _publish()
    }

    function setTab(tab) {
        if (tabs.indexOf(tab) !== -1) {
            activeTab = tab
            lastTab = tab
            _publish()
        }
    }

    // Called by the popup once it has navigated the handed-off query.
    function consumeQuery() { if (query.length) query = "" }

    property FileView _tabFileView: FileView {
        path: root._tabSelectPath
        watchChanges: false
        printErrors: false
        onLoaded: {
            const t = text().trim()
            if (t && root.tabs.indexOf(t) !== -1) root.setTab(t)
            root._unlinkTabFile()
        }
    }

    property Process _unlinkProc: Process {
        command: ["bash", "-c", "rm -f '" + root._tabSelectPath + "'"]
    }
    function _unlinkTabFile() { _unlinkProc.running = true }

    property Process _stateWriter: Process {
        command: ["python3", "-c",
            "import sys,os; os.makedirs(os.path.dirname(sys.argv[1]),exist_ok=True); open(sys.argv[1],'w').write(sys.argv[2])",
            root._statePath, root._stateWriter._content]
        property string _content: "closed"
    }
    function _writeState() {
        _stateWriter._content = visible ? "open\n" : "closed\n"
        _stateWriter.running = true
    }

    // ── Cross-process sync (web popup detached into `qs -n -p web-shell.qml`) ──
    readonly property string _syncPath: _runtimeDir + "/hyprcandy-web-sync.json"
    property bool _applyingRemote: false

    property FileView _syncView: FileView {
        path: root._syncPath
        watchChanges: true
        printErrors: false
        Component.onCompleted: reload()
        onFileChanged: reload()
        onLoaded: {
            var s = null
            try { s = JSON.parse(text()) } catch (e) { return }
            if (!s || typeof s !== "object") return
            root._applyingRemote = true
            const wasVisible = root.visible
            if (typeof s.activeTab === "string" && root.tabs.indexOf(s.activeTab) !== -1) root.activeTab = s.activeTab
            if (typeof s.lastTab === "string" && root.tabs.indexOf(s.lastTab) !== -1) root.lastTab = s.lastTab
            if (typeof s.query === "string" && s.query.length) {
                root.query = s.query
                const q = s.query
                root._applyingRemote = false
                root.queryRequested(q)
                root._applyingRemote = true
            }
            if (typeof s.visible === "boolean") root.visible = s.visible
            root._applyingRemote = false
            if (root.visible !== wasVisible) { root.visible ? root.opened() : root.closed() }
        }
    }

    property Process _syncWriter: Process {
        command: ["python3", "-c",
            "import sys,os; t=sys.argv[1]+'.tmp'; open(t,'w').write(sys.argv[2]); os.replace(t,sys.argv[1])",
            root._syncPath, root._syncWriter._content]
        property string _content: ""
    }
    function _publish() {
        if (_applyingRemote) return
        _syncWriter._content = JSON.stringify({
            visible: visible, activeTab: activeTab, lastTab: lastTab, query: query
        })
        _syncWriter.running = false
        _syncWriter.running = true
    }
}
