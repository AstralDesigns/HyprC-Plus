pragma Singleton

import QtQuick
import QtCore
import Quickshell
import Quickshell.Io

// ═══════════════════════════════════════════════════════════════════════════
//  HCCLauncherState.qml — qs app-launcher visibility + tab selection.
//  (Named HCC- prefix to avoid clashing with the legacy LauncherState, since removed.)
//
//  Honors the GJS tab-select contract (app-launcher.js ~8219): env
//  HYPRCANDY_LAUNCHER_TAB or an explicit open(tab) request beat lastTab; the
//  ${XDG_RUNTIME_DIR}/hyprcandy-launcher-tab file overrides everything and is
//  unlinked after being read. Visibility is applied synchronously — the file
//  read only refines the tab afterwards. Writes the legacy
//  ~/.cache/hyprcandy/launcher.state ("open"/"closed") marker so external
//  autohide contracts keep working.
// ═══════════════════════════════════════════════════════════════════════════

QtObject {
    id: root

    // Strip the file:// scheme StandardPaths returns in Qt6 so the
    // launcher.state writer targets the real ~/.cache/hyprcandy path.
    readonly property string _home: StandardPaths.writableLocation(StandardPaths.HomeLocation).toString().replace(/^file:\/\//, "")
    readonly property string _runtimeDir: Quickshell.env("XDG_RUNTIME_DIR") || "/tmp"
    readonly property string _tabSelectPath: _runtimeDir + "/hyprcandy-launcher-tab"
    readonly property string _statePath: _home + "/.cache/hyprcandy/launcher.state"

    property bool visible: false
    property string lastTab: "launcher"
    // Tab currently shown; updated synchronously on open, refined once the
    // tab-select file has been read (async).
    property string activeTab: "launcher"
    // Icons-tab sub-mode (emoji | nerd), centralised so an external IPC request
    // can pick Emojis vs Glyphs. LauncherWindow binds its view to this.
    property string iconMode: "emoji"

    readonly property var tabs: ["launcher", "clipboard", "emoji"]

    signal opened
    signal closed

    function toggle() { visible ? close() : open("") }

    // tab: "" → honor env/tab-file/lastTab; explicit id → override all but
    // the tab-select file (external requests win, matching GJS).
    function open(tab: string) {
        // Revive the detached launcher process if it died (crash/kill): every
        // opener (bar IPC keybinds, dock start button) goes through here, so
        // keybinds keep working without a bar reload. -n (no-duplicate) exits
        // immediately when an instance is already running.
        Quickshell.execDetached(["qs", "-n", "-p",
            Quickshell.env("HOME") + "/.config/quickshell/bar/launcher-shell.qml"])
        const envTab = Quickshell.env("HYPRCANDY_LAUNCHER_TAB")
        // Validate every candidate against the live tab list: a legacy/external
        // request for a removed tab (websearch/agent) falls through instead of
        // leaving the launcher on a page that no longer exists.
        let t = (tab && tab.length && tabs.indexOf(tab) !== -1) ? tab
              : (envTab && tabs.indexOf(envTab) !== -1) ? envTab
              : (tabs.indexOf(lastTab) !== -1 ? lastTab : "launcher")
        activeTab = t
        visible = true
        _writeState()
        opened()
        _publish()
        // Async: if a tab-select file exists it wins, then gets unlinked.
        _tabFileView.reload()
    }

    // Open the Icons tab on a specific sub-mode (emoji/glyph* → Emojis,
    // nerd/glyph* → Glyphs). The launcher's view binds iconMode here, so the
    // segmented control and external requests stay in sync.
    function openIcons(mode: string) {
        iconMode = (mode === "nerd" || mode === "glyph" || mode === "glyphs") ? "nerd" : "emoji"
        open("emoji")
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

    // ── Cross-process sync (launcher detached into `qs -c launcher`) ───────
    // The bar process (IPC keybinds, DockWindow reveal coordination) and the
    // launcher process (the window itself) each instantiate this singleton;
    // a watched runtime JSON keeps visible/tab/iconMode identical in both.
    // Remote applies never re-publish (echo guard) and fire opened/closed on
    // visibility transitions so in-process Connections keep working.
    readonly property string _syncPath: _runtimeDir + "/hyprcandy-launcher-sync.json"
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
            if (s.iconMode === "nerd" || s.iconMode === "emoji") root.iconMode = s.iconMode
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
            visible: visible, activeTab: activeTab, lastTab: lastTab, iconMode: iconMode
        })
        _syncWriter.running = false
        _syncWriter.running = true
    }
}
