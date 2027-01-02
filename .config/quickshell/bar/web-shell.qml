//@ pragma UseQApplication
//@ pragma Env QT_QPA_PLATFORMTHEME=qt6ct
//@ pragma Env QT_QUICK_CONTROLS_STYLE=Basic
//@ pragma Env QS_NO_RELOAD_POPUP=1
// MALLOC_CONF is NOT set here: jemalloc reads it in its pre-main constructor, so a
// quickshell runtime `//@ pragma Env` is too late to reach it. It's set at execve via
// hl.env("MALLOC_CONF", ...) in ~/.config/hypr/hyprviz.lua, which the web popup inherits
// from the bar (its parent). Note QtWebEngine tabs are Chromium/PartitionAlloc in
// separate renderer processes and are unaffected by MALLOC_CONF.

// ── Detached web popup process (qs -n -p <this file>) ──────────────────────
// Hosts WebPopup.qml (the websearch + workspace/agent tabs) in its OWN process,
// split out of the launcher so QtWebEngine/Chromium's resident floor is fully
// reclaimable: this process boots lazily on first open and Qt.quit()'s itself on
// idle, releasing all Chromium helpers WITHOUT ever rebooting the (now web-free,
// software-backend) launcher. This file lives IN bar/ on purpose: quickshell
// blackholes Loader/import URLs that escape the config directory, and with
// `qs -p` the config scope is this file's directory — so WebPopup.qml, its
// singleton neighbours (bar/qmldir) and its scripts all resolve exactly as they
// did inside the launcher, with no symlinks or copies to ship.
// Cross-process contracts:
//   * HCCWebState syncs visible/activeTab/query through a runtime JSON file
//     (hyprcandy-web-sync.json), so bar IPC (the left-island WebBtn + custom.lua
//     keybinds) and the launcher's "search the web" handoff keep working.
//   * Config/Theme are the same singleton QML files; Theme watches its color
//     files and Config watches its QSettings backing file.
// Unlike the launcher, this file uses the OpenGL backend (QtWebEngine needs GL)
// and carries the full QTWEBENGINE_CHROMIUM_FLAGS bundle.
//
// ── WebEngine GPU / hardware-acceleration policy ───────────────────────────
// Moved verbatim from launcher-shell.qml when websearch/workspace detached:
// quickshell qputenv()s these Env pragmas at process start — BEFORE QtWebEngine
// spawns its GPU/WebProcess children — so the children inherit them.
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
// an UNMAPPED window from being treated as occluded; no-pings drops link beacon
// tracking; renderer-process-limit caps Chromium renderer processes; js-flags
// max-old-space-size bounds the per-renderer V8 heap so GC (and PartitionAlloc's
// madvise purge) runs sooner — the closest runtime analog to jemalloc's decay
// knobs, since PartitionAlloc has no MALLOC_CONF equivalent.
// WebGPU: NOT enabled (Qt WebEngine cannot expose a Dawn-backed adapter; the
// Local/WebLLM tab was removed from the agent-app).
// NOTE on --no-zygote: do NOT add it. Chromium aborts the web process when the
// zygote is disabled while its sandbox is on ("Zygote cannot be disabled if
// sandbox is enabled. Use --no-zygote together with --no-sandbox"), which kills
// this shell on launch. The only way to make --no-zygote run is --no-sandbox, and
// that drops per-renderer sandbox isolation for arbitrary web content -- not worth
// it. A lingering QtWebEngineProcess (--type=zygote) after both tabs close is
// harmless; the intermittent unpainted WebEngineView on re-toggle is the known
// stale-GL-context case, handled by the idle reclaim/restart rather than a flag.
// The proxy flag (added/removed by `hcproxy enable|disable`, never by hand --
// those functions grep THIS file for the exact Chromium flag spelling, so do
// NOT quote that literal here) routes websearch through the opt-in hcproxy
// (its lifecycle is tied to the websearch toggle in WebPopup.qml -- see
// proxyOptIn; run `hcproxy disable` to strip the flag).
// CPU-saver bundle (Chromium 140 base): turns off the always-on background
// services that burn CPU/network in an idle web view; --num-raster-threads=1
// caps CPU-side raster (GPU raster stays on). Ad/tracker blocking is handled
// entirely by the injected adblock/sabrkill user scripts plus the opt-in hcproxy
// (python-adblock) MITM layer -- no QtWebEngine extension system is used.
//@ pragma Env QT_QUICK_BACKEND=opengl
//@ pragma Env QTWEBENGINE_CHROMIUM_FLAGS=--renderer-process-limit=1 --js-flags=--max-old-space-size=256 --enable-gpu-rasterization --enable-accelerated-video-decode --enable-features=VaapiVideoDecodeLinuxGL,VaapiVideoDecoder,CanvasOopRasterization --ignore-gpu-blocklist --num-raster-threads=1 --disk-cache-size=1 --media-cache-size=1 --disable-background-networking --disable-component-update --disable-client-side-phishing-detection  --disable-domain-reliability --disable-features=Translate,MediaRouter,OptimizationHints,OptimizationGuideModelDownloading,NetworkTimeServiceQuerying,BackForwardCache,AutofillServerCommunication,InterestFeedContentSuggestions,DownloadPreview,IntensiveWakeUpThrottling --disable-default-apps --disable-sync --disable-breakpad --no-service-autorun --disable-background-timer-throttling --disable-renderer-backgrounding --disable-backgrounding-occluded-windows --no-pings --autoplay-policy=no-user-gesture-required --remote-debugging-port=9222 --proxy-server=http://127.0.0.1:8888 --proxy-bypass-list=127.0.0.1,localhost,accounts.google.com,*.accounts.google.com
//@ pragma Env QT_LOGGING_RULES=*.debug=false;qt.svg.enabled=false;qt.qpa.services.enabled=false;scene.enabled=false

pragma ComponentBehavior: Bound

import QtQuick
import QtCore
import Quickshell
import Quickshell.Io

// ShellRoot (not Item): a plain Item root makes quickshell spawn an implicit
// blank default top-level window at process start; ShellRoot hosts the loader
// and watchers without creating any window of its own (same as launcher-shell).
ShellRoot {
    id: root

    // ── The web popup window ───────────────────────────────────────────────
    // Persistent for this process's lifetime; the process itself is reclaimed
    // on idle (see the reclaim in WebPopup.qml), so "hide" here just maps the
    // surface away while Chromium stays warm for an instant reopen within the
    // same session.
    Loader { id: webPopupLoader; active: true; source: "WebPopup.qml" }
}
