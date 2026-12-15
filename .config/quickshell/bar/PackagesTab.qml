import QtQuick
import QtQuick.Layouts
import QtQuick.Controls
import Quickshell
import Quickshell.Io

// ═══════════════════════════════════════════════════════════════════════════
//  PackagesTab.qml — launcher "Packages" sub-tab (Apps | Groups | Packages).
//
//  A Material-You browser/searcher over the OS's active package backends:
//    • native  (pacman repos, incl. chaotic-aur)
//    • aur     (paru / yay, search only)
//    • flatpak (Flathub)
//  The tab only lists, searches and multi-selects. Install / uninstall / update run
//  inline: scripts/pkg-priv-run.sh puts scripts/pkg-action.sh on a PTY holding one
//  sudo ticket, so the password collected here authenticates the whole transaction
//  (no second prompt, no pkexec dialog, no review screen) and the live output
//  streams into the log overlay below. The password goes to the child through its
//  environment only - never written to the terminal, which would echo it back.
//
//  Reads `query` (bound to the launcher's shared search field). Data comes from
//  scripts/pkg-query.sh (JSON); actions go through scripts/pkg-action.sh.
// ═══════════════════════════════════════════════════════════════════════════

Item {
    id: tabRoot

    property string query: ""

    // The query the cached `remote` results correspond to. Used to skip re-running
    // (and killing) the remote search when the tab is re-shown with an unchanged
    // query — that re-run is what lost results across sub-tab switches.
    property string _lastRunQuery: ""
    // Latest query requested while a stream is still running; started on exit
    // (we never kill mid-stream — that raced and corrupted the NDJSON).
    property string _pendingQ: ""

    property var selected: []        // array of selected package records
    property bool busy: false        // a transaction terminal is open
    property string error: ""

    // Remote (repo / AUR / Flathub) search results, merged over the local index.
    property var remote: []
    property bool remoteLoading: false

    // Row context menu state.
    property var ctxMenu: ({ open: false, x: 0, y: 0, rec: null })

    // Persisted installed set (instant; refreshed by PackagesIndex).
    readonly property var index: PackagesIndex.installed

    // What the list shows. Empty query -> the whole installed index, which is already
    // grouped by repo. Otherwise the instant local natural matches (see localFilter)
    // merged with any remote results: installed first, then closest name to the query,
    // then native / AUR / Flathub, then shortest name, then alphabetical.
    readonly property var packages: {
        const q = query.trim().toLowerCase()
        if (q === "") return index
        const rank = { native: 0, aur: 1, flatpak: 2 }
        // Sort first (installed, then relevance, then native/aur/flatpak, then name)
        // and only then de-dupe by name, so a package that exists in both Chaotic-Aur
        // (native, arrives with sizes) and the live AUR is shown once as the binary
        // row - regardless of which backend streamed in first. Same-name duplicates
        // always score identically, so the repo rank right after relevance is what
        // still decides those, and the binary row keeps winning.
        //
        // Relevance deliberately outranks the repo here, unlike the empty-query view:
        // while you are typing, the closest name is the result you came for, and a
        // native row that only mentions the term in its description must not bury an
        // AUR row literally called that. Repo rank still breaks every tie, so among the
        // description-only matches native leads AUR leads Flathub.
        const all = localFilter(q).concat(remote)
        const toks = qTokens(q)
        // Score each row once up front rather than re-running the matcher on every
        // comparison: the list is rebuilt per keystroke.
        const dec = all.map(r => ({
            r: r,
            n: String(r.name || "").toLowerCase(),
            s: qRel(toks, q, r.name)
        }))
        dec.sort((a, b) => {
            const ai = a.r.installed === true ? 0 : 1
            const bi = b.r.installed === true ? 0 : 1
            if (ai !== bi) return ai - bi
            if (a.s !== b.s) return a.s - b.s
            const ar = rank[a.r.source] ?? 9, br = rank[b.r.source] ?? 9
            if (ar !== br) return ar - br
            if (a.n.length !== b.n.length) return a.n.length - b.n.length
            return a.n < b.n ? -1 : (a.n > b.n ? 1 : 0)
        })
        const seen = {}, out = []
        for (const d of dec) {
            const k = String(d.r.name)
            if (seen[k]) continue
            seen[k] = 1
            out.push(d.r)
        }
        return out
    }

    readonly property int _count: selected.length
    readonly property bool _anyNotInstalled: selected.some(r => r.installed !== true)
    readonly property bool _anyInstalled: selected.some(r => r.installed === true)

    function keyOf(r) { return r.source + ":" + r.name }
    function isSelected(r) {
        const k = keyOf(r)
        for (const s of selected) if (keyOf(s) === k) return true
        return false
    }
    function toggle(r) {
        const k = keyOf(r)
        const cur = selected.slice()
        const i = cur.findIndex(s => keyOf(s) === k)
        if (i === -1) cur.push(r)
        else cur.splice(i, 1)
        selected = cur
    }
    function clearSelection() { selected = [] }

    // ── Keyboard navigation ───────────────────────────────────────────────
    // The launcher's search field keeps keyboard focus, so it forwards Up/Down
    // and Enter here. moveFocus drives the ListView's currentIndex (and scrolls
    // it into view); activateCurrent toggles the focused row exactly like a
    // left-click; resetFocus clears the index when the query changes.
    function moveFocus(delta) {
        const n = list.count
        if (n === 0) return
        let i = list.currentIndex
        if (i < 0) i = delta > 0 ? 0 : n - 1
        else i = Math.max(0, Math.min(n - 1, i + delta))
        list.currentIndex = i
        list.positionViewAtIndex(i, ListView.Contain)
    }
    function activateCurrent() {
        const n = list.count
        if (n === 0) return
        const i = (list.currentIndex >= 0 && list.currentIndex < n) ? list.currentIndex : 0
        const rec = packages[i]
        if (rec) toggle(rec)
    }
    function resetFocus() { list.currentIndex = -1 }

    function selectAllShown() {
        const cur = selected.slice()
        for (const r of packages) {
            const k = keyOf(r)
            if (!cur.some(s => keyOf(s) === k)) cur.push(r)
        }
        selected = cur
    }

    // Instant natural filter over the persisted installed index (no subprocess).
    // Mirrors scripts/pkg-query.sh: the query is split on the separators package
    // names use ('-', '_', '.') and every token must hit the record, so
    // "qoder ide bin" -- and "qoderidebin" -- find qoder-ide-bin. Single-token
    // queries keep the plain substring behaviour.
    function qTokens(q) {
        return String(q || "").toLowerCase().split(/[\-_.\s]+/).filter(t => t.length > 0)
    }
    function qCompact(s) { return String(s || "").toLowerCase().replace(/[\-_.]/g, "") }
    // How closely a NAME matches the query, for list order (not filtering):
    // 0 exact, 1 prefix, 2 substring, 3 every token in the name, 4 some token in
    // the name, 5 reached only through the description. Comparing the separator-
    // stripped forms is what makes "upscaler" beat "jdpixelupscaler" while still
    // letting "qoder ide bin" score qoder-ide-bin as an exact hit.
    function qRel(toks, q, name) {
        const n = String(name || "").toLowerCase()
        const nc = qCompact(name)
        const qc = qCompact(q)
        if (qc !== "") {
            if (nc === qc) return 0
            if (nc.indexOf(qc) === 0) return 1
            if (nc.indexOf(qc) > 0) return 2
        }
        if (toks.length === 0) return 5
        let all = true, any = false
        for (const t of toks) {
            if (n.indexOf(t) !== -1 || nc.indexOf(t) !== -1) any = true
            else all = false
        }
        if (all) return 3
        return any ? 4 : 5
    }
    function qMatch(toks, name, desc) {
        if (toks.length === 0) return true
        const n = String(name || "").toLowerCase()
        const nc = n.replace(/[\-_.]/g, "")
        const d = String(desc || "").toLowerCase()
        for (const t of toks) {
            if (n.indexOf(t) === -1 && nc.indexOf(t) === -1 && d.indexOf(t) === -1)
                return false
        }
        return true
    }
    function localFilter(q) {
        const toks = qTokens(q)
        const out = []
        for (const r of index) {
            if (qMatch(toks, r.name, r.description)) out.push(r)
        }
        return out
    }

    // Best-effort icon: flatpak ships its app-id as a themed icon name; native /
    // AUR names often match a desktop entry. "" => caller shows the ghost glyph.
    function iconFor(r) {
        if (r.icon) {
            const p = Quickshell.iconPath(String(r.icon), true)
            if (p) return p
        }
        const raw = String(r.name || "").trim()
        if (!raw) return ""
        const stripped = raw.replace(/-(bin|git|appimage|nightly|beta|alpha|hg|svn|bzr)$/i, "")
        const cands = [raw]
        if (stripped && stripped !== raw) cands.push(stripped)
        const baseNoIde = stripped.replace(/-ide$/i, "")
        if (baseNoIde && baseNoIde !== stripped) cands.push(baseNoIde)
        for (let i = 0; i < cands.length; i++) {
            const c = cands[i]
            try {
                const e = DesktopEntries.byId(c)
                if (e && e.icon) {
                    const p = Quickshell.iconPath(e.icon, true)
                    if (p) return p
                }
            } catch (err) { /* byId throws on miss */ }
            const p = Quickshell.iconPath(c, true)
            if (p) return p
        }
        return ""
    }

    function sourceLabel(s) {
        return s === "aur" ? "AUR" : s === "flatpak" ? "Flathub" : "Native"
    }

    // Remote search is only needed for a non-empty query; the installed view is
    // served straight from the persisted index (no subprocess).
    function refresh(force) {
        const q = query.trim()
        if (q === "") {
            remote = []
            remoteLoading = false
            error = ""
            _lastRunQuery = ""
            _pendingQ = ""
            queryProc._acc = []
            queryProc.running = false
            return
        }
        // Re-entering the tab with the same query reuses cached results instead of
        // re-issuing the subprocess (which raced with its own restart and surfaced
        // a spurious failure). `force` re-runs after an install/uninstall tx.
        if (!force && q === _lastRunQuery) return
        // A run is already streaming: don't kill it. Stash the latest query and
        // start it when the current one exits (serialized, race-free).
        if (queryProc.running) { _pendingQ = q; return }
        startSearch(q)
    }

    // Begin a fresh stream for `q`. Clears any prior results/accumulator.
    function startSearch(q) {
        error = ""
        remoteLoading = true
        remote = []
        queryProc._acc = []
        _lastRunQuery = q
        queryProc._q = q
        queryProc.running = true
    }

    // Build the argv group list (native:a,b aur:c flatpak:d) for pkg-action.sh.
    // Not shell-quoted: it is handed over as argv.
    function buildGroups(recs) {
        const g = { native: [], aur: [], flatpak: [] }
        for (const r of recs) if (g[r.source]) g[r.source].push(r.name)
        const parts = []
        if (g.native.length)  parts.push("native:" + g.native.join(","))
        if (g.aur.length)     parts.push("aur:" + g.aur.join(","))
        if (g.flatpak.length) parts.push("flatpak:" + g.flatpak.join(","))
        return parts
    }

    // Transaction overlay state. Authenticated once, through pkg-priv-run.sh, which
    // holds a PTY + sudo ticket for the whole run; the output streams inline. Nothing
    // is ever asked back: --noconfirm plus paru --skipreview suppress the prompts, and
    // flatpak is driven non-interactively and needs no authorisation, so there is
    // deliberately no answer field here.
    property bool   txAuthOpen: false
    property bool   txLogOpen: false
    property string txTitle: ""
    property string txVerb: ""
    property var    txParts: []
    property bool   txNeedsSudo: false
    property string txAuthError: ""
    ListModel { id: txLogModel }
    property int    txExitCode: -1
    // Whether the log should keep following the tail of the stream. Driven only by
    // user intent (see txLogList): scrolling away clears it, reaching the bottom or
    // the "Jump to latest" pill restores it. Never derived from atYEnd alone, because
    // appending a line moves the tail away for a frame and would clear it by itself.
    property bool   _txStick: true

    // The stream is a log, not a terminal, so escape sequences must never survive as
    // text. Two families were leaking:
    //  - CSI with private parameters (\x1b[?25l cursor on/off), which the old
    //    [0-9;]*[a-zA-Z] pattern could not match, so "[?25l" printed as literal text;
    //  - the UAPI.15 "OSC 3008" context markers systemd prints for real terminals:
    //    pam_systemd emits \x1b]3008;start=…;user=…;hostname=…;machineid=…;bootid=…;
    //    comm=sudo;targetuser=root;type=session around every elevated command, and
    //    /etc/profile.d/80-systemd-osc-context.sh (a systemd 262 symlink) emits the
    //    type=shell / type=command ones around every prompt. They wrap whole lines.
    // Now that the transaction runs on a PTY they are unavoidable at the source (the
    // integration checks $TERM, not who is reading), so scrubbing here is the right
    // layer: we render text, not terminal semantics.
    // Unterminated strings are dropped as well, since SplitParser can cut a sequence
    // at a newline. Tabs and CR stay: tabs are pacman's column layout, CR is collapsed
    // per line in _appendLog.
    function _stripAnsi(s) {
        return String(s || "")
            .replace(/\x1b[\x40-\x5a\x5c-\x5f][^\x07\x1b]*(\x07|\x1b\\)?/g, "")  // OSC/DCS/APC/PM/SOS
            .replace(/\x1b\[[0-9;?]*[\x20-\x2f]*[@-\x7e]/g, "")                  // CSI, incl. ?25l
            .replace(/\x1b[@-\x7e]?/g, "")                                        // leftover ESC pairs
            .replace(/[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]/g, "")                     // other control bytes
    }

    // A PTY terminates lines with \r\n and redraws progress with a bare \r. Inside one
    // \n-delimited chunk the last \r segment is what a terminal would be showing, so
    // collapse to it rather than logging a line per progress tick.
    property bool _txLogLastCr: false

    function _appendLog(line) {
        const s = String(line || "")
        const isCr = s.length > 0 && s.charCodeAt(0) === 0x1e
        const seg = (isCr ? s.slice(1) : s).replace(/\r$/, "").split("\r")
        const clean = _stripAnsi(seg[seg.length - 1]).replace(/\s+$/, "")
        if (clean === "") return
        // Where the reader is parked, captured before the model can shift under them.
        // Content coordinates: indexAt() speaks the contentItem's space, not the view's.
        const pin = (!isCr && !_txStick)
                    ? txLogList.indexAt(txLogList.width / 2, txLogList.contentY + 2) : -1
        let trimmed = false
        if (isCr && _txLogLastCr && txLogModel.count > 0) {
            txLogModel.setProperty(txLogModel.count - 1, "lineText", clean)
        } else {
            txLogModel.append({ lineText: clean })
            if (txLogModel.count > 350) { txLogModel.remove(0); trimmed = true }
        }
        _txLogLastCr = isCr
        if (isCr) return
        Qt.callLater(function() {
            if (txLogList.count === 0) return
            if (_txStick) { txLogList.positionViewAtEnd(); return }
            // The trim dropped a line above the viewport, so every index moved down by
            // one; re-pin the line they are reading. The removed row itself cannot be
            // measured - it is off-screen and never realised - but its successor's
            // content y is exact whatever the delegate heights are.
            if (trimmed && pin > 0) {
                const it = txLogList.itemAtIndex(pin - 1)
                if (it) txLogList.contentY = it.y
            }
        })
    }

    // One spawn, one authentication. pkg-priv-run.sh allocates the PTY, opens the
    // ticket from HC_SUDO_PW, drops the password from the environment and runs the
    // transaction with --noconfirm / --skipreview. argv, not a shell string, so a
    // package name can never be re-interpreted by a second shell, and the password is
    // never typed into the terminal (a PTY echoes input straight back into the log).
    function _startTx(password) {
        txAuthOpen = false
        txAuthError = ""
        txLogOpen = true
        txLogModel.clear()
        _txLogLastCr = false
        _txStick = true          // a new transaction starts parked at the tail
        txExitCode = -1
        busy = true
        dispatchProc.environment = password ? ({ HC_SUDO_PW: password }) : ({})
        dispatchProc.command = ["bash", Config.barDir + "/scripts/pkg-priv-run.sh", txVerb]
                               .concat(txParts)
        dispatchProc.running = false
        dispatchProc.running = true
    }

    function dispatch(verb, recs) {
        if (busy || recs.length === 0) return
        const parts = buildGroups(recs)
        if (parts.length === 0) return
        const title = verb.charAt(0).toUpperCase() + verb.slice(1)
        txVerb = verb
        txParts = parts
        txTitle = title
        txNeedsSudo = parts.some(p => p.indexOf("native:") !== -1 || p.indexOf("aur:") !== -1)
        clearSelection()
        ctxMenu = ({ open: false, x: 0, y: 0, rec: null })
        if (txNeedsSudo) {
            txAuthError = ""
            txPwInput.text = ""
            txAuthOpen = true
            Qt.callLater(function() { txPwInput.forceActiveFocus() })
        } else {
            _startTx("")
        }
    }

    // ── Remote search process (native repo + AUR + Flathub) ──────────────────
    Process {
        id: queryProc
        property string _q: ""
        property var _acc: []          // accumulated records for the current stream
        command: ["bash", Config.barDir + "/scripts/pkg-query.sh", "search", _q]
        // NDJSON: the script streams one JSON array per backend as it finishes.
        // Append each to _acc and republish `remote` so native/AUR render before
        // Flathub lands. `packages` de-dupes + sorts the accumulated set.
        stdout: SplitParser {
            splitMarker: "\n"
            onRead: function(line) {
                const s = line.trim()
                if (s === "") return
                let d
                try { d = JSON.parse(s) } catch (e) { return }
                if (!Array.isArray(d)) return
                // Capture scroll BEFORE republishing: a full model reassign makes
                // ListView reset to originY=0, snapping the user to the top when a
                // later source (Flathub) lands.
                const prevY = list.contentY
                queryProc._acc = queryProc._acc.concat(d)
                tabRoot.remote = queryProc._acc
                tabRoot.error = ""
                // Re-apply the offset once the view has re-laid out (streaming
                // appends grow the list downward, so the saved offset stays valid;
                // clamp in case the new content is shorter than the viewport).
                if (prevY > 0) {
                    Qt.callLater(function() {
                        list.contentY = Math.max(0,
                            Math.min(prevY, list.contentHeight - list.height))
                    })
                }
            }
        }
        onExited: function(exitCode) {
            running = false
            tabRoot.remoteLoading = false
            // Genuine failure = no records AND non-zero exit, and only while a
            // non-empty query is still the active one (a cleared/empty query that
            // killed the run must not surface an error).
            if (tabRoot.query.trim() !== "" && queryProc._acc.length === 0 && exitCode !== 0)
                tabRoot.error = "Package search failed"
            // Start the latest query typed while this run was in flight.
            if (tabRoot._pendingQ !== "") {
                const pq = tabRoot._pendingQ
                tabRoot._pendingQ = ""
                if (pq !== queryProc._q) tabRoot.startSearch(pq)
            }
        }
    }

    // ── Transaction process (streamed inline in launcher) ──────────────────
    Process {
        id: dispatchProc
        command: ["true"]
        // Nothing writes here any more - the prompts this existed for are suppressed at
        // the source. Left enabled because that is the configuration that was verified,
        // and it is not load-bearing either way: `script -c` runs its child to
        // completion even when its own stdin is already at EOF.
        stdinEnabled: true
        stdout: SplitParser {
            splitMarker: "\n"
            onRead: function(line) { tabRoot._appendLog(line) }
        }
        stderr: SplitParser {
            splitMarker: "\n"
            onRead: function(line) { tabRoot._appendLog(line) }
        }
        onExited: function(exitCode) {
            running = false
            tabRoot.busy = false
            tabRoot.txExitCode = exitCode
            // 126 from pkg-priv-run.sh = it stopped before touching anything (missing
            // or wrong password, or the ticket could not be shared). Send the user back
            // to the prompt instead of reporting a generic failure.
            if (exitCode === 126 && tabRoot.txNeedsSudo) {
                tabRoot.txLogOpen = false
                tabRoot.txAuthError = "Not authenticated — nothing was changed. Try again."
                tabRoot.txAuthOpen = true
                txPwInput.text = ""
                Qt.callLater(function() { txPwInput.forceActiveFocus() })
                return
            }
            PackagesIndex.rescan()   // refresh + persist the installed index
            tabRoot.refresh(true)    // re-run the active remote search after a tx
        }
    }

    // Debounced remote search on typing (local matches are already instant).
    Timer {
        id: debounce
        interval: 300
        repeat: false
        onTriggered: tabRoot.refresh()
    }
    onQueryChanged: debounce.restart()
    onVisibleChanged: if (visible) {
        if (!PackagesIndex.loaded) PackagesIndex.ensureStartupScan()
        refresh()
    }

    // ── Layout ──────────────────────────────────────────────────────────────
    ColumnLayout {
        anchors.fill: parent
        anchors.margins: 2
        spacing: 6

        // Action bar
        RowLayout {
            Layout.fillWidth: true
            Layout.preferredHeight: 32
            spacing: 8

            Text {
                text: tabRoot._count > 0
                      ? (tabRoot._count + " selected")
                      : (tabRoot.packages.length + " packages")
                font.pixelSize: 11
                color: Theme.cOnSurf
                opacity: 0.75
            }
            Rectangle {
                visible: tabRoot._count > 0
                Layout.preferredHeight: 20
                Layout.preferredWidth: clrTxt.implicitWidth + 16
                radius: 10
                color: clrMa.containsMouse
                       ? Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.14)
                       : "transparent"
                border.width: 1
                border.color: Qt.rgba(Theme.cOutline.r, Theme.cOutline.g, Theme.cOutline.b, 0.3)
                Text {
                    id: clrTxt
                    anchors.centerIn: parent
                    text: "Clear"
                    font.pixelSize: 10
                    color: Theme.cOnSurf
                }
                MouseArea {
                    id: clrMa
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: tabRoot.clearSelection()
                }
            }

            Item { Layout.fillWidth: true }

            // Install / Uninstall / Update pills
            Repeater {
                model: [
                    { verb: "install",   label: "Install",   glyph: "\u{F1464}", enabled: tabRoot._anyNotInstalled },
                    { verb: "uninstall", label: "Uninstall", glyph: "\u{F057}", enabled: tabRoot._anyInstalled },
                    { verb: "update",    label: "Update",    glyph: "\u{F06B0}", enabled: tabRoot._anyInstalled },
                ]
                delegate: Rectangle {
                    id: actBtn
                    required property var modelData
                    Layout.preferredHeight: 28
                    Layout.preferredWidth: actRow.implicitWidth + 22
                    radius: 9
                    enabled: modelData.enabled && !tabRoot.busy
                    opacity: enabled ? 1.0 : 0.4
                    color: modelData.verb === "uninstall"
                           ? (actMa.containsMouse ? Qt.rgba(Theme.cErr.r, Theme.cErr.g, Theme.cErr.b, 0.22)
                                                  : Qt.rgba(Theme.cErr.r, Theme.cErr.g, Theme.cErr.b, 0.14))
                           : (actMa.containsMouse ? Theme.cPrimaryContainer
                                                  : Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.12))
                    border.width: 1
                    border.color: modelData.verb === "uninstall"
                                  ? Qt.rgba(Theme.cErr.r, Theme.cErr.g, Theme.cErr.b, 0.4)
                                  : Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.4)
                    Behavior on color { ColorAnimation { duration: 120 } }
                    Row {
                        id: actRow
                        anchors.centerIn: parent
                        spacing: 6
                        Text {
                            anchors.verticalCenter: parent.verticalCenter
                            text: modelData.glyph
                            font.family: Theme.fontFamily
                            font.pixelSize: 13
                            color: modelData.verb === "uninstall" ? Theme.cErr : Theme.cPrimary
                        }
                        Text {
                            anchors.verticalCenter: parent.verticalCenter
                            text: modelData.label
                            font.pixelSize: 11
                            font.bold: true
                            color: modelData.verb === "uninstall" ? Theme.cErr : Theme.cPrimary
                        }
                    }
                    MouseArea {
                        id: actMa
                        anchors.fill: parent
                        enabled: actBtn.enabled
                        hoverEnabled: true
                        cursorShape: enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
                        onClicked: tabRoot.dispatch(modelData.verb, tabRoot.selected)
                    }
                }
            }
        }

        // Busy hint
        Text {
            Layout.fillWidth: true
            visible: tabRoot.busy
            text: "\u{F04B3} A terminal window is running the transaction — authenticate there."
            font.family: Theme.fontFamily
            font.pixelSize: 10
            color: Theme.cPrimary
            opacity: 0.85
        }

        // Package list
        ListView {
            id: list
            Layout.fillWidth: true
            Layout.fillHeight: true
            clip: true
            spacing: 2
            boundsBehavior: Flickable.StopAtBounds
            model: tabRoot.packages
            currentIndex: -1

            // Minimal material-you scrollbar: 3px translucent SurfaceTint, overlay,
            // only when the list actually overflows (AsNeeded). On hover it widens
            // slightly and highlights to a solid Theme.cSurfaceTint.
            ScrollBar.vertical: ScrollBar {
                id: pkgScrollBar
                policy: ScrollBar.AsNeeded
                contentItem: Rectangle {
                    implicitWidth: pkgScrollBar.hovered ? 5 : 3
                    radius: 2
                    color: pkgScrollBar.hovered ? Theme.cSurfaceTint
                           : Qt.rgba(Theme.cSurfaceTint.r, Theme.cSurfaceTint.g,
                                     Theme.cSurfaceTint.b, 0.35)
                    Behavior on implicitWidth { NumberAnimation { duration: 100 } }
                    Behavior on color { ColorAnimation { duration: 100 } }
                }
                background: Rectangle { color: "transparent" }
            }

            delegate: Rectangle {
                id: row
                required property var modelData
                required property int index
                readonly property string pk: tabRoot.keyOf(modelData)
                readonly property bool sel: tabRoot.isSelected(modelData)
                readonly property bool kbFocused: list.currentIndex === index

                width: list.width
                height: 52
                radius: 12
                color: (sel || kbFocused)
                       ? Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.12)
                       : rowMa.containsMouse
                         ? Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.06)
                         : "transparent"
                border.width: (sel || kbFocused) ? 1 : 0
                border.color: Theme.cPrimary
                Behavior on color { ColorAnimation { duration: 110 } }

                RowLayout {
                    anchors.fill: parent
                    anchors.leftMargin: 10
                    anchors.rightMargin: 10
                    spacing: 10

                    // Selection checkbox
                    Rectangle {
                        Layout.alignment: Qt.AlignVCenter
                        width: 18; height: 18; radius: 5
                        color: row.sel ? Theme.cPrimary : "transparent"
                        border.width: 1
                        border.color: row.sel ? Theme.cPrimary
                                              : Qt.rgba(Theme.cOutline.r, Theme.cOutline.g, Theme.cOutline.b, 0.5)
                        Text {
                            anchors.centerIn: parent
                            visible: row.sel
                            text: "\u2713"
                            font.pixelSize: 12
                            color: Theme.cOnPrimary
                        }
                    }

                    // Icon (image or ghost glyph)
                    Item {
                        Layout.alignment: Qt.AlignVCenter
                        width: 30; height: 30
                        Image {
                            anchors.fill: parent
                            source: tabRoot.iconFor(modelData)
                            sourceSize: Qt.size(30, 30)
                            asynchronous: true
                            fillMode: Image.PreserveAspectFit
                            smooth: true
                            visible: status === Image.Ready
                        }
                        Text {
                            anchors.centerIn: parent
                            visible: tabRoot.iconFor(modelData) === ""
                            text: "\u{EB29}"
                            font.family: Theme.fontFamily
                            font.pixelSize: 22
                            color: Theme.cSurfaceTint
                        }
                    }

                    // Name + description
                    ColumnLayout {
                        Layout.fillWidth: true
                        Layout.alignment: Qt.AlignVCenter
                        spacing: 1
                        Text {
                            Layout.fillWidth: true
                            text: modelData.name
                            font.pixelSize: 12
                            font.bold: true
                            color: Theme.cOnSurf
                            elide: Text.ElideRight
                        }
                        Text {
                            Layout.fillWidth: true
                            visible: String(modelData.description || "").length > 0
                            text: modelData.description
                            font.pixelSize: 10
                            color: Qt.alpha(Theme.cOnSurfVar, 0.8)
                            elide: Text.ElideRight
                        }
                    }

                    // Version + install/download size. Size only renders when the
                    // backend supplied one (native + installed flatpak); live-AUR and
                    // Flathub-search hits leave it blank, so the row stays compact.
                    ColumnLayout {
                        Layout.alignment: Qt.AlignVCenter
                        spacing: 1
                        Text {
                            text: modelData.version || ""
                            font.pixelSize: 10
                            color: Qt.alpha(Theme.cOnSurfVar, 0.9)
                        }
                        Text {
                            visible: String(modelData.size || "").length > 0
                            text: modelData.size || ""
                            font.pixelSize: 9
                            color: Qt.alpha(Theme.cOnSurfVar, 0.6)
                        }
                    }

                    // Source chip
                    Rectangle {
                        Layout.alignment: Qt.AlignVCenter
                        height: 18
                        width: srcTxt.implicitWidth + 12
                        radius: 9
                        color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.14)
                        Text {
                            id: srcTxt
                            anchors.centerIn: parent
                            text: tabRoot.sourceLabel(modelData.source)
                            font.pixelSize: 9
                            font.bold: true
                            color: Theme.cPrimary
                        }
                    }

                    // Installed / available badge
                    Rectangle {
                        Layout.alignment: Qt.AlignVCenter
                        height: 18
                        width: badgeTxt.implicitWidth + 12
                        radius: 9
                        color: modelData.installed
                               ? Qt.rgba(Theme.cScrim.r, Theme.cScrim.g, Theme.cScrim.b, 0.18)
                               : "transparent"
                        border.width: 1
                        border.color: modelData.installed
                                      ? Qt.rgba(Theme.cOnSurf.r, Theme.cOnSurf.g, Theme.cOnSurf.b, 0.3)
                                      : Qt.rgba(Theme.cOutline.r, Theme.cOutline.g, Theme.cOutline.b, 0.25)
                        Text {
                            id: badgeTxt
                            anchors.centerIn: parent
                            text: modelData.installed ? "installed" : "available"
                            font.pixelSize: 9
                            color: modelData.installed ? Theme.cOnSurf
                                                       : Qt.alpha(Theme.cOnSurfVar, 0.7)
                        }
                    }
                }

                MouseArea {
                    id: rowMa
                    anchors.fill: parent
                    hoverEnabled: true
                    acceptedButtons: Qt.LeftButton | Qt.RightButton
                    cursorShape: Qt.PointingHandCursor
                    onClicked: function (mouse) {
                        if (mouse.button === Qt.RightButton) {
                            tabRoot.ctxMenu = { open: true, x: mouse.x, y: mouse.y,
                                                rec: modelData }
                        } else {
                            tabRoot.toggle(modelData)
                        }
                    }
                }
            }

            // Empty / error overlay
            Text {
                anchors.centerIn: parent
                visible: tabRoot.packages.length === 0
                text: tabRoot.error !== "" ? tabRoot.error
                      : tabRoot.remoteLoading ? "Searching…"
                      : (tabRoot.query.trim() === ""
                            ? (PackagesIndex.scanning ? "Scanning installed packages…"
                                                      : "No installed packages found")
                            : "No matching packages")
                font.pixelSize: 12
                color: Theme.cOnSurf
                opacity: 0.55
            }
        }
    }

    // ── Row context menu (single-package actions) ────────────────────────────
    MouseArea {
        anchors.fill: parent
        visible: tabRoot.ctxMenu.open
        // Claim the wheel too, not just the clicks (see the transaction overlays).
        onWheel: function(wheel) { wheel.accepted = true }
        onClicked: tabRoot.ctxMenu = ({ open: false, x: 0, y: 0, rec: null })
    }
    Rectangle {
        id: ctxCard
        visible: tabRoot.ctxMenu.open && tabRoot.ctxMenu.rec !== null
        width: 168
        height: ctxCol.implicitHeight + 10
        x: Math.min(tabRoot.ctxMenu.x, tabRoot.width - width - 6)
        y: Math.min(tabRoot.ctxMenu.y, tabRoot.height - height - 6)
        radius: 12
        color: Theme.cOnSecondary
        border.width: 1
        border.color: Qt.rgba(Theme.cScrim.r, Theme.cScrim.g, Theme.cScrim.b, 0.4)
        Column {
            id: ctxCol
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.margins: 5
            spacing: 2
            Repeater {
                model: {
                    const r = tabRoot.ctxMenu.rec
                    if (!r) return []
                    const m = []
                    if (r.installed === true) {
                        m.push({ verb: "uninstall", text: "Uninstall" })
                        m.push({ verb: "update", text: "Update" })
                    } else {
                        m.push({ verb: "install", text: "Install" })
                    }
                    return m
                }
                delegate: Rectangle {
                    required property var modelData
                    width: parent.width
                    height: 28
                    radius: 8
                    color: ctxMa.containsMouse
                           ? Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.12)
                           : "transparent"
                    Text {
                        anchors.verticalCenter: parent.verticalCenter
                        anchors.left: parent.left
                        anchors.leftMargin: 10
                        text: modelData.text
                        font.pixelSize: 11
                        color: modelData.verb === "uninstall" ? Theme.cErr : Theme.cOnSurf
                    }
                    MouseArea {
                        id: ctxMa
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: tabRoot.dispatch(modelData.verb, [tabRoot.ctxMenu.rec])
                    }
                }
            }
        }
    }

    // ── Inline sudo password prompt ─────────────────────────────────────────
    Rectangle {
        anchors.fill: parent
        visible: tabRoot.txAuthOpen
        color: Qt.rgba(Theme.cScrim.r, Theme.cScrim.g, Theme.cScrim.b, 0.55)
        radius: 12        // follow the launcher's own rounded corners, no square block
        z: 40
        // Modal: swallow clicks AND wheel so nothing reaches the package list behind.
        // Qt hands a wheel event to the items under the cursor front-to-back, so a
        // MouseArea that only handles clicks lets scrolling fall through the scrim.
        MouseArea {
            anchors.fill: parent
            onWheel: function(wheel) { wheel.accepted = true }
        }
        Rectangle {
            anchors.centerIn: parent
            width: Math.min(340, parent.width - 32)
            height: authCol.implicitHeight + 28
            radius: 14
            color: Theme.cOnSecondary
            border.width: 1
            border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.28)
            Column {
                id: authCol
                anchors { fill: parent; margins: 14 }
                spacing: 10
                Text {
                    text: "Authenticate " + tabRoot.txTitle
                    font.pixelSize: 13
                    font.weight: Font.DemiBold
                    color: Theme.cPrimary
                }
                Text {
                    width: parent.width
                    text: "Enter your sudo password to run pacman / paru inline."
                    font.pixelSize: 11
                    color: Theme.cOnSurf
                    opacity: 0.78
                    wrapMode: Text.WordWrap
                }
                Text {
                    visible: tabRoot.txAuthError !== ""
                    width: parent.width
                    text: tabRoot.txAuthError
                    font.pixelSize: 11
                    font.weight: Font.DemiBold
                    color: Theme.cErr
                    wrapMode: Text.WordWrap
                }
                Rectangle {
                    width: parent.width
                    height: 34
                    radius: 8
                    color: Qt.rgba(Theme.cScrim.r, Theme.cScrim.g, Theme.cScrim.b, 0.35)
                    border.width: 1
                    border.color: txPwInput.activeFocus
                                  ? Theme.cPrimary
                                  : Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.25)
                    TextInput {
                        id: txPwInput
                        anchors { fill: parent; leftMargin: 10; rightMargin: 10 }
                        verticalAlignment: TextInput.AlignVCenter
                        echoMode: TextInput.Password
                        color: Theme.cPrimary
                        font.pixelSize: 12
                        onAccepted: tabRoot._startTx(text)
                    }
                }
                Row {
                    anchors.right: parent.right
                    spacing: 8
                    Rectangle {
                        width: 74; height: 28; radius: 8
                        color: authCancelMa.containsMouse
                               ? Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.12)
                               : "transparent"
                        border.width: 1
                        border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.25)
                        Text { anchors.centerIn: parent; text: "Cancel"; font.pixelSize: 11; color: Theme.cPrimary }
                        MouseArea {
                            id: authCancelMa
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: { tabRoot.txAuthOpen = false; txPwInput.text = "" }
                        }
                    }
                    Rectangle {
                        width: 110; height: 28; radius: 8
                        color: Theme.cPrimary
                        Text { anchors.centerIn: parent; text: "Authenticate"; font.pixelSize: 11; font.weight: Font.DemiBold; color: Theme.cOnPrimary }
                        MouseArea {
                            anchors.fill: parent
                            cursorShape: Qt.PointingHandCursor
                            onClicked: tabRoot._startTx(txPwInput.text)
                        }
                    }
                }
            }
        }
    }

    // ── Inline streaming transaction log ────────────────────────────────────
    Rectangle {
        anchors.fill: parent
        visible: tabRoot.txLogOpen
        color: Qt.rgba(Theme.cScrim.r, Theme.cScrim.g, Theme.cScrim.b, 0.55)
        radius: 12        // matches the auth backdrop; set to 0 for a plain full-bleed scrim
        z: 41
        // Same modal contract as the auth backdrop: without the wheel claim, scrolling
        // over the scrim -- or over the log once it stops at its bounds -- reaches the
        // package list behind the pane, so rows move while the user reads the log.
        // The log ListView is a sibling ABOVE this MouseArea, so it still takes its own
        // wheel events first; only what it does not consume lands here, where it dies.
        MouseArea {
            anchors.fill: parent
            onWheel: function(wheel) { wheel.accepted = true }
        }
        Rectangle {
            anchors { fill: parent; margins: 14 }
            radius: 14
            color: Theme.cOnSecondary
            border.width: 1
            border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.28)
            Column {
                anchors { fill: parent; margins: 12 }
                spacing: 8
                Row {
                    width: parent.width
                    height: 28
                    Text {
                        width: parent.width - txActionBtn.width
                        anchors.verticalCenter: parent.verticalCenter
                        text: tabRoot.busy
                              ? (tabRoot.txTitle + " — running…")
                              : (tabRoot.txExitCode === 0 ? tabRoot.txTitle + " — complete" : tabRoot.txTitle + " — finished (exit " + tabRoot.txExitCode + ")")
                        font.pixelSize: 12
                        font.weight: Font.DemiBold
                        color: tabRoot.busy ? Theme.cPrimary : (tabRoot.txExitCode === 0 ? Theme.cPrimary : Theme.cErr)
                        elide: Text.ElideRight
                    }
                    Rectangle {
                        id: txActionBtn
                        width: 70; height: 26; radius: 8
                        color: txCloseMa.containsMouse
                               ? Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.14)
                               : Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.08)
                        border.width: 1
                        border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b, 0.25)
                        Text {
                            anchors.centerIn: parent
                            text: tabRoot.busy ? "Abort" : "Close"
                            font.pixelSize: 11
                            color: Theme.cPrimary
                        }
                        MouseArea {
                            id: txCloseMa
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: {
                                if (tabRoot.busy) dispatchProc.running = false
                                else tabRoot.txLogOpen = false
                            }
                        }
                    }
                }
                Rectangle {
                    width: parent.width
                    height: parent.height - 36
                    radius: 10
                    color: Qt.rgba(Theme.cScrim.r, Theme.cScrim.g, Theme.cScrim.b, 0.4)
                    clip: true
                    ListView {
                        id: txLogList
                        anchors { fill: parent; margins: 8 }
                        model: txLogModel
                        clip: true
                        boundsBehavior: Flickable.StopAtBounds
                        // Follow-state from input only: a flick (wheel / touchpad) or a
                        // drag away from the tail stops the follow, and landing back on
                        // the tail re-arms it. Clearing on atYEnd == false is the one
                        // thing not done here -- appends flip it for a frame.
                        onFlickStarted: tabRoot._txStick = false
                        onMovementStarted: tabRoot._txStick = false
                        onAtYEndChanged: if (txLogList.atYEnd) tabRoot._txStick = true
                        delegate: Text {
                            required property string lineText
                            width: txLogList.width
                            text: lineText
                            font.family: Config.labelFont
                            font.pixelSize: 11
                            color: Theme.cOnSurf
                            wrapMode: Text.WrapAnywhere
                        }
                    }
                    // Escape hatch back to the tail. An overlay, so it costs nothing per
                    // streamed line: no layout pass, no re-measure of the log.
                    Rectangle {
                        visible: !tabRoot._txStick && txLogModel.count > 0
                        anchors.horizontalCenter: parent.horizontalCenter
                        anchors.bottom: parent.bottom
                        anchors.bottomMargin: 10
                        width: txJumpRow.width + 22
                        height: 24
                        radius: 12
                        color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g, Theme.cPrimary.b,
                                       txJumpMa.containsMouse ? 0.24 : 0.14)
                        border.width: 1
                        border.color: Qt.rgba(Theme.cPrimary.r, Theme.cPrimary.g,
                                              Theme.cPrimary.b, 0.35)
                        Row {
                            id: txJumpRow
                            anchors.centerIn: parent
                            spacing: 6
                            Text {
                                text: "\u{2193}"
                                font.family: Config.labelFont
                                font.pixelSize: 11
                                color: Theme.cPrimary
                            }
                            Text {
                                text: "Jump to latest"
                                font.family: Config.labelFont
                                font.pixelSize: 11
                                color: Theme.cPrimary
                            }
                        }
                        MouseArea {
                            id: txJumpMa
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: {
                                tabRoot._txStick = true
                                txLogList.positionViewAtEnd()
                            }
                        }
                    }
                }
            }
        }
    }
}
