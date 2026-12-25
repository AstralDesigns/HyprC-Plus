//@ pragma UseQApplication
//@ pragma Env QT_QPA_PLATFORMTHEME=qt6ct
//@ pragma Env QT_QUICK_CONTROLS_STYLE=Basic
//@ pragma Env QS_NO_RELOAD_POPUP=1

// ── Detached launcher process (qs -n -p <this file>) ───────────────────────
// Hosts LauncherWindow.qml in its OWN process so web/agent crashes or reloads
// never take the bar down. This file lives IN bar/ on purpose: quickshell
// blackholes Loader/import URLs that escape the config directory, and with
// `qs -p` the config scope is this file's directory — so LauncherWindow.qml,
// its singleton neighbours (bar/qmldir) and its scripts all resolve exactly
// as they did inside the bar process, with no symlinks or copies to ship.
// Cross-process contracts:
//   * HCCLauncherState syncs visible/tab/iconMode through a runtime JSON file,
//     so bar IPC (custom.lua keybinds) and DockWindow reveal coordination keep
//     working without edits.
//   * Config/Theme are the same singleton QML files; Theme watches its color
//     files and Config watches its QSettings backing file, so border width /
//     border color / background stay identical to the bar popups live.
// The bar process autostarts this file with `qs -n` (no-duplicate) unless an
// instance is already running; HCCLauncherState.open() revives it the same way.
//
// ── WebEngine GPU / hardware-acceleration policy ───────────────────────────
// Moved verbatim from bar/shell.qml when the launcher detached: quickshell
// qputenv()s these Env pragmas at process start — BEFORE QtWebEngine spawns
// its GPU/WebProcess children — so the children inherit them.
// GL backend: NATIVE OpenGL (user-chosen 2026-10, verified rendering fine).
//   !! If blank pages / context-lost ever come back, re-add `--use-gl=angle
//   --use-angle=gl` to the flags line below -- that is the known-good fix. !!
// QSG_RHI_BACKEND controls Qt's OWN scene graph (the QML layer), NOT the
// Chromium compositor; kept at opengl (no spaces -- "KEY = val" would set a
// malformed var and do nothing).
// Flags: gpu-rasterization + ignore-gpu-blocklist keep the hardware path;
// zero-copy shares GPU buffers; disable-background-timer-throttling +
// disable-renderer-backgrounding + disable-backgrounding-occluded-windows keep
// the YouTube ad-skip interval and the agent hot while backgrounded, and stop
// an UNMAPPED launcher window from being treated as occluded; no-pings drops
// link beacon tracking; renderer-process-limit caps Chromium renderer
// processes. WebGPU: NOT enabled (Qt WebEngine cannot expose a Dawn-backed
// adapter; the Local/WebLLM tab was removed from the agent-app).
// The proxy flag (added/removed by `hcproxy enable|disable`, never by hand --
// those functions grep THIS file for the exact Chromium flag spelling, so do
// NOT quote that literal here) routes websearch through the opt-in hcproxy
// (its lifecycle is tied to the websearch toggle in LauncherWindow.qml
// -- see proxyOptIn; run `hcproxy disable` to strip the flag and stop the
// launcher managing it).
// CPU-saver bundle (Chromium 140 base): turns off the always-on background
// services that burn CPU/network in an idle web view; --num-raster-threads=1
// caps CPU-side raster (GPU raster stays on). Ad/tracker blocking is handled
// entirely by the injected adblock/sabrkill user scripts plus the opt-in hcproxy
// (python-adblock) MITM layer -- no QtWebEngine extension system is used.
//@ pragma Env QT_QUICK_BACKEND=opengl
//@ pragma Env QTWEBENGINE_CHROMIUM_FLAGS=--renderer-process-limit=1 --enable-gpu-rasterization --ignore-gpu-blocklist --num-raster-threads=1 --disk-cache-size=1 --media-cache-size=1 --disable-background-networking --disable-component-update --disable-domain-reliability --disable-sync --disable-breakpad --no-service-autorun --disable-client-side-phishing-detection --disable-default-apps --disable-features=Translate,MediaRouter,OptimizationHints,OptimizationGuideModelDownloading,NetworkTimeServiceQuerying,BackForwardCache,AutofillServerCommunication,InterestFeedContentSuggestions,DownloadPreview,IntensiveWakeUpThrottling --disable-background-timer-throttling --disable-renderer-backgrounding --disable-backgrounding-occluded-windows --no-pings --autoplay-policy=no-user-gesture-required --remote-debugging-port=9222 --proxy-server=http://127.0.0.1:8888 --proxy-bypass-list=127.0.0.1,localhost
//@ pragma Env QT_LOGGING_RULES=*.debug=false;qt.svg.enabled=false;qt.qpa.services.enabled=false;scene.enabled=false

pragma ComponentBehavior: Bound

import QtQuick
import QtCore
import Quickshell
import Quickshell.Io

// ShellRoot (not Item): a plain Item root makes quickshell spawn an implicit
// blank default top-level window at process start; ShellRoot hosts the loader
// and watchers without creating any window of its own (same as bar/shell.qml).
ShellRoot {
    id: root

    // ── qt6ct icon_theme watcher — kill+restart on theme change ────────────
    // Mirror of bar/shell.qml: only restarts when icon_theme actually changes,
    // not on every qt6ct.conf write, so app icons re-resolve via
    // Quickshell.iconPath against the new theme. The reload briefly reboots
    // the web view — acceptable, same trade-off as the dock.
    property bool   _desktopActive:   true
    property string _lastIconTheme:   ""

    FileView {
        id: qt6ctWatch
        path: StandardPaths.writableLocation(StandardPaths.HomeLocation).toString().replace(/^file:\/\//, "") + "/.config/qt6ct/qt6ct.conf"
        watchChanges: true
        onFileChanged: reload()
        onLoaded: {
            const match = text().match(/^icon_theme\s*=\s*(.+)$/m)
            const theme = match ? match[1].trim() : ""
            if (theme === "" || theme === root._lastIconTheme) return
            root._lastIconTheme = theme
            _desktopHide.restart()
        }
        Component.onCompleted: {
            // Seed _lastIconTheme at startup so the first read never triggers a restart
            reload()
        }
    }

    Timer {
        id: _desktopHide
        interval: 3000
        repeat:   false
        onTriggered: {
            root._desktopActive = false
            _desktopRestartTimer.restart()
        }
    }
    Timer {
        id: _desktopRestartTimer
        interval: 300
        repeat:   false
        onTriggered: root._desktopActive = true
    }

    // ── The launcher window ────────────────────────────────────────────────
    // Persistent across hide/show (gated on _desktopActive, not on launcher
    // visibility): the single shared WebEngineView stays alive so web-search
    // and agent pages keep running instead of reloading. Backend warm-up is
    // deferred to the window's first show (see LauncherWindow), so an
    // always-loaded window never starts docker/uvicorn while shut.
    // Same-directory source: this file lives in bar/, so the component dir
    // of LauncherWindow.qml is bar/ itself — singletons via bar/qmldir and
    // Config.barDir script paths resolve unchanged.
    Loader { id: launcherLoader; active: root._desktopActive; source: "LauncherWindow.qml" }
}