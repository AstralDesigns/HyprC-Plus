pragma Singleton

import QtQuick
import Quickshell.Io

Item {
    id: state
    property bool active: false

    // Watch for /tmp/qs-candylock-trans.lock created by candylock.sh.
    // flock ensures at most ONE watcher runs across bar reloads, and the trap
    // reaps any child inotifywait when Quickshell terminates this Process.
    Process {
        id: watchProc
        command: ["bash", "-c",
            "LOCK=/tmp/qs-candylock-trans.watch.lock; " +
            "exec 200>\"$LOCK\"; flock -n 200 || exit 0; " +
            "F=/tmp/qs-candylock-trans.lock; " +
            "CHILD=''; trap '[ -n \"$CHILD\" ] && kill \"$CHILD\" 2>/dev/null; exit 0' EXIT TERM INT; " +
            "while true; do " +
            "  if [ -f \"$F\" ]; then echo 1; else echo 0; fi; " +
            "  inotifywait -q -e create,delete,attrib,modify /tmp --include 'qs-candylock-trans.lock' 2>/dev/null & " +
            "  CHILD=$!; wait \"$CHILD\" 2>/dev/null || sleep 0.15; CHILD=''; " +
            "done"]
        stdout: SplitParser {
            splitMarker: "\n"
            onRead: function(line) {
                const isAct = line.trim() === "1"
                if (state.active !== isAct) state.active = isAct
            }
        }
        Component.onCompleted: running = true
    }

    // Safety fallback: clear a stale file only when the lock launcher AND the
    // lockscreen process are both gone (e.g. SIGKILL skipped the cleanup trap).
    // A fixed 12s cutoff used to drop the overlay mid-load on busy machines,
    // flashing the unlocked desktop before the lock surface appeared — so while
    // either process is alive we keep covering and re-check on the next tick.
    Timer {
        id: safetyTimeout
        interval: 12000
        repeat: true
        running: state.active
        onTriggered: if (!safetyCheck.running) safetyCheck.running = true
    }
    Process {
        id: safetyCheck
        command: ["bash", "-c",
            "if pgrep -f 'qs -p .*lockscreens/' >/dev/null 2>&1 || " +
            "pgrep -f 'scripts/candylock.sh' >/dev/null 2>&1; then echo 1; else echo 0; fi"]
        stdout: SplitParser {
            splitMarker: "\n"
            onRead: function(line) {
                if (line.trim() !== "1") state.active = false
            }
        }
    }
}
