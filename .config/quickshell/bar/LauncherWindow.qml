import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import QtCore
import Quickshell
import Quickshell.Wayland
import Quickshell.Hyprland
import Quickshell.Io
import QtQuick.Effects

// ═══════════════════════════════════════════════════════════════════════════
//  LauncherWindow.qml — qs port of GJS hyprcandydock/app-launcher.js. (DELETED)
//
//  Full-screen transparent overlay surface (ns hyprcandy-launcher, Overlay
//  layer, exclusive keyboard) with the launcher card anchored to the dock
//  edge — click-outside backdrop dismisses the launcher, but clicks landing
//  INSIDE the card (empty padding) no longer fall through to close it +
//  GJS geometry contract:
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

            property bool _everVisible: false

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
                Qt.callLater(function() { searchInput.forceActiveFocus() })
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
            Connections {
                target: HCCLauncherState
                function onActiveTabChanged() {
                    if (win.tab === HCCLauncherState.activeTab) return
                    // An external tab request (keybind / IPC open(tab) / tab-file)
                    // arriving while the launcher is ALREADY shown must run the same
                    // switchTab() the tabPill buttons use (reset query, refresh the
                    // target tab). When still hidden, onVisibleChanged owns the boot
                    // refresh, so just mirror the tab.
                    if (win.visible) win.switchTab(HCCLauncherState.activeTab)
                    else win.tab = HCCLauncherState.activeTab
                }
            }
            onVisibleChanged: {
                if (visible) {
                    if (win.tab === "emoji") glyphIdleRelease.stop()
                    if (!win._everVisible) win._everVisible = true
                    // Keyboard focus comes from the tab-gated mode plus the
                    // forceActiveFocus() call below; there is no layershell
                    // focusWindow() method (calling it threw a TypeError).
                    win.query = ""; searchInput.text = ""
                    win.focusIdx = -1
                    win._hideMenu()
                    win._dlg = { open: false }
                    win.selectMode = false; win.selectedIds = []; win._addToOpen = false
                    win.tab = HCCLauncherState.activeTab
                    if (win.tab === "clipboard") ClipboardState.refresh()
                    if (win.tab === "emoji") win.ensureGlyphData()
                    Qt.callLater(function() { searchInput.forceActiveFocus() })
                }
                // Hidden: release the heavy glyph arrays after an idle cooldown.
                else {
                    if (win.glyphReady) glyphIdleRelease.restart()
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

            // ── Backdrop: click OUTSIDE the card dismisses ────────────────
            // Full-screen transparent surface. Clicks on the true backdrop (the
            // region outside the card) close the launcher. Clicks that land
            // INSIDE the card are swallowed by cardClickCatcher so empty panel
            // padding no longer falls through to this handler.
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

                // Interior click catcher. The card is a plain Rectangle, so a
                // click on empty padding (between the search row, pill, and list
                // frame) used to fall THROUGH the card subtree to the full-screen
                // `backdrop`, closing the launcher on an inside click. This
                // transparent MouseArea sits UNDER all real content (declared
                // first; searchRow/listFrame/buttons stack above it and keep
                // their own clicks) but ABOVE the backdrop, so interior padding
                // is absorbed and only genuine outside clicks reach `backdrop`.
                MouseArea { id: cardClickCatcher; anchors.fill: parent }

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
                                // Launcher runs on the software renderer (QT_QUICK_BACKEND=software,
                                // see launcher-shell.qml): a layered Item with a MultiEffect mask
                                // renders NOTHING there, so the rounded-thumb layer must be GPU-only.
                                readonly property bool _sw: GraphicsInfo.api === GraphicsInfo.Software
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

                                        // Rounded-corner thumbnail.
                                        // GPU: MultiEffect alpha mask on the Image -> true
                                        //      transparent corners (MediaPlayerPopup/MediaDisc).
                                        // Software (QT_QUICK_BACKEND=software, launcher-shell.qml):
                                        //      a layered Item + MultiEffect renders NOTHING, so the
                                        //      Image is hidden and the thumbnail is drawn directly by
                                        //      a Canvas via loadImage + rounded-rect ctx.clip() +
                                        //      drawImage (MediaDisc swArtCanvas pattern) -> genuinely
                                        //      transparent rounded corners that reveal the card behind,
                                        //      at the same radius (15) as the text cards.
                                        Item {
                                            anchors.fill: parent
                                            visible: win.visible && win.tab === "clipboard"
                                                     && clipCell.thumbPath !== ""
                                                     && (clipCell._sw ? clipThumbSw._ready
                                                                      : clipThumbImg.status === Image.Ready)

                                            Rectangle {
                                                id: clipThumbMask
                                                anchors.fill: parent
                                                radius: 15
                                                color: "white"
                                                opacity: 0
                                                layer.enabled: !clipCell._sw
                                            }

                                            // GPU path: masked to the rounded rect.
                                            Image {
                                                id: clipThumbImg
                                                anchors.fill: parent
                                                visible: !clipCell._sw
                                                source: (win.visible && win.tab === "clipboard" && clipCell.thumbPath !== "")
                                                        ? ("file://" + clipCell.thumbPath) : ""
                                                fillMode: Image.PreserveAspectCrop
                                                asynchronous: true
                                                cache: false
                                                smooth: true
                                                sourceSize.width: 360
                                                sourceSize.height: 240
                                                layer.enabled: !clipCell._sw
                                                layer.effect: MultiEffect {
                                                    maskEnabled:      true
                                                    maskSource:       clipThumbMask
                                                    maskThresholdMin: 0.5
                                                    maskSpreadAtMin:  1.0
                                                }
                                            }

                                            // Software path: transparent rounded thumbnail drawn via
                                            // Canvas.loadImage + rounded-rect clip (MediaDisc swArtCanvas).
                                            Canvas {
                                                id: clipThumbSw
                                                anchors.fill: parent
                                                visible: clipCell._sw && clipCell.thumbPath !== ""
                                                antialiasing: true
                                                property string _src: ""
                                                property bool _ready: false
                                                property real _iw: 0
                                                property real _ih: 0
                                                function _sync() {
                                                    const u = (win.visible && win.tab === "clipboard"
                                                               && clipCell.thumbPath !== "")
                                                              ? ("file://" + clipCell.thumbPath) : ""
                                                    if (!clipCell._sw || !u) { _src = ""; _ready = false; return }
                                                    if (_src !== u) {
                                                        _src = u
                                                        _ready = isImageLoaded(u)
                                                        if (!_ready) loadImage(u)
                                                    } else if (!_ready && isImageLoaded(u)) {
                                                        _ready = true
                                                    }
                                                    const d = (clipCell.modelData.imgDims || "").split("x")
                                                    _iw = parseFloat(d[0]) || 0
                                                    _ih = parseFloat(d[1]) || 0
                                                    if (_ready) Qt.callLater(requestPaint)
                                                }
                                                Component.onCompleted: _sync()
                                                onVisibleChanged: if (visible) _sync()
                                                onWidthChanged: if (visible) Qt.callLater(requestPaint)
                                                onHeightChanged: if (visible) Qt.callLater(requestPaint)
                                                onImageLoaded: if (_src && isImageLoaded(_src)) { _ready = true; Qt.callLater(requestPaint) }
                                                Connections {
                                                    target: clipCell
                                                    function onThumbPathChanged() { clipThumbSw._sync() }
                                                }
                                                onPaint: {
                                                    const ctx = getContext("2d")
                                                    ctx.reset()
                                                    if (!_src || !isImageLoaded(_src) || width <= 0 || height <= 0) return
                                                    const r = Math.min(15, width / 2, height / 2)
                                                    // rounded-rect clip path
                                                    ctx.beginPath()
                                                    ctx.moveTo(r, 0)
                                                    ctx.lineTo(width - r, 0)
                                                    ctx.quadraticCurveTo(width, 0, width, r)
                                                    ctx.lineTo(width, height - r)
                                                    ctx.quadraticCurveTo(width, height, width - r, height)
                                                    ctx.lineTo(r, height)
                                                    ctx.quadraticCurveTo(0, height, 0, height - r)
                                                    ctx.lineTo(0, r)
                                                    ctx.quadraticCurveTo(0, 0, r, 0)
                                                    ctx.closePath()
                                                    ctx.clip()
                                                    // PreserveAspectCrop: scale to cover + centre; clip trims overflow
                                                    let dw = width, dh = height, dx = 0, dy = 0
                                                    if (_iw > 0 && _ih > 0) {
                                                        const sc = Math.max(width / _iw, height / _ih)
                                                        dw = _iw * sc; dh = _ih * sc
                                                        dx = (width - dw) / 2; dy = (height - dh) / 2
                                                    }
                                                    ctx.drawImage(_src, dx, dy, dw, dh)
                                                }
                                            }
                                        }

                                        // Loading / fallback icon
                                        Text {
                                            anchors.centerIn: parent
                                            visible: !(clipCell.thumbPath !== ""
                                                       && (clipCell._sw ? clipThumbSw._ready
                                                                       : clipThumbImg.status === Image.Ready))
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
                                // FIXED geometry for both text and image entries so the preview
                                // card never resizes / shifts when cycling between them (previously
                                // width & height branched on clipLightbox.isImg).
                                width: Math.min(parent.width - 36, Math.max(360, parent.width - 72))
                                height: Math.min(parent.height - 32, parent.height - 48)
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
