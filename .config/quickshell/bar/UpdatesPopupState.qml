pragma Singleton
import QtQuick

QtObject {
    id: root

    // ── System updates ────────────────────────────────────────────────────────
    property bool   visible:    false
    property string text:       ""
    property bool   hasUpdates: false
    property int    anchorX:    0
    property bool   sysChecking: false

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

    // ── HyprCandy Plus updates ────────────────────────────────────────────────
    property bool   hcHasUpdates: false
    property string hcTooltip:    ""
    property bool   hcNoStore:    false

    // ── Signal fired after an update completes to trigger immediate rescan ────
    signal rescanRequested()

    // ── Lifecycle ─────────────────────────────────────────────────────────────
    function open(x, txt, has) {
        anchorX    = x
        text       = txt
        hasUpdates = has
        visible    = true
    }
    function close()              { visible = false }
    function toggle(x, txt, has) { visible ? close() : open(x, txt, has) }

    // Called by Updates.qml whenever the HC check script emits a result
    function updateHC(hasUp, tooltip, noStore) {
        hcHasUpdates = hasUp
        hcTooltip    = tooltip
        hcNoStore    = noStore
    }

    // Called by UpdatesPopup after either update process completes
    function requestRescan() { rescanRequested() }
}
