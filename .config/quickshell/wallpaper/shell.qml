// ~/.config/quickshell/wallpaper/shell.qml
// Quickshell wallpaper picker — launch with: qs -c wallpaper
//
// Keybinds:  ←/→/↑/↓  navigate   Enter  apply   Esc  close
// Mouse:     click to apply   scroll to navigate   click backdrop to close

pragma ComponentBehavior: Bound

import Quickshell
import Quickshell.Wayland
import Quickshell.Io
import Quickshell.Hyprland
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import QtQuick.Effects
import Qt.labs.settings 1.1

ShellRoot {
    id: root

    // ── Matugen colors ──────────────────────────────────────────────────────────
    // FileView watches ~/.cache/quickshell/wallpaper/MatugenColors.qml (outside
    // the QS config dir) so matugen rewrites never trigger a hot-reload.
    // onTextChanged fires live whenever the file changes → instant color update.
    property string _m3primary:                 ""
    property string _m3primaryFixedDim:         ""
    property string _m3onPrimary:               ""
    property string _m3onSecondary:             ""
    property string _m3secondary:               ""
    property string _m3secondaryContainer:      ""
    property string _m3onSecondaryContainer:    ""
    property string _m3background:              ""
    property string _m3surfaceContainer:        ""
    property string _m3surfaceContainerHigh:    ""
    property string _m3surfaceTint:             ""
    property string _m3onSurface:               ""
    property string _m3onSurfaceVariant:        ""
    property string _m3outline:                 ""
    property string _m3outlineVariant:          ""
    property string _m3inversePrimary:          ""
    property var _m3map: ({})

    // Derived semantic colors
    readonly property color cBg:        Qt.color(_m3background)
    readonly property color cSurfTint:  Qt.color(_m3surfaceTint)
    readonly property color cSurfHi:    Qt.color(_m3surfaceContainer)
    readonly property color cSurfHiHi:  Qt.color(_m3surfaceContainerHigh)
    readonly property color cOnSurface: Qt.color(_m3onSurface)
    readonly property color cOnSurfVar: Qt.color(_m3onSurfaceVariant)
    readonly property color cPrimary:   Qt.color(_m3primary)
    readonly property color cPrimaryFixedDIm: Qt.color(_m3primaryFixedDim)
    readonly property color cOnPrimary: Qt.color(_m3onPrimary)
    readonly property color cSecCont:   Qt.color(_m3secondaryContainer)
    readonly property color cOnSecCont: Qt.color(_m3onSecondaryContainer)
    readonly property color cSecondary:   Qt.color(_m3secondary)
    readonly property color cOnSecondary: Qt.color(_m3onSecondary)
    readonly property color cOutline:   Qt.color(_m3outline)
    readonly property color cOutlineVar:Qt.color(_m3outlineVariant)
    readonly property color cInvPrimary:Qt.color(_m3inversePrimary)
    readonly property color cPanelBg: Qt.rgba(
        Qt.color(_m3inversePrimary).r,
        Qt.color(_m3inversePrimary).g,
        Qt.color(_m3inversePrimary).b, 0.3)
    readonly property color cScrim: Qt.rgba(
        Qt.color(_m3onSecondary).r,
        Qt.color(_m3onSecondary).g,
        Qt.color(_m3onSecondary).b, 0.55)

    function parseColors(text) {
        const re = /property color (\w+): "(#[0-9a-fA-F]+)"/g
        let m; const map = ({})
        while ((m = re.exec(text)) !== null) {
            const key = m[1], val = m[2]
            map[key] = val
            switch (key) {
                case "m3primary":             root._m3primary = val; break
                case "_m3primaryFixedDim":    root._m3primaryFixedDim = val; break
                case "m3onPrimary":           root._m3onPrimary = val; break
                case "m3onSecondary":         root._m3onSecondary = val; break
                case "m3secondary":           root._m3secondary = val; break
                case "m3secondaryContainer":  root._m3secondaryContainer = val; break
                case "m3onSecondaryContainer":root._m3onSecondaryContainer = val; break
                case "m3background":          root._m3background = val; break
                case "m3surfaceContainer":    root._m3surfaceContainer = val; break
                case "m3surfaceContainerHigh":root._m3surfaceContainerHigh = val; break
                case "m3onSurface":           root._m3onSurface = val; break
                case "m3surfaceTint":         root._m3surfaceTint = val; break
                case "m3onSurfaceVariant":    root._m3onSurfaceVariant = val; break
                case "m3outline":             root._m3outline = val; break
                case "m3outlineVariant":      root._m3outlineVariant = val; break
                case "m3inversePrimary":      root._m3inversePrimary = val; break
            }
        }
        root._m3map = map
    }

    FileView {
        id: colorFile
        path: (Quickshell.env("XDG_CACHE_HOME") || (Quickshell.env("HOME") + "/.cache")) +
              "/quickshell/wallpaper/MatugenColors.qml"
        watchChanges: true
        onFileChanged: reload()          // re-read when matugen rewrites the file
        onLoaded: root.parseColors(text()) // text() is a function; fires on initial load + after reload()
    }

    // ── Wallust palette (mirrors the bar's wallust colour source) ─────────────
    property var _wallust: ({})
    function parseWallust(text) {
        const re = /property color (\w+): "(#[0-9a-fA-F]+)"/g
        let m; const o = ({})
        while ((m = re.exec(text)) !== null) o[m[1]] = m[2]
        root._wallust = o
    }
    FileView {
        path: (Quickshell.env("XDG_CACHE_HOME") || (Quickshell.env("HOME") + "/.cache")) +
              "/quickshell/wallpaper/WallustColors.qml"
        watchChanges: true
        onFileChanged: reload()
        onLoaded: root.parseWallust(text())
    }

    // ── Bar-border mirror (reads the shared bar conf so the panel matches) ────
    property int    barBorderWidth: 1
    property real   barBorderAlpha: 0.25
    property string _bbMode:       "wallust"
    property string _bbWallustVar: "$color0"
    property string _bbMatugenVar: "$primary_fixed_dim"
    function parseBarBorderConf(text) {
        const g = k => { const m = text.match(new RegExp("^" + k + "=(.*)$", "m")); return m ? m[1].trim() : "" }
        const w = g("barBorderWidth"), a = g("barBorderAlpha")
        if (w !== "") root.barBorderWidth = parseInt(w)
        if (a !== "") root.barBorderAlpha = parseFloat(a)
        if (g("barBorderMode"))       root._bbMode = g("barBorderMode")
        if (g("barBorderWallustVar")) root._bbWallustVar = g("barBorderWallustVar")
        if (g("barBorderVar"))        root._bbMatugenVar = g("barBorderVar")
    }
    FileView {
        path: Quickshell.env("HOME") + "/.config/hyprcandy/hyprcandy-bar.conf"
        watchChanges: true
        onFileChanged: reload()
        onLoaded: root.parseBarBorderConf(text())
    }
    readonly property color barBorderColor: {
        if (_bbMode === "wallust") {
            const key = "m3" + _bbWallustVar.replace(/^\$/, "")
            return Qt.color(_wallust[key] || _wallust["m3color7"] || "#000000")
        }
        const name = "m3" + _bbMatugenVar.replace(/^\$/, "").replace(/_(\w)/g, (mm, c) => c.toUpperCase())
        return Qt.color(_m3map[name] || _m3map["m3primary"] || "#888888")
    }

    // ── Rounding (mirrors Appearance.qml) ────────────────────────────────────
    readonly property int rSm:   12
    readonly property int rLg:   23
    readonly property int rFull: 9999

    // ── App state ─────────────────────────────────────────────────────────────
    property string wallpaperDir:    appSettings.wallpaperDir !== ""
                                         ? appSettings.wallpaperDir
                                         : (Quickshell.env("HOME") + "/Pictures/Wallhaven")
    property string currentWallpaper:""
    property string searchText:      ""
    property int    focusedIdx:      0
    property var    allWallpapers:   []
    property var    filtered:        []
    property string lightboxPath:    ""
    property var    lightboxWh:      null   // Wallhaven modelData when previewing a remote item; null for local
    property bool   sidebarOpen:     false

    // ── Sidebar directory browsing state ─────────────────────────────────────
    property string sidebarPath:     appSettings.wallpaperDir !== ""
                                         ? _parentOf(appSettings.wallpaperDir)
                                         : (Quickshell.env("HOME") + "/Pictures/Wallhaven")
    property var    sidebarDirs:     []
    property string sidebarFilter:   ""
    property bool   sidebarEditing:  false
    readonly property var sidebarFiltered: {
        const q = sidebarFilter.trim().toLowerCase()
        if (!q) return sidebarDirs
        return sidebarDirs.filter(function(d) {
            return d.split('/').pop().toLowerCase().indexOf(q) >= 0
        })
    }

    function _parentOf(p) {
        if (!p) return Quickshell.env("HOME")
        const s = p.endsWith("/") ? p.slice(0, -1) : p
        const idx = s.lastIndexOf("/")
        return idx > 0 ? s.substring(0, idx) : "/"
    }

    // ── Settings persistence ──────────────────────────────────────────────────
    Settings {
        id: appSettings
        category: "wp-picker-v3"
        property string wallpaperDir:   ""
        property string sortMode:       "name"
        property string subfoldersMode: "All"
        property string fillMode:       "crop"
        property string transType:      "any"
        property string transAngle:     "0"
        property string transDuration:  "2"
        property string transStep:      "90"
        property string transFps:       "60"
    }

    property string sortMode:       appSettings.sortMode
    property string subfoldersMode: appSettings.subfoldersMode
    property string fillMode:       appSettings.fillMode
    property string transType:      appSettings.transType
    property string transAngle:     appSettings.transAngle
    property string transDuration:  appSettings.transDuration
    property string transStep:      appSettings.transStep
    property string transFps:       appSettings.transFps

    // ── Sync picker settings → wallpaper.ini ─────────────────────────────────
    // wallpaper-cycle.sh reads transition/resize settings from wallpaper.ini so
    // it always uses the exact same values the picker is configured to apply.
    // We write on every change so ini stays in sync without a full restart.
    Process {
        id: iniSyncProc
        property string _cmd: "true"
        command: ["bash", "-c", iniSyncProc._cmd]
        running: false
        onExited: running = false
    }

    function _syncIni() {
        const cfg = "${XDG_CONFIG_HOME:-$HOME/.config}/wallpaper/wallpaper.ini"
        // fillMode is the picker's name; awww calls it 'crop'. Map it cleanly.
        const resizeMap = { "crop": "crop", "fill": "crop", "fit": "fit", "stretch": "stretch", "no": "no" }
        const resize = resizeMap[root.fillMode] || "crop"
        // For each key, sed-replace if present or append if missing.
        const keys = {
            awww_resize:           resize,
            awww_transition_type:  root.transType,
            awww_transition_step:  root.transStep,
            awww_transition_angle: root.transAngle,
            awww_transition_duration: root.transDuration,
            awww_transition_fps:   root.transFps,
        }
        let script = `CFG="${cfg}"\n`
        script += `mkdir -p "$(dirname "$CFG")"\n`
        script += `[[ ! -f "$CFG" ]] && { printf '[Settings]\\n' > "$CFG"; }\n`
        for (const [k, v] of Object.entries(keys)) {
            script += `if grep -qE "^\\s*${k}\\s*=" "$CFG"; then\n`
            script += `  sed -i "s|^${k}\\s*=.*|${k} = ${v}|" "$CFG"\n`
            script += `else\n`
            script += `  echo "${k} = ${v}" >> "$CFG"\n`
            script += `fi\n`
        }
        if (!iniSyncProc.running) {
            iniSyncProc._cmd = script
            iniSyncProc.running = true
        }
    }

    onFillModeChanged:      Qt.callLater(_syncIni)
    onTransTypeChanged:     Qt.callLater(_syncIni)
    onTransStepChanged:     Qt.callLater(_syncIni)
    onTransAngleChanged:    Qt.callLater(_syncIni)
    onTransDurationChanged: Qt.callLater(_syncIni)
    onTransFpsChanged:      Qt.callLater(_syncIni)

    // ── File scanning ─────────────────────────────────────────────────────────
    Component.onCompleted: {
        initWallpaperReader.running = true
        whScanDownloadedProc.running = true
        if (wallpaperDir) scanDir()
        // Sync current picker settings to ini on first launch
        Qt.callLater(_syncIni)
    }
    onWallpaperDirChanged:  { if (wallpaperDir) scanDir() }
    onSearchTextChanged:    applyFilter()
    onSortModeChanged:      sortAndFilter()

    Process {
        id: initWallpaperReader
        command: ["bash", "-c", "grep -E '^wallpaper\\s*=' \"${XDG_CONFIG_HOME:-$HOME/.config}/wallpaper/wallpaper.ini\" 2>/dev/null | head -n1 | cut -d'=' -f2-"]
        stdout: SplitParser {
            onRead: function(line) {
                const trimmed = line.trim()
                if (trimmed) {
                    const home = Quickshell.env("HOME")
                    root.currentWallpaper = trimmed.replace(/^~/, home)
                }
            }
        }
    }

    function scanDir() {
        scanProc._buf = []
        if (scanProc.running) scanProc.running = false
        Qt.callLater(function() { scanProc.running = true })
    }

    function sortAndFilter() {
        if (sortMode === "random") {
            var arr = allWallpapers.slice()
            for (var i = arr.length - 1; i > 0; i--) {
                var j = Math.floor(Math.random() * (i + 1))
                var tmp = arr[i]; arr[i] = arr[j]; arr[j] = tmp
            }
            allWallpapers = arr
        } else {
            allWallpapers = allWallpapers.slice().sort(function(a, b) {
                return a.split('/').pop().localeCompare(
                    b.split('/').pop(), undefined, { sensitivity: 'base' })
            })
        }
        applyFilter()
    }

    function applyFilter() {
        const q = searchText.trim().toLowerCase()
        filtered = q
            ? allWallpapers.filter(function(p) {
                  return p.split('/').pop().toLowerCase().includes(q)
              })
            : allWallpapers.slice()
        if (focusedIdx >= filtered.length)
            focusedIdx = Math.max(0, filtered.length - 1)
        // After any filter update (scan, search, sort) ensure the thumb pipeline
        // is draining. GridView may recycle existing delegates rather than
        // recreating them, so Component.onCompleted doesn't always re-fire.
        Qt.callLater(root._thumbDrain)
    }

    Process {
        id: scanProc
        property var _buf: []
        command: root.wallpaperDir ? [
            "bash", "-c",
            "find \"$1\" " +
            (root.subfoldersMode === "All" ? "" : "-maxdepth 1 ") +
            "-type f \\( -iname '*.jpg' -o -iname '*.jpeg' -o -iname '*.png' " +
            "-o -iname '*.webp' -o -iname '*.gif' -o -iname '*.bmp' \\) -print",
            "--", root.wallpaperDir
        ] : ["bash", "-c", "exit 0"]
        stdout: SplitParser {
            splitMarker: "\n"
            onRead: function(line) {
                const t = line.trim()
                if (t) scanProc._buf.push(t)
            }
        }
        onRunningChanged: if (running) _buf = []
        onExited: function() {
            root.allWallpapers = _buf.slice().sort(function(a, b) {
                return a.split('/').pop().localeCompare(
                    b.split('/').pop(), undefined, { sensitivity: 'base' })
            })
            if (root.sortMode === "random") root.sortAndFilter()
            else root.applyFilter()
        }
    }

    // ── Sidebar directory listing ─────────────────────────────────────────────
    function scanSidebarDirs(path) {
        sidebarProc._buf = []
        sidebarProc._path = path
        if (sidebarProc.running) sidebarProc.running = false
        Qt.callLater(function() { sidebarProc.running = true })
    }

    onSidebarOpenChanged: {
        if (sidebarOpen) scanSidebarDirs(root.sidebarPath)
    }

    Process {
        id: sidebarProc
        property var    _buf:  []
        property string _path: ""
        command: _path ? [
            "bash", "-c",
            "find \"$1\" -maxdepth 1 -mindepth 1 -type d -not -name '.*' -print | sort",
            "--", _path
        ] : ["bash", "-c", "exit 0"]
        stdout: SplitParser {
            splitMarker: "\n"
            onRead: function(line) {
                const t = line.trim()
                if (t) sidebarProc._buf.push(t)
            }
        }
        onRunningChanged: if (running) _buf = []
        onExited: function() {
            root.sidebarDirs = _buf.slice()
        }
    }

    // ── Multi-monitor wallpaper target ────────────────────────────────────────
    property string selectedMonitor: "all"
    readonly property string selectedMonitorOutput: {
        if (selectedMonitor === "all" || Quickshell.screens.length <= 1) return "all"
        const idx = parseInt(selectedMonitor)
        if (!isNaN(idx) && Quickshell.screens[idx]) return Quickshell.screens[idx].name
        return selectedMonitor
    }

    // ── Animation popup state ─────────────────────────────────────────────────
    property bool animPopupOpen: false

    // ── Wallhaven state & download pipeline ───────────────────────────────────
    property string activeTab: "local" // "local" | "wallhaven"
    // ── Bing daily wallpaper (state shared with the always-on bar via a marker file) ──
    readonly property string _home: Quickshell.env("HOME")
    property bool bingEnabled: false
    readonly property string _bingMarker: _home + "/.config/hyprcandy/bing-enabled"
    readonly property string _bingScript: _home + "/.config/quickshell/wallpaper/wallpaper-bing.sh"
    function toggleBing() {
        root.bingEnabled = !root.bingEnabled
        bingCtlProc._cmd = root.bingEnabled
            ? "mkdir -p \"$(dirname " + JSON.stringify(root._bingMarker) + ")\"; touch " + JSON.stringify(root._bingMarker) + "; setsid bash " + JSON.stringify(root._bingScript) + " --force >/dev/null 2>&1 < /dev/null &"
            : "rm -f " + JSON.stringify(root._bingMarker)
        bingCtlProc.running = true
    }
    Process {
        id: bingCtlProc
        property string _cmd: ""
        command: ["bash", "-c", _cmd]
        running: false
    }
    Process {
        id: bingFlagRead
        command: ["bash", "-c", "test -e " + JSON.stringify(root._bingMarker) + " && echo 1 || echo 0"]
        stdout: SplitParser { splitMarker: "\n"; onRead: function(l){ const t=l.trim(); if(t==="0"||t==="1") root.bingEnabled=(t==="1") } }
        Component.onCompleted: running = true
    }
    property string wallhavenQuery: ""
    property var    wallhavenResults: []
    property bool   wallhavenLoading: false
    property string wallhavenError: ""
    property var    wallhavenDownloading: ({})
    property var    wallhavenDownloaded: ({})
    property bool   wallhavenGifOnly: false   // animated/GIF filter
    property string wallhavenRatio: "all"     // "all" | "16x9" | "16x10" | "21x9" | "32x9" | "9x16" | "4x3" | "1x1"
    property bool   ratioPopupOpen: false

    // Pagination: the Wallhaven API returns 24 items per page and meta.last_page
    // can run into the thousands, so we track which page is loaded and append
    // further pages as the grid is scrolled to the bottom.
    property int    whPage:         1
    property int    whLastPage:     1
    property int    whTotal:        0
    property bool   _whLoadingMore: false

    // Display mirror of wallhavenResults. Appending rows into a ListModel lets
    // the GridView keep its existing delegates and contentY; reassigning the
    // plain array model instead rebuilds the whole view and snaps the scroll
    // position back to the top.
    ListModel { id: whModel }

    // (Re)loads page 1 for a fresh query / filter change and replaces the grid.
    function fetchWallhaven(query) {
        _whFetch(1, false, query !== undefined ? query : wallhavenQuery)
    }

    // Appends the next page (called from the grid's atYEnd hook).
    function fetchWallhavenMore() {
        if (wallhavenLoading || _whLoadingMore) return
        if (wallhavenResults.length === 0) return
        if (whPage >= whLastPage) return
        _whFetch(whPage + 1, true, wallhavenQuery)
    }

    function _whFetch(page, append, query) {
        if (append) _whLoadingMore = true
        else wallhavenLoading = true
        wallhavenError = ""
        const q = (query || "").trim()
        let url = "https://wallhaven.cc/api/v1/search?categories=111&purity=100&page=" + page
        if (root.wallhavenRatio && root.wallhavenRatio !== "all") {
            url += "&ratios=" + encodeURIComponent(root.wallhavenRatio)
        }
        if (root.wallhavenGifOnly) {
            url += "&q=" + encodeURIComponent((q ? q + " " : "") + "gif")
        } else if (q) {
            url += "&q=" + encodeURIComponent(q) + "&sorting=relevance"
        } else {
            url += "&sorting=toplist"
        }

        const xhr = new XMLHttpRequest()
        xhr.open("GET", url)
        xhr.onreadystatechange = function() {
            if (xhr.readyState === XMLHttpRequest.DONE) {
                wallhavenLoading = false
                _whLoadingMore = false
                if (xhr.status === 200) {
                    try {
                        const json = JSON.parse(xhr.responseText)
                        const data = json.data || []
                        const meta = json.meta || {}
                        if (append) {
                            // Result pages can shift server-side between fetches
                            // (toplist churn); dedupe by wallhaven id.
                            const seen = {}
                            root.wallhavenResults.forEach(function(it) { seen[it.id] = true })
                            const fresh = data.filter(function(it) { return !seen[it.id] })
                            root.wallhavenResults = root.wallhavenResults.concat(fresh)
                            // Append-only into the ListModel: the grid grows at
                            // the bottom without touching the current viewport.
                            for (let k = 0; k < fresh.length; k++)
                                whModel.append({ whItem: fresh[k] })
                        } else {
                            root.wallhavenResults = data
                            whModel.clear()
                            for (let k = 0; k < data.length; k++)
                                whModel.append({ whItem: data[k] })
                        }
                        whPage     = meta.current_page || page
                        whLastPage = meta.last_page   || 1
                        whTotal    = meta.total       || root.wallhavenResults.length
                        // After a fresh page 1, immediately pull page 2 in the
                        // background so the second screen of results is already
                        // present; from page 3 on the scroll lookahead takes over.
                        // Reuse this same `query` so page 2 matches page 1 exactly.
                        if (!append && whPage < whLastPage) {
                            Qt.callLater(function() { _whFetch(page + 1, true, query) })
                        }
                    } catch (e) {
                        if (!append) wallhavenError = "Failed to parse Wallhaven results"
                    }
                } else {
                    wallhavenError = "Wallhaven API error: " + xhr.status
                }
            }
        }
        xhr.send()
    }

    property string _dlItemPath: ""
    property var    _whDlQueue: []
    property bool   _whDlRunning: false

    Process {
        id: whScanDownloadedProc
        command: ["bash", "-c", "mkdir -p \"$HOME/Pictures/Wallhaven\"; ls -1 \"$HOME/Pictures/Wallhaven\" 2>/dev/null"]
        stdout: SplitParser {
            onRead: function(line) {
                const trimmed = line.trim()
                const match = trimmed.match(/^wallhaven-([a-zA-Z0-9]+)\./)
                if (match && match[1]) {
                    const home = Quickshell.env("HOME")
                    let dlMap = Object.assign({}, root.wallhavenDownloaded)
                    dlMap[match[1]] = home + "/Pictures/Wallhaven/" + trimmed
                    root.wallhavenDownloaded = dlMap
                }
            }
        }
    }

    Process {
        id: wallhavenDownloader
        property string targetId: ""
        property string targetDest: ""
        property string targetUrl: ""
        property bool autoApply: true
        property var cmdArgs: ["bash", "-c", "exit 0"]
        command: cmdArgs

        onExited: function(exitCode) {
            const finishedId   = targetId
            const finishedDest = targetDest
            const shouldApply  = autoApply

            let progMap = Object.assign({}, root.wallhavenDownloading)
            delete progMap[finishedId]
            root.wallhavenDownloading = progMap

            if (exitCode === 0 && finishedDest) {
                let dlMap = Object.assign({}, root.wallhavenDownloaded)
                dlMap[finishedId] = finishedDest
                root.wallhavenDownloaded = dlMap

                if (shouldApply) {
                    root.applyWallpaper(finishedDest)
                }
                // Auto-refresh wallpaper folder so downloaded image appears in Local tab immediately
                root.scanDir()
            }
            targetDest = ""
            targetId   = ""
            root._whDlRunning = false
            root._whDlDrain()
        }
    }

    function _whDlDrain() {
        if (root._whDlRunning || root._whDlQueue.length === 0) return
        const job = root._whDlQueue.shift()
        const item = job.item
        const ext = (item.path.split('.').pop() || "jpg").toLowerCase()
        const home = Quickshell.env("HOME")
        const dest = home + "/Pictures/Wallhaven/wallhaven-" + item.id + "." + ext
        const url  = item.path
        const script = home + "/.config/quickshell/wallpaper/wallhaven-download.sh"

        root._whDlRunning = true
        wallhavenDownloader.targetId   = item.id
        wallhavenDownloader.targetDest = dest
        wallhavenDownloader.targetUrl  = url
        wallhavenDownloader.autoApply  = job.autoApply
        wallhavenDownloader.cmdArgs    = ["bash", script, url, dest]
        wallhavenDownloader.running    = true
    }

    function downloadWallhaven(item, autoApply) {
        if (!item || !item.id || !item.path) return
        const home = Quickshell.env("HOME")
        const ext = (item.path.split('.').pop() || "jpg").toLowerCase()
        const dest = home + "/Pictures/Wallhaven/wallhaven-" + item.id + "." + ext

        if (root.wallhavenDownloaded[item.id]) {
            if (autoApply) root.applyWallpaper(dest)
            return
        }

        let progMap = Object.assign({}, root.wallhavenDownloading)
        progMap[item.id] = true
        root.wallhavenDownloading = progMap

        root._whDlQueue.push({ item: item, autoApply: !!autoApply })
        root._whDlDrain()
    }

    // ── Wallpaper application ─────────────────────────────────────────────────
    // Delegates to wallpaper-apply.sh (same directory as this QML file).
    // Using a script avoids all inline-bash quoting pitfalls and makes the
    // apply step independently testable / loggable.
    function applyWallpaper(path) {
        if (!path) return
        root.currentWallpaper = path
        // Applying from the (now click-live) grid while a preview is open
        // dismisses the preview.
        if (root.lightboxPath !== "") {
            root.lightboxPath = ""
            root.lightboxWh  = null
        }
        // Never kill a running process — just let the script run to completion.
        // awww img is fast (sends IPC message then exits), so queuing isn't needed.
        if (!awwwProc.running) {
            awwwProc._path = path
            awwwProc.running = true
        }
        // If already running (rare: prev transition still active), the onExited
        // handler will pick up _pendingPath and launch immediately after.
        else {
            awwwProc._pendingPath = path
        }
    }

    Process {
        id: awwwProc
        property string _path: ""
        property string _pendingPath: ""

        command: _path ? [
            "bash", "-c",
            "exec \"${XDG_CONFIG_HOME:-$HOME/.config}/quickshell/wallpaper/wallpaper-apply.sh\" \"$@\"",
            "--",
            _path,
            root.transType,
            root.transStep,
            root.transAngle,
            root.transDuration,
            root.transFps,
            root.fillMode,
            root.selectedMonitorOutput
        ] : ["bash", "-c", "exit 0"]

        onExited: function(exitCode) {
            const next = _pendingPath
            _path = ""
            _pendingPath = ""
            if (next) {
                _path = next
                running = true
            }
        }
    }

    // Delete a local wallpaper file, then drop it from the in-memory list,
    // clear the active badge if it was the live wallpaper, close the lightbox
    // if it was previewing this file, and re-filter the grid.
    function deleteWallpaper(path) {
        if (!path) return
        deleteProc._path = path
        deleteProc._savedY = gridView.contentY
        if (deleteProc.running) deleteProc.running = false
        Qt.callLater(function() { deleteProc.running = true })
    }

    Process {
        id: deleteProc
        property string _path: ""
        property real _savedY: 0
        command: ["bash", "-c", "rm -f -- \"$1\"", "--", _path]
        onExited: function() {
            const savedY = deleteProc._savedY
            const i = root.allWallpapers.indexOf(_path)
            if (i >= 0) root.allWallpapers.splice(i, 1)
            root.allWallpapers = root.allWallpapers.slice()
            if (root.currentWallpaper === _path) root.currentWallpaper = ""
            if (root.lightboxPath === _path) root.lightboxPath = ""
            root.applyFilter()
            const maxY = Math.max(0, gridView.contentHeight - gridView.height)
            gridView.contentY = Math.min(savedY, maxY)
            gridView.returnToBounds()
            Qt.callLater(function() {
                const maxY2 = Math.max(0, gridView.contentHeight - gridView.height)
                gridView.contentY = Math.min(savedY, maxY2)
                gridView.returnToBounds()
            })
        }
    }

    // ── Navigation ────────────────────────────────────────────────────────────
    function moveFocus(delta) {
        const n = filtered.length
        if (!n) return
        // Circular: stepping past the ends wraps first <-> last.
        focusedIdx = ((focusedIdx + delta) % n + n) % n
        gridView.positionViewAtIndex(focusedIdx, GridView.Contain)
    }

    // ── Lightbox cycling (← / →) ─────────────────────────────────────────────
    // Advances the previewed item without closing the lightbox. On the local tab
    // it walks `filtered` (and keeps the grid focus in sync so the peek thumbs +
    // positionViewAtIndex track along); on the wallhaven tab it walks
    // `wallhavenResults` so only the single focused full-res image ever loads.
    function cycleLightbox(delta) {
        if (root.lightboxPath === "") return
        if (root.activeTab === "wallhaven") {
            const n = root.wallhavenResults.length
            if (!n) return
            let i = root.wallhavenResults.indexOf(root.lightboxWh)
            if (i < 0) i = 0
            i = (((i + delta) % n) + n) % n   // circular wrap last <-> first
            const item = root.wallhavenResults[i]
            root.lightboxWh = item
            if (item.path) root.lightboxPath = item.path
        } else {
            const n = root.filtered.length
            if (!n) return
            // Anchor on the previewed path, not focusedIdx: hovering the grid
            // under the click-through scrim moves focusedIdx.
            let i = root.filtered.indexOf(root.lightboxPath)
            if (i < 0) i = root.focusedIdx
            i = (((i + delta) % n) + n) % n   // circular wrap last <-> first
            root.focusedIdx  = i
            root.lightboxWh  = null
            root.lightboxPath = root.filtered[i]
            gridView.positionViewAtIndex(root.focusedIdx, GridView.Contain)
        }
    }

    // ── Quit helper ──────────────────────────────────────────────────────────
    // Stops background work then exits the process so no zombie qs -c wallpaper
    // remains after the user closes the picker via backdrop click or Escape.
    function _quit() {
        if (scanProc.running)    scanProc.running = false
        if (sidebarProc.running) sidebarProc.running = false
        root._thumbQueue   = []
        root._thumbCurrent = ""
        Qt.quit()
    }

    // ── Rounded-thumbnail pipeline (ImageMagick → 160×100 rounded-rect PNG) ──
    // Thumbnails are cached permanently in ~/.local/share/quickshell/wp-thumbs/
    // so they survive reboots. The Refresh button wipes that dir and regenerates.
    // A single sequential Process avoids spawning hundreds of magick instances.
    // Delegates request via thumbRequest(); they receive the result via thumbReady().

    signal thumbReady(string origPath, string thumbSrc)

    // Permanent per-user cache — survives reboots, only cleared by Refresh button.
    readonly property string _thumbDir:
        (Quickshell.env("XDG_DATA_HOME") || (Quickshell.env("HOME") + "/.local/share")) +
        "/quickshell/wp-thumbs"

    property var    _thumbQueue:   []
    property string _thumbCurrent: ""   // path currently being processed by thumbProc
    property bool   _thumbRunning: false

    // djb2 hash of path → deterministic 8-hex cache filename, no shell escaping needed
    function _pathHash(p) {
        let h = 5381
        for (let i = 0; i < p.length; i++)
            h = ((h << 5) + h + p.charCodeAt(i)) >>> 0
        return ('00000000' + h.toString(16)).slice(-8)
    }

    function thumbRequest(path) {
        if (!path) return
        // Native Qt async decoding (instant parallel grid load; no ImageMagick spawn).
        const src = path.startsWith("file://") ? path : ("file://" + path)
        Qt.callLater(function() { root.thumbReady(path, src) })
    }

    function _thumbDrain() {}

    Process {
        id: thumbProc
        property string _origPath: ""
        property string _dst:      ""
        property string _cmd:      "true"
        command: ["bash", "-c", thumbProc._cmd]
        onExited: function(code) {
            root._thumbCurrent = ""   // clear before draining so next item can start
            if (code === 0)
                // Append timestamp so QML Image sees a new URL even if file was replaced
                root.thumbReady(thumbProc._origPath,
                                "file://" + thumbProc._dst + "?" + Date.now())
            root._thumbRunning = false
            root._thumbDrain()
        }
    }

    // Hard-refresh: wipe the permanent on-disk thumb cache then re-scan so
    // every thumbnail is regenerated from scratch. Triggered by the refresh button.
    Process {
        id: thumbCacheClearProc
        command: ["bash", "-c",
            "rm -rf \"${XDG_DATA_HOME:-$HOME/.local/share}/quickshell/wp-thumbs\""]
        onExited: {
            root._thumbQueue   = []
            root._thumbCurrent = ""
            root._thumbRunning = false
            root.scanDir()
        }
    }

    // ── Window ────────────────────────────────────────────────────────────────
    PanelWindow {
        id: win
        visible: true
        anchors { top: true; left: true; right: true; bottom: true }
        WlrLayershell.namespace: "quickshell:wallpaper"
        WlrLayershell.layer: WlrLayer.Overlay
        WlrLayershell.keyboardFocus: WlrKeyboardFocus.Exclusive
        color: "transparent"

        // Wallpaper dismiss uses the HyprlandFocusGrab below (a click that clears
        // focus → quit) plus the transparent backdrop MouseArea inside the surface.
        // The overlay stays in the usable area (no ExclusionMode.Ignore) so growing
        // it fullscreen would otherwise resize/recentre the visible panel — exactly
        // what we must avoid. The former `mask: Region { item: panel }` is removed:
        // it clipped the surface's INPUT region to the panel, so the mouse fell
        // through the empty area to the windows below. Without the mask the whole
        // surface captures input and the backdrop handles click-away (the timer
        // defers focus-grab activation until the window has mapped + taken
        // exclusive keyboard focus, avoiding a spurious immediate clear).
        HyprlandFocusGrab {
            id: dismissGrab
            windows: [win]
            active: false
            onCleared: root._quit()
        }
        Timer {
            id: dismissGrabTimer
            interval: 120
            running: true
            onTriggered: dismissGrab.active = win.visible
        }

        Item {
            anchors.fill: parent

            // ── Click-to-close backdrop (transparent — no full-screen tint) ──────
            MouseArea {
                anchors.fill: parent
                onClicked: {
                    if (root.animPopupOpen) root.animPopupOpen = false
                    else if (root.ratioPopupOpen) root.ratioPopupOpen = false
                    else if (root.sidebarOpen) root.sidebarOpen = false
                    else root._quit()
                }
            }

            // ── Main panel ────────────────────────────────────────────────────
            Rectangle {
                id: panel
                anchors.centerIn: parent
                // Size keyed to the surface (usable area) so the panel keeps its
                // original pixel dimensions and centre position.
                width:  Math.min(parent.width  - 80, 1380)
                height: Math.min(parent.height - 80, 880)
                radius: root.rLg
                // Same colOverviewBg transparent style as the overview
                color:  root.cPanelBg
                border.color: Qt.rgba(
                        root.barBorderColor.r, root.barBorderColor.g, root.barBorderColor.b, root.barBorderAlpha)
                border.width: root.barBorderWidth
                clip:   false

                // Border
                Rectangle {
                    anchors.fill: parent
                    radius:       root.rLg
                    color:        "transparent"
                    border.color: Qt.rgba(
                        root.cOutlineVar.r, root.cOutlineVar.g, root.cOutlineVar.b, 0.55)
                    border.width: 1
                    z: 99
                }

                MouseArea {
                    anchors.fill: parent
                    onClicked: {
                        if (root.animPopupOpen) root.animPopupOpen = false
                        if (root.ratioPopupOpen) root.ratioPopupOpen = false
                    }
                } // prevent scrim click-through and dismiss open popups

                // ── Sidebar overlay (left-slide) ──────────────────────────────
                Rectangle {
                    id: sidebar
                    anchors {
                        top:    parent.top
                        bottom: parent.bottom
                        left:   parent.left
                    }
                    width:   root.sidebarOpen ? 280 : 0
                    radius:  root.rLg
                    // right corners squared off when open
                    // clip so content doesn't overflow during animation
                    clip:    true
                    color:   Qt.rgba(root.cBg.r, root.cBg.g, root.cBg.b, 0.97)
                    z:       20

                    Behavior on width {
                        NumberAnimation { duration: 220; easing.type: Easing.OutCubic }
                    }

                    ColumnLayout {
                        anchors.fill: parent
                        anchors.margins: 12
                        spacing: 6
                        visible: root.sidebarOpen

                        // Up button + editable folder-search pill + close button (outside pill)
                        RowLayout {
                            Layout.fillWidth: true
                            spacing: 6

                            Rectangle {
                                width: 26; height: 26; radius: 13
                                color: sbUpHov.containsMouse
                                    ? Qt.rgba(root.cPrimary.r, root.cPrimary.g, root.cPrimary.b, 0.2)
                                    : "transparent"
                                Behavior on color { ColorAnimation { duration: 120 } }
                                Text {
                                    anchors.fill: parent
                                    horizontalAlignment: Text.AlignHCenter
                                    verticalAlignment: Text.AlignVCenter
                                    text: "󰁞"
                                    color: root.cPrimary
                                    font.pixelSize: 16
                                    font.family: "Symbols Nerd Font Mono"
                                }
                                MouseArea {
                                    id: sbUpHov
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: {
                                        root.sidebarFilter = ""
                                        root.sidebarEditing = false
                                        root.sidebarPath = root._parentOf(root.sidebarPath)
                                        root.scanSidebarDirs(root.sidebarPath)
                                    }
                                }
                            }

                            Rectangle {
                                Layout.fillWidth: true
                                height: 32
                                radius: root.rSm
                                color: Qt.rgba(root.cSurfHiHi.r, root.cSurfHiHi.g, root.cSurfHiHi.b, 0.65)
                                border.width: root.sidebarEditing ? 1 : 0
                                border.color: root.cPrimary

                                Text {
                                    anchors { fill: parent; leftMargin: 10; rightMargin: 10 }
                                    visible: !root.sidebarEditing && root.sidebarFilter === ""
                                    text: root.sidebarPath.replace(Quickshell.env("HOME"), "~")
                                    color: root.cOnSurfVar
                                    font.pixelSize: 11
                                    elide: Text.ElideLeft
                                    verticalAlignment: Text.AlignVCenter
                                }
                                TextInput {
                                    id: sbFilterIn
                                    anchors { fill: parent; leftMargin: 10; rightMargin: 10 }
                                    visible: root.sidebarEditing || root.sidebarFilter !== ""
                                    color: root.cOnSurface
                                    font.pixelSize: 11
                                    verticalAlignment: TextInput.AlignVCenter
                                    selectByMouse: true
                                    clip: true
                                    text: root.sidebarFilter
                                    onTextChanged: root.sidebarFilter = text
                                    Keys.onEscapePressed: {
                                        root.sidebarFilter = ""
                                        root.sidebarEditing = false
                                        sbFilterIn.focus = false
                                    }
                                }
                                MouseArea {
                                    anchors.fill: parent
                                    visible: !root.sidebarEditing
                                    cursorShape: Qt.IBeamCursor
                                    onClicked: {
                                        root.sidebarEditing = true
                                        sbFilterIn.forceActiveFocus()
                                    }
                                }
                            }

                            Rectangle {
                                width: 26; height: 26; radius: 13
                                color: sbCloseHov.containsMouse
                                    ? Qt.rgba(root.cPrimary.r, root.cPrimary.g, root.cPrimary.b, 0.2)
                                    : "transparent"
                                Behavior on color { ColorAnimation { duration: 120 } }

                                Text {
                                    anchors.fill: parent
                                    horizontalAlignment: Text.AlignHCenter
                                    verticalAlignment: Text.AlignVCenter
                                    text: "󰅖"
                                    color: root.cPrimary
                                    font.pixelSize: 14
                                    font.family: "Symbols Nerd Font Mono"
                                }

                                MouseArea {
                                    id: sbCloseHov
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: {
                                        root.sidebarFilter = ""
                                        root.sidebarEditing = false
                                        root.sidebarOpen = false
                                    }
                                }
                            }
                        }

                        // Directory list
                        ScrollView {
                            Layout.fillWidth: true
                            Layout.fillHeight: true
                            clip: true
                            ScrollBar.horizontal.policy: ScrollBar.AlwaysOff

                            ListView {
                                id: dirList
                                model: root.sidebarFiltered

                                // Loading spinner
                                Item {
                                    anchors.fill: parent
                                    visible: sidebarProc.running
                                    Text {
                                        anchors.centerIn: parent
                                        text: "󰑪"
                                        color: root.cOutlineVar
                                        font.pixelSize: 28
                                        font.family: "Symbols Nerd Font Mono"
                                        RotationAnimator on rotation {
                                            from: 0; to: 360
                                            duration: 1000
                                            loops: Animation.Infinite
                                            running: sidebarProc.running
                                        }
                                    }
                                }

                                delegate: Item {
                                    id: dirEntry
                                    required property string modelData
                                    required property int    index
                                    width: dirList.width
                                    height: 36

                                    readonly property string dirName: modelData.split('/').pop()
                                    readonly property bool   isSelected: modelData === root.wallpaperDir

                                    Rectangle {
                                        anchors.fill: parent
                                        anchors.margins: 2
                                        radius: root.rSm
                                        color: dirEntry.isSelected
                                            ? Qt.rgba(root.cPrimary.r, root.cPrimary.g, root.cPrimary.b, 0.18)
                                            : (dirHov.containsMouse ? root.cSurfHiHi : root.cSecCont)
                                        Behavior on color { ColorAnimation { duration: 100 } }

                                        // Click anywhere on the row → navigate into subfolder
                                        MouseArea {
                                            id: dirHov
                                            anchors.fill: parent
                                            hoverEnabled: true
                                            cursorShape: Qt.PointingHandCursor
                                            onClicked: {
                                                root.sidebarPath = dirEntry.modelData
                                                root.scanSidebarDirs(dirEntry.modelData)
                                            }
                                        }

                                        RowLayout {
                                            anchors.fill: parent
                                            anchors.leftMargin: 10
                                            anchors.rightMargin: 6
                                            spacing: 8

                                            Text {
                                                text: "󰉋"
                                                color: dirEntry.isSelected ? root.cPrimary : root.cOnSecCont
                                                font.pixelSize: 14
                                                font.family: "Symbols Nerd Font Mono"
                                            }
                                            Text {
                                                Layout.fillWidth: true
                                                text: dirEntry.dirName
                                                color: dirEntry.isSelected ? root.cPrimary : root.cOnSurface
                                                font.pixelSize: 13
                                                elide: Text.ElideRight
                                            }
                                            // Expand arrow (navigate into subfolder)
                                            Text {
                                                text: "󰁔"
                                                color: root.cOutlineVar
                                                font.pixelSize: 12
                                                font.family: "Symbols Nerd Font Mono"
                                            }
                                        }
                                    }
                                }
                            }
                        }

                        // Empty state
                        Text {
                            Layout.alignment: Qt.AlignHCenter
                            visible: !sidebarProc.running && root.sidebarDirs.length === 0
                            text: "No subdirectories"
                            color: root.cOutline
                            font.pixelSize: 12
                        }

                        // ── "Use this folder" button ──────────────────────────
                        Rectangle {
                            Layout.fillWidth: true
                            height: 32
                            radius: root.rSm
                            color: useFolderHov.containsMouse
                                ? Qt.rgba(root.cPrimary.r, root.cPrimary.g, root.cPrimary.b, 0.25)
                                : Qt.rgba(root.cPrimary.r, root.cPrimary.g, root.cPrimary.b, 0.12)
                            Behavior on color { ColorAnimation { duration: 100 } }

                            Text {
                                anchors.centerIn: parent
                                text: "Use this folder"
                                color: root.cPrimary
                                font.pixelSize: 12
                                font.weight: Font.Medium
                            }

                            MouseArea {
                                id: useFolderHov
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: {
                                    root.wallpaperDir = root.sidebarPath
                                    appSettings.wallpaperDir = root.sidebarPath
                                    root.sidebarOpen = false
                                }
                            }
                        }
                    }
                }

                // ── Main content — fills whole panel width, left margin animates
                Item {
                    anchors.fill: parent

                    // Animated left margin so content slides without resizing the outer item
                    property real contentLeft: root.sidebarOpen ? sidebar.width : 0
                    Behavior on contentLeft {
                        NumberAnimation { duration: 220; easing.type: Easing.OutCubic }
                    }

                    ColumnLayout {
                        anchors {
                            top:         parent.top
                            bottom:      parent.bottom
                            right:       parent.right
                            left:        parent.left
                            leftMargin:  parent.contentLeft + 20
                            topMargin:   20
                            bottomMargin:20
                            rightMargin: 20
                        }
                        spacing: 10

                        // ── Header row ────────────────────────────────────────
                        RowLayout {
                            Layout.fillWidth: true
                            spacing: 10

                            // Folder / sidebar toggle button
                            Rectangle {
                                visible: root.activeTab === "local"
                                width: 120; height: 34
                                radius: root.rFull
                                color: root.sidebarOpen
                                    ? Qt.rgba(root.cPrimary.r, root.cPrimary.g, root.cPrimary.b, 0.18)
                                    : (fldHov.containsMouse ? root.cSurfHiHi : root.cSecCont)
                                border.color: root.sidebarOpen ? root.cPrimary : "transparent"
                                border.width: root.sidebarOpen ? 1 : 0
                                Behavior on color { ColorAnimation { duration: 130 } }

                                MouseArea {
                                    id: fldHov
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: {
                                        root.sidebarOpen = !root.sidebarOpen
                                    }
                                }

                                RowLayout {
                                    anchors.centerIn: parent
                                    spacing: 6
                                    Text {
                                        text: "󰉋"
                                        color: root.sidebarOpen ? root.cPrimary : root.cOnSecCont
                                        font.pixelSize: 14
                                        font.family: "Symbols Nerd Font Mono"
                                    }
                                    Text {
                                        text: "Folder"
                                        color: root.sidebarOpen ? root.cPrimary : root.cOnSecCont
                                        font.pixelSize: 13
                                        font.weight: Font.Medium
                                    }
                                }
                            }

                            // Button to switch to 'https://wallhaven.cc/' search tab
                            Rectangle {
                                width: whTabRow.implicitWidth + 24; height: 34
                                radius: root.rFull
                                color: root.activeTab === "wallhaven"
                                    ? root.cPrimary
                                    : (whTabHov.containsMouse ? root.cSurfHiHi : root.cSecCont)
                                border.color: root.activeTab === "wallhaven" ? root.cPrimary : root.cOutlineVar
                                border.width: 1
                                Behavior on color { ColorAnimation { duration: 130 } }

                                RowLayout {
                                    id: whTabRow
                                    anchors.centerIn: parent
                                    spacing: 6
                                    Text {
                                        text: root.activeTab === "wallhaven" ? "󰋩" : "󰖟"
                                        color: root.activeTab === "wallhaven" ? root.cOnPrimary : root.cOnSecCont
                                        font.pixelSize: 14
                                        font.family: "Symbols Nerd Font Mono"
                                    }
                                    Text {
                                        text: root.activeTab === "wallhaven" ? "Local" : "Wallhaven"
                                        color: root.activeTab === "wallhaven" ? root.cOnPrimary : root.cOnSecCont
                                        font.pixelSize: 13
                                        font.weight: Font.Medium
                                    }
                                }

                                MouseArea {
                                    id: whTabHov
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: {
                                        root.activeTab = (root.activeTab === "wallhaven") ? "local" : "wallhaven"
                                        searchIn.text = ""
                                        if (root.activeTab === "wallhaven") {
                                            whScanDownloadedProc.running = true
                                            if (root.wallhavenResults.length === 0) {
                                                root.fetchWallhaven("")
                                            }
                                        } else {
                                            root.scanDir()
                                        }
                                    }
                                }
                            }

                            // ── Bing daily-wallpaper toggle ──
                            Rectangle {
                                width: 34; height: 34
                                radius: root.rFull
                                color: root.bingEnabled ? root.cOnSecondary : root.cPrimary
                                border.width: 1
                                border.color: root.cPrimary
                                Behavior on color { ColorAnimation { duration: 130 } }
                                Text {
                                    anchors.centerIn: parent
                                    text: "\u{F00A4}"
                                    color: root.bingEnabled ? root.cPrimary : root.cOnSecondary
                                    font.family: "Symbols Nerd Font Mono"; font.pixelSize: 16
                                }
                                MouseArea {
                                    id: bingHov
                                    anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor
                                    onClicked: root.toggleBing()
                                }
                                Rectangle {
                                    visible: bingHov.containsMouse
                                    anchors.bottom: parent.top; anchors.horizontalCenter: parent.horizontalCenter
                                    anchors.bottomMargin: 8
                                    width: bingTipLbl.implicitWidth + 16; height: 22
                                    radius: 6
                                    color: root.cOnSecondary
                                    Text {
                                        id: bingTipLbl
                                        anchors.centerIn: parent
                                        text: root.bingEnabled ? "Bing wallpapers enabled" : "Bing wallpapers disabled"
                                        color: root.cPrimary
                                        font.family: "monospace"; font.pixelSize: 10
                                    }
                                }
                            }

                            // Search bar
                            Rectangle {
                                Layout.fillWidth: true
                                height: 34
                                radius: root.rFull
                                color: Qt.rgba(root.cSurfHi.r, root.cSurfHi.g, root.cSurfHi.b, 0.6)
                                border.color: searchIn.activeFocus ? root.cPrimary : root.cOutlineVar
                                border.width: searchIn.activeFocus ? 2 : 1
                                Behavior on border.color { ColorAnimation { duration: 180 } }

                                RowLayout {
                                    anchors.fill: parent
                                    anchors.leftMargin: 14
                                    anchors.rightMargin: 10
                                    spacing: 8

                                    Text {
                                        text: "󰍉"
                                        color: searchIn.activeFocus ? root.cPrimary : root.cOutline
                                        font.pixelSize: 15
                                        font.family: "Symbols Nerd Font Mono"
                                        Behavior on color { ColorAnimation { duration: 180 } }
                                    }

                                    TextInput {
                                        id: searchIn
                                        Layout.fillWidth: true
                                        color: root.cOnSurface
                                        font.pixelSize: 14
                                        verticalAlignment: TextInput.AlignVCenter
                                        // Show the caret even when the field has
                                        // not been re-focused this frame (the
                                        // grid MouseAreas briefly steal focus
                                        // during hover, which otherwise hides
                                        // the caret and makes in-text editing
                                        // look impossible).
                                        cursorVisible: true
                                        // Native TextInput already handles
                                        // Left/Right, Home/End, Ctrl+Left/Right
                                        // (word nav), Ctrl+A (select all) and
                                        // Shift+<arrow> (extend selection) as
                                        // long as we do NOT override them from
                                        // the Keys attached property below.
                                        activeFocusOnPress: true
                                        selectionColor: Qt.rgba(
                                            root.cPrimary.r, root.cPrimary.g, root.cPrimary.b, 0.35)
                                        selectedTextColor: root.cOnSurface

                                        Text {
                                            anchors.fill: parent
                                            text: root.activeTab === "wallhaven"
                                                ? "Search Wallhaven (press Enter to search)…"
                                                : "Search wallpapers…"
                                            color: root.cOutline
                                            font: parent.font
                                            visible: !parent.text
                                            verticalAlignment: Text.AlignVCenter
                                        }

                                        onTextChanged: {
                                            if (root.activeTab === "local") root.searchText = text
                                            else root.wallhavenQuery = text
                                        }
                                        Component.onCompleted: forceActiveFocus()
                                        Keys.onEscapePressed: {
                                            if (root.lightboxPath !== "") root.lightboxPath = ""
                                            else if (root.animPopupOpen) root.animPopupOpen = false
                                            else if (root.ratioPopupOpen) root.ratioPopupOpen = false
                                            else if (root.sidebarOpen) root.sidebarOpen = false
                                            else root._quit()
                                        }
                                        // Up/Down iterate the filtered results
                                        // one cell at a time (was ±cols, which
                                        // was spatial row-jumping and confusing
                                        // for keyboard-only selection).
                                        Keys.onUpPressed:    function(e) { root.moveFocus(-gridView.cols); e.accepted = true }
                                        Keys.onDownPressed:  function(e) { root.moveFocus(+gridView.cols); e.accepted = true }
                                        Keys.onLeftPressed:  function(e) { root.moveFocus(-1); e.accepted = true }
                                        Keys.onRightPressed: function(e) { root.moveFocus(+1); e.accepted = true }
                                        // Left/Right (plus Home/End, Ctrl+arrows and
                                        // Shift+arrows) are intentionally NOT handled
                                        // here: attaching a Keys handler for them to a
                                        // TextInput suppresses its native caret motion
                                        // and selection, so the field keeps full text
                                        // editing. The lightbox overlay owns the arrow
                                        // keys while a preview is open (see lightbox).
                                        // Tab / Shift+Tab jump a whole row so
                                        // users can still spatially scan the
                                        // grid when they want to, without
                                        // stealing Left/Right from the caret.
                                        Keys.onTabPressed:     function(e) { root.moveFocus(+gridView.cols); e.accepted = true }
                                        Keys.onBacktabPressed: function(e) { root.moveFocus(-gridView.cols); e.accepted = true }
                                        // Home / End move the caret natively; if
                                        // the user really wants to jump to the
                                        // first / last wallpaper they can use
                                        // Ctrl+Home / Ctrl+End (unbound here so
                                        // we do not intercept either).
                                        Keys.onReturnPressed: {
                                            if (root.activeTab === "wallhaven") {
                                                root.fetchWallhaven(searchIn.text)
                                            } else {
                                                if (root.filtered.length > root.focusedIdx)
                                                    root.applyWallpaper(root.filtered[root.focusedIdx])
                                            }
                                        }
                                    }
                                }
                            }


                            // Name ↓ / Random sort toggle
                            Rectangle {
                                width: 80; height: 34
                                radius: root.rFull
                                color: sortHov.containsMouse ? root.cSurfHiHi : Qt.rgba(root.cSurfHi.r, root.cSurfHi.g, root.cSurfHi.b, 0.6)
                                border.color: root.cOutlineVar; border.width: 1
                                Behavior on color { ColorAnimation { duration: 130 } }
                                RowLayout {
                                    anchors.centerIn: parent; spacing: 5
                                    Text {
                                        text: root.sortMode === "random" ? "󰒝" : "󰒼"
                                        color: root.cPrimary
                                        font.pixelSize: 13; font.family: "Symbols Nerd Font Mono"
                                    }
                                    Text {
                                        text: root.sortMode === "random" ? "Random" : "Name ↓"
                                        color: root.cOnSurfVar; font.pixelSize: 12
                                    }
                                }
                                MouseArea {
                                    id: sortHov
                                    anchors.fill: parent; hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: {
                                        root.sortMode = (root.sortMode === "name") ? "random" : "name"
                                        appSettings.sortMode = root.sortMode
                                        root.sortAndFilter()
                                    }
                                }
                            }

                            // Refresh
                            Rectangle {
                                width: 34; height: 34; radius: root.rFull
                                color: refHov.containsMouse ? root.cSurfHiHi : Qt.rgba(root.cSurfHi.r, root.cSurfHi.g, root.cSurfHi.b, 0.6)
                                border.color: root.cOutlineVar; border.width: 1
                                Behavior on color { ColorAnimation { duration: 130 } }
                                Text {
                                    anchors.centerIn: parent; text: "↺"
                                    color: root.cPrimary; font.pixelSize: 17
                                }
                                MouseArea {
                                    id: refHov; anchors.fill: parent; hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: {
                                        if (!thumbCacheClearProc.running)
                                            thumbCacheClearProc.running = true
                                    }
                                }
                            }

                            // Random pick
                            Rectangle {
                                width: 34; height: 34; radius: root.rFull
                                color: rndHov.containsMouse ? root.cSurfHiHi : Qt.rgba(root.cSurfHi.r, root.cSurfHi.g, root.cSurfHi.b, 0.6)
                                border.color: root.cOutlineVar; border.width: 1
                                Behavior on color { ColorAnimation { duration: 130 } }
                                Text {
                                    anchors.centerIn: parent; text: ""
                                    color: root.cPrimary; font.pixelSize: 15; font.family: "Symbols Nerd Font Mono"
                                }
                                MouseArea {
                                    id: rndHov; anchors.fill: parent; hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: {
                                        if (root.filtered.length > 0) {
                                            const i = Math.floor(Math.random() * root.filtered.length)
                                            root.focusedIdx = i
                                            root.applyWallpaper(root.filtered[i])
                                        }
                                    }
                                }
                            }

                            // Clear awww cache
                            Rectangle {
                                id: cacheBtnRect
                                width: 34; height: 34; radius: root.rFull
                                color: cacheHov.containsMouse ? root.cSurfHiHi
                                       : Qt.rgba(root.cSurfHi.r, root.cSurfHi.g, root.cSurfHi.b, 0.6)
                                border.color: root.cOutlineVar; border.width: 1
                                Behavior on color { ColorAnimation { duration: 130 } }

                                // Default icon: broom (nf-md-broom)
                                Text {
                                    anchors.centerIn: parent
                                    text: "󰃢"
                                    color: root.cOnSurfVar
                                    font.pixelSize: 15; font.family: "Symbols Nerd Font Mono"
                                    visible: !cacheSpinning.running
                                }

                                // Spinning icon while cache is clearing or warming
                                Text {
                                    id: cacheSpinner
                                    anchors.centerIn: parent
                                    text: "󱢉"
                                    color: root.cPrimary
                                    font.pixelSize: 15; font.family: "Symbols Nerd Font Mono"
                                    visible: cacheSpinning.running
                                    RotationAnimator {
                                        id: cacheSpinning
                                        target: cacheSpinner
                                        from: 0; to: 360; duration: 800; loops: Animation.Infinite
                                        running: cacheProc.running
                                    }
                                }

                                // awww does not expose a clear-cache subcommand.
                                // Its cache lives at $XDG_CACHE_HOME/awww (scaled image
                                // thumbnails). We delete that directory directly.
                                Process {
                                    id: cacheProc
                                    command: [
                                        "bash", "-c",
                                        "CACHE=\"${XDG_CACHE_HOME:-$HOME/.cache}\"; " +
                                        "rm -rf \"$CACHE/awww\" \"$CACHE/awww_cache\" 2>/dev/null; " +
                                        "echo 'awww cache cleared'"
                                    ]
                                    onRunningChanged: cacheSpinning.running = running
                                }

                                MouseArea {
                                    id: cacheHov; anchors.fill: parent; hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: {
                                        if (!cacheProc.running) {
                                            cacheProc.running = true
                                        }
                                    }
                                }
                            }

                            // Animated / GIF toggle (Wallhaven only)
                            Rectangle {
                                visible: root.activeTab === "wallhaven"
                                width: 34; height: 34; radius: root.rFull
                                color: root.wallhavenGifOnly
                                    ? root.cPrimary
                                    : (gifHov.containsMouse ? root.cSurfHiHi : Qt.rgba(root.cSurfHi.r, root.cSurfHi.g, root.cSurfHi.b, 0.6))
                                border.color: root.wallhavenGifOnly ? root.cPrimary : root.cOutlineVar
                                border.width: 1
                                Behavior on color { ColorAnimation { duration: 130 } }
                                Text {
                                    anchors.centerIn: parent
                                    text: "󰜏"
                                    color: root.wallhavenGifOnly ? root.cOnPrimary : root.cOnSurfVar
                                    font.pixelSize: 15
                                    font.family: "Symbols Nerd Font Mono"
                                }
                                MouseArea {
                                    id: gifHov
                                    anchors.fill: parent; hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: {
                                        root.wallhavenGifOnly = !root.wallhavenGifOnly
                                        root.fetchWallhaven(root.wallhavenQuery)
                                    }
                                }
                            }

                            // Ratio dropdown toggle button (Wallhaven only)
                            Rectangle {
                                id: ratioBtn
                                visible: root.activeTab === "wallhaven"
                                width: ratioBtnRow.implicitWidth + 20
                                height: 34
                                radius: root.rFull
                                color: root.ratioPopupOpen || ratioHov.containsMouse
                                    ? root.cSurfHiHi
                                    : (root.wallhavenRatio !== "all" ? root.cPrimary : Qt.rgba(root.cSurfHi.r, root.cSurfHi.g, root.cSurfHi.b, 0.6))
                                border.color: root.ratioPopupOpen || root.wallhavenRatio !== "all" ? root.cPrimary : root.cOutlineVar
                                border.width: 1
                                Behavior on color { ColorAnimation { duration: 120 } }

                                RowLayout {
                                    id: ratioBtnRow
                                    anchors.centerIn: parent
                                    spacing: 5
                                    Text {
                                        text: "󰨤"
                                        color: root.wallhavenRatio !== "all" && !root.ratioPopupOpen ? root.cOnPrimary : root.cPrimary
                                        font.pixelSize: 14
                                        font.family: "Symbols Nerd Font Mono"
                                    }
                                    Text {
                                        text: {
                                            switch (root.wallhavenRatio) {
                                                case "16x9":  return "16:9"
                                                case "16x10": return "16:10"
                                                case "21x9":  return "21:9"
                                                case "32x9":  return "32:9"
                                                case "9x16":  return "9:16"
                                                case "4x3":   return "4:3"
                                                case "1x1":   return "1:1"
                                                default:      return "Any Ratio"
                                            }
                                        }
                                        color: root.wallhavenRatio !== "all" && !root.ratioPopupOpen ? root.cOnPrimary : root.cOnSurfVar
                                        font.pixelSize: 12
                                        font.weight: Font.Medium
                                    }
                                    Text {
                                        text: root.ratioPopupOpen ? "󰅃" : "󰅀"
                                        color: root.wallhavenRatio !== "all" && !root.ratioPopupOpen ? root.cOnPrimary : root.cOutline
                                        font.pixelSize: 11
                                        font.family: "Symbols Nerd Font Mono"
                                    }
                                }

                                MouseArea {
                                    id: ratioHov
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: root.ratioPopupOpen = !root.ratioPopupOpen
                                }
                            }

                            // Count badge (local tab only; the wallhaven tab
                            // omits it so its top-right stays clean).
                            Rectangle {
                                visible: root.activeTab !== "wallhaven" && root.filtered.length > 0
                                width: Math.max(32, cntTxt.implicitWidth + 16); height: 34
                                radius: root.rFull
                                color: Qt.rgba(root.cSecCont.r, root.cSecCont.g, root.cSecCont.b, 0.7)
                                Text {
                                    id: cntTxt; anchors.centerIn: parent
                                    text: root.activeTab === "wallhaven"
                                        ? (root.whTotal > root.wallhavenResults.length
                                            ? root.wallhavenResults.length + " / " + root.whTotal
                                            : root.wallhavenResults.length)
                                        : root.filtered.length
                                    color: root.cOnSecCont; font.pixelSize: 12
                                }
                            }
                        }

                        // ── Monitor Selection Row (only visible if multiple monitors detected) ──
                        RowLayout {
                            visible: Quickshell.screens.length > 1
                            Layout.fillWidth: true
                            spacing: 8

                            Text {
                                text: "Monitor:"
                                color: root.cOutline
                                font.pixelSize: 12
                                font.weight: Font.Medium
                            }

                            // "All" button for unified application
                            Rectangle {
                                readonly property bool isSelected: root.selectedMonitor === "all"
                                height: 28
                                implicitWidth: allLbl.implicitWidth + 20
                                radius: 14
                                color: isSelected ? root.cPrimary : root.cOnSecondary
                                border.width: 1
                                border.color: isSelected ? root.cPrimary : Qt.rgba(root.cPrimary.r, root.cPrimary.g, root.cPrimary.b, 0.25)
                                scale: allMa.containsMouse ? 1.05 : 1.0
                                Behavior on scale { NumberAnimation { duration: 120 } }
                                Behavior on color { ColorAnimation { duration: 150 } }

                                Text {
                                    id: allLbl
                                    anchors.centerIn: parent
                                    text: "All"
                                    color: parent.isSelected ? root.cOnSecondary : root.cPrimary
                                    font.pixelSize: 12
                                    font.weight: Font.Bold
                                }

                                MouseArea {
                                    id: allMa
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: root.selectedMonitor = "all"
                                }
                            }

                            // Numbered buttons for each detected monitor
                            Repeater {
                                model: Quickshell.screens.length
                                delegate: Rectangle {
                                    required property int index
                                    readonly property bool isSelected: root.selectedMonitor === index.toString()
                                    width: 28; height: 28; radius: 14
                                    color: isSelected ? root.cPrimary : root.cOnSecondary
                                    border.width: 1
                                    border.color: isSelected ? root.cPrimary : Qt.rgba(root.cPrimary.r, root.cPrimary.g, root.cPrimary.b, 0.25)
                                    scale: monMa.containsMouse ? 1.06 : 1.0
                                    Behavior on scale { NumberAnimation { duration: 120 } }
                                    Behavior on color { ColorAnimation { duration: 150 } }

                                    Text {
                                        anchors.centerIn: parent
                                        text: (index + 1).toString()
                                        color: parent.isSelected ? root.cOnSecondary : root.cPrimary
                                        font.pixelSize: 12
                                        font.weight: Font.Bold
                                    }

                                    MouseArea {
                                        id: monMa
                                        anchors.fill: parent
                                        hoverEnabled: true
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: root.selectedMonitor = index.toString()
                                    }
                                }
                            }

                            Item { Layout.fillWidth: true }
                        }

                        // ── Wallpaper grid ────────────────────────────────────
                        GridView {
                            id: gridView
                            visible: root.activeTab === "local"
                            Layout.fillWidth: true
                            Layout.fillHeight: true
                            clip: true

                            readonly property int thumbW: 160
                            readonly property int thumbH: 100
                            readonly property int gap:    10
                            readonly property int cols: Math.max(1,
                                Math.floor((width + gap) / (thumbW + gap)))

                            cellWidth:  Math.floor(width / cols)
                            cellHeight: thumbH + gap
                            leftMargin: Math.floor((width - (cols * cellWidth)) / 2)
                            rightMargin: leftMargin
                            model: root.filtered.length

                            ScrollBar.vertical: ScrollBar {
                                id: localGridScroll
                                policy: (gridView.contentHeight > gridView.height) ? ScrollBar.AlwaysOn : ScrollBar.AlwaysOff
                                visible: gridView.contentHeight > gridView.height
                                width: 6
                                padding: 1
                                contentItem: Rectangle {
                                    implicitWidth: 4
                                    radius: 2
                                    color: localGridScroll.pressed ? root.cPrimary
                                         : (localGridScroll.hovered ? Qt.lighter(root.cPrimary, 1.2)
                                         : Qt.rgba(root.cPrimary.r, root.cPrimary.g, root.cPrimary.b, 0.45))
                                    Behavior on color { ColorAnimation { duration: 150 } }
                                }
                                background: Rectangle { color: "transparent" }
                            }

                            WheelHandler {
                                onWheel: function(e) {
                                    root.moveFocus(e.angleDelta.y > 0 ? -1 : 1)
                                    e.accepted = true
                                }
                            }

                            delegate: Item {
                                id: thumb
                                required property int index

                                readonly property bool   isFocused: index === root.focusedIdx
                                readonly property bool   isActive:  root.currentWallpaper !== "" &&
                                                                    root.filtered[index] === root.currentWallpaper
                                readonly property string path:      root.filtered[index] ?? ""

                                width:  gridView.cellWidth
                                height: gridView.cellHeight

                                scale: isFocused ? 1.08 : 1.0
                                z:     isFocused ? 10 : 0
                                Behavior on scale {
                                    NumberAnimation { duration: 220; easing.type: Easing.OutCubic }
                                }

                                // Receives thumb path from the central pipeline
                                property string thumbSrc: ""
                                Connections {
                                    target: root
                                    function onThumbReady(origPath, src) {
                                        if (origPath === thumb.path) thumb.thumbSrc = src
                                    }
                                }

                                // Remove from queue when delegate is destroyed so we don't
                                // waste a magick slot on a tile that's no longer visible.
                                Component.onDestruction: {
                                    const i = root._thumbQueue.indexOf(path)
                                    if (i >= 0) root._thumbQueue.splice(i, 1)
                                }

                                // GridView recycles delegates for new paths on scroll/sort.
                                // _prevPath lets us splice the stale entry out of the queue
                                // before requesting the new path.
                                property string _prevPath: ""
                                onPathChanged: {
                                    if (_prevPath) {
                                        const i = root._thumbQueue.indexOf(_prevPath)
                                        if (i >= 0) root._thumbQueue.splice(i, 1)
                                    }
                                    _prevPath = path
                                    thumbSrc  = ""
                                    if (path) root.thumbRequest(path)
                                }
                                Component.onCompleted: {
                                    _prevPath = path
                                    root.thumbRequest(path)
                                }

                                // thumbCard — background card with rounded Canvas thumbnail
                                // and 2px SurfaceTint border on the active wallpaper.
                                Rectangle {
                                    id: thumbCard
                                    anchors.centerIn: parent
                                    width:  gridView.thumbW
                                    height: gridView.thumbH
                                    radius: 20
                                    color:  "#1a1a1a"
                                    border.width: thumb.isActive ? 2 : 0
                                    border.color: thumb.isActive ? root.cSurfTint : "transparent"
                                    clip:   true

                                    // Native Qt async thumbnail loader (hidden, feeds rounded Canvas)
                                    Image {
                                        id: wallImg
                                        anchors.fill: parent
                                        source:      thumb.thumbSrc
                                        sourceSize.width: 320
                                        sourceSize.height: 200
                                        fillMode:    Image.PreserveAspectCrop
                                        asynchronous: true
                                        smooth:  true
                                        mipmap:  false
                                        cache:   true
                                        visible: false
                                    }

                                    // Rounded-corner thumbnail (matches card radius on software & GPU)
                                    Canvas {
                                        id: wallThumbCanvas
                                        anchors.fill: parent
                                        anchors.margins: thumb.isActive ? 2 : 0
                                        antialiasing: true
                                        visible: wallImg.status === Image.Ready && thumb.thumbSrc !== ""
                                        readonly property string _src: thumb.thumbSrc
                                        on_SrcChanged: {
                                            if (_src !== "") loadImage(_src)
                                            else requestPaint()
                                        }
                                        onImageLoaded: requestPaint()
                                        onWidthChanged: requestPaint()
                                        onHeightChanged: requestPaint()
                                        onAvailableChanged: if (available && _src !== "") { loadImage(_src); requestPaint() }
                                        onPaint: {
                                            const ctx = getContext("2d")
                                            ctx.reset()
                                            ctx.clearRect(0, 0, width, height)
                                            if (_src === "" || !isImageLoaded(_src)) return
                                            const r = thumb.isActive ? 18 : 20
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
                                            const iw = wallImg.sourceSize.width > 0 ? wallImg.sourceSize.width : width
                                            const ih = wallImg.sourceSize.height > 0 ? wallImg.sourceSize.height : height
                                            const sc = Math.max(width / iw, height / ih)
                                            const dw = iw * sc, dh = ih * sc
                                            ctx.drawImage(_src, (width - dw) / 2, (height - dh) / 2, dw, dh)
                                        }
                                    }

                                    // Placeholder — shown while loading
                                    Rectangle {
                                        anchors.fill: parent
                                        radius: 20
                                        color: "#252525"
                                        visible: !wallThumbCanvas.visible
                                        Text {
                                            anchors.centerIn: parent
                                            text: thumb.thumbSrc === "" ? "󰋩" : (wallImg.status === Image.Error ? "󰋵" : "󰋩")
                                            color: "#888888"
                                            font.pixelSize: 30
                                            font.family: "Symbols Nerd Font Mono"
                                        }
                                    }

                                }

                                // Inset filename pill (matches clipboard image cards)
                                Rectangle {
                                    anchors {
                                        left:   thumbCard.left
                                        right:  thumbCard.right
                                        bottom: thumbCard.bottom
                                        margins: 6
                                    }
                                    height: 22
                                    radius: 11
                                    z: 2
                                    visible: thumb.isFocused
                                    color: Qt.rgba(0, 0, 0, 0.56)
                                    border.width: 1
                                    border.color: Qt.rgba(1, 1, 1, 0.10)
                                    Row {
                                        anchors { fill: parent; leftMargin: 8; rightMargin: 8 }
                                        spacing: 5
                                        Text {
                                            text: "\u{F02E9}"
                                            font.family: "Symbols Nerd Font Mono"
                                            font.pixelSize: 10
                                            color: root.cPrimary
                                            anchors.verticalCenter: parent.verticalCenter
                                        }
                                        Text {
                                            width: parent.width - 16
                                            text: thumb.path.split('/').pop()
                                            color: "#f2f4f8"
                                            font.pixelSize: 10
                                            elide: Text.ElideRight
                                            anchors.verticalCenter: parent.verticalCenter
                                        }
                                    }
                                }

                                // Delete badge — top-left (matches clipboard tab parity)
                                Rectangle {
                                    anchors {
                                        top:    thumbCard.top
                                        left:   thumbCard.left
                                        topMargin:   6
                                        leftMargin:  6
                                    }
                                    width: 22; height: 22; radius: root.rFull
                                    color: delArea.containsMouse
                                        ? Qt.lighter(root.cSecondary, 1.18) : root.cSecondary
                                    visible: thumb.isFocused || delArea.containsMouse || wpLbArea.containsMouse
                                    z: 20
                                    Text {
                                        anchors.fill: parent
                                        horizontalAlignment: Text.AlignHCenter
                                        verticalAlignment: Text.AlignVCenter
                                        text: "\u{F0A7A}"
                                        color: root.cOnSecondary
                                        font.pixelSize: 11; font.family: "Symbols Nerd Font Mono"
                                    }
                                    MouseArea {
                                        id: delArea
                                        anchors.fill: parent
                                        hoverEnabled: true
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: root.deleteWallpaper(thumb.path)
                                    }
                                }

                                // Preview/expand badge — top-right (matches clipboard tab parity)
                                Rectangle {
                                    anchors {
                                        top:    thumbCard.top
                                        right:  thumbCard.right
                                        topMargin:   6
                                        rightMargin: 6
                                    }
                                    width: 22; height: 22; radius: root.rFull
                                    color: wpLbArea.containsMouse
                                        ? Qt.rgba(root.cPrimary.r, root.cPrimary.g, root.cPrimary.b, 0.88)
                                        : Qt.rgba(0, 0, 0, 0.55)
                                    border.width: 1
                                    border.color: wpLbArea.containsMouse
                                        ? root.cPrimary : Qt.rgba(1, 1, 1, 0.22)
                                    visible: thumb.isFocused || wpLbArea.containsMouse || delArea.containsMouse
                                    z: 20
                                    Text {
                                        anchors.fill: parent
                                        horizontalAlignment: Text.AlignHCenter
                                        verticalAlignment: Text.AlignVCenter
                                        text: "\u{F0E96}"
                                        color: wpLbArea.containsMouse ? root.cOnPrimary : "#ffffff"
                                        font.pixelSize: 11; font.family: "Symbols Nerd Font Mono"
                                    }
                                    MouseArea {
                                        id: wpLbArea
                                        anchors.fill: parent
                                        hoverEnabled: true
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: {
                                            root.lightboxWh = null
                                            root.lightboxPath = thumb.path
                                        }
                                    }
                                }

                                MouseArea {
                                    anchors.fill: thumbCard
                                    hoverEnabled: true
                                    acceptedButtons: Qt.LeftButton | Qt.RightButton
                                    cursorShape: Qt.PointingHandCursor
                                    onEntered: root.focusedIdx = thumb.index
                                    onClicked: function(mouse) {
                                        if (mouse.button === Qt.RightButton) {
                                            root.lightboxWh = null
                                            root.lightboxPath = thumb.path
                                        } else {
                                            root.applyWallpaper(thumb.path)
                                        }
                                    }
                                }
                            } // delegate Item

                            // Empty / loading state
                            Item {
                                anchors.fill: parent
                                visible: root.filtered.length === 0
                                Column {
                                    anchors.centerIn: parent; spacing: 14
                                    Text {
                                        anchors.horizontalCenter: parent.horizontalCenter
                                        text: scanProc.running ? "󱉶"
                                            : root.wallpaperDir ? "󰋩" : "󰉋"
                                        color: root.cOutlineVar; font.pixelSize: 52
                                        font.family: "Symbols Nerd Font Mono"
                                        RotationAnimator on rotation {
                                            from: 0; to: 360; duration: 1200
                                            loops: Animation.Infinite
                                            running: scanProc.running
                                        }
                                    }
                                    Text {
                                        anchors.horizontalCenter: parent.horizontalCenter
                                        text: scanProc.running ? "Scanning…"
                                            : root.wallpaperDir
                                                ? (root.searchText
                                                    ? "No results for \"" + root.searchText + "\""
                                                    : "No wallpapers found in this folder")
                                                : "Click Folder to browse directories"
                                        color: root.cOutline; font.pixelSize: 15
                                    }
                                }
                            }
                        }

                        // ── Wallhaven grid ─────────────────────────────────────
                        GridView {
                            id: whGridView
                            visible: root.activeTab === "wallhaven"
                            Layout.fillWidth: true
                            Layout.fillHeight: true
                            clip: true

                            readonly property int thumbW: 160
                            readonly property int thumbH: 100
                            readonly property int btnH:   26
                            readonly property int itemH:  thumbH + 6 + btnH
                            readonly property int gap:    12
                            readonly property int cols: Math.max(1,
                                Math.floor((width + gap) / (thumbW + gap)))

                            cellWidth:  Math.floor(width / cols)
                            cellHeight: itemH + gap
                            leftMargin: Math.floor((width - (cols * cellWidth)) / 2)
                            rightMargin: leftMargin
                            model: whModel

                            ScrollBar.vertical: ScrollBar {
                                id: whGridScroll
                                policy: (whGridView.contentHeight > whGridView.height) ? ScrollBar.AlwaysOn : ScrollBar.AlwaysOff
                                visible: whGridView.contentHeight > whGridView.height
                                width: 6
                                padding: 1
                                contentItem: Rectangle {
                                    implicitWidth: 4
                                    radius: 2
                                    color: whGridScroll.pressed ? root.cPrimary
                                         : (whGridScroll.hovered ? Qt.lighter(root.cPrimary, 1.2)
                                         : Qt.rgba(root.cPrimary.r, root.cPrimary.g, root.cPrimary.b, 0.45))
                                    Behavior on color { ColorAnimation { duration: 150 } }
                                }
                                background: Rectangle { color: "transparent" }
                            }

                            // Pre-fetch about one row before the bottom so the next
                            // page is already in place as the user starts revealing
                            // the last line — continuous scrolling, no dead stop.
                            // atYEnd stays as a safety net for very slow drags.
                            onContentYChanged: {
                                if (contentY + height >= contentHeight - (cellHeight + 60))
                                    root.fetchWallhavenMore()
                            }
                            onAtYEndChanged: root.fetchWallhavenMore()

                            footer: Item {
                                width: whGridView.width
                                height: 40
                                visible: root.wallhavenResults.length > 0
                                Text {
                                    anchors.centerIn: parent
                                    text: root._whLoadingMore ? "Loading more\u2026"
                                        : (root.whPage >= root.whLastPage
                                            ? "No more results" : "")
                                    color: root.cOutline; font.pixelSize: 12
                                }
                            }

                            delegate: Item {
                                id: whThumb
                                required property var whItem
                                required property int index
                                // Keep the familiar modelData name for the body of
                                // the delegate (ListModel rows expose roles, not
                                // modelData; whItem carries the raw API object).
                                readonly property var modelData: whItem

                                readonly property string whId: modelData.id || ""
                                readonly property string whThumbUrl: (modelData.thumbs && modelData.thumbs.large) ? modelData.thumbs.large : (modelData.thumbs && modelData.thumbs.small ? modelData.thumbs.small : "")
                                readonly property bool isDownloaded: !!root.wallhavenDownloaded[whId]
                                readonly property bool isDownloading: !!root.wallhavenDownloading[whId]
                                readonly property string downloadedPath: root.wallhavenDownloaded[whId] || ""
                                readonly property bool isCurrent: isDownloaded && root.currentWallpaper !== "" && (root.currentWallpaper === downloadedPath || root.currentWallpaper.indexOf("wallhaven-" + whId) !== -1)
                                property bool imgHovered: false
                                property bool btnHovered: false

                                width:  whGridView.cellWidth
                                height: whGridView.cellHeight

                                Column {
                                    anchors.centerIn: parent
                                    spacing: 6
                                    width: whGridView.thumbW

                                    // 1. Image container (rounded with MultiEffect mask)
                                    Item {
                                        id: imgBox
                                        width: whGridView.thumbW
                                        height: whGridView.thumbH
                                        scale: whThumb.imgHovered ? 1.03 : 1.0
                                        Behavior on scale { NumberAnimation { duration: 140; easing.type: Easing.OutCubic } }

                                        Rectangle {
                                            anchors.fill: parent
                                            radius: 20
                                            color: "#181818"
                                        }

                                        // Masked image item
                                        Item {
                                            anchors.fill: parent
                                            layer.enabled: true
                                            layer.effect: MultiEffect {
                                                maskEnabled: true
                                                maskSource: imgMask
                                                maskThresholdMin: 0.5
                                                maskSpreadAtMin: 1.0
                                            }

                                            Rectangle {
                                                id: imgMask
                                                anchors.fill: parent
                                                radius: 20
                                                color: "white"
                                                opacity: 0
                                                layer.enabled: true
                                            }

                                            Image {
                                                anchors.fill: parent
                                                source: whThumb.whThumbUrl
                                                fillMode: Image.PreserveAspectCrop
                                                asynchronous: true
                                                smooth: true
                                                cache: true
                                            }
                                        }

                                        // Border outline
                                        Rectangle {
                                            anchors.fill: parent
                                            radius: 20
                                            color: "transparent"
                                            border.color: whThumb.isCurrent ? root.cPrimary : (whThumb.imgHovered ? root.cPrimary : root.cOutlineVar)
                                            border.width: (whThumb.isCurrent || whThumb.imgHovered) ? 2 : 1
                                            Behavior on border.color { ColorAnimation { duration: 150 } }
                                        }

                                        // Resolution badge (top-left)
                                        Rectangle {
                                            anchors.top: parent.top
                                            anchors.left: parent.left
                                            anchors.margins: 6
                                            height: 18
                                            implicitWidth: resTxt.implicitWidth + 8
                                            radius: 5
                                            color: Qt.rgba(0, 0, 0, 0.72)
                                            Text {
                                                id: resTxt
                                                anchors.centerIn: parent
                                                text: whThumb.modelData.resolution || ""
                                                color: "white"
                                                font.pixelSize: 10
                                                font.weight: Font.Medium
                                            }
                                        }

                                        // Active indicator badge (top-right)
                                        Rectangle {
                                            visible: whThumb.isCurrent
                                            anchors.top: parent.top
                                            anchors.right: parent.right
                                            anchors.margins: 6
                                            width: 22; height: 22
                                            radius: 11
                                            color: root.cPrimary
                                            Text {
                                                anchors.centerIn: parent
                                                text: "󰄬"
                                                color: root.cOnPrimary
                                                font.pixelSize: 13
                                                font.family: "Symbols Nerd Font Mono"
                                            }
                                        }

                                        // GIF badge (top-right, only if not current)
                                        Rectangle {
                                            visible: !whThumb.isCurrent && ((whThumb.modelData.file_type === "image/gif") || (whThumb.whThumbUrl.indexOf(".gif") !== -1))
                                            anchors.top: parent.top
                                            anchors.right: parent.right
                                            anchors.margins: 6
                                            height: 18
                                            implicitWidth: 32
                                            radius: 5
                                            color: root.cPrimary
                                            Text {
                                                anchors.centerIn: parent
                                                text: "GIF"
                                                color: root.cOnPrimary
                                                font.pixelSize: 9
                                                font.weight: Font.Bold
                                            }
                                        }

                                        MouseArea {
                                            anchors.fill: parent
                                            hoverEnabled: true
                                            acceptedButtons: Qt.LeftButton | Qt.RightButton
                                            cursorShape: Qt.PointingHandCursor
                                            onEntered: whThumb.imgHovered = true
                                            onExited:  whThumb.imgHovered = false
                                            onClicked: function(mouse) {
                                                if (mouse.button === Qt.RightButton) {
                                                    // Preview the full-res image in the
                                                    // shared lightbox; remember the source
                                                    // item so Apply downloads + applies it.
                                                    if (whThumb.modelData.path) {
                                                        root.lightboxWh = whThumb.modelData
                                                        root.lightboxPath = whThumb.modelData.path
                                                    }
                                                } else if (whThumb.isDownloaded) {
                                                    root.applyWallpaper(whThumb.downloadedPath)
                                                } else {
                                                    root.downloadWallhaven(whThumb.modelData, true)
                                                }
                                            }
                                        }
                                    }

                                    // 2. Dedicated Action Button (Get / Downloading / Applied / Apply)
                                    Rectangle {
                                        id: getBtn
                                        width: whGridView.thumbW
                                        height: whGridView.btnH
                                        radius: root.rFull
                                        color: whThumb.isDownloading
                                            ? Qt.rgba(root.cPrimary.r, root.cPrimary.g, root.cPrimary.b, 0.22)
                                            : (whThumb.isCurrent
                                                ? (whThumb.btnHovered ? Qt.lighter(root.cPrimary, 1.1) : root.cPrimary)
                                                : (whThumb.isDownloaded
                                                    ? (whThumb.btnHovered ? root.cSurfHiHi : Qt.rgba(root.cPrimary.r, root.cPrimary.g, root.cPrimary.b, 0.12))
                                                    : (whThumb.btnHovered ? root.cSurfHiHi : Qt.rgba(root.cSurfHi.r, root.cSurfHi.g, root.cSurfHi.b, 0.75))))
                                        border.color: (whThumb.isDownloading || whThumb.isCurrent || whThumb.isDownloaded)
                                            ? root.cPrimary
                                            : (whThumb.btnHovered ? root.cPrimary : root.cOutlineVar)
                                        border.width: 1
                                        Behavior on color { ColorAnimation { duration: 130 } }
                                        Behavior on border.color { ColorAnimation { duration: 130 } }

                                        RowLayout {
                                            anchors.centerIn: parent
                                            spacing: 5

                                            Text {
                                                text: whThumb.isDownloading ? "󰇚" : (whThumb.isCurrent ? "󰄬" : (whThumb.isDownloaded ? "󰄬" : "󰇚"))
                                                color: whThumb.isCurrent
                                                    ? root.cOnPrimary
                                                    : ((whThumb.isDownloaded || whThumb.isDownloading) ? root.cPrimary : root.cOnSurfVar)
                                                font.pixelSize: 11
                                                font.family: "Symbols Nerd Font Mono"

                                                //RotationAnimator on rotation {
                                                    //from: 0; to: 360; duration: 900; loops: Animation.Infinite
                                                    //running: whThumb.isDownloading
                                                //}
                                            }

                                            Text {
                                                text: whThumb.isDownloading
                                                    ? "Downloading…"
                                                    : (whThumb.isCurrent ? "Applied" : (whThumb.isDownloaded ? "Apply" : "Get"))
                                                color: whThumb.isCurrent
                                                    ? root.cOnPrimary
                                                    : ((whThumb.isDownloaded || whThumb.isDownloading) ? root.cPrimary : root.cOnSurfVar)
                                                font.pixelSize: 10
                                                font.weight: Font.Medium
                                            }
                                        }

                                        MouseArea {
                                            anchors.fill: parent
                                            hoverEnabled: true
                                            cursorShape: Qt.PointingHandCursor
                                            onEntered: whThumb.btnHovered = true
                                            onExited:  whThumb.btnHovered = false
                                            onClicked: {
                                                if (whThumb.isDownloaded) {
                                                    root.applyWallpaper(whThumb.downloadedPath)
                                                } else {
                                                    root.downloadWallhaven(whThumb.modelData, true)
                                                }
                                            }
                                        }
                                    }
                                }
                            }

                            // Empty / Loading state overlay
                            Item {
                                anchors.fill: parent
                                visible: root.wallhavenLoading || root.wallhavenResults.length === 0
                                Column {
                                    anchors.centerIn: parent
                                    spacing: 14
                                    Text {
                                        anchors.horizontalCenter: parent.horizontalCenter
                                        text: root.wallhavenLoading ? "󱉶" : "󰍉"
                                        color: root.cOutlineVar; font.pixelSize: 52
                                        font.family: "Symbols Nerd Font Mono"
                                        RotationAnimator on rotation {
                                            from: 0; to: 360; duration: 1200
                                            loops: Animation.Infinite
                                            running: root.wallhavenLoading
                                        }
                                    }
                                    Text {
                                        anchors.horizontalCenter: parent.horizontalCenter
                                        text: root.wallhavenLoading
                                            ? "Searching Wallhaven…"
                                            : "Search for wallpapers above"
                                        color: root.cOutline; font.pixelSize: 15
                                    }
                                }
                            }
                        } // whGridView

                        // ── Bottom bar ──────────────────────────────────────
                        Rectangle {
                            Layout.fillWidth: true
                            height: 42
                            radius: 99
                            color: Qt.rgba(root.cOnSecondary.r, root.cOnSecondary.g, root.cOnSecondary.b, 0.3)
                            border.color: root.cOutlineVar
                            border.width: 1

                            RowLayout {
                            id: bottomBar
                            anchors { fill: parent; leftMargin: 8; rightMargin: 8 }
                            spacing: 8

                            // Animation dropdown button
                            Rectangle {
                                id: animBtn
                                height: 30
                                implicitWidth: animBtnRow.implicitWidth + 20
                                radius: root.rFull
                                color: animHov.containsMouse || root.animPopupOpen
                                    ? root.cSurfHiHi
                                    : Qt.rgba(root.cSecCont.r, root.cSecCont.g, root.cSecCont.b, 0.85)
                                border.color: root.animPopupOpen ? root.cPrimary : root.cOutlineVar
                                border.width: 1
                                Behavior on color { ColorAnimation { duration: 120 } }
                                Behavior on border.color { ColorAnimation { duration: 120 } }

                                RowLayout {
                                    id: animBtnRow
                                    anchors.centerIn: parent
                                    spacing: 6
                                    Text {
                                        text: "󰪏"
                                        color: root.cPrimary
                                        font.pixelSize: 14
                                        font.family: "Symbols Nerd Font Mono"
                                    }
                                    Text {
                                        text: root.transType
                                        color: root.cOnSecCont
                                        font.pixelSize: 12
                                        font.weight: Font.Medium
                                    }
                                    Text {
                                        text: root.animPopupOpen ? "󰅃" : "󰅀"
                                        color: root.cOutline
                                        font.pixelSize: 11
                                        font.family: "Symbols Nerd Font Mono"
                                    }
                                }

                                MouseArea {
                                    id: animHov
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: root.animPopupOpen = !root.animPopupOpen
                                }
                            }

                            // Fill-mode pill
                            Rectangle {
                                height: 30
                                implicitWidth: fillLbl.implicitWidth + 20
                                radius: root.rFull
                                color: fillHov.containsMouse
                                    ? root.cSurfHiHi
                                    : Qt.rgba(root.cSecCont.r, root.cSecCont.g, root.cSecCont.b, 0.85)
                                border.color: root.cOutlineVar; border.width: 1
                                Behavior on color { ColorAnimation { duration: 120 } }

                                Text {
                                    id: fillLbl
                                    anchors.centerIn: parent
                                    text: root.fillMode.charAt(0).toUpperCase() + root.fillMode.slice(1)
                                    color: root.cOnSecCont; font.pixelSize: 12
                                }
                                MouseArea {
                                    id: fillHov
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: {
                                        const modes = ["no","crop","fit","stretch"]
                                        const i = modes.indexOf(root.fillMode)
                                        root.fillMode = modes[(i + 1) % modes.length]
                                        appSettings.fillMode = root.fillMode
                                    }
                                }
                            }

                            Item { Layout.fillWidth: true }

                            // duration / angle / fps / steps inputs
                            Repeater {
                                model: [
                                    { lbl: "dur", prop: "transDuration" },
                                    { lbl: "ang", prop: "transAngle"    },
                                    { lbl: "fps", prop: "transFps"      },
                                    { lbl: "stp", prop: "transStep"     }
                                ]
                                delegate: RowLayout {
                                    required property var modelData
                                    spacing: 4
                                    Text {
                                        text: modelData.lbl
                                        color: root.cOutline; font.pixelSize: 11
                                    }
                                    Rectangle {
                                        width: 46; height: 28; radius: root.rFull
                                        color: Qt.rgba(root.cSecCont.r, root.cSecCont.g, root.cSecCont.b, 0.8)
                                        border.color: tiFocus.activeFocus ? root.cPrimary : "transparent"
                                        border.width: 1
                                        Behavior on border.color { ColorAnimation { duration: 120 } }
                                        TextInput {
                                            id: tiFocus
                                            anchors.centerIn: parent; width: parent.width - 10
                                            text: root[modelData.prop]
                                            color: root.cOnSecCont; font.pixelSize: 11
                                            horizontalAlignment: TextInput.AlignHCenter
                                            inputMethodHints: Qt.ImhFormattedNumbersOnly
                                            onEditingFinished: {
                                                root[modelData.prop] = text
                                                appSettings[modelData.prop] = text
                                            }
                                        }
                                    }
                                }
                            }
                            } // bottomBar RowLayout
                        } // bottomBar Rectangle

                    } // ColumnLayout mainCol

                    // ── Animation-type popup overlay (floating above bottom bar, doesn't push layout) ──
                    Rectangle {
                        id: animPopup
                        visible: root.animPopupOpen
                        anchors {
                            bottom: parent.bottom
                            bottomMargin: 68
                            left: parent.left
                            leftMargin: parent.contentLeft + 20
                        }
                        width: Math.min(parent.width - parent.contentLeft - 40, 520)
                        implicitHeight: animFlow.implicitHeight + 20
                        radius: 14
                        color: Qt.rgba(root.cSecCont.r, root.cSecCont.g, root.cSecCont.b, 0.96)
                        border.color: root.cOutlineVar
                        border.width: 1
                        z: 120

                        Flow {
                            id: animFlow
                            anchors {
                                left: parent.left; right: parent.right; top: parent.top
                                margins: 10
                            }
                            spacing: 6

                            Repeater {
                                model: ["any","simple","fade","left","right","top","bottom",
                                        "wipe","wave","grow","center","outer","random"]
                                delegate: Rectangle {
                                    required property string modelData
                                    readonly property bool isCurrent: root.transType === modelData
                                    width: pillTxt.implicitWidth + 18; height: 28
                                    radius: root.rFull
                                    color: isCurrent
                                        ? root.cPrimary
                                        : (pillHov.containsMouse ? root.cSurfHiHi : "transparent")
                                    border.color: isCurrent ? root.cPrimary : root.cOutlineVar
                                    border.width: 1
                                    Behavior on color { ColorAnimation { duration: 100 } }

                                    Text {
                                        id: pillTxt
                                        anchors.centerIn: parent
                                        text: modelData
                                        color: isCurrent ? root.cOnPrimary : root.cOnSecCont
                                        font.pixelSize: 12
                                        font.weight: isCurrent ? Font.Bold : Font.Normal
                                    }
                                    MouseArea {
                                        id: pillHov
                                        anchors.fill: parent
                                        hoverEnabled: true
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: {
                                            root.transType = modelData
                                            appSettings.transType = root.transType
                                            root.animPopupOpen = false
                                        }
                                    }
                                }
                            }
                        }
                    } // animPopup

                    // ── Ratio dropdown popup overlay (floating below Ratio button) ──────
                    Rectangle {
                        id: ratioPopup
                        visible: root.ratioPopupOpen && root.activeTab === "wallhaven"
                        anchors {
                            top: parent.top
                            topMargin: 58
                            right: parent.right
                            rightMargin: 20
                        }
                        width: 220
                        implicitHeight: ratioCol.implicitHeight + 16
                        radius: 14
                        color: Qt.rgba(root.cSecCont.r, root.cSecCont.g, root.cSecCont.b, 0.96)
                        border.color: root.cOutlineVar
                        border.width: 1
                        z: 120

                        Column {
                            id: ratioCol
                            anchors { left: parent.left; right: parent.right; top: parent.top; margins: 8 }
                            spacing: 4

                            Repeater {
                                model: [
                                    { id: "all",   label: "Any Ratio (All)" },
                                    { id: "16x9",  label: "16:9 (Standard)" },
                                    { id: "16x10", label: "16:10 (Productivity)" },
                                    { id: "21x9",  label: "21:9 (Ultrawide)" },
                                    { id: "32x9",  label: "32:9 (Super Ultrawide)" },
                                    { id: "9x16",  label: "9:16 (Portrait / Phone)" },
                                    { id: "4x3",   label: "4:3 (Classic)" },
                                    { id: "1x1",   label: "1:1 (Square)" }
                                ]
                                delegate: Rectangle {
                                    required property var modelData
                                    readonly property bool isSelected: root.wallhavenRatio === modelData.id
                                    width: parent.width; height: 30
                                    radius: 8
                                    color: isSelected
                                        ? root.cPrimary
                                        : (rItemHov.containsMouse ? root.cSurfHiHi : "transparent")
                                    Behavior on color { ColorAnimation { duration: 100 } }

                                    RowLayout {
                                        anchors { fill: parent; leftMargin: 10; rightMargin: 10 }
                                        spacing: 8
                                        Text {
                                            text: modelData.label
                                            color: isSelected ? root.cOnPrimary : root.cOnSecCont
                                            font.pixelSize: 12
                                            font.weight: isSelected ? Font.Bold : Font.Normal
                                            Layout.fillWidth: true
                                        }
                                        Text {
                                            visible: isSelected
                                            text: "󰄬"
                                            color: root.cOnPrimary
                                            font.pixelSize: 12
                                            font.family: "Symbols Nerd Font Mono"
                                        }
                                    }

                                    MouseArea {
                                        id: rItemHov
                                        anchors.fill: parent
                                        hoverEnabled: true
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: {
                                            root.wallhavenRatio = modelData.id
                                            root.ratioPopupOpen = false
                                            root.fetchWallhaven(root.wallhavenQuery)
                                        }
                                    }
                                }
                            }
                        }
                    } // ratioPopup

                } // Rectangle panelContent

                // ── Lightbox preview (right-click a tile) ────────────────────
                // Top-most child of `panel` so it renders inside the layershell
                // mask (mask: Region { item: panel }). A scrim click dismisses the
                // preview; hoverEnabled stays false on the MouseArea, so hover
                // events walk past it and the grid tiles below still light up.
                // Escape and a click on the focus card also dismiss.
                Rectangle {
                    id: lightbox
                    anchors.fill: parent
                    visible: root.lightboxPath !== ""
                    color: Qt.rgba(0, 0, 0, 0.74)
                    radius: 20
                    z: 400

                    // While a preview is open the overlay owns the arrow keys so
                    // left/right (and up/down) cycle the coverflow, Escape
                    // dismisses and Enter applies. Focus hands back to the search
                    // field on close, so native caret/selection editing is only
                    // ever borrowed while the lightbox is up.
                    focus: visible
                    onVisibleChanged: if (visible) lightbox.forceActiveFocus()
                                      else searchIn.forceActiveFocus()
                    Keys.onLeftPressed:   function(e) { root.cycleLightbox(-1); e.accepted = true }
                    Keys.onRightPressed:  function(e) { root.cycleLightbox(+1); e.accepted = true }
                    Keys.onUpPressed:     function(e) { root.cycleLightbox(-1); e.accepted = true }
                    Keys.onDownPressed:   function(e) { root.cycleLightbox(+1); e.accepted = true }
                    Keys.onEscapePressed: function(e) { root.lightboxPath = ""; root.lightboxWh = null; e.accepted = true }
                    Keys.onReturnPressed: function(e) {
                        if (root.lightboxWh) root.downloadWallhaven(root.lightboxWh, true)
                        else root.applyWallpaper(root.lightboxPath)
                        root.lightboxPath = ""
                        root.lightboxWh = null
                        e.accepted = true
                    }

                    // Scrim: click-away closes. A plain MouseArea with
                    // hoverEnabled: false does not consume hover events, so the
                    // delegates underneath keep receiving onEntered/onExited.
                    MouseArea {
                        anchors.fill: parent
                        hoverEnabled: false
                        onClicked: root.lightboxPath = ""
                    }

                    // Scrollwheel cycles the local folder coverflow in tandem
                    // with left/right arrow keys.
                    WheelHandler {
                        enabled: root.activeTab === "local" && root.lightboxPath !== ""
                        onWheel: function(e) {
                            const d = e.angleDelta.y !== 0 ? e.angleDelta.y : e.angleDelta.x
                            if (d !== 0) root.cycleLightbox(d > 0 ? -1 : 1)
                            e.accepted = true
                        }
                    }

                    Column {
                        id: lbCol
                        anchors.centerIn: parent
                        spacing: 12

                        // Aspect-fit within the panel preserving AR; falls back to
                        // a modest default box until sourceSize resolves. The local
                        // tab widens the coverflow stage to all but a 20px margin at
                        // the panel edge so the prev/next thumbs stick out well
                        // beyond the focus card; wallhaven keeps the plain
                        // single-card layout and still loads only the focused image.
                        property real availW: panel.width  - 120
                        property real availH: panel.height - 180
                        // Size driver: the local tab reads the focused carousel
                        // cell's own (already decoded) sourceSize, so the incoming
                        // focus box is right from the first animation frame — no
                        // grow-into-place. Wallhaven keeps the lbImg driver.
                        property real iw: root.activeTab === "local"
                            ? (lbStage.focusCell && lbStage.focusCell.srcW > 0
                                ? lbStage.focusCell.srcW : 16)
                            : (lbImg.sourceSize.width  > 0 ? lbImg.sourceSize.width  : 16)
                        property real ih: root.activeTab === "local"
                            ? (lbStage.focusCell && lbStage.focusCell.srcH > 0
                                ? lbStage.focusCell.srcH : 9)
                            : (lbImg.sourceSize.height > 0 ? lbImg.sourceSize.height : 9)
                        property real fit: Math.min(availW / iw, availH / ih, 1)
                        property real boxW: Math.max(240, Math.min(availW, iw * fit))
                        property real boxH: Math.max(140, Math.min(availH, ih * fit))
                        property real stageW: root.activeTab === "local"
                            ? panel.width - 40 : lbCol.boxW

                        // ── Coverflow stage: the nearby wallpapers are persistent
                        //    delegates that slide + scale between the prev / focus
                        //    / next roles instead of swapping slot contents, so a
                        //    cycle never blanks or reloads. ────────────────────
                        Item {
                            id: lbStage
                            width:  lbCol.stageW
                            height: lbCol.boxH
                            clip: true
                            Behavior on height { NumberAnimation { duration: 200; easing.type: Easing.OutCubic } }

                            // Shared neighbour width: from the stage edge up to
                            // 60px underneath the focus card (hidden behind it).
                            readonly property real nbW: Math.max(0,
                                (lbStage.width - lbCol.boxW) / 2 + 60)

                            // Absolute index of the previewed image; falls back to
                            // the list head if a live search dropped it from view.
                            readonly property int focusIdx: {
                                const i = root.filtered.indexOf(root.lightboxPath)
                                return i >= 0 ? i : 0
                            }

                            // The role-0 cell; its decoded image sizes the focus box.
                            property Item focusCell: null

                            Repeater {
                                // Model-gated (never visible-gated) and only while
                                // the lightbox is open; wallhaven keeps its own
                                // single-card preview.
                                model: root.activeTab === "local" && root.lightboxPath !== ""
                                    ? root.filtered : []
                                delegate: Item {
                                    id: carCell
                                    required property int    index
                                    required property string modelData

                                    // Role relative to the focused image, wrapped
                                    // so the preview cycles circularly with the grid:
                                    // the list's last image sits to the left of the
                                    // first one (and vice-versa at the other end).
                                    readonly property int role: {
                                        const n = root.filtered.length
                                        let r = index - lbStage.focusIdx
                                        if (n > 2) {
                                            if (r >  n / 2) r -= n
                                            if (r < -n / 2) r += n
                                        }
                                        return r
                                    }
                                    readonly property bool near: Math.abs(role) <= 2
                                    readonly property real srcW: carImg.sourceSize.width
                                    readonly property real srcH: carImg.sourceSize.height
                                    onRoleChanged: if (role === 0) lbStage.focusCell = carCell
                                    Component.onCompleted: if (role === 0) lbStage.focusCell = carCell

                                    x: role === 0 ? (lbStage.width - lbCol.boxW) / 2
                                       : role === -1 ? 0
                                       : role === 1 ? lbStage.width - lbStage.nbW
                                       : role < -1 ? -lbStage.nbW
                                       : lbStage.width
                                    width: role === 0 ? lbCol.boxW : lbStage.nbW
                                    // y tracks the (animated) height on both sides,
                                    // so no Behavior on y is needed.
                                    y: (lbStage.height - height) / 2
                                    height: role === 0 ? lbCol.boxH : lbCol.boxH * 0.8
                                    z: role === 0 ? 10 : 1
                                    visible: near

                                    Behavior on x      { NumberAnimation { duration: 260; easing.type: Easing.OutCubic } }
                                    Behavior on width  { NumberAnimation { duration: 260; easing.type: Easing.OutCubic } }
                                    Behavior on height { NumberAnimation { duration: 260; easing.type: Easing.OutCubic } }

                                    Image {
                                        id: carImg
                                        anchors.fill: parent
                                        source: carCell.near ? "file://" + carCell.modelData : ""
                                        // Crop everywhere: at rest the focus box
                                        // matches the image AR exactly (crop ==
                                        // fit), so gaining/losing focus never
                                        // triggers a fit/crop re-flow pop mid-slide —
                                        // just a smooth expand in / collapse out.
                                        fillMode: Image.PreserveAspectCrop
                                        asynchronous: true
                                        cache: true
                                        smooth: true
                                        layer.enabled: carCell.near
                                        layer.effect: MultiEffect {
                                            maskEnabled: true
                                            maskSource: carMask
                                            maskThresholdMin: 0.5
                                            maskSpreadAtMin: 1.0
                                        }
                                    }

                                    // 20px rounded-corner mask, follows the cell.
                                    Item {
                                        id: carMask
                                        anchors.fill: parent
                                        opacity: 0
                                        layer.enabled: true
                                        Rectangle {
                                            anchors.fill: parent
                                            radius: 20
                                            color: "white"
                                        }
                                    }
                                }
                            }

                            // Local mode: lbCard (and its click-catcher) is hidden,
                            // so a centered MouseArea keeps click-on-focus-to-close.
                            MouseArea {
                                visible: root.activeTab === "local"
                                anchors.centerIn: parent
                                width: lbCol.boxW
                                height: lbCol.boxH
                                cursorShape: Qt.PointingHandCursor
                                onClicked: root.lightboxPath = ""
                            }

                            // Wallhaven keeps the classic single-card preview; on
                            // the local tab lbCard hides itself (lbImg stays alive
                            // as the aspect-ratio size driver) and the role-0
                            // carousel delegate paints the focused image instead.
                            Rectangle {
                                id: lbCard
                                visible: root.activeTab !== "local"
                                anchors.centerIn: parent
                                z: 10
                                width: lbCol.boxW
                                height: lbCol.boxH
                                Behavior on width  { NumberAnimation { duration: 200; easing.type: Easing.OutCubic } }
                                Behavior on height { NumberAnimation { duration: 200; easing.type: Easing.OutCubic } }
                                radius: 20
                                color: "#111111"
                                clip: true
                                // QtQuick clip is rectangular and ignores radius, so the
                                // 20px rounding comes from a MultiEffect layer mask.
                                layer.enabled: true
                                layer.effect: MultiEffect {
                                    maskEnabled: true
                                    maskSource: lbMask
                                    maskThresholdMin: 0.5
                                    maskSpreadAtMin: 1.0
                                }

                                Image {
                                    id: lbImg
                                    anchors.fill: parent
                                    source: root.lightboxPath === "" ? ""
                                        : (root.lightboxPath.indexOf("http") === 0
                                            ? root.lightboxPath : "file://" + root.lightboxPath)
                                    fillMode: Image.PreserveAspectFit
                                    asynchronous: true
                                    cache: true
                                    smooth: true
                                    mipmap: false
                                    // Cross-fade + subtle pop whenever the focused
                                    // image changes so ← / → cycling glides instead
                                    // of snapping to the next wallpaper.
                                    onSourceChanged: { lbFade.restart(); lbPop.restart() }
                                    NumberAnimation on opacity {
                                        id: lbFade
                                        from: 0.25; to: 1.0
                                        duration: 180
                                        easing.type: Easing.OutCubic
                                    }
                                }

                                NumberAnimation on scale {
                                    id: lbPop
                                    from: 0.965; to: 1.0
                                    duration: 220
                                    easing.type: Easing.OutCubic
                                }

                                // Click on the focus card dismisses the preview
                                // too (the scrim's own click-away also closes).
                                MouseArea {
                                    anchors.fill: parent
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: root.lightboxPath = ""
                                }

                                // Rounded-corner mask source (20px) sampled by the
                                // MultiEffect above; invisible in the scene graph.
                                Item {
                                    id: lbMask
                                    anchors.fill: parent
                                    opacity: 0
                                    layer.enabled: true
                                    Rectangle {
                                        anchors.fill: parent
                                        radius: 20
                                        color: "white"
                                    }
                                }
                            }
                        }

                        RowLayout {
                            width: lbStage.width
                            spacing: 10

                            Text {
                                Layout.fillWidth: true
                                text: root.lightboxPath.split("/").pop()
                                color: root.cOnSecCont
                                font.pixelSize: 13
                                elide: Text.ElideRight
                            }

                            Rectangle {
                                Layout.preferredWidth: applyText.implicitWidth + 28
                                Layout.preferredHeight: 32
                                radius: root.rFull
                                color: lbApplyArea.containsMouse
                                    ? Qt.lighter(root.cPrimary, 1.12) : root.cPrimary
                                Text {
                                    id: applyText
                                    anchors.centerIn: parent
                                    text: "\u{F0420} Apply"
                                    color: root.cOnPrimary
                                    font.pixelSize: 12
                                    font.family: "Symbols Nerd Font Mono"
                                }
                                MouseArea {
                                    id: lbApplyArea
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: {
                                        if (root.lightboxWh)
                                            root.downloadWallhaven(root.lightboxWh, true)
                                        else
                                            root.applyWallpaper(root.lightboxPath)
                                        root.lightboxPath = ""
                                        root.lightboxWh = null
                                    }
                                }
                            }
                        }
                    }
                } // lightbox

            } // Item mainWindow
        } // popupContent
    } // PanelWindow
} // root
