//@ pragma UseQApplication
//@ pragma Env QT_QPA_PLATFORMTHEME=qt6ct
//@ pragma Env QT_QUICK_CONTROLS_STYLE=Basic
//@ pragma Env QS_NO_RELOAD_POPUP=1
// MALLOC_CONF is NOT set here: jemalloc reads it in its pre-main constructor, so a
// quickshell runtime `//@ pragma Env` is too late to reach it. It's set at execve via
// hl.env("MALLOC_CONF", ...) in ~/.config/hypr/hyprviz.lua, which the launcher inherits
// from the bar (its parent). Note QtWebEngine tabs are Chromium/PartitionAlloc in
// separate renderer processes and are unaffected by MALLOC_CONF.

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
// ── Rendering backend ──────────────────────────────────────────────────────
// The launcher no longer hosts QtWebEngine: the websearch + workspace tabs moved
// to the detached Productivity popup (bar/web-shell.qml), which carries its own
// QTWEBENGINE_CHROMIUM_FLAGS bundle. With no Chromium GPU/WebProcess children to
// feed, the launcher renders its QML scene graph through Qt's software rasteriser
// (QT_QUICK_BACKEND=software): it frees the GPU and sidesteps the stale-GL-context
// blank-view class of bugs entirely. MALLOC_CONF is still set at execve (see top).
//@ pragma Env QT_QUICK_BACKEND=software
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

    // ── The launcher window ────────────────────────────────────────────────
    // Persistent across hide/show AND icon-theme changes: IconThemeState
    // refreshes app icon paths in place so the single shared WebEngineView
    // stays alive without tearing down or reloading web-search/agent pages.
    // Backend warm-up is deferred to the window's first show (see
    // LauncherWindow), so an always-loaded window never starts docker/uvicorn
    // while shut.
    // Same-directory source: this file lives in bar/, so the component dir
    // of LauncherWindow.qml is bar/ itself — singletons via bar/qmldir and
    // Config.barDir script paths resolve unchanged.
    Loader { id: launcherLoader; active: true; source: "LauncherWindow.qml" }
}