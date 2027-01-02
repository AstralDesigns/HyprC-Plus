//@ pragma UseQApplication
//@ pragma Env QT_QPA_PLATFORMTHEME=qt6ct
//@ pragma Env QT_QUICK_CONTROLS_STYLE=Basic
//@ pragma Env QS_NO_RELOAD_POPUP=1
// MALLOC_CONF is NOT set here: jemalloc reads it in its pre-main constructor, so a
// quickshell runtime `//@ pragma Env` is too late to reach it. It's set at execve via
// hl.env("MALLOC_CONF", ...) in ~/.config/hypr/hyprviz.lua, which the bar inherits.

// ── WebEngine GPU / hardware-acceleration policy ───────────────────────────
// Ported from the GJS launcher's hybrid-graphics handling, reworked for
// Chromium/QtWebEngine. quickshell qputenv()s these Env pragmas at process
// start — BEFORE QtWebEngine spawns its GPU/WebProcess children — so the
// children inherit them. This is the launcher's own concern: the flags Env
// pragma now lives in quickshell/launcher/shell.qml (detached launcher
// process); only the Qt scene-graph backend pin remains here.
//
// GL backend: NATIVE OpenGL (user-chosen 2026-10, verified rendering fine).
// We previously PINNED ANGLE-on-GL (--use-gl=angle --use-angle=gl) to dodge an
// ANGLE-on-Vulkan DMA-BUF failure (eglCreateImage 0x3009 -> ProduceSkia failed
// -> "RasterDecoderImpl: Context lost" -> blank pages) on this Ivy Bridge +
// AMD-OLAND hybrid. Those pins are now REMOVED to skip ANGLE's translation
// overhead and let Chromium use desktop GL directly.
//   !! If blank pages / context-lost ever come back, re-add `--use-gl=angle
//   --use-angle=gl` to the flags line below -- that is the known-good fix. !!
//
// QSG_RHI_BACKEND controls Qt's OWN scene graph (the QML layer), NOT the
// Chromium compositor; the web content's GL path is governed only by the
// --use-gl/--use-angle flags (absent here = Chromium's own default). Kept at
// opengl (no spaces -- "KEY = val" would set a malformed var and do nothing).
//@ pragma Env QT_QUICK_BACKEND=software
// //@ pragma Env QSG_RHI_BACKEND=vulkan
//
// Flags: gpu-rasterization + ignore-gpu-blocklist keep the hardware path;
// zero-copy shares GPU buffers (the very DMA-BUF path that failed under ANGLE-
// on-Vulkan -- benign on native GL, but the FIRST thing to drop if blank pages
// return); disable-background-timer-throttling + disable-renderer-backgrounding
// + disable-backgrounding-occluded-windows keep the YouTube ad-skip interval
// and the agent hot while backgrounded, and stop an UNMAPPED launcher window
// (hidden while media plays) from being treated as occluded -- that path
// starves segment requests and the audio cuts out once the buffer drains
// (costs a little idle CPU); no-pings drops link beacon tracking;
// renderer-process-limit=2 caps Chromium renderer processes (the main per-tab
// RAM lever). WebGPU: NOT enabled and no longer needed. We investigated it for
// the agent-app's WebLLM "Local" tab (2026-10) and proved Qt WebEngine cannot
// expose a Dawn-backed WebGPU adapter regardless of flags -- it hardcodes
// --in-process-gpu while WebGPU demands an out-of-process GPU service (the
// flag --enable-unsafe-webgpu is necessary but never sufficient; upstream Qt
// has no WebGPU integration through 6.12). The Local/WebLLM tab has since been
// REMOVED from the agent-app; do not re-add the flag until that changes.
// The old "Vulkan probe" log spam came from the
// ANGLE-on-Vulkan path, which we no longer use (native GL). The proxy flag
// (added/removed by `hcproxy enable|disable`, never by hand -- those functions
// grep quickshell/launcher/shell.qml for the exact Chromium flag spelling, so
// do NOT quote that literal here) routes
// websearch through the opt-in hcproxy
// (its lifecycle is tied to the websearch toggle in LauncherWindow.qml
// -- see proxyOptIn; run `hcproxy disable` to strip the flag and stop the
// launcher managing it).
// CPU-saver bundle (Chromium 140 base): the block below turns off the always-on
// background services that burn CPU/network in an idle web view (component
// updater, domain reliability, sync, crashpad, client-side phishing + safe-
// browsing prefetch, translate, cast discovery, optimization hints, back/forward
// cache). None of them touch the launcher's web/agent tabs. --num-raster-threads=1
// caps CPU-side raster (GPU raster stays on). --disable-gpu-shader-disk-cache
// was DROPPED: it forced a shader recompile on every load (real CPU cost) for
// negligible disk savings. The three --disable-background*/--disable-renderer-
// backgrounding flags stay - they DO cost idle CPU, but keep the YouTube ad-skip
// interval, the agent, and buffered media alive while the window is hidden.
// IntensiveWakeUpThrottling is ALSO disabled: it throttles chained background
// timers after ~5 min even with --disable-background-timer-throttling, which
// would stall the ad-skip / keep-alive intervals once the launcher stays hidden.
// --autoplay-policy=no-user-gesture-required lets buffered media resume/start
// while hidden without a fresh user gesture. Neither adds idle CPU.
// SafeBrowsing is intentionally left ON (security); add it to --disable-features
// only if you accept that trade-off. Confirm the flags reached a live renderer:
//   tr '\0' '\n' < /proc/$(pgrep -f "type=renderer")/cmdline | grep -- --enable-gpu
// Chromium flags Env pragma moved to quickshell/launcher/shell.qml with the
// detached launcher process; hcproxy edits that file now.
// --use-gl=angle --use-angle=gl --num-raster-threads=1
// (CDP is now permanent on loopback port 9222: the agent's live web-preview
//  tools (local_runtime/cdp_client.py) drive the canvas preview iframe through
//  it. bar/scripts/webtest/ still works for manual forensics against that port.)

// ── Qt logging filter (keep errors, drop benign chatter) ────────────────────
// qt.svg: Humanity icon theme probing a printer.svg that isn't installed.
// qt.qpa.services: duplicate portal app-ID registration under our Wayland setup.
// scene: the launcher-tab FileView read (a transient /run IPC file that is
//   unlinked right after each read, so "File does not exist" is expected) and
//   the compositor's occasional null-texture debug. None are actionable.
// *.debug=false drops DEBUG lines (e.g. "Compositor returned null texture").
// NOTE: the two "MESA-INTEL: Ivy Bridge Vulkan support is incomplete" lines come
// straight from Mesa to stderr (not a Qt category) so QT_LOGGING_RULES cannot
// filter them; they are harmless and unrelated to the GL compositing path.
//@ pragma Env QT_LOGGING_RULES=*.debug=false;qt.svg.enabled=false;qt.qpa.services.enabled=false;scene.enabled=false

// ── Thread-count trim (QML scene graph + Mesa) ─────────────────────────────
// Two knobs that cut 10 idle threads from this process with no functional
// change:
//
//  QSG_RENDER_LOOP=basic is explicitly DISABLED: in QtQuick on Wayland,
//  the basic render loop starves inactive or secondary layer surfaces
//  (shell mode left & right islands, dock), causing dynamic width changes
//  (module padding, workspace additions, updates scan, launched apps)
//  to freeze until mouse pointer hover delivers an event. Threaded render
//  loop (Qt default) commits frames smoothly across all layer surfaces.
//
//  GALLIUM_THREADPOOL=0 — caps Mesa's llvmpipe worker pool (no hardware DRI
//  driver is mapped in this process). Chromium's own GPU pipeline is
//  untouched. - currently disabled. 
//
//  NOT possible: QT_QUICK_BACKEND=software — it kills QtWebEngine rendering
//  (blank web/agent tabs; the web view compositor requires the accelerated
//  scene graph) and the variable is process-wide with no per-window override,
//  so bar/dock cannot be software while the launcher stays GL. The remaining
//  ~23 "qs:gdrv0" threads are Mesa per-context threaded drivers — one per
//  live QQuickWindow's EGL context — and are the price of the GL backend
//  unless the launcher is split into a separate qs process.

pragma ComponentBehavior: Bound

import QtQuick
import QtCore
import Quickshell
import Quickshell.Wayland
import Quickshell.Io
import Quickshell.Hyprland

ShellRoot {
    id: root

    // Boot (or reboot) the detached web popup (web-shell.qml -> WebPopup.qml).
    // This is the single owner of the web-shell process lifecycle, reused for both
    // the session preload (force=false, reload-aware) and the idle reclaim
    // (force=true, from the _webReclaimWatch below). Sequence mirrors the launcher
    // preload above: reset the sync file atomically, then -- only when the source
    // QML changed since it booted (or force) -- TERM, wait, KILL -9, wait, then
    // `qs -n`. With the parent dead its QtWebEngineProcess helpers orphan to PID 1,
    // so the `-P 1` reaper (missing from the old inline block) now actually reaps
    // them -- the same "kill THEN reap" order that makes it effective. exec qs -n is
    // no-duplicate, so it's idempotent with HCCWebState.open()'s revive if the user
    // re-toggles ON mid-reclaim.
    function _launchWebShell(force) {
        Quickshell.execDetached(["bash", "-c",
            "S=\"${XDG_RUNTIME_DIR:-/tmp}/hyprcandy-web-sync.json\"; " +
            "printf '{\"visible\":false,\"activeTab\":\"websearch\",\"lastTab\":\"websearch\",\"query\":\"\"}' > \"$S.tmp\" && mv -f \"$S.tmp\" \"$S\"; " +
            "rm -f \"${XDG_RUNTIME_DIR:-/tmp}/hyprcandy-web-reclaim\"; " +
            "L=\"$HOME/.config/quickshell/bar/web-shell.qml\"; " +
            "W=\"$HOME/.config/quickshell/bar/WebPopup.qml\"; " +
            "find_web() { for p in $(pgrep -x qs 2>/dev/null); do [ -r \"/proc/$p/cmdline\" ] && tr '\\0' ' ' < \"/proc/$p/cmdline\" | grep -q 'web-shell\\.qml' && echo \"$p\"; done; }; " +
            "PID=\"$(find_web | head -1)\"; " +
            (force ? "" : "if [ -n \"$PID\" ] && [ ! \"$L\" -nt \"/proc/$PID\" ] && [ ! \"$W\" -nt \"/proc/$PID\" ]; then exit 0; fi; ") +
            "for p in $(find_web); do kill \"$p\" 2>/dev/null || true; done; " +
            "for _ in $(seq 1 30); do [ -z \"$(find_web)\" ] && break; sleep 0.1; done; " +
            "for p in $(find_web); do kill -9 \"$p\" 2>/dev/null || true; done; " +
            "for _ in $(seq 1 20); do [ -z \"$(find_web)\" ] && break; sleep 0.1; done; " +
            "pkill -u \"$(id -u)\" -P 1 -f '[Q]tWebEngineProcess' 2>/dev/null || true; " +
            "exec qs -n -p \"$L\""])
    }

    // ── Idle web-shell reclaim watcher ──────────────────────────────────────
    // WebPopup.qml touches hyprcandy-web-reclaim (a fresh `date +%s%N` nonce) when
    // BOTH feature tabs are toggled OFF and the popup has just hidden. Quickshell
    // watches the directory, so onLoaded may re-deliver an unchanged (stale) nonce;
    // dedup on it so we reboot only on a genuinely new request. _launchWebShell(true)
    // deletes the marker at the top of its run, which re-triggers this with empty
    // text -- the `n &&` guard ignores it. The web-shell process can't kill its own
    // GL context, so the bar (the process owner) performs the kill+reap+re-preload.
    property string _lastWebReclaimNonce: ""
    property FileView _webReclaimWatch: FileView {
        path: (Quickshell.env("XDG_RUNTIME_DIR") || "/tmp") + "/hyprcandy-web-reclaim"
        watchChanges: true
        onFileChanged: reload()
        onLoaded: {
            const n = text().trim()
            if (n && n !== root._lastWebReclaimNonce) {
                root._lastWebReclaimNonce = n
                root._launchWebShell(true)
            }
        }
    }

    // Sync settings after Config initializes, and seed the qt6ct icon theme
    // so the watcher below never sees a false "first change" on startup.
    Component.onCompleted: {
        if (Config._settings) Config._settings.sync()
        // Warm the persisted installed-packages index so the launcher Packages
        // tab has instant first availability (loads the cache, then refreshes).
        PackagesIndex.ensureStartupScan()
        // Instantiate the events store so its reminder timer runs for the bar's
        // lifetime (fires notify-send even while the Events popup is closed).
        EventsState.init()
        // Resolve distro identity + brand logo once at boot so the ControlCenter
        // bar button, dock start badge and System tab render without a flash.
        DistroState.refresh()
        // Ensure the detached launcher process (bar/launcher-shell.qml) is up at
        // session start and after every bar reload, WITHOUT forcing a reboot on a
        // plain reload. Booting the launcher costs ~6-8s (quickshell indexes the
        // whole bar/ QML tree + enumerates desktop entries), so the old kill-and-
        // restart-every-time made the FIRST toggle after any reload wait that long.
        // Now: reset the sync file to visible:false (atomic, so both processes agree
        // and inotify always has a live file), then -- if a launcher `qs` process is
        // already running AND its own sources (launcher-shell.qml / LauncherWindow.qml)
        // are not newer than its start time -- leave it alive for an instant toggle.
        // Note: match ONLY `qs` processes (never bare `pgrep -f`), otherwise `pgrep`
        // self-matches this `bash -c` wrapper and exits early without launching!
        // Only when it is absent, or those sources changed since it booted, do we
        // force-kill (TERM then KILL, waiting until the slate is clean) and start fresh.
        Quickshell.execDetached(["bash", "-c",
            "S=\"${XDG_RUNTIME_DIR:-/tmp}/hyprcandy-launcher-sync.json\"; " +
            "printf '{\"visible\":false,\"activeTab\":\"launcher\",\"lastTab\":\"launcher\",\"iconMode\":\"emoji\"}' > \"$S.tmp\" && mv -f \"$S.tmp\" \"$S\"; " +
            "L=\"$HOME/.config/quickshell/bar/launcher-shell.qml\"; " +
            "W=\"$HOME/.config/quickshell/bar/LauncherWindow.qml\"; " +
            "find_launcher() { for p in $(pgrep -x qs 2>/dev/null); do [ -r \"/proc/$p/cmdline\" ] && tr '\\0' ' ' < \"/proc/$p/cmdline\" | grep -q 'launcher-shell\\.qml' && echo \"$p\"; done; }; " +
            "PID=\"$(find_launcher | head -1)\"; " +
            "if [ -n \"$PID\" ] && [ ! \"$L\" -nt \"/proc/$PID\" ] && [ ! \"$W\" -nt \"/proc/$PID\" ]; then exit 0; fi; " +
            "for p in $(find_launcher); do kill \"$p\" 2>/dev/null || true; done; " +
            "for _ in $(seq 1 30); do [ -z \"$(find_launcher)\" ] && break; sleep 0.1; done; " +
            "for p in $(find_launcher); do kill -9 \"$p\" 2>/dev/null || true; done; " +
            "for _ in $(seq 1 20); do [ -z \"$(find_launcher)\" ] && break; sleep 0.1; done; " +
            "pkill -u \"$(id -u)\" -P 1 -f '[Q]tWebEngineProcess' 2>/dev/null || true; " +
            "exec qs -n -p \"$L\""])

        // ── Preload the detached web popup (web-shell.qml -> WebPopup.qml) ──
        // Mirrors the Control Center preload (Loader active:true below): boot the
        // popup process once at session start so the SUPER+SPACE / WebBtn / keybind
        // toggle maps the surface instantly instead of waiting on a cold `qs -n`
        // process boot (QML tree index + window creation). This adds NO bar-process
        // memory: WebPopup.qml is instantiated only by web-shell.qml's own Loader,
        // never here. While hidden the web-shell process stays cheap too -- the
        // QtWebEngine profile lives in an inert Component (created only on first tab
        // use) and no pooled views exist, so Chromium does not boot until shown.
        // Reload-aware like the launcher: keep a live instance unless web-shell.qml /
        // WebPopup.qml changed since it booted, then TERM/KILL to a clean slate and
        // relaunch. Match ONLY `qs` processes so pgrep never self-matches this bash.
        // Preload / idle-reclaim launch lives in root._launchWebShell() (defined
        // above); force=false here keeps the reload-aware boot-once-at-login path,
        // and the same routine is reused with force=true by _webReclaimWatch.
        root._launchWebShell(false)
        // Re-arm the reclaim watcher against the (possibly stale) marker left over
        // from a previous session so a lingering nonce can't fire a surprise
        // relaunch right after boot.
        root._webReclaimWatch.reload()
    }

    // ── Cava hot-reload via /tmp/qs-cava-size ─────────────────────────────
    //  Write a new integer bar-count to this file to hot-reload cava at the
    //  new width without a manual restart.  Example:
    //      echo "30" > /tmp/qs-cava-size
    //  Flow: file changes → reload() re-reads it → onLoaded parses the int →
    //  saves to Settings → Quickshell.reload(false) restarts QML + cava fresh.
    //  The  n === Config.cavaWidth  guard prevents an infinite reload loop
    //  (after reload the file still holds the same value but Config is already
    //  initialised from the persisted setting, so the guard exits early).
    Process {
        id: cavaSizeWatch
        command: ["bash", "-c",
            "F=/tmp/qs-cava-size; " +
            "LOCK=/tmp/qs-cava-size.lock; " +
            "exec 200>\"$LOCK\"; " +
            "if ! flock -n 200; then exit 0; fi; " +
            "CHILD=''; trap '[ -n \"$CHILD\" ] && kill \"$CHILD\" 2>/dev/null; exit 0' EXIT TERM INT; " +
            "while true; do " +
            "  if [ -f \"$F\" ]; then " +
            "    inotifywait -q -e modify,close_write \"$F\" 2>/dev/null & CHILD=$!; wait \"$CHILD\" 2>/dev/null || sleep 1; CHILD=''; " +
            "    [ -f \"$F\" ] && cat \"$F\"; " +
            "  else " +
            "    inotifywait -q -e create -m /tmp --include 'qs-cava-size' 2>/dev/null & CHILD=$!; wait \"$CHILD\" 2>/dev/null || sleep 2; CHILD=''; " +
            "  fi; " +
            "done"]
        stdout: SplitParser {
            splitMarker: "\n"
            onRead: function(line) {
                const raw = line.trim()
                if (!raw) return
                const n = parseInt(raw, 10)
                if (isNaN(n) || n < 1 || n > 300) return
                if (n === Config.cavaWidth) return
                Config.cavaWidth = n
                Config._settings.setValue("cavaWidth", n)
                Config._settings.sync()
                Quickshell.reload(false)
            }
        }
        Component.onCompleted: running = true
    }

    // ── License gate: auto-open CC on activation tab when not activated ──────
    // Short delay lets the bar fully render before the CC appears, so the
    // user sees the bar briefly before the activation prompt slides in.
    Timer {
        id: _licStartupTimer
        interval: 800
        repeat: false
        running: !LicenseState.activated
        onTriggered: {
            if (!LicenseState.activated) ControlCenterState.toggle()
        }
    }

    // ── Optional popup overlays (loaded on demand) ─────────────────────────
    Loader { active: LicenseState.activated && VolumePopupState.visible;   source: "VolumePopup.qml"   }
    Loader { active: LicenseState.activated && NetworkPopupState.visible;  source: "NetworkPopup.qml"  }
    Loader { active: LicenseState.activated && CalendarPopupState.visible; source: "CalendarPopup.qml" }
    Loader { active: LicenseState.activated && (ClockPopupState.visible || ClockPopupState.widgetVisible); source: "ClockPopup.qml" }
    Loader { active: LicenseState.activated && (MediaPlayerPopupState.visible || MediaPlayerPopupState.widgetVisible); source: "MediaPlayerPopup.qml" }
    // Wrapped in a Loader so wallpaper changes can fully destroy+recreate
    // it, forcing Qt to re-apply the new QT color palette for native menus.
    property bool _sysTrayActive: true
    Loader {
        active: root._sysTrayActive
        source: "SysTrayPopup.qml"
    }
    // Quickshell-styled tray context menu (replaces the native Qt menu that
    // QsMenuAnchor produced). Created on demand when a tray icon is right-
    // clicked; reads TrayMenuState for the menu handle + anchor position.
    Loader {
        active: LicenseState.activated && TrayMenuState.visible
        source: "TrayMenuPopup.qml"
    }
    UpdatesPopup {}

    // Live icon-theme updates are handled in place by IconThemeState (no window
    // teardown/relaunch for DesktopLayer or DockWindow).

    // ── Wallpaper color watcher — reload SysTray for QT native menu colors ── 
    // pywal writes ~/.cache/wal/colors-hyprland.conf on every wallpaper change.
    // Toggling _sysTrayActive destroys and recreates SysTrayPopup so Qt picks
    // up the new palette for its native right-click popup menus.
    FileView {
        path: StandardPaths.writableLocation(StandardPaths.HomeLocation).toString().replace(/^file:\/\//, "")
              + "/.cache/wal/colors-hyprland.conf"
        watchChanges: true
        onFileChanged: {
            root._sysTrayActive = false
            _sysTrayRestartTimer.restart()
        }
    }
    Timer {
        id: _sysTrayRestartTimer
        interval: 500
        repeat:   false
        onTriggered: root._sysTrayActive = true
    }

    // Kept mounted across icon theme changes — IconThemeState refreshes icon
    // paths in place without tearing down DesktopLayer or DockWindow.
    Loader {
        active: true
        source: "DesktopLayer.qml"
    }

    // ── qs dock (GJS hyprcandydock port) — one instance per screen ────────
    Loader {
        id: dockLoader
        active: DockState.visible
        sourceComponent: Variants {
            model: Quickshell.screens
            DockWindow {
                required property var modelData
                screen: modelData
            }
        }
    }

    // ── qs app launcher — detached process (qs -n -p launcher-shell.qml) ───
    // LauncherWindow.qml now runs in its own process (see
    // bar/launcher-shell.qml) so web/agent crashes or reloads never
    // take the bar down. HCCLauncherState syncs visibility/tabs through a
    // runtime file, so the IPC handlers below and DockWindow's reveal
    // coordination keep working unchanged. Autostart lives in the root
    // Component.onCompleted above — a second one here would be a duplicate
    // property assignment and abort the whole config.
    // UI-parity contract formerly carried by the legacy LauncherState singleton
    // (since removed): opening the launcher clears transient toasts (the bar
    // process owns them).
    Connections {
        target: HCCLauncherState
        function onOpened() {
            NotificationsState.dismissTransientToasts()
            HCCWebState.close()
        }
    }

    // Web popup (websearch/workspace) — detached process (qs -n -p web-shell.qml).
    // Same UI-parity contract as the launcher: opening it clears transient toasts
    // (the bar owns them) and dismisses the launcher, since both are Top-layer
    // surfaces and an Exclusive (launcher) + OnDemand (web) keyboard grab should
    // never be held at once.
    Connections {
        target: HCCWebState
        function onOpened() {
            NotificationsState.dismissTransientToasts()
            HCCLauncherState.close()
        }
    }

    // Control Center stays preloaded (matches shell-old.qml) so opening it is instant.
    Loader { id: controlCenterLoader; active: true; asynchronous: !ControlCenterState.visible; source: "ControlCenterPopup.qml" }
    // ── On-demand heavy popups (unload after close animation completes) ────
    Timer {
        id: _smUnloadGrace
        interval: 300
        repeat: false
        onTriggered: if (typeof gc === "function") gc()
    }
    Timer {
        id: _menuUnloadGrace
        interval: 300
        repeat: false
        onTriggered: if (typeof gc === "function") gc()
    }
    Connections {
        target: SystemMonitorPopupState
        function onVisibleChanged() {
            if (SystemMonitorPopupState.visible || SystemMonitorPopupState.widgetVisible) _smUnloadGrace.stop()
            else _smUnloadGrace.restart()
        }
        function onWidgetVisibleChanged() {
            if (SystemMonitorPopupState.visible || SystemMonitorPopupState.widgetVisible) _smUnloadGrace.stop()
            else _smUnloadGrace.restart()
        }
    }
    Connections {
        target: StartMenuState
        function onMenuVisibleChanged() {
            if (StartMenuState.menuVisible) _menuUnloadGrace.stop()
            else _menuUnloadGrace.restart()
        }
    }
    Loader { active: LicenseState.activated && (WeatherPopupState.visible || WeatherPopupState.widgetVisible); source: "WeatherPopup.qml" }
    Loader {
        id: sysmonLoader
        active: LicenseState.activated && (SystemMonitorPopupState.visible || SystemMonitorPopupState.widgetVisible || _smUnloadGrace.running)
        source: "SystemMonitorPopup.qml"
    }
    Loader { active: LicenseState.activated && (NotificationsState.historyVisible || NotificationsState.toastStackAlive); source: "NotificationsPopup.qml" }
    Loader {
        id: startMenuLoader
        active: StartMenuState.menuVisible || _menuUnloadGrace.running
        source: "StartMenuPopup.qml"
    }
    Loader { active: LicenseState.activated && ScreenshotPopupState.visible; source: "ScreenshotPopup.qml" }
    Loader { active: LicenseState.activated && RecorderPopupState.visible; source: "RecorderPopup.qml" }
    Loader { active: LicenseState.activated && CaptureMenuState.visible; source: "CaptureMenuPopup.qml" }
    Loader { active: WorkspacesPopupState.visible; source: "WorkspacesPopup.qml" }
    Loader { active: WorkspacesPopupState.tileTooltipVisible; source: "WorkspaceTileTooltip.qml" }
    Loader { active: BarTipState.visible; source: "BarTipWindow.qml" }

    // ── Idle-inhibitor anchor — always mapped so the Wayland protocol object
    //    survives bar autohide (bar.visible = false unmaps the bar surface).
    InhibitorAnchor {}

    // ── Smooth pre-lock blur transition overlay ─────────────────────────────
    LockTransitionOverlay {}


    // ── One bar instance per monitor ────────────────────────────────────────
    Variants {
        id: barVariants
        model: Quickshell.screens
        Bar {
            required property var modelData
            screen: modelData
        }
    }

    // ── IPC handlers (callable via: qs ipc call bar <fn>) ──────────────────
    IpcHandler {
        target: "bar"

        // Popup toggles — all gated on activation
        function toggleVolume()         { if (LicenseState.activated) VolumePopupState.toggle() }
        function toggleNetwork()        { if (LicenseState.activated) NetworkPopupState.toggle() }
        function toggleCalendar()       { if (LicenseState.activated) CalendarPopupState.toggle() }
        function toggleSystemMonitor()  { if (LicenseState.activated) SystemMonitorPopupState.toggle() }
        function toggleWeatherPopup()   { if (LicenseState.activated) WeatherPopupState.toggle() }

        // Cycle bar position: top → right → bottom → left → top
        // Affects all bar instances on the focused monitor
        function cyclePosition() {
            const order = ["top", "right", "bottom", "left"]
            const cur   = Config.barPosition
            const next  = order[(order.indexOf(cur) + 1) % order.length]
            Config.barPosition = next
        }

        // Jump to a specific position
        function setPosition(pos: string) { Config.barPosition = pos }

        // Toggle bar mode: "bar" (blur) ↔ "island" (0.4 solid)
        function toggleMode() {
            Config.barMode = Config.barMode === "bar" ? "island" : "bar"
        }
        function setMode(m: string) { Config.barMode = m }

        // Toggle visibility on focused monitor. Uses _manualHidden so the
        // edge hotspot stays armed (matching the right-click Hide menu).
        function toggleVisibility() {
            for (let i = 0; i < barVariants.instances.length; i++) {
                const b = barVariants.instances[i]
                if (Hyprland.monitorFor(b.screen)?.id === Hyprland.focusedMonitor?.id) {
                    if (b._altHidden) b._altHidden = false
                    else b._manualHidden = !b._manualHidden
                }
            }
        }

        // Workspace icon mode: "number" | "icon"
        function setWsIconMode(m: string) { Config.wsIconMode = m }
        function cycleWsIconMode() {
            const modes = ["number", "icon"]
            Config.wsIconMode = modes[(modes.indexOf(Config.wsIconMode) + 1) % modes.length]
        }

        // Control-center glyph
        function setCcGlyph(g: string) { Config.ccGlyph = g }

        // Module visibility toggles
        function toggleCava()          { Config.showCava          = !Config.showCava }
        function toggleWeather()       { Config.showWeather       = !Config.showWeather }
        function toggleBattery()       { Config.showBattery       = !Config.showBattery }
        function toggleMediaPlayer()   { Config.showMediaPlayer   = !Config.showMediaPlayer }
        function toggleIdleInhibitor() { Config.showIdleInhibitor = !Config.showIdleInhibitor }
        function toggleTray()          { Config.showTray          = !Config.showTray }
        function toggleWindow()        { Config.showWindow        = !Config.showWindow }

        // Cava hot-reload — equivalent to writing /tmp/qs-cava-size but callable
        // directly via IPC:  qs ipc call bar reloadCava
        // Useful after manually updating Config.cavaWidth from another tool.
        function reloadCava() { Quickshell.reload(false) }

        // Control center toggle
        function refreshDesktop() { DesktopPinnedState.forceRefresh() }
        function toggleControlCenter() { ControlCenterState.toggle() }

        // Notifications toggle — gated on activation
        function toggleNotifications() { if (LicenseState.activated) NotificationsState.toggle() }
        function openNotifications()   { if (LicenseState.activated) NotificationsState.open() }
        function closeNotifications()  { if (LicenseState.activated) NotificationsState.close() }
        function dndToggle()           { if (LicenseState.activated) NotificationsState.dndToggle() }
        function dndOn()               { if (LicenseState.activated) NotificationsState.dndOn() }
        function dndOff()              { if (LicenseState.activated) NotificationsState.dndOff() }

        // Start menu — ungated so network/bluetooth always accessible pre-activation
        function toggleStartMenu() { StartMenuState.toggle() }
        function openStartMenu()   { StartMenuState.open() }
        function closeStartMenu()  { StartMenuState.close() }
        // Capture menu (Screenshot / Recorder chooser)
        function toggleCaptureMenu() { if (LicenseState.activated) CaptureMenuState.toggle() }
        function toggleCapture()     { if (LicenseState.activated) CaptureMenuState.toggle() }
        // Screenshot
        function toggleScreenshot() { if (LicenseState.activated) ScreenshotPopupState.toggle() }
        // Recorder
        function toggleRecorder()   { if (LicenseState.activated) (RecorderPopupState.isRecording ? RecorderPopupState.stopRecording() : RecorderPopupState.toggle()) }

        // ── qs dock + launcher (GJS hyprcandydock port) ───────────────────
        // Toggle dock on the focused monitor through DockWindow.setShown(), which
        // reads dock.visible rather than only the flag, so the edge strip stays armed.
        // The fallback used to be DockState.toggle(): the loader has no instances while
        // the icon-theme churn destroys the dock, so the keybind pressed in that window
        // persisted Config.dockVisible=false — a hidden dock with no hotspot and no way
        // back but the Control Center.
        function toggleDock() {
            if (!DockState.visible) { DockState.open(); return }
            const variants = dockLoader.item
            const inst = variants && variants.instances ? variants.instances : []
            if (!inst.length) return
            const focused = Hyprland.focusedMonitor?.id
            let hit = false
            for (let i = 0; i < inst.length; i++) {
                if (Hyprland.monitorFor(inst[i].screen)?.id !== focused) continue
                inst[i].setShown(!inst[i].visible)
                hit = true
            }
            // Nothing matched (focus held by a layer surface, or an output retrain after
            // DPMS): act on the first dock instead of looking dead.
            if (!hit) inst[0].setShown(!inst[0].visible)
        }

        // Read-only: which hide mechanism is holding the dock away, and is the
        // reveal strip armed? A property rather than a function because this qs
        // build drops IpcHandler return values: qs ipc prop get bar dockDebug.
        readonly property string dockDebug: {
            const variants = dockLoader.item
            const inst = variants && variants.instances ? variants.instances : []
            let s = `dockVisible=${DockState.visible} iconTheme=${IconThemeState.theme} iconEpoch=${IconThemeState.epoch}`
                  + ` focusedMonitor=${Hyprland.focusedMonitor?.id} instances=${inst.length}`
            for (let i = 0; i < inst.length; i++) {
                const d = inst[i]
                s += ` | ${d.screen.name}: visible=${d.visible} manual=${d._manualHidden}`
                   + ` autohide=${d._ahEnabled}/${d._ahHidden} hotspot=${d.hotspotVisible}`
                   + ` fullscreen=${d._fullscreen} monitor=${Hyprland.monitorFor(d.screen)?.id}`
            }
            return s
        }
        function openDock()            { DockState.open() }
        function closeDock()           { DockState.close() }
        function setDockPosition(pos: string) { DockState.setPosition(pos) }
        function cycleDockPosition()   { DockState.cyclePosition() }
        function toggleLauncher()      { if (LicenseState.activated) HCCLauncherState.toggle() }
        // Toggle launcher visibility (custom.lua SUPER+A)
        function openLauncher() { if (!LicenseState.activated) return; HCCLauncherState.toggle() }
        function closeLauncher()       { HCCLauncherState.close() }

        // ── Launcher sub-tab toggles (hyprviz.lua keybinds) ────────────────
        // Open a specific tab; pressing again while that tab is already shown
        // closes the launcher (toggle feel for picker-style binds).
        function launcherTab(tab: string) {
            if (!LicenseState.activated) return
            if (HCCLauncherState.visible && HCCLauncherState.activeTab === tab)
                HCCLauncherState.close()
            else
                HCCLauncherState.open(tab)
        }
        // Icons tab with an Emojis/Glyphs sub-mode (mode: emoji|glyphs vs nerd).
        function launcherIcons(mode: string) {
            if (!LicenseState.activated) return
            const want = (mode === "nerd" || mode === "glyph" || mode === "glyphs") ? "nerd" : "emoji"
            if (HCCLauncherState.visible && HCCLauncherState.activeTab === "emoji"
                    && HCCLauncherState.iconMode === want)
                HCCLauncherState.close()
            else
                HCCLauncherState.openIcons(mode)
        }

        // ── Detached Productivity popup (websearch + workspace) toggles ──────
        // SUPER+SPACE toggles the whole popup; CTRL+SHIFT+5/6 open a specific tab
        // (websearch / agent) and close it when that tab is already showing, so the
        // binds feel toggle-style like the launcher's launcherTab. Routes through
        // HCCWebState, which also revives the detached web-shell process if it died.
        function toggleProductivity()  { if (LicenseState.activated) HCCWebState.toggle() }
        function productivityTab(tab: string) {
            if (!LicenseState.activated) return
            if (HCCWebState.visible && HCCWebState.activeTab === tab)
                HCCWebState.close()
            else
                HCCWebState.open(tab)
        }

        // Desktop icon layer visibility — flips the same Config.desktopVisible
        // the CC Hyprland tab "Show Icons" pill binds, so the two stay in sync.
        function toggleDesktopIcons() { Config.desktopVisible = !Config.desktopVisible }
    }
}
