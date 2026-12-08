pragma Singleton
import QtQuick
import Quickshell.Wayland

// ═══════════════════════════════════════════════════════════════════════════
//  FusedPopups — fusion coordinator for fixed mode's "Fused panels".
//
//  Island popups publish their panel rect here (set()); Bar.qml's shellFrame
//  canvas reads activeFor(side) while it paints, so the shell arms, the bar
//  islands and the popup extensions are one continuous filled path.
//
//  Three responsibilities beyond the raw registry:
//
//   1. Exclusivity — one fused shape at a time. Every panel is drawn into the
//      same shell path, so two open panels (the centre control centre plus a
//      right-side start menu, say) crowd each other on narrow laptop screens.
//      Opening any panel emits closedByFusion() for the rest and each popup
//      closes its own state — the dependency only ever points popup →
//      coordinator, so nothing here needs to know the state singletons.
//
//   2. Eased in/out — the painted backdrop grows and retracts instead of
//      snapping. The shell used to follow the publish instantly, so the
//      backdrop appeared before its content on open and lingered after it on
//      close. The ease lives here so Bar.qml and every popup stay untouched
//      by the geometry timing. A panel that wants its content locked to the
//      shape binds to shapeProgress(id) instead of running a private fade, so
//      the two are one clock rather than two that are merely set alike.
//
//   3. Handoff — a panel taking over a side that still holds a shape resumes
//      the growth from that shape's current height, so the swap itself is the
//      ease. Only a shape appearing on a *fresh* side while an overlapping
//      shape is still retracting gets revealDelayMs of head start, because two
//      rects in one even-odd path punch a hole where they cross.
//
//  Geometry published while a panel is already open passes through untouched
//  (phase "live"): expand/collapse of inner sections must keep tracking the
//  panel frame for frame, which is what the fused section animations rely on.
// ═══════════════════════════════════════════════════════════════════════════
QtObject {
    id: root

    // ── single tuning point for the fused handoff ─────────────────────────
    /// ms the backdrop takes to grow out, mirrored by each panel's content fade.
    readonly property int easeMs: 160
    /// ms the backdrop takes to pull back in — a touch longer than the content
    /// fade so retiring panels never sit on top of a vanished shell.
    readonly property int retractMs: 180
    /// ms a snapping panel's shape gets. Not zero: the compositor needs a frame
    /// or two to drop the panel's surface, and a shape that vanishes on the
    /// tick the state flips leaves that content floating on nothing.
    readonly property int snapRetractMs: 32
    /// head start the closing panel gets before a new one is revealed, so the
    /// two shapes don't briefly clobber as one hides and the other shows.
    readonly property int revealDelayMs: 50

    /// The layer the fused shell AND every fused panel must share.
    ///
    /// Top is not enough, because the launcher is a Top-layer surface too and
    /// same-layer stacking is decided by map order: the bar maps once at shell
    /// startup, so the backdrop it paints sat *under* the launcher, while each
    /// popup's content — mapped later, in its own window — stayed over it. The
    /// shape then read as detached from its own content, correct over ordinary
    /// app windows but buried whenever the launcher was up.
    ///
    /// Overlay lifts the whole fused family above the launcher in one step.
    /// The backdrop still stays *under* the panels, for the same reason it
    /// always did: it is mapped at startup, panels re-map on every open. That
    /// is why the backdrop and the panels move together — lifting only the
    /// backdrop would paint the fill over the content instead.
    ///
    /// Non-fused modes keep Top: each popup paints its own frame there, so the
    /// ordering question never comes up.
    readonly property int surfaceLayer: WlrLayer.Overlay

    property int rev: 0
    property var _slots: ({
        left:   ({}),
        center: ({}),
        right:  ({})
    })

    /// Emitted once per panel that should step aside. Each popup listens for
    /// its own id in its own file (see the Connections blocks) and closes
    /// itself, so adding a panel means adding an id here plus that listener.
    signal closedByFusion(string id)

    /// Every popup that hangs off an island. Pinned desktop widgets and the
    /// centred screenshot/recorder/capture modals are deliberately absent —
    /// they aren't part of the shell and the control centre opens them.
    readonly property var panelIds: [
        "cc", "cal", "clock", "media", "notif", "start", "sysmon", "updates",
        "weather", "volume", "network", "systray", "workspaces"
    ]

    /// Panels whose shape must not ease back in. Two different reasons, one lever:
    ///  - "cc" and "media" can't hold their content while a shape eases. The
    ///    control centre's window is `visible: ControlCenterState.visible` with
    ///    no deferred destroy, so its surface unmaps on the state tick, and the
    ///    media card's unmaps the same way. An eased retract would leave the
    ///    shell extension sitting there with nothing on it for ~180ms.
    ///  - "updates" *could* hold it and still shouldn't. The card fades while
    ///    the shape loses height, so on a panel this tall the shell visibly
    ///    drains out from under its own list — same clock, different motion.
    ///    Retracting instantly makes the two disappear as one event, which is
    ///    what reads as hiding together.
    /// Everything else keeps the deferred-destroy window and fades in lockstep
    /// with the shape (see shapeProgress), which retractMs is timed against.
    readonly property var snapRetractIds: ["cc", "media", "updates"]

    /// Panels whose shape appears at full height instead of growing.
    ///
    /// The media card maps with its sections already expanded (the EQ open state
    /// persists in Config across opens), so on the frame it appears its content
    /// is already standing at full height. A grow then has to travel that whole
    /// distance while nothing inside it moves, which reads as the backdrop
    /// lagging the content instead of as an animation. Panels that slide or
    /// cascade their content in still want the grow — the control centre and the
    /// calendar are eased and read right.
    readonly property var snapGrowIds: ["media"]

    function _shrinkMs(id) {
        return snapRetractIds.indexOf(id) >= 0 ? snapRetractMs : retractMs
    }

    function _growMs(id) {
        return snapGrowIds.indexOf(id) >= 0 ? 0 : easeMs
    }

    /// Retire every island panel except `except`. Self-gating: a no-op unless
    /// fused panels are on, so callers never re-check the mode. The nine fused
    /// panels reach this through set() when they first publish; the quick
    /// dropdowns (volume/network/systray), which don't publish, and the
    /// control centre call it from their state's onVisibleChanged.
    function closeOtherPanels(except) {
        if (!(Config.barMode === "fixed" && Config.fixedFusedPanels)) return
        for (let i = 0; i < panelIds.length; i++) {
            if (panelIds[i] !== except)
                root.closedByFusion(panelIds[i])
        }
    }

    // ── eased per-side rect ───────────────────────────────────────────────
    // { x, w, h: painted height, from, to, t0, dur,
    //   phase: "open" | "live" | "shut", owner, closing }
    property var _ease: ({ left: null, center: null, right: null })
    property bool _anim: false
    readonly property var _sides: ["left", "center", "right"]

    // QtObject has no default property, so the ticker hangs off an explicit
    // one (same pattern as WorkspacesPopupState's timers).
    readonly property var _ticker: Timer {
        interval: 16
        repeat: true
        running: root._anim
        onTriggered: root._step()
    }

    function _outCubic(p) { const q = 1 - p; return 1 - q * q * q }

    /// Does a shape still retracting on another side cross this rect?
    function _clashes(x, w) {
        for (let i = 0; i < _sides.length; i++) {
            const o = _ease[_sides[i]]
            if (o && o.phase === "shut" && o.w > 0 && x < o.x + o.w && o.x < x + w)
                return true
        }
        return false
    }

    /// A panel took this side: grow from wherever the shape currently is.
    function _appear(side, id, x, w, h) {
        const now = Date.now()
        const e = _ease[side]
        // Re-taking a side that still holds a shape — growing, settled or
        // retracting — continues from the height it reached, immediately. That
        // continuation is the handoff ease. Holding it back would freeze the
        // shape for revealDelayMs while the new panel's content fades in, which
        // is the "content shows before the backdrop" gap.
        // A shape on a fresh side has nothing to continue from, so if it would
        // overlap a shape still retracting elsewhere it waits for that one to
        // finish instead of drawing a second rect through it.
        const t0 = (!e && _clashes(x, w)) ? now + revealDelayMs : now
        const grow = _growMs(id)
        if (!e) {
            _ease[side] = { x: x, w: w, h: 0, from: 0, to: h, t0: t0,
                            dur: grow, phase: "open", owner: id, closing: "" }
            _anim = true
            return
        }
        e.x = x
        e.w = w
        e.owner = id
        e.closing = ""
        e.from = e.h
        e.to = h
        e.t0 = t0
        e.dur = grow
        e.phase = "open"
        _anim = true
    }

    /// The same panel re-publishing: snap while settled, retarget mid-growth.
    function _update(side, x, w, h) {
        const e = _ease[side]
        if (!e) { _appear(side, "", x, w, h); return }
        e.x = x
        e.w = w
        if (e.phase === "live") { e.h = h; e.from = h; e.to = h; return }
        const now = Date.now()
        // Awaiting a handoff head start: the shape hasn't moved yet, so only
        // the target changes.
        if (now < e.t0) { e.to = h; _anim = true; return }
        // Still growing — which is exactly when a panel republishes, because its
        // content is laying out (the monitor gauges resize once the first poll
        // paints). Continue the ramp from the height it reached with whatever
        // time the appear had left rather than restarting a full ease: keeping
        // the old clock made the shape trail its own content, and moving the
        // target without re-anchoring made it jump.
        const remain = e.t0 + e.dur - now
        e.from = e.h
        e.to = h
        e.t0 = now
        // A re-publish must not hand a snapping panel an ease it was told not
        // to have (dur 0 is how _growMs says "appear at full height").
        e.dur = e.dur === 0 ? 0 : Math.max(remain, 60)
        _anim = true
    }

    /// The panel that owns this side released it: pull the shape back in.
    function _retire(side, id) {
        const e = _ease[side]
        if (!e || e.owner !== id) return
        const now = Date.now()
        e.from = e.h
        e.to = 0
        e.t0 = now
        e.dur = _shrinkMs(id)
        e.phase = "shut"
        e.owner = ""
        e.closing = id
        _anim = true
    }

    function _step() {
        const now = Date.now()
        let moving = false
        for (let i = 0; i < _sides.length; i++) {
            const side = _sides[i]
            const e = _ease[side]
            if (!e) continue
            if (e.h === e.to) {
                if (e.to <= 0) { _ease[side] = null; continue }
                if (e.phase !== "live") e.phase = "live"
                continue
            }
            if (now < e.t0) { moving = true; continue }
            const p = e.dur <= 0 ? 1 : Math.min(1, (now - e.t0) / e.dur)
            e.h = e.from + (e.to - e.from) * _outCubic(p)
            if (p >= 1) {
                e.h = e.to
                if (e.phase === "shut") { _ease[side] = null; continue }
                e.phase = "live"
            } else {
                moving = true
            }
        }
        _anim = moving
        rev++
    }

    // ── registry ──────────────────────────────────────────────────────────
    // Degenerate geometry (w or h == 0) is not an open panel: windows publish
    // once with a zero-sized frame before their content has laid out, and
    // claiming the slot then would burn the appear ease on an invisible shape.
    function set(id, side, visible, x, w, h) {
        const cur = _slots[side] || {}
        const prev = cur[id]
        const on = !!(visible && w > 0 && h > 0)
        if (on) {
            if (prev && prev.visible && prev.x === x && prev.w === w && prev.h === h) return
            const firstOpen = !(prev && prev.visible)
            // Close the others before committing: the nested set(false) calls
            // re-enter here, and the incoming growth needs to see the release
            // timestamp to decide on its handoff delay.
            if (firstOpen) closeOtherPanels(id)
            const nextSide = {}
            nextSide[id] = { visible: true, x: x, w: w, h: h }
            const next = Object.assign({}, _slots)
            next[side] = nextSide
            _slots = next
            if (firstOpen) _appear(side, id, x, w, h)
            else _update(side, x, w, h)
            rev++
        } else {
            if (!prev || !prev.visible) return
            const nextSide = Object.assign({}, cur)
            delete nextSide[id]
            const next = Object.assign({}, _slots)
            next[side] = nextSide
            _slots = next
            _retire(side, id)
            rev++
        }
    }

    /// How open the shape belonging to `id` currently is, 0..1.
    ///
    /// A panel can bind its own opacity and slide to this instead of running a
    /// private NumberAnimation: the shell extension and the card are then the
    /// same clock, so neither can appear before the other or outlive it, which
    /// no amount of mirrored durations achieves when the surface map, the layout
    /// pass and the Loader teardown each cost a frame or two of their own.
    ///
    /// Reading `rev` first is what makes this re-evaluate: the ticker bumps it
    /// every frame, and _ease entries are mutated in place otherwise.
    function shapeProgress(id) {
        const beat = rev
        // Scan the shapes, not the slot registry: releasing a panel deletes its
        // slot on the way to _retire(), so the retracting shape is only findable
        // through its own closing id. Looking it up by slot would drop the card
        // to nothing on the frame the state flips.
        for (let i = 0; i < _sides.length; i++) {
            const e = _ease[_sides[i]]
            if (!e) continue
            if (e.owner === id)
                return e.to > 0 ? Math.max(0, Math.min(1, e.h / e.to)) : 1
            if (e.closing === id)
                return e.from > 0 ? Math.max(0, Math.min(1, e.h / e.from)) : 0
        }
        // Holding a slot with no shape is a state that shouldn't happen; show
        // the card rather than hide a working popup.
        if (_sideOf(id)) return 1
        // Nothing published yet — the frame before the geometry lands, or the
        // exit after it is gone. The card waits for the shell either way.
        return 0
    }

    function _sideOf(id) {
        for (let i = 0; i < _sides.length; i++)
            if (_slots[_sides[i]] && _slots[_sides[i]][id]) return _sides[i]
        return ""
    }

    /// The rect Bar.qml should paint for `side`, or null when nothing is there.
    /// Returns the eased value, not the raw publish, which is what keeps the
    /// backdrop and the panel content in step.
    function activeFor(side) {
        const e = _ease[side]
        if (!e || e.h <= 0.5 || e.w <= 0) return null
        return { visible: true, x: e.x, w: e.w, h: e.h }
    }
}
