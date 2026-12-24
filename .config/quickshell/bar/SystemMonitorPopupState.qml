pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Io

QtObject {
    id: root
    property bool visible: false
    // Mutual exclusion in every bar mode, not only fused (FusedPopups.closeOtherPanels).
    // A pinned monitor widget coexists, so widgetVisible never announces.
    onVisibleChanged: if (visible) FusedPopups.closeOtherPanels("sysmon")
    property bool widgetVisible: false
    property int widgetX: Quickshell.screens[0] ? Math.round((Quickshell.screens[0].width - 226) / 2) : 674
    property int widgetY: Quickshell.screens[0] ? (Quickshell.screens[0].height - 500) / 2 : 350

    function toggle() { root.visible = !root.visible }
    function open()   { root.visible = true  }
    function close()  { root.visible = false }

    function toggleWidget() { root.widgetVisible = !root.widgetVisible }
    function closeWidget()  { root.widgetVisible = false }

    // One-shot NPU scan trigger for other surfaces (e.g. Control Center Info)
    // that want the NPU list without opening the monitor popup/widget.
    function refreshNpus() { if (!npuScanProc.running) npuScanProc.running = true }

    // ── NPU Listing Support ───────────────────────────────────────────────
    property var npus: []
    readonly property bool hasNpu: npus.length > 0

    readonly property var _npuScanProc: Process {
        id: npuScanProc
        property var _buf: []
        command: ["bash", "-c",
            "for dev in /sys/class/accel/accel*; do " +
            "  [ -d \"$dev\" ] || continue; " +
            "  pci=$(cat \"$dev/device/address\" 2>/dev/null); " +
            "  name=\"\"; " +
            "  [ -n \"$pci\" ] && name=$(lspci -D -s \"$pci\" 2>/dev/null | sed 's/.*: //'); " +
            "  [ -z \"$name\" ] && name=$(cat \"$dev/device/product_name\" 2>/dev/null); " +
            "  drv=$(readlink -f \"$dev/device/driver\" 2>/dev/null | grep -oE '[^/]+$'); " +
            "  [ -z \"$name\" ] && name=${drv:-NPU}; " +
            "  busy=$(cat \"$dev/device/busy_percent\" \"$dev/device/npu_busy_percent\" 2>/dev/null | head -1); " +
            "  [ -z \"$busy\" ] && busy=0; " +
            // Optional NPU temperature: accel devices exposing an hwmon temp1
            // (some Intel/Qualcomm NPUs) get a second dial sector; those that
            // don't keep 0 and the NPU stays a single util arc.
            "  temp=0; for hw in \"$dev\"/device/hwmon/hwmon*/; do [ -f \"${hw}temp1_input\" ] && temp=$(<\"${hw}temp1_input\") && break; done; " +
            "  printf 'NPU:%s§%s§%s§%s\\n' \"$drv\" \"$name\" \"$busy\" \"$temp\"; " +
            "done; " +
            "lspci -D -d ::1200 2>/dev/null | while read -r line; do " +
            "  pci=$(echo \"$line\" | awk '{print $1}'); " +
            "  pname=$(echo \"$line\" | sed 's/.*: //'); " +
            "  printf 'PCI_NPU:%s§%s§0§0\\n' \"$pci\" \"$pname\"; " +
            "done; " +
            "lspci -D 2>/dev/null | grep -iE 'VPU|NPU|AI Boost|Neural' | while read -r line; do " +
            "  pci=$(echo \"$line\" | awk '{print $1}'); " +
            "  pname=$(echo \"$line\" | sed 's/.*: //'); " +
            "  printf 'PCI_NPU:%s§%s§0§0\\n' \"$pci\" \"$pname\"; " +
            "done;"
        ]
        running: false
        stdout: SplitParser {
            splitMarker: "\n"
            onRead: function(l) { if (l.trim() !== "") npuScanProc._buf.push(l.trim()) }
        }
        onRunningChanged: if (running) _buf = []
        onExited: {
            let found = []
            let seen = {}
            // Condense verbose lspci descriptions to the marketing name held
            // in the last bracket group (pci.ids style); fall back to vendor
            // phrase stripping when unbracketed. Consumers truncate for their
            // own labels (monitor gauge, CC Info card elide), so no slicing
            // here. Mirrors the GPU cleaning in ControlCenterPopup.
            function _short(raw) {
                const s = (raw || "").trim()
                if (s === "") return "NPU"
                const groups = s.match(/\[([^\]]+)\]/g)
                const last = groups && groups.length ? groups[groups.length - 1].slice(1, -1) : ""
                if (last && !/^[0-9a-f]{4}:[0-9a-f]{4}$/i.test(last)
                    && !/^(AMD|ATI|AMD\/ATI|Intel|NVIDIA|Apple|VIA|Silicon|SMC)$/i.test(last)) return last
                return s
                    .replace(/\s*\((?:rev|if)[^)]*\)/gi, "")
                    .replace(/Advanced Micro Devices(?:[,.]?\s*(?:Inc\.?|\[[^\]]*\]))+/gi, "")
                    .replace(/Intel\s+Corporation\s*/i, "")
                    .replace(/NVIDIA\s+Corporation\s*/i, "")
                    .replace(/Apple\s+Inc\.?\s*/i, "")
                    .replace(/\s+/g, " ").trim() || s
            }
            for (const l of npuScanProc._buf) {
                if (l.startsWith("NPU:")) {
                    const parts = l.slice(4).split("§")
                    const drv  = parts[0] || "NPU"
                    const name = parts[1] || drv
                    const pct  = parseInt(parts[2]) || 0
                    const temp = Math.round((parseInt(parts[3]) || 0) / 1000) || 0
                    if (!seen[name]) {
                        seen[name] = true
                        found.push({ name: _short(name), driver: drv, pct: Math.max(0, Math.min(100, pct)), temp })
                    }
                } else if (l.startsWith("PCI_NPU:")) {
                    const parts = l.slice(8).split("§")
                    const pci  = parts[0]
                    const name = parts[1] || "NPU"
                    if (!seen[name] && !seen[pci]) {
                        seen[name] = true
                        seen[pci] = true
                        found.push({ name: _short(name), driver: "pci", pct: 0 })
                    }
                }
            }
            root.npus = found
            npuScanProc._buf = []
        }
    }

    // One-shot per activation: the NPU list is static hardware identity (two
    // full lspci bus walks + per-line forks) — re-running it on a 3s timer
    // burned CPU and kept PCI devices awake for nothing. Dynamic telemetry
    // lives in the popup's single btop-cadence (2s) sweep; refreshNpus()
    // covers on-demand rescans from other surfaces.
    readonly property var _pollTimer: Timer {
        interval: 0
        repeat: false
        running: root.visible || root.widgetVisible
        triggeredOnStart: true
        onTriggered: if (!npuScanProc.running) npuScanProc.running = true
    }
}
