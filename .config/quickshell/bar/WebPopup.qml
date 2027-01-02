import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import QtQuick.Effects
import Quickshell
import Quickshell.Wayland
import Quickshell.Hyprland
import QtWebEngine
import Quickshell.Io

// ═══════════════════════════════════════════════════════════════════════════
//  WebPopup.port.qml — faithful 1:1 port of the launcher's web/ws subsystem.
//
//  STAGING file. Mirrors LauncherWindow.qml's websearch + agent/workspace tabs
//  block-for-block (source line refs kept inline as "L<n>"), transplanting the
//  established logic verbatim rather than re-designing it. Once verified it
//  replaces WebPopup.qml and web-shell.qml loads that.
//
//  Seam adaptations (process boundary only — behaviour is unchanged):
//    * win.tab        mirrors HCCWebState.activeTab (was HCCLauncherState)
//    * win.switchTab  routes to HCCWebState.setTab; there is no "launcher" tab
//                     in this popup, so the launcher's OFF→switchTab("launcher")
//                     becomes: switch to the other tab if it is ON, else stay on
//                     the current tab and show its dormant card.
//    * Config.prod*   sizes/radius (popup is drag-resized on all four edges,
//                     not dock-tied); startup-state files are popup-scoped so
//                     the (still web-capable) launcher and this popup never
//                     fight over one JSON until P3 removes web from the launcher.
//    * No searchRow / immersiveTab inset: the popup only ever hosts the two
//      immersive web tabs, so listFrame fills the card and the web frame is the
//      whole page (L5757 webFrame geometry already expressed via tabPill/
//      listFrame/pageArea/win.ip, all present here).
// ═══════════════════════════════════════════════════════════════════════════

Item {
    id: webScope

    // Themed item for the web-tab context menu (LauncherWindow L37-78, verbatim).
    // Menu uses its DECLARED MenuItem children as-is (the delegate property only
    // styles action-derived items), so the palette lives in this shared inline
    // component: cPrimary text and a 10% cPrimary hover tint; the cOnSecondary
    // surface comes from the Menu background.
    component WebMenuItem: MenuItem {
        id: wmi
        // Optional right-aligned accelerator (e.g. "Ctrl+V"); empty hides it,
        // so the page context menu items keep their label-only look.
        property string accel: ""
        // Zero-height when hidden: ListView keeps invisible delegates in
        // its layout, so collapsing them here makes the popup height track
        // only the options the current page actually offers.
        implicitHeight: visible ? 30 : 0
        // The Text below carries the only insets; the style's default
        // padding 6 would double them.
        padding: 0
        hoverEnabled: true
        opacity: enabled ? 1 : 0.4
        contentItem: Item {
            implicitHeight: 30
            Text {
                anchors { left: parent.left; verticalCenter: parent.verticalCenter }
                text: wmi.text
                color: Theme.cPrimary
                font.pixelSize: 12
                verticalAlignment: Text.AlignVCenter
                leftPadding: 10
                rightPadding: 14
            }
            Text {
                anchors { right: parent.right; verticalCenter: parent.verticalCenter }
                visible: wmi.accel !== ""
                text: wmi.accel
                color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.5)
                font.pixelSize: 10
                verticalAlignment: Text.AlignVCenter
                rightPadding: 14
            }
        }
        background: Rectangle {
            radius: 6
            color: wmi.hovered || wmi.highlighted
                   ? Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.1)
                   : "transparent"
        }
    }

    Variants {
        model: Quickshell.screens

        PanelWindow {
            id: win

            required property var modelData
            screen: modelData

            readonly property HyprlandMonitor monitor: Hyprland.monitorFor(win.screen)
            property bool monitorIsFocused: (Hyprland.focusedMonitor?.id === monitor?.id)

            visible: HCCWebState.visible && win.monitorIsFocused
            color: "transparent"

            WlrLayershell.namespace: "hyprcandy-web"
            WlrLayershell.layer: WlrLayer.Top
            // OnDemand so HTML <select> dropdowns (separate transient surfaces) can
            // grab keyboard focus; Exclusive makes the compositor deny the popup.
            WlrLayershell.keyboardFocus: WlrKeyboardFocus.OnDemand

            anchors { top: true; bottom: true; left: true; right: true }

            // ── Seam: tab model (mirrors launcher's win.tab over HCCWebState) ──
            property string tab: HCCWebState.activeTab
            readonly property bool immersiveTab: tab === "websearch" || tab === "agent"
            // Faithful port of the launcher's switchTab (LauncherWindow L3551-3574).
            // The web/ws lines are kept verbatim: leaving websearch saves its active
            // tab, the target backend is warmed, and -- critically -- syncWebSurface()
            // re-runs _syncViewVisibility() so the pooled SearXNG views go hidden once
            // win.tab !== "websearch" (otherwise they render through the workspace
            // tab). Only the launcher-only search/emoji/clipboard resets (query,
            // searchInput, _subTabQuery, pkgQuery, focusIdx, _hideMenu, _addToOpen,
            // ClipboardState, ensureGlyphData, glyph) are dropped: none exist here.
            // Seam: setTab routes to HCCWebState; there is no "launcher" tab.
            function switchTab(t) {
                if (t === "launcher") return          // no launcher tab in the popup
                if (win.tab === t) return
                if (win.tab === "websearch") win.webSaveActive()
                win.tab = t
                HCCWebState.setTab(t)
                if (t === "websearch" && win.webEnabled) win.webEnsureUp()
                if (t === "agent") win.agentEnsureUp()
                win.syncWebSurface()
                Qt.callLater(function() {
                    if (win.tab === "agent") { if (win.agentViewRef) win.agentViewRef.forceActiveFocus() }
                    else if (win.tab === "websearch") { if (win.activeView) win.activeView.forceActiveFocus() }
                })
            }

            // ── Shared style shorthands (L233-237) ───────────────────────────
            readonly property color wColor2: Qt.color(Theme.wallustColors?.color2
                                                      ?? Theme.cSecondary)
            readonly property color wColor3: Qt.color(Theme.wallustColors?.color3
                                                      ?? Theme.cErr)
            readonly property real ip: Config.prodInnerPadding

            // ══════════════════════════════════════════════════════════════
            //  Web-Search state (L336-431) — the persistent embedded SearXNG
            //  browser: tab/view pool, downloads, history, credentials,
            //  bookmarks, permissions, header, toggles.
            // ══════════════════════════════════════════════════════════════

            // ── Shared persistent profile (L376-431) ──
            readonly property string webUserAgent: "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/140.0.0.0 Safari/537.36"
            property WebEngineProfile webProfile: null
            property var _webProfileProto: null

            // QtWebEngine won't mkdir a nested persistent path — create the roots
            // up front so cookies/localStorage actually reach disk. (L368)
            Process {
                id: webStorageInitProc
                command: ["mkdir", "-p",
                          Config.home + "/.local/share/hyprcandy/webengine",
                          Config.home + "/.local/share/hyprcandy/webengine/Default",
                          Config.home + "/.cache/hyprcandy/webengine"]
                Component.onCompleted: running = true
            }
            // Held in an inert Component so Chromium does NOT boot at process
            // start; createObject()+instance() runs lazily in _ensureWebProfile.
            Component {
                id: webProfileProtoComp
                WebEngineProfilePrototype {
                    storageName: "hyprcandy-launcher"
                    persistentStoragePath: Config.home + "/.local/share/hyprcandy/webengine"
                    cachePath: Config.home + "/.cache/hyprcandy/webengine"
                    httpCacheType: WebEngineProfile.DiskHttpCache
                    persistentCookiesPolicy: WebEngineProfile.ForcePersistentCookies
                    httpCacheMaximumSize: 32 * 1024 * 1024
                }
            }
            // Downloads · notifications · history · permissions live on the profile.
            property var  webDownloads: []          // download records (active + finished)
            property var  _dlActive: []             // live QQuickWebEngineDownloadRequest refs
            property int  webActiveDownloads: 0
            property bool webShowDownloads: false
            property string webDownloadQuery: ""
            property string webDlFilter: "all"      // all | active | done | failed
            property var  webHistory: []            // { url, title, at } newest-first
            property bool webShowHistory: false
            property string webHistoryQuery: ""
            property var  _pendingPerms: []         // { permission, label, origin }

            property bool webShowError: false       // SearXNG-down overlay
            property bool webShowBookmarks: false
            property bool webShowCredentials: false
            property string webBookmarkQuery: ""
            property string webCredentialQuery: ""
            property var webCredOrigins: []

            // ── hcproxy lifecycle (L865-896) ──
            readonly property bool proxyOptIn:
                String(Quickshell.env("QTWEBENGINE_CHROMIUM_FLAGS") || "").indexOf("proxy-server") > -1
            property string _proxyWanted: ""
            Process { id: hcproxyStartProc; command: ["systemctl", "--user", "start", "hcproxy"] }
            Process { id: hcproxyStopProc;  command: ["systemctl", "--user", "stop", "hcproxy"] }
            Process { id: hcproxyRestartProc; command: ["systemctl", "--user", "restart", "hcproxy"] }
            function _syncProxy(want) {
                if (!win.proxyOptIn) return
                const next = want ? "on" : "off"
                if (win._proxyWanted === next) return
                win._proxyWanted = next
                if (want) hcproxyStartProc.running = true
                else hcproxyStopProc.running = true
            }

            // ── Formatting helpers (L433-489, 527-534) ──
            function _fmtBytes(b) {
                if (!b || b <= 0) return ""
                if (b < 1024) return b + " B"
                if (b < 1048576) return (b / 1024).toFixed(0) + " KB"
                if (b < 1073741824) return (b / 1048576).toFixed(1) + " MB"
                return (b / 1073741824).toFixed(2) + " GB"
            }
            function _fmtSpeed(bps) {
                if (!bps || bps <= 0) return ""
                return win._fmtBytes(bps) + "/s"
            }
            function _fmtEta(sec) {
                if (!sec || sec <= 0) return ""
                if (sec < 60) return Math.round(sec) + "s"
                if (sec < 3600) return Math.round(sec / 60) + " min"
                return (sec / 3600).toFixed(1) + " h"
            }
            function _dlReasonText(code, str) {
                switch (code) {
                case 0: return ""
                case 1: return "Failed"
                case 2: return "Access denied"
                case 3: return "No space left"
                case 5: return "File name too long"
                case 6: return "File too large"
                case 7: return "Virus detected"
                case 10: return "Transient error"
                case 11: return "Blocked"
                case 12: return "Security check failed"
                case 13: return "File too short"
                case 14: return "Hash mismatch"
                case 20: return "Network failed"
                case 21: return "Timed out"
                case 22: return "Disconnected"
                case 23: return "Server down"
                case 24: return "Invalid request"
                case 34: return "Unauthorized"
                case 35: return "Certificate problem"
                case 36: return "Forbidden"
                case 37: return "Server unreachable"
                case 40: return "Cancelled"
                default: return (str && String(str).length) ? String(str) : "Interrupted"
                }
            }
            function _dlHost(u) {
                if (!u) return ""
                const x = String(u)
                const m = x.match(/^[a-zA-Z][a-zA-Z0-9+.-]*:\/\/([^\/?#]+)/)
                return m ? m[1] : x
            }
            function _pathExists(p) {
                try {
                    const x = new XMLHttpRequest()
                    x.open("HEAD", "file://" + p, false)
                    x.send()
                    return x.status === 200
                } catch (_) { return false }
            }
            function _dlUniquePath(dir, name) {
                const base = (dir && String(dir).length) ? String(dir) : (Quickshell.env("HOME") + "/Downloads")
                try {
                    if (!win._pathExists(base + "/" + name)) return { dir: base, name: name }
                    const dot = name.lastIndexOf(".")
                    const stem = dot > 0 ? name.slice(0, dot) : name
                    const ext  = dot > 0 ? name.slice(dot) : ""
                    for (let n = 1; n < 1000; n++) {
                        const trial = stem + " (" + n + ")" + ext
                        if (!win._pathExists(base + "/" + trial))
                            return { dir: base, name: trial }
                    }
                } catch (_) {}
                return { dir: base, name: name }
            }
            function _dlCounts() {
                let a = 0
                for (let i = 0; i < win.webDownloads.length; i++)
                    if (win.webDownloads[i].state === "active" || win.webDownloads[i].state === "paused") a++
                win.webActiveDownloads = a
            }
            function _dlAggSpeed() {
                let s = 0
                for (let i = 0; i < win.webDownloads.length; i++) {
                    const r = win.webDownloads[i]
                    if (r.state === "active") s += (r.speed || 0)
                }
                return s
            }
            function _dlAdd(download) {
                if (!download) return
                const rec = {
                    id: download.id,
                    name: download.downloadFileName || download.suggestedFileName || "download",
                    dir: download.downloadDirectory || "",
                    url: download.url ? download.url.toString() : "",
                    host: win._dlHost(download.url),
                    total: download.totalBytes, recv: download.receivedBytes,
                    state: "active", at: Date.now(),
                    speed: 0, eta: 0, _pRecv: download.receivedBytes, _pAt: Date.now(),
                    kind: download.isSavePageDownload ? "page" : "file",
                    mime: download.mimeType || "",
                    reason: 0, reasonText: "",
                    path: ""
                }
                win.webDownloads = [rec].concat(win.webDownloads)
                win._dlActive = win._dlActive.concat([download])
                win._dlCounts()
            }
            function _dlSync(download) {
                if (!download) return
                const arr = win.webDownloads.slice()
                for (let i = 0; i < arr.length; i++) {
                    if (arr[i].id !== download.id) continue
                    const r = arr[i]
                    const now = Date.now()
                    r.recv = download.receivedBytes
                    r.total = download.totalBytes
                    if (download.downloadFileName) r.name = download.downloadFileName
                    if (download.downloadDirectory) r.dir = download.downloadDirectory
                    r.path = (r.dir && r.name) ? (r.dir + "/" + r.name) : ""
                    const dt = (now - (r._pAt || now)) / 1000
                    const dd = r.recv - (r._pRecv || 0)
                    if (dt > 0.3 && dd >= 0) {
                        const inst = dd / dt
                        r.speed = r.speed > 0 ? (r.speed * 0.6 + inst * 0.4) : inst
                        r._pRecv = r.recv; r._pAt = now
                    }
                    r.eta = (r.speed > 0 && r.total > r.recv) ? Math.round((r.total - r.recv) / r.speed) : 0
                    const st = download.state
                    if (st === 2) { r.state = "done"; r.speed = 0; r.eta = 0; r.recv = r.total || r.recv }
                    else if (st === 3) { r.state = "cancelled"; r.speed = 0; r.reasonText = "Cancelled" }
                    else if (st === 4) {
                        r.state = "interrupted"; r.speed = 0
                        r.reason = download.interruptReason
                        r.reasonText = win._dlReasonText(download.interruptReason, download.interruptReasonString)
                    }
                    else r.state = download.isPaused ? "paused" : "active"
                }
                win.webDownloads = arr
                win._dlCounts()
            }
            Timer {
                id: dlPollTimer
                interval: 300
                repeat: true
                running: win.webActiveDownloads > 0
                onTriggered: {
                    const act = []
                    for (let i = 0; i < win._dlActive.length; i++) {
                        const d = win._dlActive[i]
                        if (!d) continue
                        win._dlSync(d)
                        if (d.state === 0 || d.state === 1) act.push(d)
                    }
                    win._dlActive = act
                }
            }
            function clearFinishedDownloads() {
                win.webDownloads = win.webDownloads.filter(function (r) {
                    return r.state === "active" || r.state === "paused"
                })
                win._dlCounts()
            }
            function removeDownload(id) {
                win.webDownloads = win.webDownloads.filter(function (r) { return r.id !== id })
                win._dlActive = win._dlActive.filter(function (d) { return !d || d.id !== id })
                win._dlCounts()
            }
            function cancelDownload(id) {
                for (let i = 0; i < win._dlActive.length; i++) {
                    const d = win._dlActive[i]
                    if (d && d.id === id) {
                        try { d.cancel() } catch (_) {}
                        win._dlSync(d)
                        return
                    }
                }
            }
            function retryDownload(rec) {
                if (rec && rec.url) win.webNewTab(rec.url, true, win.activeView ? win.activeView.tabId : -1)
            }
            Process {
                id: revealProc
                property string _path: ""
                command: ["xdg-open", revealProc._path]
            }
            function revealDownload(rec) {
                if (!rec) return
                const dir = rec.dir || (Quickshell.env("HOME") + "/Downloads")
                revealProc._path = dir
                if (!revealProc.running) revealProc.running = true
            }
            function openDownloadFile(rec) {
                if (!rec) return
                const p = rec.path || (rec.dir && rec.name ? rec.dir + "/" + rec.name : "")
                if (!p) { win.revealDownload(rec); return }
                revealProc._path = p
                if (!revealProc.running) revealProc.running = true
            }

            // ── History (L660-677) ──
            function _histAdd(url, title) {
                if (!url) return
                const u = String(url)
                if (u === "about:blank") return
                const h = win.webHistory
                if (h.length && h[0].url === u) {
                    const hh = h.slice()
                    hh[0] = { url: u, title: title || hh[0].title || u, at: Date.now() }
                    win.webHistory = hh
                    return
                }
                let hh2 = [{ url: u, title: title || u, at: Date.now() }].concat(h)
                if (hh2.length > 200) hh2 = hh2.slice(0, 200)
                win.webHistory = hh2
            }
            function clearWebHistory() { win.webHistory = [] }
            function removeWebHistory(u) { win.webHistory = win.webHistory.filter(function (r) { return r.url !== u }) }

            // ── Permission handling (L679-726) ──
            function _permLabel(t) {
                switch (t) {
                case 1: return "your microphone"
                case 2: return "your camera"
                case 3: return "your camera and microphone"
                case 4: return "your screen"
                case 5: return "your screen and audio"
                case 6: return "mouse lock"
                case 7: return "notifications"
                case 8: return "your location"
                case 9: return "the clipboard"
                case 10: return "local fonts"
                default: return "this feature"
                }
            }
            function _handlePermission(permission) {
                if (!permission || !permission.isValid) return
                const t = permission.permissionType
                if (t === 7 || t === 6 || t === 10) { permission.grant(); return }
                if (t === 0) { permission.deny(); return }
                const o = permission.origin
                const host = o ? (o.host || "") : ""
                if (t === 9 && (host === "127.0.0.1" || host === "localhost"
                        || host === "[::1]" || host === "::1")) { permission.grant(); return }
                const origin = o ? (o.host || o.toString()) : ""
                win._pendingPerms = win._pendingPerms.concat([
                    { permission: permission, label: win._permLabel(t), origin: origin }
                ])
            }
            function _resolvePerm(index, allow) {
                const q = win._pendingPerms
                if (index < 0 || index >= q.length) return
                const p = q[index].permission
                try { if (allow) p.grant(); else p.deny() } catch (_) {}
                win._pendingPerms = q.filter(function (_, i) { return i !== index })
            }

            // Profile signal hooks (L728-760). Bound once webProfile resolves.
            property var _profileConn: null
            function _hookProfile() {
                if (!win.webProfile) return
                win.webProfile.downloadRequested.connect(function (download) {
                    if (!download) return
                    const dir = download.downloadDirectory || (Quickshell.env("HOME") + "/Downloads")
                    const nm  = download.downloadFileName || download.suggestedFileName || "download"
                    const up  = win._dlUniquePath(dir, nm)
                    try {
                        download.downloadDirectory = up.dir
                        download.downloadFileName = up.name
                    } catch (_) {}
                    download.accept()
                    win._dlAdd(download)
                })
                win.webProfile.downloadFinished.connect(function (download) { win._dlSync(download) })
                win.webProfile.presentNotification.connect(function (notification) {
                    const o = notification.origin
                    const host = o ? (o.host || o.toString()) : ""
                    NotificationsState.addNotification({
                        appName: host || "Web",
                        summary: notification.title || host || "Website notification",
                        body: notification.message || "",
                        icon: "web", category: "web", urgency: 1,
                        _sourceUrl: o ? o.toString() : ""
                    })
                })
            }

            // ── _ensureWebProfile (L762-863) ──
            function _ensureWebProfile() {
                if (!win.webProfile) {
                    if (!win._webProfileProto)
                        win._webProfileProto = webProfileProtoComp.createObject(win)
                    win.webProfile = win._webProfileProto.instance()
                    try { win.webProfile.httpUserAgent = win.webUserAgent } catch (_) {}
                    win._hookProfile()
                }
                return win.webProfile
            }
            function _webClearCache() {
                if (win.webProfile) win.webProfile.clearHttpCache()
            }

            // ── SearXNG service lifecycle (L2850-3110) ──
            readonly property string searxBase: "http://127.0.0.1:8080"
            readonly property bool webOnSearx: (win.webRev, win.tab === "websearch"
                && !!(win.activeView) && String(win.activeView.url || "").indexOf(win.searxBase) === 0)
            property bool searxDown: false
            property bool searxDockerAutoStarted: false
            property bool searxDockerStarting: false
            property bool _searxAutoDone: false
            property bool _webReloadOnReady: false
            property bool _webResolved: false

            Process {
                id: healthProc
                property var _cb: null
                command: ["curl", "-s", "-o", "/dev/null", "-w", "%{http_code}",
                          "--max-time", "4", win.searxBase + "/search?q=ping&format=json"]
                stdout: StdioCollector {
                    onStreamFinished: {
                        const ok = text.trim() === "200"
                        const cb = healthProc._cb
                        healthProc._cb = null
                        healthProc.running = false
                        if (cb) cb(ok)
                    }
                }
            }
            function checkSearxHealth(cb) {
                healthProc._cb = cb
                healthProc.running = false
                healthProc.running = true
            }
            Process {
                id: dockerProc
                property string _action: "start"
                command: [Config.barDir + "/scripts/hyprcandy-docker.sh", dockerProc._action]
                onExited: {
                    if (dockerProc._action === "start") { healthRetry.attempts = 0; healthRetry.restart() }
                    dockerProc.running = false
                }
            }
            Process {
                id: searxAutoProc
                command: [Config.barDir + "/scripts/hyprcandy-docker.sh", "autostart"]
                stdout: StdioCollector {
                    onStreamFinished: {
                        const out = text.trim()
                        if (out === "running" || out === "already_running") {
                            win._searxAutoDone = true
                            if (win.tab === "websearch") { healthRetry.attempts = 0; healthRetry.restart() }
                        } else if (out === "no_image") {
                            win._searxAutoDone = true
                        }
                    }
                }
                onExited: searxAutoProc.running = false
            }
            Timer {
                id: searxPerpetual
                interval: 3000
                repeat: true
                running: win.webEnabled && win.visible && win._webResolved && !win._searxAutoDone
                property int tries: 0
                onTriggered: {
                    if (!win.webEnabled || win._searxAutoDone || ++tries > 40) { stop(); return }
                    win.searxAutoStart()
                }
            }
            function searxAutoStart() {
                if (!win.webEnabled || !win._webResolved) return
                if (win._searxAutoDone) return
                if (NetworkState.netType === "offline") return
                if (searxAutoProc.running) return
                searxAutoProc.running = false
                searxAutoProc.running = true
            }
            Timer {
                id: healthRetry
                interval: 800
                repeat: true
                property int attempts: 0
                onTriggered: {
                    win.checkSearxHealth(function (ok) {
                        if (ok) {
                            healthRetry.stop()
                            win.searxDockerStarting = false
                            win.searxDockerAutoStarted = true
                            win.searxDown = false
                            const t = win._activeTabObj()
                            if (win.tab === "websearch" && win.webEnabled && t) {
                                if (win._webReloadOnReady
                                        || (String(t.url || "").indexOf(win.searxBase) === 0
                                            && (win.webShowError || !win.activeView || !t.title
                                                || String(t.title).indexOf("127.0.0.1") === 0))) {
                                    win._webReloadOnReady = false
                                    win.webNavigateActive(t.url || win.searxBase)
                                } else {
                                    win.syncWebSurface()
                                }
                            }
                            win.webShowError = false
                        } else if (healthRetry.attempts >= 90 || win.tab !== "websearch") {
                            healthRetry.stop()
                            win.searxDockerStarting = false
                            win.searxDown = true
                        } else {
                            healthRetry.attempts++
                        }
                    })
                }
            }
            function searxStartDocker() {
                if (win.searxDockerStarting) return
                win.searxDockerStarting = true
                dockerProc._action = "start"
                dockerProc.running = false
                dockerProc.running = true
            }
            function webOpenExternal(url) {
                if (url) Quickshell.execDetached(["xdg-open", String(url)])
            }
            function webEnsureUp() {
                win._ensureWebProfile()
                win._syncProxy(true)
                win.checkSearxHealth(function (ok) {
                    if (ok) {
                        win.searxDown = false
                        const t = win._activeTabObj()
                        if (win._webReloadOnReady && t) {
                            win._webReloadOnReady = false
                            win.webNavigateActive(t.url || win.searxBase)
                        } else if (win.webShowError && t
                                && String(t.url || "").indexOf(win.searxBase) === 0) {
                            win.webNavigateActive(win.searxBase)
                        }
                        win.webShowError = false
                        win.syncWebSurface()
                    } else {
                        win.searxStartDocker()
                    }
                })
            }

            // ── Web-Search tab policy (L910-1034, popup-scoped file) ──
            readonly property string webStatePath: Config.home
                + "/.local/share/hyprcandy/websearch-popup-startup-state.json"
            property bool webEnabled: true
            property bool webAdBlockEnabled: true
            property string webAdBlockScript: ""
            property string webSabrKillScript: ""

            readonly property string webMediaErrorProbe: "(function(){if(window.__HCMMEDIA_INSTALLED)return;window.__HCMMEDIA_INSTALLED=1;var CODE={1:'ABORTED',2:'NETWORK',3:'DECODE',4:'SRC_NOT_SUPPORTED'};function push(el,ev){var rec={ev:ev,t:Math.round(el.currentTime*10)/10,rs:el.readyState,ns:el.networkState,p:el.paused?1:0,v:document.visibilityState,at:Date.now()};(el.__HCMMEDIA_H=el.__HCMMEDIA_H||[]).push(rec);if(el.__HCMMEDIA_H.length>10)el.__HCMMEDIA_H.shift();}function emitError(el){try{var e=el.error||{};var o={ev:'error',code:e.code||0,cn:CODE[e.code]||'',msg:e.message||'',src:String(el.currentSrc||el.src||'').slice(0,140),dur:isFinite(el.duration)?Math.round(el.duration):0,u:String(location.href).slice(0,160),hist:el.__HCMMEDIA_H||[]};console.error('[HCMMEDIA]'+JSON.stringify(o));}catch(_){}}function attach(el){if(el.__HCMMEDIA_ON)return;el.__HCMMEDIA_ON=1;['play','playing','pause','waiting','stalled','suspend','ended','seeked','loadstart'].forEach(function(t){el.addEventListener(t,function(){push(el,t);},true);});el.addEventListener('error',function(){push(el,'error');emitError(el);},true);}function scan(){document.querySelectorAll('video,audio').forEach(attach);}var mo=new MutationObserver(scan);mo.observe(document,{childList:true,subtree:true});scan();if(document.readyState==='loading')document.addEventListener('DOMContentLoaded',scan,{once:true});})();"
            readonly property string webHotkeyBridge: "(function(){if(window!==window.top||window.__hcHotkeyPatched)return;window.__hcHotkeyPatched=1;document.addEventListener('keydown',function(e){if(!e.ctrlKey||e.altKey||e.metaKey)return;var k=(e.key||'').toLowerCase();if(k==='n'){e.preventDefault();console.log('__HC_NEWTAB__');}else if(k==='w'){e.preventDefault();console.log('__HC_CLOSETAB__');}},true);})();"

            FileView {
                id: webStateFile
                path: win.webStatePath
                watchChanges: false
                onLoaded: {
                    win.webEnabled = win.readWebStartupState()
                    win.webAdBlockEnabled = win.readAdBlockState()
                    win._webResolved = true
                    for (var k in win._views) {
                        var v = win._views[k]
                        if (v && win._applyUserScripts(v)) v.reload()
                    }
                    if (win.webEnabled && win.visible && win._webResolved) win.webEnsureUp()
                    else if (!win.webEnabled) win._syncProxy(false)
                }
                onLoadFailed: {
                    win.webEnabled = true
                    win.webAdBlockEnabled = true
                    win._webResolved = true
                    if (win.visible) win.webEnsureUp()
                }
                Component.onCompleted: reload()
            }

            FileView {
                id: adBlockScriptFile
                path: Config.barDir + "/scripts/webscripts/adblock.js"
                watchChanges: false
                onLoaded: {
                    win.webAdBlockScript = adBlockScriptFile.text() || ""
                    for (var k in win._views) {
                        var v = win._views[k]
                        if (v && win._applyUserScripts(v)) v.reload()
                    }
                }
                Component.onCompleted: reload()
            }
            FileView {
                id: sabrKillScriptFile
                path: Config.barDir + "/scripts/webscripts/sabrkill.js"
                watchChanges: false
                onLoaded: {
                    win.webSabrKillScript = sabrKillScriptFile.text() || ""
                    for (var k in win._views) {
                        var v = win._views[k]
                        if (v && win._applyUserScripts(v)) v.reload()
                    }
                }
                Component.onCompleted: reload()
            }

            Process {
                id: webWriteProc
                property string _content: "{\"enabled\":true}\n"
                command: ["python3", "-c",
                          "import sys,os; d=os.path.dirname(sys.argv[1]); os.makedirs(d,exist_ok=True); "
                          + "open(sys.argv[1]+'.tmp','w').write(sys.argv[2]); "
                          + "os.replace(sys.argv[1]+'.tmp', sys.argv[1])",
                          win.webStatePath, webWriteProc._content]
            }
            function writeWebStartupState() {
                webWriteProc._content = JSON.stringify({ enabled: !!win.webEnabled, adblock: !!win.webAdBlockEnabled }) + "\n"
                webWriteProc.running = false
                webWriteProc.running = true
            }
            function readWebStartupState() {
                try {
                    const t = webStateFile.text()
                    if (!t) return true
                    const o = JSON.parse(t)
                    return (o && typeof o.enabled === "boolean") ? o.enabled : true
                } catch (e) { return true }
            }
            function readAdBlockState() {
                try {
                    const t = webStateFile.text()
                    if (!t) return true
                    const o = JSON.parse(t)
                    return (o && typeof o.adblock === "boolean") ? o.adblock : true
                } catch (e) { return true }
            }

            // ── Web tab policy toggle (L1117-1150, popup OFF-branch adapted) ──
            function webToggleEnabled() {
                const next = !win.webEnabled
                win.webEnabled = next
                win.writeWebStartupState()
                if (next) {
                    win._searxAutoDone = false
                    win._webReloadOnReady = true
                    if (win.tab !== "websearch") win.switchTab("websearch")
                    else win.webEnsureUp()
                } else {
                    win._webReloadOnReady = false
                    win._destroyAllViews()
                    win.webTabs = [{ url: win.searxBase, title: "", _id: win._nextTabId++,
                                     media: "None", muted: false, icon: "" }]
                    win.activeWebTab = 0
                    win._setActiveView(null)
                    win._webTouch()
                    win._webClearCache()
                    win._syncProxy(false)
                    win.webShowError = false
                    win.searxDown = false
                    win.webShowBookmarks = false
                    win._searxAutoDone = false
                    searxPerpetual.stop()
                    healthRetry.stop()
                    dockerProc._action = "stop"
                    dockerProc.running = false
                    dockerProc.running = true
                    win._maybeTeardownWebEngine()
                    // Popup seam: no launcher tab. Other tab ON -> go there; else stay (dormant).
                    if (win.tab === "websearch" && win.wsEnabled) win.switchTab("agent")
                }
            }

            // ── Per-tab view pool (L1168-1300) ──
            property var webTabs: [{ url: searxBase, title: "", _id: 1 }]
            property int activeWebTab: 0
            property int webRev: 0
            property var activeView: null
            property var agentViewRef: null
            property var _views: ({})
            property int _nextTabId: 2
            property int webFullscreenTabId: -1
            readonly property int tabFloorW: 64
            readonly property int tabCeilW: 170
            function _tabW(n, avail) {
                const gap = 4
                const per = (avail - gap * Math.max(0, n - 1)) / Math.max(1, n)
                return Math.max(win.tabFloorW, Math.min(win.tabCeilW, Math.floor(per)))
            }

            readonly property string webMediaProbeJs: "(function(){var e=document.querySelectorAll('video,audio'),p=0,q=0,m=0;for(var i=0;i<e.length;i++){var x=e[i];if(x.ended||!(x.currentSrc||x.src))continue;if(x.paused){q++}else{p++;if(x.muted||x.volume===0)m++}}try{if(navigator.mediaSession&&navigator.mediaSession.playbackState==='playing')p++}catch(err){}return JSON.stringify({p:p,q:q,m:m})})()"
            readonly property string webIconProbeJs: "(function(){var o=[];var l=document.querySelectorAll('link[rel~=\"icon\"],link[rel=\"shortcut icon\"],link[rel=\"apple-touch-icon\"],link[rel=\"mask-icon\"]');for(var i=0;i<l.length;i++){var h=l[i].href;if(!h)continue;o.push({h:h,s:l[i].getAttribute('sizes')||'',r:(l[i].getAttribute('rel')||'').toLowerCase()})}return JSON.stringify({links:o,origin:location.origin})})()"
            function _pickIconUrl(o) {
                if (!o) return ""
                const links = o.links || []
                let best = "", bestPx = -1
                for (let i = 0; i < links.length; i++) {
                    const l = links[i], s = String(l.s || "")
                    let px
                    const m = s.match(/(\d+)\s*[xX]\s*(\d+)/)
                    if (m) px = parseInt(m[1], 10)
                    else if (/any/i.test(s)) px = 512
                    else if (String(l.r || "").indexOf("apple") > -1) px = 180
                    else px = 32
                    if (px > bestPx) { bestPx = px; best = String(l.h) }
                }
                if (best) return best
                return o.origin ? (String(o.origin) + "/favicon.ico") : ""
            }
            function _onMediaProbe(id, res) {
                const t = win._tabById(id)
                if (!t) return
                let o = null
                try { o = JSON.parse(res) } catch (e) { return }
                if (!o) return
                const st = o.p > 0 ? "Playing" : (o.q > 0 ? "Paused" : "None")
                const mu = o.p > 0 && o.m === o.p
                if (t.media !== st || t.muted !== mu) {
                    t.media = st; t.muted = mu; win.webRev++
                }
            }
            function _onIconProbe(id, res) {
                const t = win._tabById(id)
                if (!t) return
                let o = null
                try { o = JSON.parse(res) } catch (e) { return }
                const u = win._pickIconUrl(o)
                if (u && u !== t.icon) { t.icon = u; win.webRev++ }
            }
            function _probeView(v) {
                if (!v || v.loading) return
                const id = v.tabId
                if (id === undefined || id < 0) return
                v.runJavaScript(win.webMediaProbeJs, function (r) { win._onMediaProbe(id, r) })
                v.runJavaScript(win.webIconProbeJs, function (r) { win._onIconProbe(id, r) })
            }
            function _probeAllTabs() {
                for (const k in win._views) {
                    const v = win._views[k]
                    if (v) win._probeView(v)
                }
            }
            Timer {
                id: webProbeTimer
                interval: 1200
                repeat: true
                running: win.visible && win.tab === "websearch" && win.webEnabled
                onTriggered: win._probeAllTabs()
            }

            // ── chrome tooltip (L1320-1377) ──
            property string chromeTipText: ""
            property Item chromeTipItem: null
            property bool chromeTipShown: false
            property var chromeTipOwner: null
            property var chromeHotItem: null
            function _chromeTipShow(t, item, owner) {
                chromeTipGrace.stop()
                win.chromeTipText = t
                win.chromeTipItem = item
                win.chromeTipOwner = owner !== undefined ? owner : item
                win.chromeHotItem = item
                if (win.chromeTipShown) { chromeTipPend.stop(); return }
                chromeTipPend.restart()
            }
            function _chromeTipHide(item, owner) {
                if (owner !== undefined && win.chromeTipOwner !== owner) return
                if (item !== undefined && win.chromeTipItem !== item) return
                chromeTipPend.stop()
                chromeTipGrace.restart()
            }
            Timer {
                id: chromeTipPend
                interval: 450
                onTriggered: win.chromeTipShown = win.chromeTipText.length > 0
            }
            Timer {
                id: chromeTipGrace
                interval: 140
                onTriggered: {
                    win.chromeTipShown = false
                    win.chromeTipText = ""
                    win.chromeTipItem = null
                    win.chromeTipOwner = null
                    win.chromeHotItem = null
                }
            }

            // ── CTRL+N / CTRL+W (L1392-1417) ──
            property real _hotkeyNewAt: 0
            property real _hotkeyCloseAt: 0
            function webHotkey(kind) {
                const now = Date.now()
                if (kind === "new") {
                    if (now - win._hotkeyNewAt < 250) return
                    win._hotkeyNewAt = now
                    win.webNewTab("")
                } else {
                    if (now - win._hotkeyCloseAt < 250) return
                    win._hotkeyCloseAt = now
                    win.webCloseActiveTab()
                }
            }
            Shortcut {
                sequence: "Ctrl+N"
                context: Qt.ApplicationShortcut
                enabled: win.visible && win.tab === "websearch" && win.webEnabled
                onActivated: win.webHotkey("new")
            }
            Shortcut {
                sequence: "Ctrl+W"
                context: Qt.ApplicationShortcut
                enabled: win.visible && win.tab === "websearch" && win.webEnabled
                onActivated: win.webHotkey("close")
            }

            readonly property string webUserScriptSource: "try{if(!/(^|\\.)accounts\\.google\\.com$/i.test(location.hostname)){var B=[{brand:'Not_A Brand',version:'8'},{brand:'Chromium',version:'140'},{brand:'Google Chrome',version:'140'}];var U=\"" + webUserAgent + "\";var A=U.replace(/^Mozilla\\//,'');Object.defineProperty(navigator,'userAgent',{configurable:true,get:function(){return U;}});Object.defineProperty(navigator,'appVersion',{configurable:true,get:function(){return A;}});Object.defineProperty(navigator,'userAgentData',{configurable:true,get:function(){return {brands:B,mobile:false,platform:'Linux',getHighEntropyValues:function(){return Promise.resolve({brands:B,mobile:false,platform:'Linux',platformVersion:'6.5.0',architecture:'x86',bitness:'64',model:'',uaFullVersion:'140.0.0.0',fullVersionList:B});}};}});}}catch(e){}"

            // ── tab/view helpers (L1430-1537) ──
            function _webTouch() { win.webTabs = win.webTabs.slice(); win.webRev++ }
            function _activeTabObj() { return win.webTabs[win.activeWebTab] || null }
            function _tabById(id) {
                for (var i = 0; i < win.webTabs.length; i++)
                    if (win.webTabs[i]._id === id) return win.webTabs[i]
                return null
            }
            function _tabIndexById(id) {
                for (var i = 0; i < win.webTabs.length; i++)
                    if (win.webTabs[i]._id === id) return i
                return -1
            }
            function _insertTab(tab, openerId) {
                let anchor = (openerId === undefined || openerId === null) ? -1 : openerId
                const chained = anchor >= 0
                let i = win._tabIndexById(anchor)
                if (i < 0) {
                    const a = win._activeTabObj()
                    anchor = a ? a._id : -1
                    i = win._tabIndexById(anchor)
                }
                let at = i >= 0 ? i + 1 : win.webTabs.length
                while (chained && at < win.webTabs.length
                       && win.webTabs[at].openedFrom === anchor) at++
                tab.openedFrom = anchor
                win.webTabs.splice(at, 0, tab)
                if (at <= win.activeWebTab) win.activeWebTab++
                return at
            }
            function _setActiveView(v) { win.activeView = v; win.webRev++ }
            function _urlBarText() {
                return (win.activeView && win.activeView.url)
                       ? win.activeView.url.toString() : win.searxBase
            }
            function _urlDisplayText() {
                const u = win._urlBarText()
                if (!u || u === "about:blank") return ""
                return u.replace(/^https?:\/\//, "").replace(/\/$/, "")
            }
            function _applyUserScripts(v) {
                if (!v) return false
                var src = win.webUserScriptSource
                if (win.webHotkeyBridge && win.webHotkeyBridge.length)
                    src += "\n;" + win.webHotkeyBridge
                if (win.webSabrKillScript && win.webSabrKillScript.length)
                    src += "\n;" + win.webSabrKillScript
                if (win.webMediaErrorProbe && win.webMediaErrorProbe.length)
                    src += "\n;" + win.webMediaErrorProbe
                if (win.webAdBlockEnabled && win.webAdBlockScript && win.webAdBlockScript.length)
                    src += "\n;" + win.webAdBlockScript
                if (v._hcAppliedSrc === src) return false
                v._hcAppliedSrc = src
                v.userScripts.collection = [{
                    name: "hyprcandy-inject", sourceCode: src,
                    injectionPoint: 2, worldId: 0, runsOnSubFrames: true
                }]
                return true
            }
            function webToggleAdBlock() {
                win.webAdBlockEnabled = !win.webAdBlockEnabled
                win.writeWebStartupState()
                for (var k in win._views) {
                    var v = win._views[k]
                    if (v && win._applyUserScripts(v)) v.reload()
                }
                win.webRev++
            }

            // ── resume-from-sleep recovery (L1559-1596) ──
            Timer {
                id: sleepRecoveryTimer
                interval: 1500
                onTriggered: {
                    if (win.webEnabled) {
                        if (win.proxyOptIn) hcproxyRestartProc.running = true
                        for (var k in win._views) {
                            var v = win._views[k]
                            if (v) v.reload()
                        }
                        win.webRev++
                    }
                    if (win.wsEnabled && win.agentViewRef && win.agentReady) win.agentViewRef.reload()
                }
            }
            Process {
                id: sleepResumeWatch
                running: win.webEnabled || win.wsEnabled
                command: ["bash", "-c",
                    "gdbus monitor --system --dest org.freedesktop.login1 " +
                    "--object-path /org/freedesktop/login1 2>/dev/null"]
                stdout: SplitParser {
                    splitMarker: "\n"
                    onRead: function (line) {
                        if (line.indexOf("PrepareForSleep[false]") > -1) sleepRecoveryTimer.restart()
                    }
                }
            }

            // ── view pool create/destroy/visibility (L1599-1686) ──
            function _ensureView(tab) {
                if (!tab) return null
                if (!win.webProfile) return null
                var id = tab._id
                var v = win._views[id]
                if (!v) {
                    if (!webViewContainer || !tabViewProto) return null
                    v = tabViewProto.createObject(webViewContainer, { tabId: id })
                    if (!v) return null
                    win._views[id] = v
                    v.url = (tab.url && tab.url.length) ? tab.url : win.searxBase
                }
                return v
            }
            function _destroyView(id) {
                var v = win._views[id]
                if (!v) return
                if (win.webFullscreenTabId === id) win.webFullscreenTabId = -1
                v.visible = false
                v.destroy()
                delete win._views[id]
            }
            function _destroyAllViews() {
                for (var k in win._views) { if (win._views[k]) win._views[k].destroy() }
                win._views = ({})
                win.webFullscreenTabId = -1
            }
            function _syncViewVisibility() {
                var t = win._activeTabObj()
                var activeId = t ? t._id : -1
                var onWeb = (win.visible && win.tab === "websearch")
                for (var i = 0; i < win.webTabs.length; i++) {
                    var tid = win.webTabs[i]._id
                    var v = win._views[tid]
                    if (!v) continue
                    var isActive = (tid === activeId && win.tab === "websearch")
                    v.visible = isActive
                    if (isActive && onWeb && v.lifecycleState !== WebEngineView.LifecycleState.Active) {
                        try { v.lifecycleState = WebEngineView.LifecycleState.Active } catch (_) {}
                    }
                }
                var av = activeId >= 0 ? (win._views[activeId] || null) : null
                if (av !== win.activeView) win._setActiveView(av)
                if (Object.keys(win._views).length > 0) webFreezeTimer.restart()
            }
            Timer {
                id: webFreezeTimer
                interval: 45000
                repeat: false
                onTriggered: win._freezeInactiveWebViews()
            }
            function _freezeInactiveWebViews() {
                var t = win._activeTabObj()
                var activeId = (win.visible && win.tab === "websearch" && t) ? t._id : -1
                var probe = "(function(){try{var vs=document.querySelectorAll('video,audio');"
                          + "for(var i=0;i<vs.length;i++){var x=vs[i];"
                          + "if(!x.ended&&(x.currentSrc||x.src))return true}return false"
                          + "}catch(_){return false}})()"
                var ids = Object.keys(win._views)
                for (var i = 0; i < ids.length; i++) {
                    var idNum = Number(ids[i])
                    if (idNum === activeId) continue
                    var v = win._views[ids[i]]
                    if (!v || v.recentlyAudible) continue
                    if (v.lifecycleState === WebEngineView.LifecycleState.Frozen) continue
                    ;(function (view, vid) {
                        try {
                            view.runJavaScript(probe, function (hasMedia) {
                                if (hasMedia || view.recentlyAudible) return
                                var cur = win._activeTabObj()
                                var curActive = (win.visible && win.tab === "websearch" && cur) ? cur._id : -1
                                if (vid === curActive) return
                                try { view.lifecycleState = WebEngineView.LifecycleState.Frozen } catch (_) {}
                            })
                        } catch (_) {}
                    })(v, idNum)
                }
            }
            function _syncActiveView() { Qt.callLater(function () { win._syncViewVisibility() }) }

            // ── per-view signal handlers (L1689-1806) ──
            function _onViewLoad(id, loadRequest) {
                const dest = String(loadRequest.url ? loadRequest.url.toString() : "")
                const t = win._tabById(id)
                if (t && dest && dest !== "about:blank") t.url = dest
                if (win._activeTabObj() && win._activeTabObj()._id === id) {
                    const err = (loadRequest.status === WebEngineView.LoadFailedStatus)
                    if (err && dest.indexOf(win.searxBase) === 0) win.webShowError = true
                    else if (loadRequest.status === WebEngineView.LoadSucceededStatus || dest.indexOf(win.searxBase) !== 0) win.webShowError = false
                }
                if (loadRequest.status === WebEngineView.LoadSucceededStatus) {
                    const tv = win._views[id]
                    if (tv) {
                        tv.runJavaScript(`(function(){
                            if (window.__hcTipPatched) return;
                            window.__hcTipPatched = true;
                            var tipTimer = null;
                            document.addEventListener('mouseover', function(e) {
                                var el = e.target && e.target.closest ? e.target.closest('[title], [data-hc-tip]') : null;
                                if (!el) { clearTimeout(tipTimer); console.log('__HC_TIP_HIDE__'); return; }
                                if (el.hasAttribute('title')) {
                                    var raw = el.getAttribute('title') || '';
                                    if (raw) el.setAttribute('data-hc-tip', raw);
                                    el.removeAttribute('title');
                                }
                                var tip = el.getAttribute('data-hc-tip') || '';
                                if (!tip) { clearTimeout(tipTimer); console.log('__HC_TIP_HIDE__'); return; }
                                clearTimeout(tipTimer);
                                var x = e.clientX, y = e.clientY;
                                tipTimer = setTimeout(function() {
                                    console.log('__HC_TIP__' + JSON.stringify({ t: tip, x: x, y: y }));
                                }, 320);
                            }, true);
                            document.addEventListener('mouseout', function() {
                                clearTimeout(tipTimer);
                                console.log('__HC_TIP_HIDE__');
                            }, true);
                            document.addEventListener('mousedown', function() {
                                clearTimeout(tipTimer);
                                console.log('__HC_TIP_HIDE__');
                            }, true);
                            document.addEventListener('scroll', function() {
                                clearTimeout(tipTimer);
                                console.log('__HC_TIP_HIDE__');
                            }, true);
                        })();`)
                    }
                }
                if (loadRequest.status === WebEngineView.LoadSucceededStatus) {
                    const pv = win._views[id]
                    if (pv) Qt.callLater(function () { win._probeView(pv) })
                }
                if (loadRequest.status === WebEngineView.LoadSucceededStatus && dest.indexOf(win.searxBase) === 0) {
                    const tv = win._views[id]
                    if (tv) {
                        tv.runJavaScript(`(function(){
                            if (window.__hcSelectPatched) return;
                            window.__hcSelectPatched = true;
                            var seq = 0;
                            function emitSelect(sel) {
                                if (!sel.dataset.hcSelId) sel.dataset.hcSelId = 'hc_sel_' + (++seq);
                                var r = sel.getBoundingClientRect();
                                var opts = Array.prototype.map.call(sel.options, function(o, i) {
                                    return { i: i, t: (o.textContent || '').trim(), s: o.selected };
                                });
                                console.log('__HC_SELECT__' + JSON.stringify({
                                    id: sel.dataset.hcSelId,
                                    x: r.left, y: r.bottom, w: r.width,
                                    selectedIndex: sel.selectedIndex,
                                    opts: opts
                                }));
                            }
                            document.addEventListener('mousedown', function(e) {
                                var sel = e.target && e.target.closest ? e.target.closest('select') : null;
                                if (!sel) return;
                                e.preventDefault();
                                e.stopPropagation();
                                sel.focus();
                                emitSelect(sel);
                            }, true);
                            document.addEventListener('keydown', function(e) {
                                var sel = e.target && e.target.tagName === 'SELECT' ? e.target : null;
                                if (!sel) return;
                                if (e.key === ' ' || e.key === 'Enter' || e.key === 'ArrowDown') {
                                    e.preventDefault();
                                    e.stopPropagation();
                                    emitSelect(sel);
                                }
                            }, true);
                        })();`)
                    }
                }
                win.webRev++
            }
            function _onViewTitle(id, title) {
                const t = win._tabById(id); if (t) t.title = title; win.webRev++
            }
            function _onViewUrl(id, url) {
                const t = win._tabById(id); if (t && url) t.url = url.toString(); win.webRev++
                if (url) win._histAdd(url.toString(), t ? t.title : "")
            }
            function _onViewFullScreen(id, request) {
                const v = win._views[id]
                if (!v) { request.reject(); return }
                request.accept()
                win.webFullscreenTabId = request.toggleOn ? id : -1
                win.webRev++
            }

            // ── tab management (L1938-2132) ──
            function webNavigateActive(url) {
                const u = String(url ?? win.searxBase)
                const t = win._activeTabObj()
                if (t) t.url = u
                const v = t ? win._views[t._id] : win.activeView
                if (v) v.url = u
                else win.syncWebSurface()
            }
            function webSaveActive() {
                if (win.tab !== "websearch") return
                const t = win._activeTabObj()
                if (!t) return
                win._webTouch()
            }
            function webNewTab(url, activate, openerId) {
                const tab = { url: (url && url.length) ? String(url) : win.searxBase,
                              title: "", _id: win._nextTabId++,
                              media: "None", muted: false, icon: "" }
                const at = win._insertTab(tab, openerId)
                if (activate !== false) win.activeWebTab = at
                win._webTouch()
                win._ensureView(tab)
                win._syncViewVisibility()
                if (activate !== false) {
                    win._scrollTabIntoView(at)
                    Qt.callLater(function () {
                        win._scrollTabIntoView(at)
                        if (win.activeView) win.activeView.forceActiveFocus()
                    })
                }
                win.webSaveTabsState()
            }
            function webOpenNewWindow(request, openerId) {
                if (!win.webProfile || !webViewContainer || !tabViewProto) return
                const u = request.requestedUrl ? String(request.requestedUrl) : ""
                const bg = request.destination === WebEngineNewWindowRequest.InNewBackgroundTab
                const tab = { url: u || win.searxBase, title: "", _id: win._nextTabId++,
                              media: "None", muted: false, icon: "" }
                const at = win._insertTab(tab, openerId)
                if (!bg) win.activeWebTab = at
                win._webTouch()
                var v = tabViewProto.createObject(webViewContainer, { tabId: tab._id })
                if (!v) return
                win._views[tab._id] = v
                if (!bg) v.visible = true
                request.openIn(v)
                win._syncViewVisibility()
                if (!bg) {
                    win._scrollTabIntoView(at)
                    Qt.callLater(function () {
                        win._syncViewVisibility()
                        win._scrollTabIntoView(at)
                        if (win.activeView) win.activeView.forceActiveFocus()
                    })
                }
                win.webSaveTabsState()
            }
            function _scrollTabIntoView(i) {
                const it = webTabRep.itemAt(i)
                if (!it || !tabFlick) return
                const vw = tabFlick.width
                const maxX = Math.max(0, tabFlick.contentWidth - vw)
                let x = tabFlick.contentX
                if (it.x < x) x = it.x
                else if (it.x + it.width > x + vw) x = it.x + it.width - vw
                tabFlick.contentX = Math.max(0, Math.min(maxX, x))
            }
            function webCloseTabById(id) {
                for (var i = 0; i < win.webTabs.length; i++) {
                    if (win.webTabs[i]._id === id) { win.webCloseTab(i); return }
                }
            }
            function webCloseActiveTab() {
                if (win.tab !== "websearch") return
                if (win.activeWebTab < 0 || win.activeWebTab >= win.webTabs.length) return
                win.webCloseTab(win.activeWebTab)
            }
            function webCloseTab(i) {
                const t = win.webTabs[i]
                if (t) win._destroyView(t._id)
                if (win.webTabs.length <= 1) {
                    win.webTabs = [{ url: win.searxBase, title: "", _id: win._nextTabId++,
                                     media: "None", muted: false, icon: "" }]
                    win.activeWebTab = 0
                } else {
                    win.webTabs.splice(i, 1)
                    if (i < win.activeWebTab) win.activeWebTab--
                    if (win.activeWebTab >= win.webTabs.length) win.activeWebTab = win.webTabs.length - 1
                }
                win._webTouch()
                win._ensureView(win._activeTabObj())
                win._syncViewVisibility()
                win.webSaveTabsState()
            }
            function webSwitchTab(i) {
                if (i === win.activeWebTab) return
                win.activeWebTab = i
                win._webTouch()
                win._ensureView(win._activeTabObj())
                win._syncViewVisibility()
                win._scrollTabIntoView(i)
                win.webSaveTabsState()
            }
            function webMoveTab(from, to) {
                if (from === to || from < 0 || to < 0) return
                if (from >= win.webTabs.length || to >= win.webTabs.length) return
                const moved = win.webTabs.splice(from, 1)[0]
                win.webTabs.splice(to, 0, moved)
                if (win.activeWebTab === from) win.activeWebTab = to
                else if (from < win.activeWebTab && to >= win.activeWebTab) win.activeWebTab--
                else if (from > win.activeWebTab && to <= win.activeWebTab) win.activeWebTab++
                win._webTouch()
                win._syncViewVisibility()
                win.webSaveTabsState()
            }
            function syncWebSurface() {
                const t = win._activeTabObj()
                if (!t) return
                if (!t.url || t.url === "about:blank") t.url = win.searxBase
                win._ensureView(t)
                win._syncViewVisibility()
            }

            // ── tab persistence (L2134-2196, popup-scoped file) ──
            readonly property string webTabsStatePath: Config.home
                + "/.local/share/hyprcandy/websearch-popup-tabs-state.json"
            function _sanitizeRestoreUrl(u) {
                try {
                    if (!/(\?|&)list=RD/.test(u) && !/(\?|&)start_radio=/.test(u)) return u
                    var i = u.indexOf("?")
                    if (i < 0) return u
                    var base = u.slice(0, i)
                    var keep = u.slice(i + 1).split("&").filter(function (p) {
                        return !/^list=RD/.test(p) && !/^start_radio=/.test(p)
                    })
                    return base + (keep.length ? "?" + keep.join("&") : "")
                } catch (e) { return u }
            }
            FileView {
                id: webTabsFile
                path: win.webTabsStatePath
                watchChanges: false
                onLoaded: {
                    try {
                        const o = JSON.parse(webTabsFile.text())
                        if (o && Array.isArray(o.tabs) && o.tabs.length) {
                            win.webTabs = o.tabs.map(function (t) {
                                return { url: win._sanitizeRestoreUrl(String(t.url || win.searxBase)),
                                         title: String(t.title || ""), _id: win._nextTabId++,
                                         media: "None", muted: false, icon: "" }
                            })
                            win.activeWebTab = Math.min(Math.max(0, o.active | 0), win.webTabs.length - 1)
                            win.webRev++
                        }
                    } catch (e) { /* corrupt/absent: keep default single tab */ }
                }
                Component.onCompleted: reload()
            }
            Process {
                id: webTabsWriteProc
                property string _content: ""
                command: ["python3", "-c",
                          "import sys,os; os.makedirs(os.path.dirname(sys.argv[1]),exist_ok=True); open(sys.argv[1],'w').write(sys.argv[2])",
                          win.webTabsStatePath, webTabsWriteProc._content]
            }
            function webSaveTabsState() {
                webTabsWriteProc._content = JSON.stringify({
                    active: win.activeWebTab,
                    tabs: win.webTabs.map(function (t) { return { url: t.url, title: t.title } })
                }) + "\n"
                webTabsWriteProc.running = false
                webTabsWriteProc.running = true
            }

            // ── clear-credentials data (L2198-2263) ──
            readonly property string webProfileDir: Config.home
                + "/.local/share/hyprcandy/webengine"
            Process {
                id: webCredListProc
                property string _buf: ""
                command: ["python3", "-c",
                    "import sqlite3,glob,json,sys\n" +
                    "base=sys.argv[1]; out=[]; s=set()\n" +
                    "for db in glob.glob(base+'/**/Cookies',recursive=True)+glob.glob(base+'/**/cookies',recursive=True):\n" +
                    "  try:\n" +
                    "    c=sqlite3.connect('file:'+db+'?mode=ro',uri=True)\n" +
                    "    for row in c.execute('select distinct host_key from cookies order by host_key'):\n" +
                    "      h=row[0]\n" +
                    "      if h and h not in s: s.add(h); out.append(h)\n" +
                    "    c.close()\n" +
                    "  except Exception: pass\n" +
                    "print(json.dumps(out))",
                    win.webProfileDir]
                stdout: SplitParser {
                    onRead: function (line) { webCredListProc._buf += line + "\n" }
                }
                onExited: {
                    try { win.webCredOrigins = JSON.parse(webCredListProc._buf.trim()) }
                    catch (e) { win.webCredOrigins = [] }
                    webCredListProc._buf = ""
                    webCredListProc.running = false
                }
            }
            function webRefreshCredOrigins() {
                webCredListProc.running = false
                webCredListProc._buf = ""
                webCredListProc.running = true
            }
            Process {
                id: webCredClearProc
                property string _host: ""
                command: ["python3", "-c",
                    "import sqlite3,glob,sys\n" +
                    "base=sys.argv[1]; host=sys.argv[2]\n" +
                    "for db in glob.glob(base+'/**/Cookies',recursive=True)+glob.glob(base+'/**/cookies',recursive=True):\n" +
                    "  try:\n" +
                    "    c=sqlite3.connect(db)\n" +
                    "    if host: c.execute('delete from cookies where host_key=?',(host,))\n" +
                    "    else: c.execute('delete from cookies')\n" +
                    "    c.commit(); c.close()\n" +
                    "  except Exception: pass",
                    win.webProfileDir, webCredClearProc._host]
            }
            function webClearCredential(host) {
                webCredClearProc._host = host || ""
                webCredClearProc.running = false
                webCredClearProc.running = true
                if (win.webProfile) win.webProfile.clearHttpCache()
                Qt.callLater(win.webRefreshCredOrigins)
            }
            // Enforcement-page auto-recovery (L2271-2323).
            property int _fabRecoveryPending: -1
            property var _fabRecoveryTimer: null
            function _clearYouTubeCookiesAndReload(tabId) {
                if (win._fabRecoveryPending >= 0) return
                win._fabRecoveryPending = tabId
                webCredClearProc._host = ".youtube.com"
                webCredClearProc.running = false
                webCredClearProc.running = true
                if (win.webProfile) {
                    win.webProfile.clearHttpCache()
                    win.webProfile.persistentCookiesPolicy = WebEngineProfile.NoPersistentCookies
                }
                win._destroyView(tabId)
                if (win._fabRecoveryTimer) win._fabRecoveryTimer.stop()
                win._fabRecoveryTimer = Qt.createQmlObject('import QtQuick; import QtQml; Timer {}', win)
                win._fabRecoveryTimer.interval = 700
                win._fabRecoveryTimer.singleShot = true
                win._fabRecoveryTimer.triggered.connect(function () {
                    if (win.webProfile)
                        win.webProfile.persistentCookiesPolicy = WebEngineProfile.ForcePersistentCookies
                    var t = win._tabById(tabId)
                    if (t) {
                        var u = String(t.url || "")
                        u = u.replace(/[?&]_hcR=\d+/g, "")
                        if (u && u.indexOf("youtube.com") > -1) {
                            u += (u.indexOf("?") > -1 ? "&" : "?") + "_hcR=" + Date.now()
                            t.url = u
                        }
                        var v = win._ensureView(t)
                        if (v) v.url = t.url
                        win._syncViewVisibility()
                    }
                    win._fabRecoveryPending = -1
                })
                win._fabRecoveryTimer.start()
            }
            function webToggleBookmark(url, title) {
                WebBookmarksState.toggle(String(url ?? ""), String(title ?? ""))
            }

            // ── Agent workspace (L1152-2521) ──
            readonly property int agentPort: 17842
            readonly property string agentUrl: "http://127.0.0.1:" + agentPort + "/index.html"
            property bool agentReady: false
            property bool agentStarting: false
            property bool agentMissing: false
            Process {
                id: agentServerProc
                command: ["python3", Config.barDir + "/agent_loopback_server.py"]
            }
            Process {
                id: agentHealthProc
                property var _cb: null
                command: ["curl", "-s", "-o", "/dev/null", "-w", "%{http_code}",
                          "--max-time", "3", win.agentUrl]
                stdout: StdioCollector {
                    onStreamFinished: {
                        const ok = text.trim() === "200"
                        const cb = agentHealthProc._cb
                        agentHealthProc._cb = null
                        agentHealthProc.running = false
                        if (cb) cb(ok)
                    }
                }
            }
            Timer {
                id: agentHealthRetry
                interval: 700
                repeat: true
                property int attempts: 0
                onTriggered: win.checkAgentHealth(function (ok) {
                    if (ok) {
                        agentHealthRetry.stop()
                        win.agentStarting = false; win.agentMissing = false; win.agentReady = true
                    } else if (agentHealthRetry.attempts >= 20) {
                        agentHealthRetry.stop()
                        win.agentStarting = false; win.agentMissing = true
                    } else agentHealthRetry.attempts++
                })
            }
            function checkAgentHealth(cb) {
                agentHealthProc._cb = cb
                agentHealthProc.running = false
                agentHealthProc.running = true
            }
            function agentEnsureUp() {
                if (!win.wsEnabled) return
                win._ensureWebProfile()
                win.ensureRuntimeBackend()
                if (win.agentReady) return
                win.checkAgentHealth(function (ok) {
                    if (ok) { win.agentMissing = false; win.agentReady = true; return }
                    if (win.agentStarting) return
                    win.agentStarting = true; win.agentMissing = false
                    agentServerProc.running = false
                    agentServerProc.running = true
                    agentHealthRetry.attempts = 0
                    agentHealthRetry.restart()
                })
            }
            // Workspace startup policy (L2390-2457, popup-scoped file).
            readonly property string wsStatePath: Config.home
                + "/.local/share/hyprcandy/workspace-popup-startup-state.json"
            readonly property string runtimeDir: Config.home
                + "/.hyprcandy/GJS/hyprcandydock/Agents/local_runtime"
            property bool wsEnabled: true
            property bool runtimeStarted: false
            property bool _wsResolved: false
            FileView {
                id: wsStateFile
                path: win.wsStatePath
                watchChanges: false
                onLoaded: {
                    win.wsEnabled = win.readWorkspaceStartupState()
                    win._wsResolved = true
                    if (win.wsEnabled && win.visible && win._wsResolved) win.ensureRuntimeBackend()
                }
                onLoadFailed: {
                    win.wsEnabled = true
                    win._wsResolved = true
                    if (win.visible) win.ensureRuntimeBackend()
                }
                Component.onCompleted: reload()
            }
            Process {
                id: wsWriteProc
                command: ["python3", "-c",
                          "import sys,os; os.makedirs(os.path.dirname(sys.argv[1]),exist_ok=True); open(sys.argv[1],'w').write(sys.argv[2])",
                          win.wsStatePath, wsWriteProc._content]
                property string _content: "{\"enabled\":true}\n"
            }
            function writeWorkspaceStartupState(enabled) {
                wsWriteProc._content = JSON.stringify({ enabled: !!enabled }) + "\n"
                wsWriteProc.running = false
                wsWriteProc.running = true
            }
            function readWorkspaceStartupState() {
                try {
                    const t = wsStateFile.text()
                    if (!t) return true
                    const o = JSON.parse(t)
                    return (o && typeof o.enabled === "boolean") ? o.enabled : true
                } catch (e) { return true }
            }
            // Python uvicorn runtime (L2459-2498).
            Process {
                id: runtimeHealthProc
                property var _cb: null
                command: ["curl", "-s", "-o", "/dev/null", "-w", "%{http_code}",
                          "--max-time", "2", "http://127.0.0.1:17900/health"]
                stdout: StdioCollector {
                    onStreamFinished: {
                        const ok = text.trim() === "200"
                        const cb = runtimeHealthProc._cb
                        runtimeHealthProc._cb = null
                        runtimeHealthProc.running = false
                        if (cb) cb(ok)
                    }
                }
            }
            Process { id: runtimeSpawnProc; command: ["bash", win.runtimeDir + "/start.sh"] }
            function ensureRuntimeBackend() {
                if (runtimeHealthProc.running || runtimeSpawnProc.running) return
                win.runtimeStarted = true
                runtimeHealthProc._cb = function (ok) {
                    if (ok) return
                    runtimeSpawnProc.running = false
                    runtimeSpawnProc.running = true
                }
                runtimeHealthProc.running = false
                runtimeHealthProc.running = true
            }
            function agentRevealWorkspace() {
                win.agentReady = false
                win.agentStarting = false
                win.agentMissing = false
                win.agentEnsureUp()
                win.ensureRuntimeBackend()
                win.switchTab("agent")
            }
            function agentToggleWorkspace() {
                const next = !win.wsEnabled
                win.wsEnabled = next
                win.writeWorkspaceStartupState(next)
                if (next) {
                    win.agentRevealWorkspace()
                } else {
                    win.agentReady = false
                    win.agentStarting = false
                    win._webClearCache()
                    win._maybeTeardownWebEngine()
                    // Popup seam: web ON -> go there; else stay (dormant agent card).
                    if (win.tab === "agent" && win.webEnabled) win.switchTab("websearch")
                }
            }

            // QtWebEngine teardown of orphan helpers (L2542-2562).
            Process {
                id: qtWebTeardownProc
                command: ["bash", "-c",
                    "pkill -u \"$(id -u)\" -P 1 -f '[Q]tWebEngineProcess' 2>/dev/null || true"]
            }
            Timer {
                id: qtWebTeardownTimer
                interval: 400
                repeat: false
                onTriggered: {
                    if (!win.webEnabled && !win.wsEnabled && win.webProfile !== null) {
                        qtWebTeardownProc.running = false
                        qtWebTeardownProc.running = true
                    }
                }
            }
            function _maybeTeardownWebEngine() {
                if (!win.webEnabled && !win.wsEnabled && win.webProfile !== null)
                    qtWebTeardownTimer.restart()
            }

            // ── Auto-revealing web header state (L960-990) ──
            property bool webHeaderHover: false
            property bool _webRevealArmed: true
            property bool webHeaderKeepFocus: false
            readonly property bool webHeaderKeepOpen: win.webHeaderKeepFocus
                                                        || win.webShowBookmarks || win.webShowCredentials
                                                        || win.webShowDownloads || win.webShowHistory
                                                        || urlContextMenu.visible
            readonly property bool webHeaderShown: win.tab === "websearch" && win.webEnabled
                                                     && (win.webHeaderHover || win.webHeaderKeepOpen)
            function _webHeaderEnter() { win.webHeaderHover = true }
            function _webHeaderExit() { }
            function _webHeaderCollapse() {
                win.webHeaderHover = false
                urlInput.focus = false
                win._webRevealArmed = false
            }

            // ── Query handoff (bar/launcher -> popup) ──
            // The web tab is a pure embedded browser, so a handoff opens/activates a
            // tab pointed at the SearXNG results for the query (no native list mode).
            Connections {
                target: HCCWebState
                function onQueryRequested(q) {
                    const s = String(q ?? "").trim()
                    if (!s) return
                    if (!win.webEnabled) { win.webEnabled = true; win.writeWebStartupState() }
                    win.switchTab("websearch")
                    win._webReloadOnReady = true
                    win.webEnsureUp()
                    win.webNavigateActive(win.searxBase + "/search?q=" + encodeURIComponent(s))
                    HCCWebState.consumeQuery()
                }
                // Mirror the launcher (L3597-3608): an external tab request arriving
                // while the popup is shown must run the full switchTab() (backend warm +
                // syncWebSurface) so the shared webview surface re-syncs; when hidden,
                // onVisibleChanged owns the boot refresh, so just mirror the tab.
                function onActiveTabChanged() {
                    if (win.tab === HCCWebState.activeTab) return
                    if (win.visible) win.switchTab(HCCWebState.activeTab)
                    else win.tab = HCCWebState.activeTab
                }
            }

            // ── Tab-rail collapse state (L270-274, verbatim) ────────────────
            property bool tabRailCollapsed: true
            function _railEnter() { win.tabRailCollapsed = false }
            function _railExit() { }

            // ══════════════════════════════════════════════════════════════
            //  Chrome (launcher-consistent): centred, drag-resizable card
            // ══════════════════════════════════════════════════════════════
            readonly property real prodMinW: 480
            readonly property real prodMinH: 360
            // No preservation margin: this is a free-standing popup, not the dock-tied
            // launcher, so the card may fill the whole layer surface (win is anchored to
            // all four edges). Only a usability floor remains.
            readonly property real prodMaxW: Math.max(prodMinW, win.width)
            readonly property real prodMaxH: Math.max(prodMinH, win.height)
            readonly property real cardW: Math.max(prodMinW, Math.min(prodMaxW, Config.prodWidth))
            readonly property real cardH: Math.max(prodMinH, Math.min(prodMaxH, Config.prodHeight))

            function setProdW(v) {
                Config.prodWidth = Math.max(prodMinW, Math.min(prodMaxW, Math.round(v / 5) * 5))
            }
            function setProdH(v) {
                Config.prodHeight = Math.max(prodMinH, Math.min(prodMaxH, Math.round(v / 5) * 5))
            }

            MouseArea {
                id: backdrop
                anchors.fill: parent
                visible: win.visible
                onClicked: function (mouse) {
                    const inside = mouse.x >= card.x && mouse.x <= card.x + card.width
                                && mouse.y >= card.y && mouse.y <= card.y + card.height
                    if (!inside) HCCWebState.close()
                }
            }

            MouseArea {
                id: gripRight
                z: 1000
                hoverEnabled: true
                width: 12; height: card.height
                x: card.x + card.width - width / 2
                y: card.y
                cursorShape: Qt.SizeHorCursor
                property real _px; property real _pw
                onPressed: { _px = mapToItem(backdrop, mouse.x, 0).x; _pw = win.cardW }
                onPositionChanged: function (mouse) {
                    if (!pressed) return
                    var p = mapToItem(backdrop, mouse.x, 0).x
                    win.setProdW(_pw + 2 * (p - _px))
                }
                Rectangle {
                    anchors.centerIn: parent; width: 4; height: 30; radius: 2
                    color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b,
                                   gripRight.containsMouse ? 0.9 : 0.35)
                    Behavior on color { ColorAnimation { duration: 120 } }
                }
            }
            MouseArea {
                id: gripLeft
                z: 1000
                hoverEnabled: true
                width: 12; height: card.height
                x: card.x - width / 2
                y: card.y
                cursorShape: Qt.SizeHorCursor
                property real _px; property real _pw
                onPressed: { _px = mapToItem(backdrop, mouse.x, 0).x; _pw = win.cardW }
                onPositionChanged: function (mouse) {
                    if (!pressed) return
                    var p = mapToItem(backdrop, mouse.x, 0).x
                    win.setProdW(_pw + 2 * (_px - p))
                }
                Rectangle {
                    anchors.centerIn: parent; width: 4; height: 30; radius: 2
                    color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b,
                                   gripLeft.containsMouse ? 0.9 : 0.35)
                    Behavior on color { ColorAnimation { duration: 120 } }
                }
            }
            MouseArea {
                id: gripTop
                z: 1000
                hoverEnabled: true
                width: card.width; height: 12
                x: card.x
                y: card.y - height / 2
                cursorShape: Qt.SizeVerCursor
                property real _py; property real _ph
                onPressed: { _py = mapToItem(backdrop, 0, mouse.y).y; _ph = win.cardH }
                onPositionChanged: function (mouse) {
                    if (!pressed) return
                    var p = mapToItem(backdrop, 0, mouse.y).y
                    win.setProdH(_ph + 2 * (_py - p))
                }
                Rectangle {
                    anchors.centerIn: parent; width: 30; height: 4; radius: 2
                    color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b,
                                   gripTop.containsMouse ? 0.9 : 0.35)
                    Behavior on color { ColorAnimation { duration: 120 } }
                }
            }
            MouseArea {
                id: gripBottom
                z: 1000
                hoverEnabled: true
                width: card.width; height: 12
                x: card.x
                y: card.y + card.height - height / 2
                cursorShape: Qt.SizeVerCursor
                property real _py; property real _ph
                onPressed: { _py = mapToItem(backdrop, 0, mouse.y).y; _ph = win.cardH }
                onPositionChanged: function (mouse) {
                    if (!pressed) return
                    var p = mapToItem(backdrop, 0, mouse.y).y
                    win.setProdH(_ph + 2 * (p - _py))
                }
                Rectangle {
                    anchors.centerIn: parent; width: 30; height: 4; radius: 2
                    color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b,
                                   gripBottom.containsMouse ? 0.9 : 0.35)
                    Behavior on color { ColorAnimation { duration: 120 } }
                }
            }

            Rectangle {
                id: card
                anchors.centerIn: parent
                width: win.cardW
                height: win.cardH
                visible: win.visible
                radius: Config.prodBorderRadius
                color: Config.barRectBgStyle === "gradient" ? "transparent" : Theme.blurBackground
                border.width: Config.barBorderWidth
                border.color: Qt.rgba(Config.barBorderColor.r, Config.barBorderColor.g,
                                      Config.barBorderColor.b, Config.barBorderAlpha)
                clip: true
                opacity: win.visible ? 1.0 : 0.0
                Behavior on opacity { NumberAnimation { duration: 200; easing.type: Easing.OutCubic } }
                focus: true
                Keys.onEscapePressed: { HCCWebState.close(); event.accepted = true }
                Keys.onPressed: function (event) {
                    if (win.tab !== "websearch" || !(event.modifiers & Qt.ControlModifier)) return
                    if (event.key === Qt.Key_N) {
                        win.webNewTab("")
                        event.accepted = true
                    } else if (event.key === Qt.Key_W) {
                        win.webCloseActiveTab()
                        event.accepted = true
                    }
                }

                Rectangle {
                    id: cardGradFill
                    anchors { fill: parent; margins: parent.border.width }
                    radius: parent.radius
                    visible: Config.barRectBgStyle === "gradient"
                    z: -1
                    readonly property real _frost: 1.0
                    gradient: Gradient {
                        orientation: Gradient.Vertical
                        GradientStop { position: 0.0; color: Qt.rgba(Theme.cScrim.r, Theme.cScrim.g, Theme.cScrim.b, cardGradFill._frost) }
                        GradientStop { position: 0.5; color: Qt.rgba(Theme.cInversePrimary.r, Theme.cInversePrimary.g, Theme.cInversePrimary.b, cardGradFill._frost) }
                        GradientStop { position: 1.0; color: Qt.rgba(Theme.cScrim.r, Theme.cScrim.g, Theme.cScrim.b, cardGradFill._frost) }
                    }
                }

                Rectangle {
                    id: listFrame
                    x: win.ip
                    y: win.ip
                    width: parent.width - 2 * win.ip
                    height: parent.height - 2 * win.ip
                    radius: Config.prodInnerRadius
                    color: Qt.rgba(Theme.cSurface.r, Theme.cSurface.g, Theme.cSurface.b, 0.35)
                    border.width: Config.prodBorderWidth
                    border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g,
                                          Theme.cPrimary.b, 0.2)

                    Canvas {
                        id: tabPillPaint
                        visible: tabPill.width > 1
                        x: tabPill.x - 1
                        y: tabPill.y - 1
                        width: tabPill.width + 14
                        height: tabPill.height + 2
                        property color fill: Qt.rgba(Theme.cInversePrimary.r, Theme.cInversePrimary.g,
                                                     Theme.cInversePrimary.b, 0.75)
                        property color stroke: Qt.rgba(Theme.cScrim.r, Theme.cScrim.g,
                                                       Theme.cScrim.b, 0.5)
                        onFillChanged: requestPaint()
                        onStrokeChanged: requestPaint()
                        onWidthChanged: requestPaint()
                        onHeightChanged: requestPaint()
                        onPaint: {
                            var ctx = getContext("2d"); ctx.reset()
                            ctx.translate(1, 1)
                            var w = tabPill.width, h = tabPill.height
                            if (w < 2 || h < 2) return
                            var r = Math.min(30, w / 2, h / 2)
                            var cx = w - 3, cy = h / 2, R = 13
                            var dy = Math.sqrt(Math.max(0, R * R - 9))
                            var a = Math.atan2(dy, 3)
                            ctx.beginPath()
                            ctx.moveTo(r, 0)
                            ctx.lineTo(w - r, 0)
                            ctx.arc(w - r, r, r, -Math.PI / 2, 0, false)
                            ctx.lineTo(w, cy - dy)
                            ctx.arc(cx, cy, R, -a, a, false)
                            ctx.lineTo(w, h - r)
                            ctx.arc(w - r, h - r, r, 0, Math.PI / 2, false)
                            ctx.lineTo(r, h)
                            ctx.arc(r, h - r, r, Math.PI / 2, Math.PI, false)
                            ctx.lineTo(0, r)
                            ctx.arc(r, r, r, Math.PI, 1.5 * Math.PI, false)
                            ctx.closePath()
                            ctx.fillStyle = fill
                            ctx.fill()
                            ctx.strokeStyle = stroke
                            ctx.lineWidth = 1
                            ctx.stroke()
                        }
                    }

                    Rectangle {
                        id: tabPill
                        width: win.tabRailCollapsed ? 0 : 52
                        height: tabCol.implicitHeight + 12
                        radius: 30
                        clip: true
                        Behavior on width { NumberAnimation { duration: 170; easing.type: Easing.OutCubic } }
                        anchors.left: parent.left
                        anchors.leftMargin: 6
                        anchors.verticalCenter: parent.verticalCenter
                        color: "transparent"

                        Column {
                            id: tabCol
                            anchors.centerIn: parent
                            spacing: 6
                            Repeater {
                                model: [
                                    { id: "websearch", glyph: "\u{F059F}", tip: "Web Search" },
                                    { id: "agent",     glyph: "\u{F06A9}", tip: "Agent" },
                                ]
                                delegate: Rectangle {
                                    id: tabBtn
                                    required property var modelData
                                    readonly property bool active: win.tab === modelData.id
                                    width: 36; height: 36
                                    radius: 18
                                    color: active ? Theme.cSurfaceTint
                                           : tabHover.hovered ? Theme.cOnSecondary
                                             : "transparent"
                                    Behavior on color { ColorAnimation { duration: 140 } }
                                    HoverHandler { id: tabHover }
                                    Text {
                                        anchors.centerIn: parent
                                        text: tabBtn.modelData.glyph
                                        font.family: Theme.fontFamily
                                        font.pixelSize: 17
                                        color: tabBtn.active ? Theme.cOnSecondary
                                               : Theme.cSurfaceTint
                                    }
                                    TapHandler {
                                        onTapped: win.switchTab(tabBtn.modelData.id)
                                    }
                                }
                            }
                        }
                    }

                    Item {
                        id: tabPillLeftBridge
                        visible: !win.tabRailCollapsed
                        anchors.right: tabPill.left
                        anchors.verticalCenter: tabPill.verticalCenter
                        width: 6
                        height: tabPill.height
                    }

                    Rectangle {
                        id: tabRailHotspot
                        width: 4
                        height: 48
                        radius: 20
                        visible: win.tabRailCollapsed
                        anchors.left: parent.left
                        anchors.leftMargin: 6
                        anchors.verticalCenter: parent.verticalCenter
                        color: railEdgeHover.hovered ? Theme.cSurfaceTint
                               : Qt.rgba(Theme.cSurfaceTint.r, Theme.cSurfaceTint.g,
                                         Theme.cSurfaceTint.b, 0.6)
                        Behavior on color { ColorAnimation { duration: 120 } }
                    }

                    Item {
                        id: tabRailEdgeZone
                        anchors.left: parent.left
                        anchors.top: parent.top
                        anchors.bottom: parent.bottom
                        width: 6
                        HoverHandler {
                            id: railEdgeHover
                            blocking: false
                            onHoveredChanged: if (hovered) win._railEnter()
                        }
                    }

                    Item {
                        id: railCollapseToggle
                        visible: !win.tabRailCollapsed
                        width: 18; height: 18
                        x: tabPill.x + tabPill.width - 12
                        y: tabPill.y + (tabPill.height - 18) / 2
                        z: 3
                        Text {
                            anchors.fill: parent
                            horizontalAlignment: Text.AlignHCenter
                            verticalAlignment: Text.AlignVCenter
                            text: "\u{F137}"
                            font.family: Theme.fontFamily
                            font.pixelSize: 18
                            color: railToggleMa.pressed ? Theme.cSecondary : Theme.cSurfaceTint
                            Behavior on color { ColorAnimation { duration: 120 } }
                        }
                        MouseArea {
                            id: railToggleMa
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: win.tabRailCollapsed = true
                        }
                    }

                    MouseArea {
                        id: railBorderMa
                        visible: !win.tabRailCollapsed
                        x: tabPill.x + tabPill.width - 4
                        y: tabPill.y
                        width: 10
                        height: tabPill.height
                        cursorShape: Qt.PointingHandCursor
                        onClicked: win.tabRailCollapsed = true
                    }

                    // ── eye toggles (L4356-4441, verbatim) + pageArea ──
                    Rectangle {
                        id: agentWsToggle
                        width: 40
                        height: 40
                        radius: 20
                        visible: win.tab === "agent" && !win.tabRailCollapsed
                        anchors.horizontalCenter: tabPill.horizontalCenter
                        anchors.bottom: tabPill.top
                        anchors.bottomMargin: 10
                        color: win.wsEnabled
                               ? Theme.cPrimary
                               : Qt.rgba(Theme.cSurface.r, Theme.cSurface.g, Theme.cSurface.b, 0.10)
                        border.width: 1.5
                        border.color: win.wsEnabled
                                   ? Theme.cPrimary
                                   : Qt.rgba(win.wColor3.r, win.wColor3.g, win.wColor3.b, 0.40)
                        Behavior on color { ColorAnimation { duration: 150 } }

                        Text {
                            anchors.centerIn: parent
                            // Nerd Font MDI eye pair: nf-md-eye (ON) / nf-md-eye_off (OFF).
                            text: win.wsEnabled ? "\u{F0208}" : "\u{F0209}"
                            font.family: Theme.fontFamily
                            font.pixelSize: 20
                            color: win.wsEnabled ? Theme.cOnPrimary : Theme.cOnSurf
                        }

                        MouseArea {
                            anchors.fill: parent
                            cursorShape: Qt.PointingHandCursor
                            onClicked: win.agentToggleWorkspace()
                        }
                        // Hovering the toggle keeps the auto-collapsing rail open.
                        HoverHandler {
                            onHoveredChanged: hovered ? win._railEnter() : win._railExit()
                        }
                    }

                    // ── Web-search ON/OFF circular toggle (tab-rail top) ──
                    // A pure view switch: ON reveals the live view, OFF forgets the
                    // open tabs and blanks it. It never touches the SearXNG container,
                    // which belongs to the bar session (searxPerpetual). Only one of
                    // this / the workspace toggle is visible at a time (websearch vs
                    // agent), so both anchor above the pill.
                    Rectangle {
                        id: webSearchToggle
                        width: 40
                        height: 40
                        radius: 20
                        visible: win.tab === "websearch" && !win.tabRailCollapsed
                        anchors.horizontalCenter: tabPill.horizontalCenter
                        anchors.bottom: tabPill.top
                        anchors.bottomMargin: 10
                        color: win.webEnabled
                               ? Theme.cPrimary
                               : Qt.rgba(Theme.cSurface.r, Theme.cSurface.g, Theme.cSurface.b, 0.10)
                        border.width: 1.5
                        border.color: win.webEnabled
                                   ? Theme.cPrimary
                                   : Qt.rgba(win.wColor3.r, win.wColor3.g, win.wColor3.b, 0.40)
                        Behavior on color { ColorAnimation { duration: 150 } }

                        Text {
                            anchors.centerIn: parent
                            // Nerd Font MDI eye pair: nf-md-eye (ON) / nf-md-eye_off (OFF).
                            text: win.webEnabled ? "\u{F0208}" : "\u{F0209}"
                            font.family: Theme.fontFamily
                            font.pixelSize: 20
                            color: win.webEnabled ? Theme.cOnPrimary : Theme.cOnSurf
                        }

                        MouseArea {
                            anchors.fill: parent
                            cursorShape: Qt.PointingHandCursor
                            onClicked: win.webToggleEnabled()
                        }
                        // Hovering the toggle keeps the auto-collapsing rail open.
                        HoverHandler {
                            onHoveredChanged: hovered ? win._railEnter() : win._railExit()
                        }
                    }

                    // ── Pages: web view / agent surface (right of the pill) ──
                    // Popup seam: fills listFrame with uniform 6px gutters (the
                    // launcher anchors its top to launcherSubRow, which the popup
                    // has no equivalent of — the immersive web page is the whole
                    // area). All pageArea children below are the launcher's verbatim
                    // web/ws blocks (dormant card, webSearchPage, panels, agent view).
                    Item {
                        id: pageArea
                        anchors.left: tabPill.right
                        anchors.leftMargin: 6
                        anchors.right: parent.right
                        anchors.rightMargin: 6
                        anchors.top: parent.top
                        anchors.bottom: parent.bottom
                        anchors.topMargin: 2
                        anchors.bottomMargin: 6
                        clip: true
                        Rectangle {
                            visible: win.tab === "websearch" && !win.webEnabled
                            x: tabPill.x + tabPill.width + win.ip - pageArea.x
                            y: win.ip - pageArea.y
                            width: listFrame.width - tabPill.x - tabPill.width - 2 * win.ip
                            height: listFrame.height - 2 * win.ip
                            radius: 12
                            color: Qt.rgba(Theme.cSurface.r, Theme.cSurface.g, Theme.cSurface.b, 0.2)
                            //border.width: 1
                            //border.color: Qt.rgba(win.wColor3.r, win.wColor3.g, win.wColor3.b, 0.22)
                        }
                        // ── Web-Search tab: persistent embedded SearXNG webview ──
                        // No native list-mode. SearXNG (docker @ searxBase) renders its
                        // own UI + search field inside a WebEngineView, like a browser.
                        // The frame fills the list area to the top with uniform padding
                        // (header is hidden on this tab); a slim nav toolbar (back /
                        // forward / reload / home) + read-only address + bookmark sits
                        // above it. forceDarkMode gives every site Chromium auto-dark;
                        // the surface colour follows the qs theme. The view is a plain
                        // child (not a transient Loader) so minimise/re-show keeps it.
                        Item {
                            id: webSearchPage
                            anchors.fill: parent
                            // CTRL+N opens a tab, exactly like the "+" at the end
                            // of the strip. A Keys handler here covers both the
                            // web view and the chrome rows below it in the tree.
                            Keys.onPressed: function (event) {
                                if (win.tab !== "websearch" || !(event.modifiers & Qt.ControlModifier)) return
                                if (event.key === Qt.Key_N) {
                                    win.webNewTab("")
                                    event.accepted = true
                                } else if (event.key === Qt.Key_W) {
                                    win.webCloseActiveTab()
                                    event.accepted = true
                                }
                            }
                            // Per-tab view pool surface: hosts ONE WebEngineView per
                            // websearch tab (plus the separate persistent agentView for
                            // the workspace) — all sharing the single win.webProfile, so
                            // switching tabs/round-tripping never reloads a page. On the
                            // websearch tab only the active tab's view renders; a dormant
                            // websearch shows the enable card instead. Chrome overlays
                            // gate to websearch.
                            visible: win.tab === "agent" || (win.tab === "websearch" && win.webEnabled)
                            onVisibleChanged: if (visible) win.syncWebSurface()

                            // Small glyph toolbar button used by the nav row.
                            component WebNavBtn: Rectangle {
                                id: wnRoot
                                required property string glyph
                                required property color tint
                                required property var handler
                                property int glyphSize: 15
                                property string tip: ""
                                // containsMouse is the whole story now: the band lives below
                                // the rows, so a control's own MouseArea always sees the pointer
                                // (chromeHotItem only bridges a row-to-row handover).
                                readonly property bool hcHot: win.chromeHotItem === wnRoot
                                                             || wnMa.containsMouse
                                width: 34; height: 30; radius: 8
                                color: hcHot
                                       ? Qt.rgba(Theme.cSurfHi.r, Theme.cSurfHi.g, Theme.cSurfHi.b, 0.70)
                                       : Qt.rgba(Theme.cSurface.r, Theme.cSurface.g, Theme.cSurface.b, 0.45)
                                border.width: 1
                                border.color: Qt.rgba(win.wColor3.r, win.wColor3.g, win.wColor3.b, 0.22)
                                Text {
                                    anchors.centerIn: parent
                                    text: parent.glyph
                                    font.family: Theme.fontFamily
                                    font.pixelSize: parent.glyphSize
                                    color: parent.tint
                                }
                                MouseArea {
                                    id: wnMa
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    enabled: parent.enabled
                                    cursorShape: parent.enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
                                    onEntered: {
                                        win._webHeaderEnter()
                                        win._chromeTipShow(parent.tip, parent)
                                    }
                                    onExited: win._chromeTipHide(parent)
                                    onClicked: { win._chromeTipHide(); parent.handler() }
                                }
                            }

                            Rectangle {
                                id: webFrame
                                // webSearchPage lives inside pageArea (already inset from
                                // listFrame), so use explicit geometry referencing listFrame /
                                // tabPill / pageArea to sit exactly win.ip inside the list frame.
                                x: tabPill.x + tabPill.width + win.ip - pageArea.x
                                y: win.ip - pageArea.y
                                width: listFrame.width - tabPill.x - tabPill.width - 2 * win.ip
                                height: listFrame.height - 2 * win.ip
                                clip: true
                                radius: 12
                                color: Qt.rgba(Theme.cSurface.r, Theme.cSurface.g, Theme.cSurface.b, 0.2)
                                border.width: 0
                                border.color: Qt.rgba(win.wColor3.r, win.wColor3.g, win.wColor3.b, 0.22)

                                // ── Single content-sided header hover surface ──────
                                // ONE top-anchored band whose lower edge tracks the web
                                // body, so revealing never leaves a dead seam the cursor
                                // can straddle. The old design had THREE separate hover
                                // regions (collapsed 6px handle MouseArea + tab-strip
                                // HoverHandler + nav-toolbar HoverHandler); on reveal the
                                // handle was replaced by rows with a top margin, so the
                                // pointer fell into a gap, folded the header straight back,
                                // and re-entered the handle -- an expand/collapse cancel-out.
                                // Its top sits at the web frame (not the launcher edge, so
                                // the launcher's own top inset never triggers it).
                                //
                                // It has to stay UNDER the rows. A full-cover band ON TOP of
                                // them swallows every click in the header: proven by posting
                                // real synthetic events to an offscreen scene -- with the band
                                // at z 300 a press on a tab landed on the band and the tab's
                                // own MouseArea received nothing, even though
                                // acceptedButtons: Qt.NoButton. That property only stops the
                                // MouseArea acting on a button; it does not make the item
                                // transparent to hit-testing, and an ignored press propagates
                                // to the PARENT chain, never down to the lower siblings.
                                //
                                // Below the rows it still spans every gap, so the reveal keeps
                                // one continuous hover region (the reason it exists at all);
                                // the items above claim hover for themselves and also call
                                // _webHeaderEnter, so handing the pointer from a gap to a chip
                                // cannot fold the header back.
                                MouseArea {
                                    id: webHeaderHoverZone
                                    z: -1
                                    acceptedButtons: Qt.NoButton
                                    hoverEnabled: true
                                    visible: win.tab === "websearch" && win.webEnabled
                                    anchors { top: parent.top; left: parent.left; right: parent.right }
                                    height: win.webFullscreenTabId >= 0 ? 0 : Math.max(18, webBody.y)
                                    onEntered: if (win._webRevealArmed) win._webHeaderEnter()
                                    onExited: { win._webRevealArmed = true; win._webHeaderExit(); win._chromeTipHide() }
                                    // Deliberately NO wheel handler here. A wheel route over
                                    // the header competes with the header itself: the band spans
                                    // the whole collapsed/expanded area, so a wheel meant for the
                                    // page got eaten whenever the pointer grazed the chrome. The
                                    // strip is scrolled by its overflow bar only (see tabFlick).
                                }
                                // Tooltip surface for the chrome rows (see _chromeTipShow).
                                // Lives in webFrame instead of webBody so it can hang over
                                // the rows, which sit outside the view's masked subtree. No
                                // mouse or hover handler of its own, so it never steals the
                                // row underneath it and cannot trigger its own dismissal.
                                Rectangle {
                                    id: chromeTip
                                    z: 420
                                    visible: win.chromeTipShown && win.chromeTipItem !== null
                                             && win.chromeTipText.length > 0
                                    // mapFromItem() reads the scene graph directly, so the
                                    // binding itself has no dependencies: these reads are what
                                    // re-anchor the tip when the card is drag-resized, the
                                    // header reveals/collapses or the row shifts position.
                                    property rect _anchor: {
                                        const it = win.chromeTipItem
                                        if (!it) return Qt.rect(0, 0, 0, 0)
                                        void(webFrame.width); void(webFrame.height)
                                        void(win.webHeaderShown)
                                        void(it.x); void(it.y); void(it.width); void(it.height)
                                        const p = webFrame.mapFromItem(it, it.width / 2, it.height + 6)
                                        return Qt.rect(p.x, p.y, 0, 0)
                                    }
                                    width: Math.min(340, webFrame.width - 12, chromeTipLbl.implicitWidth + 18)
                                    height: chromeTipLbl.implicitHeight + 10
                                    x: Math.max(6, Math.min(webFrame.width - width - 6,
                                                            _anchor.x - width / 2))
                                    y: Math.max(6, Math.min(webFrame.height - height - 6, _anchor.y))
                                    radius: 7
                                    color: Theme.cOnSecondary
                                    border.color: Theme.cInversePrimary
                                    border.width: 1
                                    Text {
                                        id: chromeTipLbl
                                        // Explicit width (not just the parent's) is what lets
                                        // the label wrap; implicitWidth stays the natural text
                                        // size, so the box->label->box measurement never loops.
                                        width: chromeTip.width - 18
                                        anchors.centerIn: parent
                                        text: win.chromeTipText
                                        color: Theme.cPrimary
                                        font.family: Config.labelFont
                                        font.pixelSize: Config.labelFontSize
                                        horizontalAlignment: Text.AlignHCenter
                                        maximumLineCount: 2
                                        wrapMode: Text.WordWrap
                                        elide: Text.ElideRight
                                    }
                                }

                                ColumnLayout {
                                    anchors.fill: parent
                                    anchors.margins: 0
                                    // Tight gaps: the collapse-toggle notch row below is
                                    // paid for by the reduced strip/nav spacing so the
                                    // expanded header keeps its old overall height.
                                    spacing: 2

                                    // ── Collapsed-header REVEAL hotspot (websearch) ─────
                                    // When the chrome rows are folded this thin rounded
                                    // handle is all that shows; hovering the band above
                                    // the chrome reveals (latches) the header. Collapse is
                                    // EXPLICIT only -- the chevron-circle-up toggle in the
                                    // top-bar notch -- so exit handovers can never fold it.
                                    // The handle doubles as the site loading progress line
                                    // (same role as the expanded notch bar).
                                    Rectangle {
                                        visible: win.tab === "websearch" && win.webEnabled
                                                 && !win.webHeaderShown
                                        Layout.fillWidth: true
                                        Layout.leftMargin: 8
                                        Layout.rightMargin: 8
                                        Layout.topMargin: 6
                                        // Same 3px line weight as the expanded notch bar
                                        // (ctx.lineWidth 3) so both progress lines match.
                                        Layout.preferredHeight: 3
                                        radius: 1.5
                                        color: Qt.rgba(Theme.cSurface.r, Theme.cSurface.g, Theme.cSurface.b, 0.55)
                                        // Hover is owned by webHeaderHoverZone (the single
                                        // content-sided band above the chrome); this handle
                                        // is purely the visual affordance now.
                                        // Clicking the line reveals the header (same action as
                                        // hovering the band); the hit area overhangs the 3px
                                        // line by 2px so it is aimable without thickening it
                                        // or reaching into the web body below.
                                        MouseArea {
                                            id: webHandleMa
                                            anchors.fill: parent
                                            anchors.margins: -2
                                            cursorShape: Qt.PointingHandCursor
                                            onClicked: win._webHeaderEnter()
                                        }
                                        Rectangle {
                                            anchors { left: parent.left; top: parent.top; bottom: parent.bottom }
                                            width: parent.width * ((win.webRev, win.activeView && win.activeView.loading)
                                                                   ? win.activeView.loadProgress / 100 : 0)
                                            visible: width > 0
                                            radius: 1.5
                                            color: Theme.cPrimary
                                        }
                                    }

                                    // ── Header collapse toggle in the top-bar notch ─────
                                    // A top bar spans the header width; at centre it curves
                                    // up around the chevron-circle-up toggle (4px clearance),
                                    // the icon straddling the bar so it stays inside the
                                    // header just above the tab strip. Clicking it collapses
                                    // the header; hover reveals as before. The bar doubles
                                    // as the site loading progress line: the loaded fraction
                                    // is overdrawn in Primary along the same notched path.
                                    Item {
                                        id: webHeaderToggleRow
                                        visible: win.webHeaderShown && win.webFullscreenTabId < 0
                                        Layout.fillWidth: true
                                        Layout.leftMargin: 8
                                        Layout.rightMargin: 8
                                        Layout.preferredHeight: 28
                                        readonly property real cx: width / 2
                                        readonly property real cy: 15
                                        Canvas {
                                            anchors.fill: parent
                                            property color barColor: Qt.rgba(Theme.cSurface.r, Theme.cSurface.g,
                                                                             Theme.cSurface.b, 0.55)
                                            property real frac: (win.webRev, win.activeView && win.activeView.loading)
                                                                ? win.activeView.loadProgress / 100 : 0
                                            onBarColorChanged: requestPaint()
                                            onFracChanged: requestPaint()
                                            onPaint: {
                                                var ctx = getContext("2d"); ctx.reset()
                                                ctx.lineWidth = 3
                                                ctx.lineCap = "round"
                                                var cx = webHeaderToggleRow.cx
                                                var cy = webHeaderToggleRow.cy
                                                ctx.strokeStyle = barColor
                                                ctx.beginPath()
                                                ctx.moveTo(0, cy)
                                                ctx.lineTo(cx - 14, cy)
                                                ctx.arc(cx, cy, 14, Math.PI, 2 * Math.PI, false)
                                                ctx.lineTo(width, cy)
                                                ctx.stroke()
                                                if (frac > 0) {
                                                    // Clip to the loaded fraction and re-stroke
                                                    // the same notched path in Primary.
                                                    ctx.save()
                                                    ctx.beginPath()
                                                    ctx.rect(0, 0, width * frac, height)
                                                    ctx.clip()
                                                    ctx.strokeStyle = Theme.cPrimary
                                                    ctx.beginPath()
                                                    ctx.moveTo(0, cy)
                                                    ctx.lineTo(cx - 14, cy)
                                                    ctx.arc(cx, cy, 14, Math.PI, 2 * Math.PI, false)
                                                    ctx.lineTo(width, cy)
                                                    ctx.stroke()
                                                    ctx.restore()
                                                }
                                            }
                                        }
                                        // Whole top-bar line is a collapse target: the
                                        // chevron alone is small, so clicking anywhere
                                        // on the notch row folds the header too.
                                        MouseArea {
                                            id: webRowCollapseMa
                                            anchors.fill: parent
                                            hoverEnabled: true
                                            cursorShape: Qt.PointingHandCursor
                                            onEntered: win._webHeaderEnter()
                                            onClicked: win._webHeaderCollapse()
                                        }
                                        // Icon-only toggle: the glyph fills the whole 20px hit
                                        // area, SurfaceTint at rest, Secondary while pressed
                                        // (animated both ways). No background disc behind it.
                                        Text {
                                            x: webHeaderToggleRow.cx - 10
                                            y: webHeaderToggleRow.cy - 10
                                            width: 20; height: 20
                                            horizontalAlignment: Text.AlignHCenter
                                            verticalAlignment: Text.AlignVCenter
                                            text: "\u{F139}"   // nf-fa-chevron_circle_up
                                            font.family: Theme.fontFamily
                                            font.pixelSize: 20
                                            color: webCollapseMa.pressed ? Theme.cSecondary : Theme.cSurfaceTint
                                            Behavior on color { ColorAnimation { duration: 120 } }
                                        }
                                        MouseArea {
                                            id: webCollapseMa
                                            x: webHeaderToggleRow.cx - 10
                                            y: webHeaderToggleRow.cy - 10
                                            width: 20; height: 20
                                            hoverEnabled: true
                                            cursorShape: Qt.PointingHandCursor
                                            onClicked: win._webHeaderCollapse()
                                        }
                                    }

                                    // ── Tab strip (websearch only) ───────────────
                                    // Real browser-style tabs — each tab owns a pooled
                                    // WebEngineView (below): clicking switches the visible
                                    // view; "+" opens SearXNG in a new tab; the trailing
                                    // glyph closes one (tearing its view down). The active
                                    // tab shows the live view title via win.activeView.
                                    RowLayout {
                                        id: tabStripRow
                                        visible: win.webHeaderShown && win.webFullscreenTabId < 0
                                        Layout.fillWidth: true
                                        Layout.leftMargin: 8
                                        Layout.rightMargin: 8
                                        Layout.topMargin: 0
                                        spacing: 4
                                        // Keeps the header open wherever the pointer sits in this
                                        // row -- a chip, the 4px gaps, the "+", the strip margins.
                                        // A HoverHandler is used rather than a MouseArea because a
                                        // handler never takes part in button hit-testing: sitting on
                                        // the row it sees every hover below it and still cannot eat
                                        // a click. (The band at z -1 covers the outer margins.)
                                        HoverHandler {
                                            id: tabStripHover
                                            onHoveredChanged: hovered ? win._webHeaderEnter() : win._webHeaderExit()
                                        }
                                        // Browser-style tab area: tabs SHARE the strip and
                                        // narrow as more open (title elides, then the tab
                                        // becomes icon-only) rather than keeping their size
                                        // and scrolling. The Flickable below stays as the
                                        // last resort: it only scrolls once every tab has
                                        // reached the icon floor. "+" trails the last tab.
                                        Flickable {
                                            id: tabFlick
                                            Layout.fillWidth: true
                                            // 28px of chips plus a 10px gutter. The gutter has to
                                            // hold the whole 9px bar: this is the only way to
                                            // scroll the strip now, and a bar that overlaps even a
                                            // few px of a chip steals those clicks back.
                                            Layout.preferredHeight: 38
                                            // NB: a Qt 6 Flickable has no `orientation`
                                            // (that is ListView/PathView) -- the scroll range is
                                            // implied by contentWidth vs width, which is also what
                                            // the overflow bar's policy binds to.
                                            // The row's own implicitWidth counts a spacing on both
                                            // sides of the zero-width slack sink, which would add a
                                            // phantom 4px of scroll to a strip that still fits, so
                                            // measure the content by the last real item instead.
                                            contentWidth: Math.max(tabFlick.width,
                                                                   webNewTabBtn.x + webNewTabBtn.width)
                                            contentHeight: 28
                                            boundsBehavior: Flickable.StopAtBounds
                                            // No mouse-driven panning: the overflow bar is the only
                                            // pointer route that scrolls the strip. An interactive
                                            // Flickable pans on a drag that starts on its own surface
                                            // -- the gaps between chips, the slack right of the "+",
                                            // the gutter under the tabs -- which made the chrome feel
                                            // like it was answering drags instead of clicks.
                                            // The bar, _scrollTabIntoView and any contentX assignment
                                            // keep working with panning off (verified: bar drag and
                                            // programmatic contentX both move the strip with
                                            // interactive false). A press on a chip is unaffected
                                            // either way, which is what the tab reorder drag
                                            // (webMoveTab) relies on.
                                            interactive: false
                                            clip: true
                                            // Own claim for the 10px gutter under the chips (and the
                                            // overflow bar in it): the chips only reach 28px, so this
                                            // is the strip surface that belongs to no row item below
                                            // it. Handlers cost nothing in input terms -- no buttons.
                                            HoverHandler {
                                                id: tabFlickHover
                                                onHoveredChanged: hovered ? win._webHeaderEnter() : win._webHeaderExit()
                                            }
                                            RowLayout {
                                                id: tabRow
                                                // At least the viewport wide, so a short strip still
                                                // fills it, and past implicitWidth once the tabs hit
                                                // their floor -- which is what the Flickable scrolls.
                                                // The trailing spacer inside takes the slack, so the
                                                // tabs stay packed at their 4px spacing instead of the
                                                // layout spreading them across the strip.
                                                width: Math.max(tabFlick.width, implicitWidth)
                                                height: 28
                                                spacing: 4
                                            Repeater {
                                            id: webTabRep
                                            model: (win.webRev, win.webTabs)
                                            delegate: Rectangle {
                                                required property int index
                                                required property var modelData
                                                id: tabDelegate
                                                // Equal slice of the strip, less the 28px "+" and its
                                                // gap that now share the row; _tabW clamps to the icon
                                                // floor and the historic 170px ceiling.
                                                readonly property real _slice: win._tabW(win.webTabs.length,
                                                                                         tabFlick.width - 32)
                                                readonly property string hcTip: tabLbl.text
                                                // The close affordances carry their own tip, the way
                                                // "+" says "New tab (CTRL + N)". Safe to show here
                                                // instead of the title: a chip only offers a close
                                                // button past 62px, where its title is still legible.
                                                readonly property string hcCloseTip: "Close tab (CTRL + W)"
                                                // Which chip the pointer is on. The chip's own
                                                // MouseAreas are authoritative (they sit above the
                                                // band now); chromeHotItem only bridges the 140ms
                                                // grace window of a handover from a neighbour, and a
                                                // press-drag reorder hides the overlay deliberately.
                                                readonly property bool hcHot: !tabSwitchMa.pressed
                                                                            && (tabSwitchMa.containsMouse
                                                                                || tabCloseMa.containsMouse
                                                                                || tabCloseGlyphMa.containsMouse
                                                                                || win.chromeHotItem === tabDelegate)
                                                Layout.preferredWidth: _slice
                                                Layout.minimumWidth: win.tabFloorW
                                                Layout.maximumWidth: win.tabCeilW
                                                Layout.preferredHeight: 28
                                                radius: 8
                                                color: index === win.activeWebTab
                                                       ? Qt.rgba(Theme.cSurface.r, Theme.cSurface.g, Theme.cSurface.b, 0.72)
                                                       : "transparent"
                                                border.width: 1
                                                border.color: Qt.rgba(win.wColor3.r, win.wColor3.g, win.wColor3.b, 0.18)
                                                RowLayout {
                                                    // Above the switch MouseArea below so the
                                                    // per-tab close glyph stays clickable.
                                                    z: 2
                                                    anchors.fill: parent
                                                    anchors.leftMargin: tabDelegate.width < 50 ? 4 : 8
                                                    anchors.rightMargin: 4
                                                    spacing: 4
                                                    // Site icon, read from the page's own <link>
                                                    // tags (see webIconProbeJs); the websearch
                                                    // glyph stands in until one loads.
                                                    Image {
                                                        id: tabIcon
                                                        readonly property string _src: (win.webRev, String(modelData.icon || ""))
                                                        // Sites regularly declare a <link> icon that
                                                        // 404s, so the bare /favicon.ico is kept as a
                                                        // second attempt before the glyph returns.
                                                        readonly property string _alt: {
                                                            const m = String(modelData.url || "").match(/^(https?:\/\/[^\/]+)/)
                                                            return m ? m[1] + "/favicon.ico" : ""
                                                        }
                                                        property bool _altTried: false
                                                        visible: _src.length > 0 && status === Image.Ready
                                                        source: _src
                                                        onSourceChanged: if (source.toString() !== _alt) _altTried = false
                                                        onStatusChanged: {
                                                            if (status !== Image.Error || _altTried) return
                                                            if (!_alt.length || _src === _alt) return
                                                            _altTried = true
                                                            const t = win.webTabs[index]
                                                            if (t) { t.icon = _alt; win.webRev++ }
                                                        }
                                                        sourceSize.width: 32; sourceSize.height: 32
                                                        Layout.preferredWidth: 14
                                                        Layout.preferredHeight: 14
                                                        fillMode: Image.PreserveAspectFit
                                                        smooth: true; asynchronous: true; cache: true
                                                    }
                                                    Text {
                                                        visible: !tabIcon.visible
                                                        text: "\u{F059F}"
                                                        font.family: Theme.fontFamily
                                                        font.pixelSize: 12
                                                        color: Qt.alpha(Theme.cOnSurf, 0.55)
                                                    }
                                                    // Volume glyph while this tab's document has a
                                                    // live <video>/<audio>; dimmed when it is muted.
                                                    Text {
                                                        id: tabMediaBadge
                                                        readonly property bool _playing: (win.webRev, modelData.media === "Playing")
                                                        visible: _playing
                                                        text: modelData.muted ? "\u{F026}" : "\u{F028}"
                                                        font.family: Theme.fontFamily
                                                        font.pixelSize: 11
                                                        color: modelData.muted ? Qt.alpha(Theme.cOnSurf, 0.5) : Theme.cPrimary
                                                    }
                                                    Text {
                                                        id: tabLbl
                                                        // Narrowed past this point the title is
                                                        // dropped and the tab is icon-only.
                                                        visible: tabDelegate.width > 62
                                                        Layout.fillWidth: true
                                                        text: (win.webRev, index === win.activeWebTab && win.tab === "websearch" && win.activeView)
                                                              ? (win.activeView.title || (win.activeView.url ? win.activeView.url.toString() : "New Tab"))
                                                              : (modelData.title || modelData.url || "New Tab")
                                                        elide: Text.ElideRight
                                                        font.pixelSize: 11
                                                        color: index === win.activeWebTab ? Theme.cOnSurf : Qt.alpha(Theme.cOnSurf, 0.65)
                                                    }
                                                    Item {
                                                        Layout.preferredWidth: 18; Layout.preferredHeight: 18
                                                        visible: win.webTabs.length > 1 && tabDelegate.width > 84
                                                        Text { anchors.centerIn: parent; text: "\u{F0156}"; font.family: Theme.fontFamily; font.pixelSize: 11; color: Qt.alpha(Theme.cOnSurf, 0.6) }
                                                        MouseArea {
                                                            id: tabCloseGlyphMa
                                                            anchors.fill: parent
                                                            hoverEnabled: true
                                                            cursorShape: Qt.PointingHandCursor
                                                            // Hovering the glyph covers the chip's own
                                                            // MouseArea, so claim the tip/hot state here
                                                            // to keep it from dropping mid-chip.
                                                            onEntered: win._chromeTipShow(tabDelegate.hcCloseTip, tabDelegate, tabCloseGlyphMa)
                                                            onExited: win._chromeTipHide(tabDelegate, tabCloseGlyphMa)
                                                            onClicked: win.webCloseTab(index)
                                                        }
                                                    }
                                                }
                                                MouseArea {
                                                    id: tabSwitchMa
                                                    anchors.fill: parent
                                                    hoverEnabled: true
                                                    acceptedButtons: Qt.LeftButton | Qt.MiddleButton
                                                    cursorShape: Qt.PointingHandCursor
                                                    // Every chrome item claims its own hover now: the
                                                    // band sits BELOW the rows, so nothing up here can
                                                    // eat a click and containsMouse is trustworthy.
                                                    // Click switches tab; press-and-drag horizontally
                                                    // past ~60% of a tab reorders it (webMoveTab).
                                                    onEntered: win._chromeTipShow(tabDelegate.hcTip, tabDelegate, tabSwitchMa)
                                                    onExited: win._chromeTipHide(tabDelegate, tabSwitchMa)
                                                    property real _sx: 0
                                                    property int _di: -1
                                                    onPressed: function (m) {
                                                        // Middle-click closes the tab, the way
                                                        // every browser does it: the reliable
                                                        // exit for a chip too narrow to show a
                                                        // glyph at all.
                                                        if (m.button === Qt.MiddleButton) {
                                                            win._chromeTipHide()
                                                            win.chromeHotItem = null
                                                            win.webCloseTab(index)
                                                            return
                                                        }
                                                        _sx = m.x; _di = index
                                                        // A reorder drag moves the chip out from under
                                                        // the pointer, so drop the tip and the hot flag
                                                        // instead of leaving them frozen on a tab that is
                                                        // no longer where it was.
                                                        win._chromeTipHide()
                                                        win.chromeHotItem = null
                                                    }
                                                    onPositionChanged: function (m) {
                                                        if (_di < 0) return
                                                        const dx = m.x - _sx
                                                        const w = parent.width || 1
                                                        if (dx > w * 0.6 && _di < win.webTabs.length - 1) {
                                                            win.webMoveTab(_di, _di + 1); _di++; _sx = m.x
                                                        } else if (dx < -w * 0.6 && _di > 0) {
                                                            win.webMoveTab(_di, _di - 1); _di--; _sx = m.x
                                                        }
                                                    }
                                                    onReleased: {
                                                        // A click (no reorder) switches the tab. The
                                                        // pointer is still on the chip, so re-claim the
                                                        // tip instead of letting it fade: nothing else
                                                        // will deliver an enter until it leaves and
                                                        // comes back.
                                                        if (_di === index) {
                                                            win._chromeTipShow(tabDelegate.hcTip, tabDelegate, tabSwitchMa)
                                                            win.webSwitchTab(index)
                                                        }
                                                        _di = -1
                                                    }
                                                }
                                                // Narrow-chip close. Past 84px the glyph
                                                // lives in the row; below that it is dropped
                                                // for space, which left a small tab with no
                                                // reachable close at all. On hover it is
                                                // painted OVER the chip instead: a 18px
                                                // button on the right at medium width (the
                                                // left of the chip still selects the tab),
                                                // and the whole face at the icon floor,
                                                // where there is nothing else on it to hit.
                                                // Hover state is the chip's own hcHot (its
                                                // MouseAreas are above the band now), with
                                                // chromeHotItem only covering the short grace
                                                // window of a handover from a neighbouring tab.
                                                Rectangle {
                                                    id: tabCloseOverlay
                                                    z: 3
                                                    // "Absolute min size" is now the chip
                                                    // floor itself (tabFloorW), not the old
                                                    // 40px sliver, so the full-face cover
                                                    // starts there: at the floor the whole
                                                    // chip becomes the close target on hover,
                                                    // a few px wider it only overlays the
                                                    // title end.
                                                    readonly property bool _full:
                                                        tabDelegate.width <= win.tabFloorW + 4
                                                        && index === win.activeWebTab
                                                    visible: win.webTabs.length > 1
                                                             && tabDelegate.width <= 84
                                                             && tabDelegate.hcHot
                                                    anchors.verticalCenter: parent.verticalCenter
                                                    anchors.right: parent.right
                                                    anchors.rightMargin: _full ? 0 : 3
                                                    width: _full ? tabDelegate.width : 18
                                                    height: _full ? tabDelegate.height : 18
                                                    radius: _full ? tabDelegate.radius : 6
                                                    color: _full
                                                           ? Qt.rgba(Theme.cSurfHi.r, Theme.cSurfHi.g, Theme.cSurfHi.b, 0.85)
                                                           : "transparent"
                                                    Text {
                                                        anchors.centerIn: parent
                                                        text: "\u{F0156}"
                                                        font.family: Theme.fontFamily
                                                        font.pixelSize: 11
                                                        color: Qt.alpha(Theme.cOnSurf, 0.85)
                                                    }
                                                    MouseArea {
                                                        id: tabCloseMa
                                                        anchors.fill: parent
                                                        hoverEnabled: true
                                                        cursorShape: Qt.PointingHandCursor
                                                        // The overlay covers the chip's switch area, so
                                                        // it has to hold the hover claim itself or the
                                                        // overlay would withdraw the moment it is reached
                                                        // (it covers its own trigger). NB: keep the claim
                                                        // pointed at the chip, not the overlay.
                                                        onEntered: win._chromeTipShow(tabDelegate.hcCloseTip, tabDelegate, tabCloseMa)
                                                        onExited: win._chromeTipHide(tabDelegate, tabCloseMa)
                                                        onClicked: {
                                                            win._chromeTipHide()
                                                            win.chromeHotItem = null
                                                            win.webCloseTab(index)
                                                        }
                                                    }
                                                }
                                            }
                                            }
                                            // New tab, packed directly after the last tab
                                            // instead of pinned to the strip's right edge.
                                            // The filler below eats the leftover width, which
                                            // is also what keeps the tabs at their 4px gaps
                                            // rather than letting the layout spread them out.
                                            Rectangle {
                                                id: webNewTabBtn
                                                readonly property string hcTip: "New tab (CTRL + N)"
                                                readonly property bool hcHot: win.chromeHotItem === webNewTabBtn
                                                                            || webNewTabMa.containsMouse
                                                Layout.preferredWidth: 28; Layout.preferredHeight: 28; radius: 8
                                                color: hcHot
                                                       ? Qt.rgba(Theme.cSurfHi.r, Theme.cSurfHi.g, Theme.cSurfHi.b, 0.70)
                                                       : "transparent"
                                                border.width: 1
                                                border.color: Qt.rgba(win.wColor3.r, win.wColor3.g, win.wColor3.b, 0.18)
                                                Text { anchors.centerIn: parent; text: "\u{F0415}"; font.family: Theme.fontFamily; font.pixelSize: 14; color: Theme.cOnSurf }
                                                MouseArea {
                                                    id: webNewTabMa
                                                    anchors.fill: parent
                                                    hoverEnabled: true
                                                    cursorShape: Qt.PointingHandCursor
                                                    onEntered: {
                                                        win._webHeaderEnter()
                                                        win._chromeTipShow(parent.hcTip, parent)
                                                    }
                                                    onExited: win._chromeTipHide(parent)
                                                    onClicked: { win._chromeTipHide(); win.webNewTab("") }
                                                }
                                            }
                                            Item {
                                                Layout.fillWidth: true
                                                Layout.preferredWidth: 0
                                                Layout.preferredHeight: 1
                                            }
                                            }
                                            // Overflow bar: 3px of cPrimary with fully
                                            // rounded ends (radius 6 on a 3px rail). The
                                            // style's own handle fades out when the strip
                                            // is idle, which is useless for a tab row you
                                            // are trying to find a tab in, so the content
                                            // item is replaced with a solid pill and the
                                            // track is dropped.
                                            ScrollBar.horizontal: ScrollBar {
                                                id: tabScrollBar
                                                // AsNeeded does NOT hide the bar again once
                                                // the strip fits in this style, which would
                                                // leave a stray pill under a one-tab strip.
                                                policy: tabFlick.contentWidth > tabFlick.width + 1
                                                        ? ScrollBar.AlwaysOn : ScrollBar.AlwaysOff
                                                implicitHeight: 9
                                                implicitWidth: 9
                                                // The control sizes the handle to the bar minus
                                                // its own padding (9 -> 5px here), so the pill is
                                                // drawn inside it at the requested 3px: a 3px
                                                // interactive strip cannot be caught with a
                                                // pointer, and this keeps the bar draggable and
                                                // hoverable without changing how it looks. The
                                                // strip reserves a 10px gutter under the chips, so
                                                // the 9px bar sits clear of them (measured in the
                                                // offscreen harness: bar y=29..38, pill centred at
                                                // y=32, chips end at 28).
                                                contentItem: Item {
                                                    Rectangle {
                                                        anchors.verticalCenter: parent.verticalCenter
                                                        width: parent.width
                                                        height: 3
                                                        radius: 6
                                                        color: Theme.cPrimary
                                                    }
                                                }
                                                background: Item {}
                                            }
                                        }
                                    }

                                    // ── Nav toolbar ──────────────────────────────
                                    // Order: home · reload · back · address bar ·
                                    // forward · bookmark toggle · bookmarks library ·
                                    // clear-credentials. The old leading "back to
                                    // launcher" glyph is gone (the tab-pill already
                                    // carries the apps toggle). back/forward/home use
                                    // a larger glyph so they match the reload circle.
                                    RowLayout {
                                        id: webNavRow
                                        visible: win.webHeaderShown && win.webFullscreenTabId < 0
                                        Layout.fillWidth: true
                                        Layout.leftMargin: 10
                                        Layout.rightMargin: 10
                                        Layout.topMargin: 0
                                        Layout.bottomMargin: 2
                                        spacing: 6
                                        // See the tab strip row: keeps the header open over any part
                                        // of this row (glyphs, address bar, gaps) without ever
                                        // competing with them for a click.
                                        HoverHandler {
                                            id: navRowHover
                                            onHoveredChanged: hovered ? win._webHeaderEnter() : win._webHeaderExit()
                                        }
                                        WebNavBtn { glyphSize: 19; glyph: "\u{2302}"; tint: Theme.cOnSurf; tip: "Home"; handler: function () { win.webNavigateActive(win.searxBase) } }
                                        WebNavBtn { glyph: "\u{F0453}"; tint: Theme.cOnSurf; tip: "Reload"; handler: function () { if (win.activeView) win.activeView.reload() } }
                                        WebNavBtn {
                                            glyphSize: 19
                                            glyph: "\u{21B6}"; enabled: win.activeView ? win.activeView.canGoBack : false
                                            tint: (win.webRev, win.activeView && win.activeView.canGoBack) ? Theme.cOnSurf : Qt.alpha(Theme.cOnSurf, 0.35)
                                            tip: "Back"
                                            handler: function () { if (win.activeView && win.activeView.canGoBack) win.activeView.goBack() }
                                        }

                                        // Editable address bar: shows the live URL, but
                                        // the user can type/paste a URL (or a search)
                                        // and press Enter / the go-arrow to navigate.
                                        Rectangle {
                                            Layout.fillWidth: true; Layout.preferredHeight: 30; radius: 8
                                            color: urlInput.activeFocus
                                                   ? Qt.rgba(Theme.cSurface.r, Theme.cSurface.g, Theme.cSurface.b, 0.82)
                                                   : Qt.rgba(Theme.cSurface.r, Theme.cSurface.g, Theme.cSurface.b, 0.55)
                                            border.width: 1
                                            border.color: urlInput.activeFocus ? Theme.cPrimary
                                                       : Qt.rgba(win.wColor3.r, win.wColor3.g, win.wColor3.b, 0.20)
                                            RowLayout {
                                                anchors { fill: parent; leftMargin: 10; rightMargin: 6 }
                                                spacing: 4
                                                TextInput {
                                                    id: urlInput
                                                    Layout.fillWidth: true
                                                    Layout.alignment: Qt.AlignVCenter
                                                    color: Theme.cOnSurf
                                                    font.pixelSize: 11
                                                    verticalAlignment: TextInput.AlignVCenter
                                                    clip: true
                                                    selectByMouse: true
                                                    persistentSelection: false
                                                    selectionColor: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.1)
                                                    function _sync() { urlInput.text = win._urlDisplayText() }
                                                    function _go() {
                                                        var raw = urlInput.text.trim()
                                                        urlInput.focus = false
                                                        if (!raw) { urlInput._sync(); return }
                                                        if (!/^[a-zA-Z][a-zA-Z0-9+.\-]*:\/\//.test(raw)) {
                                                            if (/^(localhost|\d{1,3}(\.\d{1,3}){3})(:\d+)?(\/.*)?$/.test(raw)
                                                                || /^[a-zA-Z0-9.\-]+\.[a-zA-Z]{2,}(:\d+)?(\/.*)?$/.test(raw))
                                                                raw = "https://" + raw
                                                            else
                                                                raw = win.searxBase + "?q=" + encodeURIComponent(raw)
                                                        }
                                                        win.webNavigateActive(raw)
                                                    }
                                                    Component.onCompleted: urlInput._sync()
                                                    onActiveFocusChanged: {
                                                        win.webHeaderKeepFocus = activeFocus
                                                        if (activeFocus) { urlInput.text = win._urlBarText(); urlInput.selectAll() }
                                                        else urlInput._sync()
                                                    }
                                                    onAccepted: urlInput._go()
                                                    Keys.onEscapePressed: { urlInput._sync(); urlInput.focus = false }
                                                    // Right-click edit menu (themed like the page
                                                    // context menu). Right button only, so left-drag
                                                    // selection still reaches the TextInput.
                                                    MouseArea {
                                                        anchors.fill: parent
                                                        acceptedButtons: Qt.RightButton
                                                        onClicked: {
                                                            urlInput.forceActiveFocus()
                                                            // Snapshot the edit state at open time: hovering
                                                            // into the menu can unfocus the input and clear
                                                            // its live selection, so the menu must not depend
                                                            // on it staying focused while open.
                                                            urlContextMenu.selStart = urlInput.selectionStart
                                                            urlContextMenu.selEnd   = urlInput.selectionEnd
                                                            urlContextMenu.hadUndo  = urlInput.canUndo
                                                            urlContextMenu.clipText = Quickshell.clipboardText
                                                            urlContextMenu.hasText  = urlInput.text !== ""
                                                            urlContextMenu.popup()
                                                        }
                                                    }
                                                    Connections {
                                                        target: win
                                                        function onWebRevChanged() { if (!urlInput.activeFocus) urlInput._sync() }
                                                    }
                                                }
                                                // Go arrow — only while editing the field.
                                                Item {
                                                    Layout.preferredWidth: 22; Layout.preferredHeight: 22
                                                    visible: urlInput.activeFocus
                                                    Text { anchors.centerIn: parent; text: "\u{EA9F}"; font.family: Theme.fontFamily; font.pixelSize: 15; color: Theme.cPrimary }
                                                    MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: urlInput._go() }
                                                }
                                            }
                                        }

                                        WebNavBtn {
                                            glyphSize: 19
                                            glyph: "\u{21B7}"; enabled: win.activeView ? win.activeView.canGoForward : false
                                            tint: (win.webRev, win.activeView && win.activeView.canGoForward) ? Theme.cOnSurf : Qt.alpha(Theme.cOnSurf, 0.35)
                                            tip: "Forward"
                                            handler: function () { if (win.activeView && win.activeView.canGoForward) win.activeView.goForward() }
                                        }

                                        // Bookmark the page currently shown (checked when saved).
                                        WebNavBtn {
                                            glyph: (win.webRev, WebBookmarksState.isBookmarked(win.activeView ? win.activeView.url : "")) ? "\u{F00C1}" : "\u{F00C0}"
                                            tint: (win.webRev, WebBookmarksState.isBookmarked(win.activeView ? win.activeView.url : "")) ? Theme.cPrimary : Theme.cOnSurf
                                            tip: "Bookmark page"
                                            handler: function () { if (win.activeView) win.webToggleBookmark(win.activeView.url, win.activeView.title) }
                                        }

                                        // Open the saved-bookmarks library.
                                        WebNavBtn {
                                            glyph: "\u{F00C3}"
                                            tint: win.webShowBookmarks ? Theme.cPrimary : Theme.cOnSurf
                                            tip: "Bookmarks"
                                            handler: function () { win.webShowBookmarks = !win.webShowBookmarks; win.webShowCredentials = false; win.webShowDownloads = false; win.webShowHistory = false }
                                        }

                                        // Open the saved-credentials (cookies) library.
                                        WebNavBtn {
                                            glyph: "\u{EDE4}"
                                            tint: win.webShowCredentials ? Theme.cPrimary : Theme.cOnSurf
                                            tip: "Saved sign-ins"
                                            handler: function () {
                                                win.webShowCredentials = !win.webShowCredentials
                                                win.webShowBookmarks = false
                                                win.webShowDownloads = false
                                                win.webShowHistory = false
                                                if (win.webShowCredentials) win.webRefreshCredOrigins()
                                            }
                                        }

                                        // Downloads indicator + dropdown. The badge shows
                                        // the live count while anything is in flight, else
                                        // the total tracked (hidden when none).
                                        Rectangle {
                                            Layout.preferredWidth: 34; Layout.preferredHeight: 30; radius: 8
                                            // Match the other WebNavBtn toggles exactly: the
                                            // active/open state is shown by the glyph tint only
                                            // (below), never by repainting this surface, so the
                                            // backdrop stays idle surface / hover like the rest.
                                            color: dlBtnMa.containsMouse
                                                   ? Qt.rgba(Theme.cSurfHi.r, Theme.cSurfHi.g, Theme.cSurfHi.b, 0.70)
                                                   : Qt.rgba(Theme.cSurface.r, Theme.cSurface.g, Theme.cSurface.b, 0.45)
                                            border.width: 1
                                            border.color: Qt.rgba(win.wColor3.r, win.wColor3.g, win.wColor3.b, 0.22)
                                            Behavior on color { ColorAnimation { duration: 110 } }
                                            Text {
                                                anchors.centerIn: parent
                                                text: "\u{F01DA}"        // nf-md-download
                                                font.family: Theme.fontFamily; font.pixelSize: 17
                                                color: win.webShowDownloads ? Theme.cPrimary : Theme.cOnSurf
                                            }
                                            Rectangle {
                                                id: dlBadge
                                                visible: win.webDownloads.length > 0
                                                anchors.right: parent.right; anchors.top: parent.top
                                                width: Math.max(15, dlBadgeLbl.implicitWidth + 6); height: 15; radius: 8
                                                color: win.webActiveDownloads > 0 ? Theme.cPrimary : Qt.alpha(Theme.cPrimary, 0.55)
                                                Text {
                                                    id: dlBadgeLbl
                                                    anchors.centerIn: parent
                                                    text: win.webActiveDownloads > 0 ? win.webActiveDownloads : win.webDownloads.length
                                                    font.pixelSize: 9; font.bold: true
                                                    color: Theme.cOnPrimary
                                                }
                                            }
                                            // Spinning nf-md-dots_circle progress ring behind
                                            // the count pill while anything is in flight.
                                            Text {
                                                id: dlSpin
                                                visible: win.webActiveDownloads > 0
                                                anchors.centerIn: dlBadge
                                                z: -1
                                                text: "\u{F1978}"        // nf-md-dots_circle
                                                font.family: Theme.fontFamily
                                                font.pixelSize: 22
                                                color: Theme.cPrimary
                                                RotationAnimator on rotation {
                                                    from: 0; to: 360
                                                    duration: 1000
                                                    loops: Animation.Infinite
                                                    running: win.webActiveDownloads > 0
                                                }
                                            }
                                            MouseArea {
                                                id: dlBtnMa
                                                anchors.fill: parent
                                                hoverEnabled: true
                                                cursorShape: Qt.PointingHandCursor
                                                onClicked: {
                                                    win.webShowDownloads = !win.webShowDownloads
                                                    win.webShowHistory = false
                                                    win.webShowBookmarks = false
                                                    win.webShowCredentials = false
                                                }
                                            }
                                        }

                                        // History dropdown.
                                        WebNavBtn {
                                            glyph: "\u{F02DA}"        // nf-md-history
                                            tint: win.webShowHistory ? Theme.cPrimary : Theme.cOnSurf
                                            tip: "History"
                                            handler: function () {
                                                win.webShowHistory = !win.webShowHistory
                                                win.webShowDownloads = false
                                                win.webShowBookmarks = false
                                                win.webShowCredentials = false
                                            }
                                        }

                                        // Ad/tracker blocker toggle (shield-check ON /
                                        // shield-off dim). Re-injects the blocker into
                                        // every live tab and reloads them.
                                        WebNavBtn {
                                            glyph: win.webAdBlockEnabled ? "\u{F0565}" : "\u{F099E}"
                                            tint: win.webAdBlockEnabled ? Theme.cPrimary : Qt.alpha(Theme.cOnSurf, 0.4)
                                            tip: win.webAdBlockEnabled ? "Ad-blocker: On" : "Ad-blocker: Off"
                                            handler: function () { win.webToggleAdBlock() }
                                        }

                                        // Open the current page in the system default
                                        // browser (nf-md-web) -- handy for sites that want
                                        // a real Chrome, WebAuthn, or downloads the
                                        // embedded view can't handle.
                                        WebNavBtn {
                                            glyph: "\u{F059F}"
                                            tint: Theme.cOnSurf
                                            tip: "Open in default browser"
                                            handler: function () {
                                                var v = win.activeView
                                                if (v && v.url) Qt.openUrlExternally(v.url.toString())
                                            }
                                        }
                                    }

                                    // ── The web view + SearXNG-down overlay ──────
                                    Item {
                                        id: webBody
                                        Layout.fillWidth: true
                                        Layout.fillHeight: true
                                        clip: true
                                        // Rounded wrap (12px on all four corners, workspace
                                        // included): QtQuick clip is rectangular and ignores
                                        // radius, so the rounding comes from a layer mask.
                                        layer.enabled: true
                                        layer.effect: MultiEffect {
                                            maskEnabled: true
                                            maskSource: webMask
                                            maskThresholdMin: 0.5
                                            maskSpreadAtMin: 1.0
                                        }
                                        Item {
                                            id: webMask
                                            anchors.fill: parent
                                            opacity: 0
                                            layer.enabled: true
                                            // Single rounded rect masks all four corners (per-corner
                                            // group props are unsupported in this build).
                                            Rectangle {
                                                anchors.fill: parent
                                                radius: 12
                                                color: "white"
                                            }
                                        }

                                        // ── Per-tab view pool (imperative) ───────────────────
                                        // webViewContainer hosts one WebEngineView per
                                        // websearch tab, created on demand by _ensureView()
                                        // from tabViewProto and keyed by the tab's stable id.
                                        // A view loads its URL once and is never re-bound to
                                        // model data, so tab churn never reloads a page. Only
                                        // the active tab's view is visible; closing a tab
                                        // destroys just its view (releasing the renderer).
                                        Item {
                                            id: webViewContainer
                                            anchors.fill: parent
                                        }
                                        // Themed right-click menu for web tabs: accepting the
                                        // context-menu request suppresses Qt's unthemed default
                                        // popup; this one matches the agent workspace palette
                                        // (cOnSecondary surface, cPrimary text, 10% cPrimary
                                        // hover). Only actions that work inside the embedded
                                        // view are offered -- no new-window/loop/save-media/
                                        // save-page dead ends -- and "Open link in new tab"
                                        // joins the launcher tab pool in the background.
                                        // Menu width: the style's ListView contentItem contributes
                                        // no implicit width and a plain background Rectangle has
                                        // none either (the stock background supplies 200), so size
                                        // the popup from the longest label: text insets 10+14 plus
                                        // menu padding 4+4.
                                        FontMetrics { id: cmFontMetrics; font.pixelSize: 12 }
                                        Menu {
                                            id: webContextMenu
                                            property var targetView: null
                                            property string linkUrl: ""
                                            property string mediaUrl: ""
                                            property bool mediaIsImage: false
                                            property string selectedText: ""
                                            padding: 4
                                            implicitWidth: Math.ceil(cmFontMetrics.advanceWidth("Open link in new tab")) + 32
                                            background: Rectangle {
                                                radius: 10
                                                color: Theme.cOnSecondary
                                                border.width: 1
                                                border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.25)
                                            }
                                            WebMenuItem {
                                                text: "Back"
                                                enabled: webContextMenu.targetView && webContextMenu.targetView.canGoBack
                                                onTriggered: webContextMenu.targetView.goBack()
                                            }
                                            WebMenuItem {
                                                text: "Forward"
                                                enabled: webContextMenu.targetView && webContextMenu.targetView.canGoForward
                                                onTriggered: webContextMenu.targetView.goForward()
                                            }
                                            WebMenuItem {
                                                text: "Reload"
                                                onTriggered: webContextMenu.targetView.reload()
                                            }
                                            MenuSeparator {
                                                visible: webContextMenu.linkUrl !== "" || webContextMenu.mediaUrl !== "" || webContextMenu.selectedText !== ""
                                                // Same collapse as the items: no slot when hidden.
                                                implicitHeight: visible ? 13 : 0
                                                verticalPadding: visible ? 6 : 0
                                                contentItem: Rectangle {
                                                    implicitHeight: 1
                                                    color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.15)
                                                }
                                            }
                                            WebMenuItem {
                                                text: "Open link in new tab"
                                                visible: webContextMenu.linkUrl !== ""
                                                // Backgrounded on purpose (browser convention), but
                                                // anchored to the tab the link was right-clicked in --
                                                // targetView.tabId, not the focused index, so it is
                                                // correct even if focus moved between the two clicks.
                                                onTriggered: win.webNewTab(webContextMenu.linkUrl, false,
                                                        webContextMenu.targetView ? webContextMenu.targetView.tabId : -1)
                                            }
                                            WebMenuItem {
                                                text: "Save link"
                                                visible: webContextMenu.linkUrl !== ""
                                                onTriggered: webContextMenu.targetView.triggerWebAction(WebEngineView.DownloadLinkToDisk)
                                            }
                                            WebMenuItem {
                                                text: "Copy link address"
                                                visible: webContextMenu.linkUrl !== ""
                                                onTriggered: webContextMenu.targetView.triggerWebAction(WebEngineView.CopyLinkToClipboard)
                                            }
                                            WebMenuItem {
                                                text: "Copy media address"
                                                visible: webContextMenu.mediaUrl !== ""
                                                onTriggered: webContextMenu.targetView.triggerWebAction(
                                                    webContextMenu.mediaIsImage ? WebEngineView.CopyImageUrlToClipboard
                                                                                : WebEngineView.CopyMediaUrlToClipboard)
                                            }
                                            WebMenuItem {
                                                text: "Copy"
                                                visible: webContextMenu.selectedText !== ""
                                                onTriggered: webContextMenu.targetView.triggerWebAction(WebEngineView.Copy)
                                            }
                                        }
                                        // Right-click edit menu for the address bar. Same surface
                                        // and item palette as the page context menu; accelerators
                                        // are shown for the standard edit shortcuts. TextInput has
                                        // no native undo/cut/copy/paste menu, so these call its
                                        // built-in edit methods directly.
                                        Menu {
                                            id: urlContextMenu
                                            // Do NOT steal focus from urlInput: opening the menu must
                                            // keep the input's selection / undo stack alive so Cut / Copy /
                                            // Delete / Undo stay enabled and act on the right text.
                                            focus: false
                                            // Render inline (not as a separate popup window): a windowed
                                            // menu activates its own window and drops urlInput's active
                                            // focus, whose onActiveFocusChanged then re-syncs the text and
                                            // undoes Cut/Delete. Inline keeps focus + selection highlight
                                            // on the url bar for the whole time the menu is open.
                                            popupType: Popup.Item
                                            // Snapshot of the input state captured when the menu opened.
                                            property int selStart: 0
                                            property int selEnd: 0
                                            property bool hadUndo: false
                                            property string clipText: ""
                                            property bool hasText: false
                                            function _restoreSel() {
                                                urlInput.forceActiveFocus()
                                                urlInput.select(selStart, selEnd)
                                            }
                                            padding: 4
                                            implicitWidth: Math.ceil(cmFontMetrics.advanceWidth("Paste and go")) + 86
                                            background: Rectangle {
                                                radius: 10
                                                color: Theme.cOnSecondary
                                                border.width: 1
                                                border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.25)
                                            }
                                            WebMenuItem {
                                                text: "Undo"; accel: "Ctrl+Z"
                                                enabled: urlContextMenu.hadUndo
                                                onTriggered: { urlInput.forceActiveFocus(); urlInput.undo() }
                                            }
                                            WebMenuItem {
                                                text: "Cut"; accel: "Ctrl+X"
                                                enabled: urlContextMenu.selStart !== urlContextMenu.selEnd
                                                onTriggered: { urlContextMenu._restoreSel(); urlInput.cut() }
                                            }
                                            WebMenuItem {
                                                text: "Copy"; accel: "Ctrl+C"
                                                enabled: urlContextMenu.selStart !== urlContextMenu.selEnd
                                                onTriggered: { urlContextMenu._restoreSel(); urlInput.copy() }
                                            }
                                            WebMenuItem {
                                                text: "Paste"; accel: "Ctrl+V"
                                                enabled: urlContextMenu.clipText !== ""
                                                onTriggered: { urlContextMenu._restoreSel(); urlInput.paste() }
                                            }
                                            WebMenuItem {
                                                text: "Paste and go"
                                                enabled: urlContextMenu.clipText !== ""
                                                onTriggered: { urlContextMenu._restoreSel(); urlInput.paste(); urlInput._go() }
                                            }
                                            MenuSeparator {
                                                implicitHeight: 13
                                                verticalPadding: 6
                                                contentItem: Rectangle {
                                                    implicitHeight: 1
                                                    color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.15)
                                                }
                                            }
                                            WebMenuItem {
                                                text: "Delete"
                                                enabled: urlContextMenu.selStart !== urlContextMenu.selEnd
                                                onTriggered: { urlContextMenu._restoreSel(); urlInput.remove(urlInput.selectionStart, urlInput.selectionEnd - urlInput.selectionStart) }
                                            }
                                            WebMenuItem {
                                                text: "Select all"; accel: "Ctrl+A"
                                                enabled: urlContextMenu.hasText
                                                onTriggered: { urlInput.forceActiveFocus(); urlInput.selectAll() }
                                            }
                                        }
                                        // Themed HTML <select> dropdown overlay for SearXNG
                                        // preferences (replaces native Wayland/Chromium popups
                                        // that dismiss on pointer move).
                                        Item {
                                            id: webSelectPopup
                                            anchors.fill: webViewContainer
                                            z: 250
                                            visible: false
                                            property var targetView: null
                                            property string selId: ""
                                            property var opts: []
                                            property int selectedIndex: -1
                                            property real boxX: 0
                                            property real boxY: 0
                                            property real boxW: 220

                                            function showSelect(view, data) {
                                                targetView = view
                                                selId = String(data.id || "")
                                                opts = data.opts || []
                                                selectedIndex = (typeof data.selectedIndex === "number") ? data.selectedIndex : -1
                                                var w = Math.max(180, Math.min(340, Number(data.w || 220)))
                                                var h = Math.min(280, Math.max(36, opts.length * 30 + 10))
                                                var px = Math.max(4, Math.min(width - w - 4, Number(data.x || 0)))
                                                var py = Number(data.y || 0) + 4
                                                if (py + h > height - 4) py = Math.max(4, py - h - 38)
                                                boxW = w
                                                boxX = px
                                                boxY = py
                                                visible = true
                                                if (selectedIndex >= 0 && selectedIndex < opts.length)
                                                    webSelectList.positionViewAtIndex(selectedIndex, ListView.Center)
                                            }

                                            MouseArea {
                                                anchors.fill: parent
                                                onClicked: webSelectPopup.visible = false
                                            }

                                            Rectangle {
                                                x: webSelectPopup.boxX
                                                y: webSelectPopup.boxY
                                                width: webSelectPopup.boxW
                                                height: Math.min(280, Math.max(36, webSelectPopup.opts.length * 30 + 10))
                                                radius: 10
                                                color: Theme.cOnSecondary
                                                border.width: 1
                                                border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.28)
                                                clip: true

                                                ListView {
                                                    id: webSelectList
                                                    anchors { fill: parent; margins: 5 }
                                                    model: webSelectPopup.opts
                                                    clip: true
                                                    boundsBehavior: Flickable.StopAtBounds
                                                    ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }
                                                    delegate: Rectangle {
                                                        required property var modelData
                                                        required property int index
                                                        readonly property bool isCur: index === webSelectPopup.selectedIndex
                                                        width: webSelectList.width
                                                        height: 30
                                                        radius: 6
                                                        color: isCur
                                                               ? Qt.rgba(Theme.cSurfaceTint.r, Theme.cSurfaceTint.g, Theme.cSurfaceTint.b, 0.25)
                                                               : optMa.containsMouse
                                                                 ? Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.10)
                                                                 : "transparent"
                                                        Text {
                                                            anchors { fill: parent; leftMargin: 10; rightMargin: 10 }
                                                            verticalAlignment: Text.AlignVCenter
                                                            elide: Text.ElideRight
                                                            text: String(modelData.t || "")
                                                            font.family: Config.labelFont
                                                            font.pixelSize: 12
                                                            font.weight: isCur ? Font.DemiBold : Font.Normal
                                                            color: isCur ? Theme.cSurfaceTint : Theme.cPrimary
                                                        }
                                                        MouseArea {
                                                            id: optMa
                                                            anchors.fill: parent
                                                            hoverEnabled: true
                                                            cursorShape: Qt.PointingHandCursor
                                                            onClicked: {
                                                                const tv = webSelectPopup.targetView
                                                                const sid = webSelectPopup.selId
                                                                const idx = index
                                                                webSelectPopup.visible = false
                                                                if (tv && sid) {
                                                                    tv.runJavaScript("(function(){var el=document.querySelector('select[data-hc-sel-id=' + JSON.stringify(" + JSON.stringify(sid) + ") + ']');if(el){el.selectedIndex=" + idx + ";el.dispatchEvent(new Event('input',{bubbles:true}));el.dispatchEvent(new Event('change',{bubbles:true}));}})();")
                                                                }
                                                            }
                                                        }
                                                    }
                                                }
                                            }
                                        }
                                        // Themed hover tooltip for web tabs (replaces Chromium's unthemed native tooltip).
                                        Rectangle {
                                            id: webHoverTip
                                            parent: webViewContainer
                                            z: 260
                                            visible: tipText !== "" && win.tab === "websearch" && !webSelectPopup.visible
                                            property string tipText: ""
                                            property real tipX: 0
                                            property real tipY: 0
                                            x: Math.max(6, Math.min(webViewContainer.width - width - 6, tipX + 10))
                                            y: {
                                                var py = tipY + 18
                                                if (py + height > webViewContainer.height - 6) py = Math.max(6, tipY - height - 10)
                                                return py
                                            }
                                            width: Math.min(340, webHoverTipLbl.implicitWidth + 18)
                                            height: webHoverTipLbl.implicitHeight + 10
                                            radius: 8
                                            color: Theme.cOnSecondary
                                            border.width: 1
                                            border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.25)
                                            Text {
                                                id: webHoverTipLbl
                                                anchors { fill: parent; margins: 5; leftMargin: 9; rightMargin: 9 }
                                                text: webHoverTip.tipText
                                                color: Theme.cPrimary
                                                font.family: Config.labelFont
                                                font.pixelSize: 11
                                                wrapMode: Text.WordWrap
                                                maximumLineCount: 3
                                                elide: Text.ElideRight
                                            }
                                        }
                                        Component {
                                            id: tabViewProto
                                            WebEngineView {
                                                id: tabView
                                                property int tabId: -1
                                                // Signature of the merged user-script
                                                // source this view last EXECUTED; drives
                                                // _applyUserScripts' reload decision.
                                                property string _hcAppliedSrc: ""
                                                property int _crashCount: 0
                                                Timer {
                                                    id: tabCrashReload
                                                    interval: 800
                                                    repeat: false
                                                    onTriggered: tabView.reload()
                                                }
                                                onRenderProcessTerminated: function(status, code) {
                                                    if (status === WebEngineView.NormalTerminationStatus) return
                                                    if (tabView._crashCount >= 3) return
                                                    tabView._crashCount++
                                                    console.warn("websearch renderer terminated (status=" + status + ", code=" + code + ") — reloading")
                                                    tabCrashReload.restart()
                                                }
                                                // DIAGNOSTIC sink for [HCMMEDIA] payloads
                                                // emitted by win.webMediaErrorProbe. Each
                                                // real media error appends one line to
                                                // ~/.local/share/hyprcandy/media-errors.log
                                                // (dir auto-created); also echoed to stderr.
                                                Process {
                                                    id: mediaErrProc
                                                    property string _line: ""
                                                    command: ["bash", "-c",
                                                        "mkdir -p \"$HOME/.local/share/hyprcandy\" && printf '%s\\n' \"$1\" >> \"$HOME/.local/share/hyprcandy/media-errors.log\"",
                                                        "sh", _line]
                                                }
                                                // Spoof a clean Chrome UA (always) and
                                                // inject the ad/tracker blocker (when
                                                // enabled) before any page script runs.
                                                Component.onCompleted: win._applyUserScripts(tabView)
                                                anchors.fill: parent
                                                visible: false
                                                focus: true
                                                // CTRL+N = new tab, handled on the focused view
                                                // itself: an item's Keys handler runs before
                                                // keyPressEvent forwards the key to Chromium, so
                                                // the shortcut works even with the page focused
                                                // instead of depending on it bubbling back out.
                                                // Any other key is left untouched for the page.
                                                Keys.onPressed: function (event) {
                                                    if (win.tab !== "websearch" || !(event.modifiers & Qt.ControlModifier)) return
                                                    if (event.key === Qt.Key_N) {
                                                        win.webNewTab("")
                                                        event.accepted = true
                                                    } else if (event.key === Qt.Key_W) {
                                                        win.webCloseActiveTab()
                                                        event.accepted = true
                                                    }
                                                }
                                                profile: win.webProfile
                                                backgroundColor: "transparent"
                                                settings.javascriptEnabled: true
                                                settings.forceDarkMode: true
                                                // Qt6 exposes fullscreen on the
                                                // settings object; the request
                                                // signal + isFullScreen live on
                                                // the view itself.
                                                settings.fullScreenSupportEnabled: true
                                                onLoadingChanged: function (loadRequest) { win._onViewLoad(tabId, loadRequest) }
                                                onTitleChanged: win._onViewTitle(tabId, title)
                                                onUrlChanged: win._onViewUrl(tabId, url)
                                                // Route site permission prompts through the
                                                // themed accept/reject handler (notifications
                                                // and benign features auto-resolve inside).
                                                onPermissionRequested: function (permission) { win._handlePermission(permission) }
                                                // Intercept window.open / OAuth sign-in popups into a new tab
                                                // via request.openIn(v) so window.opener survives, and auto-close
                                                // when the OAuth flow calls window.close().
                                                onNewWindowRequested: function (request) { win.webOpenNewWindow(request, tabId) }
                                                onWindowCloseRequested: function () { win.webCloseTabById(tabId) }
                                                // Hand the right-click popup to the themed menu
                                                // above; accepted=true drops Qt's default one.
                                                onContextMenuRequested: function (request) {
                                                    request.accepted = true
                                                    webContextMenu.targetView = tabView
                                                    webContextMenu.linkUrl = request.linkUrl.toString()
                                                    webContextMenu.mediaUrl = request.mediaUrl.toString()
                                                    webContextMenu.mediaIsImage = request.mediaType === ContextMenuRequest.MediaTypeImage
                                                    webContextMenu.selectedText = request.selectedText
                                                    webContextMenu.popup(tabView, request.position.x, request.position.y)
                                                }
                                                onFullScreenRequested: function (request) { win._onViewFullScreen(tabId, request) }
                                                // Installing this handler stops QtWebEngine forwarding every page
                                                // console message to the log. Chromium + third-party pages emit a lot
                                                // of benign noise we cannot act on (unused link-preload, WebGPU
                                                // context, Permissions-Policy). Drop info/warning wholesale and the
                                                // recurring harmless errors, but surface any other real JS error.
                                                onJavaScriptConsoleMessage: function (level, message, lineNumber, sourceID) {
                                                    // Enforcement-page recovery signal from adblock.js:
                                                    // clear YouTube cookies from the persistent profile
                                                    // and reload (HttpOnly cookies are unreachable from JS).
                                                    if (message === "__HC_FAB_CLEAR__") {
                                                        win._clearYouTubeCookiesAndReload(tabId)
                                                        return
                                                    }
                                                    if (message === "__HC_NEWTAB__") {
                                                        win.webHotkey("new")
                                                        return
                                                    }
                                                    if (message === "__HC_CLOSETAB__") {
                                                        win.webHotkey("close")
                                                        return
                                                    }
                                                    if (message.indexOf("__HC_SELECT__") === 0) {
                                                        webHoverTip.tipText = ""
                                                        try {
                                                            const selData = JSON.parse(message.slice(13))
                                                            webSelectPopup.showSelect(tabView, selData)
                                                        } catch (_) {}
                                                        return
                                                    }
                                                    if (message === "__HC_TIP_HIDE__") {
                                                        webHoverTip.tipText = ""
                                                        return
                                                    }
                                                    if (message.indexOf("__HC_TIP__") === 0) {
                                                        try {
                                                            const td = JSON.parse(message.slice(10))
                                                            webHoverTip.tipX = Number(td.x || 0)
                                                            webHoverTip.tipY = Number(td.y || 0)
                                                            webHoverTip.tipText = String(td.t || "")
                                                        } catch (_) {}
                                                        return
                                                    }
                                                    // Media-error diagnostic: route the tagged
                                                    // payload to the log file + stderr BEFORE the
                                                    // level<2 filter, so it never gets dropped by
                                                    // the normal noise gate.
                                                    if (message.indexOf("[HCMMEDIA]") === 0) {
                                                        var ts = Qt.formatDateTime(new Date(), "yyyy-MM-dd HH:mm:ss")
                                                        mediaErrProc._line = ts + " tab=" + tabId + " " + message
                                                        mediaErrProc.running = false
                                                        mediaErrProc.running = true
                                                        console.error(message)
                                                        return
                                                    }
                                                    if (level < 2) return
                                                    if (message.indexOf("allow-scripts") > -1) return
                                                    if (message.indexOf("ResizeObserver loop") > -1) return
                                                    if (message.indexOf("storage bucket") > -1 || message.indexOf("persistent-storage") > -1) return
                                                    console.error("js: " + message + " (" + sourceID + ":" + lineNumber + ")")
                                                }
                                            }
                                        }

                                        // ── Agent workspace: dedicated persistent view ──
                                        // A SECOND live WebEngineView is safe on this patched
                                        // Qt 6.11 build (validated 45s+, no SIGTRAP) provided
                                        // it shares the single win.webProfile -- a second
                                        // PROFILE still aborts. Its url advances on agentReady
                                        // through a load-once latch (never re-navigated on tab
                                        // switch), so the React+Monaco app loads once and the
                                        // workspace state survives hide/show + round-trips.
                                        // Hidden (parent webSearchPage off the agent/websearch
                                        // tabs) the page stays loaded, just not rendered.
                                        Component {
                                            id: agentViewProto
                                            WebEngineView {
                                                id: agentView
                                                anchors.fill: parent
                                                visible: win.tab === "agent"
                                                focus: true
                                                profile: win.webProfile
                                                // Advance onto the agent app once the loopback
                                                // server passes health (agentReady), but never
                                                // retreat to about:blank within this view's life:
                                                // an agentReady flip during boot/restore used to
                                                // navigate agentUrl -> about:blank -> agentUrl,
                                                // aborting/reloading the page and leaving the
                                                // restored app mounted-but-unwired (the "toggle
                                                // OFF/ON fixes it" race). _onApp resets only when
                                                // the Loader recreates the view, so a genuine
                                                // re-enable still gates on server health.
                                                property bool _onApp: false
                                                property int _crashCount: 0
                                                Timer {
                                                    id: agentCrashReload
                                                    interval: 800
                                                    repeat: false
                                                    onTriggered: agentView.reload()
                                                }
                                                onRenderProcessTerminated: function(status, code) {
                                                    if (status === WebEngineView.NormalTerminationStatus) return
                                                    if (agentView._crashCount >= 3) return
                                                    agentView._crashCount++
                                                    console.warn("agent renderer terminated (status=" + status + ", code=" + code + ") — reloading")
                                                    agentCrashReload.restart()
                                                }
                                                url: (win.agentReady || agentView._onApp) ? win.agentUrl : "about:blank"
                                                onUrlChanged: if (win.agentReady) agentView._onApp = true
                                                backgroundColor: "transparent"
                                                settings.javascriptEnabled: true
                                                settings.javascriptCanAccessClipboard: true
                                                settings.javascriptCanPaste: true
                                                onPermissionRequested: function (permission) { win._handlePermission(permission) }
                                                // New-tab launches from the workspace's web
                                                // preview (target=_blank / window.open inside
                                                // the credentialless iframe) become real
                                                // launcher websearch tabs: the browser pool
                                                // has the UA spoof, shield and per-tab
                                                // persistence the preview pane lacks.
                                                // Non-http schemes are dropped.
                                                onNewWindowRequested: function (request) {
                                                    const u = String(request.requestedUrl || "")
                                                    if (/^https?:\/\//.test(u)) {
                                                        win.webNewTab(u)
                                                        win.tab = "websearch"
                                                    }
                                                }
                                                onVisibleChanged: if (visible) forceActiveFocus()
                                                // Publish ourselves for the window-level focus
                                                // calls and grab keyboard focus on first creation
                                                // (onVisibleChanged won't fire when built visible).
                                                Component.onCompleted: { win.agentViewRef = agentView; if (visible) Qt.callLater(function() { agentView.forceActiveFocus() }) }
                                            }
                                        }
                                        // Gated so the agent view is instantiated only
                                        // AFTER win.webProfile resolves (profile is
                                        // creation-time only -> keeps it sharing the one
                                        // persistent profile, never a null/2nd one) AND
                                        // only while the workspace is enabled. Turning the
                                        // agent OFF deactivates the Loader -> the view is
                                        // destroyed -> its RENDERER process is reclaimed
                                        // (~60MB) instead of lingering on about:blank.
                                        // Re-enabling recreates it fresh (url rebinds via
                                        // agentReady), which is fine because OFF was an
                                        // explicit user choice. Destroying a WebEngineView
                                        // (never the profile) is the same create/destroy
                                        // path the websearch tab views already use safely.
                                        Loader {
                                            id: agentViewLoader
                                            anchors.fill: parent
                                            active: win.webProfile !== null && win.wsEnabled
                                            sourceComponent: agentViewProto
                                        }

                                        // ── Agent live theme (3c) ──────────────────────────
                                        // matugen rewrites ~/.config/gtk-4.0/colors.css and
                                        // Theme re-applies; the agent page (an in-process
                                        // view) never notices. Re-fetch through the app's own
                                        // bridge (server 'theme' action → theme_update
                                        // dispatch) with NO reload. Debounced so a burst of
                                        // matugen writes coalesces into one push.
                                        Timer {
                                            id: agentThemePush
                                            interval: 400
                                            repeat: false
                                            onTriggered: {
                                                var av = agentViewLoader.item
                                                if (!win.agentReady || !av) return
                                                av.runJavaScript(
                                                    "window.webkit.messageHandlers.agent.postMessage("
                                                    + "JSON.stringify({action:'theme'}));")
                                            }
                                        }
                                        Connections {
                                            target: Theme
                                            function onRevisionChanged() { agentThemePush.restart() }
                                        }

                                        // ── Bookmarks dropdown (websearch header) ──────────
                                        // Hangs from the library glyph in the nav header: a
                                        // compact scrollable menu of saved sites. Clicking one
                                        // navigates the shared view's active tab; a trailing
                                        // glyph removes it; a scrim closes it on outside-click.
                                        MouseArea {
                                            anchors.fill: parent
                                            visible: win.webShowBookmarks && win.tab === "websearch"
                                            z: 199
                                            onClicked: win.webShowBookmarks = false
                                        }
                                        Rectangle {
                                            anchors { top: parent.top; right: parent.right; margins: 8 }
                                            width: Math.min(360, parent.width - 16)
                                            height: Math.min(440, parent.height - 16)
                                            radius: 20
                                            visible: win.webShowBookmarks && win.tab === "websearch"
                                            z: 200
                                            clip: true
                                            color: Theme.cSurfLow
                                            border.width: 1
                                            border.color: Qt.rgba(Theme.cOutline.r, Theme.cOutline.g, Theme.cOutline.b, 0.22)
                                            ColumnLayout {
                                                anchors { fill: parent; margins: 14 }
                                                spacing: 10
                                                // Header: title + count chip + close.
                                                RowLayout {
                                                    Layout.fillWidth: true
                                                    spacing: 8
                                                    Text {
                                                        Layout.fillWidth: true
                                                        text: "\u{F00C3}  Bookmarks"
                                                        font.family: Theme.fontFamily
                                                        font.pixelSize: 15
                                                        font.bold: true
                                                        color: Theme.cOnSurf
                                                    }
                                                    Rectangle {
                                                        visible: WebBookmarksState.bookmarks.length > 0
                                                        Layout.preferredWidth: bmCount.implicitWidth + 18; Layout.preferredHeight: 22; radius: 11
                                                        color: Theme.cSecondaryContainer
                                                        Text { id: bmCount; anchors.centerIn: parent; text: WebBookmarksState.bookmarks.length + " saved"; font.pixelSize: 10; font.bold: true; color: Theme.cOnSecondaryContainer }
                                                    }
                                                    Rectangle {
                                                        Layout.preferredWidth: 30; Layout.preferredHeight: 30; radius: 15
                                                        color: bmCloseMa.containsMouse ? Qt.alpha(Theme.cOnSurf, 0.12) : "transparent"
                                                        Text { anchors.centerIn: parent; text: "\u{F0156}"; font.family: Theme.fontFamily; font.pixelSize: 15; color: Theme.cOnSurf }
                                                        MouseArea { id: bmCloseMa; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: win.webShowBookmarks = false }
                                                    }
                                                }
                                                // Search pill.
                                                Rectangle {
                                                    Layout.fillWidth: true
                                                    Layout.preferredHeight: 34; radius: 17
                                                    color: Theme.cSurfVariant
                                                    border.width: 0
                                                    RowLayout {
                                                        anchors { fill: parent; leftMargin: 12; rightMargin: 10 }
                                                        spacing: 8
                                                        Text { text: "\u{F0349}"; font.family: Theme.fontFamily; font.pixelSize: 14; color: Theme.cOnSurfVar }
                                                        TextInput {
                                                            id: bmSearchInput
                                                            Layout.fillWidth: true
                                                            verticalAlignment: TextInput.AlignVCenter
                                                            color: Theme.cOnSurf; font.pixelSize: 12; clip: true
                                                            selectByMouse: true
                                                            text: win.webBookmarkQuery
                                                            onTextChanged: win.webBookmarkQuery = text
                                                            Keys.onEscapePressed: { win.webBookmarkQuery = ""; bmSearchInput.focus = false }
                                                        }
                                                    }
                                                }
                                                Text {
                                                    Layout.fillWidth: true
                                                    visible: WebBookmarksState.bookmarks.length === 0
                                                    text: "No bookmarks yet. Use the bookmark button while on a page to save it here."
                                                    wrapMode: Text.WordWrap
                                                    font.pixelSize: 12
                                                    color: Qt.alpha(Theme.cOnSurf, 0.7)
                                                }
                                                ListView {
                                                    id: bmList
                                                    Layout.fillWidth: true
                                                    Layout.fillHeight: true
                                                    clip: true
                                                    spacing: 8
                                                    ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }
                                                    model: WebBookmarksState.bookmarks.filter(function (b) {
                                                        var q = win.webBookmarkQuery.toLowerCase()
                                                        return !q || String(b.title || "").toLowerCase().indexOf(q) >= 0
                                                                   || String(b.url || "").toLowerCase().indexOf(q) >= 0
                                                    })
                                                    delegate: Rectangle {
                                                        required property var modelData
                                                        required property int index
                                                        width: bmList.width
                                                        height: 52
                                                        radius: 16
                                                        color: bmRowMa.containsMouse ? Qt.alpha(Theme.cOnSurf, 0.05) : Qt.alpha(Theme.cOnSurf, 0.02)
                                                        border.width: 1
                                                        border.color: Qt.alpha(Theme.cOutline, 0.16)
                                                        RowLayout {
                                                            anchors { fill: parent; leftMargin: 10; rightMargin: 8; verticalCenter: parent.verticalCenter }
                                                            spacing: 10
                                                            // Leading tonal icon (wallust-tinted).
                                                            Rectangle {
                                                                Layout.preferredWidth: 34; Layout.preferredHeight: 34; radius: 11
                                                                color: Qt.alpha(win.wColor2, 0.18)
                                                                Text { anchors.centerIn: parent; text: "\u{F00C0}"; font.family: Theme.fontFamily; font.pixelSize: 16; color: win.wColor2 }
                                                            }
                                                            ColumnLayout {
                                                                Layout.fillWidth: true
                                                                spacing: 2
                                                                Text {
                                                                    Layout.fillWidth: true
                                                                    text: modelData.title || modelData.url
                                                                    elide: Text.ElideRight
                                                                    font.pixelSize: 13
                                                                    font.bold: true
                                                                    color: Theme.cOnSurf
                                                                }
                                                                Text {
                                                                    Layout.fillWidth: true
                                                                    text: modelData.url
                                                                    elide: Text.ElideRight
                                                                    font.pixelSize: 11
                                                                    color: Qt.alpha(Theme.cOnSurf, 0.6)
                                                                }
                                                            }
                                                            Rectangle {
                                                                Layout.preferredWidth: 30; Layout.preferredHeight: 30; radius: 15
                                                                color: bmDelMa.containsMouse ? Qt.alpha(Theme.cErr, 0.20) : "transparent"
                                                                Text { anchors.centerIn: parent; text: "\u{F09CC}"; font.family: Theme.fontFamily; font.pixelSize: 14; color: Theme.cErr }
                                                                MouseArea {
                                                                    id: bmDelMa
                                                                    anchors.fill: parent
                                                                    hoverEnabled: true
                                                                    cursorShape: Qt.PointingHandCursor
                                                                    onClicked: WebBookmarksState.remove(modelData.url)
                                                                }
                                                            }
                                                        }
                                                        MouseArea {
                                                            id: bmRowMa
                                                            anchors.fill: parent
                                                            z: -1
                                                            hoverEnabled: true
                                                            cursorShape: Qt.PointingHandCursor
                                                            onClicked: {
                                                                win.webNavigateActive(modelData.url)
                                                                win.webShowBookmarks = false
                                                            }
                                                        }
                                                    }
                                                }
                                            }
                                        }

                                        // ── Credentials dropdown (websearch header) ──────
                                        // Same scrim+card pattern as bookmarks: a
                                        // scrollable, filterable list of the sites that
                                        // currently hold stored cookies (read from the
                                        // profile's cookie DB). A leading "clear all" and
                                        // a per-row broom delete the stored credential.
                                        MouseArea {
                                            anchors.fill: parent
                                            visible: win.webShowCredentials && win.tab === "websearch"
                                            z: 199
                                            onClicked: win.webShowCredentials = false
                                        }
                                        Rectangle {
                                            anchors { top: parent.top; right: parent.right; margins: 8 }
                                            width: Math.min(360, parent.width - 16)
                                            height: Math.min(440, parent.height - 16)
                                            radius: 20
                                            visible: win.webShowCredentials && win.tab === "websearch"
                                            z: 200
                                            clip: true
                                            color: Theme.cSurfLow
                                            border.width: 1
                                            border.color: Qt.rgba(Theme.cOutline.r, Theme.cOutline.g, Theme.cOutline.b, 0.22)
                                            ColumnLayout {
                                                anchors { fill: parent; margins: 14 }
                                                spacing: 10
                                                // Header: title + count chip + close.
                                                RowLayout {
                                                    Layout.fillWidth: true
                                                    spacing: 8
                                                    Text {
                                                        Layout.fillWidth: true
                                                        text: "\u{EDE4}  Credentials"
                                                        font.family: Theme.fontFamily
                                                        font.pixelSize: 15
                                                        font.bold: true
                                                        color: Theme.cOnSurf
                                                    }
                                                    Rectangle {
                                                        visible: win.webCredOrigins.length > 0
                                                        Layout.preferredWidth: credCount.implicitWidth + 18; Layout.preferredHeight: 22; radius: 11
                                                        color: Theme.cSecondaryContainer
                                                        Text { id: credCount; anchors.centerIn: parent; text: win.webCredOrigins.length + " sites"; font.pixelSize: 10; font.bold: true; color: Theme.cOnSecondaryContainer }
                                                    }
                                                    Rectangle {
                                                        Layout.preferredWidth: 30; Layout.preferredHeight: 30; radius: 15
                                                        color: credCloseMa.containsMouse ? Qt.alpha(Theme.cOnSurf, 0.12) : "transparent"
                                                        Text { anchors.centerIn: parent; text: "\u{F0156}"; font.family: Theme.fontFamily; font.pixelSize: 15; color: Theme.cOnSurf }
                                                        MouseArea { id: credCloseMa; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: win.webShowCredentials = false }
                                                    }
                                                }
                                                // Search pill.
                                                Rectangle {
                                                    Layout.fillWidth: true
                                                    Layout.preferredHeight: 34; radius: 17
                                                    color: Theme.cSurfVariant
                                                    border.width: 0
                                                    RowLayout {
                                                        anchors { fill: parent; leftMargin: 12; rightMargin: 10 }
                                                        spacing: 8
                                                        Text { text: "\u{F0349}"; font.family: Theme.fontFamily; font.pixelSize: 14; color: Theme.cOnSurfVar }
                                                        TextInput {
                                                            id: credSearchInput
                                                            Layout.fillWidth: true
                                                            verticalAlignment: TextInput.AlignVCenter
                                                            color: Theme.cOnSurf; font.pixelSize: 12; clip: true
                                                            selectByMouse: true
                                                            text: win.webCredentialQuery
                                                            onTextChanged: win.webCredentialQuery = text
                                                            Keys.onEscapePressed: { win.webCredentialQuery = ""; credSearchInput.focus = false }
                                                        }
                                                    }
                                                }
                                                Text {
                                                    Layout.fillWidth: true
                                                    visible: win.webCredOrigins.length === 0
                                                    text: "No stored site credentials yet. Log into a site in the web view and it will appear here."
                                                    wrapMode: Text.WordWrap
                                                    font.pixelSize: 12
                                                    color: Qt.alpha(Theme.cOnSurf, 0.7)
                                                }
                                                ListView {
                                                    id: credList
                                                    Layout.fillWidth: true
                                                    Layout.fillHeight: true
                                                    clip: true
                                                    spacing: 8
                                                    ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }
                                                    model: win.webCredOrigins.filter(function (h) {
                                                        var q = win.webCredentialQuery.toLowerCase()
                                                        return !q || String(h).toLowerCase().indexOf(q) >= 0
                                                    })
                                                    delegate: Rectangle {
                                                        required property var modelData
                                                        required property int index
                                                        width: credList.width
                                                        height: 48
                                                        radius: 16
                                                        color: credRowMa.containsMouse ? Qt.alpha(Theme.cOnSurf, 0.05) : Qt.alpha(Theme.cOnSurf, 0.02)
                                                        border.width: 1
                                                        border.color: Qt.alpha(Theme.cOutline, 0.16)
                                                        RowLayout {
                                                            anchors { fill: parent; leftMargin: 10; rightMargin: 8; verticalCenter: parent.verticalCenter }
                                                            spacing: 10
                                                            // Leading tonal icon (wallust-tinted).
                                                            Rectangle {
                                                                Layout.preferredWidth: 34; Layout.preferredHeight: 34; radius: 11
                                                                color: Qt.alpha(win.wColor2, 0.18)
                                                                Text { anchors.centerIn: parent; text: "\u{EDE4}"; font.family: Theme.fontFamily; font.pixelSize: 16; color: win.wColor2 }
                                                            }
                                                            Text {
                                                                Layout.fillWidth: true
                                                                text: modelData
                                                                elide: Text.ElideMiddle
                                                                font.pixelSize: 13
                                                                color: Theme.cOnSurf
                                                            }
                                                            Rectangle {
                                                                Layout.preferredWidth: 30; Layout.preferredHeight: 30; radius: 15
                                                                color: credDelMa.containsMouse ? Qt.alpha(Theme.cErr, 0.20) : "transparent"
                                                                Text { anchors.centerIn: parent; text: "\u{F0156}"; font.family: Theme.fontFamily; font.pixelSize: 14; color: Theme.cErr }
                                                                MouseArea {
                                                                    id: credDelMa
                                                                    anchors.fill: parent
                                                                    hoverEnabled: true
                                                                    cursorShape: Qt.PointingHandCursor
                                                                    onClicked: win.webClearCredential(modelData)
                                                                }
                                                            }
                                                        }
                                                        MouseArea { id: credRowMa; anchors.fill: parent; hoverEnabled: true; z: -1 }
                                                    }
                                                }
                                                // Footer: clear-all (only when something is stored).
                                                Rectangle {
                                                    Layout.fillWidth: true
                                                    Layout.preferredHeight: 32; radius: 16
                                                    visible: win.webCredOrigins.length > 0
                                                    color: credClearAllMa.containsMouse ? Qt.alpha(Theme.cErr, 0.22) : Qt.alpha(Theme.cErr, 0.08)
                                                    border.width: 1; border.color: Qt.alpha(Theme.cErr, 0.35)
                                                    Text { anchors.centerIn: parent; text: "\u{EDE4}  Clear all credentials"; font.family: Theme.fontFamily; font.pixelSize: 12; font.bold: true; color: Theme.cErr }
                                                    MouseArea { id: credClearAllMa; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: win.webClearCredential("") }
                                                }
                                            }
                                        }

                                        // ── Downloads dropdown (websearch header) ────────
                                        // Material-You scrim+card over the profile's live
                                        // downloads. Each row shows a tonal state icon, the
                                        // file name + source host, and a determinate (known
                                        // size) or sweeping indeterminate (unknown size)
                                        // progress line with live speed + ETA while active.
                                        // Actions adapt to state: cancel in-flight, open /
                                        // reveal finished, retry dropped/interrupted ones,
                                        // and remove any row. Segmented filter chips + search
                                        // narrow a long list. Implicit (site-triggered) saves
                                        // land here too, so nothing downloads silently.
                                        MouseArea {
                                            anchors.fill: parent
                                            visible: win.webShowDownloads && win.tab === "websearch"
                                            z: 199
                                            onClicked: win.webShowDownloads = false
                                        }
                                        Rectangle {
                                            anchors { top: parent.top; right: parent.right; margins: 8 }
                                            width: Math.min(360, parent.width - 16)
                                            height: Math.min(440, parent.height - 16)
                                            radius: 20
                                            visible: win.webShowDownloads && win.tab === "websearch"
                                            z: 200
                                            clip: true
                                            color: Theme.cSurfLow
                                            border.width: 1
                                            border.color: Qt.rgba(Theme.cOutline.r, Theme.cOutline.g, Theme.cOutline.b, 0.22)
                                            ColumnLayout {
                                                anchors { fill: parent; margins: 14 }
                                                spacing: 10
                                                // Header: title + aggregate active/speed chip.
                                                RowLayout {
                                                    Layout.fillWidth: true
                                                    spacing: 8
                                                    Text {
                                                        Layout.fillWidth: true
                                                        text: "\u{F01DA}  Downloads" + (win.webDownloads.length ? "  \u{2022}  " + win.webDownloads.length : "")
                                                        font.family: Theme.fontFamily
                                                        font.pixelSize: 15
                                                        font.bold: true
                                                        color: Theme.cOnSurf
                                                    }
                                                    Rectangle {
                                                        visible: win.webActiveDownloads > 0
                                                        Layout.preferredWidth: dlAgg.implicitWidth + 18; Layout.preferredHeight: 22; radius: 11
                                                        color: Theme.cPrimaryContainer
                                                        Text {
                                                            id: dlAgg
                                                            anchors.centerIn: parent
                                                            text: win.webActiveDownloads + " active"
                                                                  + (win._dlAggSpeed() > 0 ? "  \u{2022}  " + win._fmtSpeed(win._dlAggSpeed()) : "")
                                                            font.pixelSize: 10; font.bold: true
                                                            color: Theme.cOnPrimaryContainer
                                                        }
                                                    }
                                                    Rectangle {
                                                        Layout.preferredWidth: 30; Layout.preferredHeight: 30; radius: 15
                                                        color: dlCloseMa.containsMouse ? Qt.alpha(Theme.cOnSurf, 0.12) : "transparent"
                                                        Text { anchors.centerIn: parent; text: "\u{F0156}"; font.family: Theme.fontFamily; font.pixelSize: 15; color: Theme.cOnSurf }
                                                        MouseArea { id: dlCloseMa; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: win.webShowDownloads = false }
                                                    }
                                                }
                                                // Search box (the list can outgrow the scroll).
                                                Rectangle {
                                                    Layout.fillWidth: true
                                                    Layout.preferredHeight: 34; radius: 17
                                                    color: Theme.cSurfVariant
                                                    border.width: 0
                                                    RowLayout {
                                                        anchors { fill: parent; leftMargin: 12; rightMargin: 10 }
                                                        spacing: 8
                                                        Text { text: "\u{F0349}"; font.family: Theme.fontFamily; font.pixelSize: 14; color: Theme.cOnSurfVar }
                                                        TextInput {
                                                            id: dlSearchInput
                                                            Layout.fillWidth: true
                                                            verticalAlignment: TextInput.AlignVCenter
                                                            color: Theme.cOnSurf; font.pixelSize: 12; clip: true
                                                            selectByMouse: true
                                                            text: win.webDownloadQuery
                                                            onTextChanged: win.webDownloadQuery = text
                                                            Keys.onEscapePressed: { win.webDownloadQuery = ""; dlSearchInput.focus = false }
                                                        }
                                                    }
                                                }
                                                // Segmented filter chips.
                                                RowLayout {
                                                    Layout.fillWidth: true
                                                    spacing: 6
                                                    Repeater {
                                                        model: ["all", "active", "done", "failed"]
                                                        delegate: Rectangle {
                                                            required property var modelData
                                                            readonly property string key: modelData
                                                            Layout.preferredWidth: chipLbl.implicitWidth + 20; Layout.preferredHeight: 26; radius: 13
                                                            color: win.webDlFilter === key ? Theme.cSecondaryContainer : Qt.alpha(Theme.cOutline, 0.14)
                                                            border.width: win.webDlFilter === key ? 0 : 1
                                                            border.color: Qt.alpha(Theme.cOutline, 0.30)
                                                            Behavior on color { ColorAnimation { duration: 120 } }
                                                            Text {
                                                                id: chipLbl
                                                                anchors.centerIn: parent
                                                                text: key === "all" ? "All" : key === "active" ? "Active" : key === "done" ? "Done" : "Failed"
                                                                font.pixelSize: 11; font.bold: win.webDlFilter === key
                                                                color: win.webDlFilter === key ? Theme.cOnSecondaryContainer : Theme.cOnSurfVar
                                                            }
                                                            MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: win.webDlFilter = key }
                                                        }
                                                    }
                                                    Item { Layout.fillWidth: true }
                                                }
                                                Text {
                                                    Layout.fillWidth: true
                                                    visible: win.webDownloads.length === 0
                                                    text: "No downloads this session. Files you save in the web view appear here with live progress."
                                                    wrapMode: Text.WordWrap
                                                    font.pixelSize: 12
                                                    color: Qt.alpha(Theme.cOnSurf, 0.7)
                                                }
                                                ListView {
                                                    id: dlList
                                                    Layout.fillWidth: true
                                                    Layout.fillHeight: true
                                                    clip: true
                                                    spacing: 8
                                                    ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }
                                                    model: {
                                                        var q = win.webDownloadQuery.toLowerCase()
                                                        var f = win.webDlFilter
                                                        return win.webDownloads.filter(function (r) {
                                                            var okq = !q || String(r.name || "").toLowerCase().indexOf(q) >= 0
                                                                         || String(r.url || "").toLowerCase().indexOf(q) >= 0
                                                            var okf = f === "all" ? true
                                                                    : f === "active" ? (r.state === "active" || r.state === "paused")
                                                                    : f === "done" ? (r.state === "done")
                                                                    : (r.state === "interrupted" || r.state === "cancelled")
                                                            return okq && okf
                                                        })
                                                    }
                                                    delegate: Rectangle {
                                                        id: dlRow
                                                        required property var modelData
                                                        required property int index
                                                        readonly property string st: modelData.state
                                                        readonly property bool active: st === "active" || st === "paused"
                                                        readonly property bool known: modelData.total > 0
                                                        readonly property real frac: known ? Math.min(1, modelData.recv / modelData.total) : (active ? 0 : 1)
                                                        width: dlList.width
                                                        height: 64
                                                        radius: 16
                                                        color: dlRowMa.containsMouse ? Qt.alpha(Theme.cOnSurf, 0.05) : Qt.alpha(Theme.cOnSurf, 0.02)
                                                        border.width: 1
                                                        border.color: Qt.alpha(Theme.cOutline, 0.16)
                                                        // Leading tonal state icon.
                                                        Rectangle {
                                                            id: dlIcon
                                                            anchors { left: parent.left; verticalCenter: parent.verticalCenter; leftMargin: 10 }
                                                            width: 38; height: 38; radius: 12
                                                            color: (st === "interrupted" || st === "cancelled") ? Theme.cErrContainer
                                                                   : st === "done" ? Theme.cTertiaryContainer : Theme.cPrimaryContainer
                                                            Text {
                                                                anchors.centerIn: parent
                                                                text: st === "active" ? "\u{F0997}" : st === "paused" ? "\u{F03E5}"
                                                                      : st === "done" ? "\u{F012C}" : st === "cancelled" ? "\u{F0159}" : "\u{F0028}"
                                                                font.family: Theme.fontFamily; font.pixelSize: 18
                                                                color: (st === "interrupted" || st === "cancelled") ? Theme.cErr
                                                                       : st === "done" ? Theme.cOnTertiaryContainer : Theme.cOnPrimaryContainer
                                                            }
                                                        }
                                                        // Text column.
                                                        Column {
                                                            anchors { left: dlIcon.right; leftMargin: 12; right: dlActions.left; rightMargin: 8; verticalCenter: parent.verticalCenter }
                                                            spacing: 3
                                                            Text {
                                                                width: parent.width
                                                                text: (modelData.kind === "page" ? "\u{F0219} " : "\u{F0214} ") + modelData.name
                                                                elide: Text.ElideRight
                                                                font.pixelSize: 13
                                                                font.bold: true
                                                                color: Theme.cOnSurf
                                                            }
                                                            Text {
                                                                width: parent.width
                                                                text: active
                                                                      ? win._fmtBytes(modelData.recv) + (known ? " / " + win._fmtBytes(modelData.total) : "")
                                                                        + (modelData.speed > 0 ? "  \u{2022}  " + win._fmtSpeed(modelData.speed) : "")
                                                                        + (modelData.eta > 0 ? "  \u{B7}  " + win._fmtEta(modelData.eta) : "")
                                                                      : st === "done" ? ("Completed  \u{2022}  " + win._fmtBytes(modelData.total || modelData.recv))
                                                                      : st === "cancelled" ? "Cancelled"
                                                                      : st === "interrupted" ? ("Interrupted" + (modelData.reasonText ? "  \u{2022}  " + modelData.reasonText : ""))
                                                                      : (modelData.host || "Saved")
                                                                elide: Text.ElideRight
                                                                font.pixelSize: 10
                                                                color: st === "interrupted" ? Theme.cErr : Qt.alpha(Theme.cOnSurf, 0.62)
                                                            }
                                                        }
                                                        // Trailing contextual actions.
                                                        Row {
                                                            id: dlActions
                                                            anchors { right: parent.right; verticalCenter: parent.verticalCenter; rightMargin: 8 }
                                                            spacing: 2
                                                            // Cancel while in flight.
                                                            Rectangle {
                                                                visible: active
                                                                width: 30; height: 30; radius: 15
                                                                color: dlCancelMa.containsMouse ? Qt.alpha(Theme.cErr, 0.20) : "transparent"
                                                                Text { anchors.centerIn: parent; text: "\u{F0666}"; font.family: Theme.fontFamily; font.pixelSize: 15; color: Theme.cErr }
                                                                MouseArea { id: dlCancelMa; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: win.cancelDownload(modelData.id) }
                                                            }
                                                            // Retry / reopen source when dropped.
                                                            Rectangle {
                                                                visible: st === "interrupted" || st === "cancelled"
                                                                width: 30; height: 30; radius: 15
                                                                color: dlRetryMa.containsMouse ? Qt.alpha(Theme.cPrimary, 0.20) : "transparent"
                                                                Text { anchors.centerIn: parent; text: "\u{F0450}"; font.family: Theme.fontFamily; font.pixelSize: 15; color: Theme.cPrimary }
                                                                MouseArea { id: dlRetryMa; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: win.retryDownload(modelData) }
                                                            }
                                                            // Open the finished file.
                                                            Rectangle {
                                                                visible: st === "done"
                                                                width: 30; height: 30; radius: 15
                                                                color: dlOpenFMa.containsMouse ? Qt.alpha(Theme.cPrimary, 0.20) : "transparent"
                                                                Text { anchors.centerIn: parent; text: "\u{F03CC}"; font.family: Theme.fontFamily; font.pixelSize: 15; color: Theme.cPrimary }
                                                                MouseArea { id: dlOpenFMa; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: win.openDownloadFile(modelData) }
                                                            }
                                                            // Remove from the list.
                                                            Rectangle {
                                                                width: 30; height: 30; radius: 15
                                                                color: dlDelMa.containsMouse ? Qt.alpha(Theme.cErr, 0.20) : "transparent"
                                                                Text { anchors.centerIn: parent; text: "\u{F0156}"; font.family: Theme.fontFamily; font.pixelSize: 13; color: Qt.alpha(Theme.cOnSurf, 0.7) }
                                                                MouseArea { id: dlDelMa; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: win.removeDownload(modelData.id) }
                                                            }
                                                        }
                                                        // Bottom-docked Material progress line for active rows.
                                                        Rectangle {
                                                            anchors { left: parent.left; right: parent.right; bottom: parent.bottom; leftMargin: 12; rightMargin: 12; bottomMargin: 6 }
                                                            height: 4; radius: 2
                                                            visible: active
                                                            color: Qt.alpha(Theme.cOutline, 0.22)
                                                            // Determinate fill when total is known.
                                                            Rectangle {
                                                                anchors { left: parent.left; top: parent.top; bottom: parent.bottom }
                                                                visible: dlRow.known
                                                                width: parent.width * dlRow.frac
                                                                radius: 2
                                                                color: Theme.cPrimary
                                                                Behavior on width { NumberAnimation { duration: 240 } }
                                                            }
                                                            // Sweeping bar for unknown-size (chunked/blob) downloads.
                                                            Rectangle {
                                                                anchors { top: parent.top; bottom: parent.bottom }
                                                                visible: !dlRow.known
                                                                width: parent.width * 0.35; radius: 2
                                                                color: Theme.cPrimary
                                                                x: dlSweep.running ? dlSweep.from : 0
                                                                SequentialAnimation on x {
                                                                    id: dlSweep
                                                                    loops: Animation.Infinite
                                                                    running: active && !dlRow.known
                                                                    NumberAnimation { from: 0; to: dlList.width - 40; duration: 1100; easing.type: Easing.InOutQuad }
                                                                    NumberAnimation { to: 0; duration: 1100; easing.type: Easing.InOutQuad }
                                                                }
                                                            }
                                                        }
                                                        MouseArea {
                                                            id: dlRowMa
                                                            anchors.fill: parent
                                                            z: -1
                                                            hoverEnabled: true
                                                            cursorShape: Qt.PointingHandCursor
                                                            onClicked: { if (st === "done") win.revealDownload(modelData) }
                                                        }
                                                    }
                                                }
                                                // Footer: open the folder + clear finished.
                                                RowLayout {
                                                    Layout.fillWidth: true
                                                    visible: win.webDownloads.length > 0
                                                    spacing: 8
                                                    Rectangle {
                                                        Layout.fillWidth: true; Layout.preferredHeight: 32; radius: 16
                                                        color: dlOpenMa.containsMouse ? Qt.alpha(Theme.cPrimary, 0.18) : Qt.alpha(Theme.cPrimary, 0.08)
                                                        border.width: 1; border.color: Qt.alpha(Theme.cPrimary, 0.30)
                                                        Text { anchors.centerIn: parent; text: "\u{F024B}  Open Downloads folder"; font.family: Theme.fontFamily; font.pixelSize: 12; font.bold: true; color: Theme.cPrimary }
                                                        MouseArea { id: dlOpenMa; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: win.revealDownload({ dir: Quickshell.env("HOME") + "/Downloads" }) }
                                                    }
                                                    Rectangle {
                                                        Layout.preferredWidth: 80; Layout.preferredHeight: 32; radius: 16
                                                        color: dlClearMa.containsMouse ? Qt.alpha(Theme.cErr, 0.22) : Qt.alpha(Theme.cErr, 0.08)
                                                        border.width: 1; border.color: Qt.alpha(Theme.cErr, 0.35)
                                                        Text { anchors.centerIn: parent; text: "Clear"; font.pixelSize: 12; font.bold: true; color: Theme.cErr }
                                                        MouseArea { id: dlClearMa; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: win.clearFinishedDownloads() }
                                                    }
                                                }
                                            }
                                        }

                                        // ── History dropdown (websearch header) ──────────
                                        // Themed scrim+card listing visited URLs (newest
                                        // first). Clicking a row navigates the active tab;
                                        // per-row broom removes an entry; footer clears all.
                                        MouseArea {
                                            anchors.fill: parent
                                            visible: win.webShowHistory && win.tab === "websearch"
                                            z: 199
                                            onClicked: win.webShowHistory = false
                                        }
                                        Rectangle {
                                            anchors { top: parent.top; right: parent.right; margins: 8 }
                                            width: Math.min(360, parent.width - 16)
                                            height: Math.min(440, parent.height - 16)
                                            radius: 20
                                            visible: win.webShowHistory && win.tab === "websearch"
                                            z: 200
                                            clip: true
                                            color: Theme.cSurfLow
                                            border.width: 1
                                            border.color: Qt.rgba(Theme.cOutline.r, Theme.cOutline.g, Theme.cOutline.b, 0.22)
                                            ColumnLayout {
                                                anchors { fill: parent; margins: 14 }
                                                spacing: 10
                                                // Header: title + count chip + close.
                                                RowLayout {
                                                    Layout.fillWidth: true
                                                    spacing: 8
                                                    Text {
                                                        Layout.fillWidth: true
                                                        text: "\u{F02DA}  History"
                                                        font.family: Theme.fontFamily
                                                        font.pixelSize: 15
                                                        font.bold: true
                                                        color: Theme.cOnSurf
                                                    }
                                                    Rectangle {
                                                        visible: win.webHistory.length > 0
                                                        Layout.preferredWidth: histCount.implicitWidth + 18; Layout.preferredHeight: 22; radius: 11
                                                        color: Theme.cSecondaryContainer
                                                        Text { id: histCount; anchors.centerIn: parent; text: win.webHistory.length + " pages"; font.pixelSize: 10; font.bold: true; color: Theme.cOnSecondaryContainer }
                                                    }
                                                    Rectangle {
                                                        Layout.preferredWidth: 30; Layout.preferredHeight: 30; radius: 15
                                                        color: histCloseMa.containsMouse ? Qt.alpha(Theme.cOnSurf, 0.12) : "transparent"
                                                        Text { anchors.centerIn: parent; text: "\u{F0156}"; font.family: Theme.fontFamily; font.pixelSize: 15; color: Theme.cOnSurf }
                                                        MouseArea { id: histCloseMa; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: win.webShowHistory = false }
                                                    }
                                                }
                                                // Search pill.
                                                Rectangle {
                                                    Layout.fillWidth: true
                                                    Layout.preferredHeight: 34; radius: 17
                                                    color: Theme.cSurfVariant
                                                    border.width: 0
                                                    RowLayout {
                                                        anchors { fill: parent; leftMargin: 12; rightMargin: 10 }
                                                        spacing: 8
                                                        Text { text: "\u{F0349}"; font.family: Theme.fontFamily; font.pixelSize: 14; color: Theme.cOnSurfVar }
                                                        TextInput {
                                                            id: histSearchInput
                                                            Layout.fillWidth: true
                                                            verticalAlignment: TextInput.AlignVCenter
                                                            color: Theme.cOnSurf; font.pixelSize: 12; clip: true
                                                            selectByMouse: true
                                                            text: win.webHistoryQuery
                                                            onTextChanged: win.webHistoryQuery = text
                                                            Keys.onEscapePressed: { win.webHistoryQuery = ""; histSearchInput.focus = false }
                                                        }
                                                    }
                                                }
                                                Text {
                                                    Layout.fillWidth: true
                                                    visible: win.webHistory.length === 0
                                                    text: "No browsing history yet. Pages you visit in the web view are recorded here."
                                                    wrapMode: Text.WordWrap
                                                    font.pixelSize: 12
                                                    color: Qt.alpha(Theme.cOnSurf, 0.7)
                                                }
                                                ListView {
                                                    id: histList
                                                    Layout.fillWidth: true
                                                    Layout.fillHeight: true
                                                    clip: true
                                                    spacing: 8
                                                    ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }
                                                    model: win.webHistory.filter(function (r) {
                                                        var q = win.webHistoryQuery.toLowerCase()
                                                        return !q || String(r.title || "").toLowerCase().indexOf(q) >= 0
                                                                   || String(r.url || "").toLowerCase().indexOf(q) >= 0
                                                    })
                                                    delegate: Rectangle {
                                                        required property var modelData
                                                        required property int index
                                                        width: histList.width
                                                        height: 54
                                                        radius: 16
                                                        color: histRowMa.containsMouse ? Qt.alpha(Theme.cOnSurf, 0.05) : Qt.alpha(Theme.cOnSurf, 0.02)
                                                        border.width: 1
                                                        border.color: Qt.alpha(Theme.cOutline, 0.16)
                                                        RowLayout {
                                                            anchors { fill: parent; leftMargin: 10; rightMargin: 8; verticalCenter: parent.verticalCenter }
                                                            spacing: 10
                                                            // Leading tonal icon (wallust-tinted).
                                                            Rectangle {
                                                                Layout.preferredWidth: 34; Layout.preferredHeight: 34; radius: 11
                                                                color: Qt.alpha(win.wColor2, 0.18)
                                                                Text { anchors.centerIn: parent; text: "\u{F02DA}"; font.family: Theme.fontFamily; font.pixelSize: 16; color: win.wColor2 }
                                                            }
                                                            ColumnLayout {
                                                                Layout.fillWidth: true
                                                                spacing: 2
                                                                Text {
                                                                    Layout.fillWidth: true
                                                                    text: modelData.title || modelData.url
                                                                    elide: Text.ElideRight
                                                                    font.pixelSize: 13
                                                                    font.bold: true
                                                                    color: Theme.cOnSurf
                                                                }
                                                                Text {
                                                                    Layout.fillWidth: true
                                                                    text: modelData.url
                                                                    elide: Text.ElideMiddle
                                                                    font.pixelSize: 11
                                                                    color: Qt.alpha(Theme.cOnSurf, 0.6)
                                                                }
                                                            }
                                                            // Relative-age chip.
                                                            Rectangle {
                                                                Layout.preferredWidth: histAge.implicitWidth + 14; Layout.preferredHeight: 20; radius: 10
                                                                color: Qt.alpha(Theme.cOutline, 0.14)
                                                                Text {
                                                                    id: histAge
                                                                    anchors.centerIn: parent
                                                                    text: {
                                                                        var s = (Date.now() - modelData.at) / 1000
                                                                        if (s < 60) return "now"
                                                                        if (s < 3600) return Math.floor(s / 60) + "m"
                                                                        if (s < 86400) return Math.floor(s / 3600) + "h"
                                                                        return Math.floor(s / 86400) + "d"
                                                                    }
                                                                    font.pixelSize: 10
                                                                    color: Theme.cOnSurfVar
                                                                }
                                                            }
                                                            Rectangle {
                                                                Layout.preferredWidth: 30; Layout.preferredHeight: 30; radius: 15
                                                                color: histDelMa.containsMouse ? Qt.alpha(Theme.cErr, 0.20) : "transparent"
                                                                Text { anchors.centerIn: parent; text: "\u{F09CC}"; font.family: Theme.fontFamily; font.pixelSize: 14; color: Theme.cErr }
                                                                MouseArea {
                                                                    id: histDelMa
                                                                    anchors.fill: parent
                                                                    hoverEnabled: true
                                                                    cursorShape: Qt.PointingHandCursor
                                                                    onClicked: win.removeWebHistory(modelData.url)
                                                                }
                                                            }
                                                        }
                                                        MouseArea {
                                                            id: histRowMa
                                                            anchors.fill: parent
                                                            z: -1
                                                            hoverEnabled: true
                                                            cursorShape: Qt.PointingHandCursor
                                                            onClicked: {
                                                                win.webNavigateActive(modelData.url)
                                                                win.webShowHistory = false
                                                            }
                                                        }
                                                    }
                                                }
                                                // Footer: clear-all.
                                                Rectangle {
                                                    Layout.fillWidth: true
                                                    Layout.preferredHeight: 32; radius: 16
                                                    visible: win.webHistory.length > 0
                                                    color: histClearMa.containsMouse ? Qt.alpha(Theme.cErr, 0.22) : Qt.alpha(Theme.cErr, 0.08)
                                                    border.width: 1; border.color: Qt.alpha(Theme.cErr, 0.35)
                                                    Text { anchors.centerIn: parent; text: "\u{F0156}  Clear history"; font.family: Theme.fontFamily; font.pixelSize: 12; font.bold: true; color: Theme.cErr }
                                                    MouseArea { id: histClearMa; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: win.clearWebHistory() }
                                                }
                                            }
                                        }

                                        // ── Permission request card (websearch) ──────────
                                        // Non-benign site permission requests (camera, mic,
                                        // screen, geolocation, clipboard) surface a centred
                                        // themed accept/reject card; notifications + benign
                                        // features auto-resolve and never reach here. Handles
                                        // one request at a time (queue head at index 0).
                                        Rectangle {
                                            id: permCard
                                            anchors.centerIn: parent
                                            visible: win._pendingPerms.length > 0 && win.tab === "websearch"
                                            z: 210
                                            width: Math.min(360, parent.width - 32)
                                            height: permCol.implicitHeight + 32
                                            radius: 14
                                            color: Qt.rgba(Theme.cSurface.r, Theme.cSurface.g, Theme.cSurface.b, 0.98)
                                            border.width: 1
                                            border.color: Qt.alpha(win.wColor3, 0.30)
                                            ColumnLayout {
                                                id: permCol
                                                anchors { fill: parent; margins: 16 }
                                                spacing: 10
                                                RowLayout {
                                                    spacing: 10
                                                    Rectangle {
                                                        Layout.preferredWidth: 38; Layout.preferredHeight: 38; radius: 19
                                                        color: Qt.alpha(Theme.cPrimary, 0.14)
                                                        Text { anchors.centerIn: parent; text: "\u{F0565}"; font.family: Theme.fontFamily; font.pixelSize: 20; color: Theme.cPrimary }
                                                    }
                                                    Text {
                                                        Layout.fillWidth: true
                                                        text: "Permission request"
                                                        font.pixelSize: 14
                                                        font.bold: true
                                                        color: Theme.cOnSurf
                                                    }
                                                }
                                                Text {
                                                    Layout.fillWidth: true
                                                    wrapMode: Text.WordWrap
                                                    text: (win._pendingPerms.length ? win._pendingPerms[0].origin : "")
                                                          + " wants to use "
                                                          + (win._pendingPerms.length ? win._pendingPerms[0].label : "") + "."
                                                    font.pixelSize: 12
                                                    color: Qt.alpha(Theme.cOnSurf, 0.85)
                                                }
                                                RowLayout {
                                                    Layout.fillWidth: true
                                                    Layout.topMargin: 4
                                                    spacing: 10
                                                    Rectangle {
                                                        Layout.fillWidth: true; Layout.preferredHeight: 34; radius: 10
                                                        color: permDenyMa.containsMouse ? Qt.alpha(Theme.cErr, 0.22) : Qt.alpha(Theme.cErr, 0.10)
                                                        border.width: 1; border.color: Qt.alpha(Theme.cErr, 0.40)
                                                        Text { anchors.centerIn: parent; text: "Deny"; font.pixelSize: 13; font.bold: true; color: Theme.cErr }
                                                        MouseArea { id: permDenyMa; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: win._resolvePerm(0, false) }
                                                    }
                                                    Rectangle {
                                                        Layout.fillWidth: true; Layout.preferredHeight: 34; radius: 10
                                                        color: permAllowMa.containsMouse ? Qt.alpha(Theme.cPrimary, 0.85) : Theme.cPrimary
                                                        Text { anchors.centerIn: parent; text: "Allow"; font.pixelSize: 13; font.bold: true; color: Theme.cOnPrimary }
                                                        MouseArea { id: permAllowMa; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: win._resolvePerm(0, true) }
                                                    }
                                                }
                                            }
                                        }

                                        Rectangle {
                                            anchors.fill: parent
                                            radius: 10
                                            visible: win.webShowError && win.tab === "websearch"
                                            color: Qt.rgba(Theme.cSurface.r, Theme.cSurface.g, Theme.cSurface.b, 0.97)
                                            ColumnLayout {
                                                anchors.centerIn: parent
                                                spacing: 10
                                                Text {
                                                    Layout.alignment: Qt.AlignHCenter
                                                    text: "\u{F13B8}"
                                                    font.family: Theme.fontFamily
                                                    font.pixelSize: 34
                                                    color: Theme.cErr
                                                }
                                                Text {
                                                    Layout.alignment: Qt.AlignHCenter
                                                    text: "SearXNG is not reachable"
                                                    font.pixelSize: 14
                                                    font.bold: true
                                                    color: Theme.cOnSurf
                                                }
                                                Text {
                                                    Layout.alignment: Qt.AlignHCenter
                                                    text: "Start the local SearXNG service to search."
                                                    font.pixelSize: 11
                                                    color: Theme.cOnSurf
                                                    opacity: 0.7
                                                }
                                                Rectangle {
                                                    Layout.alignment: Qt.AlignHCenter
                                                    width: webStartLbl.implicitWidth + 28
                                                    height: 32
                                                    radius: 16
                                                    color: webStartMa.containsMouse ? Theme.cOnSecondary : Theme.cSecondaryContainer
                                                    Text {
                                                        id: webStartLbl
                                                        anchors.centerIn: parent
                                                        text: "\u{F04F5}  Start SearXNG"
                                                        font.family: Theme.fontFamily
                                                        font.pixelSize: 12
                                                        color: Theme.cPrimary
                                                    }
                                                    MouseArea {
                                                        id: webStartMa
                                                        anchors.fill: parent
                                                        hoverEnabled: true
                                                        cursorShape: Qt.PointingHandCursor
                                                        onClicked: {
                                                            win._ensureWebProfile()
                                                            win._syncProxy(true)
                                                            win.searxStartDocker()
                                                        }
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                        // ── Workspace (agent) tab ───────────────────────────
                        // The agent renders in its OWN persistent view (agentView,
                        // inside the pool surface above) sharing the single
                        // win.webProfile — two live views are validated on this
                        // patched build. Its frame geometry + chrome are handled
                        // inside webSearchPage; the circular ON/OFF workspace
                    } // pageArea
                } // listFrame
            } // card

            // Boot: build the shared profile once the component tree exists
            // (instance() during init SIGSEGVs this build — defer it). State
            // FileViews then drive webEnsureUp / ensureRuntimeBackend per policy.
            Component.onCompleted: Qt.callLater(function () {
                win._ensureWebProfile()
            })
        } // PanelWindow win
    } // Variants
} // Item webScope
