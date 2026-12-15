pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Hyprland
import "."

// ═══════════════════════════════════════════════════════════════════════════
//  MinimizeState.qml — the one owner of "minimized" for the shell.
//
//  WHY THIS EXISTS
//  Hyprland does not implement minimize. Verified on 0.57.2 (the version this
//  desktop ships against) by sending a real xdg_toplevel.set_minimized from a
//  throwaway client and watching every channel a dock could read:
//    - no `minimize` in the compositor's dispatcher table (hl.dsp.window only
//      exposes float / pin / pseudo / fullscreen / move / close / ...),
//    - no `minimized` / `hidden` change in `hyprctl -j clients`,
//    - no socket2 IPC event,
//    - no `window.minimize` lua event -- 0.57 added that event name to its
//      registry, but nothing emits it for a client request,
//    - and `hidden` is not a settable window prop (hl.dsp.window.set_prop
//      rejects hidden/minimized/visible with "Invalid prop name").
//  So there is no native signal to consume: the button does nothing, and the
//  shell has to keep the state itself. That is also what upstream documents
//  ("Minimize windows using special workspaces" in the wiki's tips & tricks).
//
//  WHAT THIS DOES
//  Minimize parks the window on the special workspace; restore pulls it into
//  whatever workspace the user is looking at. That is the contract this dock
//  already had (icon click, window picker, side menu) and it is kept: a parked
//  window is summoned here, never dumped on some desktop the user left behind.
//  Windows that are merely on ANOTHER ordinary workspace are not "minimized" --
//  clicking them focuses the window, which makes hyprland navigate to its
//  workspace (also the pre-existing behaviour).
//
//  Windows parked by other tooling (`minimized`, the name used by the hyprpm
//  minimize plugin) are recognised too, so a window the user minimized with
//  some other utility can still be summoned from here.
//
//  PARK TARGET: `special:hidden`, not `name:hidden`. Verified against a live
//  0.57.2 compositor, the three spellings mean three different things:
//      workspace = 'special:hidden'       -> the real special workspace
//                                            (IPC type "special"; like every
//                                            named workspace it carries no
//                                            positive id, so Workspaces.qml's
//                                            `w.id > 0` filter leaves it out of
//                                            the strip and the shipped
//                                            specialWorkspace animation runs)
//      workspace = 'name:special:hidden'  -> a NORMAL workspace literally
//                                            named "special:hidden": a decoy
//                                            that looks right and isn't
//      workspace = 'name:hidden'          -> a NORMAL workspace named "hidden"
//                                            (what this dock used to do)
//  So the bare `special:` form is the only one that parks without creating a
//  regular desktop, and it is also what the shipped hyprland config animates.
//
//  RESTORE TARGET: the focused workspace, resolved at click time. The old
//  private copies dispatched `workspace = 'e+0'`, whose comment said "current
//  workspace" but which hyprland actually resolves to the *nearest empty*
//  workspace -- verified on a live compositor, it moved a parked window to an
//  unrelated desktop. 'e+0' survives here only as the last-resort fallback for
//  the case where the shell cannot tell what is focused (early startup).
//
//  DockWindow.qml and LauncherWindow.qml each used to carry a private copy of
//  these rules; they drifted (neither knew about the alternate park name, both
//  re-declared their own focus timer). Both now delegate here.
// ═══════════════════════════════════════════════════════════════════════════

QtObject {
    id: root

    // Special workspace the parked windows live on. `parkTarget` is the string
    // hyprland needs; `workspaceName` is what the toplevel reports back (see
    // isMin, which also accepts the unprefixed form older shells report).
    readonly property string workspaceName: "hidden"
    readonly property string parkTarget: "special:" + workspaceName

    // ── naming helpers ────────────────────────────────────────────────────
    // Quickshell exposes toplevel addresses WITHOUT the 0x prefix, but hyprctl
    // address lookups need the full form, else every window op silently
    // resolves to nothing ("window not found").
    function normAddr(a) {
        const s = String(a ?? "")
        if (s === "") return ""
        return s.startsWith("0x") ? s : "0x" + s
    }

    function addrOf(tl) { return tl ? normAddr(tl.address) : "" }

    function wsName(tl) { return tl && tl.workspace ? String(tl.workspace.name) : "" }

    // Hyprland's lua dispatch takes the bare name for normal ids and a
    // quoted name: for named workspaces; park/restore need the same split.
    // A `special:` name must stay bare and un-`name:`-prefixed -- wrapping it
    // turns the scratchpad into a decoy regular desktop (see the header note).
    // The stripped characters are the ones that would end the lua string early
    // (' or \), close the argument table (}), or break the lua lexer outright
    // (a literal newline). A name that sanitises down to whitespace is treated
    // as unknown instead of creating a phantom desktop called " ".
    // Same guard the workspace-targeted launch uses.
    function _wsArg(name, fallback) {
        if (name === "" || name === root.workspaceName || name === root.parkTarget) return fallback
        const safe = String(name).replace(/[\\'{}\r\n]/g, "").trim()
        if (safe === "") return fallback
        if (safe.startsWith("special:")) return "workspace = '" + safe + "'"
        if (/^[0-9]+$/.test(safe)) return "workspace = " + safe
        return "workspace = 'name:" + safe + "'"
    }

    // Robust against both plain and special-workspace naming, and against the
    // `minimized` park name other tools use.
    function isMin(tl) {
        const w = wsName(tl)
        return w === "hidden" || w === "special:hidden"
            || w === "minimized" || w === "special:minimized"
    }

    // True when the app has windows and none of them is on screen: the dock
    // dims the icon and hollows its indicator, the way a GNOME dash shows a
    // minimized app.
    function allMin(list) {
        if (!list || list.length === 0) return false
        for (let i = 0; i < list.length; i++) {
            const tl = list[i]
            if (tl && !isMin(tl)) return false
        }
        return true
    }

    // The workspace the user is looking at, as a raw name ("" when unknown).
    // Same accessor the workspace strip uses.
    function currentWsName() {
        const aw = Hyprland.focusedMonitor && Hyprland.focusedMonitor.activeWorkspace
        return aw ? String(aw.name) : ""
    }

    // Dispatches go out through hyprctl: the path this dock already used and the
    // one every check here exercises end to end against a live compositor.
    // Measured on this build, Quickshell's Hyprland.dispatch delivers the brace
    // form intact as well (a bogus address answers `hl.focus: window not found`
    // either way), but it reports failures only into the quickshell log — so
    // there is nothing to gain by switching, and the gates would all have to be
    // re-run against the new path.
    function _dispatch(cmd) {
        Quickshell.execDetached(["hyprctl", "dispatch", cmd])
    }

    // ── actions ───────────────────────────────────────────────────────────
    function minimize(tl) {
        const a = addrOf(tl)
        if (a === "" || isMin(tl)) return
        _dispatch("hl.dsp.window.move({ window = 'address:" + a + "', "
            + "workspace = '" + root.parkTarget + "', silent = true, follow = false })")
    }

    // Restore = move to the workspace in view, THEN focus. The focus dispatch is
    // serialised behind a short timer: two back-to-back async hyprctl spawns can
    // reorder, and a focus that wins the race drags the view onto the special
    // workspace instead of bringing the window back.
    property string _pendingRestoreAddr: ""
    // Declared as the value of a typed property, not as a bare child: QtObject
    // has no default property, and a child Timer makes the whole type fail to
    // compile ("Cannot assign to non-existent default property"), which takes
    // the dock's window actions down with it. Verified against a live engine.
    property Timer restoreFocusTimer: Timer {
        interval: 80
        repeat: false
        onTriggered: {
            if (root._pendingRestoreAddr !== "")
                root._dispatch("hl.dsp.focus({ window = 'address:" + root._pendingRestoreAddr + "' })")
            root._pendingRestoreAddr = ""
        }
    }

    function restore(tl) {
        const a = addrOf(tl)
        if (a === "") return
        const here = root.currentWsName()
        // Looking AT the park (the user toggled the special workspace open): the
        // window is already on screen, so raise it instead of shipping it away
        // to a desktop the user is not on.
        if (here === root.parkTarget || here === root.workspaceName) {
            _dispatch("hl.dsp.focus({ window = 'address:" + a + "' })")
            return
        }
        const wsArg = root._wsArg(here, "workspace = 'e+0'")
        _dispatch("hl.dsp.window.move({ window = 'address:" + a + "', " + wsArg + " })")
        root._pendingRestoreAddr = a
        root.restoreFocusTimer.restart()
    }

    // Click semantics: summon it here if parked, otherwise focus (which makes
    // hyprland navigate to the workspace the window sits on).
    function raise(tl) {
        const a = addrOf(tl)
        if (a === "") return
        if (isMin(tl)) restore(tl)
        else _dispatch("hl.dsp.focus({ window = 'address:" + a + "' })")
    }
}
