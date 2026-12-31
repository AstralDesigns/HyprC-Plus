pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Hyprland

// ═══════════════════════════════════════════════════════════════════════════
//  NotificationsState — single source for notification daemon, BT agent,
//  data model, DND. Lives in the bar process so popups read directly.
// ═══════════════════════════════════════════════════════════════════════════

Item {
    id: ns
    visible: false

    // ── Visibility ────────────────────────────────────────────────────────
    property bool historyVisible: false
    // The history panel is an island panel and excludes the rest, in every bar
    // mode. Toasts are not: they arrive unprompted and must never close a panel
    // the user is reading, so only this property announces.
    onHistoryVisibleChanged: {
        if (historyVisible) {
            FusedPopups.closeOtherPanels("notif")
            // The history panel lists the same notices as cards — including
            // live controls for unanswered prompts — so the toast stack gets
            // out of the way entirely: mid-drain progress cards and the static
            // prompt/critical cards that never expire on their own alike.
            ns.notifications = []
        }
    }
    property bool dndEnabled: false

    // The media popup owns the overlay while open: toasts would stack on top
    // of it, so suppress the whole toast queue (history still records every
    // notice, prompts included, with live controls on the cards).
    readonly property bool _mediaPopupOpen: MediaPlayerPopupState.visible
    on_MediaPopupOpenChanged: if (_mediaPopupOpen) ns.notifications = []

    function toggle()        { ns.historyVisible = !ns.historyVisible }
    function toggleHistory() { ns.historyVisible = !ns.historyVisible }
    function open()          { ns.historyVisible = true }
    function close()         { ns.historyVisible = false }
    function dndOn()         { ns.dndEnabled = true  }
    function dndOff()        { ns.dndEnabled = false }
    function dndToggle()     { ns.dndEnabled = !ns.dndEnabled }

    // ═════════════════════════════════════════════════════════════════════
    //  DATA MODEL
    //  Each notification: { id, appName, summary, body, icon, iconPath,
    //    urgency, timestamp, actions[], category, isPrompt, promptType,
    //    promptMac, promptName, promptPasskey, promptTransfer,
    //    promptFilename, promptSize, count, groupKey }
    // ═════════════════════════════════════════════════════════════════════
    property var notifications: []   // active toasts
    property var history: []         // persistent history

    // Grace window after the last toast leaves: shell.qml gates the popup
    // Loader on toastStackAlive so the final remove transition can finish
    // before the whole popup component is destroyed.
    Timer { id: _toastGraceTimer; interval: 300; repeat: false }
    property bool toastStackAlive: notifications.length > 0 || _toastGraceTimer.running
    onNotificationsChanged: if (notifications.length === 0) _toastGraceTimer.restart()
    property int _nextId: 1
    property var _notifAppMap: ({})

    // ── Model mutation ────────────────────────────────────────────────────
    property int toastDurationMs: 5000
    property var _pausedAt: ({})
    property var _pausedTotal: ({})

    function setToastHovered(id, hovered) {
        if (id === undefined || id === null) return
        if (hovered) {
            if (ns._pausedAt[id] === undefined) {
                ns._pausedAt[id] = Date.now()
            }
        } else if (ns._pausedAt[id] !== undefined) {
            ns._pausedTotal[id] = (ns._pausedTotal[id] || 0) + (Date.now() - ns._pausedAt[id])
            delete ns._pausedAt[id]
        }
    }

    function resetToastPause(id) {
        delete ns._pausedAt[id]
        delete ns._pausedTotal[id]
    }

    function toastElapsed(notif) {
        if (!notif) return 0
        const total = ns._pausedTotal[notif.id] || 0
        const ref = (ns._pausedAt[notif.id] !== undefined) ? ns._pausedAt[notif.id] : Date.now()
        return Math.max(0, ref - notif.timestamp - total)
    }

    function _prunePauseState() {
        const alive = {}
        for (let i = 0; i < ns.notifications.length; i++) alive[ns.notifications[i].id] = true
        for (const k in ns._pausedAt) if (!alive[k]) delete ns._pausedAt[k]
        for (const k in ns._pausedTotal) if (!alive[k]) delete ns._pausedTotal[k]
    }

    function dismissNotification(id) {
        ns.resetToastPause(id)
        ns.notifications = ns.notifications.filter(function(n) { return n.id !== id })
    }

    function removeHistory(id) {
        ns.history = ns.history.filter(function(n) { return n.id !== id })
    }

    function clearHistory() {
        ns.history = []
    }

    // Opening any island panel clears the *transient* toasts, so a freshly
    // revealed popup is never buried under a stack of notices. Prompts
    // (Bluetooth pair/file) and critical notifications stay — they aren't
    // transient, mirroring the auto-dismiss keep-rule further down. This is
    // one-directional on purpose: toasts never announce to FusedPopups (only
    // historyVisible does), so opening a popup removes toasts but a toast
    // arriving — including one that lands *while* a popup is open — never
    // closes a panel and keeps its standard show/auto-dismiss flow.
    function dismissTransientToasts() {
        if (ns.notifications.length === 0) return
        const kept = ns.notifications.filter(function(n) { return n.isPrompt || n.urgency >= 2 })
        if (kept.length !== ns.notifications.length) ns.notifications = kept
    }
    Connections {
        target: FusedPopups
        function onClosedByFusion(id) { ns.dismissTransientToasts() }
    }

    function invokeAction(notif, key) {
        if (!notif._daemonId) return
        actionInvokerProc._nid = notif._daemonId
        actionInvokerProc._key = key
        if (!actionInvokerProc.running) actionInvokerProc.running = true
    }

    // ── Prompt / action lifecycle ─────────────────────────────────────────
    // Answering a prompt (toast or history card) retires its live controls in
    // history; the card itself stays as a record of the request.
    function markPromptResolved(id) {
        ns.history = ns.history.map(function(n) {
            return n.id === id ? Object.assign({}, n, { promptResolved: true }) : n
        })
    }
    function resolvePrompt(notif, cmd) {
        ns.btAgentSend(cmd)
        ns.markPromptResolved(notif.id)
        ns.dismissNotification(notif.id)
    }
    // Same retirement for daemon action buttons invoked from a history card.
    function markActionTaken(id) {
        ns.history = ns.history.map(function(n) {
            return n.id === id ? Object.assign({}, n, { actionTaken: true }) : n
        })
    }

    // ── Icon glyph resolver ───────────────────────────────────────────────
    function iconGlyph(notif) {
        const ic = (notif.icon || "").toLowerCase()
        const ap = (notif.appName || "").toLowerCase()
        const cat = notif.category || ""
        if (cat === "bt" || ic === "bluetooth" || ic.includes("bluetooth")) return "󰂯"
        if (ic.includes("wireless") || ic === "network-wireless")           return "󰤨"
        if (ic === "network" || ic.includes("ethernet"))                    return "󰈀"
        if (cat === "media.playing" || ap === "now playing") return "󰝚"
        if (ic.includes("volume") || ic.includes("audio") || ic.includes("sound")) return "󰕾"
        if (ic.includes("battery"))                                         return "󰁹"
        if (ic.includes("screenshot") || ap.includes("screenshot"))        return "󰹑"
        if (ic.includes("record") || ap.includes("record") || ap.includes("obs")) return "󰑋"
        if (ic.includes("mail") || ap.includes("mail") || ap.includes("thunderbird")) return "󰇮"
        if (ic.includes("discord") || ap.includes("discord"))              return "󰙯"
        if (ic.includes("telegram") || ap.includes("telegram"))            return "󰀪"
        if (ic.includes("spotify") || ap.includes("spotify"))              return "󰓇"
        if (ic.includes("firefox") || ap.includes("firefox"))              return "󰈹"
        if (ic.includes("chrome") || ic.includes("chromium"))              return "󰊯"
        if (ic.includes("update") || ic.includes("package") || ap.includes("pacman")) return "󰏖"
        if (ic.includes("calendar") || ap.includes("calendar"))            return "󰃭"
        if (ic.includes("download"))                                        return "󰇚"
        if (ic.includes("upload"))                                          return "󰇹"
        if (ic.includes("error") || ic.includes("critical") || notif.urgency >= 2) return "󰀦"
        if (ic.includes("warning") || ic.includes("warn"))                 return "󰀪"
        if (ic.includes("info"))                                            return "󰋼"
        if (ic.includes("success") || ic.includes("complete"))             return "󰄬"
        if (ic.includes("clock") || ic.includes("alarm"))                  return "󰥔"
        if (ic.includes("usb") || ap.includes("usb"))                      return "󰙈"
        return "󰂞"
    }

    function groupKey(n) {
        const cat = n.category || ""
        if (cat === "system.volume") return "system.volume"
        if (cat === "media.playing") return "media.playing"
        return (n.appName || "") + "|" + (n.summary || "")
    }

    function addNotification(obj) {
        const n = Object.assign({
            id: ns._nextId++, appName: "", summary: "", body: "", icon: "", iconPath: "",
            urgency: 1, timestamp: Date.now(), actions: [], category: "app",
            isPrompt: false, count: 1
        }, obj)
        n.groupKey = ns.groupKey(n)

        // Toast queue — replace same-group non-prompt (bump count)
        // Toast queue — suppress when DnD is active (prompts + critical always show)
        if ((!ns.dndEnabled || n.isPrompt || n.urgency >= 2) && !ns._mediaPopupOpen && !ns.historyVisible) {
            const q = ns.notifications.slice()
            const ei = q.findIndex(function(x) { return x.groupKey === n.groupKey && !x.isPrompt })
            if (ei >= 0 && !n.isPrompt) {
                n.count = (q[ei].count || 1) + 1
                q.splice(ei, 1)
            }
            q.unshift(n)
            if (q.length > 6) q.pop()
            ns.notifications = q
        }

        // NotificationsState.qml — the "History — group + bump" block. Prompts
        // join history too (each request as its own card, never merged) so they
        // stay answerable from the panel after opening it clears the toasts.
        if (n.category !== "system.volume") {
            const h = ns.history.slice()
            const isMedia = n.category === "media.playing"
            const hi = n.isPrompt ? -1 : isMedia
                ? h.findIndex(function(x) { return x.category === "media.playing" })
                : h.findIndex(function(x) { return x.groupKey === n.groupKey })
            if (hi >= 0) {
                const updated = Object.assign({}, h[hi], {
                    appName:      isMedia ? n.appName : h[hi].appName,
                    desktopEntry: isMedia ? n.desktopEntry : h[hi].desktopEntry,
                    // Incoming notifs carry _sourceUrl (set at intake); the
                    // old source_url key here never matched it, so media
                    // history cards lost their link on every update.
                    _sourceUrl:   (n._sourceUrl || n.source_url ||
                                   h[hi]._sourceUrl || h[hi].source_url || ""),
                    summary:      n.summary,
                    body:         n.body,
                    iconPath:     n.iconPath || h[hi].iconPath,
                    icon:         n.icon,
                    timestamp:    n.timestamp,
                    count:        isMedia ? (h[hi].count || 1) : (h[hi].count || 1) + 1
                })
                if (isMedia) {
                    h[hi] = updated
                } else {
                    h.splice(hi, 1)
                    h.unshift(updated)
                }
            } else {
                h.unshift(n)
                if (h.length > 60) h.pop()
            }
            ns.history = h
        }
        return n.id
    }

    // ── Action invocation ─────────────────────────────────────────────────
    Process { id: actionInvokerProc
        property int  _nid: 0
        property string _key: ""
        command: ["gdbus", "call", "--session",
                  "--dest",        "org.freedesktop.Notifications",
                  "--object-path", "/org/freedesktop/Notifications",
                  "--method",      "org.freedesktop.Notifications.ActionInvoked",
                  actionInvokerProc._nid.toString(), actionInvokerProc._key] }
    Process { id: urlOpenerProc; property string _url: ""
        command: ["xdg-open", urlOpenerProc._url] }

    // ── Smart redirect ────────────────────────────────────────────────────
    // Opens a path in a real GUI file manager. The xdg-mime default for
    // inode/directory can be a terminal emulator (e.g. kitty-open.desktop),
    // which is not a file manager — discard those and probe installed GUI FMs.
    // nautilus/dolphin/nemo support --select (file highlighted); other FMs open
    // the containing folder. Directory paths open in the FM at that directory.
    Process { id: fmSelectProc; property string _path: ""
        command: ["bash", "-c",
                  'p="$1"; ' +
                  'fm=$(xdg-mime query default inode/directory 2>/dev/null); ' +
                  'case "$fm" in *kitty*|*terminal*|*konsole*|*alacritty*|*foot*|*wezterm*|*xterm*) fm="";; esac; ' +
                  'if [ -n "$fm" ]; then for d in /usr/share/applications "$HOME/.local/share/applications"; do ' +
                  'if [ -f "$d/$fm" ] && grep -q "TerminalEmulator" "$d/$fm"; then fm=""; fi; done; fi; ' +
                  'if [ -z "$fm" ]; then for c in nautilus dolphin nemo thunar pcmanfm-qt pcmanfm cosmic-files caja spacefm krusader; do ' +
                  'if command -v "$c" >/dev/null 2>&1; then fm="$c"; break; fi; done; fi; ' +
                  'case "$fm" in ' +
                  '*nautilus*) b=nautilus; sel=1;; ' +
                  '*dolphin*) b=dolphin; sel=1;; ' +
                  '*nemo*) b=nemo; sel=1;; ' +
                  '*thunar*) b=thunar; sel=0;; ' +
                  '*pcmanfm-qt*) b=pcmanfm-qt; sel=0;; ' +
                  '*pcmanfm*) b=pcmanfm; sel=0;; ' +
                  '*cosmic-files*) b=cosmic-files; sel=0;; ' +
                  '*caja*) b=caja; sel=0;; ' +
                  '*spacefm*) b=spacefm; sel=0;; ' +
                  '*krusader*) b=krusader; sel=0;; ' +
                  '*) b=""; sel=0;; esac; ' +
                  'if [ -z "$b" ]; then if [ -d "$p" ]; then exec xdg-open "$p"; else exec xdg-open "$(dirname "$p")"; fi; fi; ' +
                  'if [ -d "$p" ]; then exec "$b" "$p"; fi; ' +
                  'if [ "$sel" = 1 ]; then exec "$b" --select "$p"; fi; ' +
                  'exec "$b" "$(dirname "$p")"',
                  "fm-select", fmSelectProc._path]
        onRunningChanged: {
            if (!running && fmSelectProc._pending !== "") {
                fmSelectProc._path = fmSelectProc._pending
                fmSelectProc._pending = ""
                Qt.callLater(function() { fmSelectProc.running = true })
            }
        }
        property string _pending: ""
    }
    function _launchFileManager(path) {
        if (fmSelectProc.running) {
            fmSelectProc._pending = path
        } else {
            fmSelectProc._path = path
            fmSelectProc.running = true
        }
    }

    // Bash fallback launcher for apps not reachable via DesktopEntries.execute()
    Process { id: _notifLaunchProc; property string _cmd: ""
        command: ["bash", "-c", _notifLaunchProc._cmd] }
    Timer { id: _notifLaunchTimer; interval: 0; repeat: false
        onTriggered: {
            if (_notifLaunchProc._cmd !== "") {
                _notifLaunchProc.running = false
                _notifLaunchProc.running = true
            }
        }
    }

    // ── Notif app state writer — mirrors DesktopLayer/_writeProc pattern ──
    // Bare Process; command is assigned dynamically in _writeNotifAppState().
    Process { id: _notifWriteProc; running: false }


    // ── Saved file path extractor ─────────────────────────────────────────
    function _savedFilePath(notif) {
        if (notif.filePath) return notif.filePath
        const body = notif.body || ""
        const m = body.match(/(\/[^\s"'<>]+\.(png|jpg|jpeg|webp|mp4|mkv|webm|gif))/i)
        if (m) return m[1]
        const ip = notif.iconPath || ""
        if (ip && (ip.includes("Screenshots") || ip.includes("Recordings") ||
                   ip.includes("Pictures")    || ip.includes("Videos"))) return ip
        return ""
    }

    // ── Source-URL resolution + browser open ──────────────────────────────
    // First http(s) URL in a text blob (anchor href preferred, then bare).
    function _extractUrl(text) {
        if (!text) return ""
        const hrefM = text.match(/href=["']?(https?:\/\/[^"'\s<>]+)/)
        if (hrefM) return hrefM[1]
        const bareM = text.match(/https?:\/\/[^\s"'<>]+/)
        if (bareM) return bareM[0]
        return ""
    }

    // Web home for known media players whose MPRIS notifications carry no
    // source_url — links the toast/history to a track search on the site.
    function _mediaSite(notif) {
        const ap = (notif.appName || "").toLowerCase()
        const q  = encodeURIComponent(notif.summary || "")
        if (q === "") return ""
        if (ap.includes("spotify"))        return "https://open.spotify.com/search/" + q
        if (ap.includes("youtube") && ap.includes("music"))
            return "https://music.youtube.com/search?q=" + q
        if (ap.includes("youtube"))        return "https://www.youtube.com/results?search_query=" + q
        return ""
    }

    // Best clickable source URL for a notification ("" when none):
    // daemon-provided source_url → http(s) in body/summary → media site
    // fallback → NotifAppState url remembered from earlier notifs.
    function notifUrl(notif) {
        if (!notif) return ""
        const direct = String(notif._sourceUrl || notif.source_url || "").trim()
        if (/^https?:\/\//i.test(direct)) return direct
        const b = ns._extractUrl(notif.body)
        if (b !== "") return b
        const s = ns._extractUrl(notif.summary)
        if (s !== "") return s
        if (notif.category === "media.playing") {
            const site = ns._mediaSite(notif)
            if (site !== "") return site
        }
        const key = (notif.desktopEntry || notif.appName || "").toLowerCase()
        if (key !== "") {
            const stored = NotifAppState.lookup(key)
            const su = stored && stored.url ? String(stored.url) : ""
            if (/^https?:\/\//i.test(su)) return su
        }
        return ""
    }

    // Open the notification's source URL in the default browser (xdg-open).
    // http(s) only — never a notification-supplied local path or odd scheme.
    // Returns true when a URL was handed off.
    function openUrl(notif) {
        const u = ns.notifUrl(notif)
        if (u === "") return false
        return ns._openUrlString(u)
    }

    // Hand an already-resolved URL to xdg-open (shared dispatch helper).
    function _openUrlString(u) {
        if (!/^https?:\/\//i.test(u)) return false
        urlOpenerProc._url = u
        if (!urlOpenerProc.running) urlOpenerProc.running = true
        return true
    }

    // Best-effort browser window match for dispatch: class match first, then
    // prefer a window whose title contains one of the needles (track title,
    // site keyword). Exact tab navigation needs a browser extension — title
    // matching is the closest we can get from the compositor side. Returns
    // the title-matched window, else any window of that browser, else null.
    function _findBrowserWindow(browserKey, titleNeedles) {
        const tlModel = Hyprland.toplevels
        if (!tlModel || !tlModel.values) return null
        const key = String(browserKey || "").toLowerCase().replace(/\.desktop$/, "")
        if (key === "") return null
        const normKey = key.split(".").pop()
        const needles = (titleNeedles || [])
            .map(s => String(s || "").toLowerCase())
            .filter(s => s.length >= 3)
        let fallback = null
        const vals = tlModel.values
        for (let i = 0; i < vals.length; i++) {
            const w = vals[i]
            if (!w) continue
            const ipc = w.lastIpcObject || {}
            const wc = String(ipc.class || ipc.initialClass || "").toLowerCase()
            const wi = String(ipc.initialClass || ipc.class || "").toLowerCase()
            const hit = (k, c) => k !== "" && c !== "" && (c.includes(k) || k.includes(c))
            if (!hit(normKey, wc) && !hit(normKey, wi) && !hit(key, wc) && !hit(key, wi)) continue
            if (!fallback) fallback = w
            const title = String(ipc.title || w.title || "").toLowerCase()
            for (const nd of needles)
                if (title.includes(nd)) return w
        }
        return fallback
    }

    // MPRIS/notifications report the upstream id ("spotify") while the
    // installed entry can be a wrapper ("spotify-launcher.desktop", Name
    // "Spotify (Launcher)"). byId misses those, so scan all entries for an
    // id-prefix / name-containment match before giving up on launching.
    function _findEntryFuzzy(needle) {
        const nd = String(needle || "").toLowerCase().replace(/\.desktop$/, "")
        if (nd.length < 3 || typeof DesktopEntries === "undefined" || !DesktopEntries.applications) return null
        const apps = DesktopEntries.applications
        let best = null
        for (let i = 0; i < apps.length; i++) {
            const e = apps[i]
            if (!e) continue
            const id = String(e.id || "").toLowerCase().replace(/\.desktop$/, "")
            const nm = String(e.name || "").toLowerCase()
            if (id === nd) return e
            if (!best && (id.startsWith(nd) || nm.includes(nd))) best = e
        }
        return best
    }

    // ── Primary redirect entry point ──────────────────────────────────────
    // Exclusive routing: the first branch that dispatches ends the redirect —
    // raising a running window never also opens a URL on top of it.
    function redirectNotification(notif) {
        const ic = (notif.icon    || "").toLowerCase()
        const ap = (notif.appName || "").toLowerCase()
        const de = (notif.desktopEntry || "").toLowerCase()

        const _browserIds = ["brave-browser", "google-chrome", "google-chrome-stable",
                             "chromium", "chromium-browser", "firefox", "zen-browser",
                             "zen", "librewolf", "vivaldi-stable", "vivaldi",
                             "microsoft-edge", "microsoft-edge-stable", "opera"]
        const isBrowser = _browserIds.some(b => de === b || ap.includes(b.replace("-stable","").replace("-browser","")))

        // 0. Storage/unmount notifications (Nautilus, udisks, gvfs) have no
        //    meaningful redirect target — bail out immediately.
        const _noRedirectApp = ["nautilus", "org.gnome.nautilus", "udisks", "gvfs", "devicekit"]
        const _noRedirectIcon = ["media-removable", "drive-removable-media",
                                 "drive-harddisk", "media-flash", "media-optical"]
        for (const nr of _noRedirectApp) { if (ap.includes(nr)) return }
        for (const nr of _noRedirectIcon) { if (ic.includes(nr)) return }

        // 1. Screenshot/recording with embedded file path → FM select
        const fp = ns._savedFilePath(notif)
        if (fp) {
            ns._launchFileManager(fp)
            return
        }

        // 2. Screenshot/recording by app identity → open save folder
        const isScreenshot = ic.includes("screenshot") || ap.includes("screenshot") ||
                             ap.includes("flameshot")  || ap.includes("spectacle")  ||
                             ap.includes("grimblast")  || ap.includes("grim")
        const isRecording  = ic.includes("record") || ap.includes("record") ||
                             ap.includes("obs")    || ap.includes("wf-recorder") ||
                             ap.includes("gpu-screen-recorder") || ap.includes("kooha")
        if (isScreenshot) {
            ns._launchFileManager(Quickshell.env("HOME") + "/Pictures/Screenshots")
            return
        }
        if (isRecording) {
            ns._launchFileManager(Quickshell.env("HOME") + "/Videos/Recordings")
            return
        }

        // 3. Media playback — the daemon resolves desktop_entry via MPRIS.
        //    Source priority: running window → installed player entry. No
        //    tray-specific summoning: tray-hidden apps are purposefully hidden,
        //    and our own hide logic (special:hidden workspace) is already
        //    covered by MinimizeState.raise. Deliberately NO website/URL
        //    fallback: a browser search page overrides the app source.
        if (notif.category === "media.playing") {
            if (isBrowser) {
                // Browser-hosted player (e.g. Spotify in Zen): raise the tab's
                // window by title match, else any window of that browser.
                const bw = ns._findBrowserWindow(de || ap, [notif.summary || "", ap])
                if (bw) { MinimizeState.raise(bw); return }
            } else {
                // Native player: raise its running window via class match.
                // Hyprland.toplevels only lists mapped windows, so a match
                // here is always raiseable (tray-hidden apps have none).
                const tlModel = Hyprland.toplevels
                if (tlModel && tlModel.values) {
                    const vals = tlModel.values
                    const normAp = ap.split(".").pop()
                    const normDe = de.replace(/\.desktop$/, "")
                    for (let i = 0; i < vals.length; i++) {
                        const w = vals[i]
                        if (!w) continue
                        const ipc = w.lastIpcObject || {}
                        const wc = String(ipc.class || ipc.initialClass || "").toLowerCase()
                        const wi = String(ipc.initialClass || ipc.class || "").toLowerCase()
                        if ((normAp && (wc.includes(normAp) || wi.includes(normAp))) ||
                            (normDe && (wc.includes(normDe) || wi.includes(normDe)))) {
                            MinimizeState.raise(w)
                            return
                        }
                    }
                }
            }
            // No mapped window: launch the player's desktop entry if installed.
            const entryId = (de || ap).replace(/\.desktop$/, "")
            const entry = entryId !== ""
                ? (DesktopEntries.byId(entryId) || ns._findEntryFuzzy(entryId))
                : null
            if (entry) { TuiLaunch.launchEntry(entry); return }
            return
        }

        // 4. Browser web-push: raise the originating browser window if it is
        //    running; else open source_url when present; else no-op.
        if (isBrowser) {
            const bw = ns._findBrowserWindow(de || ap, [])
            if (bw) { MinimizeState.raise(bw); return }
            const su = String(notif._sourceUrl || notif.source_url || "").trim()
            ns._openUrlString(su)
            return
        }

        // 5. Generic apps — resolve via NotifAppState.
        const deKey  = (notif.desktopEntry || "").toLowerCase()
        const stored = NotifAppState.lookup(deKey) || NotifAppState.lookup(ap) || {}
        const desktopId = stored.desktopId || ""
        const storedUrl = stored.url || ""
        const bodyUrl   = (notif.body || "").match(/https?:\/\/[^\s"'<>]+/)
        const url       = (notif._sourceUrl || "").trim()
                       || (bodyUrl ? bodyUrl[0] : "")
                       || storedUrl

        // 5a. Try to find a running Hyprland window.
        // This build exposes Hyprland.toplevels — the old `Hyprland.windows`
        // name is undefined, so the previous `if (Hyprland.windows)` guard made
        // the entire lookup dead code — and class/initialClass only live on
        // lastIpcObject (see DockWindow._toplevelClass), not on the toplevel.
        let client = null
        const tlModel = Hyprland.toplevels
        if (tlModel && tlModel.values) {
            const vals = tlModel.values
            const normAp = ap.split(".").pop()
            const normId = desktopId.replace(/\.desktop$/, "").toLowerCase()
            for (let i = 0; i < vals.length; i++) {
                const w = vals[i]
                if (!w) continue
                const ipc = w.lastIpcObject || {}
                const wc = String(ipc.class || ipc.initialClass || "").toLowerCase()
                const wi = String(ipc.initialClass || ipc.class || "").toLowerCase()
                // An empty app name must not match every window: only compare
                // the parts that actually say something.
                if ((normAp && (wc.includes(normAp) || wi.includes(normAp))) ||
                    (normId && (wc.includes(normId) || wi.includes(normId)))) {
                    client = w
                    break
                }
            }
        }

        if (client) {
            // 5b. Raise the running window through the dock's rules: a window
            // the user minimized is summoned onto the workspace in view, any
            // other window is focused (which navigates to it). The legacy
            // `focuswindow address:...` form used here is not a dispatcher in
            // hyprland 0.57's lua dispatch API (it errors out), and Quickshell
            // reports toplevel addresses without the 0x prefix hyprctl wants —
            // so a notification click could never raise the app, only spawn a
            // second instance.
            MinimizeState.raise(client)
            return
        }
        if (desktopId) {
            // 5c. Launch via DesktopEntry (TuiLaunch handles Terminal=true).
            const entry = DesktopEntries.byId(desktopId) || ns._findEntryFuzzy(desktopId)
            if (entry) {
                TuiLaunch.launchEntry(entry)
            } else {
                _notifLaunchProc._cmd = desktopId.replace(".desktop","")
                _notifLaunchTimer.restart()
            }
            return
        }

        // 6. URL fallback — only reached when nothing else dispatched.
        if (url) ns._openUrlString(url)
    }

    function _writeNotifAppState(appName, iconName, summary, body, sourceUrl) {
        const icLow = (iconName || "").toLowerCase()
        const apLow = (appName  || "").toLowerCase()
        const _skipIcons = ["media-removable", "drive-removable-media",
                            "drive-harddisk", "media-flash", "media-optical"]
        if (_skipIcons.includes(icLow)) return

        const cls = apLow
        let desktopId = ""
        const directEntry = DesktopEntries.byId(appName)
        if (directEntry) {
            desktopId = directEntry.id || ""
        } else {
            const lookupCandidates = [appName]
            if (iconName && iconName.toLowerCase() !== "audio-x-generic")
                lookupCandidates.push(iconName)
            lookupCandidates.push(summary)
            for (const c of lookupCandidates) {
                if (!c) continue
                const e = NotifAppState._findEntry(c)
                if (e) { desktopId = e.id || ""; break }
            }
        }

        function _extractUrl(text) { return ns._extractUrl(text) }
        let url = (sourceUrl || "").trim()
            || _extractUrl(body) || _extractUrl(summary)
        if (!url && summary) {
            const domainM = summary.match(/^([a-zA-Z0-9]([a-zA-Z0-9\-]{0,61}[a-zA-Z0-9])?\.)+[a-zA-Z]{2,}$/)
            if (domainM) url = "https://" + summary
        }

        const existing = ns._notifAppMap[cls]
        if (existing && existing.desktopId === desktopId && existing.url === url) return

        ns._notifAppMap[cls] = { cls, desktopId, url, realName: appName }

        const lines = Object.values(ns._notifAppMap)
            .filter(e => e && e.cls)
            .map(e => JSON.stringify(e))

        const scriptPath = Config.barDir + "/scripts/notif-app-write.sh"
        _notifWriteProc.command = [scriptPath, ...lines]
        _notifWriteProc.running = false
        _notifWriteProc.running = true
    }

    function _isExternalVolumeNotif(ev) {
        const app  = (ev.app_name || "").toLowerCase()
        const sum  = (ev.summary || "").toLowerCase()
        const cat  = (ev.category || "").toLowerCase()
        const icon = (ev.icon || "").toLowerCase()
        if (cat === "system.volume") return true
        if (app === "volume" || sum === "volume" || sum === "muted") return true
        if (sum.startsWith("volume:")) return true
        if (icon.includes("audio-volume")) return true
        return false
    }

    function _handleNotifEvent(ev) {
        if (ev.type !== "notify") return
        if (ns._isExternalVolumeNotif(ev)) return
        const urgMap = { "low": 0, "normal": 1, "critical": 2 }
        const appName      = ev.app_name      || ""
        const body         = ev.body          || ""
        const icon         = ev.icon          || ""
        const desktopEntry = ev.desktop_entry || ""
        const sourceUrl    = ev.source_url    || ""

        ns.addNotification({
            appName:      appName,
            desktopEntry: desktopEntry,
            summary:      ev.summary   || "",
            body:         body,
            icon:         icon,
            iconPath:     ev.icon_path || "",
            urgency:      urgMap[ev.urgency] !== undefined ? urgMap[ev.urgency] : 1,
            actions:      ev.actions   || [],
            category:     ev.category  || "app",
            _daemonId:    ev.id,
            _sourceUrl:   sourceUrl
        })
        ns._writeNotifAppState(desktopEntry || appName, icon, ev.summary || "", body, sourceUrl)
    }

    // ═════════════════════════════════════════════════════════════════════
    //  BLUETOOTH AGENT
    // ═════════════════════════════════════════════════════════════════════
    property bool btAgentReady: false
    property bool btReceiving:  false

    function btToggleReceive() {
        const target = !ns.btReceiving
        ns.btReceiving = target
        ns.btAgentSend("set_auto_accept " + (target ? "1" : "0"))
    }

    // ── Daemon startup ──────────────────────────────────────────────────────
    // While candylock holds /tmp/candylock-notif.lock the bar must not reclaim DBus.
    property bool _candylockNotifLock: false

    function _mayRunNotifDaemon() { return !ns._candylockNotifLock }

    Process {
        id: candylockLockProbe
        command: ["bash", "-c", "[ -f /tmp/candylock-notif.lock ] && echo 1 || echo 0"]
        stdout: SplitParser {
            splitMarker: "\n"
            onRead: function(l) { ns._candylockNotifLock = l.trim() === "1" }
        }
    }
    Timer {
        interval: 1000; repeat: true; running: true; triggeredOnStart: true
        onTriggered: { if (!candylockLockProbe.running) candylockLockProbe.running = true }
    }

    Process { id: notifDaemonProc
        command: ["python3", "-u",
            Quickshell.env("HOME") +
            "/.config/quickshell/notifications/notify-daemon.py"]
        stdout: SplitParser { splitMarker: "\n"; onRead: function(l) {
            if (!l.trim()) return
            try { ns._handleNotifEvent(JSON.parse(l)) } catch(e) {}
        }}
        Component.onCompleted: { if (ns._mayRunNotifDaemon()) running = true }
        onRunningChanged: {
            if (running) return
            if (!candylockLockProbe.running) candylockLockProbe.running = true
            if (!ns._mayRunNotifDaemon()) return
            notifDaemonRestartTimer.restart()
        }
    }
    Timer { id: notifDaemonRestartTimer; interval: 3000; repeat: false
        onTriggered: {
            if (!candylockLockProbe.running) candylockLockProbe.running = true
            if (!notifDaemonProc.running && ns._mayRunNotifDaemon())
                notifDaemonProc.running = true
        }
    }
    on_CandylockNotifLockChanged: {
        if (ns._candylockNotifLock) {
            notifDaemonRestartTimer.stop()
            if (notifDaemonProc.running)
                notifDaemonProc.running = false
        } else if (!ns._candylockNotifLock && !notifDaemonProc.running) {
            notifDaemonRestartTimer.restart()
        }
    }

    // Volume OSD — pactl subscribe; grouped toast + history badge like notify-send.
    readonly property bool _sysEventsNeeded: LicenseState.activated
    property int  _lastVolPct:  -1
    property bool _lastVolMuted: false
    property bool _suppressVolumeNotif: false

    function _armVolumeSuppress(ms) {
        ns._suppressVolumeNotif = true
        volSuppressTimer.interval = ms > 0 ? ms : 2500
        volSuppressTimer.restart()
    }

    function _emitVolumeNotif(pct, mute) {
        if (ns._suppressVolumeNotif) return
        if (pct === ns._lastVolPct && mute === ns._lastVolMuted) return
        ns._lastVolPct = pct
        ns._lastVolMuted = mute
        ns.addNotification({
            appName: "",
            summary: mute ? "Muted" : "Volume",
            body: mute ? "" : (pct + "%"),
            icon: mute ? "audio-volume-muted" : "audio-volume-high",
            urgency: 0, category: "system.volume"
        })
    }

    // Seed last-known volume without showing a toast on startup.
    Process {
        id: volInitProc
        running: ns._sysEventsNeeded
        command: ["bash", "-c",
            "VOL=$(pactl get-sink-volume @DEFAULT_SINK@ | grep -Po '\\d+(?=%)' | head -1); " +
            "MUTE=$(pactl get-sink-mute @DEFAULT_SINK@ | grep -q 'yes' && echo 'true' || echo 'false'); " +
            "echo \"{\\\"type\\\":\\\"volume_init\\\",\\\"value\\\":$VOL,\\\"mute\\\":$MUTE}\""]
        stdout: SplitParser { splitMarker: "\n"; onRead: function(l) {
            if (!l.trim()) return
            try {
                const ev = JSON.parse(l)
                if (ev.type !== "volume_init") return
                const pct = parseInt(ev.value, 10)
                if (!isNaN(pct)) ns._lastVolPct = pct
                ns._lastVolMuted = ev.mute === true || ev.mute === "true"
            } catch(e) {}
        }}
    }
    
    Timer {
        id: startupVolSuppressTimer
        interval: 4000   // covers Hyprland's late-init sink event
        repeat: false
        running: ns._sysEventsNeeded
        onTriggered: {}   // volSuppressTimer handles reset
        Component.onCompleted: ns._armVolumeSuppress(4000)
    }

    // Sink 'change' fires on media start even when level is unchanged — suppress briefly.
    Connections {
        target: MediaPlayerState
        function onStatusChanged() { ns._armVolumeSuppress(2500) }
    }
    Timer { id: volSuppressTimer; interval: 2500; repeat: false
        onTriggered: ns._suppressVolumeNotif = false }

    Process { id: sysEventProc
        running: ns._sysEventsNeeded
        command: ["bash", "-c",
            "LAST_VOL=''; LAST_MUTE=''; " +
            "pactl subscribe | while read -r line; do " +
            "  if echo \"$line\" | grep -q \"'change' on sink\"; then " +
            "    VOL=$(pactl get-sink-volume @DEFAULT_SINK@ | grep -Po '\\d+(?=%)' | head -1); " +
            "    MUTE=$(pactl get-sink-mute @DEFAULT_SINK@ | grep -q 'yes' && echo 'true' || echo 'false'); " +
            "    if [ \"$VOL\" != \"$LAST_VOL\" ] || [ \"$MUTE\" != \"$LAST_MUTE\" ]; then " +
            "      LAST_VOL=\"$VOL\"; LAST_MUTE=\"$MUTE\"; " +
            "      echo \"{\\\"type\\\":\\\"volume\\\",\\\"value\\\":$VOL,\\\"mute\\\":$MUTE}\"; " +
            "    fi; " +
            "  fi; " +
            "done"]
        stdout: SplitParser { splitMarker: "\n"; onRead: function(l) {
            if (!l.trim()) return
            try {
                const ev = JSON.parse(l)
                if (ev.type === "volume") {
                    const pct  = parseInt(ev.value, 10)
                    const mute = ev.mute === true || ev.mute === "true"
                    if (isNaN(pct)) return
                    ns._emitVolumeNotif(pct, mute)
                }
            } catch(e) {}
        }}
        onExited: if (ns._sysEventsNeeded) sysEventRestartTimer.restart()
    }
    Timer { id: sysEventRestartTimer; interval: 3000; repeat: false
        onTriggered: if (ns._sysEventsNeeded && !sysEventProc.running) sysEventProc.running = true }
    on_SysEventsNeededChanged: {
        if (ns._sysEventsNeeded) {
            if (!sysEventProc.running) sysEventRestartTimer.restart()
        } else if (sysEventProc.running) {
            sysEventProc.running = false
        }
    }

    // ── BT agent startup ────────────────────────────────────────────────────
    Process { id: btFifoHolderProc
        command: ["bash", "-c",
            "[ -p /tmp/qs_bt_cmd ] || (rm -f /tmp/qs_bt_cmd && mkfifo /tmp/qs_bt_cmd); " +
            "sleep infinity >> /tmp/qs_bt_cmd"]
        // Only run when activated
        running: LicenseState.activated
        onExited: if (LicenseState.activated) btFifoHolderRestartTimer.restart()
    }
    Timer { id: btFifoHolderRestartTimer; interval: 500; repeat: false
        onTriggered: { if (!btFifoHolderProc.running) btFifoHolderProc.running = true }
    }

    Process { id: btAgentProc
        command: ["python3", "-u",
            Quickshell.env("HOME") +
            "/.config/quickshell/notifications/bt-agent.py"]
        stdout: SplitParser { splitMarker: "\n"; onRead: function(l) {
            if (!l.trim()) return
            try { ns._handleBtAgentEvent(JSON.parse(l)) } catch(e) {}
        }}
        stderr: SplitParser { splitMarker: "\n"; onRead: function(l) {
            if (l.trim()) console.warn("bt-agent:", l)
        }}
        // Only run when activated
        running: LicenseState.activated
        onRunningChanged: if (!running) ns.btAgentReady = false
        // Exit code is only available as the onExited signal parameter, NOT as a
        // bare `exitCode` inside onRunningChanged (that raised
        // "ReferenceError: exitCode is not defined" on every agent restart).
        onExited: function(code) {
            if (LicenseState.activated) {
                console.warn("bt-agent exited code=" + code)
                btAgentRestartTimer.restart()
            }
        }
    }
    Timer { id: btAgentRestartTimer; interval: 3000; repeat: false
        onTriggered: { if (!btAgentProc.running) btAgentProc.running = true }
    }

    Process { id: btAgentStdinProc; property string _cmd: ""
        command: ["bash", "-c", "printf '%s\\n' " + btAgentStdinProc._cmd + " >> /tmp/qs_bt_cmd"]
    }
    function btAgentSend(cmd) {
        btAgentStdinProc._cmd = "'" + cmd.replace(/'/g, "'\\''" ) + "'"
        if (!btAgentStdinProc.running) btAgentStdinProc.running = true
    }

    function _handleBtAgentEvent(ev) {
        switch (ev.type) {
        case "agent_ready":
            ns.btAgentReady = true
            ns.btAgentSend("set_auto_accept " + (ns.btReceiving ? "1" : "0"))
            break
        case "pair_confirm":
            ns.addNotification({ isPrompt: true, promptType: "pair_confirm",
                promptMac: ev.mac, promptName: ev.name || ev.mac, promptPasskey: ev.passkey || "",
                summary: "Bluetooth Pairing Request", body: "Confirm passkey on " + (ev.name || ev.mac),
                icon: "bluetooth", urgency: 2, category: "bt" })
            break
        case "pair_pin":
            ns.addNotification({ isPrompt: true, promptType: "pair_pin",
                promptMac: ev.mac, promptName: ev.name || ev.mac, promptNeedsPasskey: ev.needs_passkey || false,
                summary: "Bluetooth PIN Required", body: "Enter PIN for " + (ev.name || ev.mac),
                icon: "bluetooth", urgency: 2, category: "bt" })
            break
        case "pair_authorize":
            ns.addNotification({ isPrompt: true, promptType: "pair_authorize",
                promptMac: ev.mac, promptName: ev.name || ev.mac,
                summary: "Bluetooth Pair Request", body: (ev.name || ev.mac) + " wants to pair",
                icon: "bluetooth", urgency: 2, category: "bt" })
            break
        case "display_pin":
            ns.addNotification({ summary: "Bluetooth PIN",
                body: "PIN for " + (ev.name || ev.mac) + ": " + ev.pin,
                icon: "bluetooth", urgency: 2, category: "bt" })
            break
        case "pair_cancelled":
            if (ev.mac) {
                ns.notifications = ns.notifications.filter(function(n) {
                    return !(n.isPrompt && n.promptMac === ev.mac)
                })
                // Retire the live controls on any still-open request for this
                // device so history cannot offer a stale accept/reject.
                ns.history = ns.history.map(function(n) {
                    return (n.isPrompt && n.promptMac === ev.mac && !n.promptResolved)
                        ? Object.assign({}, n, { promptResolved: true }) : n
                })
            }
            ns.addNotification({ summary: "Bluetooth", body: "Pairing cancelled",
                icon: "bluetooth", urgency: 1, category: "bt" })
            break
        case "file_request":
            const szMb = ev.size > 0 ? (ev.size / 1048576).toFixed(1) + " MB" : ""
            ns.addNotification({ isPrompt: true, promptType: "file_accept",
                promptMac: ev.mac, promptName: ev.name || ev.mac,
                promptTransfer: ev.transfer, promptFilename: ev.filename || "file", promptSize: szMb,
                summary: "Incoming File",
                body: (ev.name || ev.mac) + " \u2192 " + (ev.filename || "file") + (szMb ? " (" + szMb + ")" : ""),
                icon: "bluetooth", urgency: 2, category: "bt" })
            break
        case "file_cancelled":
            ns.addNotification({ summary: "Bluetooth", body: "File transfer cancelled",
                icon: "bluetooth", urgency: 1, category: "bt" })
            break
        case "file_receiving":
            ns.addNotification({ summary: "Receiving file…",
                body: (ev.name || ev.mac) + " → " + (ev.filename || "file") +
                      (ev.size ? " (" + ev.size + ")" : ""),
                icon: "bluetooth", urgency: 1, category: "bt" })
            break
        case "file_saved":
            ns.addNotification({ summary: "File received",
                body: (ev.name || ev.mac) + " → " + (ev.filename || "file") +
                      (ev.size ? " (" + ev.size + ")" : "") + " saved to Downloads",
                filePath: ev.path || (ev.filename ? Quickshell.env("HOME") + "/Downloads/" + ev.filename
                                                  : Quickshell.env("HOME") + "/Downloads"),
                icon: "bluetooth", urgency: 1, category: "bt" })
            break
        case "file_send_started":
            ns.addNotification({ summary: "Sending file…",
                body: (ev.filename || "file") + " → " + (ev.mac || "device"),
                icon: "bluetooth", urgency: 1, category: "bt" })
            break
        case "file_send_retrying":
            ns.addNotification({ summary: "Bluetooth: waiting for device…",
                body: (ev.msg || "Tap Accept on your phone") +
                      (ev.attempt && ev.max ? " (attempt " + ev.attempt + "/" + ev.max + ")" : ""),
                icon: "bluetooth", urgency: 1, category: "bt" })
            break
        case "file_sent":
            ns.addNotification({ summary: "File sent",
                body: (ev.filename || "file") + " sent successfully",
                icon: "bluetooth", urgency: 1, category: "bt" })
            break
        case "file_send_error":
            ns.addNotification({ summary: "Bluetooth send failed",
                body: (ev.filename || ev.mac || "file") + (ev.msg ? ": " + ev.msg : ""),
                icon: "bluetooth", urgency: 1, category: "bt" })
            break
        case "device_connection":
            ns.addNotification({
                summary: "Bluetooth",
                body: ev.name + (ev.connected ? " connected" : " disconnected"),
                icon: ev.connected ? "bluetooth-online" : "bluetooth-offline",
                urgency: 1, category: "bt"
            })
            break
        case "auto_accept":
            ns.btReceiving = ev.enabled === true
            break
        case "error":
            console.warn("bt-agent:", ev.msg)
            break
        }
    }

    // ── Auto-dismiss ───────────────────────────────────────────────────────
    Timer { id: autoDismissTimer; interval: 250; repeat: true; running: true
        onTriggered: {
            if (ns.notifications.length === 0) {
                ns._prunePauseState()
                return
            }
            const rem = ns.notifications.filter(function(n) {
                if (n.isPrompt || n.urgency >= 2) return true
                if (ns._pausedAt[n.id] !== undefined) return true
                return ns.toastElapsed(n) < ns.toastDurationMs
            })
            if (rem.length !== ns.notifications.length) {
                ns.notifications = rem
                ns._prunePauseState()
            }
        }
    }

    // ═════════════════════════════════════════════════════════════════════
    //  NOTIFICATION ICON STATE (inhibitor via quickshell InhibitorState)
    // ═════════════════════════════════════════════════════════════════════
    readonly property bool inhibitorActive: InhibitorState.active

    function _waybarIconKey() {
        const has  = ns.history.length > 0
        const dnd  = ns.dndEnabled
        const inh  = ns.inhibitorActive
        if (!dnd && !inh) return has ? "notification"          : "none"
        if ( dnd && !inh) return has ? "dnd-notification"      : "dnd-none"
        if (!dnd &&  inh) return has ? "inhibited-notification" : "inhibited-none"
        return has ? "dnd-inhibited-notification" : "dnd-inhibited-none"
    }
    function _waybarIconGlyph(key) {
        const map = {
            "notification":           "󰅸",
            "none":                   "󰂜",
            "dnd-notification":       "󱅫",
            "dnd-none":               "󰂠",
            "inhibited-notification": "󰅸",
            "inhibited-none":         "󱏬",
            "dnd-inhibited-notification": "󱅫",
            "dnd-inhibited-none":     "󱏫"
        }
        return map[key] || "󰂜"
    }
    function _emitWaybarState() {
        waybarStateDebounce.restart()
    }
    Timer { id: waybarStateDebounce; interval: 400; repeat: false
        onTriggered: {
            const key    = ns._waybarIconKey()
            const icon   = ns._waybarIconGlyph(key)
            const count  = ns.history.length
            const tip    = ns.dndEnabled ? "Do Not Disturb ON" : "Notifications"
            const cls    = ns.dndEnabled ? "dnd" : (count > 0 ? "unread" : "")
            const json   = JSON.stringify({ text: icon, tooltip: tip, class: cls, alt: key, count: count })
            if (json === waybarStateProc._json) return
            waybarStateProc._json = json
            if (!waybarStateProc.running) waybarStateProc.running = true
        }
    }
    Process { id: waybarStateProc; property string _json: "{}"
        command: ["bash", "-c",
            "D=~/.cache/quickshell/notifications; mkdir -p \"$D\"; " +
            "printf '%s' \"$QS_NOTIF_STATE\" > \"$D/waybar-state.json\""
        ]
        environment: ({ "QS_NOTIF_STATE": waybarStateProc._json })
    }
    onDndEnabledChanged:      Qt.callLater(ns._emitWaybarState)
    onInhibitorActiveChanged: Qt.callLater(ns._emitWaybarState)
    onHistoryChanged:         Qt.callLater(ns._emitWaybarState)
}
