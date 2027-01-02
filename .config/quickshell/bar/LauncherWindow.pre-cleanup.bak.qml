import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import QtCore
import Quickshell
import Quickshell.Wayland
import Quickshell.Hyprland
import Quickshell.Io
import QtWebEngine
import QtQuick.Effects

// ═══════════════════════════════════════════════════════════════════════════
//  LauncherWindow.qml — qs port of GJS hyprcandydock/app-launcher.js. (DELETED)
//
//  Full-screen transparent overlay surface (ns hyprcandy-launcher, Overlay
//  layer, exclusive keyboard) with the launcher card anchored to the dock
//  edge — click-outside dismiss pattern + GJS geometry contract:
//    margin = live dock thickness + Config.dockMargin + 3 (GAP_FROM_DOCK)
//    size   = Config.launcherFrame{Width,Height}(+Vert)
//  Tabs: launcher (Apps|Groups sub-tabs), clipboard, icons, web search,
//  agent.  Web/agent pages land with their own phases; the frame + apps +
//  groups + clipboard are this file's scope.
//
//  Context menus are in-card overlays (not popovers) — the surface already
//  owns keyboard focus, so no extra layer windows and no focus-stealing
//  grab chains (the GJS popover-grace hacks don't port).
// ═══════════════════════════════════════════════════════════════════════════

Item {
    id: launcherScope

    // Themed item for the web-tab context menu. Menu uses its DECLARED
    // MenuItem children as-is (the delegate property only styles
    // action-derived items), so the palette lives in this shared inline
    // component: cPrimary text and a 10% cPrimary hover tint; the
    // cOnSecondary surface comes from the Menu background.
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
        id: launcherVariants
        model: Quickshell.screens

        PanelWindow {
            id: win

            required property var modelData
            screen: modelData

            readonly property HyprlandMonitor monitor: Hyprland.monitorFor(win.screen)
            property bool monitorIsFocused: (Hyprland.focusedMonitor?.id === monitor?.id)

            visible: HCCLauncherState.visible && monitorIsFocused
            color: "transparent"

            WlrLayershell.namespace: "hyprcandy-launcher"
            WlrLayershell.layer: WlrLayer.Top
            // Focus mode is gated by tab. The two QtWebEngine tabs (websearch,
            // agent — win.immersiveTab) need OnDemand, because HTML select
            // dropdowns render as separate transient popup surfaces that must grab
            // keyboard focus to stay open; an Exclusive grab held here makes the
            // compositor deny the popup and it dismisses instantly. Every other tab
            // (apps, clipboard, icons, emoji) wants Exclusive so the launcher grabs
            // the keyboard on map and searchInput.forceActiveFocus() actually
            // receives typing — OnDemand left those fields dead until a manual click.
            WlrLayershell.keyboardFocus: win.immersiveTab
                                        ? WlrKeyboardFocus.OnDemand : WlrKeyboardFocus.Exclusive

            anchors { top: true; bottom: true; left: true; right: true }

            // ── Geometry (GJS _setupLayerShell parity, same-process) ──────
            readonly property bool isVert: DockState.isVertical
            readonly property real dockThick: (Config.dockIconSize + 2 * Config.dockPadding)
                                              + 2 * Config.dockInnerPadding
            readonly property real edgeMargin: dockThick + Config.dockMargin + 3

            // ── Drag-resize (kept in sync with Control Center ▸ Menus  Window Size) ──
            // The card is anchored to the dock edge and centred on the other axis,
            // so a grabbed edge must track the cursor 2:1 on the centred axis and
            // 1:1 on the anchored axis. Ranges mirror the CC sliders exactly.
            readonly property real minCardW: isVert ? 240 : 320
            readonly property real minCardH: 300

            // Dock & bar edge orientation helpers
            readonly property bool dockTop:    DockState.position === "top"
            readonly property bool dockBottom: DockState.position === "bottom"
            readonly property bool dockLeft:   DockState.position === "left"
            readonly property bool dockRight:  DockState.position === "right"
            readonly property bool barTop:     Config.barPosition === "top"
            readonly property bool barBottom:  Config.barPosition === "bottom"

            // ── Dynamic max width/height limits per bar mode & dock position ──
            // Width:
            //   When dock is in L/R pos (isVert): launcher single width expands across
            //   towards the opposite edge. Needs to worry about shell arm in shell mode,
            //   or screen edge in other modes.
            //   When dock is in T/B pos: launcher is centered horizontally, so it bounds
            //   against both left & right shell arms in shell mode, or screen edge in other modes.
            readonly property real maxCardW: {
                const scrW = win.screen.width
                const arm = Math.max(2, Config.shellArmThickness)

                if (isVert) {
                    if (Config.barMode === "shell" || Config.barMode === "fixed") {
                        return Math.max(minCardW, scrW - win.edgeMargin - arm - 4)
                    }
                    return Math.max(minCardW, scrW - win.edgeMargin - 4)
                }

                if (Config.barMode === "shell" || Config.barMode === "fixed") {
                    return Math.max(minCardW, scrW - 2 * (arm + 2))
                }
                return Math.max(minCardW, scrW - 4)
            }

            // Height:
            //   1. When dock is in L/R pos and bar is in either T/B pos:
            //      Launcher is centered vertically ((win.height - height) / 2).
            //      Height respects bar/islands on the end where bar is located,
            //      while the other side only caters for screen edge or shell arm.
            //   2. When both dock and bar are in the same pos (T/T or B/B):
            //      Launcher expands towards the opposite edge where there is NO bar,
            //      so height only needs to worry about screen edge (or shell arm in shell mode).
            //   3. When bar and dock are on opposite ends (one at T, other at B):
            //      Launcher is anchored to dock at one end and must not exceed the bar/islands
            //      at the other end (barHeight in bar/island, 3 islands in tri, left/right islands in shell).
            readonly property real maxCardH: {
                const scrH = win.screen.height
                const topMargin = barTop ? Config.outerMarginTop : Config.outerMarginBottom
                const arm = Math.max(2, Config.shellArmThickness)
                const dockMargin = win.edgeMargin

                // Reach of the bar/islands on the bar's edge:
                //   Shell mode: specifically left & right islands (shellArm + topMargin + barHeight)
                //   Bar / island / tri mode (3 main islands): barHeight + topMargin
                const barReach = Config.barMode === "shell"
                    ? (arm + topMargin + Config.barHeight)
                    : Config.barMode === "fixed"
                        ? (arm + Config.moduleHeight + Config.barPad)
                        : (Config.barHeight + topMargin)

                // Scenario 1: Dock is in L/R pos and bar is in T/B pos:
                if (isVert) {
                    return Math.max(minCardH, scrH - 2 * barReach - 2)
                }

                // Dock is in T/B pos:
                const sameSide = (dockTop && barTop) || (dockBottom && barBottom)

                // Scenario 2: Both dock and bar in same pos (T/T or B/B):
                // Card expands towards the opposite edge with no bar, so only worry about
                // screen edge or shell arm.
                if (sameSide) {
                    if (Config.barMode === "shell" || Config.barMode === "fixed") {
                        return Math.max(minCardH, scrH - dockMargin - arm - 2)
                    }
                    return Math.max(minCardH, scrH - dockMargin - 2)
                }

                // Scenario 3: Bar and dock on opposite ends (one at T, other at B):
                if (Config.barMode === "shell" || Config.barMode === "fixed") {
                    const dockSide = arm + dockMargin
                    return Math.max(minCardH, scrH - barReach - dockSide - 2)
                }
                return Math.max(minCardH, scrH - barReach - dockMargin - 2)
            }

            // cardW / cardH: clamped to maxCardW and maxCardH so the launcher
            // never exceeds the defined boundaries on open or resize.
            readonly property real cardW: Math.min(
                isVert ? Config.launcherFrameWidthVert : Config.launcherFrameWidth,
                maxCardW)
            readonly property real cardH: Math.min(
                isVert ? Config.launcherFrameHeightVert : Config.launcherFrameHeight,
                maxCardH)
            readonly property real wGrowFactor: isVert ? 1 : 2
            readonly property real hGrowFactor: isVert ? 2 : 1
            readonly property real curW: isVert ? Config.launcherFrameWidthVert
                                                : Config.launcherFrameWidth
            readonly property real curH: isVert ? Config.launcherFrameHeightVert
                                                : Config.launcherFrameHeight
            function setW(v) { v = Math.max(minCardW, Math.min(maxCardW, Math.round(v / 5) * 5))
                if (isVert) Config.launcherFrameWidthVert = v; else Config.launcherFrameWidth = v }
            function setH(v) { v = Math.max(minCardH, Math.min(maxCardH, Math.round(v / 5) * 5))
                if (isVert) Config.launcherFrameHeightVert = v; else Config.launcherFrameHeight = v }
            // Free (resizable) edges = everything except the dock-anchored side.
            readonly property bool wFreeLeft:   !isVert || dockRight
            readonly property bool wFreeRight:  !isVert || dockLeft
            readonly property bool hFreeTop:     isVert || dockBottom
            readonly property bool hFreeBottom:  isVert || dockTop

            // ── Shared style shorthands ───────────────────────────────────
            readonly property color wColor2: Qt.color(Theme.wallustColors?.color2
                                                      ?? Theme.cSecondary)
            readonly property color wColor3: Qt.color(Theme.wallustColors?.color3
                                                      ?? Theme.cErr)
            readonly property real ip: Config.launcherInnerPadding

            // ── Tab + page state ──────────────────────────────────────────
            property string tab: HCCLauncherState.activeTab
            readonly property bool immersiveTab: tab === "websearch" || tab === "agent"
            property string subTab: "apps"          // launcher tab
            // Per-sub-tab search text (apps/groups/packages) so a term typed in
            // one sub-tab never filters another; the field is swapped on switch.
            property var _subTabQuery: ({})
            property string _prevSubTab: "apps"
            // Packages keeps its own persistent term. The shared field (and thus
            // PackagesTab.query) must not churn through other sub-tabs' terms on
            // switch — that churn cleared the cached results and re-ran (and raced)
            // the remote search on return.
            property string pkgQuery: ""
            onSubTabChanged: {
                if (_prevSubTab === "packages") pkgQuery = query
                else _subTabQuery[_prevSubTab] = query
                query = (subTab === "packages") ? pkgQuery
                                                : (_subTabQuery[subTab] ?? "")
                searchInput.text = query
                _prevSubTab = subTab
            }
            property string query: ""
            readonly property string q: query.toLowerCase().trim()

            property bool favCollapsed: true
            property bool selectMode: false
            // Left tab-rail: hover REVEALS only. The vertical tab pill folds to a
            // short tint indicator at rest; hovering the transparent left-edge zone
            // (or the indicator) expands it, and it stays open until the chevron
            // toggle on its right border collapses it. No auto-fold on exit. While
            // folded the apps grid reclaims the pill's 52px reservation (see card.cols).
            property bool tabRailCollapsed: true
            function _railEnter() { win.tabRailCollapsed = false }
            // Collapse is explicit (railCollapseToggle); kept as a no-op so the
            // legacy exit hooks on the rail toggles stay harmless.
            function _railExit() { }
            property var selectedIds: []
            // "Add to:" popup state (selection mode) — adds the selected apps to
            // an existing group / Favorites instead of creating a new group.
            property bool _addToOpen: false
            property var _addToGroups: []
            property var expandedGroups: ({})
            readonly property bool _anyGroupExpanded:
                Object.values(expandedGroups).some(v => v === true)
            // Collapsed group tiles are uniform squares: a 2×2 preview-icon
            // cluster (groupPrevIcon each) plus the name row, inset from the
            // rounded border by even padding on all sides.
            readonly property int groupPrevIcon: 32      // ~1.33× the old 24px preview
            readonly property int groupCardSize: 116     // square collapsed group tile
            property int focusIdx: -1               // keyboard grid selection

            // Context-menu / dialog state
            property var _menuRows: []
            property var _menuRec: null
            property string _menuGroupCtx: ""
            property real _menuX: 0
            property real _menuY: 0
            property bool _menuOpen: false
            property string _wsSubKey: ""           // row key owning the ws panel
            property var _dlg: ({ open: false })    // group-name dialog

            // ── Icons tab state (glyphData.json) ────────────────────
            property string iconMode: HCCLauncherState.iconMode   // emoji | nerd
            property int emojiGroup: 0
            property int nerdCat: 0
            property bool glyphReady: false
            property var emojiAll: []
            property var emojiGroups: []
            property var nerdCats: []
            property string copiedChar: ""
            property bool   clipCopied: false     // clipboard-restore "Copied" flash
            property var    clipLightboxItem: null
            property int    clipLightboxIdx: -1
            function openClipLightbox(item, idx) {
                if (!item) return
                win.clipLightboxItem = item
                win.clipLightboxIdx = (idx !== undefined && idx >= 0) ? idx : win.clipFiltered.indexOf(item)
                if (item.isImage) ClipboardState.requestThumb(item)
                else ClipboardState.decodeFullText(item)
            }
            function closeClipLightbox() {
                win.clipLightboxItem = null
                win.clipLightboxIdx = -1
            }
            function cycleClipLightbox(delta) {
                const list = win.clipFiltered
                if (!list || list.length === 0 || !win.clipLightboxItem) return
                let i = win.clipLightboxIdx
                if (i < 0 || i >= list.length) i = list.indexOf(win.clipLightboxItem)
                if (i < 0) i = 0
                i = (i + delta + list.length) % list.length
                win.openClipLightbox(list[i], i)
            }
            property string hoveredIconName: ""   // in-card hover readout

            // ── Web-Search tab state (SearXNG list mode) ───────────
            property var webResults: []
            property string webStatus: "idle"     // idle|loading|ready|offline|noresults
            property string webStatusTitle: ""
            property string webStatusBody: ""
            property string webLastQuery: ""
            property bool searxDockerAutoStarted: false
            property bool searxDockerStarting: false
            // The session-scoped container kick has settled: set once the script
            // reports the container running, already running, or genuinely not
            // installed. Cleared only by a shell restart.
            property bool _searxAutoDone: false

            // ── Web-Search tab: persistent embedded SearXNG webview ──
            // The tab is always an in-page WebEngineView pointed at SearXNG (which
            // renders its own search UI), like a browser. webProfile is on-the-record
            // (default) so cookies + localStorage persist to disk and logins survive
            // across launches. webShowError drives the SearXNG-down overlay.
            property bool webShowError: false
            property bool webShowBookmarks: false
            property bool webShowCredentials: false
            // Search-box text for the bookmarks / credentials dropdowns (they
            // can outgrow the scroll height, so both are filterable).
            property string webBookmarkQuery: ""
            property string webCredentialQuery: ""
            // Origins (domains) that currently hold stored cookies, accumulated
            // from the profile's cookie store; feeds the clear-credentials menu.
            property var webCredOrigins: []
            // QtWebEngine will NOT mkdir -p a nested persistentStoragePath/cache
            // path: if the directory is absent when the (isFinal, creation-time)
            // profile initialises, on-the-record storage silently no-ops and
            // cookies/localStorage never reach disk -- which is exactly why site
            // logins were not surviving across launches. Create both roots up
            // front so the profile below actually persists to them.
            Process {
                id: webStorageInitProc
                command: ["mkdir", "-p",
                          Config.home + "/.local/share/hyprcandy/webengine",
                          Config.home + "/.local/share/hyprcandy/webengine/Default",
                          Config.home + "/.cache/hyprcandy/webengine"]
                Component.onCompleted: running = true
            }
            // Persistent (on-the-record) profile via WebEngineProfilePrototype.
            // Qt 6.9+ deprecated the inline `WebEngineProfile {}` element: it now
            // silently stays OFF-THE-RECORD (ignores storageName/cachePath, so the
            // Chromium cookie DB is never written) -- the exact "login dropped on
            // restart / empty credentials menu" symptom. The prototype's instance()
            // DOES persist, but calling it as a property BINDING during component
            // init SIGSEGVs this patched noctalia-qs build; resolving it ONCE in
            // win.Component.onCompleted (post-init) is crash-free (validated in an
            // isolated probe: otr=false, Cookies DB written + survives a restart).
            // profile is isFinal (creation-time only), so every WebEngineView is
            // created only AFTER win.webProfile is set (agentView via a gated
            // Loader, tab views via _ensureView). All views share this ONE profile
            // -- a second in-process WebEngineProfile aborts this build.
            // Held in an inert Component so QtWebEngine/Chromium does NOT boot at
            // process start. An inline prototype initialises the engine during
            // component creation -- ~5s of the ~8s hidden boot, 3 zygotes even on
            // the app-grid tab -- which made the FIRST toggle slow even when the
            // user never opens a web tab. createObject() runs it lazily inside
            // _ensureWebProfile(), so Chromium only spins up the first time the
            // websearch/agent tab is actually opened (matches the design intent).
            Component {
                id: webProfileProtoComp
                WebEngineProfilePrototype {
                    storageName: "hyprcandy-launcher"
                    persistentStoragePath: Config.home + "/.local/share/hyprcandy/webengine"
                    cachePath: Config.home + "/.cache/hyprcandy/webengine"
                    httpCacheType: WebEngineProfile.DiskHttpCache
                    persistentCookiesPolicy: WebEngineProfile.ForcePersistentCookies
                    // Bound the on-disk HTTP cache tightly to reduce disk + mmap footprint.
                    httpCacheMaximumSize: 32 * 1024 * 1024
                }
            }
            property WebEngineProfile webProfile: null
            property var _webProfileProto: null
            // ── Downloads · web-notifications · history · permissions ───────
            // The prototype is creation-time config only and exposes no signals;
            // hook them on the LIVE instance instead.
            //  * Downloads: accepted to Qt's default destination (XDG Downloads +
            //    suggested name) and tracked for the header indicator + dropdown.
            //  * Site notifications (Notification API): presentNotification routes
            //    straight into the bar's NotificationsState toasts + history panel
            //    (the Notifications permission is auto-granted, so no popup).
            //  * History: visited URLs recorded per navigation for the history
            //    dropdown (QtWebEngine exposes no QML history model).
            //  * Permissions: media / geolocation / clipboard surface a themed
            //    accept/reject card; benign ones auto-resolve.
            property var  webDownloads: []          // download records (active + finished)
            property var  _dlActive: []             // live QQuickWebEngineDownloadRequest refs
            property int  webActiveDownloads: 0
            property bool webShowDownloads: false
            property string webDownloadQuery: ""
            property string webDlFilter: "all"      // all | active | done | interrupted
            property var  webHistory: []            // { url, title, at } newest-first
            property bool webShowHistory: false
            property string webHistoryQuery: ""
            property var  _pendingPerms: []         // { permission, label, origin }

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
            // Human-readable interrupt reason, mapped from
            // QWebEngineDownloadRequest::DownloadInterruptReason so a dropped
            // download explains itself instead of vanishing.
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
                case 30: return "Server failed"
                case 33: return "Bad content"
                case 34: return "Unauthorized"
                case 35: return "Certificate problem"
                case 36: return "Forbidden"
                case 37: return "Server unreachable"
                case 40: return "Cancelled"
                default: return (str && String(str).length) ? String(str) : "Interrupted"
                }
            }
            // Source host for the row subtitle -- makes even implicit,
            // site-triggered downloads show WHERE they came from.
            function _dlHost(u) {
                if (!u) return ""
                const x = String(u)
                const m = x.match(/^[a-zA-Z][a-zA-Z0-9+.-]*:\/\/([^\/?#]+)/)
                return m ? m[1] : x
            }
            // Prevent the FileNameCollision interrupt (a silent download drop):
            // if the target already exists, append " (n)" before the extension.
            // This Qt build has no Qt.file, so existence is probed with a
            // synchronous HEAD on a file:// url (never reads the body) and every
            // step is guarded -- a probe failure just keeps the default name
            // rather than throwing (an uncaught throw here used to abort the
            // whole download-request handler and drop the download).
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
            // Sum of live per-download speeds, for the header aggregate chip.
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
                    // Live-progress fields, recomputed each poll tick.
                    speed: 0, eta: 0, _pRecv: download.receivedBytes, _pAt: Date.now(),
                    kind: download.isSavePageDownload ? "page" : "file",
                    mime: download.mimeType || "",
                    reason: 0, reasonText: "",
                    path: ""   // filled by _dlSync from the resolved dir + name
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
                    // No `path` property on the request -- derive the target from
                    // the (collision-resolved) directory + filename we set.
                    r.path = (r.dir && r.name) ? (r.dir + "/" + r.name) : ""
                    // Smoothed speed over a >=0.3s window + remaining ETA.
                    const dt = (now - (r._pAt || now)) / 1000
                    const dd = r.recv - (r._pRecv || 0)
                    if (dt > 0.3 && dd >= 0) {
                        const inst = dd / dt
                        r.speed = r.speed > 0 ? (r.speed * 0.6 + inst * 0.4) : inst
                        r._pRecv = r.recv; r._pAt = now
                    }
                    r.eta = (r.speed > 0 && r.total > r.recv) ? Math.round((r.total - r.recv) / r.speed) : 0
                    // DownloadState: 0 Requested,1 InProgress,2 Completed,3 Cancelled,4 Interrupted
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
            // Poll in-flight downloads (no per-download Connections objects). Stops
            // itself once none remain active (running bound to the count).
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
            // Cancel an in-flight download through its live request object, then
            // re-sync its row immediately so the state flips without a poll lag.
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
            // No re-issue API on the download request, so "retry" reopens the
            // source URL in a tab for an explicit re-trigger.
            function retryDownload(rec) {
                if (rec && rec.url) win.webNewTab(rec.url, true, win.activeView ? win.activeView.tabId : -1)
            }
            // Reveal a finished download's folder in the default file manager.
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
            // Open the finished file itself with its default handler.
            function openDownloadFile(rec) {
                if (!rec) return
                const p = rec.path || (rec.dir && rec.name ? rec.dir + "/" + rec.name : "")
                if (!p) { win.revealDownload(rec); return }
                revealProc._path = p
                if (!revealProc.running) revealProc.running = true
            }

            // ── History ───────────────────────────────────────────────────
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

            // ── Permission handling ───────────────────────────────────────
            // permissionType enum order (Qt 6.9): 0 Unsupported, 1 MediaAudioCapture,
            // 2 MediaVideoCapture, 3 MediaAudioVideoCapture, 4 DesktopVideoCapture,
            // 5 DesktopAudioVideoCapture, 6 MouseLock, 7 Notifications, 8 Geolocation,
            // 9 ClipboardReadWrite, 10 LocalFontsAccess.
            // Auto: notifications (routed to our toasts), pointer-lock + local fonts
            // (in-page, benign). Deny unsupported. Prompt the rest.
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
                // Clipboard read/write: auto-grant for TRUSTED LOCAL origins only
                // (the agent-app + SearXNG loopback on 127.0.0.1/localhost), so the
                // Monaco canvas context-menu Paste (navigator.clipboard.readText)
                // resolves without a prompt. Remote sites still get the themed card,
                // so a random webpage can never silently read the clipboard.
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

            Connections {
                target: win.webProfile
                function onDownloadRequested(download) {
                    if (!download) return
                    // Guarantee a writable, collision-free target so downloads
                    // initiated by a SITE (auto/blob/save-link the user never
                    // explicitly clicked) never interrupt-and-vanish the way a
                    // missing path or an existing filename used to drop them.
                    const dir = download.downloadDirectory || (Quickshell.env("HOME") + "/Downloads")
                    const nm  = download.downloadFileName || download.suggestedFileName || "download"
                    const up  = win._dlUniquePath(dir, nm)
                    try {
                        download.downloadDirectory = up.dir
                        download.downloadFileName = up.name
                    } catch (_) {}
                    download.accept()
                    win._dlAdd(download)
                }
                function onDownloadFinished(download) { win._dlSync(download) }
                function onPresentNotification(notification) {
                    const o = notification.origin
                    const host = o ? (o.host || o.toString()) : ""
                    NotificationsState.addNotification({
                        appName: host || "Web",
                        summary: notification.title || host || "Website notification",
                        body: notification.message || "",
                        icon: "web",
                        category: "web",
                        urgency: 1,
                        _sourceUrl: o ? o.toString() : ""
                    })
                }
            }

            // Build the single shared WebEngine profile on FIRST use, never
            // destroy it. instance() must run after component init (calling it
            // during init SIGSEGVs) and only once, so every entry point about to
            // create a WebEngineView calls this first. A launcher-only session
            // that never opens websearch/agent therefore never boots Chromium
            // -- no browser/GPU/network threads, no renderer -- the single
            // largest thread + memory saving available on this design.
            function _ensureWebProfile() {
                if (!win.webProfile) {
                    // Instantiate the (previously inline) prototype now, at first
                    // real use, so the engine boots here rather than at process
                    // start. Post-init createObject()+instance() is the crash-free
                    // path (instance() during component init SIGSEGVs this build).
                    if (!win._webProfileProto)
                        win._webProfileProto = webProfileProtoComp.createObject(win)
                    win.webProfile = win._webProfileProto.instance()
                    // Match the navigator-layer Chrome/140 spoof at the HTTP layer
                    // too, so servers that gate on the request UA (WhatsApp, many
                    // web apps) see a real desktop Chrome rather than the
                    // QtWebEngine token. httpUserAgent is writable on the LIVE
                    // instance (the prototype is creation-time config only).
                    try { win.webProfile.httpUserAgent = win.webUserAgent } catch (_) {}
                }
                return win.webProfile
            }

            // Reclaim WebEngine memory the ways THIS Qt build exposes to QML.
            // There is no QML cookie/website-data wipe (those are C++-only) and
            // no JS GC, but a live RENDERER can be reaped safely by destroying
            // its WebEngineView -- the same create/destroy path the websearch
            // tab views already use on open/close without crashing. So the OFF
            // paths now free the big per-page heaps directly: web OFF destroys
            // the tab views, agent OFF deactivates agentViewLoader (view ->
            // destroyed). The shared browser core (zygote/utility/GPU) still
            // can't be torn down from QML once Chromium boots -- it only exists
            // because a tab used it, and the lazy profile keeps a never-used
            // session paying zero. Disk cache (re-downloadable, zero UX impact)
            // is the remaining safe lever:
            //
            // Returns true via cb when ANY live view has an HTMLMediaElement
            // that is currently playing (!paused && !ended && readyState>0).
            // Safe on hidden views -- runJavaScript flows through the renderer
            // IPC, which keeps running while compositor frames are throttled.
            // Used by idleCacheTrim to defer clearHttpCache during playback:
            // clearHttpCache aborts in-flight DASH/SABR segment fetches at the
            // network service, and YouTube's Html5NetworkHandler translates
            // those aborted fetches into a "Cannot connect to the Internet"
            // toast WITHOUT firing HTMLMediaElement.error (so the media-event
            // probe stays silent and only cacheTrim correlates).
            //
            // Scope: any <video>/<audio> that has an assigned source and has
            // not ended counts as "live". This is intentionally broader than
            // "currently playing" -- a PAUSED YouTube stream keeps its SABR
            // long-connection open, and trimming the HTTP cache while that
            // socket is bound can orphan it so resume fails ~2 min later when
            // the buffer drains. Chromium's own LRU eviction bounds the disk
            // cache (cachePath + default 100 MB ceiling) so skipping a trim
            // here has no unbounded cost.
            function _anyActiveMedia(cb) {
                var ids = Object.keys(win._views)
                if (ids.length === 0) { cb(false); return }
                var pending = ids.length
                var found = false
                var done = function () { if (--pending === 0) cb(found) }
                var probe = "(function(){try{var vs=document.querySelectorAll('video,audio');"
                          + "for(var i=0;i<vs.length;i++){var x=vs[i];"
                          + "if(!x.ended&&(x.currentSrc||x.src))return true}return false"
                          + "}catch(_){return false}})()"
                for (var i = 0; i < ids.length; i++) {
                    var v = win._views[ids[i]]
                    if (!v) { done(); continue }
                    try { v.runJavaScript(probe, function (res) { if (res) found = true; done() }) }
                    catch (_) { done() }
                }
            }
            //
            // DIAGNOSTIC (temporary): before trimming, emit an [HCMMEDIA] event
            // through every live tab's JS console so it lands in
            // ~/.local/share/hyprcandy/media-errors.log via the existing
            // onJavaScriptConsoleMessage intercept. Cross-referencing that
            // timestamp with a "loss of network" toast from the page proves
            // idleCacheTrim's clearHttpCache() is aborting in-flight DASH/SABR
            // segment fetches (YouTube's Html5NetworkHandler counts those
            // failures and shows the toast without HTMLMediaElement.error
            // ever firing -- that's why the media-only probe stayed silent).
            function _webClearCache() {
                var payload = {ev: "cacheTrim", t: Date.now(),
                               vis: win.visible, views: 0}
                for (var k in win._views) { if (win._views[k]) payload.views++ }
                var msg = "[HCMMEDIA]" + JSON.stringify(payload)
                for (var k2 in win._views) {
                    var v = win._views[k2]
                    if (!v) continue
                    try { v.runJavaScript("console.error(" + JSON.stringify(msg) + ")") }
                    catch (_) { /* view may be mid-destroy; ignore */ }
                }
                // Also echo to qs stderr so we still see the event if the
                // launcher had no live views at trim time.
                if (payload.views === 0) console.error(msg + " (no live views)")
                if (win.webProfile)
                    win.webProfile.clearHttpCache()
            }

            // ── hcproxy lifecycle (opt-in MITM proxy, tied to websearch) ────
            // mitmdump + python-adblock idles at ~180MB, so it must NOT run
            // while the websearch tab is OFF. The agent tab is loopback-only and
            // never uses it. Only managed when the user opted in -- detected by
            // the --proxy-server flag baked into QTWEBENGINE_CHROMIUM_FLAGS by
            // `hcproxy enable`; otherwise every call is a no-op, so dotfile
            // users who never enabled the proxy are completely untouched.
            readonly property bool proxyOptIn:
                String(Quickshell.env("QTWEBENGINE_CHROMIUM_FLAGS") || "").indexOf("proxy-server") > -1
            property string _proxyWanted: ""   // "" unknown | "on" | "off" (last commanded)

            Process {
                id: hcproxyStartProc
                command: ["systemctl", "--user", "start", "hcproxy"]
            }
            Process {
                id: hcproxyStopProc
                command: ["systemctl", "--user", "stop", "hcproxy"]
            }
            // Bring the service up/down to match the websearch enabled state.
            // User-scoped systemctl (no sudo); idempotent and only fires on a
            // desired-state change. Cold start caveat: after an OFF->ON flip the
            // adblock engine takes a few seconds to build, so the very first
            // page load may need a reload.
            function _syncProxy(want) {
                if (!win.proxyOptIn) return
                const next = want ? "on" : "off"
                if (win._proxyWanted === next) return
                win._proxyWanted = next
                if (want) hcproxyStartProc.running = true
                else hcproxyStopProc.running = true
            }

            // activeView re-pins (tab switch/create/close) are not observable
            // through a normal binding on the pooled per-view signals, so
            // re-emit the shared chrome properties whenever the handle moves —
            // toolbar enabled-state, address text, progress, overlay, header.
            Connections {
                target: win.activeView
                function onLoadingChanged() { win.webRev++ }
                function onTitleChanged() { win.webRev++ }
                function onUrlChanged() { win.webRev++ }
                ignoreUnknownSignals: true
            }

            // ── Web-Search tab policy (view ON/OFF; the container is perpetual) ────
            // A persisted ON/OFF decides whether the websearch tab shows its live
            // view. ON  → the shared view is live. OFF → forget the open tabs and
            // blank the view (the WebView object itself is never destroyed — a fresh
            // one would be a second WebContentsAdapter and crash the shell).
            // The DEFAULT is ON (tab visible): only a stored {"enabled":false} turns
            // it off, so a missing or unreadable state file must not force a dormant
            // tab (see readWebStartupState / the FileView fallbacks).
            // It no longer starts or stops the SearXNG container: that runs for the
            // whole bar session (searxPerpetual / searxAutoStart below), because the
            // container is a fixed-name docker container with `--restart
            // unless-stopped`, so it costs nothing to keep and a bar restart re-attaches
            // to it instead of racing a second `docker run` against the same name and
            // the same 127.0.0.1:8080.
            readonly property string webStatePath: Config.home
                + "/.local/share/hyprcandy/websearch-startup-state.json"
            property bool webEnabled: true
            property bool webAdBlockEnabled: true
            // Ad/tracker blocker source, loaded from scripts/webscripts/adblock.js
            // so the blocklist is user-editable without touching QML. Empty until
            // the FileView reads it; views made before then get no blocker until
            // re-injected on the next tab open or a shield toggle.
            property string webAdBlockScript: ""
            property string webSabrKillScript: ""
            // ── DIAGNOSTIC: media-error probe (temporary, remove once we pin the
            // root cause of YouTube "An error occurred" on auto-advance) ─────────
            // Attaches via MutationObserver to every <video>/<audio>, records a
            // compact ring of the last 10 events (play/playing/pause/waiting/
            // stalled/suspend/ended/seeked/loadstart) with {t,rs,ns,p,vs,at}, and
            // on HTMLMediaElement.error emits ONE console.error('[HCMMEDIA]'+json)
            // carrying code+name, message, currentSrc, duration, page url and the
            // ring. Silent for normal playback -> only fires on a real failure,
            // so it does not add log noise.
            readonly property string webMediaErrorProbe: "(function(){if(window.__HCMMEDIA_INSTALLED)return;window.__HCMMEDIA_INSTALLED=1;var CODE={1:'ABORTED',2:'NETWORK',3:'DECODE',4:'SRC_NOT_SUPPORTED'};function push(el,ev){var rec={ev:ev,t:Math.round(el.currentTime*10)/10,rs:el.readyState,ns:el.networkState,p:el.paused?1:0,v:document.visibilityState,at:Date.now()};(el.__HCMMEDIA_H=el.__HCMMEDIA_H||[]).push(rec);if(el.__HCMMEDIA_H.length>10)el.__HCMMEDIA_H.shift();}function emitError(el){try{var e=el.error||{};var o={ev:'error',code:e.code||0,cn:CODE[e.code]||'',msg:e.message||'',src:String(el.currentSrc||el.src||'').slice(0,140),dur:isFinite(el.duration)?Math.round(el.duration):0,u:String(location.href).slice(0,160),hist:el.__HCMMEDIA_H||[]};console.error('[HCMMEDIA]'+JSON.stringify(o));}catch(_){}}function attach(el){if(el.__HCMMEDIA_ON)return;el.__HCMMEDIA_ON=1;['play','playing','pause','waiting','stalled','suspend','ended','seeked','loadstart'].forEach(function(t){el.addEventListener(t,function(){push(el,t);},true);});el.addEventListener('error',function(){push(el,'error');emitError(el);},true);}function scan(){document.querySelectorAll('video,audio').forEach(attach);}var mo=new MutationObserver(scan);mo.observe(document,{childList:true,subtree:true});scan();if(document.readyState==='loading')document.addEventListener('DOMContentLoaded',scan,{once:true});})();"
            // CTRL+N / CTRL+W, page side. Key events go to the focused document
            // first, so the window-level Shortcut alone cannot be relied on; this
            // runs at DocumentCreation in every tab (top frame only) and forwards
            // the chord over the existing console bridge. webHotkey() debounces, so
            // a page + Shortcut double delivery still opens exactly one tab.
            readonly property string webHotkeyBridge: "(function(){if(window!==window.top||window.__hcHotkeyPatched)return;window.__hcHotkeyPatched=1;document.addEventListener('keydown',function(e){if(!e.ctrlKey||e.altKey||e.metaKey)return;var k=(e.key||'').toLowerCase();if(k==='n'){e.preventDefault();console.log('__HC_NEWTAB__');}else if(k==='w'){e.preventDefault();console.log('__HC_CLOSETAB__');}},true);})();"
            property bool _webResolved: false
            // The launcher window is now kept loaded (hidden) so the shared
            // WebEngineView survives hide/show. Defer backend warm-up until the
            // window is first shown — otherwise shell startup would spin up the
            // uvicorn runtime while the launcher is closed. SearXNG is the
            // exception: its container is started for the bar session regardless
            // of visibility (searxPerpetual), since it is lightweight, idempotent
            // and shared by the tab, the JSON search path and the web preview.
            property bool _everVisible: false

            // ── Auto-revealing web header (tab strip + nav toolbar) ─────
            // The two chrome rows fold to a thin rounded hotspot so sites get maximum
            // render space. Hovering the hotspot band or the rows REVEALS the header and
            // it stays open (latched); collapse is EXPLICIT via the chevron-circle-up
            // toggle in the top bar notch. It also stays open while the URL field has
            // focus or a header dropdown is up. Several surfaces claim the pointer as it
            // moves across the chrome -- the under-row band, the two rows, the strip's
            // bar gutter -- but since reveal is latched and exit never folds, in-header
            // handovers can no longer race a collapse.
            property bool webHeaderHover: false
            // After an explicit collapse the pointer is still inside the hover
            // band (the notch sits within the collapsed 18px band), so hiding the
            // toggle re-delivers hover to the band and would instantly re-reveal.
            // Reveal stays disarmed until the pointer genuinely exits the band.
            property bool _webRevealArmed: true
            property bool webHeaderKeepFocus: false   // urlInput focused
            readonly property bool webHeaderKeepOpen: win.webHeaderKeepFocus
                                                        || win.webShowBookmarks || win.webShowCredentials
                                                        || win.webShowDownloads || win.webShowHistory
                                                        || urlContextMenu.visible
            readonly property bool webHeaderShown: win.tab === "websearch" && win.webEnabled
                                                     && (win.webHeaderHover || win.webHeaderKeepOpen)
            function _webHeaderEnter() { win.webHeaderHover = true }
            // No auto-fold: leaving the chrome keeps the header open until the
            // chevron toggle (or a tab/view change) collapses it.
            function _webHeaderExit() { }
            function _webHeaderCollapse() {
                win.webHeaderHover = false
                urlInput.focus = false
                win._webRevealArmed = false
            }

            FileView {
                id: webStateFile
                path: win.webStatePath
                watchChanges: false
                onLoaded: {
                    win.webEnabled = win.readWebStartupState()
                    win.webAdBlockEnabled = win.readAdBlockState()
                    win._webResolved = true
                    // The async state read can land AFTER views were built (and
                    // after adBlockScriptFile.onLoaded re-injected with the
                    // default ON) -- re-apply so the persisted choice always
                    // wins, otherwise a shield-OFF silently keeps the script.
                    // The reload is MANDATORY: DocumentCreation scripts are
                    // snapshotted at page load, so a restored tab keeps the old
                    // injection until it re-navigates (proven: hcdebug beacons
                    // fired 30s into a session with adblock persisted OFF). The
                    // signature guard inside _applyUserScripts keeps this to at
                    // most ONE reload when the state genuinely differs.
                    for (var k in win._views) {
                        var v = win._views[k]
                        if (v && win._applyUserScripts(v)) v.reload()
                    }
                    // Only warm once the policy is resolved (2a): a persisted
                    // OFF must never be raced by a docker warm-up.
                    if (win.webEnabled && win.visible && win._webResolved) win.webEnsureUp()
                    // Persisted OFF: stop the login-autostarted hcproxy so its
                    // ~180MB is freed for the whole session until websearch is
                    // turned back on (no-op unless the proxy flag is present).
                    else if (!win.webEnabled) win._syncProxy(false)
                }
                onLoadFailed: {
                    // Absent/unreadable policy file = no stored preference, so keep the
                    // default (ON / visible) instead of forcing the dormant card; a real
                    // persisted OFF is delivered through onLoaded above, and webInitProbe
                    // below still resolves the no-callback case. The old _syncProxy(false)
                    // teardown belonged to the OFF branch, not to this fallback.
                    win.webEnabled = true
                    win.webAdBlockEnabled = true
                    win._webResolved = true
                    if (win.visible) win.webEnsureUp()
                }
                Component.onCompleted: reload()
            }

            // Load the ad-block user script (read once at startup; watchChanges
            // false). A late load re-injects into any tabs already open.
            FileView {
                id: adBlockScriptFile
                path: Config.barDir + "/scripts/webscripts/adblock.js"
                watchChanges: false
                onLoaded: {
                    // NOTE: FileView.exists is undefined in this Quickshell build, so
                    // it must NOT gate the read -- text() is the content (empty when
                    // unreadable) and onLoaded only fires on a successful load.
                    win.webAdBlockScript = adBlockScriptFile.text() || ""
                    // Re-inject into any views built before this async load finished
                    // (restored tabs) and reload them -- setting the collection alone
                    // does not re-run DocumentCreation on an already-loaded page.
                    // (Signature guard: no reload when the view already runs this src.)
                    for (var k in win._views) {
                        var v = win._views[k]
                        if (v && win._applyUserScripts(v)) v.reload()
                    }
                }
                Component.onCompleted: reload()
            }

            // SABR kill-switch script (see scripts/webscripts/sabrkill.js):
            // ALWAYS on, independent of the ad-block shield -- it is the fix
            // for the ~12min YouTube deaths (SABR's in-band session-cache
            // deadline never reaches the player in QtWebEngine, so the 720s
            // renewal never fires).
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

            property bool _webReloadOnReady: false

            // The circular websearch toggle handler: flip + persist, then reveal the
            // live view + start SearXNG (ON) or tear the tab views down and stop
            // SearXNG (OFF) to reclaim ~184 MB RSS when websearch is disabled.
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
                    // OFF: destroy every tab view (releasing renderers), stop the
                    // SearXNG container, and reset to a single home tab.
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
                    if (win.tab === "websearch") win.switchTab("launcher")
                }
            }

            // ── Agent tab: loopback-served React app, own session ──────────
            // Port of the GJS launcher's agent workspace: a small Python server
            // (bar/agent_loopback_server.py) serves agent-app/dist on a private
            // loopback origin (COOP/COEP headers for the WASM build), and the
            // app is hosted in a WebEngineView with its OWN profile so the agent
            // session stays isolated from the SearXNG web-search webview.
            readonly property int agentPort: 17842
            readonly property string agentUrl: "http://127.0.0.1:" + agentPort + "/index.html"
            // NOTE: this QtWebEngine fork aborts ("Zygote could not fork") once a
            // second WebEngineProfile is created in-process, so the agent tab reuses
            // win.webProfile below (storage is origin-scoped, so the agent session on
            // 127.0.0.1 stays separate from the SearXNG web-search cookies anyway).
            property bool agentReady: false
            property bool agentStarting: false
            property bool agentMissing: false

            // ── Per-tab persistent view pool (imperative, tab-id keyed) ────
            // Two live WebEngineViews coexist in this patched Qt 6.11 build
            // (validated: two views alive 45s+, no SIGTRAP) PROVIDED they share
            // the ONE win.webProfile -- a second in-process WebEngineProfile is
            // still the abort trigger. Each websearch tab owns exactly ONE
            // WebEngineView, created imperatively (tabViewProto -> webViewContainer)
            // and keyed by a stable tab id. A view loads its URL ONCE and is
            // NEVER re-navigated by model churn, so creating / closing /
            // reordering / switching tabs leaves every OTHER tab's page (and its
            // in-page state) completely untouched -- only the explicit reload
            // button or the address bar navigates a page. Only the active tab's
            // view is visible; the rest stay loaded. Closing a tab destroys just
            // that tab's view (releasing its renderer). agentView (the workspace)
            // is a separate persistent view on the same profile.
            property var webTabs: [{ url: searxBase, title: "", _id: 1 }]
            property int activeWebTab: 0
            property int webRev: 0
            // The view of the ACTIVE tab (null until it exists). Chrome rows
            // bind through this handle; re-emitted via webRev when it moves.
            property var activeView: null
            // Handle to the persistent agent workspace view (set by agentView on
            // completion). The websearch activeView is a different view, so the
            // window-level focus calls route the agent tab through this instead.
            property var agentViewRef: null
            // Background truth about the SearXNG container (health checks set
            // it); deliberately NOT what paints the overlay anymore (2c).
            property bool searxDown: false
            // tabId -> WebEngineView, managed imperatively (a Repeater would
            // re-navigate reused delegates when the array shifts on removal).
            property var _views: ({})
            property int _nextTabId: 2
            // Tab whose view is in HTML5 fullscreen (-1 = none): its view stays
            // inside webViewContainer and the launcher chrome folds, so the
            // media fills only the tab's web-view area (other tabs and the
            // desktop stay reachable) rather than taking over the whole window.
            property int webFullscreenTabId: -1

            // ── Media badges on the tab strip ──────────────────────────────
            // A page that plays sound through one of these views used to be found
            // by matching its MPRIS track title against the tab title. That cannot
            // work here: QtWebEngine registers ONE chromium.instance<N] service for
            // the whole profile, and this build was verified (gdbus GetAll on
            // org.mpris.MediaPlayer2.Player) to report PlaybackStatus "Stopped" with
            // an empty xesam:title while a tab plays. So both the media state and
            // the site icon are read from the document of each view instead.
            readonly property string webMediaProbeJs: "(function(){var e=document.querySelectorAll('video,audio'),p=0,q=0,m=0;for(var i=0;i<e.length;i++){var x=e[i];if(x.ended||!(x.currentSrc||x.src))continue;if(x.paused){q++}else{p++;if(x.muted||x.volume===0)m++}}try{if(navigator.mediaSession&&navigator.mediaSession.playbackState==='playing')p++}catch(err){}return JSON.stringify({p:p,q:q,m:m})})()"
            readonly property string webIconProbeJs: "(function(){var o=[];var l=document.querySelectorAll('link[rel~=\"icon\"],link[rel=\"shortcut icon\"],link[rel=\"apple-touch-icon\"],link[rel=\"mask-icon\"]');for(var i=0;i<l.length;i++){var h=l[i].href;if(!h)continue;o.push({h:h,s:l[i].getAttribute('sizes')||'',r:(l[i].getAttribute('rel')||'').toLowerCase()})}return JSON.stringify({links:o,origin:location.origin})})()"

            // Equal share of the strip per tab, clamped between a legibility floor
            // and the historic 170px ceiling: adding tabs narrows them (Chrome-style)
            // instead of scrolling. The strip only scrolls once every tab has reached
            // the floor, which is what keeps the Flickable around.
            //
            // The floor was 40px, i.e. an icon-only sliver, and that made the whole
            // overflow path unreachable in practice: on a 744px strip the row did not
            // overflow until ~18 tabs. Before that the chips were already unreadable
            // AND there was nothing to scroll, so both the bar and the wheel looked
            // dead. 64px is the narrowest chip that still holds the favicon plus a
            // couple of title characters, which moves the scroll threshold to ~12.
            readonly property int tabFloorW: 64
            readonly property int tabCeilW: 170
            function _tabW(n, avail) {
                const gap = 4
                const per = (avail - gap * Math.max(0, n - 1)) / Math.max(1, n)
                return Math.max(win.tabFloorW, Math.min(win.tabCeilW, Math.floor(per)))
            }
            // Biggest declared icon wins (Chrome's heuristic, simplified): a sizes
            // "WxH" beats "any" (treated as large) beats an apple-touch default, and
            // an undeclared link is assumed small. No <link> at all falls back to the
            // origin's /favicon.ico, which most sites serve.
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
            // tabId is captured as a value: the callback can land after the view is
            // gone (tab closed mid-flight), and then only the tab object is needed.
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
            // Poll only while the websearch page is on screen -- the badges are that
            // page's chrome, and a hidden launcher must not pay for the round-trips.
            // A background view still answers, so every tab's badge is covered.
            Timer {
                id: webProbeTimer
                interval: 1200
                repeat: true
                running: win.visible && win.tab === "websearch" && win.webEnabled
                onTriggered: win._probeAllTabs()
            }
            // MediaPlayerState polls playerctl for the bar modules only; keeping it
            // running while the websearch page is up also keeps the bar's media
            // widget current for whatever the browser is playing. The tab badges
            // themselves no longer depend on it (see the probe note above).
            Binding {
                target: MediaPlayerState
                property: "launcherWantsMedia"
                value: win.visible && win.tab === "websearch" && win.webEnabled
            }

            // ── Chrome-row tooltips (tabs, "+", nav buttons) ───────────────
            // BarTipState renders into BarTipWindow.qml, its own surface anchored
            // to the hovered item's window. That is the right vehicle for the bar
            // islands, but this launcher is a full-screen wlr-layer-shell surface in
            // the TOP layer, and a regular popup window stacks beneath a top-layer
            // surface in Hyprland -- so a tip anchored to a launcher row can be
            // measured, positioned and "shown" and still never be seen. In-page
            // title tooltips ran into the same wall, which is why webHoverTip is a
            // plain child item; the chrome rows get the same treatment here. The
            // timings copy BarTipState (450ms cold reveal, 140ms hide grace, in-place
            // text swap once up) so the feel matches the rest of the shell.
            property string chromeTipText: ""
            property Item chromeTipItem: null
            property bool chromeTipShown: false
            // Which handler owns the current claim. chromeTipItem is the ANCHOR and several
            // handlers share one anchor (a chip's body MouseArea, its close glyph and the
            // narrow-tab close overlay are all tabDelegate), so matching an exit on the anchor
            // alone let a stale exit blank the claim that the same pointer movement had just
            // made -- and cancel its pending reveal, which is why the close button's
            // "(CTRL + W)" tip never appeared. An exit is only honoured for its own source.
            property var chromeTipOwner: null

            function _chromeTipShow(t, item, owner) {
                chromeTipGrace.stop()
                win.chromeTipText = t
                win.chromeTipItem = item
                win.chromeTipOwner = owner !== undefined ? owner : item
                // Each chrome item claims its own hover now (the band sits below the
                // rows), so the hot flag that drives the row highlights and the
                // narrow-tab close overlay is set at the same place the tip is.
                win.chromeHotItem = item
                // Already up: the pointer crossed onto a neighbouring row, so just
                // swap the text instead of re-running the reveal delay.
                if (win.chromeTipShown) { chromeTipPend.stop(); return }
                chromeTipPend.restart()
            }
            function _chromeTipHide(item, owner) {
                // A row's exit can land after the next row's enter (adjacent tabs),
                // so ignore an exit for whatever is no longer the target. Callers that
                // pass no item (a click) still hide unconditionally.
                if (owner !== undefined && win.chromeTipOwner !== owner) return
                if (item !== undefined && win.chromeTipItem !== item) return
                chromeTipPend.stop()
                // The hot flag is retired by the grace timer rather than inline:
                // handing the pointer from one chrome item to the next fires the old
                // item's exit BEFORE the new item's enter, so clearing it here would
                // flash the row highlight and a narrow tab's close overlay off on
                // every handover. Consumers also OR in their own containsMouse, so an
                // item that is still under the pointer never loses its state.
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
            property var chromeHotItem: null

            // CTRL+N / CTRL+W. While a page has focus its render widget accepts the
            // key event, so the Keys handlers on the view and its ancestors never run
            // -- that is why the earlier Keys-only version stayed dead. A window-level
            // Shortcut is resolved before any item sees the key. The same entry point
            // is also wired to a keydown listener injected into every page (see
            // webHotkeyBridge), because the renderer may take the chord first. Both
            // routes are debounced PER CHORD, so a double delivery opens exactly one
            // tab while a quick CTRL+N then CTRL+W still does both. The scope is
            // Application rather than Window: a wlr-layer-shell surface does not
            // always report QWindow::isActive(), and a WindowShortcut is skipped
            // when it does not. `enabled` already hides it off the websearch page.
            // Date.now() is ~1.8e12, which does not fit a 32-bit int (it wraps and
            // the comparison goes nonsense), hence `real` here.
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

            // Modern Chrome UA (QtWebEngine token stripped) injected as a
            // document-creation script into every web tab so sites that gate on
            // navigator.userAgent serve the desktop app. WhatsApp Web's "needs
            // Chrome 100+" wall trips on the "QtWebEngine" marker, not the
            // version -- this Chromium already reports Chrome/140, so we only
            // drop the toolkit token. httpUserAgent is isFinal/absent from the
            // prototype and the --user-agent flag is ignored by this build, so a
            // MainWorld DocumentCreation user script is the only working lever.
            readonly property string webUserAgent: "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/140.0.0.0 Safari/537.36"
            readonly property string webUserScriptSource: "try{if(!/(^|\\.)accounts\\.google\\.com$/i.test(location.hostname)){var B=[{brand:'Not_A Brand',version:'8'},{brand:'Chromium',version:'140'},{brand:'Google Chrome',version:'140'}];var U=\"" + webUserAgent + "\";var A=U.replace(/^Mozilla\\//,'');Object.defineProperty(navigator,'userAgent',{configurable:true,get:function(){return U;}});Object.defineProperty(navigator,'appVersion',{configurable:true,get:function(){return A;}});Object.defineProperty(navigator,'userAgentData',{configurable:true,get:function(){return {brands:B,mobile:false,platform:'Linux',getHighEntropyValues:function(){return Promise.resolve({brands:B,mobile:false,platform:'Linux',platformVersion:'6.5.0',architecture:'x86',bitness:'64',model:'',uaFullVersion:'140.0.0.0',fullVersionList:B});}};}});}}catch(e){}"

            function _webTouch() { win.webTabs = win.webTabs.slice(); win.webRev++ }
            function _webTab() { return win.webTabs[win.activeWebTab] || win.webTabs[0] }
            function _webTabAt(i) { return win.webTabs[i] || null }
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
            // Place a new tab NEXT TO the one that asked for it rather than at the far
            // end of the strip, so a chain of links opened from one page stays together
            // and stays where the eye already is. When there is no resolvable origin --
            // the "+" button, CTRL+N, a stale id -- it anchors on the focused tab, which
            // is what Chrome and Firefox do. Returns the slot used.
            //
            // Tabs the ORIGIN already spawned are stepped over, so a burst of links from
            // one page lands in the order it was opened (each insert otherwise stacks
            // backwards onto the origin). That rule belongs to the chain alone: a tab the
            // user asks for deliberately (+ / CTRL+N, no origin) has to sit immediately
            // after the focused tab even when that spot is already holding the focused
            // tab's own chain -- otherwise pressing "+" jumps past the whole group and the
            // new tab appears at the far end of the strip instead of next to the page.
            //
            // activeWebTab is an INDEX, not a tab reference, so inserting at or before
            // the focused slot has to shift it: without the bump, a tab opened into a
            // background tab's neighbour would silently move the selection onto a
            // different page.
            function _insertTab(tab, openerId) {
                let anchor = (openerId === undefined || openerId === null) ? -1 : openerId
                // Only an explicitly named origin continues a chain.
                const chained = anchor >= 0
                let i = win._tabIndexById(anchor)
                if (i < 0) {
                    // No usable origin -- the "+" button, CTRL+N, a non-websearch view,
                    // or an opener that closed between the request and landing here --
                    // so anchor on the focused tab instead of the far end of the strip.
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
            // Compact, browser-style display form of the address bar (scheme +
            // trailing slash stripped) shown only while the field is UNFOCUSED.
            // Focusing swaps back to the full URL (_urlBarText) so editing and
            // any selection/copy always operate on the complete URL.
            function _urlDisplayText() {
                const u = win._urlBarText()
                if (!u || u === "about:blank") return ""
                return u.replace(/^https?:\/\//, "").replace(/\/$/, "")
            }

            // Compose a view's user scripts: the Chrome-UA spoof always, plus the
            // ad/tracker blocker when enabled and its source is loaded. Both run at
            // DocumentCreation in the MainWorld so they beat the page's own scripts.
            function _applyUserScripts(v) {
                if (!v) return false
                // This patched build's non-standard userScripts.collection only
                // reliably injects a SINGLE entry: a second (11KB) source was silently
                // dropped -- the blocker never ran (no HCAB-RUN, doubleclick XHRs
                // reached CORS) while the first UA script did. So merge the UA spoof
                // and the ad/tracker blocker into ONE DocumentCreation source.
                // adblock.js is a self-contained IIFE, so concatenation is safe.
                var src = win.webUserScriptSource
                // Browser chords, top frame only (see webHotkeyBridge).
                if (win.webHotkeyBridge && win.webHotkeyBridge.length)
                    src += "\n;" + win.webHotkeyBridge
                // SABR kill is always-on (merge first: adblock.js wraps fetch
                // after it, so both sanitizers chain on the same responses).
                if (win.webSabrKillScript && win.webSabrKillScript.length)
                    src += "\n;" + win.webSabrKillScript
                // Media-error diagnostic probe: always-on (see webMediaErrorProbe).
                if (win.webMediaErrorProbe && win.webMediaErrorProbe.length)
                    src += "\n;" + win.webMediaErrorProbe
                if (win.webAdBlockEnabled && win.webAdBlockScript && win.webAdBlockScript.length)
                    src += "\n;" + win.webAdBlockScript
                // Signature guard: the three startup FileViews (state, adblock,
                // sabrkill) each re-apply to restored views; without this check
                // every restored tab took 3-4 reloads in seconds, and YouTube
                // answered the pile-up with a playability ERROR on the restored
                // video ("Something went wrong", unlocalized $BEGIN_LINK
                // template) that survived manual reload but not a video change.
                // Only a REAL content change (persisted shield OFF, toggle) may
                // reload: DocumentCreation scripts are snapshotted at page load.
                if (v._hcAppliedSrc === src) return false
                v._hcAppliedSrc = src
                v.userScripts.collection = [{
                    name: "hyprcandy-inject", sourceCode: src,
                    injectionPoint: 2, worldId: 0, runsOnSubFrames: true
                }]
                return true
            }

            // Shield toggle: flip + persist, then re-inject into every live tab and
            // reload so the change takes effect immediately.
            function webToggleAdBlock() {
                win.webAdBlockEnabled = !win.webAdBlockEnabled
                win.writeWebStartupState()
                for (var k in win._views) {
                    var v = win._views[k]
                    if (v && win._applyUserScripts(v)) v.reload()
                }
                win.webRev++
            }

            // ── Resume-from-sleep web recovery ───────────────────────────────
            // After suspend/hibernate the hcproxy MITM sockets and the view's
            // in-flight connections are stale, so restored media tabs report
            // "connection lost" until a manual shield toggle forces a fresh load.
            // Bar restarts/reloads now restart launcher-shell.qml directly.

            // On the logind resume signal, restart the proxy and reload every live
            // view once (delayed so the network stack has come back first).
            Process {
                id: hcproxyRestartProc
                command: ["systemctl", "--user", "restart", "hcproxy"]
            }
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
                    if (win.wsEnabled && win.agentViewRef && win.agentReady) {
                        win.agentViewRef.reload()
                    }
                }
            }
            // gdbus monitor streams login1's PrepareForSleep; the argument is
            // false on WAKE (true = about to suspend). Watcher runs while
            // either WebEngine tab is enabled.
            Process {
                id: sleepResumeWatch
                running: win.webEnabled || win.wsEnabled
                command: ["bash", "-c",
                    "gdbus monitor --system --dest org.freedesktop.login1 " +
                    "--object-path /org/freedesktop/login1 2>/dev/null"]
                stdout: SplitParser {
                    splitMarker: "\n"
                    onRead: function(line) {
                        if (line.indexOf("PrepareForSleep[false]") > -1)
                            sleepRecoveryTimer.restart()
                    }
                }
            }

            // Create the tab's view once (loading its stored URL); never here.
            function _ensureView(tab) {
                if (!tab) return null
                // Never create a view before the shared profile is resolved (a view
                // built with a null profile would fall back to a SECOND in-process
                // profile and abort this build). onCompleted sets it first, so this
                // is just a defensive guard for the very earliest restore path.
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
                // Schedule background-tab hibernation (safe for audio/video playback).
                if (Object.keys(win._views).length > 0) webFreezeTimer.restart()
            }
            // Freeze non-visible, non-audible websearch tabs after a short grace
            // period so Chromium suspends JS timers/GC and reclaims memory without
            // reloading the page on return. Tabs playing audio or holding a live
            // <video>/<audio> element (even paused) stay Active so streams survive.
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
                    ;(function(view, vid) {
                        try {
                            view.runJavaScript(probe, function(hasMedia) {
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

            // ── Per-view signal handlers (routed by the view's stable tabId) ──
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
                // Fresh document: pull this tab's media state + site icon now that
                // the DOM exists (the timer keeps both honest afterwards).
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
            // HTML5 fullscreen (Qt6 API: onFullScreenRequested, not the
            // non-existent featureRequested): when a page (e.g. a YouTube
            // player) requests it, accept but keep the view inside
            // webViewContainer -- its anchors.fill:parent already covers the
            // web-search area, and folding the chrome (webFullscreenTabId)
            // lets the media expand to fill just that area. This is the
            // deliberate "contained fullscreen" quirk: the video grows into
            // the tab's web view while the tab pills, the rest of the launcher
            // and the desktop behind it all remain interactive. No reparenting.
            function _onViewFullScreen(id, request) {
                const v = win._views[id]
                if (!v) { request.reject(); return }
                request.accept()
                win.webFullscreenTabId = request.toggleOn ? id : -1
                win.webRev++
            }

            // ── Media stall watchdog ─────────────────────────────────────────
            // When the launcher hides, the window unmaps and the WebEngine media
            // pipeline can hard-stall: the player still reports "playing" but
            // currentTime freezes and the renderer stops issuing ANY requests
            // (proxy logs go silent mid-buffer; relaunch shows a live UI stuck on
            // the spinner — only a manual reload recovered it). Chromium's
            // backgrounding flags reduce but do not eliminate this. So while the
            // websearch tab is on screen we poll the active view's <video>:
            // frozen-but-not-paused -> nudge play(), persisting freeze (>~20s) ->
            // one automatic reload. A user pause (paused=true) resets the watch.
            property real _wdLastT: -1
            property int  _wdTicks: 0
            property int  _wdOut: 0
            property int  _wdNoView: 0
            property real _wdReloadAt: 0
            property int  _wdReloads: 0
            property bool _wdGiveUp: false
            Process {
                id: ytStallLogProc
                property string _line: ""
                command: ["python3", "-c",
                          "import sys,os; p=os.path.expanduser("
                          + "'~/.local/share/hyprcandy/logs/yt-stall.log'); "
                          + "os.makedirs(os.path.dirname(p),exist_ok=True); "
                          + "open(p,'a').write(sys.argv[1]+chr(10))",
                          ytStallLogProc._line]
            }
            Timer {
                id: mediaStallWatchdog
                interval: 4000
                repeat: true
                // PARKED (running:false): this build never resolves the runJavaScript
                // promise (zero probe payloads in yt-stall.log across every run), so the
                // unanswered-probe ladder reloads HEALTHY pages seconds into playback --
                // the opposite of seamless. Recovery redesign must use the MPRIS channel
                // (playerctl position, browser-process side); prevention is the real fix.
                running: false
                // Lifecycle breadcrumbs for the (parked) watchdog; only fire if it
                // is ever un-parked via the MPRIS-channel redesign.
                function wdLog(tag) {
                    ytStallLogProc._line = JSON.stringify(
                        { at: Qt.formatDateTime(new Date(), "yyyy-MM-dd hh:mm:ss"),
                          wd: tag, tab: win.tab, vis: win.visible })
                    ytStallLogProc.running = false
                    ytStallLogProc.running = true
                }
                onTriggered: {
                    const t0 = win.webTabs[win.activeWebTab]
                    const v = win.activeView ?? (t0 ? win._views[t0._id] : null)
                    if (!v) {
                        win._wdLastT = -1; win._wdTicks = 0; win._wdOut = 0
                        win._wdNoView++
                        if (win._wdNoView === 5) mediaStallWatchdog.wdLog("no-activeView")
                        return
                    }
                    win._wdNoView = 0
                    if (win._wdGiveUp) return
                    if (v.loading || Date.now() - win._wdReloadAt < 60000) {
                        win._wdOut = 0; win._wdTicks = 0; win._wdLastT = -1
                        return
                    }
                    // Unanswered probe ladder: a hung renderer never resolves the
                    // runJavaScript promise (its main thread is stuck), so silence
                    // itself is the stall signal. 3 silent ticks (~12s) -> reload.
                    win._wdOut++
                    if (win._wdOut >= 3) {
                        win._wdOut = 0; win._wdTicks = 0; win._wdLastT = -1
                        if (win._wdReloads >= 3) {
                            win._wdGiveUp = true
                            mediaStallWatchdog.wdLog("giveup-unresponsive")
                            return
                        }
                        win._wdReloads++; win._wdReloadAt = Date.now()
                        ytStallLogProc._line = JSON.stringify(
                            { at: Qt.formatDateTime(new Date(), "yyyy-MM-dd hh:mm:ss"),
                              hang: "renderer-unresponsive",
                              url: String(v.url).slice(0, 120) })
                        ytStallLogProc.running = false
                        ytStallLogProc.running = true
                        v.reload()
                        return
                    }
                    v.runJavaScript("(function(){var e=document.querySelector('video');"
                        + "if(!e)return null;"
                        + "var pl=document.getElementById('movie_player');"
                        + "var b=0;try{for(var i=0;i<e.buffered.length;i++)"
                        + "if(e.buffered.end(i)>e.currentTime)b=e.buffered.end(i)-e.currentTime;"
                        + "}catch(x){}"
                        + "return JSON.stringify({p:!!e.paused,t:+e.currentTime||0,"
                        + "rs:e.readyState,ns:e.networkState,"
                        + "er:e.error?e.error.code:0,buf:+b.toFixed(1),"
                        + "ad:!!pl&&pl.classList.contains('ad-showing'),"
                        + "sp:!!document.querySelector('.ytp-spinner.is-visible')})})()")
                        .then(function (s) {
                            win._wdOut = 0; win._wdReloads = 0; win._wdGiveUp = false
                            if (!s) { win._wdLastT = -1; win._wdTicks = 0; return }
                            let o; try { o = JSON.parse(s) } catch (e) { return }
                            // Time moved (healthy play, seek, new video) -> re-baseline.
                            // User-paused AND buffer still ahead (>=1.5s) -> likewise.
                            // A quiet stall pauses with the buffer DRY, an ad-hang shows
                            // the spinner/ad class -- both must escalate, not reset.
                            if (Math.abs(o.t - win._wdLastT) > 0.2
                                || (o.p && !o.sp && !o.ad && o.buf >= 1.5)) {
                                win._wdLastT = o.t; win._wdTicks = 0; return
                            }
                            win._wdTicks++
                            if (win._wdTicks === 2)
                                v.runJavaScript("(function(){var e=document.querySelector('video');"
                                    + "if(e&&!e.paused){var pr=e.play();if(pr&&pr.catch)pr.catch(function(){})}})()")
                                    .catch(function () {})
                            // One diagnostic line per stall: buffer depth + readyState +
                            // networkState + error code tell dry-network stalls apart from
                            // decoder/MSE stalls. Devtools cannot attach; this can.
                            if (win._wdTicks === 3) {
                                ytStallLogProc._line = JSON.stringify(
                                    { at: Qt.formatDateTime(new Date(), "yyyy-MM-dd hh:mm:ss"),
                                      url: String(v.url).slice(0, 120), v: o })
                                ytStallLogProc.running = false
                                ytStallLogProc.running = true
                            }
                            if (win._wdTicks >= 6) {   // ~24s frozen (ad-hang or stall)
                                win._wdTicks = 0; win._wdLastT = -1
                                win._wdReloads++; win._wdReloadAt = Date.now()
                                v.reload()
                            }
                        })
                        .catch(function () {})
                }
            }

            function webNavigateActive(url) {
                const u = String(url ?? win.searxBase)
                const t = win._activeTabObj()
                if (t) t.url = u
                const v = t ? win._views[t._id] : win.activeView
                if (v) v.url = u
                else win.syncWebSurface()
            }

            // Persist the active tab's live url/title into the model (views
            // already report changes live via _onViewUrl/_onViewTitle; this is
            // just belt-and-braces before a switch/hide).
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
                // activate===false keeps the current tab focused (context-menu
                // "Open link in new tab" backgrounds the new tab like a browser).
                if (activate !== false) win.activeWebTab = at
                win._webTouch()
                win._ensureView(tab)
                win._syncViewVisibility()
                // Same reason as webOpenNewWindow: past the strip's right edge a
                // freshly opened tab is active but unseen, so it looks like the
                // click did nothing.
                if (activate !== false) {
                    win._scrollTabIntoView(at)
                    Qt.callLater(function () {
                        win._scrollTabIntoView(at)
                        if (win.activeView) win.activeView.forceActiveFocus()
                    })
                }
                win.webSaveTabsState()
            }
            // Intercept window.open / OAuth popups (e.g. Google/GitHub sign-in):
            // create a new tab view and hand it to request.openIn(v) so Chromium
            // keeps window.opener intact and redirects/postMessage back to the
            // opener tab on completion.
            //
            // The order matters and was the bug: openIn() on a still-hidden view
            // attaches the popup page to a render widget that never paints, so
            // the tab appeared in the strip while the visible page stayed on the
            // opener. Showing the view BEFORE openIn keeps both the content and
            // window.opener (verified offscreen against a local server: title,
            // body and `typeof window.opener === "object"` all correct, while the
            // hidden-first order left the page blank). Delaying openIn past the
            // signal instead drops the navigation entirely.
            //
            // Chromium also tells us WHERE the site wanted the content to open.
            // A middle/ctrl-click is InNewBackgroundTab and, like every browser,
            // must not steal the view the user is looking at; everything else
            // (target=_blank, window.open, dialogs) is a foreground request and
            // is switched to, scrolled into view and focused so the new content
            // is actually where the user ends up.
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
                    // openIn settles asynchronously; re-assert on the next turn so
                    // a late Chromium side cannot leave the old view on screen,
                    // and give the new page the keyboard with it.
                    Qt.callLater(function () {
                        win._syncViewVisibility()
                        win._scrollTabIntoView(at)
                        if (win.activeView) win.activeView.forceActiveFocus()
                    })
                }
                win.webSaveTabsState()
                if (win.webNewTabTrace) win._traceNewTab(request.destination, bg, u, at, openerId)
            }
            // Opt-in trace for the new-tab path (see _traceNewTab).
            property bool webNewTabTrace: false
            function _traceNewTab(dest, bg, u, idx, opener) {
                newTabTraceProc._line = "dest=" + dest + " bg=" + bg
                    + " idx=" + idx + " active=" + win.activeWebTab
                    + " opener=" + opener + " tabs=" + win.webTabs.length
                    + " url=" + String(u).slice(0, 140) + " t=" + Date.now()
                newTabTraceProc.running = false
                newTabTraceProc.running = true
            }
            Process {
                id: newTabTraceProc
                property string _line: ""
                command: ["bash", "-c",
                    "mkdir -p \"$HOME/.local/share/hyprcandy\" && printf '%s\\n' \"$1\" >> \"$HOME/.local/share/hyprcandy/newtab-trace.log\"",
                    "sh", _line]
            }
            // ── Tab strip scrolling ────────────────────────────────
            // The overflow bar is the ONLY pointer route that pans the strip: no
            // wheel handler and no click-drag panning (tabFlick.interactive is off).
            // A wheel route over the header used to exist and was removed: the band
            // spans the whole collapsed/expanded chrome, so it swallowed wheel
            // intended for the page and fought the hover/collapse behaviour. The bar
            // appears exactly when the tabs hit their floor and the row overflows.
            // Keep a tab inside the viewport. With the Chrome-style shrinking
            // strip, tab #25 past the window edge is real but off-screen, so
            // activating it looked like nothing had happened at all.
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
                    if (win.webTabs[i]._id === id) {
                        win.webCloseTab(i)
                        return
                    }
                }
            }
            // Ctrl+W closes the focused tab. Added with the shrinking tab strip:
            // a narrow tab drops its close glyph, so the keyboard stays a way out
            // (and it is the natural companion of Ctrl+N).
            function webCloseActiveTab() {
                if (win.tab !== "websearch") return
                if (win.activeWebTab < 0 || win.activeWebTab >= win.webTabs.length) return
                win.webCloseTab(win.activeWebTab)
            }
            function webCloseTab(i) {
                // Destroy ONLY this tab's view; surviving tabs keep theirs.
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
                // No-op for a clicked (already visible) tab; needed whenever a tab
                // is activated programmatically from off the right edge.
                win._scrollTabIntoView(i)
                win.webSaveTabsState()
            }
            // Drag-to-reorder: move a tab slot; views are untouched (keyed by id).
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
            // Ensure the active tab has a materialised view (defaulting a blank
            // tab to SearXNG home, 2b) and re-pin the chrome handle. Called on
            // tab switch / page show / restore. Never re-navigates a live view.
            function syncWebSurface() {
                const t = win._activeTabObj()
                if (!t) return
                if (!t.url || t.url === "about:blank") t.url = win.searxBase
                win._ensureView(t)
                win._syncViewVisibility()
            }

            // ── Web tab persistence across launcher hide/show ───────────
            // The launcher window is a transient Loader, so hiding it destroys the
            // view; the open-tab MODEL is persisted to disk and restored on the next
            // show so the tab strip survives dock hide/re-show and tab round-trips.
            readonly property string webTabsStatePath: Config.home
                + "/.local/share/hyprcandy/websearch-tabs-state.json"

            // Ephemeral radio queues (list=RD...) die with the session: restoring
            // watch?v=X&list=RDx&start_radio=1 makes YouTube answer a playability
            // ERROR ("Something went wrong", raw $BEGIN_LINK tokens) because the
            // auto-generated queue no longer exists server-side -- while the same
            // track from history (plain watch URL) loads fine. Strip the dead
            // queue params at restore; real playlists (PL/OL...) are kept.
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
                    } catch (e) { /* corrupt/absent: keep the default single tab */ }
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

            // ── Clear-credentials menu data ──────────────────────────────
            // This Qt build exposes NO cookieStore/deleteAllCookies API to QML
            // (verified against QtWebEngine/plugins.qmltypes: only the
            // persistentCookiesPolicy enum + persistentStoragePath exist), so
            // the list of sites holding stored credentials is read straight from
            // the profile's on-disk Chromium cookie DB (column host_key), opened
            // read-only so it is safe while the browser process holds it open.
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
            // Clearing has no QML API either, so it is done with a DELETE on the
            // cookie DB (host_key-scoped or all). Chromium caches cookies in the
            // running profile, so removal takes full effect when the web tab /
            // profile is next recycled (websearch OFF-ON toggle or relaunch).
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

            // Enforcement-page auto-recovery: clears YouTube's HttpOnly session
            // cookies from the on-disk Chromium profile DB, purges the HTTP cache,
            // then destroys and recreates the view so Chromium re-reads the cookie
            // store from disk (the in-memory jar ignores external DB writes).
            // Called from adblock.js via a console signal when the "Ad blockers
            // violate ToS" page is detected.
            property int _fabRecoveryPending: -1
            property var _fabRecoveryTimer: null
            function _clearYouTubeCookiesAndReload(tabId) {
                if (win._fabRecoveryPending >= 0) return // already in progress
                win._fabRecoveryPending = tabId
                webCredClearProc._host = ".youtube.com"
                webCredClearProc.running = false
                webCredClearProc.running = true
                if (win.webProfile) {
                    win.webProfile.clearHttpCache()
                    // Nuke the in-memory cookie jar by flipping the persistent
                    // policy off-then-on. Chromium drops its cookie cache when
                    // the policy switches to NoPersistentCookies, so the next
                    // view we build starts with a clean cookie context.
                    win.webProfile.persistentCookiesPolicy =
                        WebEngineProfile.NoPersistentCookies
                }
                // Destroy the affected view IMMEDIATELY so Chromium releases the
                // renderer + its cached cookie jar for this origin. Then wait a
                // short beat for the sqlite write to land and the policy toggle
                // to propagate, then recreate the view (which navigates to
                // `tab.url` again). Cache-bust with a timestamp param so
                // Chromium's disk cache can't serve the flagged enforcement HTML.
                win._destroyView(tabId)
                if (win._fabRecoveryTimer) win._fabRecoveryTimer.stop()
                win._fabRecoveryTimer = Qt.createQmlObject('
                    import QtQuick; import QtQml; Timer {}', win)
                win._fabRecoveryTimer.interval = 700
                win._fabRecoveryTimer.singleShot = true
                win._fabRecoveryTimer.triggered.connect(function () {
                    if (win.webProfile) {
                        win.webProfile.persistentCookiesPolicy =
                            WebEngineProfile.ForcePersistentCookies
                    }
                    var t = win._tabById(tabId)
                    if (t) {
                        // Strip any previous cache-buster, then append a fresh
                        // timestamp so the next navigation is guaranteed cold.
                        var u = String(t.url || "")
                        u = u.replace(/[?&]_hcR=\d+/g, "")
                        if (u && u.indexOf("youtube.com") > -1) {
                            u += (u.indexOf("?") > -1 ? "&" : "?") +
                                 "_hcR=" + Date.now()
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
                onTriggered: win.checkAgentHealth(function(ok) {
                    if (ok) {
                        agentHealthRetry.stop()
                        win.agentStarting = false
                        win.agentMissing = false
                        win.agentReady = true
                    } else if (agentHealthRetry.attempts >= 20) {
                        agentHealthRetry.stop()
                        win.agentStarting = false
                        win.agentMissing = true
                    } else {
                        agentHealthRetry.attempts++
                    }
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
                win.checkAgentHealth(function(ok) {
                    if (ok) { win.agentMissing = false; win.agentReady = true; return }
                    if (win.agentStarting) return
                    win.agentStarting = true
                    win.agentMissing = false
                    agentServerProc.running = false
                    agentServerProc.running = true
                    agentHealthRetry.attempts = 0
                    agentHealthRetry.restart()
                })
            }

            // ── Workspace startup policy + Python runtime (GJS parity) ────
            // Mirrors app-launcher.js: a persisted ON/OFF policy decides whether
            // the agent workspace (loopback server + uvicorn runtime) is warmed
            // when a launcher session starts. Default ON so a fresh install
            // autostarts the workspace; toggling OFF persists {"enabled":false}
            // and the next session boots dormant (view hidden, runtime not spawned).
            readonly property string wsStatePath: Config.home
                + "/.local/share/hyprcandy/workspace-startup-state.json"
            readonly property string wsStateDir: Config.home + "/.local/share/hyprcandy"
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
                    // Same resolved-gate as the web policy (3a).
                    if (win.wsEnabled && win.visible && win._wsResolved) win.ensureRuntimeBackend()
                }
                onLoadFailed: {
                    // Default ON, same as the web policy fallback: no readable state
                    // file is "no stored preference", not an explicit OFF (a persisted
                    // {"enabled":false} comes through onLoaded). ensureRuntimeBackend is
                    // cheap to repeat and the show path re-checks anyway.
                    win.wsEnabled = true
                    win._wsResolved = true
                    if (win.visible) win.ensureRuntimeBackend()
                }
                Component.onCompleted: reload()
            }

            // writeWorkspaceStartupState parity: makedirs + write the JSON via
            // argv so there is no bash/JSON quoting hazard (same idiom as the
            // launcher.state / bar-state writers).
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
                    // NOTE: FileView.exists is undefined in this Quickshell build,
                    // so it must NOT gate the read (that silently forced wsEnabled
                    // always-ON and made the agent tab autostart despite a persisted
                    // OFF). text() is the content (empty when unreadable) and
                    // onLoaded only fires on a successful load -- same as the web
                    // state readers above.
                    const t = wsStateFile.text()
                    if (!t) return true
                    const o = JSON.parse(t)
                    return (o && typeof o.enabled === "boolean") ? o.enabled : true
                } catch (e) { return true }
            }

            // ── Python uvicorn runtime (_agentStartPythonRuntime parity) ──
            // start.sh makes its venv, kills stale instances and daemonizes
            // uvicorn on :17900. Health-check first so a warm runtime is not
            // restarted; llama-server is never started here (still an explicit
            // Model Manager action, exactly as GJS now behaves).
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

            Process {
                id: runtimeSpawnProc
                command: ["bash", win.runtimeDir + "/start.sh"]
            }

            function ensureRuntimeBackend() {
                // Guard against overlapping health-check / spawn calls only;
                // never latch forever so a killed or crashed uvicorn revives
                // cleanly on the next launcher/agent show.
                if (runtimeHealthProc.running || runtimeSpawnProc.running) return
                win.runtimeStarted = true
                runtimeHealthProc._cb = function(ok) {
                    if (ok) return
                    runtimeSpawnProc.running = false
                    runtimeSpawnProc.running = true
                }
                runtimeHealthProc.running = false
                runtimeHealthProc.running = true
            }

            // ON branch of the toggle: reveal the workspace, warm the runtime and
            // surface the agent tab (GJS _agentRevealWorkspace + _agentToggleWorkspace).
            // Deliberately does NOT touch the SearXNG container: it is session-scoped
            // (searxPerpetual), so it is already up wherever the bar has a link and the
            // image, and the workspace's web preview is for loading domains and sites
            // directly, so it needs no metasearch engine up behind it either way.
            function agentRevealWorkspace() {
                win.agentReady = false
                win.agentStarting = false
                win.agentMissing = false
                win.agentEnsureUp()
                win.ensureRuntimeBackend()
                win.switchTab("agent")
            }

            // The circular workspace toggle handler: flip + persist the policy, then
            // reveal (ON) or hide-and-return-to-launcher (OFF). The OFF branch clears
            // the SHARED profile's HTTP cache (the agent view runs on win.webProfile)
            // but leaves the SearXNG container alone — it belongs to the bar session
            // (searxPerpetual), so switching the workspace off can never pull the
            // search engine out from under live websearch tabs.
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
                    win.switchTab("launcher")
                }
            }

            // Only reap genuinely orphaned QtWebEngineProcess helpers (PPID 1).
            // Never kill live zygotes under a running launcher-shell.qml — Chromium
            // cannot respawn dead zygotes inside the same Qt process, which breaks
            // both websearch and workspace tabs until the launcher restarts.
            // Destroying the WebEngineViews (web OFF / agent OFF) already releases
            // the page renderer heaps safely.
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
                if (!win.webEnabled && !win.wsEnabled && win.webProfile !== null) {
                    qtWebTeardownTimer.restart()
                }
            }

            // ── Idle launcher reclaim (opt-in experimental) ─────────────────
            // Once websearch/agent have been used, Chromium keeps its
            // browser/zygote/network/GPU helpers resident for the launcher's
            // lifetime — _destroyAllViews() frees the renderer heaps but NOT
            // that floor, and neither jemalloc's MALLOC_CONF nor PartitionAlloc
            // has a runtime knob that reclaims it. The only true zero is to end
            // the launcher process; HCCLauncherState.open() already respawns a
            // dead one via `qs -n`, so the next toggle pays the ~6-8s boot once.
            // Gated behind HC_LAUNCHER_RECLAIM so it stays dormant unless
            // explicitly enabled for a memory test (never interrupts normal
            // use). Reclaim fires only while ALL of:
            //   * websearch OFF AND workspace OFF, AND
            //   * Chromium actually booted this session (webProfile !== null), AND
            //   * the launcher hidden continuously for _reclaimMs.
            // Showing the launcher or switching either feature back ON resets
            // the countdown, and the eligibility is re-checked at fire time so a
            // fast reopen can never be cut off.
            // Enable: hl.env("HC_LAUNCHER_RECLAIM","1") in ~/.config/hypr/hyprviz
            // lua (inherited by the detached launcher). Optionally tune the idle
            // window with hl.env("HC_LAUNCHER_RECLAIM_MS","600000").
            readonly property bool _reclaimEnabled:
                (Quickshell.env("HC_LAUNCHER_RECLAIM") || "") !== ""
            readonly property int _reclaimMs:
                parseInt(Quickshell.env("HC_LAUNCHER_RECLAIM_MS") || "600000", 10) || 600000
            property real _reclaimIdleSince: 0
            function _reclaimEligible() {
                return win.webProfile !== null && !win.webEnabled
                       && !win.wsEnabled && !HCCLauncherState.visible
            }
            // 15s watchdog; only the screen instance whose webProfile actually
            // booted Chromium ever becomes eligible, so this stays inert on a
            // launcher that never touched a web/agent tab.
            Timer {
                interval: 15000
                repeat: true
                running: win._reclaimEnabled
                onTriggered: {
                    if (!win._reclaimEligible()) { win._reclaimIdleSince = 0; return }
                    const now = Date.now()
                    if (win._reclaimIdleSince === 0) { win._reclaimIdleSince = now; return }
                    if (now - win._reclaimIdleSince >= win._reclaimMs) win._reclaimIdleLauncher()
                }
            }
            function _reclaimIdleLauncher() {
                if (!win._reclaimEligible()) return
                win._destroyAllViews()
                // Qt.quit() runs QtWebEngine's clean shutdown (terminates its
                // child helpers, flushes the persistent cookie DB). The next
                // HCCLauncherState.open() boots a fresh launcher on demand.
                Qt.callLater(function () { Qt.quit() })
            }

            // ── App model ─────────────────────────────────────────────────
            // records: { name, icon, cls, desktopId, exec, entry? }
            property var allApps: []
            property var steamApps: []
            property int _entriesEpoch: 0
            property var _pixmapIcons: ({})

            readonly property var filteredApps: {
                win._entriesEpoch; win.pinnedEpoch
                const qs = win.q
                const favs = GroupsState.favorites
                const out = []
                for (const a of win.allApps) {
                    if (qs !== "" && !String(a.name).toLowerCase().includes(qs)) continue
                    // Favorites live in their own section, so drop them from the
                    // main grid — except while searching (they must appear in the
                    // relevant results) or in selection mode (the grid is then the
                    // single place to pick from, so favorites stay selectable).
                    if (!qs && !win.selectMode && favs.includes(a.cls)) continue
                    out.push(a)
                }
                return out
            }
            readonly property var favoriteApps: {
                win._entriesEpoch
                const out = []
                for (const a of win.allApps)
                    if (GroupsState.favorites.includes(a.cls)) out.push(a)
                return out
            }

            function rebuildApps() {
                const out = [], seen = []
                const m = DesktopEntries.applications
                const vals = (m && m.values) ? m.values : []
                for (const e of vals) {
                    if (!e || !e.name || e.name === "") continue
                    const id = String(e.id || "")
                    if (id === "" || seen.includes(id)) continue
                    const exec = String(e.execString || "")
                    if (exec === "") continue
                    seen.push(id)
                    out.push({
                        "name": e.name, "icon": e.icon || "application-x-executable",
                        "cls": id.replace(/\.desktop$/, ""), "desktopId": id.replace(/\.desktop$/, ""),
                        "exec": exec, "entry": e,
                    })
                }
                for (const s of win.steamApps) {
                    if (seen.includes(s.desktopId + ".desktop")) continue
                    seen.push(s.desktopId + ".desktop")
                    out.push(s)
                }
                out.sort((a, b) => String(a.name).localeCompare(String(b.name)))
                win.allApps = out
                win._entriesEpoch++
            }

            // Steam game shortcuts live on ~/Desktop (GJS scan parity).
            Process {
                id: steamScan
                running: true
                command: ["python3", "-c",
                    "import os,glob,json,re\n" +
                    "out=[]\n" +
                    "d=os.path.expanduser('~/Desktop')\n" +
                    "for f in glob.glob(d+'/*.desktop'):\n" +
                    "    try: txt=open(f,encoding='utf-8',errors='ignore').read()\n" +
                    "    except: continue\n" +
                    "    if not re.search(r'^Type=Application$',txt,re.M): continue\n" +
                    "    m=re.search(r'^Exec=(.*)$',txt,re.M)\n" +
                    "    if not m or 'steam://rungameid' not in m.group(1): continue\n" +
                    "    did=os.path.basename(f)[:-8]\n" +
                    "    nm=re.search(r'^Name=(.*)$',txt,re.M); ic=re.search(r'^Icon=(.*)$',txt,re.M)\n" +
                    "    out.append({'name':nm.group(1) if nm else did,'icon':(ic.group(1) if ic else 'steam'),\n" +
                    "        'cls':did,'desktopId':did,'exec':m.group(1)})\n" +
                    "print(json.dumps(out))"]
                stdout: StdioCollector {
                    onStreamFinished: {
                        try { win.steamApps = JSON.parse(text) } catch (_) { win.steamApps = [] }
                        win.rebuildApps()
                    }
                }
            }

            // /usr/share/pixmaps fallback map (DockWindow parity).
            Process {
                id: pixmapScan
                running: true
                command: ["bash", "-c",
                    'for d in "$HOME/.local/share/pixmaps" /usr/share/pixmaps; do ' +
                    '[ -d "$d" ] || continue; ' +
                    'find "$d" -maxdepth 1 -type f \\( -iname "*.png" -o -iname "*.svg" ' +
                    '-o -iname "*.xpm" -o -iname "*.ico" \\); done']
                property var _lines: []
                stdout: SplitParser {
                    splitMarker: "\n"
                    onRead: function(l) { pixmapScan._lines.push(l.trim()) }
                }
                onExited: {
                    const map = {}
                    for (const l of _lines) {
                        const m = l.match(/\/([^/]+)\.(png|svg|xpm|ico)$/i)
                        if (m && !(m[1].toLowerCase() in map)) map[m[1].toLowerCase()] = l
                    }
                    _lines = []
                    win._pixmapIcons = map
                    running = false
                }
            }

            function iconSource(rec) {
                // Subscribe to live icon-theme changes so app/favorite icons
                // refresh in place without tearing down LauncherWindow or its
                // persistent WebEngineView.
                const _iconEpoch = IconThemeState.epoch
                const _iconRev = IconThemeState.revision
                if (_iconEpoch > 0) {
                    const tp = IconThemeState.iconPath(rec.icon)
                    if (tp) return tp
                }
                // check=true overload (dock parity): returns the resolved path only
                // when it maps to a real theme icon / existing file. The previous
                // fallback-string form handed broken absolute Icon= paths (HP Scan's
                // missing Humanity printer.svg) straight to the Image, which painted
                // Quickshell's own "no icon" placeholder while reporting Ready — so
                // our ghost never appeared. check=true collapses those to "".
                const p = Quickshell.iconPath(rec.icon, true)
                if (p && p !== "") return p
                const px = win._pixmapIcons[String(rec.cls).toLowerCase()]
                if (px) return px
                return ""   // unresolved → ghost glyph overlay (dock parity)
            }

            // ── Icons tab: lazy glyphData.json load + filter + copy ──────
            Process {
                id: glyphProc
                command: ["cat", Quickshell.env("HOME")
                                    + "/.config/quickshell/bar/glyphData.json"]
                stdout: StdioCollector {
                    onStreamFinished: {
                        try {
                            const d = JSON.parse(text)
                            win.emojiAll = d.EMOJI_ALL
                            win.emojiGroups = d.EMOJI_GROUPS
                            win.nerdCats = d.NERD_CATS
                            win.glyphReady = true
                        } catch (_) { win.glyphReady = false }
                        glyphProc.running = false
                    }
                }
            }
            function ensureGlyphData() {
                glyphIdleRelease.stop()
                if (!win.glyphReady && !glyphProc.running) glyphProc.running = true
            }
            // Drop the parsed 1.2 MB glyphData.json (~8-15 MB V4 heap) after the
            // Icons tab has been unused for 60s; reloads transparently on re-entry.
            Timer {
                id: glyphIdleRelease
                interval: 60000
                repeat: false
                onTriggered: {
                    if (win.visible && win.tab === "emoji") return
                    if (!win.glyphReady) return
                    win.emojiAll = []
                    win.emojiGroups = []
                    win.nerdCats = []
                    win.glyphReady = false
                    if (typeof gc === "function") gc()
                }
            }

            // GJS _filterEmoji parity: query searches every group/category,
            // no query shows the active category only.
            readonly property var iconCells: {
                if (!win.glyphReady) return []
                const out = []
                if (win.iconMode === "nerd") {
                    if (win.q !== "") {
                        for (const cat of win.nerdCats) {
                            const cm = String(cat.name).toLowerCase().includes(win.q)
                                    || String(cat.prefix ?? "").includes(win.q)
                            for (const g of cat.glyphs) {
                                if (cm || String(g.s ?? g.n.toLowerCase()).includes(win.q))
                                    out.push(g)
                            }
                        }
                    } else {
                        const c = win.nerdCats[win.nerdCat]
                        if (c) out.push(...c.glyphs)
                    }
                } else {
                    for (const e of win.emojiAll) {
                        if (win.q !== "") {
                            if (String(e.n).toLowerCase().includes(win.q)) out.push(e)
                        } else if (e.g === win.emojiGroup) out.push(e)
                    }
                }
                return out
            }

            Process {
                id: copyProc
                property string _arg: ""
                command: ["wl-copy", "--", copyProc._arg]
            }
            Timer {
                id: copiedTimer
                interval: 1800
                repeat: false
                onTriggered: win.copiedChar = ""
            }
            function copyGlyph(c) {
                copyProc._arg = String(c)
                copyProc.running = false
                copyProc.running = true
                win.copiedChar = String(c)
                copiedTimer.restart()
            }

            Timer {
                id: clipCopiedTimer
                interval: 1800
                repeat: false
                onTriggered: win.clipCopied = false
            }
            // Flash the "Copied clipboard item" pill after a restore (click or Enter).
            function noteClipCopied() {
                win.clipCopied = true
                clipCopiedTimer.restart()
            }

            // ── Web-Search tab: SearXNG JSON (curl) + docker lifecycle ────
            readonly property string searxBase: "http://127.0.0.1:8080"
            // True only while the active websearch tab is showing the SearXNG
            // origin (home page or a search results page). Gates the header
            // preferences button: it is meaningless on third-party sites.
            readonly property bool webOnSearx: (win.webRev, win.tab === "websearch"
                && !!(win.activeView) && String(win.activeView.url || "").indexOf(win.searxBase) === 0)

            Timer {
                id: webDebounce
                interval: 400
                repeat: false
                onTriggered: win.webSearch(win.query)
            }

            // Search GET → parse result list.
            Process {
                id: searchProc
                property string _url: ""
                command: ["curl", "-s", "--max-time", "8", searchProc._url]
                stdout: StdioCollector {
                    onStreamFinished: {
                        searchProc.running = false
                        if (win.tab !== "websearch" || win.webLastQuery === "") return
                        let d = null
                        try { d = JSON.parse(text) } catch (_) { d = null }
                        if (d === null) {
                            win.webStatus = "offline"
                            win.webStatusTitle = "SearXNG offline"
                            win.webStatusBody = "Could not connect to SearXNG on 127.0.0.1:8080.\nPlease ensure SearXNG service is running."
                            return
                        }
                        const raw = (d.results ?? []).slice(0, 30)
                        const clean = []
                        for (const r of raw) {
                            clean.push({
                                title: win._searxClean(r.title),
                                url: String(r.url ?? ""),
                                content: win._searxClean(r.content),
                            })
                        }
                        win.webResults = clean
                        if (win.webResults.length === 0) {
                            win.webStatus = "noresults"
                            win.webStatusTitle = "No results"
                            win.webStatusBody = "Nothing found for \u201C" + win.webLastQuery + "\u201D"
                        } else {
                            win.webStatus = "ready"
                        }
                    }
                }
            }

            // Health ping (HTTP code only) → invokes _cb(ok).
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

            // docker start (the explicit user kick: the Start SearXNG card, or a
            // health check that found nothing) via a port-local copy of the SearXNG
            // control script (bar/scripts/hyprcandy-docker.sh). Invoked DIRECTLY
            // (shebang + exec bit), NOT via a `bash` wrapper, so the script's
            // `sudo -n "$0" "$@"` self-elevation resolves $0 to this exact path
            // — which is the path the NOPASSWD rule in
            // /etc/sudoers.d/hyprcandy-background must allow. Running as root
            // lets ensure_storage_driver_ready() fix the CachyOS/BTRFS
            // overlay-on-overlay mount, without which `docker run` fails.
            Process {
                id: dockerProc
                property string _action: "start"
                command: [Config.barDir + "/scripts/hyprcandy-docker.sh",
                          dockerProc._action]
                onExited: {
                    if (dockerProc._action === "start") {
                        healthRetry.attempts = 0
                        healthRetry.restart()
                    }
                    dockerProc.running = false
                }
            }

            // ── Perpetual SearXNG (bar-session scope) ──────────────────────────────
            // `autostart` is the same idempotent bring-up as `start` minus the
            // registry pull: it only uses what the install already has (the
            // prepackaged image tar or an image pulled earlier by the card). This is
            // the only place the container is started for the session — the
            // websearch tab's ON/OFF toggle no longer starts or stops it. Same
            // direct-invocation rule as dockerProc above, so the script's
            // `sudo -n "$0" "$@"` resolves to the sudoers-permitted path.
            Process {
                id: searxAutoProc
                command: [Config.barDir + "/scripts/hyprcandy-docker.sh", "autostart"]
                stdout: StdioCollector {
                    onStreamFinished: {
                        const out = text.trim()
                        if (out === "running" || out === "already_running") {
                            win._searxAutoDone = true
                            // Only chase health when the tab can actually show the
                            // result. At bar start the container merely has to exist;
                            // the tab's own webEnsureUp() re-checks on entry.
                            if (win.tab === "websearch") {
                                healthRetry.attempts = 0
                                healthRetry.restart()
                            }
                        } else if (out === "no_image") {
                            // SearXNG is simply not installed here — stop asking for
                            // the rest of the session. The interactive Start SearXNG
                            // card still pulls it on demand.
                            win._searxAutoDone = true
                        }
                    }
                }
                onExited: searxAutoProc.running = false
            }

            // Boot kicker: gated strictly on webEnabled && _webResolved so a
            // persisted-OFF websearch tab NEVER spins up dockerd/containerd.
            Timer {
                id: searxPerpetual
                interval: 3000
                repeat: true
                running: win.webEnabled && win._webResolved && !win._searxAutoDone
                property int tries: 0
                onTriggered: {
                    if (!win.webEnabled || win._searxAutoDone || ++tries > 40) {
                        stop()
                        return
                    }
                    win.searxAutoStart()
                }
            }

            // One kick for the session-scoped container, gated only on the link: a
            // SearXNG with no upstream is useless and the live ISO boots offline. The
            // image gate and the single-instance guarantee live in the script (fixed
            // container name, `already_running` short-circuit), so repeated kicks are
            // cheap and can never race a second `docker run` on 127.0.0.1:8080.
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
                    win.checkSearxHealth(function(ok) {
                        if (ok) {
                            healthRetry.stop()
                            win.searxDockerStarting = false
                            win.searxDockerAutoStarted = true
                            win.searxDown = false
                            // SearXNG came up after a docker start: recover an ACTIVE
                            // tab that errored/stalled or reload when freshly toggled ON.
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
                            // Background truth only — never paints the overlay over
                            // a working page (2c); the view's own load error does.
                            win.searxDown = true
                        } else {
                            healthRetry.attempts++
                        }
                    })
                }
            }

            function checkSearxHealth(cb) {
                healthProc._cb = cb
                healthProc.running = false
                healthProc.running = true
            }

            function webSearch(q) {
                q = String(q ?? "").trim()
                if (q === "") { win.webResults = []; win.webStatus = "idle"; win.webStatusTitle = ""; win.webStatusBody = ""; return }
                win.webLastQuery = q
                win.webStatus = "loading"
                win.webStatusTitle = "Searching\u2026"
                win.webStatusBody = q
                searchProc._url = win.searxBase + "/search?q="
                                  + encodeURIComponent(q) + "&format=json"
                searchProc.running = false
                searchProc.running = true
            }

            function searxStartDocker() {
                win.webLastQuery = ""
                if (win.searxDockerStarting) return
                win.searxDockerStarting = true
                win.webStatus = "loading"
                win.webStatusTitle = "Starting SearXNG\u2026"
                win.webStatusBody = ""
                dockerProc._action = "start"
                dockerProc.running = false
                dockerProc.running = true
            }

            function webOpenExternal(url) {
                if (url) Quickshell.execDetached(["xdg-open", String(url)])
            }

            // Ensure the SearXNG service is up for the embedded webview: if it is
            // already healthy, clear any stale overlay (reloading the page if we had
            // errored out); otherwise kick off the docker start when network is up.
            function webEnsureUp() {
                win._ensureWebProfile()
                win._syncProxy(true)
                win.checkSearxHealth(function(ok) {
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

            Connections {
                target: NetworkState
                function onNetTypeChanged() {
                    if (NetworkState.netType !== "offline" && win.webEnabled) {
                        win.searxAutoStart()
                        if (win.searxDown) win.webEnsureUp()
                    }
                }
            }

            // Toggle a search-result URL in the shared bookmarks store.
            function webToggleBookmark(url, title) {
                WebBookmarksState.toggle(String(url ?? ""), String(title ?? ""))
            }

            // Offline fallback: open the SearXNG web UI (not JSON) externally.
            function searxOpenQueryExternal() {
                const q = String(win.webLastQuery || win.query || "").trim()
                const url = q !== ""
                    ? win.searxBase + "/search?q=" + encodeURIComponent(q)
                    : win.searxBase
                win.webOpenExternal(url)
            }

            // Strip SearXNG result HTML (highlight <b>/<mark> tags) + decode
            // the handful of entities that show up in titles / snippets.
            function _searxClean(s) {
                s = String(s ?? "")
                s = s.replace(/<[^>]*>/g, "")
                s = s.replace(/&amp;/g, "&").replace(/&lt;/g, "<")
                      .replace(/&gt;/g, ">").replace(/&quot;/g, "\"")
                      .replace(/&#39;/g, "'").replace(/&nbsp;/g, " ")
                return s.replace(/\s+/g, " ").trim()
            }

            // ── Running windows (dock helpers, same contract) ─────────────
            readonly property int toplevelCount: Hyprland.toplevels ? Hyprland.toplevels.values.length : 0
            property int _classEpoch: 0

            function _normClass(c) { return String(c || "").toLowerCase() }
            function _toplevelClass(tl) {
                const o = (tl && tl.lastIpcObject) || {}
                return String(o.class || o.initialClass || "")
            }
            function _allToplevels() {
                const m = Hyprland.toplevels
                return (m && m.values) ? m.values : []
            }
            function clientsFor(appClass) {
                win._classEpoch
                const target = win._normClass(appClass)
                const out = []
                if (!target) return out
                for (const tl of win._allToplevels()) {
                    if (!tl) continue
                    const o = tl.lastIpcObject || {}
                    if (win._normClass(win._toplevelClass(tl)) === target
                        || win._normClass(o.initialClass) === target) out.push(tl)
                }
                return out
            }

            Timer {
                id: tlRefresh
                interval: 150
                repeat: false
                onTriggered: { Hyprland.refreshToplevels(); win._classEpoch++ }
            }
            Connections {
                target: Hyprland
                function onRawEvent(event) {
                    if (event && (event.name === "openwindow" || event.name === "movewindow"))
                        tlRefresh.restart()
                }
            }
            // DesktopEntries populate lazily after qs boot.
            Timer {
                interval: 300
                repeat: true
                running: win.allApps.length === 0 && DesktopEntries.applications.count === 0
                property int _attempts: 0
                onTriggered: {
                    _attempts++
                    if (DesktopEntries.applications.count > 0) { win.rebuildApps(); stop() }
                    else if (_attempts >= 40) stop()
                }
            }
            // Live app list: DesktopEntries watches the XDG app dirs internally
            // (QFileSystemWatcher + 100ms debounce) and re-emits on install/remove.
            Connections {
                target: DesktopEntries
                function onApplicationsChanged() { win.rebuildApps() }
            }

            // ── Hyprland dispatch helpers (exact GJS daemon.js strings) ───
            function _hlDispatch(cmd) {
                Quickshell.execDetached(["hyprctl", "dispatch", cmd])
            }
            function _addr(a) {
                const s = String(a ?? "")
                if (s === "") return ""
                return s.startsWith("0x") ? s : "0x" + s
            }
            function _focusAddr(a) {
                win._hlDispatch("hl.dsp.focus({ window = 'address:" + win._addr(a) + "' })")
            }
            // Minimized means "parked on the shell's special workspace"; the
            // rules live in MinimizeState so a window minimized from the dock
            // can be summoned from here and vice versa, always onto whichever
            // workspace is in view when the row is clicked.
            function _isMin(tl) { return MinimizeState.isMin(tl) }
            function _raiseToplevel(tl) {
                if (!tl || !tl.address) return
                MinimizeState.raise(tl)
            }

            // ── Launching ─────────────────────────────────────────────────
            Process {
                id: launchProc
                property string _cmd: ""
                command: ["bash", "-c", launchProc._cmd]
                onExited: running = false
            }
            function cleanExec(rec) {
                return String(rec.exec || "").replace(/%[UuFfIiDdNnVvKk]/g, "").trim()
            }
            function launchApp(rec) {
                if (!rec) return
                // Terminal=true entries need a tty wrapper: entry.execute()
                // ignores runInTerminal entirely (see TuiLaunch.qml).
                if (rec.entry) { TuiLaunch.launchEntry(rec.entry, rec.exec); return }
                const line = win.cleanExec(rec)
                if (line === "") return
                launchProc._cmd = line + " &"
                launchProc.running = true
            }

            // ── dGPU list via switcheroo (DockWindow parity) ──────────────
            property var gpuList: []
            property bool gpuReady: false
            Process {
                id: gpuProc
                property string _buf: ""
                running: true
                command: ["bash", "-c",
                    "python3 -c \"\n" +
                    "import sys, json\n" +
                    "try:\n" +
                    "    import gi; gi.require_version('GLib','2.0'); from gi.repository import GLib, Gio\n" +
                    "    bus = Gio.bus_get_sync(Gio.BusType.SYSTEM, None)\n" +
                    "    r = bus.call_sync(" +
                    "'net.hadess.SwitcherooControl','/net/hadess/SwitcherooControl'," +
                    "'org.freedesktop.DBus.Properties','Get'," +
                    "GLib.Variant('(ss)',['net.hadess.SwitcherooControl','GPUs'])," +
                    "None,Gio.DBusCallFlags.NONE,-1,None)\n" +
                    "    gpus=[]\n" +
                    "    for g in r.unpack()[0]:\n" +
                    "        if g.get('Default',True): continue\n" +
                    "        ev=g.get('Environment',[]); env={}\n" +
                    "        for i in range(0,len(ev)-1,2): env[ev[i]]=ev[i+1]\n" +
                    "        gpus.append({'name':g.get('Name','dGPU'),'env':env})\n" +
                    "    print(json.dumps(gpus))\n" +
                    "except: print('[]')\n" +
                    "\" 2>/dev/null || echo '[]'"
                ]
                stdout: SplitParser {
                    splitMarker: "\n"
                    onRead: function(line) { gpuProc._buf += line }
                }
                onExited: {
                    try { win.gpuList = JSON.parse(_buf) } catch (_) { win.gpuList = [] }
                    win.gpuReady = true
                }
            }
            function abbrevGpu(name) {
                return String(name)
                    .replace(/^Advanced Micro Devices,?\s*Inc\.?\s*\[AMD\/ATI\]\s*/i, "")
                    .replace(/^NVIDIA\s+Corporation\s*/i, "")
                    .replace(/^Intel\s+Corporation\s*/i, "")
                    .slice(0, 32)
            }
            function launchOnGpu(exec, envObj) {
                let envStr = ""
                for (const [k, v] of Object.entries(envObj ?? {}))
                    envStr += k + "=" + v + " "
                launchProc._cmd = "env " + envStr + exec + " &"
                launchProc.running = true
            }

            // Workspace-targeted launch: focus ws, +50 ms exec_cmd rule (GJS).
            property string _wsPendingExec: ""
            property int _wsPendingWs: 0
            Timer {
                id: wsLaunchTimer
                interval: 50
                repeat: false
                onTriggered: {
                    if (win._wsPendingExec === "") return
                    win._hlDispatch("hl.dsp.exec_cmd('" + win._wsPendingExec +
                        "', { workspace = " + win._wsPendingWs + " })")
                    win._wsPendingExec = ""
                    win._wsPendingWs = 0
                }
            }
            function launchOnWs(rec, wsNum, envObj) {
                if (!rec) return
                let exec = win.cleanExec(rec)
                if (exec === "" && rec.entry && rec.entry.execString)
                    exec = String(rec.entry.execString).replace(/%[UuFfIiDdNnVvKk]/g, "").trim()
                if (exec === "") return
                // Terminal=true entries: the exec_cmd dispatcher runs the raw
                // line through sh with no tty, so TUIs must be wrapped first
                // (wsCommand emits a quote-safe one-line resolver). GPU env
                // rides INSIDE the wrapper so the TUI itself inherits it.
                let envStr = ""
                if (envObj) {
                    for (const [k, v] of Object.entries(envObj))
                        envStr += k + "=" + v + " "
                }
                const tui = rec.entry
                    ? (rec.entry.runInTerminal === true || rec.entry.terminal === true)
                    : TuiLaunch.entryNeedsTerminal(rec.desktopId, rec.cls)
                exec = tui ? TuiLaunch.wsCommand(exec, envStr) : envStr + exec
                if (exec === "") return
                win._hlDispatch("hl.dsp.focus({ workspace = " + wsNum + " })")
                win._wsPendingExec = exec.replace(/'/g, "")
                win._wsPendingWs = wsNum
                wsLaunchTimer.restart()
            }

            // ── Pin checks (three-form parity) ────────────────────────────
            readonly property string pinnedEpoch: PinnedAppsState.pinnedOrderKey
            function isPinnedDock(rec) {
                win.pinnedEpoch
                const forms = [rec.desktopId, rec.cls].filter(x => x)
                for (const f of forms)
                    if (PinnedAppsState.isPinned(f)) return true
                return false
            }
            function togglePinDock(rec) {
                if (isPinnedDock(rec)) {
                    PinnedAppsState.unpin(rec.desktopId)
                    PinnedAppsState.unpin(rec.cls)
                } else {
                    PinnedAppsState.pin(rec.desktopId || rec.cls)
                }
            }
            function isPinnedDesk(rec) {
                const list = DesktopPinnedState.apps ?? []
                for (const a of list)
                    if (a.class === rec.desktopId || a.class === rec.cls) return true
                return false
            }
            function togglePinDesk(rec) {
                if (isPinnedDesk(rec)) {
                    DesktopPinnedState.removeApp(rec.cls)
                    if (rec.desktopId !== rec.cls) DesktopPinnedState.removeApp(rec.desktopId)
                } else {
                    DesktopPinnedState.addApp(rec.desktopId || rec.cls)
                }
            }

            // ── Context menu rows ─────────────────────────────────────────
            function _openAppMenu(rec, gx, gy, groupCtx) {
                win._menuRec = rec
                win._menuGroupCtx = groupCtx ?? ""
                win._addToOpen = false
                const rows = []
                const inst = win.clientsFor(rec.cls)
                if (inst.length > 0) {
                    if (inst.length > 1) rows.push({ kind: "hdr", text: "Running Windows" })
                    for (let i = 0; i < inst.length; i++) {
                        const t = String(inst[i].title ?? "")
                        // A parked window is summoned onto the workspace in view
                        // rather than navigated to, so the row says so (the dock
                        // picker marks the same case with "min").
                        const parked = win._isMin(inst[i])
                        const name = t.length > 34 ? t.slice(0, 34) + "\u2026" : (t === "" ? "Window" : t)
                        rows.push({
                            kind: "item", key: "inst:" + i,
                            text: inst.length === 1 ? (parked ? "Restore Window" : "Switch to Window")
                                 : (parked ? name + "  (minimized)" : name),
                        })
                    }
                    rows.push({ kind: "sep" })
                }
                // "chevron" is what the menu delegate reads: it renders the ›
                // glyph AND arms hover-expansion of the ws sub-panel (the old
                // "chev" key name here never matched, leaving that dead).
                rows.push({ kind: "item", key: "newwin", text: "New Window",
                            chevron: "\u203A" })
                rows.push({ kind: "sep" })
                rows.push({ kind: "item", key: "pindock",
                            text: win.isPinnedDock(rec) ? "Unpin from Dock" : "Pin to Dock" })
                rows.push({ kind: "item", key: "pindesk",
                            text: win.isPinnedDesk(rec) ? "Unpin from Desktop" : "Pin to Desktop" })
                rows.push({ kind: "sep" })
                rows.push({ kind: "item", key: "fav",
                            text: GroupsState.isFavorite(rec.cls) ? "Remove from Favorites"
                                                                  : "Add to Favorites" })
                rows.push({ kind: "sep" })
                rows.push({ kind: "hdr", text: "Groups" })
                const inGroups = GroupsState.groupsForApp(rec.cls)
                if (win._menuGroupCtx !== "") {
                    rows.push({ kind: "item", key: "grm:" + win._menuGroupCtx,
                                text: "Remove from \u201C" + win._menuGroupCtx + "\u201D" })
                } else {
                    for (const g of Object.keys(GroupsState.groups)) {
                        if (inGroups.includes(g))
                            rows.push({ kind: "item", key: "grm:" + g, text: "Remove from \u201C" + g + "\u201D" })
                    }
                    for (const g of Object.keys(GroupsState.groups)) {
                        if (!inGroups.includes(g))
                            rows.push({ kind: "item", key: "gra:" + g, text: "Add to \u201C" + g + "\u201D" })
                    }
                    rows.push({ kind: "item", key: "gnew", text: "New Group\u2026" })
                }
                if (win.gpuReady && win.gpuList.length > 0) {
                    rows.push({ kind: "sep" })
                    rows.push({ kind: "hdr", text: "Launch on GPU" })
                    rows.push({ kind: "sep" })
                    for (let i = 0; i < win.gpuList.length; i++)
                        rows.push({ kind: "item", key: "gpu:" + i,
                                    text: win.abbrevGpu(win.gpuList[i].name), chevron: "\u203A" })
                }
                win._menuRows = rows
                win._menuOpen = true
                win._wsSubKey = ""
                // Position: beside the tile, clamped inside the card.
                const mh = menuCol.implicitHeight + 12
                win._menuX = Math.max(6, Math.min(gx + 8, card.width - 250 - 6))
                win._menuY = Math.max(6, Math.min(gy - 20, card.height - mh - 6))
            }

            function _openGroupMenu(groupName, gx, gy) {
                win._menuRec = null
                win._menuGroupCtx = groupName
                win._menuRows = [
                    { kind: "hdr", text: groupName },
                    { kind: "sep" },
                    { kind: "item", key: "gren", text: "Rename Group\u2026" },
                    { kind: "sep" },
                    { kind: "item", key: "grdel", text: "Delete Group" },
                ]
                win._menuOpen = true
                win._wsSubKey = ""
                win._menuX = Math.max(6, Math.min(gx, card.width - 250 - 6))
                win._menuY = Math.max(6, Math.min(gy, card.height - 150))
            }

            function _hideMenu() {
                win._menuOpen = false
                win._wsSubKey = ""
                win._menuRec = null
                win._menuGroupCtx = ""
            }

            // ── "Add to:" popup (selection mode) ──────────────────
            // Builds the group list on open (avoids relying on GroupsState change
            // notifications) and adds every selected app to the picked target.
            // Favorites is handled specially (toggle-on only when absent).
            function toggleAddTo() {
                if (win._addToOpen) { win._addToOpen = false; return }
                win._addToGroups = Object.keys(GroupsState.groups)
                win._addToOpen = true
            }
            function addSelectedTo(isFav, group) {
                const ids = win.selectedIds.slice()
                if (isFav) {
                    for (const c of ids) if (!GroupsState.isFavorite(c)) GroupsState.toggleFavorite(c)
                } else {
                    for (const c of ids) GroupsState.addAppToGroup(group, c)
                }
                win._addToOpen = false
                win.selectedIds = []
                win.selectMode = false
            }

            function _menuActivate(row) {
                const rec = win._menuRec
                const key = row.key ?? ""
                if (key.startsWith("inst:")) {
                    const inst = rec ? win.clientsFor(rec.cls) : []
                    const i = parseInt(key.substring(5), 10)
                    if (inst[i]) win._raiseToplevel(inst[i])
                    win._hideMenu(); HCCLauncherState.close()
                } else if (key === "newwin") {
                    // Launches keep the launcher open (multi-launch); the
                    // user hides it manually (toggle / Esc / dock menu).
                    win.launchApp(rec)
                    win._hideMenu()
                } else if (key === "pindock") {
                    win.togglePinDock(rec); win._hideMenu()
                } else if (key === "pindesk") {
                    win.togglePinDesk(rec); win._hideMenu()
                } else if (key === "fav") {
                    GroupsState.toggleFavorite(rec.cls); win._hideMenu()
                } else if (key.startsWith("gra:")) {
                    GroupsState.addAppToGroup(key.substring(4), rec.cls); win._hideMenu()
                } else if (key.startsWith("grm:")) {
                    GroupsState.removeAppFromGroup(key.substring(4), rec.cls); win._hideMenu()
                } else if (key === "gnew") {
                    win._dlg = { open: true, mode: "newgroup", ids: [rec.cls],
                                 title: "New group for \u201C" + rec.name + "\u201D" }
                    win._hideMenu()
                } else if (key === "gren") {
                    win._dlg = { open: true, mode: "rename", group: win._menuGroupCtx,
                                 title: "Rename group \u201C" + win._menuGroupCtx + "\u201D",
                                 initial: win._menuGroupCtx }
                    win._hideMenu()
                } else if (key === "grdel") {
                    const g = win._menuGroupCtx
                    const exp = Object.assign({}, win.expandedGroups)
                    delete exp[g]
                    win.expandedGroups = exp
                    GroupsState.deleteGroup(g)
                    win._hideMenu()
                } else if (key.startsWith("gpu:")) {
                    const g = win.gpuList[parseInt(key.substring(4), 10)]
                    const line = rec ? win.cleanExec(rec) : ""
                    if (g && line !== "") win.launchOnGpu(line, g.env ?? {})
                    win._hideMenu()
                } else {
                    win._hideMenu()
                }
            }

            // WS sub-panel pick (row key owns it: "newwin" or "gpu:<i>").
            function _wsPick(wsNum) {
                const rec = win._menuRec
                const k = win._wsSubKey
                win._hideMenu()
                if (!rec) return
                if (k.startsWith("gpu:")) {
                    const g = win.gpuList[parseInt(k.substring(4), 10)]
                    win.launchOnWs(rec, wsNum, g?.env)
                } else {
                    win.launchOnWs(rec, wsNum, null)
                }
                // Launcher stays open for follow-up launches (layer surface
                // persists across the workspace focus move); hide is manual.
            }

            // ── Tab switching / dismissal ─────────────────────────────────
            function switchTab(id) {
                if (win.tab === id) return
                if (win.tab === "websearch") win.webSaveActive()
                win.tab = id
                HCCLauncherState.setTab(id)
                win.query = ""
                searchInput.text = ""
                win._subTabQuery = {}   // leaving the tab drops sub-tab search memory
                win.pkgQuery = ""
                win.focusIdx = -1
                win._hideMenu()
                win._addToOpen = false
                if (id === "clipboard") ClipboardState.refresh()
                if (id === "emoji") win.ensureGlyphData()
                else if (win.glyphReady) glyphIdleRelease.restart()
                if (id === "websearch" && win.webEnabled) win.webEnsureUp()
                if (id === "agent") win.agentEnsureUp()
                win.syncWebSurface()
                Qt.callLater(function() {
                    if (win.tab === "agent") { if (win.agentViewRef) win.agentViewRef.forceActiveFocus() }
                    else if (win.tab === "websearch") { if (win.activeView) win.activeView.forceActiveFocus() }
                    else searchInput.forceActiveFocus()
                })
            }
            function cycleTab(dir) {
                const tabs = HCCLauncherState.tabs
                const i = tabs.indexOf(win.tab)
                win.switchTab(tabs[((i === -1 ? 0 : i) + dir + tabs.length) % tabs.length])
            }
            function dismiss() {
                if (win.clipLightboxItem) { win.closeClipLightbox(); return }
                if (win._addToOpen) { win._addToOpen = false; return }
                if (win._menuOpen) { win._hideMenu(); return }
                if (win._dlg.open) { win._dlg = { open: false }; return }
                HCCLauncherState.close()
            }
            onSelectModeChanged: if (!win.selectMode) win._addToOpen = false

            onTabChanged: {
                if (HCCLauncherState.activeTab !== win.tab) HCCLauncherState.setTab(win.tab)
            }
            // When the workspace finishes booting (async health success) while its
            // tab is showing, navigate the shared view onto the agent app.
            onAgentReadyChanged: if (win.tab === "agent") win.syncWebSurface()
            Connections {
                target: HCCLauncherState
                function onActiveTabChanged() {
                    if (win.tab === HCCLauncherState.activeTab) return
                    // An external tab request (keybind / IPC open(tab) / tab-file)
                    // arriving while the launcher is ALREADY shown must run the same
                    // switchTab() the tabPill buttons use -- bringing the target tab's
                    // backend up and re-syncing the shared webview surface. A bare
                    // `win.tab = ...` left the agent view showing the websearch page
                    // (syncWebSurface/agentEnsureUp never ran). When still hidden,
                    // onVisibleChanged owns the boot refresh, so just mirror the tab.
                    if (win.visible) win.switchTab(HCCLauncherState.activeTab)
                    else win.tab = HCCLauncherState.activeTab
                }
            }
            onVisibleChanged: {
                if (visible) {
                    idleCacheTrim.stop()
                    webFreezeTimer.restart()
                    if (win.tab === "emoji") glyphIdleRelease.stop()
                    // First show of the (now persistent) window: resolve the
                    // startup policies and warm any enabled backend. Deferred here
                    // rather than Component.onCompleted so a hidden-at-boot window
                    // never starts the uvicorn runtime on shell launch. The SearXNG
                    // container is the deliberate exception: searxPerpetual kicks it
                    // at Component scope regardless of visibility or tab policy.
                    if (!win._everVisible) {
                        win._everVisible = true
                        wsInitProbe.restart()
                        webInitProbe.restart()
                    }
                    // If wsStateFile already resolved while hidden, warm uvicorn
                    // on show (health-checked, no-op when already running).
                    if (win.wsEnabled && win._wsResolved) win.ensureRuntimeBackend()
                    // Keyboard focus comes from the tab-gated mode (Exclusive for
                    // non-web tabs grabs the keyboard on map) plus the
                    // forceActiveFocus() calls below; there is no layershell
                    // focusWindow() method (calling it threw a TypeError).
                    win.query = ""; searchInput.text = ""
                    win.focusIdx = -1
                    win._hideMenu()
                    win._dlg = { open: false }
                    win.selectMode = false; win.selectedIds = []; win._addToOpen = false
                    win.tab = HCCLauncherState.activeTab
                    if (win.tab === "clipboard") ClipboardState.refresh()
                    if (win.tab === "emoji") win.ensureGlyphData()
                    // Warm-up only once the persisted startup policies have been
                    // resolved, so a stored OFF is never raced (2a/3a).
                    if (win.tab === "websearch" && win.webEnabled && win._webResolved) win.webEnsureUp()
                    if (win.tab === "agent" && win._wsResolved) win.agentEnsureUp()
                    win.syncWebSurface()
                    Qt.callLater(function() {
                        if (win.tab === "agent") { if (win.agentViewRef) win.agentViewRef.forceActiveFocus() }
                        else if (win.tab === "websearch") { if (win.activeView) win.activeView.forceActiveFocus() }
                        else searchInput.forceActiveFocus()
                    })
                }
                // else: keep the SearXNG container warm (no teardown) so re-show
                // returns instantly and autostart can't wedge mid-toggle; persist the
                // open-tab model so the strip survives the transient-Loader teardown.
                else {
                    win.webSaveActive(); win.webSaveTabsState()
                    // Hidden = idle: start the cooldown after which the bounded HTTP
                    // disk cache is reclaimed (live pages keep in-memory state),
                    // schedule freezing of non-media web tabs, and release glyph arrays.
                    idleCacheTrim.restart()
                    webFreezeTimer.restart()
                    if (win.glyphReady) glyphIdleRelease.restart()
                }
            }

            // Resolve the persisted workspace startup policy at session start and
            // warm the runtime if it is ON. FileView.onLoaded handles an existing
            // state file; this probe handles an absent one (default ON).
            Timer {
                id: wsInitProbe
                interval: 600
                repeat: false
                onTriggered: {
                    if (!win._wsResolved && !wsStateFile.exists) {
                        win._wsResolved = true
                        win.wsEnabled = true
                        win.ensureRuntimeBackend()
                    }
                }
            }
            // Resolve the persisted websearch TAB policy at session start: ON reveals
            // the view and confirms the engine (the FileView.onLoaded path handles an
            // existing state file; this probe handles an absent one). The container
            // itself is normally already up by now via searxPerpetual — webEnsureUp()
            // only checks health and recovers the surface.
            Timer {
                id: webInitProbe
                interval: 650
                repeat: false
                onTriggered: {
                    if (!win._webResolved && !webStateFile.exists) {
                        win._webResolved = true
                        win.webEnabled = true
                        win.webEnsureUp()
                    }
                }
            }
            // Idle HTTP-cache reclamation: armed on every hide; when it elapses it
            // only trims if the window is STILL hidden and nothing worth protecting
            // is live. clearHttpCache is async (emits clearHttpCacheCompleted) and
            // safe to call repeatedly.
            // Gating (extended to the whole launcher): while ANY live websearch view
            // holds an HTMLMediaElement that has not ended (playing OR paused
            // mid-stream) -- regardless of which launcher tab is focused (emotes /
            // clipboard / apps / a freshly opened websearch tab) or whether we
            // switched away and back -- OR the agent workspace is live, the trim
            // stays held off. A gated fire RE-ARMS the timer instead of abandoning
            // the cycle, so the deferral persists and the clear only actually fires
            // once no media tab is active AND the workspace is off. While deferred,
            // Chromium's own 128 MiB disk-cache LRU bounds the footprint, so
            // perpetual deferral is not a leak.
            Timer {
                id: idleCacheTrim
                interval: 3 * 60 * 1000    // 3 min after the launcher is hidden
                repeat: false
                onTriggered: {
                    // Re-shown: onVisibleChanged already stopped us and the next
                    // hide re-arms a fresh cooldown, so do NOT re-arm here.
                    if (win.visible) return
                    // The agent workspace view shares win.webProfile (a 2nd
                    // in-process profile aborts this build), and clearHttpCache()
                    // aborts in-flight fetches at the network service for the WHOLE
                    // profile -- so trimming while the workspace is live severs the
                    // app's loopback bridge requests (list_directory / search_files /
                    // open / save), which is the "hidden a while -> re-show ->
                    // explorer stuck" bug. Never-trimming is not a leak (Chromium's
                    // disk-cache LRU bounds it), so hold the trim off -- and RE-ARM
                    // rather than abandon the cycle -- while the workspace is on.
                    if (win.wsEnabled && win.agentReady) { idleCacheTrim.restart(); return }
                    win._anyActiveMedia(function (active) {
                        // Gating extended to the whole launcher: as long as ANY live
                        // websearch view holds a media element that has not ended
                        // (playing OR paused mid-stream) -- regardless of which
                        // launcher tab is focused (emotes / clipboard / apps / a
                        // freshly opened websearch tab) or whether we switched away
                        // and back -- keep the trim deferred and re-probe next cycle
                        // so playback / auto-advance survive; only trim once every
                        // stream has ended.
                        if (active) { idleCacheTrim.restart(); return }
                        win._webClearCache()
                    })
                }
            }

            // Boot is deferred to the first show (see onVisibleChanged) — the
            // window stays loaded across hide/show so web/agent pages keep running.
            Component.onCompleted: {
                // Deliberately does NOT create the WebEngine profile: it is built
                // lazily via _ensureWebProfile() the first time websearch or the
                // agent tab is actually used, so an idle launcher never boots
                // Chromium's browser/GPU/network threads or a renderer. (instance()
                // must also not run during component init -- it SIGSEGVs.)
            }

            // ── Backdrop: click outside the card dismisses ────────────────
            MouseArea {
                id: backdrop
                anchors.fill: parent
                onClicked: win.dismiss()
            }

            // ── Edge resize grips (children of win, above the card, unclipped) ──
            // Coordinates are mapped to the stable full-screen `backdrop` so the
            // drag doesn't feed back as the card (and thus the grip) moves.
            MouseArea {
                id: gripRight
                z: 1000
                enabled: win.wFreeRight
                visible: enabled
                hoverEnabled: true
                width: 12; height: card.height
                x: card.x + card.width - width / 2
                y: card.y
                cursorShape: Qt.SizeHorCursor
                property real _px; property real _pw
                onPressed: { _px = mapToItem(backdrop, mouse.x, 0).x; _pw = win.curW }
                onPositionChanged: function (mouse) {
                    if (!pressed) return
                    var p = mapToItem(backdrop, mouse.x, 0).x
                    win.setW(_pw + win.wGrowFactor * (p - _px))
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
                enabled: win.wFreeLeft
                visible: enabled
                hoverEnabled: true
                width: 12; height: card.height
                x: card.x - width / 2
                y: card.y
                cursorShape: Qt.SizeHorCursor
                property real _px; property real _pw
                onPressed: { _px = mapToItem(backdrop, mouse.x, 0).x; _pw = win.curW }
                onPositionChanged: function (mouse) {
                    if (!pressed) return
                    var p = mapToItem(backdrop, mouse.x, 0).x
                    win.setW(_pw + win.wGrowFactor * (_px - p))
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
                enabled: win.hFreeTop
                visible: enabled
                hoverEnabled: true
                width: card.width; height: 12
                x: card.x
                y: card.y - height / 2
                cursorShape: Qt.SizeVerCursor
                property real _py; property real _ph
                onPressed: { _py = mapToItem(backdrop, 0, mouse.y).y; _ph = win.curH }
                onPositionChanged: function (mouse) {
                    if (!pressed) return
                    var p = mapToItem(backdrop, 0, mouse.y).y
                    win.setH(_ph + win.hGrowFactor * (_py - p))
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
                enabled: win.hFreeBottom
                visible: enabled
                hoverEnabled: true
                width: card.width; height: 12
                x: card.x
                y: card.y + card.height - height / 2
                cursorShape: Qt.SizeVerCursor
                property real _py; property real _ph
                onPressed: { _py = mapToItem(backdrop, 0, mouse.y).y; _ph = win.curH }
                onPositionChanged: function (mouse) {
                    if (!pressed) return
                    var p = mapToItem(backdrop, 0, mouse.y).y
                    win.setH(_ph + win.hGrowFactor * (p - _py))
                }
                Rectangle {
                    anchors.centerIn: parent; width: 30; height: 4; radius: 2
                    color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b,
                                   gripBottom.containsMouse ? 0.9 : 0.35)
                    Behavior on color { ColorAnimation { duration: 120 } }
                }
            }

            // ══════════════════════════════════════════════════════════════
            //  Card
            // ══════════════════════════════════════════════════════════════
            Rectangle {
                id: card
                width: win.cardW
                height: win.cardH
                x: win.isVert
                   ? (win.isVert && DockState.position === "left" ? win.edgeMargin
                       : win.width - win.edgeMargin - width)
                   : (win.width - width) / 2
                y: win.isVert ? (win.height - height) / 2
                   : (DockState.position === "top" ? win.edgeMargin
                       : win.height - win.edgeMargin - height)
                radius: Config.launcherBorderRadius
                color: Config.barRectBgStyle === "gradient" ? "transparent" : Theme.blurBackground
                border.width: Config.barBorderWidth
                border.color: Qt.rgba(Config.barBorderColor.r, Config.barBorderColor.g,
                                      Config.barBorderColor.b, Config.barBorderAlpha)

                // Popup-style Escape close, mirroring ControlCenterPopup
                // (`Keys.onEscapePressed: ControlCenterState.close(); focus: true`).
                // The search field already dismisses on Escape while it holds focus
                // (see searchInput.Keys.onPressed); this catches the case where focus
                // sits on a list/grid/delegate that leaves Escape unconsumed, so the
                // event bubbles here and closes the launcher. `dismiss()` is layered:
                // it first unwinds add-to-open / context menu / group dialog before
                // closing the window, so Escape backs out one surface at a time. The
                // websearch/agent tabs stay OnDemand and let the page keep Escape (HTML
                // select popups need it), which is why the grab is not Exclusive there.
                focus: true
                Keys.onEscapePressed: { win.dismiss(); event.accepted = true }

                // CTRL+N = new web tab (same action as the strip's "+"). The
                // handler on webSearchPage covers the web view and the chrome;
                // this one catches focus sitting elsewhere in the card. Guarded
                // to the websearch tab so no other page loses its Ctrl+N.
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

                // Gradient-mode card fill. Kept translucent (fused-panel parity)
                // so Hyprland's compositor behind-surface blur shows through the
                // card: the searchBox / listFrame (each cOnSecondary @ 0.35) then
                // read as inset frosted panels over the blurred desktop instead of
                // sitting on a fully opaque sheet that occludes the blur. Blur is
                // layer-rule driven (see hypr/layer-rules.lua, ns hyprcandy-launcher
                // blur=true); there is no QML blur element, so the only requirement
                // is that this fill not be opaque. Tune _frost for more/less frost.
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
                clip: true
                opacity: win.visible ? 1.0 : 0.0
                Behavior on opacity { NumberAnimation { duration: 200; easing.type: Easing.OutCubic } }

                // While the tab-rail auto-collapses the 52px pill reservation is
                // reclaimed, so the apps grid gains a column and fills the freed width.
                readonly property int cols: Math.max(2, Math.floor(
                    (win.cardW - (win.tabRailCollapsed ? 0 : 52) - 24 + 2)
                    / (Config.launcherFixedTileWidth + 2)))

                // ── Search row ────────────────────────────────────────────
                Item {
                    id: searchRow
                    x: win.ip; y: win.ip
                    width: parent.width - 2 * win.ip
                    height: 40
                    visible: !win.immersiveTab

                    readonly property real frac: Math.min(1, Math.max(0.2, Config.launcherSearchWidth))
                    readonly property real sfW: Math.max(120, Math.round(win.cardW * frac) - 2 * win.ip)

                    // Left slot — clipboard clear (GJS header slot parity)
                    Rectangle {
                        id: clipClearBtn
                        visible: win.tab === "clipboard"
                        anchors.left: parent.left
                        anchors.verticalCenter: parent.verticalCenter
                        width: clipClearText.implicitWidth + 24
                        height: 28
                        radius: 20
                        color: clipMa.containsMouse
                               ? Qt.rgba(win.wColor3.r, win.wColor3.g, win.wColor3.b, 0.30)
                               : Qt.rgba(win.wColor3.r, win.wColor3.g, win.wColor3.b, 0.14)
                        border.width: 1
                        border.color: Qt.rgba(win.wColor3.r, win.wColor3.g, win.wColor3.b, 0.3)
                        Behavior on color { ColorAnimation { duration: 140 } }
                        Text {
                            id: clipClearText
                            anchors.centerIn: parent
                            text: "\u{F00E2}  Clear history"
                            font.pixelSize: 11
                            color: Theme.cOnSurf   // header buttons: OnSurf text
                        }
                        MouseArea {
                            id: clipMa
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: ClipboardState.clear()
                        }
                    }

                    // Left slot — icon-mode toggles (Emojis | Glyphs). Sits
                    // outside the list frame like the clipboard clear button.
                    Row {
                        visible: win.tab === "emoji"
                        anchors.left: parent.left
                        anchors.verticalCenter: parent.verticalCenter
                        spacing: 6
                        Repeater {
                            model: [{ k: "emoji", l: "Emojis" },
                                    { k: "nerd", l: "Glyphs" }]
                            delegate: Rectangle {
                                required property var modelData
                                readonly property bool active: win.iconMode === modelData.k
                                width: iconModeLbl.implicitWidth + 24
                                height: 28
                                radius: 20
                                color: active ? Qt.alpha(win.wColor3, 0.3)
                                       : modeMa.containsMouse
                                         ? Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g,
                                                   Theme.cPrimary.b, 0.25)
                                         : Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g,
                                                   Theme.cPrimary.b, 0.15)
                                border.width: 1
                                border.color: active ? Qt.alpha(win.wColor3, 0.8)
                                          : Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g,
                                                    Theme.cPrimary.b, 0.3)
                                Behavior on color { ColorAnimation { duration: 120 } }
                                Text {
                                    id: iconModeLbl
                                    anchors.centerIn: parent
                                    text: modelData.l
                                    font.pixelSize: 11
                                    font.bold: true
                                    color: Theme.cOnSurf   // header buttons: OnSurf text
                                }
                                MouseArea {
                                    id: modeMa
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: {
                                        if (win.iconMode === modelData.k) return
                                        HCCLauncherState.iconMode = modelData.k
                                        win.query = ""; searchInput.text = ""
                                    }
                                }
                            }
                        }
                    }

                    // Center — search field
                    Rectangle {
                        id: searchBox
                        x: (parent.width - width) / 2
                        anchors.verticalCenter: parent.verticalCenter
                        width: parent.sfW
                        height: 38
                        // GJS .search-frame: pill radius + blur_background8 fill +
                        // 1px @primary 0.20 border (matugen/wallust via Theme).
                        radius: 99
                        color: Qt.rgba(Theme.cSurface.r, Theme.cSurface.g, Theme.cSurface.b, 0.35)
                        border.width: 1
                        // Same 1px @primary 0.20 as the list frame — shared
                        // subtle indented/concave look, no focus brightening.
                        border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g,
                                              Theme.cPrimary.b, 0.2)

                        TextInput {
                            id: searchInput
                            anchors.fill: parent
                            anchors.leftMargin: 12
                            anchors.rightMargin: 12
                            verticalAlignment: TextInput.AlignVCenter
                            color: Theme.cPrimary
                            selectionColor: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.1)
                            cursorVisible: searchInput.activeFocus
                            font.pixelSize: 13
                            clip: true
                            onTextChanged: {
                                win.query = text
                                win.focusIdx = -1; win._addToOpen = false
                                if (win.tab === "launcher" && win.subTab === "packages") {
                                    win.pkgQuery = text
                                    packagesTab.resetFocus()
                                } else if (win.tab === "launcher" && win.subTab === "appimages") {
                                    appImagesTab.resetFocus()
                                }
                            }

                            Text {
                                anchors.fill: parent
                                verticalAlignment: Text.AlignVCenter
                                text: win.placeholder()
                                color: Theme.cPrimary
                                opacity: 0.75
                                font: searchInput.font
                                visible: searchInput.text === ""   // GTK-style: stays while focused+empty
                            }

                            Keys.onPressed: function(event) {
                                if (event.key === Qt.Key_Escape) {
                                    win.dismiss(); event.accepted = true
                                } else if (event.key === Qt.Key_Tab
                                           && (event.modifiers & Qt.ControlModifier)) {
                                    win.cycleTab(event.modifiers & Qt.ShiftModifier ? -1 : 1)
                                    event.accepted = true
                                } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                                    win.activateCurrent()
                                    event.accepted = true
                                } else if (event.key === Qt.Key_Down) {
                                    win.moveFocus(1); event.accepted = true
                                } else if (event.key === Qt.Key_Up) {
                                    win.moveFocus(-1); event.accepted = true
                                } else if (event.key === Qt.Key_Right) {
                                    // Horizontal grid nav only for a plain Right; Shift/Ctrl
                                    // fall through so the field selects words / jumps.
                                    if (!(event.modifiers & (Qt.ShiftModifier | Qt.ControlModifier))
                                        && win.moveFocusH(1))
                                        event.accepted = true
                                } else if (event.key === Qt.Key_Left) {
                                    if (!(event.modifiers & (Qt.ShiftModifier | Qt.ControlModifier))
                                        && win.moveFocusH(-1))
                                        event.accepted = true
                                }
                            }
                        }
                    }

                    // Right slot — (Select button moved into listFrame top-right)
                }

                // ── Inner list frame: [tab pill | pages] ──────────────────
                Rectangle {
                    id: listFrame
                    x: win.ip
                    y: win.immersiveTab ? win.ip
                       : searchRow.y + searchRow.height + Math.round(win.ip / 2)
                    width: parent.width - 2 * win.ip
                    height: parent.height - y - win.ip
                    radius: Config.launcherListRadius
                    // GJS .list-frame: same blur_background8 fill as the search
                    // field + 1px @primary 0.20 border.
                    color: Qt.rgba(Theme.cSurface.r, Theme.cSurface.g, Theme.cSurface.b, 0.35)
                    border.width: 1
                    border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g,
                                          Theme.cPrimary.b, 0.2)

                    // ── Unified pill paint: body + toggle notch in ONE path ─────
                    // Fill and border are a single Canvas shape whose right edge
                    // detours in a semicircle around the collapse toggle's outer
                    // half (same notch language as the web header top bar), so the
                    // pill reads as one continuous outline instead of a rectangle
                    // border plus a separate arc. Painted BELOW tabPill (declared
                    // first) so the tab buttons stay on top; tabPill itself is now
                    // a transparent geometry/clip host.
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
                            // Notch circle: radius 13 centred on the toggle (3px
                            // inside the right edge); intersect it with the edge.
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

                    // Vertical tab pill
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
                        anchors.verticalCenterOffset: win.immersiveTab
                            ? Math.round((searchRow.y + searchRow.height
                                          + Math.round(win.ip / 2) - win.ip) / 2)
                            : 0
                        // Fill + border (incl. the toggle notch) live in tabPillPaint.
                        color: "transparent"

                        Column {
                            id: tabCol
                            anchors.centerIn: parent
                            spacing: 6
                            Repeater {
                                model: [
                                    { id: "launcher",  glyph: "\u{F0D46}", tip: "Launcher" },
                                    { id: "clipboard", glyph: "\u{F0147}", tip: "Clipboard" },
                                    { id: "emoji",     glyph: "\u{EB54}", tip: "Icons" },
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

                    // ── 6px transparent left bridge (pill -> listFrame left edge) ──
                    // A see-through strip spanning the gap between the pill's left edge
                    // (x=6) and the listFrame's left edge (x=0) so the pill reads as
                    // anchored to the frame. The shared rail hover zone already spans this
                    // area, so it needs no handler of its own -- purely structural, shown
                    // only while the pill is expanded (the collapsed strip owns x=0..6).
                    Item {
                        id: tabPillLeftBridge
                        visible: !win.tabRailCollapsed
                        anchors.right: tabPill.left
                        anchors.verticalCenter: tabPill.verticalCenter
                        width: 6
                        height: tabPill.height
                    }

                    // ── Collapsed tab-rail indicator: a short tint bar ──────
                    // Purely visual now (4px wide, short): the reveal hover lives on
                    // the transparent left-edge zone below, so this bar only signals
                    // "rail here" and brightens while that zone is hovered.
                    Rectangle {
                        id: tabRailHotspot
                        width: 4
                        height: 48
                        radius: 20
                        visible: win.tabRailCollapsed
                        anchors.left: parent.left
                        anchors.leftMargin: 6
                        anchors.verticalCenter: parent.verticalCenter
                        anchors.verticalCenterOffset: win.immersiveTab
                            ? Math.round((searchRow.y + searchRow.height
                                          + Math.round(win.ip / 2) - win.ip) / 2)
                            : 0
                        color: railEdgeHover.hovered ? Theme.cSurfaceTint
                               : Qt.rgba(Theme.cSurfaceTint.r, Theme.cSurfaceTint.g,
                                         Theme.cSurfaceTint.b, 0.6)
                        Behavior on color { ColorAnimation { duration: 120 } }
                    }

                    // ── Transparent left-edge reveal zone ──────
                    // Flush against the listFrame LEFT edge, spanning the frame height
                    // minus the reserved header band (launcher switcher row / icons
                    // category row) so hovering those buttons never reveals the rail.
                    // Reveal-only: collapse is the chevron toggle on the pill border.
                    Item {
                        id: tabRailEdgeZone
                        anchors.left: parent.left
                        anchors.top: parent.top
                        anchors.topMargin: (win.tab === "launcher" || win.tab === "emoji") ? 46 : 0
                        anchors.bottom: parent.bottom
                        width: 6
                        HoverHandler {
                            id: railEdgeHover
                            blocking: false
                            onHoveredChanged: if (hovered) win._railEnter()
                        }
                    }

                    // ── Pill collapse toggle: straddles the pill's right border ─────
                    // Half in the pill, half in the unchanged 6px pill->content gutter
                    // (18px hit area centred 3px inside the border => 6px protrusion).
                    // The border detour around its outer half is painted by
                    // tabPillPaint as part of the unified pill outline. Vertically
                    // centred on pill.
                    Item {
                        id: railCollapseToggle
                        visible: !win.tabRailCollapsed
                        width: 18; height: 18
                        x: tabPill.x + tabPill.width - 12
                        y: tabPill.y + (tabPill.height - 18) / 2
                        z: 3
                        // Icon-only toggle: the glyph fills the whole 18px hit area,
                        // SurfaceTint at rest, Secondary while pressed (animated both
                        // ways). No background disc behind it.
                        Text {
                            anchors.fill: parent
                            horizontalAlignment: Text.AlignHCenter
                            verticalAlignment: Text.AlignVCenter
                            text: "\u{F137}"   // nf-fa-chevron_circle_left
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

                    // ── Right-border collapse strip ──────
                    // The chevron is a small target; the whole right vertical
                    // border of the pill (including the notch bulge up to the
                    // gutter edge) also collapses it on click.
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

                    // ── Workspace ON/OFF circular toggle (tab-rail top) ──
                    // GJS's manual workspace start/stop button, ported: ON
                    // reveals the workspace + warms the Python runtime, OFF
                    // hides it and returns to the launcher tab. Sits above the
                    // tab pill (which is centred directly beneath it) with the
                    // workspace filling the area to the right, websearch-style.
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

                    // ── Launcher tab: inline header strip ────────────────
                    // Spans the full list-frame width (the tab pill is
                    // vertically centred, so it never collides): switcher
                    // far left, favorites pill centred, select/create right.
                    Row {
                        id: launcherSubRow
                        anchors.top: parent.top
                        anchors.topMargin: 6
                        anchors.left: parent.left
                        anchors.leftMargin: 8
                        anchors.right: parent.right
                        anchors.rightMargin: 8
                        height: visible ? 34 : 0
                        visible: win.tab === "launcher"
                        spacing: 8
                        CCSegmented {
                            id: appsGroupsSeg
                            anchors.verticalCenter: parent.verticalCenter
                            options: [{ key: "apps", label: "Apps" },
                                      { key: "groups", label: "Groups" },
                                      { key: "packages", label: "Packages" },
                                      { key: "appimages", label: "AppImages" }]
                            current: win.subTab
                            onPicked: key => { win.subTab = key; win.focusIdx = -1 }
                        }
                        // Left spacer — centres the favorites pill on the
                        // full frame width (true centre, not between-gaps).
                        Item {
                            anchors.verticalCenter: parent.verticalCenter
                            height: parent.height
                            visible: win.subTab === "apps"
                                     && win.favoriteApps.length > 0
                                     && !win.selectMode
                            width: Math.max(0, (launcherSubRow.width - favPill.width) / 2
                                            - appsGroupsSeg.width
                                            - 2 * launcherSubRow.spacing)
                        }
                        Rectangle {
                            id: favPill
                            anchors.verticalCenter: parent.verticalCenter
                            visible: win.subTab === "apps"
                                     && win.favoriteApps.length > 0
                                     && !win.selectMode
                            width: favHeaderRow.implicitWidth + 24
                            height: 26
                            radius: 99
                            color: favHeaderMa.containsMouse
                                   ? Qt.rgba(Theme.cSecondaryContainer.r,
                                             Theme.cSecondaryContainer.g,
                                             Theme.cSecondaryContainer.b, 0.45)
                                   : "transparent"
                            Behavior on color { ColorAnimation { duration: 110 } }
                            Row {
                                id: favHeaderRow
                                anchors.centerIn: parent
                                spacing: 6
                                Text {
                                    anchors.verticalCenter: parent.verticalCenter
                                    text: "\u{F06D0}"
                                    font.family: Theme.fontFamily
                                    font.pixelSize: 14
                                    color: win.wColor2
                                }
                                Text {
                                    anchors.verticalCenter: parent.verticalCenter
                                    text: "Favorites"
                                    font.pixelSize: 12
                                    font.bold: true
                                    color: Theme.cPrimary
                                }
                                Text {
                                    anchors.verticalCenter: parent.verticalCenter
                                    text: win.favCollapsed ? "\u{F0B2C}" : "\u{F0B26}"
                                    font.family: Theme.fontFamily
                                    font.pixelSize: 14
                                    color: Theme.cPrimary
                                }
                            }
                            MouseArea {
                                id: favHeaderMa
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: win.favCollapsed = !win.favCollapsed
                            }
                        }
                    }

                    // Top-right of the list frame — multi-select toggle that
                    // morphs into the create-group action (OnSecondary bg +
                    // Primary text) once apps are selected.
                    Rectangle {
                        id: selectBtn
                        visible: win.tab === "launcher" && win.subTab === "apps"
                        anchors.right: parent.right
                        anchors.rightMargin: 8
                        anchors.top: parent.top
                        anchors.topMargin: 8
                        z: 6
                        readonly property bool creating: win.selectMode && win.selectedIds.length > 0
                        width: selectBtnText.implicitWidth + 24
                        height: 28
                        radius: 14
                        color: win.selectMode ? Theme.cOnSecondary
                               : selMa.containsMouse
                                 ? Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g,
                                           Theme.cPrimary.b, 0.10)
                                 : "transparent"
                        border.width: 1
                        border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g,
                                              Theme.cPrimary.b, 0.3)
                        Behavior on color { ColorAnimation { duration: 140 } }
                        Text {
                            id: selectBtnText
                            anchors.centerIn: parent
                            text: selectBtn.creating
                                     ? "\u{F0028} Create (" + win.selectedIds.length + ")"
                                   : win.selectMode ? "\u{F0156} Cancel" : "\u{F012E} Select"
                            font.pixelSize: 11
                            font.bold: selectBtn.creating || win.selectMode
                            color: Theme.cPrimary
                        }
                        MouseArea {
                            id: selMa
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: {
                                win._addToOpen = false
                                if (selectBtn.creating) {
                                    win._dlg = {
                                        open: true, mode: "newgroup",
                                        ids: win.selectedIds.slice(),
                                        title: "New group (" + win.selectedIds.length + " apps)"
                                    }
                                } else if (win.selectMode) {
                                    win.selectMode = false
                                    win.selectedIds = []
                                } else {
                                    win.selectMode = true
                                }
                            }
                        }
                    }

                    // ── Selection-mode actions (left of the Select/Create pill) ──
                    // "Unselect all" clears the selection; "Add to:" opens a popup
                    // listing Favorites + every existing group so the selected apps
                    // can be added without creating a new group. Both show only in
                    // selection mode; the popup mirrors the right-click menu styling
                    // (OnSecondary bg, scrim border, Primary-tinted row hover).
                    Rectangle {
                        id: unselectBtn
                        visible: win.tab === "launcher" && win.subTab === "apps"
                                 && win.selectMode && win.selectedIds.length > 0
                        anchors.right: addToBtn.left
                        anchors.rightMargin: 6
                        anchors.top: parent.top
                        anchors.topMargin: 8
                        z: 6
                        width: unselectText.implicitWidth + 24
                        height: 28
                        radius: 14
                        color: unselectMa.containsMouse
                               ? Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.10)
                               : "transparent"
                        border.width: 1
                        border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.3)
                        Behavior on color { ColorAnimation { duration: 140 } }
                        Text {
                            id: unselectText
                            anchors.centerIn: parent
                            text: "Unselect all"
                            font.pixelSize: 11
                            font.bold: true
                            color: Theme.cPrimary
                        }
                        MouseArea {
                            id: unselectMa
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: win.selectedIds = []
                        }
                    }

                    Rectangle {
                        id: addToBtn
                        visible: win.tab === "launcher" && win.subTab === "apps" && win.selectMode
                        anchors.right: selectBtn.left
                        anchors.rightMargin: 6
                        anchors.top: parent.top
                        anchors.topMargin: 8
                        z: 6
                        opacity: win.selectedIds.length > 0 ? 1 : 0.45
                        width: addToText.implicitWidth + 24
                        height: 28
                        radius: 14
                        color: win._addToOpen ? Theme.cOnSecondary
                               : addToMa.containsMouse
                                 ? Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.10)
                                 : "transparent"
                        border.width: 1
                        border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.3)
                        Behavior on color { ColorAnimation { duration: 140 } }
                        Text {
                            id: addToText
                            anchors.centerIn: parent
                            text: "Add to:  \u{F0140}"
                            font.family: Theme.fontFamily
                            font.pixelSize: 11
                            font.bold: true
                            color: Theme.cPrimary
                        }
                        MouseArea {
                            id: addToMa
                            anchors.fill: parent
                            hoverEnabled: true
                            enabled: win.selectedIds.length > 0
                            cursorShape: Qt.PointingHandCursor
                            onClicked: win.toggleAddTo()
                        }
                    }

                    // Click-away scrim for the "Add to:" popup.
                    MouseArea {
                        id: addToScrim
                        anchors.fill: parent
                        visible: win._addToOpen
                        z: 39
                        onClicked: win._addToOpen = false
                    }

                    // ── "Add to:" popup — Favorites + existing groups ──────
                    Rectangle {
                        id: addToMenu
                        visible: win._addToOpen
                        z: 40
                        anchors.top: addToBtn.bottom
                        anchors.topMargin: 6
                        anchors.right: addToBtn.right
                        width: 220
                        height: Math.min(addToCol.implicitHeight + 12, listFrame.height - 16)
                        radius: 14
                        color: Theme.cOnSecondary
                        border.width: 1
                        border.color: Qt.rgba(Theme.cScrim.r, Theme.cScrim.g, Theme.cScrim.b, 0.5)
                        clip: true

                        Flickable {
                            anchors.fill: parent
                            anchors.margins: 6
                            contentHeight: addToCol.implicitHeight
                            clip: true
                            boundsBehavior: Flickable.StopAtBounds
                            Column {
                                id: addToCol
                                width: parent.width
                                spacing: 0

                                Item {
                                    width: parent.width; height: 22
                                    Text {
                                        anchors.left: parent.left; anchors.leftMargin: 8
                                        anchors.verticalCenter: parent.verticalCenter
                                        text: "Add " + win.selectedIds.length + " app"
                                              + (win.selectedIds.length === 1 ? "" : "s") + " to"
                                        font.pixelSize: 10; font.bold: true
                                        color: Qt.alpha(Theme.cPrimary, 0.7)
                                    }
                                }

                                // Favorites target
                                Rectangle {
                                    width: addToCol.width; height: 30; radius: 8
                                    color: favRowMa.containsMouse
                                           ? Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.14)
                                           : "transparent"
                                    Behavior on color { ColorAnimation { duration: 110 } }
                                    Row {
                                        anchors.left: parent.left; anchors.leftMargin: 8
                                        anchors.verticalCenter: parent.verticalCenter
                                        spacing: 6
                                        Text { anchors.verticalCenter: parent.verticalCenter; text: "\u{F06D0}"; font.family: Theme.fontFamily; font.pixelSize: 13; color: Theme.cPrimary }
                                        Text { anchors.verticalCenter: parent.verticalCenter; text: "Favorites"; font.pixelSize: 12; color: Theme.cOnSurf }
                                    }
                                    MouseArea {
                                        id: favRowMa
                                        anchors.fill: parent
                                        hoverEnabled: true
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: win.addSelectedTo(true, "")
                                    }
                                }

                                Item {
                                    width: addToCol.width; height: 9
                                    visible: addToRepeater.count > 0
                                    Rectangle {
                                        anchors.centerIn: parent
                                        width: parent.width - 12; height: 1
                                        color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.18)
                                    }
                                }

                                Repeater {
                                    id: addToRepeater
                                    model: win._addToGroups
                                    delegate: Rectangle {
                                        required property string modelData
                                        width: addToCol.width; height: 30; radius: 8
                                        color: grpRowMa.containsMouse
                                               ? Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.14)
                                               : "transparent"
                                        Behavior on color { ColorAnimation { duration: 110 } }
                                        Text {
                                            anchors.left: parent.left; anchors.leftMargin: 8
                                            anchors.right: parent.right; anchors.rightMargin: 8
                                            anchors.verticalCenter: parent.verticalCenter
                                            text: modelData
                                            font.pixelSize: 12; color: Theme.cOnSurf
                                            elide: Text.ElideRight
                                        }
                                        MouseArea {
                                            id: grpRowMa
                                            anchors.fill: parent
                                            hoverEnabled: true
                                            cursorShape: Qt.PointingHandCursor
                                            onClicked: win.addSelectedTo(false, modelData)
                                        }
                                    }
                                }
                            }
                        }
                    }

                    // Page area
                    Item {
                        id: pageArea
                        anchors.left: tabPill.right
                        // Uniform 6px gutters on both sides. The hotspot strip is 6px wide
                        // (x=0..6) and the pill sits at x=6 (tabPill.right is 6 collapsed,
                        // 58 expanded), so a constant +6 leftMargin puts the content 6px
                        // clear of the strip's right edge when collapsed and 6px clear of
                        // the pill's right edge when expanded -- matching the 6px right
                        // margin off the listFrame edge in both states.
                        anchors.leftMargin: 6
                        anchors.right: parent.right
                        anchors.rightMargin: 6
                        anchors.top: launcherSubRow.bottom
                        anchors.bottom: parent.bottom
                        anchors.topMargin: 2
                        anchors.bottomMargin: 6

                        // ── Apps page ─────────────────────────────────────
                        Flickable {
                            id: appsFlick
                            anchors.top: parent.top
                            anchors.left: parent.left
                            anchors.leftMargin: 6
                            anchors.right: parent.right
                            anchors.rightMargin: 6
                            anchors.bottom: parent.bottom
                            visible: win.tab === "launcher" && win.subTab === "apps"
                            contentHeight: appsCol.implicitHeight
                            boundsBehavior: Flickable.StopAtBounds
                            clip: true
                            onVisibleChanged: if (visible) contentY = 0

                            Column {
                                id: appsCol
                                width: appsFlick.width
                                spacing: 2

                                // Favorites grid (collapsible via the header
                                // pill in launcherSubRow, collapsed default)
                                Column {
                                    width: parent.width
                                    // Hidden during a search (the filtered grid already
                                    // includes matching favorites, so this would only add
                                    // unfiltered clutter) and in selection mode (the grid
                                    // then lists every app — favorites included — so all are
                                    // selectable in one place).
                                    visible: win.favoriteApps.length > 0
                                             && win.q === "" && !win.selectMode
                                    Grid {
                                        visible: !win.favCollapsed
                                        columns: card.cols
                                        spacing: 2
                                        Repeater {
                                            model: win.favoriteApps
                                            AppTile {
                                                required property var modelData
                                                rec: modelData
                                                groupCtx: ""
                                                fillWidth: (appsFlick.width - (card.cols - 1) * 2) / card.cols
                                            }
                                        }
                                    }
                                    Rectangle {
                                        visible: !win.favCollapsed && win.favoriteApps.length > 0
                                        width: parent.width
                                        height: 1
                                        color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g,
                                                       Theme.cPrimary.b, 0.16)
                                    }
                                }

                                // Main app grid
                                Grid {
                                    id: appsGrid
                                    width: parent.width
                                    columns: card.cols
                                    spacing: 2
                                    Repeater {
                                        model: win.filteredApps
                                        AppTile {
                                            required property var modelData
                                            required property int index
                                            rec: modelData
                                            groupCtx: ""
                                            keyboardFocused: win.focusIdx === index
                                            fillWidth: (appsFlick.width - (card.cols - 1) * 2) / card.cols
                                        }
                                    }
                                }
                            }
                        }

                        // ── Groups page ───────────────────────────────────
                        Flickable {
                            id: groupsFlick
                            anchors.top: parent.top
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.bottom: parent.bottom
                            visible: win.tab === "launcher" && win.subTab === "groups"
                            contentHeight: groupsGrid.implicitHeight + 8
                                           + (win._anyGroupExpanded ? 150 : 0)
                            boundsBehavior: Flickable.StopAtBounds
                            clip: true

                            // Lightbox exit — a click on the empty backdrop
                            // collapses any expanded group.
                            MouseArea {
                                x: 0; y: groupsFlick.contentY
                                width: groupsFlick.width
                                height: groupsFlick.height
                                enabled: win._anyGroupExpanded
                                onClicked: win.expandedGroups = ({})
                            }

                            Grid {
                                id: groupsGrid
                                x: 2; y: 2
                                columns: Math.max(1, Math.floor(
                                    (pageArea.width + 8) / (win.groupCardSize + 8)))
                                spacing: 8
                                Repeater {
                                    model: win.groupCards
                                    delegate: GroupCard {
                                        required property var modelData
                                        cardName: modelData.name
                                        cardApps: modelData.apps
                                    }
                                }
                            }
                            Text {
                                anchors.centerIn: parent
                                visible: win.groupCards.length === 0
                                text: win.q === "" ? "No groups yet — right-click an app to create one"
                                                   : "No matching groups"
                                font.pixelSize: 12
                                color: Theme.cOnSurf
                                opacity: 0.55
                            }
                        }

                        // ── Packages page ─────────────────────────────────
                        PackagesTab {
                            id: packagesTab
                            anchors.fill: parent
                            visible: win.tab === "launcher" && win.subTab === "packages"
                            query: win.pkgQuery
                        }

                        // ── AppImages page ────────────────────────────────
                        AppImagesTab {
                            id: appImagesTab
                            anchors.fill: parent
                            visible: win.tab === "launcher" && win.subTab === "appimages"
                            query: win.query
                        }

                        // ── Clipboard page (Material-You cards + lightbox) ─
                        GridView {
                            id: clipGrid
                            anchors.fill: parent
                            visible: win.tab === "clipboard"
                            clip: true
                            boundsBehavior: Flickable.StopAtBounds
                            model: win.clipFiltered

                            readonly property int gap: 10
                            readonly property int cols: Math.max(2, Math.floor((width + gap) / 210))
                            readonly property real cardW: Math.floor((width - gap * (cols - 1)) / cols)
                            readonly property real cardH: 132

                            topMargin: 6
                            bottomMargin: 6
                            leftMargin: 4
                            rightMargin: 4
                            cellWidth: Math.floor((width - 8) / cols)
                            cellHeight: cardH + gap

                            // Minimal material-you scrollbar (matches PackagesTab.qml)
                            ScrollBar.vertical: ScrollBar {
                                id: clipScroll
                                policy: ScrollBar.AsNeeded
                                contentItem: Rectangle {
                                    implicitWidth: clipScroll.hovered ? 5 : 3
                                    radius: 2
                                    color: clipScroll.hovered ? Theme.cSurfaceTint
                                           : Qt.rgba(Theme.cSurfaceTint.r, Theme.cSurfaceTint.g,
                                                     Theme.cSurfaceTint.b, 0.35)
                                    Behavior on implicitWidth { NumberAnimation { duration: 100 } }
                                    Behavior on color { ColorAnimation { duration: 100 } }
                                }
                                background: Rectangle { color: "transparent" }
                            }

                            delegate: Item {
                                id: clipCell
                                required property var modelData
                                required property int index
                                width: clipGrid.cellWidth
                                height: clipGrid.cellHeight
                                readonly property bool _lifted: clipCell.kbFocused || clipCard.hovered
                                scale: _lifted ? 1.04 : 1.0
                                z: _lifted ? 10 : 0
                                Behavior on scale { NumberAnimation { duration: 150; easing.type: Easing.OutCubic } }

                                readonly property bool isImg: !!modelData.isImage
                                readonly property bool kbFocused: win.focusIdx === index
                                readonly property string thumbPath: {
                                    const _e = ClipboardState.thumbEpoch
                                    return isImg ? ClipboardState.thumbFor(modelData.index) : ""
                                }

                                Component.onCompleted: {
                                    if (isImg) ClipboardState.requestThumb(modelData)
                                }
                                onModelDataChanged: {
                                    if (isImg) ClipboardState.requestThumb(modelData)
                                }

                                Rectangle {
                                    id: clipCard
                                    anchors.centerIn: parent
                                    width: Math.max(120, clipGrid.cellWidth - clipGrid.gap)
                                    height: clipGrid.cardH
                                    radius: 16
                                    clip: true
                                    readonly property bool hovered: clipCardMa.containsMouse || clipExpandMa.containsMouse
                                    color: (clipCell.kbFocused || hovered)
                                           ? Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b,
                                                     clipCell.kbFocused ? 0.16 : 0.11)
                                           : Qt.rgba(Theme.cOnSurf.r, Theme.cOnSurf.g, Theme.cOnSurf.b, 0.06)
                                    border.width: 1
                                    border.color: clipCell.kbFocused ? Theme.cPrimary
                                                : hovered ? Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.45)
                                                : Qt.rgba(Theme.cOnSurf.r, Theme.cOnSurf.g, Theme.cOnSurf.b, 0.10)
                                    Behavior on color { ColorAnimation { duration: 120 } }
                                    Behavior on border.color { ColorAnimation { duration: 120 } }

                                    // Main click area: restore entry to clipboard
                                    MouseArea {
                                        id: clipCardMa
                                        anchors.fill: parent
                                        hoverEnabled: true
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: {
                                            ClipboardState.restore(clipCell.modelData.raw)
                                            win.noteClipCopied()
                                        }
                                    }

                                    // ── Image preview body ──
                                    Item {
                                        anchors.fill: parent
                                        visible: clipCell.isImg

                                        // Rounded-corner thumbnail via GPU MultiEffect mask
                                        // (exact MediaPlayerPopup pattern — zero Canvas, zero full-res decode).
                                        Item {
                                            anchors.fill: parent
                                            visible: win.visible && win.tab === "clipboard"
                                                     && clipThumbImg.status === Image.Ready
                                                     && clipCell.thumbPath !== ""

                                            layer.enabled: true
                                            layer.effect: MultiEffect {
                                                maskEnabled:      true
                                                maskSource:       clipThumbMask
                                                maskThresholdMin: 0.5
                                                maskSpreadAtMin:  1.0
                                            }

                                            Rectangle {
                                                id: clipThumbMask
                                                anchors.fill: parent
                                                radius: 15
                                                color: "white"
                                                opacity: 0
                                                layer.enabled: true
                                            }

                                            Image {
                                                id: clipThumbImg
                                                anchors.fill: parent
                                                source: (win.visible && win.tab === "clipboard" && clipCell.thumbPath !== "")
                                                        ? ("file://" + clipCell.thumbPath) : ""
                                                fillMode: Image.PreserveAspectCrop
                                                asynchronous: true
                                                cache: false
                                                smooth: true
                                                sourceSize.width: 360
                                                sourceSize.height: 240
                                            }
                                        }

                                        // Loading / fallback icon
                                        Text {
                                            anchors.centerIn: parent
                                            visible: !(clipThumbImg.status === Image.Ready && clipCell.thumbPath !== "")
                                            text: "\u{F02E9}"
                                            font.family: Theme.fontFamily
                                            font.pixelSize: 28
                                            color: Theme.cOnSurf
                                            opacity: 0.35
                                        }

                                        // Bottom metadata scrim pill
                                        Rectangle {
                                            anchors.left: parent.left
                                            anchors.right: parent.right
                                            anchors.bottom: parent.bottom
                                            anchors.margins: 8
                                            height: 22
                                            radius: 11
                                            color: Qt.rgba(0, 0, 0, 0.56)
                                            border.width: 1
                                            border.color: Qt.rgba(1, 1, 1, 0.10)
                                            Row {
                                                anchors.centerIn: parent
                                                spacing: 6
                                                Text {
                                                    text: "\u{F02E9}"
                                                    font.family: Theme.fontFamily
                                                    font.pixelSize: 10
                                                    color: Theme.cPrimary
                                                    anchors.verticalCenter: parent.verticalCenter
                                                }
                                                Text {
                                                    text: (clipCell.modelData.imgDims || "image")
                                                        + (clipCell.modelData.imgSize ? " · " + clipCell.modelData.imgSize : "")
                                                    font.pixelSize: 10
                                                    color: "#f2f4f8"
                                                    elide: Text.ElideRight
                                                    anchors.verticalCenter: parent.verticalCenter
                                                }
                                            }
                                        }
                                    }

                                    // ── Text preview body ──
                                    Column {
                                        anchors.fill: parent
                                        anchors.leftMargin: 12
                                        anchors.rightMargin: 12
                                        anchors.topMargin: 10
                                        anchors.bottomMargin: 10
                                        spacing: 6
                                        visible: !clipCell.isImg

                                        // Minimal type badge row (leaves right room for expand icon)
                                        Row {
                                            spacing: 5
                                            Rectangle {
                                                width: 18; height: 18; radius: 9
                                                color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.16)
                                                Text {
                                                    anchors.centerIn: parent
                                                    text: "\u{F0219}"
                                                    font.family: Theme.fontFamily
                                                    font.pixelSize: 10
                                                    color: Theme.cPrimary
                                                }
                                            }
                                            Text {
                                                anchors.verticalCenter: parent.verticalCenter
                                                text: "TEXT"
                                                font.pixelSize: 9
                                                font.weight: Font.DemiBold
                                                font.letterSpacing: 0.8
                                                color: Theme.cOnSurf
                                                opacity: 0.55
                                            }
                                        }

                                        Text {
                                            width: parent.width
                                            height: parent.height - 24
                                            text: clipCell.modelData.text
                                            font.pixelSize: 11
                                            lineHeight: 1.25
                                            color: Theme.cOnSurf
                                            wrapMode: Text.Wrap
                                            elide: Text.ElideRight
                                            maximumLineCount: 5
                                            clip: true
                                        }
                                    }

                                    // ── Top-right circle expand button (U+F0E96) ──
                                    Rectangle {
                                        id: clipExpandBtn
                                        anchors.top: parent.top
                                        anchors.right: parent.right
                                        anchors.margins: 7
                                        width: 24
                                        height: 24
                                        radius: 12
                                        z: 5
                                        color: clipExpandMa.containsMouse
                                               ? Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.88)
                                               : (clipCell.isImg ? Qt.rgba(0, 0, 0, 0.55)
                                                                 : Qt.rgba(Theme.cOnSurf.r, Theme.cOnSurf.g, Theme.cOnSurf.b, 0.12))
                                        border.width: 1
                                        border.color: clipExpandMa.containsMouse
                                                      ? Theme.cPrimary
                                                      : Qt.rgba(1, 1, 1, clipCell.isImg ? 0.22 : 0.10)
                                        opacity: (clipCard.hovered || clipCell.kbFocused || clipExpandMa.containsMouse) ? 1.0 : 0.72
                                        Behavior on color { ColorAnimation { duration: 110 } }
                                        Behavior on opacity { NumberAnimation { duration: 110 } }
                                        Text {
                                            anchors.centerIn: parent
                                            text: "\u{F0E96}"
                                            font.family: Theme.fontFamily
                                            font.pixelSize: 12
                                            color: clipExpandMa.containsMouse
                                                   ? Theme.cOnPrimary
                                                   : (clipCell.isImg ? "#ffffff" : Theme.cOnSurf)
                                        }
                                        MouseArea {
                                            id: clipExpandMa
                                            anchors.fill: parent
                                            hoverEnabled: true
                                            cursorShape: Qt.PointingHandCursor
                                            onClicked: win.openClipLightbox(clipCell.modelData, clipCell.index)
                                        }
                                    }
                                }
                            }

                            Text {
                                anchors.centerIn: parent
                                visible: clipGrid.count === 0
                                text: ClipboardState.failed ? "cliphist not found"
                                      : ClipboardState.loading ? "Loading\u2026"
                                                               : "No clipboard history found"
                                font.pixelSize: 12
                                color: Theme.cOnSurf
                                opacity: 0.55
                            }
                        }

                        // ── Clipboard Lightbox Preview (wallpaper-style) ───
                        Rectangle {
                            id: clipLightbox
                            anchors.fill: parent
                            visible: win.tab === "clipboard" && win.clipLightboxItem !== null
                            color: Qt.rgba(0, 0, 0, 0.74)
                            radius: 18
                            z: 450
                            focus: visible
                            onVisibleChanged: {
                                if (visible) clipLightbox.forceActiveFocus()
                                else if (win.tab === "clipboard") searchInput.forceActiveFocus()
                            }
                            Keys.onEscapePressed: function(e) { win.closeClipLightbox(); e.accepted = true }
                            Keys.onLeftPressed:   function(e) { win.cycleClipLightbox(-1); e.accepted = true }
                            Keys.onRightPressed:  function(e) { win.cycleClipLightbox(1); e.accepted = true }
                            Keys.onUpPressed:     function(e) { win.cycleClipLightbox(-1); e.accepted = true }
                            Keys.onDownPressed:   function(e) { win.cycleClipLightbox(1); e.accepted = true }
                            Keys.onReturnPressed: function(e) {
                                if (win.clipLightboxItem) {
                                    ClipboardState.restore(win.clipLightboxItem.raw)
                                    win.noteClipCopied()
                                }
                                win.closeClipLightbox()
                                e.accepted = true
                            }

                            // Click-away scrim — absorbs hover, clicks, and wheel so cursor
                            // focus never leaks to the cards underneath.
                            MouseArea {
                                anchors.fill: parent
                                hoverEnabled: true
                                acceptedButtons: Qt.AllButtons
                                preventStealing: true
                                onClicked: win.closeClipLightbox()
                                onWheel: function(w) { w.accepted = true }
                            }

                            readonly property var item: win.clipLightboxItem
                            readonly property bool isImg: !!(item && item.isImage)
                            readonly property string imgPath: {
                                const _e = ClipboardState.thumbEpoch
                                return (item && item.isImage) ? ClipboardState.thumbFor(item.index) : ""
                            }

                            Rectangle {
                                id: clipLbCard
                                anchors.centerIn: parent
                                width: Math.min(parent.width - 36, clipLightbox.isImg ? Math.max(360, parent.width - 72) : Math.max(420, parent.width - 100))
                                height: Math.min(parent.height - 32, clipLightbox.isImg ? parent.height - 48 : parent.height - 64)
                                radius: 20
                                color: Qt.rgba(Theme.cSurfMid.r, Theme.cSurfMid.g, Theme.cSurfMid.b, 0.96)
                                border.width: 1
                                border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.35)
                                clip: true

                                // Block clicks/hover from leaking through card to scrim/grid
                                MouseArea {
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    acceptedButtons: Qt.AllButtons
                                    onClicked: {}
                                }

                                ColumnLayout {
                                    anchors.fill: parent
                                    anchors.margins: 14
                                    spacing: 10

                                    // Header row
                                    RowLayout {
                                        Layout.fillWidth: true
                                        spacing: 8
                                        Rectangle {
                                            width: 24; height: 24; radius: 12
                                            color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.16)
                                            Text {
                                                anchors.centerIn: parent
                                                text: clipLightbox.isImg ? "\u{F02E9}" : "\u{F0219}"
                                                font.family: Theme.fontFamily
                                                font.pixelSize: 12
                                                color: Theme.cPrimary
                                            }
                                        }
                                        Text {
                                            Layout.fillWidth: true
                                            text: clipLightbox.isImg
                                                  ? ("Image  " + (clipLightbox.item ? (clipLightbox.item.imgDims + (clipLightbox.item.imgSize ? " · " + clipLightbox.item.imgSize : "")) : ""))
                                                  : "Clipboard Text"
                                            font.pixelSize: 13
                                            font.weight: Font.DemiBold
                                            color: Theme.cOnSurf
                                            elide: Text.ElideRight
                                        }
                                        Text {
                                            visible: win.clipFiltered.length > 0 && win.clipLightboxIdx >= 0
                                            text: (win.clipLightboxIdx + 1) + " / " + win.clipFiltered.length
                                            font.pixelSize: 11
                                            color: Theme.cOnSurf
                                            opacity: 0.6
                                        }
                                        // Copy button
                                        Rectangle {
                                            width: lbCopyRow.implicitWidth + 18
                                            height: 26; radius: 13
                                            color: lbCopyMa.containsMouse
                                                   ? Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.30)
                                                   : Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.18)
                                            border.width: 1
                                            border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.40)
                                            Row {
                                                id: lbCopyRow
                                                anchors.centerIn: parent
                                                spacing: 5
                                                Text {
                                                    text: "\u{F018F}"
                                                    font.family: Theme.fontFamily
                                                    font.pixelSize: 11
                                                    color: Theme.cPrimary
                                                    anchors.verticalCenter: parent.verticalCenter
                                                }
                                                Text {
                                                    text: "Copy"
                                                    font.pixelSize: 11
                                                    color: Theme.cPrimary
                                                    anchors.verticalCenter: parent.verticalCenter
                                                }
                                            }
                                            MouseArea {
                                                id: lbCopyMa
                                                anchors.fill: parent
                                                hoverEnabled: true
                                                cursorShape: Qt.PointingHandCursor
                                                onClicked: {
                                                    if (win.clipLightboxItem) {
                                                        ClipboardState.restore(win.clipLightboxItem.raw)
                                                        win.noteClipCopied()
                                                    }
                                                }
                                            }
                                        }
                                    }

                                    // Preview body
                                    Rectangle {
                                        Layout.fillWidth: true
                                        Layout.fillHeight: true
                                        radius: 14
                                        color: Qt.rgba(0, 0, 0, clipLightbox.isImg ? 0.35 : 0.22)
                                        border.width: 1
                                        border.color: Qt.rgba(Theme.cOnSurf.r, Theme.cOnSurf.g, Theme.cOnSurf.b, 0.08)
                                        clip: true

                                        // Image full view
                                        Image {
                                            anchors.fill: parent
                                            anchors.margins: 10
                                            visible: clipLightbox.isImg
                                            source: clipLightbox.imgPath !== "" ? ("file://" + clipLightbox.imgPath) : ""
                                            fillMode: Image.PreserveAspectFit
                                            asynchronous: true
                                            smooth: true
                                        }

                                        // Full text view (scrollable & selectable)
                                        Flickable {
                                            id: clipLbTextFlick
                                            anchors.fill: parent
                                            anchors.margins: 14
                                            visible: !clipLightbox.isImg
                                            contentWidth: width
                                            contentHeight: clipLbTextEdit.implicitHeight
                                            clip: true
                                            boundsBehavior: Flickable.StopAtBounds
                                            ScrollBar.vertical: ScrollBar {
                                                policy: ScrollBar.AsNeeded
                                                width: 6
                                            }
                                            TextEdit {
                                                id: clipLbTextEdit
                                                width: clipLbTextFlick.width
                                                readOnly: true
                                                selectByMouse: true
                                                wrapMode: TextEdit.Wrap
                                                text: clipLightbox.isImg ? ""
                                                      : (ClipboardState.decodedIndex === (clipLightbox.item ? clipLightbox.item.index : -1) && ClipboardState.decodedText.length > 0
                                                          ? ClipboardState.decodedText
                                                          : (clipLightbox.item ? clipLightbox.item.text : ""))
                                                font.pixelSize: 12
                                                color: Theme.cOnSurf
                                                selectionColor: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.35)
                                                selectedTextColor: Theme.cOnSurf
                                            }
                                        }
                                    }

                                    // Footer navigation (Prev / Hint / Next)
                                    RowLayout {
                                        Layout.fillWidth: true
                                        visible: win.clipFiltered.length > 1
                                        spacing: 8
                                        Rectangle {
                                            width: 28; height: 26; radius: 13
                                            color: lbPrevMa.containsMouse
                                                   ? Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.24)
                                                   : Qt.rgba(Theme.cOnSurf.r, Theme.cOnSurf.g, Theme.cOnSurf.b, 0.08)
                                            Text {
                                                anchors.centerIn: parent
                                                text: "\u{F0141}"
                                                font.family: Theme.fontFamily
                                                font.pixelSize: 13
                                                color: Theme.cOnSurf
                                            }
                                            MouseArea {
                                                id: lbPrevMa
                                                anchors.fill: parent
                                                hoverEnabled: true
                                                cursorShape: Qt.PointingHandCursor
                                                onClicked: win.cycleClipLightbox(-1)
                                            }
                                        }
                                        Text {
                                            Layout.fillWidth: true
                                            horizontalAlignment: Text.AlignHCenter
                                            text: "←/→ navigate  ·  Enter copy  ·  Esc close"
                                            font.pixelSize: 10
                                            color: Theme.cOnSurf
                                            opacity: 0.45
                                        }
                                        Rectangle {
                                            width: 28; height: 26; radius: 13
                                            color: lbNextMa.containsMouse
                                                   ? Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.24)
                                                   : Qt.rgba(Theme.cOnSurf.r, Theme.cOnSurf.g, Theme.cOnSurf.b, 0.08)
                                            Text {
                                                anchors.centerIn: parent
                                                text: "\u{F0142}"
                                                font.family: Theme.fontFamily
                                                font.pixelSize: 13
                                                color: Theme.cOnSurf
                                            }
                                            MouseArea {
                                                id: lbNextMa
                                                anchors.fill: parent
                                                hoverEnabled: true
                                                cursorShape: Qt.PointingHandCursor
                                                onClicked: win.cycleClipLightbox(1)
                                            }
                                        }
                                    }
                                }
                            }
                        }

                        // Copied-feedback pill — mirrors the emoji/glyph copy bar;
                        // shown briefly after a clipboard entry is restored.
                        Rectangle {
                            anchors.bottom: parent.bottom
                            anchors.horizontalCenter: parent.horizontalCenter
                            anchors.bottomMargin: 12
                            visible: win.tab === "clipboard" && win.clipCopied
                            width: clipCopiedLbl.implicitWidth + 28
                            height: clipCopiedLbl.implicitHeight + 10
                            radius: 8
                            color: Qt.rgba(Theme.cInversePrimary.r, Theme.cInversePrimary.g,
                                           Theme.cInversePrimary.b, 0.85)
                            Text {
                                id: clipCopiedLbl
                                anchors.centerIn: parent
                                text: "Copied clipboard item"
                                font.pixelSize: 12
                                color: Theme.cPrimary
                            }
                        }

                        // ── Icons page (Emojis | Glyphs, glyphData.json) ──
                        Item {
                            anchors.fill: parent
                            visible: win.tab === "emoji"

                            Column {
                                id: iconPage
                                anchors.fill: parent
                                spacing: 6

                                // Category buttons — .emoji-cat-btn recipe
                                Row {
                                    spacing: 2
                                    Repeater {
                                        model: win.iconMode === "nerd"
                                               ? win.nerdCats : win.emojiGroups
                                        delegate: Rectangle {
                                            required property var modelData
                                            required property int index
                                            readonly property bool active: win.iconMode === "nerd"
                                                                          ? win.nerdCat === index
                                                                          : win.emojiGroup === index
                                            width: 40; height: 34
                                            radius: 6
                                            color: active ? Qt.rgba(Theme.cInversePrimary.r,
                                                                    Theme.cInversePrimary.g,
                                                                    Theme.cInversePrimary.b, 0.45)
                                                   : catMa.containsMouse
                                                     ? Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g,
                                                               Theme.cPrimary.b, 0.08)
                                                     : "transparent"
                                            Behavior on color { ColorAnimation { duration: 120 } }
                                            Text {
                                                anchors.centerIn: parent
                                                text: modelData.glyph ?? ""
                                                font.family: Theme.fontFamily
                                                font.pixelSize: 22
                                                color: Theme.cPrimary
                                            }
                                            MouseArea {
                                                id: catMa
                                                anchors.fill: parent
                                                hoverEnabled: true
                                                cursorShape: Qt.PointingHandCursor
                                                onClicked: {
                                                    if (win.iconMode === "nerd") win.nerdCat = index
                                                    else win.emojiGroup = index
                                                }
                                            }
                                        }
                                    }
                                }

                                Text {
                                    visible: !win.glyphReady
                                    text: "Loading glyph data\u2026"
                                    font.pixelSize: 12
                                    color: Theme.cOnSurf
                                    opacity: 0.55
                                }

                                // Cell grid (GJS FlowBox: 42px cells)
                                Flickable {
                                    width: parent.width
                                    height: iconPage.height - y
                                    visible: win.glyphReady
                                    contentHeight: iconGridCol.implicitHeight
                                    contentWidth: width
                                    boundsBehavior: Flickable.StopAtBounds
                                    clip: true
                                    Column {
                                        id: iconGridCol
                                        width: parent.width
                                        spacing: 4
                                        Grid {
                                            id: iconGrid
                                            columns: Math.max(6,
                                                       Math.floor(iconGrid.width / 46))
                                            spacing: 4
                                            width: parent.width
                                            Repeater {
                                                // Cap keeps QML responsive on broad
                                                // nerd searches (GJS FlowBox was no
                                                // faster at 10k buttons).
                                                model: win.iconCells.slice(0, 600)
                                                delegate: Rectangle {
                                                    required property var modelData
                                                    required property int index
                                                    readonly property bool kbFocused: win.focusIdx === index
                                                    width: 42; height: 42
                                                    radius: 8
                                                    color: kbFocused
                                                           ? Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g,
                                                                     Theme.cPrimary.b, 0.14)
                                                           : cellMa.containsMouse
                                                             ? Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g,
                                                                       Theme.cPrimary.b, 0.1)
                                                             : "transparent"
                                                    border.width: kbFocused ? 1 : 0
                                                    border.color: Theme.cPrimary
                                                    Behavior on color { ColorAnimation { duration: 100 } }
                                                    Text {
                                                        anchors.centerIn: parent
                                                        text: modelData.c ?? ""
                                                        font.family: win.iconMode === "nerd"
                                                                     ? Theme.fontFamily : ""
                                                        font.pixelSize: win.iconMode === "nerd" ? 30 : 22
                                                        color: Theme.cPrimary
                                                    }
                                                    MouseArea {
                                                        id: cellMa
                                                        anchors.fill: parent
                                                        hoverEnabled: true
                                                        cursorShape: Qt.PointingHandCursor
                                                        onClicked: win.copyGlyph(modelData.c)
                                                        onContainsMouseChanged: {
                                                            const nm = modelData.n ?? ""
                                                            if (containsMouse) win.hoveredIconName = nm
                                                            else if (win.hoveredIconName === nm) win.hoveredIconName = ""
                                                        }
                                                    }
                                                }
                                            }
                                        }
                                        Text {
                                            visible: win.iconCells.length > 600
                                            anchors.horizontalCenter: parent.horizontalCenter
                                            text: (win.iconCells.length - 600)
                                                 + " more \u2014 refine the search"
                                            font.pixelSize: 11
                                            color: Theme.cOnSurf
                                            opacity: 0.55
                                        }
                                    }
                                }
                            }

                            // Hover readout — in-card (no Controls popup, which
                            // would not composite on the override surface): shows
                            // the name of the emoji / glyph under the cursor in the
                            // free top-right corner (the grid scrolls beneath it).
                            Text {
                                anchors.right: parent.right
                                anchors.top: parent.top
                                anchors.rightMargin: 8
                                anchors.topMargin: 6
                                width: Math.min(implicitWidth, Math.round(parent.width / 2))
                                horizontalAlignment: Text.AlignRight
                                visible: win.hoveredIconName !== ""
                                text: win.hoveredIconName
                                font.pixelSize: 11
                                color: Theme.cOnSurf
                                opacity: 0.7
                                elide: Text.ElideLeft
                            }

                            // Copied feedback bar — .emoji-copied-bar recipe
                            Rectangle {
                                anchors.bottom: parent.bottom
                                anchors.horizontalCenter: parent.horizontalCenter
                                anchors.bottomMargin: 4
                                visible: win.copiedChar !== ""
                                width: copiedLbl.implicitWidth + 28
                                height: copiedLbl.implicitHeight + 10
                                radius: 8
                                color: Qt.rgba(Theme.cInversePrimary.r, Theme.cInversePrimary.g,
                                               Theme.cInversePrimary.b, 0.85)
                                Text {
                                    id: copiedLbl
                                    anchors.centerIn: parent
                                    text: win.copiedChar + "  Copied"
                                    font.pixelSize: 12
                                    color: Theme.cPrimary
                                }
                            }
                        }
                        // ── Dormant web-search card (policy OFF) ───────────
                        // Shown on the websearch tab when the SearXNG container is
                        // OFF. Mirrors the GJS dormant workspace: no view is spun up
                        // (spawning a second one would be fatal), the toggle re-arms it.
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
                        // toggle (agentWsToggle) and agentEnsureUp() drive the
                        // one-shot load of win.agentUrl once the loopback server
                        // answers.
                    }
                }

                // ══════════════════════════════════════════════════════════
                //  Context menu overlay (in-card, GJS popover anatomy)
                // ══════════════════════════════════════════════════════════
                Item {
                    id: menuOverlay
                    anchors.fill: parent
                    visible: win._menuOpen
                    z: 50

                    MouseArea {
                        anchors.fill: parent
                        onClicked: win._hideMenu()
                    }

                    Rectangle {
                        id: menuPanel
                        x: win._menuX
                        y: Math.min(win._menuY, Math.max(6, card.height - height - 6))
                        width: 250
                        height: menuCol.implicitHeight + 12
                        radius: 14
                        color: Theme.cOnSecondary
                        border.width: 1
                        border.color: Qt.rgba(Theme.cScrim.r, Theme.cScrim.g,
                                              Theme.cScrim.b, 0.5)
                        clip: true

                        Column {
                            id: menuCol
                            x: 6; y: 6
                            width: parent.width - 12
                            spacing: 0
                            Repeater {
                                model: win._menuRows
                                delegate: Item {
                                    required property var modelData
                                    required property int index
                                    width: menuCol.width
                                    height: modelData.kind === "sep" ? 9
                                          : modelData.kind === "hdr" ? 22 : 30
                                    Rectangle {
                                        anchors.fill: parent
                                        anchors.margins: modelData.kind === "item" ? 1 : 0
                                        radius: 8
                                        visible: modelData.kind === "item"
                                        color: itemMa.containsMouse
                                               ? Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g,
                                                         Theme.cPrimary.b, 0.14)
                                               : "transparent"
                                        Behavior on color { ColorAnimation { duration: 110 } }
                                    }
                                    Text {
                                        visible: modelData.kind === "hdr"
                                        anchors.left: parent.left
                                        anchors.leftMargin: 8
                                        anchors.verticalCenter: parent.verticalCenter
                                        text: modelData.text ?? ""
                                        font.pixelSize: 10
                                        font.bold: true
                                        color: Qt.alpha(Theme.cPrimary, 0.7)
                                    }
                                    Rectangle {
                                        anchors.centerIn: parent
                                        anchors.verticalCenter: undefined
                                        anchors.top: parent.top
                                        anchors.topMargin: 4
                                        width: parent.width - 12
                                        height: 1
                                        visible: modelData.kind === "sep"
                                        color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g,
                                                       Theme.cPrimary.b, 0.18)
                                    }
                                    Row {
                                        visible: modelData.kind === "item"
                                        anchors.left: parent.left
                                        anchors.right: parent.right
                                        anchors.verticalCenter: parent.verticalCenter
                                        anchors.leftMargin: 8
                                        anchors.rightMargin: 8
                                        spacing: 6
                                        Text {
                                            width: parent.width - chevText.implicitWidth - 6
                                            anchors.verticalCenter: parent.verticalCenter
                                            text: modelData.text ?? ""
                                            font.pixelSize: 12
                                            color: Theme.cOnSurf
                                            elide: Text.ElideRight
                                        }
                                        Text {
                                            id: chevText
                                            anchors.verticalCenter: parent.verticalCenter
                                            visible: (modelData.chevron ?? "") !== ""
                                            text: modelData.chevron ?? ""
                                            font.pixelSize: 13
                                            color: Theme.cOnSurf
                                            opacity: 0.6
                                        }
                                    }
                                    MouseArea {
                                        id: itemMa
                                        anchors.fill: parent
                                        enabled: modelData.kind === "item"
                                        hoverEnabled: true
                                        cursorShape: Qt.PointingHandCursor
                                        onEntered: {
                                            if (modelData.kind !== "item") return
                                            win._wsSubKey = ((modelData.chevron ?? "") !== "")
                                                              ? modelData.key : ""
                                        }
                                        onClicked: win._menuActivate(modelData)
                                    }
                                }
                            }
                        }
                    }

                    // "Open on Workspace" sub-panel (New Window / GPU rows)
                    Rectangle {
                        id: wsPanel
                        visible: win._menuOpen && win._wsSubKey !== ""
                        width: 160
                        height: wsCol.implicitHeight + 12
                        x: menuPanel.x + menuPanel.width + 6 + width > card.width
                           ? menuPanel.x - width - 6
                           : menuPanel.x + menuPanel.width + 6
                        y: Math.min(menuPanel.y, card.height - height - 6)
                        radius: 14
                        color: Theme.cOnSecondary
                        border.width: 1
                        border.color: Qt.rgba(Theme.cScrim.r, Theme.cScrim.g,
                                              Theme.cScrim.b, 0.5)

                        Column {
                            id: wsCol
                            x: 6; y: 6
                            width: parent.width - 12
                            Text {
                                width: parent.width
                                text: "Open on Workspace"
                                font.pixelSize: 10
                                font.bold: true
                                horizontalAlignment: Text.AlignHCenter
                                color: Qt.alpha(Theme.cPrimary, 0.7)
                                topPadding: 2; bottomPadding: 4
                            }
                            Rectangle {
                                width: parent.width
                                height: 1
                                color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g,
                                               Theme.cPrimary.b, 0.18)
                            }
                            Repeater {
                                model: 10
                                delegate: Rectangle {
                                    required property int index
                                    width: wsCol.width
                                    height: 28
                                    radius: 8
                                    color: wsMa.containsMouse
                                           ? Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g,
                                                     Theme.cPrimary.b, 0.14)
                                           : "transparent"
                                    Behavior on color { ColorAnimation { duration: 110 } }
                                    Text {
                                        anchors.centerIn: parent
                                        text: "\u2192  WS " + (index + 1)
                                        font.pixelSize: 12
                                        color: Theme.cOnSurf
                                    }
                                    MouseArea {
                                        id: wsMa
                                        anchors.fill: parent
                                        hoverEnabled: true
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: win._wsPick(index + 1)
                                    }
                                }
                            }
                        }
                    }
                }

                // ══════════════════════════════════════════════════════════
                //  Group-name dialog (in-card overlay — keeps exclusive
                //  keyboard focus, no second surface grab chain)
                // ══════════════════════════════════════════════════════════
                Item {
                    id: dlgOverlay
                    anchors.fill: parent
                    visible: win._dlg.open
                    z: 60

                    MouseArea { anchors.fill: parent }
                    Rectangle {
                        anchors.fill: parent
                        color: Qt.alpha(Theme.cScrim, 0.45)
                    }
                    Rectangle {
                        id: dlgBox
                        width: 340
                        height: dlgCol.implicitHeight + 40
                        anchors.centerIn: parent
                        radius: 16
                        color: Theme.cOnSecondary
                        border.width: 1
                        border.color: Qt.rgba(Theme.cScrim.r, Theme.cScrim.g,
                                              Theme.cScrim.b, 0.6)
                        Column {
                            id: dlgCol
                            x: 24; y: 20
                            width: parent.width - 48
                            spacing: 12
                            Text {
                                width: parent.width
                                text: win._dlg.title ?? ""
                                font.pixelSize: 12
                                font.bold: true
                                color: Theme.cOnSurf
                                wrapMode: Text.WordWrap
                            }
                            Rectangle {
                                width: parent.width
                                height: 36
                                radius: Config.launcherSearchRadius
                                color: Qt.rgba(Theme.cOnSurf.r, Theme.cOnSurf.g,
                                               Theme.cOnSurf.b, 0.08)
                                TextInput {
                                    id: dlgInput
                                    anchors.fill: parent
                                    anchors.leftMargin: 10
                                    anchors.rightMargin: 10
                                    verticalAlignment: TextInput.AlignVCenter
                                    clip: true
                                    color: Theme.cOnSurf
                                    font.pixelSize: 13
                                    Text {
                                        anchors.fill: parent
                                        verticalAlignment: Text.AlignVCenter
                                        text: "Group name\u2026"
                                        font: dlgInput.font
                                        color: Theme.cOnSurf
                                        opacity: 0.45
                                        visible: dlgInput.text === ""
                                    }
                                    Keys.onPressed: function(event) {
                                        if (event.key === Qt.Key_Escape) {
                                            win._dlg = { open: false }; event.accepted = true
                                        } else if (event.key === Qt.Key_Return
                                                   || event.key === Qt.Key_Enter) {
                                            win._dlgConfirm(dlgInput.text); event.accepted = true
                                        }
                                    }
                                }
                            }
                            Row {
                                width: parent.width
                                spacing: 8
                                layoutDirection: Qt.RightToLeft
                                Repeater {
                                    model: [{ key: "ok", label: win._dlg.mode === "rename" ? "Rename" : "Create" },
                                            { key: "cancel", label: "Cancel" }]
                                    delegate: Rectangle {
                                        required property var modelData
                                        width: dlgBtnText.implicitWidth + 26
                                        height: 30
                                        radius: 15
                                        color: dlgBtnMa.containsMouse
                                               ? Qt.rgba(Theme.cOnSurf.r, Theme.cOnSurf.g,
                                                         Theme.cOnSurf.b, 0.18)
                                               : Qt.rgba(Theme.cOnSurf.r, Theme.cOnSurf.g,
                                                         Theme.cOnSurf.b, 0.08)
                                        border.width: 1
                                        border.color: Qt.rgba(Theme.cOnSurf.r, Theme.cOnSurf.g,
                                                              Theme.cOnSurf.b, 0.35)
                                        Behavior on color { ColorAnimation { duration: 120 } }
                                        Text {
                                            id: dlgBtnText
                                            anchors.centerIn: parent
                                            text: modelData.label
                                            font.pixelSize: 12
                                            color: Theme.cOnSurf
                                        }
                                        MouseArea {
                                            id: dlgBtnMa
                                            anchors.fill: parent
                                            hoverEnabled: true
                                            cursorShape: Qt.PointingHandCursor
                                            onClicked: {
                                                if (modelData.key === "ok")
                                                    win._dlgConfirm(dlgInput.text)
                                                else
                                                    win._dlg = { open: false }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                        onVisibleChanged: if (visible) {
                            dlgInput.text = win._dlg.initial ?? ""
                            Qt.callLater(function() { dlgInput.forceActiveFocus() })
                        }
                    }
                }
            }

            // ── Page-level helpers ────────────────────────────────────────
            function placeholder() {
                switch (win.tab) {
                case "clipboard": return " Search clipboard\u2026"
                case "emoji":     return win.iconMode === "nerd"
                                      ? " Search glyph\u2026" : " Search emoji\u2026"
                case "websearch": return " Search the web\u2026"
                case "agent":     return " Ask the agent\u2026"
                default:          return win.tab === "launcher" && win.subTab === "packages"
                                        ? " Search packages\u2026"
                                        : win.tab === "launcher" && win.subTab === "appimages"
                                          ? " Search AppImages\u2026"
                                          : " Search applications\u2026"
                }
            }

            readonly property var clipFiltered: {
                const out = []
                const qs = win.q
                for (const e of ClipboardState.entries) {
                    if (qs !== "" && !String(e.text).toLowerCase().includes(qs)) continue
                    out.push(e)
                }
                return out
            }

            readonly property var groupCards: {
                win._entriesEpoch
                const qs = win.q
                const out = []
                for (const name of Object.keys(GroupsState.groups)
                         .sort((a, b) => String(a).localeCompare(String(b)))) {
                    const members = GroupsState.groups[name] ?? []
                    const apps = win.allApps.filter(a => members.includes(a.cls))
                    if (apps.length === 0) continue
                    if (qs !== ""
                        && !apps.some(a => String(a.name).toLowerCase().includes(qs))) continue
                    out.push({ name: name, apps: apps })
                }
                return out
            }

            // The inline (win.focusIdx-driven) list for the active context, or null
            // when the context is a component sub-tab (packages/appimages, which own
            // their selection internally) or has no navigable list (web/agent tabs).
            function _navList() {
                if (win.tab === "launcher") {
                    if (win.subTab === "apps") return win.filteredApps
                } else if (win.tab === "clipboard") {
                    return win.clipFiltered
                } else if (win.tab === "emoji") {
                    return win.iconCells.slice(0, 600)
                }
                return null
            }

            // Column count of the currently shown grid (>1 ⇒ 2D nav), or 1 for a
            // vertical list. Apps grid uses card.cols, the icon grid iconGrid.columns.
            function _gridCols() {
                if (win.tab === "launcher" && win.subTab === "apps") return card.cols
                if (win.tab === "emoji") return iconGrid.columns
                if (win.tab === "clipboard") return clipGrid.cols
                return 1
            }

            // Vertical (Up/Down) navigation. Component sub-tabs (packages/appimages)
            // keep keyboard focus on the launcher field, so route them to the
            // component; grids step a whole row (delta*cols), lists step one item.
            function moveFocus(delta) {
                if (win.tab === "launcher" && win.subTab === "packages") {
                    packagesTab.moveFocus(delta); return
                }
                if (win.tab === "launcher" && win.subTab === "appimages") {
                    appImagesTab.moveFocus(delta); return
                }
                const list = _navList()
                if (!list) return
                const n = list.length
                if (n === 0) return
                const step = Math.max(1, _gridCols())
                let i = win.focusIdx
                if (i === -1) i = delta > 0 ? 0 : n - 1
                else if (win.tab === "clipboard") i = ((i + delta * step) % n + n) % n
                else i = Math.max(0, Math.min(n - 1, i + delta * step))
                win.focusIdx = i
                if (win.tab === "clipboard") clipGrid.positionViewAtIndex(i, GridView.Contain)
            }

            // Horizontal (Left/Right) navigation — grids only. Returns true when it
            // consumed the move; false lets the caller fall through to the text field
            // (so single-column lists keep plain-arrow cursor editing).
            function moveFocusH(delta) {
                if (_gridCols() <= 1) return false
                const list = _navList()
                if (!list || list.length === 0) return false
                const n = list.length
                let i = win.focusIdx
                if (i === -1) i = delta > 0 ? 0 : n - 1
                else if (win.tab === "clipboard") i = ((i + delta) % n + n) % n
                else i = Math.max(0, Math.min(n - 1, i + delta))
                win.focusIdx = i
                if (win.tab === "clipboard") clipGrid.positionViewAtIndex(i, GridView.Contain)
                return true
            }

            function activateCurrent() {
                if (win.tab === "launcher" && win.subTab === "apps") {
                    const list = win.filteredApps
                    const rec = win.focusIdx >= 0 && win.focusIdx < list.length
                                ? list[win.focusIdx] : (list.length > 0 ? list[0] : null)
                    if (rec) { win.launchApp(rec) }
                } else if (win.tab === "launcher" && win.subTab === "packages") {
                    // Enter toggles the focused package row, exactly like a left-click.
                    packagesTab.activateCurrent()
                } else if (win.tab === "launcher" && win.subTab === "appimages") {
                    // Enter launches the focused AppImage, exactly like a left-click.
                    appImagesTab.activateCurrent()
                } else if (win.tab === "clipboard") {
                    const list = win.clipFiltered
                    // Enter keeps the launcher open — same manual-hide policy as click.
                    const rec = win.focusIdx >= 0 && win.focusIdx < list.length
                                ? list[win.focusIdx] : (list.length > 0 ? list[0] : null)
                    if (rec) { ClipboardState.restore(rec.raw); win.noteClipCopied() }
                } else if (win.tab === "emoji") {
                    const rec = win.iconCells[win.focusIdx]
                    if (rec) win.copyGlyph(rec.c)
                }
            }

            function _dlgConfirm(name) {
                name = String(name ?? "").trim()
                const d = win._dlg
                win._dlg = { open: false }
                if (!name) return
                if (d.mode === "rename" && d.group) {
                    GroupsState.renameGroup(d.group, name)
                } else if (d.mode === "newgroup") {
                    GroupsState.addGroup(name, d.ids ?? [])
                    // New groups start collapsed (lightbox expands on click)
                    win.selectMode = false
                    win.selectedIds = []
                    win.subTab = "groups"
                }
            }

            // ══════════════════════════════════════════════════════════════
            //  Inline components
            // ══════════════════════════════════════════════════════════════

            component AppTile: Rectangle {
                id: tile
                required property var rec
                property string groupCtx: ""
                property bool keyboardFocused: false

                // Tiles stretch to fill the row so the apps grid never leaves a ragged
                // right gutter when the tab pill is visible: fixed 90px tiles drop a whole
                // column for only a 52px width loss, opening a ~48px gap. The hosting grid
                // supplies fillWidth (= row width / cols); a standalone tile (context menus)
                // leaves it 0 and keeps the configured fixed width.
                property real fillWidth: 0
                width: fillWidth > 0 ? fillWidth : Config.launcherFixedTileWidth
                height: Config.launcherFixedTileHeight
                radius: 10
                color: tileMa.containsMouse || keyboardFocused
                       ? Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g,
                                 Theme.cPrimary.b, 0.09)
                       : "transparent"
                border.width: keyboardFocused ? 1 : 0
                border.color: Theme.cPrimary
                Behavior on color { ColorAnimation { duration: 110 } }

                // GJS DragSource parity removed — app tiles are click-only now.

                Column {
                    anchors.centerIn: parent
                    anchors.verticalCenterOffset: -3
                    spacing: 4
                    Item {
                        anchors.horizontalCenter: parent.horizontalCenter
                        width: Config.launcherIconSize
                        height: Config.launcherIconSize
                        Image {
                            id: tileIcon
                            anchors.fill: parent
                            source: tile.rec ? win.iconSource(tile.rec) : ""
                            sourceSize: Qt.size(Config.launcherIconSize, Config.launcherIconSize)
                            asynchronous: true   // decode off the GUI thread; the
                            cache: true          // pixmap cache warms before first open
                            fillMode: Image.PreserveAspectFit
                            smooth: true
                        }
                        // Ghost fallback (U+F165D) for unresolved icons —
                        // same recipe as the dock buttons.
                        Text {
                            visible: tileIcon.status !== Image.Ready
                            anchors.centerIn: parent
                            text: "\u200a\u200a\u200a\u200a\u{F165D}\u200a\u200a\u200a\u200a"
                            color: Theme.cSurfaceTint
                            font.family: Theme.fontFamily
                            font.pixelSize: Math.round(Config.launcherIconSize * 0.8)
                        }
                    }
                    Text {
                        anchors.horizontalCenter: parent.horizontalCenter
                        width: tile.width - 6
                        text: tile.rec ? tile.rec.name : ""
                        font.pixelSize: Config.launcherTextFontSize
                        color: tileMa.containsMouse || keyboardFocused
                               ? Theme.cSurfaceTint : Theme.cOnSurf
                        elide: Text.ElideRight
                        horizontalAlignment: Text.AlignHCenter
                    }
                }

                // Running-instance dots (max 2, flush bottom-center)
                Row {
                    id: dotsRow
                    anchors.horizontalCenter: parent.horizontalCenter
                    anchors.bottom: parent.bottom
                    anchors.bottomMargin: 1
                    spacing: 2
                    visible: tile.rec !== null && dotsRow.dots > 0
                    property int dots: Math.min(
                        tile.rec ? win.clientsFor(tile.rec.cls).length : 0, 2)
                    Repeater {
                        model: dotsRow.dots
                        Rectangle {
                            width: 7; height: 7
                            radius: 3.5
                            color: win.wColor3
                        }
                    }
                }

                // Multi-select checkbox — shown in selection mode even while
                // searching, so filtered results carry the same empty/checked
                // indicator as the unfiltered grid.
                Rectangle {
                    visible: win.selectMode
                    width: 18; height: 18
                    radius: 9
                    anchors.top: parent.top
                    anchors.right: parent.right
                    anchors.margins: 3
                    color: tile.rec && win.selectedIds.includes(tile.rec.cls)
                           ? win.wColor3 : Qt.rgba(Theme.cScrim.r, Theme.cScrim.g,
                                                   Theme.cScrim.b, 0.35)
                    border.width: 1
                    border.color: Qt.alpha(Theme.cOnSurf, 0.5)
                    Text {
                        anchors.centerIn: parent
                        visible: tile.rec && win.selectedIds.includes(tile.rec.cls)
                        text: "\u2713"
                        font.pixelSize: 11
                        color: Theme.cOnSurf
                    }
                }

                MouseArea {
                    id: tileMa
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    acceptedButtons: Qt.LeftButton | Qt.RightButton
                    onClicked: function(mouse) {
                        if (!tile.rec) return
                        if (mouse.button === Qt.RightButton) {
                            const pt = tile.mapToItem(card, mouse.x, mouse.y)
                            win._openAppMenu(tile.rec, pt.x, pt.y, tile.groupCtx)
                            return
                        }
                        if (win.selectMode) {
                            const cur = win.selectedIds.slice()
                            const i = cur.indexOf(tile.rec.cls)
                            if (i === -1) cur.push(tile.rec.cls)
                            else cur.splice(i, 1)
                            win.selectedIds = cur
                            return
                        }
                        win.launchApp(tile.rec)
                    }
                }
            }

            component GroupCard: Rectangle {
                id: gcard
                required property string cardName
                required property var cardApps
                readonly property bool expanded: win.expandedGroups[cardName] === true

                // Lightbox: the grid footprint always stays at the collapsed
                // size; the expanded body renders in the foreground expander
                // box, overlapping the collapsed neighbours behind it.
                width: win.groupCardSize
                height: win.groupCardSize
                z: expanded ? 20 : 0
                radius: 14
                color: expanded ? "transparent"
                       : Qt.rgba(Theme.cInversePrimary.r, Theme.cInversePrimary.g,
                                 Theme.cInversePrimary.b, 0.30)
                border.width: 1
                border.color: Qt.rgba(Theme.cScrim.r, Theme.cScrim.g,
                                      Theme.cScrim.b, 0.45)
                Behavior on color { ColorAnimation { duration: 160 } }

                // Lightbox is exclusive — expanding one group collapses the rest.
                function toggle() {
                    const exp = {}
                    if (!expanded) exp[cardName] = true
                    win.expandedGroups = exp
                }

                // Collapsed: 2×2 cluster preview + name
                Column {
                    anchors.centerIn: parent
                    spacing: 6
                    visible: !gcard.expanded
                    Grid {
                        anchors.horizontalCenter: parent.horizontalCenter
                        columns: 2
                        spacing: 6
                        Repeater {
                            model: gcard.cardApps.slice(0, 4)
                            delegate: Item {
                                required property var modelData
                                width: win.groupPrevIcon; height: win.groupPrevIcon
                                Image {
                                    id: prevIcon
                                    anchors.fill: parent
                                    source: win.iconSource(modelData)
                                    sourceSize: Qt.size(win.groupPrevIcon, win.groupPrevIcon)
                                    asynchronous: true
                                    fillMode: Image.PreserveAspectFit
                                    smooth: true
                                }
                                Text {
                                    visible: prevIcon.status !== Image.Ready
                                    anchors.centerIn: parent
                                    text: "\u{F165D}"
                                    color: Theme.cSurfaceTint
                                    font.family: Theme.fontFamily
                                    font.pixelSize: 30
                                }
                            }
                        }
                    }
                    Row {
                        anchors.horizontalCenter: parent.horizontalCenter
                        spacing: 4
                        Text {
                            anchors.verticalCenter: parent.verticalCenter
                            text: "\u{F06D0}"
                            font.family: Theme.fontFamily
                            font.pixelSize: 12
                            color: win.wColor2
                        }
                        Text {
                            anchors.verticalCenter: parent.verticalCenter
                            // Cap + elide long names so they stay inside the square
                            // tile; short names keep their natural (centered) width.
                            width: Math.min(implicitWidth, gcard.width - 44)
                            text: gcard.cardName
                            font.pixelSize: 11
                            font.bold: true
                            color: Theme.cPrimary
                            elide: Text.ElideRight
                        }
                    }
                }

                // Expanded: foreground lightbox box over the neighbours
                Rectangle {
                    id: expander
                    visible: gcard.expanded
                    x: 0; y: 0
                    // Stop at the last icon column — width follows the grid
                    // (max 4 columns), not the whole list frame.
                    width: Math.max(Config.launcherFixedTileWidth * 2 + 10,
                                    gbody.implicitWidth + 16)
                    height: gbody.implicitHeight + 34
                    radius: 14
                    color: Qt.rgba(Theme.cInversePrimary.r, Theme.cInversePrimary.g,
                                   Theme.cInversePrimary.b, 0.92)
                    border.width: 1
                    border.color: Qt.rgba(Theme.cScrim.r, Theme.cScrim.g,
                                          Theme.cScrim.b, 0.45)
                    Behavior on width { NumberAnimation { duration: 160; easing.type: Easing.OutCubic } }

                    Column {
                    id: gbody
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.top: parent.top
                    anchors.margins: 8
                    spacing: 4
                    Row {
                        width: parent.width
                        spacing: 4
                        Text {
                            anchors.verticalCenter: parent.verticalCenter
                            text: "\u{F06D0}"
                            font.family: Theme.fontFamily
                            font.pixelSize: 12
                            color: win.wColor2
                        }
                        Text {
                            anchors.verticalCenter: parent.verticalCenter
                            text: gcard.cardName
                            font.pixelSize: 11
                            font.bold: true
                            color: Theme.cPrimary
                        }
                        Text {
                            anchors.verticalCenter: parent.verticalCenter
                            text: "\u{F0B2C}"
                            font.family: Theme.fontFamily
                            font.pixelSize: 12
                            color: Theme.cPrimary
                        }
                    }
                    Grid {
                        columns: Math.max(2, Math.min(4, gcard.cardApps.length))
                        spacing: 2
                        Repeater {
                            model: gcard.cardApps
                            AppTile {
                                required property var modelData
                                rec: modelData
                                groupCtx: gcard.cardName
                            }
                        }
                    }
                    }

                    // Expanded header click collapses again
                    MouseArea {
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.top: parent.top
                        height: 26
                        cursorShape: Qt.PointingHandCursor
                        onClicked: gcard.toggle()
                        onReleased: {} // no-op: keep drag release from launching
                    }
                    // Expanded card right-click → group menu (header strip)
                    MouseArea {
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.top: parent.top
                        height: 26
                        acceptedButtons: Qt.RightButton
                        hoverEnabled: false
                        onClicked: function(mouse) {
                            const pt = gcard.mapToItem(card, mouse.x, mouse.y)
                            win._openGroupMenu(gcard.cardName, pt.x, pt.y)
                        }
                    }
                }

                MouseArea {
                    anchors.fill: parent
                    acceptedButtons: Qt.LeftButton | Qt.RightButton
                    enabled: !gcard.expanded
                    cursorShape: Qt.PointingHandCursor
                    onClicked: function(mouse) {
                        if (mouse.button === Qt.RightButton) {
                            const pt = gcard.mapToItem(card, mouse.x, mouse.y)
                            win._openGroupMenu(gcard.cardName, pt.x, pt.y)
                            return
                        }
                        gcard.toggle()
                    }
                }
            }
        }
    }
}
