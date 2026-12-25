pragma Singleton
import QtQuick
import Quickshell.Io

// Owns BOTH update scans.
//
// They live here rather than in modules/Updates.qml because Bar.qml instantiates
// that module three times (L398 / L1694 / L2064 — the island, bar and tri layout
// branches; `visible:` gates painting, never creation). With the scanner inside
// the module, each copy ran its own system-update.sh and hc-update-check.sh off
// its own startup delay and hourly timer, so three `checkupdates` hit the same
// ${TMPDIR:-/tmp}/checkup-db-$UID at once. Measured on this host with a cold
// cache: two of the three reported "Packages are up to date" while the third
// printed the real 29. Worse than a wrong count, the losing path deletes that
// shared temp database (system-update.sh official_updates → `rm -rf "$cache"`)
// out from under whichever sibling is still reading it.
//
// Views bind to the properties below: modules/Updates.qml draws the icon,
// UpdatesPopup.qml draws the card. Both therefore see a scan that finishes while
// the popup is already open — the old open(x, txt, has) handed the popup a
// snapshot taken at click time, and since opening the popup itself starts a
// rescan (see onDbSyncingChanged), the popup could only ever show the result
// from *before* the scan it had just launched.
QtObject {
    id: root

    // ── Popup lifecycle ───────────────────────────────────────────────────────
    property bool visible:    false
    // Mutual exclusion in every bar mode, not only fused (FusedPopups.closeOtherPanels).
    onVisibleChanged: if (visible) FusedPopups.closeOtherPanels("updates")
    property int  anchorX:    0
    function open(x)              { anchorX = x; visible = true }
    function close()              { visible = false }
    function toggle(x)            { visible ? close() : open(x) }

    // ── System update state (written only by _checkProc below) ────────────────
    property string text:        ""            // tooltip of the last real scan
    property bool   hasUpdates:  false
    property bool   sysChecking: false
    // Offline / timeout notes land here, never in `text`: `text` is rendered as
    // the update list whenever hasUpdates is true, so a status note written into
    // it would replace the package counts with a sentence.
    property string statusNote:  ""
    property string _sysBuffer:  ""

    // ── HC update state ───────────────────────────────────────────────────────
    property bool   hcHasUpdates: false
    property string hcTooltip:    ""
    property bool   hcChecking:   false
    property string _hcBuffer:    ""

    readonly property bool _anyChecking: sysChecking || hcChecking
    readonly property bool anyUpdates:   hasUpdates || hcHasUpdates
    readonly property bool _online:      NetworkState.netType !== "offline"
    property bool _wasOnline:            NetworkState.netType !== "offline"
    // Set when a post-update rescan arrives while a previous scan is still in
    // flight (e.g. startupDelay after a Quickshell reload reading a sentinel
    // before cleanup removed it). Prevents requestRescan() from being dropped.
    property bool _pendingRescan:        false

    // ── pacman database health ────────────────────────────────────────────────
    // Straight from ~/.config/hyprcandy/scripts/hc-pacman-db.sh: exactly one of
    // "ready" | "locked" | "syncing" | "empty". Unknown/empty output is mapped to
    // "ready" by the probe — the gate has to fail open, or a missing script would
    // strand the popup in "Syncing …" forever (which is precisely the bug this
    // replaced: the old probe asked whether it could take a lock in /run, a
    // directory a normal user cannot open, so it always answered "busy").
    property string dbState: "ready"
    // Gated only while the database is genuinely owned by somebody else: a live
    // pacman/paru transaction, or the root first-sync that has not produced dbs
    // yet. "empty" is NOT gated — it needs an action, not a spinner.
    readonly property bool dbSyncing:   dbState === "locked" || dbState === "syncing"
    readonly property bool dbNeedsSync: dbState === "empty"
    // True while the sync this popup launched is running (keeps its own row
    // visible and stops a double click; cleared in onExited).
    property bool   dbSyncRunning: false
    readonly property bool updateBlocked: sysChecking || dbSyncing || dbSyncRunning

    // ── Gaming detection ────────────────────────────────────────────────────────
    // Process/executable name fragments for common Linux gaming launchers,
    // compatibility layers, and overlays. Matched with `pgrep -f` (regex, OR'd).
    // Add more here as needed — kept as a single property for easy tuning.
    readonly property var _gamingPatterns: [
        "steam", "steamwebhelper", "lutris", "heroic", "Heroic",
        "faugus", "legendary", "bottles", "minigalaxy", "playonlinux",
        "gamescope", "gamemoderun", "gamemoded", "mangohud",
        "wine64-preloader", "wineserver", "proton", "retroarch"
    ]

    // ── Trigger a fresh scan of both checks — skipped offline or while gaming ──
    // The sysChecking/hcChecking terms are the single-flight gate that used to be
    // impossible: with per-instance scanners there was nothing shared to test.
    function rescan() {
        if (!root._online) {
            if (!root.hasUpdates) root.statusNote = "Offline — update check paused"
            return
        }
        if (root._gamingCheckProc.running) return
        if (root.sysChecking || root.hcChecking) return
        // Flip the "checking" flags immediately so the spinner animation
        // covers the gaming-detection step too, not just the real checks.
        root.sysChecking = true
        root.hcChecking  = true
        root._gamingCheckProc.running = true
    }

    // Ensures a scan runs even if another scan is currently in flight (the
    // queued scan fires immediately once the current one finishes).
    function forceRescan() {
        if (!root._online) {
            if (!root.hasUpdates) root.statusNote = "Offline — update check paused"
            return
        }
        if (root._gamingCheckProc.running || root.sysChecking || root.hcChecking) {
            root._pendingRescan = true
            return
        }
        root.rescan()
    }

    // Clears the cached HC+ verdict immediately after the post-update cleanup
    // removes hc-update-state and the sentinel files, so the popup never waits
    // on a slow network scan (or stays stuck behind a dropped rescan).
    function clearHCState() {
        root.hcHasUpdates = false
        root.hcTooltip    = ""
    }

    // Actually kicks off the two check processes (called once we know the
    // user isn't gaming).
    function _rescanNow() {
        root._hcBuffer  = ""
        root._sysBuffer = ""
        scanWatchdog.restart()
        if (!root._checkProc.running)   root._checkProc.running   = true
        if (!root._hcCheckProc.running) root._hcCheckProc.running = true
    }

    // Called whenever a scan produces an HC+ verdict. The probe's whole contract is
    // these two fields; a missing store is no longer a verdict, because
    // UpdatesPopup.qml clones it as soon as the machine has a link.
    function updateHC(hasUp, tooltip) {
        root.hcHasUpdates = hasUp
        root.hcTooltip    = tooltip
    }

    // Kept as the public entry point for the popup's post-apply chain.
    // Queues behind any in-flight scan instead of dropping the request.
    function requestRescan() { root.forceRescan() }

    // ── Watchdog: a scan that never finishes must never hold the gate shut ──────
    // Quickshell's Process has no timeout, and both checks are network round trips:
    // system-update.sh runs `checkupdates` (which, unless its $TMPDIR cache is warm,
    // downloads every enabled repository database) plus `paru -Qua` (the AUR RPC), and
    // hc-update-check.sh reaches the dotfiles remote. On the link this was measured on,
    // one transaction took 8m28s for 26 MiB at 52.9 KiB/s — so "still working" and
    // "wedged" are indistinguishable from here, and sysChecking feeds updateBlocked,
    // which disables every button in the popup and parks the bar icon on the spinner.
    // The scripts now bound their own calls (300 s per checkupdates pass, twice; 120 s
    // for paru and for the HC+ pull), so their honest worst case is ~9 minutes. This
    // fires at 15, which means it only ever catches a process that ignored its own
    // ceilings — killing a merely slow scan was not the point, and the hourly poll
    // retries anything it clears.
    readonly property var scanWatchdog: Timer {
        interval: 900000
        repeat: false
        running: false
        onTriggered: {
            if (root._checkProc.running)   root._checkProc.running   = false
            if (root._hcCheckProc.running) root._hcCheckProc.running = false
            root.sysChecking = false
            root.hcChecking  = false
            if (root.statusNote === "")
                root.statusNote = "Update scan timed out — it will retry on the next poll"
        }
    }
    on_AnyCheckingChanged: {
        if (!_anyChecking) {
            scanWatchdog.stop()
            if (root._pendingRescan) {
                root._pendingRescan = false
                Qt.callLater(root.rescan)
            }
        }
    }

    // Exit code 0 → a gaming pattern matched, so skip the scan entirely.
    // Non-zero → clear to proceed.
    readonly property var _gamingCheckProc: Process {
        command: ["pgrep", "-x", root._gamingPatterns.join("|")]
        running: false
        onExited: (code) => {
            running = false
            if (code === 0) {
                // Gaming detected — abort, drop the spinner we optimistically started.
                root.sysChecking = false
                root.hcChecking  = false
                root._pendingRescan = false
                return
            }
            root._rescanNow()
        }
    }

    // ── System update check ───────────────────────────────────────────────────
    readonly property var _checkProc: Process {
        command: [Config.scriptsDir + "/system-update.sh"]
        running: false

        onRunningChanged: {
            root.sysChecking = running
            if (running) root._sysBuffer = ""
        }

        stdout: SplitParser {
            splitMarker: "\n"
            onRead: function(l) {
                const t = l.trim()
                if (t) root._sysBuffer = t
            }
        }

        onExited: {
            const t = root._sysBuffer.trim()
            root._sysBuffer = ""
            if (!t) return
            try {
                const d = JSON.parse(t)
                root.hasUpdates = !!(d.text && d.text !== "󰏗")
                root.text       = d.tooltip || "System is up to date"
                // A scan that completed supersedes any "offline"/"timed out" note,
                // including when it found nothing to update.
                root.statusNote = ""
            } catch (e) {
                // Unparseable is not "up to date". The old catch pushed the raw
                // text into the label and forced hasUpdates false, which is how a
                // scan that returned anything unexpected read as a healthy system.
                // Keep the previous verdict; the next poll corrects it if it was wrong.
                console.warn("UpdatesPopupState: system scan was not JSON: " + t)
            }
        }
    }

    // ── HC update check ───────────────────────────────────────────────────────
    readonly property var _hcCheckProc: Process {
        command: [Config.scriptsDir + "/hc-update-check.sh"]
        running: false

        onRunningChanged: root.hcChecking = running

        stdout: SplitParser {
            splitMarker: "\n"
            onRead: function(l) {
                const t = l.trim()
                if (t) root._hcBuffer = t
            }
        }

        onExited: {
            const t = root._hcBuffer.trim()
            root._hcBuffer = ""
            if (!t) return
            try {
                const d = JSON.parse(t)
                root.updateHC(!!d.hasUpdates, d.tooltip || "")
            } catch (e) {
                console.warn("UpdatesPopupState: HC+ scan was not JSON: " + t)
            }
        }
    }

    // ── Startup delay (avoids singleton race on bar init) ─────────────────────
    // `running` is a binding, so a session that comes online later starts this
    // timer then; onNetTypeChanged below covers the same transition immediately.
    readonly property var startupDelay: Timer {
        interval: 1500; running: root._online; repeat: false
        onTriggered: root.rescan()
    }

    // ── Network connect trigger (auto-scan when Wi-Fi/Ethernet comes up) ─────
    readonly property var netConnectDelay: Timer {
        interval: 2500; running: false; repeat: false
        onTriggered: if (root._online) root.rescan()
    }
    // Must be property-assigned, not a bare child: the root here is QtObject, which
    // has no default property, so an unparented object fails to instantiate the whole
    // singleton ("Cannot assign to non-existent default property", and every type that
    // transitively references it goes "unavailable"). Same reason the Processes and
    // Timers above are `readonly property var`, and the idiom DesktopPinnedState.qml
    // uses for its own Connections.
    readonly property Connections _netConn: Connections {
        target: NetworkState
        function onNetTypeChanged() {
            const nowOnline = NetworkState.netType !== "offline"
            if (nowOnline && !root._wasOnline) root.netConnectDelay.restart()
            else if (!nowOnline && !root.hasUpdates) root.statusNote = "Offline — update check paused"
            root._wasOnline = nowOnline
        }
    }

    // Opening the popup probes database health; when that probe releases the
    // gate, scan again so the card can show a result from this visit.
    onDbSyncingChanged: if (!dbSyncing && _online) netConnectDelay.restart()

    // ── Hourly poll (paused while offline) ────────────────────────────────────
    readonly property var hourlyPoll: Timer {
        interval: 3600000; running: root._online; repeat: true
        onTriggered: root.rescan()
    }
}
