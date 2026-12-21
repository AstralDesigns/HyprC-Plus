pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts
import QtQuick.Controls
import Quickshell
import Quickshell.Wayland
import Quickshell.Hyprland
import Quickshell.Io

// ─────────────────────────────────────────────────────────────────────────────
//  SystemMonitorPopup — Quickshell native system monitor
//
//  Layout  : 5 gauges per row  (88 × 5 + 8 × 4 gaps + 16 × 2 margins = 504 px)
//
//  GPU     : Discovered by iterating card*/device/driver symlinks.
//            NVIDIA via nvidia-smi. AMD/Intel via sysfs.
//            iGPU shown always (alongside dGPU). dGPU always shown.
//            Heuristics: Intel 00:02.0 → iGPU; AMD APU codenames → iGPU.
//            GPUBUSY lines use a dedicated separator (§) to avoid colon
//            collisions in GPU names from lspci.
// ─────────────────────────────────────────────────────────────────────────────

// Left-click → top-layer popup. Right-click → bottom-layer draggable widget.
Item {
    id: scope

    readonly property bool _active: SystemMonitorPopupState.visible || SystemMonitorPopupState.widgetVisible

    // ── Data ──────────────────────────────────────────────────────────────
    property real   _cpu:       0
    property real   _ram:       0
    property real   _ramUsed:   0
    property real   _ramTotal:  0
    property real   _temp:      0
    property bool   _tempOk:    false
    property string _tempSrc:   ""
    property real   _swap:      0
    property real   _swapUsed:  0
    property real   _swapTotal: 0
    property bool   _swapOk:    false
    property var    _gpus:      []
    property bool   _hasBat:    false
    property real   _batPct:    0
    property string _batStatus: ""
    property string _uptime:    "--"
    property string _load:      "--"
    property var    _prevCpu:   null
    // Set true after the first successful _parse(); gates the popup enter-animation
    // so dials never appear empty. Resets when popup/widget both go inactive.
    property bool   _hasData:   false

    on_ActiveChanged: {
        // Fresh activation (neither widget nor popup was already running) — reset
        // so the popup waits for the first data batch before animating in.
        if (_active && !SystemMonitorPopupState.widgetVisible) _hasData = false
    }

    // ── Helpers ───────────────────────────────────────────────────────────
    function _fmtBytes(b) {
        if (b <= 0) return "0 B"
        const k = 1024, s = ["B","KB","MB","GB","TB"]
        const i = Math.min(Math.floor(Math.log(b) / Math.log(k)), 4)
        return parseFloat((b / Math.pow(k, i)).toFixed(1)) + " " + s[i]
    }
    // Compact VRAM pair for the GPU dial sub-line ("10M/2.0G"): no space and
    // single-letter units so it fits the 82px ring interior.
    function _fmtVram(u, t) {
        const g = 1073741824, m = 1048576
        const f = function(v) { return v >= g ? (v / g).toFixed(1) + "G" : Math.round(v / m) + "M" }
        return f(u) + "/" + f(t)
    }
    function _fmtUptime(sec) {
        const d = Math.floor(sec / 86400)
        const h = Math.floor((sec % 86400) / 3600)
        const m = Math.floor((sec % 3600) / 60)
        return d > 0 ? d+"d "+h+"h "+m+"m" : h > 0 ? h+"h "+m+"m" : m+"m"
    }
    // Clamp a device name to `n` chars, appending an ellipsis when truncated
    // so shortened GPU/NPU names read clearly instead of cutting off mid-word.
    function _trunc(s, n) {
        if (!s) return ""
        return s.length > n ? s.slice(0, n) + "\u2026" : s
    }
    // Short vendor label for a GPU dial's arc-gap text (preferred over the raw
    // driver name). Derived from the driver/type field so it stays stable even
    // when the lspci product name is empty.
    function _vendor(g) {
        const t = (g && g.type ? g.type : "").toLowerCase()
        if (t === "nvidia" || t === "nouveau") return "NVIDIA"
        if (t === "amdgpu" || t === "radeon")  return "AMD"
        if (t === "i915"   || t === "xe")       return "Intel"
        if (t === "vc4"    || t === "v3d")      return "Broadcom"
        if (t === "panfury" || t === "lima")    return "Arm"
        // Unknown driver: fall back to a truncated product name, else the driver.
        return g && g.name ? _trunc(g.name, 8) : _trunc(t, 8)
    }

    // Rank a temperature source for the single CPU "Temp" gauge, mirroring how
    // CoolerControl enumerates EVERY hwmon chip + label instead of trusting one
    // thermal_zone. Higher wins; -1 = not a CPU sensor (GPU / NVMe / Wi-Fi), so
    // those never leak into the CPU readout. This is what stops us from missing
    // coretemp/k10temp/zenpower package temps that have no matching thermal_zone.
    function _cpuTempScore(src, label) {
        const s = (src || "").toLowerCase(), lb = (label || "").toLowerCase()
        // Dedicated x86 CPU die chips (k10temp/zenpower usually have no thermal_zone)
        if (s === "coretemp" || s === "amdcpu" || s === "zenpower" ||
            s === "k10temp"  || s === "cpu_thermal" || s === "socinfo") {
            if (lb.includes("package") || lb.includes("physical") ||
                lb === "tctl" || lb === "tdie") return 100
            if (lb.includes("core")) return 90
            return 88
        }
        // Apple SMC (applesmc): temperatures are 4-char codes. TC* = CPU, PC* =
        // CPU proximity, CC* = CPU core; everything else (TG* GPU, TB* battery,
        // TN* chipset, TV* video, TW* wireless, …) is rejected so it never
        // masquerades as the CPU readout.
        if (s === "applesmc") {
            if (lb.startsWith("tc") || lb.startsWith("pc") || lb.startsWith("cc")) return 94
            return -1
        }
        if (s === "x86_pkg_temp") return 96
        // ARM / embedded SoC packages: cpu-thermal, soc_thermal, cpu0_temp, …
        if (s.includes("cpu") || s.includes("pkg") || s.includes("soc")) return 86
        if (s === "acpitz") return 40            // legacy ACPI fallback, lowest
        return -1
    }

    // ── Poller ────────────────────────────────────────────────────────────
    // Notes on separator choice:
    //   ZONE lines use | between type and value — zone type strings never
    //   contain | but may contain spaces/colons (e.g. "acpi_tz0").
    //   GPUBUSY lines use § (U+00A7) as field separator — GPU names from
    //   lspci often contain colons, so : cannot be used safely here.
    //   BAT/NET/UPTIME/LOAD use : with fields that never contain colons.
    Process {
        id: sysProc
        property var _buf: []

        command: ["bash", "-c",
            // ── CPU ──
            "IFS= read -r l < /proc/stat && printf '%s\\n' \"$l\";" +
            // ── Memory (builtin read loop — no grep fork per tick) ──
            "while read -r k v _; do case \"$k\" in MemTotal:|MemAvailable:|SwapTotal:|SwapFree:) printf '%s %s kB\\n' \"$k\" \"$v\";; esac; done < /proc/meminfo;" +
            // ── Thermal zones (separator | avoids colon issues in zone names) ──
            "for z in /sys/class/thermal/thermal_zone*/; do" +
            " tf=\"${z}temp\"; [ -f \"$tf\" ] || continue;" +
            " t=$(<\"$tf\"); y=$(<\"${z}type\");" +
            " [ -n \"$t\" ] && printf 'ZONE:%s|%s\\n' \"$y\" \"$t\";" +
            " done;" +
            // ── hwmon chips: the CoolerControl-style sweep ──
            // CPU package/die temps (coretemp / k10temp / zenpower) are often
            // exposed ONLY here, never as a thermal_zone. Emit one line per
            // temp sensor: HWMON:chip|label|millidegrees.
            "for h in /sys/class/hwmon/hwmon*/; do" +
            " [ -d \"$h\" ] || continue;" +
            " nf=\"${h}name\"; [ -f \"$nf\" ] || continue; cn=$(<\"$nf\");" +
            " [ -n \"$cn\" ] || continue;" +
            // GPU chips are read ONLY in the per-card section below (awake-gated):
            // touching their hwmon here would runtime-resume a suspended dGPU
            // on every tick, burning power and showing phantom GPU activity.
            " case \"$cn\" in amdgpu|radeon|nouveau) continue;; esac;" +
            " for t in \"${h}\"temp*_input; do" +
            "   [ -f \"$t\" ] || continue;" +
            "   v=$(<\"$t\"); [ -n \"$v\" ] || continue;" +
            "   b=${t##*/}; b=${b%_input};" +
            "   lf=\"${h}${b}_label\"; lb=\"\"; [ -f \"$lf\" ] && lb=$(<\"$lf\");" +
            "   printf 'HWMON:%s|%s|%s\\n' \"$cn\" \"$lb\" \"$v\";" +
            " done;" +
            " done;" +
            // ── NVIDIA ──
            "command -v nvidia-smi >/dev/null 2>&1 &&" +
            " nvidia-smi --query-gpu=utilization.gpu,name,temperature.gpu --format=csv,noheader,nounits 2>/dev/null" +
            " | while IFS=, read pct name temp; do printf 'NVIDIA:%s:%s:%s\\n' \"${pct// /}\" \"${name# }\" \"${temp// /}\"; done;" +
            // ── AMD / Intel: uevent discovery (builtin reads, no forks) ──
            // Separator § (never appears in lspci GPU names or driver names).
            // DRIVER + PCI_SLOT_NAME come from one uevent read (replaces the
            // readlink/address forks). Product name / iGPU heuristics / lspci
            // fallback are static: QML caches them per PCI address and resolves
            // missing names with a ONE-SHOT lspci call, never per tick.
            "for dp in /sys/class/drm/card*/device/driver; do" +
            " [ -L \"$dp\" ] || continue;" +
            " _t=${dp%/driver}; _t=${_t%/device}; card=${_t##*/};" +
            " _d=/sys/class/drm/$card/device;" +
            " drv=\"\"; pci=\"\";" +
            " while IFS='=' read -r k v; do" +
            "   case \"$k\" in DRIVER) drv=$v;; PCI_SLOT_NAME) pci=$v;; esac;" +
            " done < \"$_d/uevent\";" +
            " case \"$drv\" in amdgpu|radeon|i915|xe) ;; *) continue ;; esac;" +
            " pname=\"\"; [ -f \"$_d/product_name\" ] && pname=$(<\"$_d/product_name\");" +
            // Runtime-PM gate: reading busy/hwmon/VRAM on a suspended dGPU
            // runtime-resumes it (power + util spike every poll). runtime_status
            // is safe to read; when suspended emit zeros + susp=1 and let QML
            // reuse the cached VRAM/temp from the last awake cycle.
            " st=\"\"; [ -f \"$_d/power/runtime_status\" ] && st=$(<\"$_d/power/runtime_status\");" +
            " busy=0; vu=\"\"; vt=\"\"; gtemp=0; gw=0; susp=0;" +
            " if [ \"$st\" = suspended ]; then susp=1; else" +
            // Utilization, vendor-generic: any driver exposing gpu_busy_percent
            // (amdgpu incl. APUs, radeon, nouveau) wins; EOPNOTSUPP -> 0 (btop).
            // i915/xe expose no busy file: frequency ratio (actual busy freq
            // preferred over requested cur). VRAM is NOT a utilization proxy.
            "   busy=\"\"; [ -f \"$_d/gpu_busy_percent\" ] && busy=$(<\"$_d/gpu_busy_percent\" 2>/dev/null);" +
            "   if [ -z \"$busy\" ]; then" +
            "     ca=\"\"; cm=\"\";" +
            "     [ -f \"/sys/class/drm/$card/gt_act_freq_mhz\" ] && ca=$(<\"/sys/class/drm/$card/gt_act_freq_mhz\");" +
            "     [ -z \"$ca\" ] && [ -f \"/sys/class/drm/$card/gt_cur_freq_mhz\" ] && ca=$(<\"/sys/class/drm/$card/gt_cur_freq_mhz\");" +
            "     [ -f \"/sys/class/drm/$card/gt_max_freq_mhz\" ] && cm=$(<\"/sys/class/drm/$card/gt_max_freq_mhz\");" +
            "     [ -n \"$ca\" ] && [ -n \"$cm\" ] && [ \"$cm\" -gt 0 ] 2>/dev/null && busy=$(( ca * 100 / cm ));" +
            "   fi;" +
            "   [ -z \"$busy\" ] && busy=0;" +
            "   [ \"$busy\" -gt 100 ] 2>/dev/null && busy=100;" +
            "   [ -f \"$_d/mem_info_vram_total\" ] && vt=$(<\"$_d/mem_info_vram_total\");" +
            "   [ -f \"$_d/mem_info_vram_used\" ] && vu=$(<\"$_d/mem_info_vram_used\");" +
            // Temperature: prefer labelled edge then junction across ALL
            // temp*_input of this card's hwmon; watts from power1_* (µW).
            // Cadence-gated ($1 = hw): hwmon/power reads exit gfxoff / runtime-
            // suspend, so while the board is idle they ride every 5th tick
            // (10s) instead of every poll; busy boards read live each tick.
            // Skipped ticks emit 0 and QML reuses the cached temp/watts.
            "   if [ \"$1\" = hw ] || [ \"$busy\" -gt 0 ] 2>/dev/null; then" +
            "   gedge=0; gjunc=0;" +
            "   for hw in $_d/hwmon/hwmon*/; do" +
            "     [ -d \"$hw\" ] || continue;" +
            "     [ \"$gw\" -eq 0 ] && [ -f \"${hw}power1_input\" ] && gw=$(<\"${hw}power1_input\");" +
            "     [ \"$gw\" -eq 0 ] && [ -f \"${hw}power1_average\" ] && gw=$(<\"${hw}power1_average\");" +
            "     for t in \"$hw\"temp*_input; do" +
            "       [ -f \"$t\" ] || continue;" +
            "       raw=$(<\"$t\"); [ -n \"$raw\" ] || continue;" +
            "       [ \"$gtemp\" -eq 0 ] && gtemp=$raw;" +
            "       b=${t##*/}; b=${b%_input}; lf=\"${hw}${b}_label\"; lb=\"\"; [ -f \"$lf\" ] && lb=$(<\"$lf\");" +
            "       case \"$lb\" in *[Ee]dge*) gedge=$raw;; *[Jj]unction*) gjunc=$raw;; esac;" +
            "     done;" +
            "   done;" +
            "   [ \"$gjunc\" -ne 0 ] && gtemp=$gjunc;" +
            "   [ \"$gedge\" -ne 0 ] && gtemp=$gedge;" +
            "   fi;" +
            " fi;" +
            // Emit: drv§pname§busy§gtemp§vu§vt§gw§pci§susp (no instantaneous
            // MHz — btop-style power/VRAM/temp are the dial telemetry).
            " printf 'GPUBUSY:%s§%s§%s§%s§%s§%s§%s§%s§%s\\n' \"$drv\" \"$pname\" \"$busy\" \"$gtemp\" \"$vu\" \"$vt\" \"$gw\" \"$pci\" \"$susp\";" +
            " done;" +
            // ── Battery ──
            "for b in /sys/class/power_supply/BAT* /sys/class/power_supply/bat*; do" +
            " [ -d \"$b\" ] || continue;" +
            " cf=\"$b/capacity\"; [ -f \"$cf\" ] || continue; cap=$(<\"$cf\");" +
            " sf=\"$b/status\"; sta=\"\"; [ -f \"$sf\" ] && sta=$(<\"$sf\");" +
            " [ -n \"$cap\" ] && printf 'BAT:%s:%s\\n' \"$cap\" \"$sta\" && break;" +
            " done;" +
            // ── Uptime / Load ──
            "read ut _ < /proc/uptime && printf 'UPTIME:%s\\n' \"$ut\";" +
            "read la _ < /proc/loadavg && printf 'LOAD:%s\\n' \"$la\"",
            "sh", sysProc._hw
        ]
        // "hw" = this tick may read GPU hwmon/power (every 5th tick while
        // idle, every tick while busy); set by the poll Timer below.
        property string _hw: "hw"
        running: false

        stdout: SplitParser {
            splitMarker: "\n"
            onRead: function(l) { if (l.trim() !== "") sysProc._buf.push(l.trim()) }
        }
        onRunningChanged: if (running) _buf = []
        onExited: function() {
            scope._parse(sysProc._buf.slice())
            sysProc._buf = []
        }
    }

    function _parse(lines) {
        let mi = {}
        let tempBest = 0, tempOk = false, tempScore = -1, tempSrc = ""
        let gpus  = []
        let foundBat = false

        for (const l of lines) {
            // ── CPU ──
            if (l.startsWith("cpu ")) {
                const p = l.split(/\s+/)
                const idle = parseInt(p[4]) + parseInt(p[5])
                let total = 0
                for (let i = 1; i <= 8 && i < p.length; i++) total += parseInt(p[i]) || 0
                if (_prevCpu) {
                    const dt = total - _prevCpu.total, di = idle - _prevCpu.idle
                    if (dt > 0) _cpu = (dt - di) / dt
                }
                _prevCpu = { total, idle }
                continue
            }

            // ── Memory (/proc/meminfo lines: "Key: NNN kB") ──
            const mm = l.match(/^(\w+):\s*(\d+)\s*kB/)
            if (mm) { mi[mm[1]] = parseInt(mm[2]) * 1024; continue }

            // ── Thermal zones (format: ZONE:type|millidegrees) ──
            if (l.startsWith("ZONE:")) {
                const bar = l.indexOf("|")
                if (bar < 0) continue
                const ty = l.slice(5, bar).toLowerCase()
                const v  = parseInt(l.slice(bar + 1)) / 1000
                const s  = _cpuTempScore(ty, "")
                if (s > tempScore && v > 0 && v < 150) {
                    tempScore = s; tempBest = v; tempOk = true; tempSrc = ty
                }
                continue
            }

            // ── hwmon chips (format: HWMON:chip|label|millidegrees) ──
            if (l.startsWith("HWMON:")) {
                const r = l.slice(6)
                const a = r.indexOf("|"); const b = r.indexOf("|", a + 1)
                if (a < 0 || b < 0) continue
                const chip  = r.slice(0, a).toLowerCase()
                const label = r.slice(a + 1, b)
                const v     = parseInt(r.slice(b + 1)) / 1000
                const s     = _cpuTempScore(chip, label.toLowerCase())
                if (s > tempScore && v > 0 && v < 150) {
                    tempScore = s; tempBest = v; tempOk = true
                    tempSrc = label ? label : chip
                }
                continue
            }

            // ── NVIDIA (format: NVIDIA:pct:name:temp) ──
            if (l.startsWith("NVIDIA:")) {
                const rest = l.slice(7)
                const parts = rest.split(":")
                const pct  = parseInt(parts[0]) || 0
                // name may contain colons — rejoin everything between index 1 and last
                const temp = parseInt(parts[parts.length - 1]) || 0
                const name = parts.slice(1, parts.length - 1).join(":")
                              .replace(/NVIDIA\s*GeForce\s*/i, "").replace(/\s+\(.*\)$/, "").trim().slice(0, 14)
                gpus.push({ name: name || "NVIDIA", pct: Math.max(0, pct), temp, type: "nvidia", isIgpu: false })
                continue
            }

            // ── AMD/Intel (GPUBUSY:drv§pname§busy§gtemp§vu§vt§gw§pci§susp) ──
            if (l.startsWith("GPUBUSY:")) {
                const inner = l.slice(8)  // strip "GPUBUSY:"
                const p     = inner.split("§")
                if (p.length < 9) continue
                const drv  = p[0] || ""
                const key  = p[7] || drv
                const susp = p[8] === "1"
                const st   = _gpuStatic[key] || (_gpuStatic[key] = {})
                // Static identity: sysfs product_name, else a ONE-SHOT lspci
                // resolve cached per PCI address (never re-run per tick).
                const rawName = p[1] || st.name || ""
                if (!p[1] && !st.name && !st.pending) { st.pending = true; _queueGpuName(key) }
                // Clean verbose vendor prefixes from lspci names.
                // IMPORTANT: apply cleaning only to rawName; the fallback drv
                // (e.g. 'amdgpu') must NOT be cleaned — regexes like /\bAMD/i
                // would match 'amd' inside 'amdgpu' and corrupt it to 'gpu'.
                const cleanedName = rawName
                    .replace(/Advanced Micro Devices[^,]*,?\s*/i, "")
                    .replace(/\bAMD\s+/i, "")           // 'AMD Radeon' → 'Radeon'; won't match 'amdgpu'
                    .replace(/ATI(\s+Technologies\s+Inc\.?)?\s*/i, "")
                    .replace(/Intel\s+Corporation\s*/i, "")
                    .replace(/\bIntel\s+/i, "")          // requires trailing space — won't match mid-word
                    .replace(/\[([^\]]+)\]/g, "$1")
                    .replace(/\s+/g, " ").trim()
                const name = (cleanedName.slice(0, 14) || drv.slice(0, 14) || "GPU")
                let pct  = parseInt(p[2]) || 0
                let temp = Math.round(parseInt(p[3]) / 1000) || 0
                let vu   = parseInt(p[4]) || 0
                let vt   = parseInt(p[5]) || 0
                let watts = (parseInt(p[6]) || 0) / 1e6
                if (susp) {
                    // Suspended board: sensors are unreadable without waking
                    // it; reuse last awake VRAM/temp/watts, zero the util.
                    pct = 0; temp = st.temp || 0; vu = st.vu || 0; vt = st.vt || 0
                    watts = st.watts || 0
                } else {
                    // Idle-gated ticks emit 0 for temp/watts: keep the last
                    // real reading so the dial never flickers to empty.
                    if (temp > 0) st.temp = temp; else temp = st.temp || 0
                    if (watts > 0) st.watts = watts; else watts = st.watts || 0
                    st.vu = vu; st.vt = vt
                }
                gpus.push({ name, pct, temp, type: drv, isIgpu: _isIgpu(drv, cleanedName),
                            vramUsed: vu, vramTotal: vt, watts })
                continue
            }

            // ── Battery ──
            if (l.startsWith("BAT:")) {
                const p = l.split(":")
                foundBat = true
                _hasBat  = true
                _batPct  = parseInt(p[1]) || 0
                _batStatus = p[2] || ""
                continue
            }

            if (l.startsWith("UPTIME:")) { _uptime = _fmtUptime(parseFloat(l.slice(7))); continue }
            if (l.startsWith("LOAD:"))   { _load   = parseFloat(l.slice(5)).toFixed(2);  continue }
        }

        // No BAT line this cycle → no battery present
        if (!foundBat) _hasBat = false

        // ── Memory ──
        if (mi.MemTotal) {
            _ramTotal = mi.MemTotal
            _ramUsed  = mi.MemTotal - (mi.MemAvailable || 0)
            _ram      = _ramTotal > 0 ? _ramUsed / _ramTotal : 0
        }
        _swapTotal = mi.SwapTotal || 0
        _swapUsed  = _swapTotal - (mi.SwapFree || 0)
        _swap      = _swapTotal > 0 ? _swapUsed / _swapTotal : 0
        _swapOk    = _swapTotal > 0
        _temp = tempBest; _tempOk = tempOk; _tempSrc = tempSrc

        // ── GPU filter: show ALL GPUs (both iGPU and dGPU) ───────────────
        // iGPU is only hidden when a dGPU is present AND user is on a system
        // where the iGPU is truly just an internal display engine with no
        // independent workload (NVIDIA Optimus pattern). For AMD/Intel combos,
        // show both so the user can see integrated workload separately.
        // Policy: always show dGPUs; show iGPUs always too (both are useful).
        // Order the accelerator dials so any iGPU precedes the dGPU(s); the NPU
        // dial(s) are inserted ahead of all GPUs in GaugesCard._dials.
        gpus.sort((a, b) => (b.isIgpu ? 1 : 0) - (a.isIgpu ? 1 : 0))
        _gpus = gpus
        // Mark data as ready — unlocks the popup enter-animation
        _hasData = true
    }

    // ── Static GPU identity cache (keyed by PCI address) ────────────────────
    // Name / iGPU class never change at runtime; caching them (plus the last
    // awake VRAM/temp for suspended boards) keeps the 2s sweep fork-free and
    // wake-free. lspci runs once per GPU, only when sysfs has no product_name.
    // ({}) not {}: a bare {} after a var binding parses as an empty statement
    // block (undefined), which made _gpuStatic[key] throw and abort every parse.
    property var _gpuStatic: ({})
    property var _nameWait: []
    // iGPU heuristics (ported from the old bash grep forks): Intel i915/xe is
    // integrated unless the name says Arc; AMD APU codenames / integrated
    // Radeon branding mark APUs. Everything else is a dGPU.
    function _isIgpu(drv, name) {
        const n = name || ""
        if (drv === "i915" || drv === "xe")
            return !/\bArc\b|\bAlchemist\b|\bBattlemage\b/i.test(n)
        if (drv === "amdgpu" || drv === "radeon")
            return /Radeon Graphics|RENOIR|CEZANNE|REMBRANDT|RAPHAEL|PHOENIX|BARCELO|MENDOCINO|HAWK.?POINT|STRIX.?POINT|780M|760M|740M|VEGA|Radeon RX Vega [0-9]/i.test(n)
        return false
    }
    function _queueGpuName(key) {
        if (gpuNameProc.running) { _nameWait.push(key); return }
        gpuNameProc._pci = key
        gpuNameProc.running = true
    }
    Process {
        id: gpuNameProc
        property string _pci: ""
        command: ["bash", "-c", "lspci -D -s \"$1\" 2>/dev/null | sed 's/.*: //'", "sh", gpuNameProc._pci]
        stdout: StdioCollector { id: gpuNameOut }
        onExited: {
            const st = scope._gpuStatic[gpuNameProc._pci]
            if (st) { st.name = gpuNameOut.text.trim(); st.pending = false }
            if (scope._nameWait.length) scope._queueGpuName(scope._nameWait.shift())
        }
    }

    // btop cadence: ONE 2s tick for all dynamic telemetry (the old extra 3s
    // NPU walk and 10s GpuState poll are gone). GPU hwmon/power reads ride
    // every 5th tick while the board is idle so gfxoff / runtime-suspend is
    // not exited every poll; busy boards read live.
    property int _tick: 0
    Timer {
        interval: 2000; repeat: true; triggeredOnStart: true
        running: scope._active
        onTriggered: {
            sysProc._hw = (scope._tick % 5 === 0) ? "hw" : "no"
            scope._tick++
            if (!sysProc.running) sysProc.running = true
        }
    }

    // ── Unified dial list ───────────────────────────────────────────────────
    // Single source of truth shared by the popup GaugesCard and the widget's
    // per-dial cards. Order: NPU first, then iGPU before dGPU(s); battery last.
    readonly property var _dials: {
        let list = []
        // Integer-step values: the displayed numbers are whole %/degrees, so
        // feeding the same rounded step to the arc means the 800ms ease only
        // runs when the readout actually changes — not on every poll's
        // fractional jitter (which repainted every canvas at 60fps for nothing).
        // 1. CPU
        list.push({
            value: Math.round(scope._cpu * 100) / 100,
            glyph: "󰻠",
            label: "CPU",
            valStr: Math.round(scope._cpu * 100) + "%",
            sub: "",
            arcColor: Theme.cWc5
        })
        // 2. RAM
        list.push({
            value: Math.round(scope._ram * 100) / 100,
            glyph: "󰍛",
            label: "RAM",
            valStr: Math.round(scope._ram * 100) + "%",
            sub: scope._fmtBytes(scope._ramUsed),
            arcColor: Theme.cWc5
        })
        // 3. Temp
        list.push({
            value: scope._tempOk ? Math.min(Math.round(scope._temp), 100) / 100 : 0,
            glyph: "󰔏",
            label: "Temp",
            valStr: scope._tempOk ? Math.round(scope._temp) + "°" : "N/A",
            sub: "",
            arcColor: scope._tempOk && scope._temp > 80 ? Qt.rgba(1.0, 0.4, 0.2, 1) : Theme.cWc4
        })
        // 4. Swap (if swapOk)
        if (scope._swapOk) {
            list.push({
                value: Math.round(scope._swap * 100) / 100,
                glyph: "\u{F04E1}",   // md-swap_horizontal
                label: "Swap",
                valStr: Math.round(scope._swap * 100) + "%",
                sub: scope._fmtBytes(scope._swapUsed),
                arcColor: Theme.cWc4
            })
        }
        // 5. NPU (from SystemMonitorPopupState.npus)
        for (let i = 0; i < SystemMonitorPopupState.npus.length; i++) {
            const npu = SystemMonitorPopupState.npus[i]
            list.push({
                value: (npu.pct || 0) / 100,
                glyph: "󰧑",
                label: "NPU" + (npu.name ? " " + scope._trunc(npu.name, 8) : ""),
                valStr: (npu.pct || 0) + "%",
                sub: "",
                arcColor: Theme.cWc1
            })
        }
        // 6. GPUs — all detected GPUs shown (iGPU precedes dGPU via _parse sort)
        for (let i = 0; i < scope._gpus.length; i++) {
            const gpu = scope._gpus[i]
            list.push({
                value: (gpu.pct || 0) / 100,
                glyph: gpu.isIgpu ? "󱤓" : "󰢮",
                gapText: scope._vendor(gpu),
                label: (gpu.isIgpu ? "iGPU" : "dGPU") + (gpu.name ? " " + scope._trunc(gpu.name, 8) : ""),
                valStr: (gpu.pct || 0) + "%",
                // btop-style telemetry: VRAM used/total on dGPUs, power draw
                // where a hwmon power channel exists (iGPUs usually have none
                // -> value-only dial). Temp (+ watts alongside VRAM) goes on
                // the second sub-line. No instantaneous MHz readout.
                sub: gpu.vramTotal > 0
                    ? scope._fmtVram(gpu.vramUsed, gpu.vramTotal)
                    : (gpu.watts > 0 ? gpu.watts.toFixed(1) + "W" : ""),
                sub2: (gpu.temp > 0 ? gpu.temp + "°" : "")
                    + (gpu.vramTotal > 0 && gpu.watts > 0 ? " " + gpu.watts.toFixed(1) + "W" : ""),
                arcColor: Theme.cWc3
            })
        }
        // 7. Battery — laptops only; hidden on desktops
        if (scope._hasBat) {
            const bPct = scope._batPct
            const bSta = scope._batStatus
            list.push({
                value: bPct / 100,
                // The arc already encodes charge level, so the gap glyph only
                // signals power state: bolt when plugged/charging, plain battery
                // when discharging, alert battery when very low (<=20%).
                glyph: bSta !== "Discharging" ? "\u{F140C}"
                           : bPct <= 20 ? "\u{F12A1}" : "\u{F0EC3}",
                label: "Battery",
                valStr: bPct + "%",
                arcColor: bPct <= 20 ? Qt.rgba(1.0, 0.3, 0.3, 1) : bSta === "Charging" ? Qt.rgba(0.3, 0.9, 0.5, 1) : Theme.cWc6
            })
        }
        return list
    }

    // ── Arc gauge (popup) — value+sub inside the ring, icon in the bottom gap ─
    // The 270° ring leaves an open gap at the bottom centre; the metric's colored
    // glyph now sits in that gap instead of a separate title row (the "CPU"/"RAM"
    // … labels are gone). GPU dials put a short vendor name (Intel/AMD/NVIDIA) in
    // the gap via `gapText` instead of the glyph. The ring interior carries the
    // primary value large with an optional small secondary line beneath it.
    component ArcGauge: Item {
        id: ag
        property real   value:    0
        property string glyph:    ""
        property string gapText:  ""     // when non-empty, replaces the gap glyph
        property string valStr:   "--"
        property string sub:      ""
        property string sub2:     ""     // second telemetry line (temp / watts)
        property bool   subGlyph: false  // sub is a Nerd-Font icon (battery charge) → bigger + icon font
        property color  arcColor: Theme.cPrimary

        implicitWidth:  96
        implicitHeight: 92

        Behavior on value { NumberAnimation { duration: 800; easing.type: Easing.OutCubic } }

        Canvas {
            id: arcC
            anchors.top: parent.top; anchors.horizontalCenter: parent.horizontalCenter
            width: 90; height: 90

            property real   _v:  ag.value
            property color  _ac: ag.arcColor
            property string _vt: ag.valStr
            property string _sb: ag.sub
            property string _s2: ag.sub2
            property bool   _sg: ag.subGlyph

            on_VChanged:  requestPaint()
            on_AcChanged: requestPaint()
            on_VtChanged: requestPaint()
            on_SbChanged: requestPaint()
            on_S2Changed: requestPaint()
            on_SgChanged: requestPaint()
            Component.onCompleted: requestPaint()

            onPaint: {
                const ctx = getContext("2d")
                ctx.clearRect(0, 0, width, height)
                const cx = width/2, cy = height/2, r = 37, lw = 6
                const S = 0.75*Math.PI, E = 2.25*Math.PI
                const onS = Theme.cOnSecondary
                ctx.lineWidth = lw; ctx.lineCap = "round"
                ctx.beginPath(); ctx.arc(cx, cy, r, S, E)
                ctx.strokeStyle = Qt.rgba(onS.r, onS.g, onS.b, 0.35).toString()
                ctx.stroke()
                if (_v > 0.005) {
                    ctx.beginPath(); ctx.arc(cx, cy, r, S, S + _v*(E-S))
                    ctx.strokeStyle = _ac.toString(); ctx.stroke()
                }
                // Data centered in the ring, nudged up to leave the bottom gap
                // clear for the icon/vendor text. Sub line is 2px smaller than
                // before to keep the ring interior tidy.
                ctx.textAlign = "center"
                ctx.fillStyle = Qt.rgba(onS.r, onS.g, onS.b, 0.94).toString()
                if (_sb) {
                    ctx.font = "bold 16px '" + Config.labelFont + "'"
                    ctx.textBaseline = "bottom"
                    ctx.fillText(_vt, cx, _s2 ? cy - 3 : cy - 2)
                    if (_sg) {
                        // Battery charge/discharge glyph: drawn with the icon
                        // font. Shifted ~1px left to cancel the glyph's extra
                        // left side-bearing (advance-width centering sits right).
                        ctx.font = "13px '" + Config.fontFamily + "'"
                        ctx.textBaseline = "top"
                        ctx.fillText(_sb, cx - 1, cy + 1)
                    } else {
                        ctx.font = "11px '" + Config.labelFont + "'"
                        ctx.textBaseline = "top"
                        ctx.fillText(_sb, cx, _s2 ? cy - 1 : cy)
                    }
                    if (_s2) {
                        // Second telemetry line, tonal-dimmed (Material You
                        // supporting-text role); stays clear of the gap glyph.
                        ctx.font = "10px '" + Config.labelFont + "'"
                        ctx.textBaseline = "top"
                        ctx.fillStyle = Qt.rgba(onS.r, onS.g, onS.b, 0.7).toString()
                        ctx.fillText(_s2, cx, cy + 11)
                    }
                } else {
                    ctx.font = "bold 16px '" + Config.labelFont + "'"
                    ctx.textBaseline = "middle"
                    ctx.fillText(_vt, cx, cy - 5)
                }
            }
        }

        // Bottom-gap content: the metric glyph (most dials) or a short vendor
        // name (GPU dials). Positioned in the open 90° gap at the ring's base.
        Text {
            visible: ag.gapText === "" && ag.glyph !== ""
            text: ag.glyph; color: Theme.cOnSecondary
            font.pixelSize: 15; font.family: Config.fontFamily
            anchors.horizontalCenter: arcC.horizontalCenter
            anchors.bottom: arcC.bottom; anchors.bottomMargin: 8
        }
        Text {
            visible: ag.gapText !== ""
            text: ag.gapText; color: Theme.cOnSecondary
            font.pixelSize: 9; font.family: Config.labelFont
            anchors.horizontalCenter: arcC.horizontalCenter
            anchors.bottom: arcC.bottom; anchors.bottomMargin: 8
        }
    }



    // ── Compact gauge (widget) — value+sub+sub2 stacked inside the ring ─────
    // Mirrors the popup ArcGauge paint layout (value bold, sub line, dimmed
    // sub2 line stacked vertically) at a slightly smaller ring, so secondary
    // and tertiary telemetry never overflow the arc. The metric's glyph sits
    // in the open bottom gap; no labels / vendor names in the widget.
    component CompactGauge: Item {
        id: cg
        property real   value:    0
        property string glyph:    ""
        property string gapText:  ""     // widget ignores this — always shows the glyph
        property string valStr:   "--"
        property string sub:      ""
        property string sub2:     ""     // second telemetry line (temp / watts)
        property bool   subGlyph: false  // sub is a Nerd-Font icon (battery charge) → bigger + icon font
        property color  arcColor: Theme.cPrimary
        property int    ringSize: 84

        implicitWidth:  ringSize + 12
        implicitHeight: ringSize + 8

        // No easing here: the pinned widget is ambient and always-on, so each
        // btop-cadence update snaps instead of starting a 60fps canvas repaint
        // burst every poll. The popup ArcGauge keeps the 800ms ease.

        // Small arc ring: value (+ optional sub) centered inside.
        Canvas {
            id: cgRing
            anchors.top: parent.top; anchors.horizontalCenter: parent.horizontalCenter
            width: cg.ringSize; height: cg.ringSize

            property real   _v: cg.value
            property color  _ac: cg.arcColor
            property string _vt: cg.valStr
            property string _sb: cg.sub
            property string _s2: cg.sub2
            property bool   _sg: cg.subGlyph
            on_VChanged:  requestPaint()
            on_AcChanged: requestPaint()
            on_VtChanged: requestPaint()
            on_SbChanged: requestPaint()
            on_S2Changed: requestPaint()
            on_SgChanged: requestPaint()
            Component.onCompleted: requestPaint()

            onPaint: {
                const ctx = getContext("2d")
                ctx.clearRect(0, 0, width, height)
                const cx = width/2, cy = height/2, r = cx - 8, lw = 6
                const S = 0.75*Math.PI, E = 2.25*Math.PI
                const onS = Theme.cOnSecondary
                ctx.lineWidth = lw; ctx.lineCap = "round"
                ctx.beginPath(); ctx.arc(cx, cy, r, S, E)
                ctx.strokeStyle = Qt.rgba(onS.r, onS.g, onS.b, 0.35).toString()
                ctx.stroke()
                if (_v > 0.005) {
                    ctx.beginPath(); ctx.arc(cx, cy, r, S, S + _v*(E-S))
                    ctx.strokeStyle = _ac.toString(); ctx.stroke()
                }
                // Same stacked interior as the popup ArcGauge: value bold, sub
                // beneath it, dimmed sub2 third — each line stays inside the
                // ring interior so telemetry never crosses the arc stroke.
                ctx.textAlign = "center"
                ctx.fillStyle = Qt.rgba(onS.r, onS.g, onS.b, 0.94).toString()
                if (_sb) {
                    ctx.font = "bold 16px '" + Config.labelFont + "'"
                    ctx.textBaseline = "bottom"
                    ctx.fillText(_vt, cx, _s2 ? cy - 3 : cy - 2)
                    if (_sg) {
                        // Battery charge/discharge glyph: icon font, shifted ~1px
                        // left to cancel the glyph's extra left side-bearing.
                        ctx.font = "13px '" + Config.fontFamily + "'"
                        ctx.textBaseline = "top"
                        ctx.fillText(_sb, cx - 1, cy + 1)
                    } else {
                        ctx.font = "11px '" + Config.labelFont + "'"
                        ctx.textBaseline = "top"
                        ctx.fillText(_sb, cx, _s2 ? cy - 1 : cy)
                    }
                    if (_s2) {
                        ctx.font = "10px '" + Config.labelFont + "'"
                        ctx.textBaseline = "top"
                        ctx.fillStyle = Qt.rgba(onS.r, onS.g, onS.b, 0.7).toString()
                        ctx.fillText(_s2, cx, cy + 10)
                    }
                } else {
                    ctx.font = "bold 16px '" + Config.labelFont + "'"
                    ctx.textBaseline = "middle"
                    ctx.fillText(_vt, cx, cy - 5)
                }
            }
        }

        // Metric glyph in the ring's bottom gap (no label / vendor text).
        Text {
            visible: cg.glyph !== ""
            text: cg.glyph; color: Theme.cOnSecondary
            font.pixelSize: 14; font.family: Config.fontFamily
            anchors.horizontalCenter: cgRing.horizontalCenter
            anchors.bottom: cgRing.bottom; anchors.bottomMargin: 6
        }
    }



    // ── Widget per-dial mini card ──────────────────────────────────────────
    // Each dial gets its own bordered tile so the widget reads as a cluster of
    // small cards instead of one slab. All tiles live inside the single
    // PinnedWidgetWindow body, so one drag anywhere still moves the whole grid.
    component WidgetDialCard: Rectangle {
        id: wdc
        required property var root
        required property var dial
        implicitWidth: 108
        implicitHeight: 108
        // Circular card per dial: square tile + radius 99 clamps to half the
        // side, so every background is a true circle (widget design language).
        radius: 99
        color: Qt.rgba(Theme.cSurfaceTint.r, Theme.cSurfaceTint.g,
                       Theme.cSurfaceTint.b, 0.65)
        border.width: 1
        border.color: Qt.rgba(Theme.cScrim.r, Theme.cScrim.g, Theme.cScrim.b, 0.85)

        CompactGauge {
            anchors.centerIn: parent
            value:    wdc.dial ? wdc.dial.value : 0
            glyph:    wdc.dial ? wdc.dial.glyph : ""
            gapText:  (wdc.dial && wdc.dial.gapText) ? wdc.dial.gapText : ""
            subGlyph: (wdc.dial && wdc.dial.subGlyph) === true
            valStr:   wdc.dial ? wdc.dial.valStr : "--"
            sub:      wdc.dial ? wdc.dial.sub : ""
            sub2:     wdc.dial ? (wdc.dial.sub2 || "") : ""
            arcColor: wdc.dial ? wdc.dial.arcColor : Theme.cPrimary
        }
    }

    // ── Widget Load / Uptime footer card (separate from the dials) ─────────
    component WidgetFooterCard: Rectangle {
        id: wfc
        required property var root
        implicitHeight: 30
        radius: 16
        color: Qt.rgba(Theme.cSurfaceTint.r, Theme.cSurfaceTint.g,
                       Theme.cSurfaceTint.b, 0.65)
        border.width: 1
        border.color: Qt.rgba(Theme.cScrim.r, Theme.cScrim.g, Theme.cScrim.b, 0.85)

        RowLayout {
            anchors { fill: parent; leftMargin: 12; rightMargin: 12 }
            spacing: 5
            Text {
                text: "󰒋"; color: Theme.cOnSecondary
                font.pixelSize: 11; font.family: Config.fontFamily
                anchors.verticalCenter: parent.verticalCenter
            }
            Text {
                text: "Load: " + wfc.root._load; color: Theme.cOnPrimary
                font.pixelSize: 10; font.family: Config.labelFont
                anchors.verticalCenter: parent.verticalCenter
            }
            Item { Layout.fillWidth: true; Layout.preferredWidth: 1 }
            Text {
                text: "󰅐"; color: Theme.cOnSecondary
                font.pixelSize: 11; font.family: Config.fontFamily
                anchors.verticalCenter: parent.verticalCenter
            }
            Text {
                text: "Up: " + wfc.root._uptime; color: Theme.cOnPrimary
                font.pixelSize: 10; font.family: Config.labelFont
                anchors.verticalCenter: parent.verticalCenter
            }
        }
    }

    // ── Dials Card (used in popup panel and widget) ───────────────────────
    component GaugesCard: Rectangle {
        id: cardRoot
        required property var root
        property bool compact: false

        radius: 16
        color: Qt.rgba(Theme.cSurfaceTint.r, Theme.cSurfaceTint.g,
                       Theme.cSurfaceTint.b, 0.65)
        border.width: 1
        border.color: Qt.rgba(Theme.cScrim.r, Theme.cScrim.g, Theme.cScrim.b, 0.85)

        // Unified dial list lives on `scope._dials` so the popup and the
        // widget's per-dial cards read from a single source.
        readonly property var _dials: cardRoot.root._dials

        readonly property int _pairCount: Math.floor(_dials.length / 2)
        readonly property bool _hasOddRemainder: _dials.length % 2 === 1
        readonly property int _rowCount: Math.ceil(_dials.length / 2)

        implicitWidth: 96 * 2 + 12 + 24
        // Row stack + spacing + 24px internal padding (12 top + 12 bottom) + 28px footer
        implicitHeight: compact
            ? (_rowCount * 74 + Math.max(0, _rowCount - 1) * 10 + 24 + 28)
            : (_rowCount * 92 + Math.max(0, _rowCount - 1) * 10 + 24 + 28)

        ColumnLayout {
            id: dialsCol
            anchors {
                top: parent.top
                bottom: parent.bottom
                horizontalCenter: parent.horizontalCenter
                topMargin: 12
                bottomMargin: 12
            }
            width: 96 * 2 + 12
            spacing: compact ? 6 : 10

            // 2-column paired rows (popup only)
            Repeater {
                model: cardRoot.compact ? 0 : cardRoot._pairCount
                delegate: RowLayout {
                    Layout.alignment: Qt.AlignHCenter
                    spacing: 12

                    required property int index

                    ArcGauge {
                        readonly property var d: cardRoot._dials[index * 2]
                        value:    d ? d.value : 0
                        glyph:    d ? d.glyph : ""
                        gapText:  (d && d.gapText) ? d.gapText : ""
                        subGlyph: (d && d.subGlyph) === true
                        valStr:   d ? d.valStr : "--"
                        sub:      d ? d.sub : ""
                        sub2:     d ? (d.sub2 || "") : ""
                        arcColor: d ? d.arcColor : Theme.cPrimary
                    }

                    ArcGauge {
                        readonly property var d: cardRoot._dials[index * 2 + 1]
                        value:    d ? d.value : 0
                        glyph:    d ? d.glyph : ""
                        gapText:  (d && d.gapText) ? d.gapText : ""
                        subGlyph: (d && d.subGlyph) === true
                        valStr:   d ? d.valStr : "--"
                        sub:      d ? d.sub : ""
                        sub2:     d ? (d.sub2 || "") : ""
                        arcColor: d ? d.arcColor : Theme.cPrimary
                    }
                }
            }

            // Odd remainder: single dial at the bottom, centered (popup only)
            Item {
                visible: cardRoot._hasOddRemainder && !cardRoot.compact
                Layout.alignment: Qt.AlignHCenter
                implicitWidth: 96
                implicitHeight: 92

                ArcGauge {
                    anchors.centerIn: parent
                    readonly property var d: cardRoot._hasOddRemainder ? cardRoot._dials[cardRoot._dials.length - 1] : null
                    value:    d ? d.value : 0
                    glyph:    d ? d.glyph : ""
                    gapText:  (d && d.gapText) ? d.gapText : ""
                    subGlyph: (d && d.subGlyph) === true
                    valStr:   d ? d.valStr : "--"
                    sub:      d ? d.sub : ""
                    sub2:     d ? (d.sub2 || "") : ""
                    arcColor: d ? d.arcColor : Theme.cPrimary
                }
            }

            // Compact 2-column paired rows (widget only) — same pairing as popup
            Repeater {
                model: cardRoot.compact ? cardRoot._pairCount : 0
                delegate: RowLayout {
                    Layout.alignment: Qt.AlignHCenter
                    spacing: 12

                    required property int index

                    CompactGauge {
                        readonly property var d: cardRoot._dials[index * 2]
                        value:    d ? d.value : 0
                        glyph:    d ? d.glyph : ""
                        gapText:  (d && d.gapText) ? d.gapText : ""
                        subGlyph: (d && d.subGlyph) === true
                        valStr:   d ? d.valStr : "--"
                        sub:      d ? d.sub : ""
                        sub2:     d ? (d.sub2 || "") : ""
                        arcColor: d ? d.arcColor : Theme.cPrimary
                    }

                    CompactGauge {
                        readonly property var d: cardRoot._dials[index * 2 + 1]
                        value:    d ? d.value : 0
                        glyph:    d ? d.glyph : ""
                        gapText:  (d && d.gapText) ? d.gapText : ""
                        subGlyph: (d && d.subGlyph) === true
                        valStr:   d ? d.valStr : "--"
                        sub:      d ? d.sub : ""
                        sub2:     d ? (d.sub2 || "") : ""
                        arcColor: d ? d.arcColor : Theme.cPrimary
                    }
                }
            }

            // Compact odd remainder: single cell centered at the bottom (widget only)
            Item {
                visible: cardRoot.compact && cardRoot._hasOddRemainder
                Layout.alignment: Qt.AlignHCenter
                implicitWidth: 96
                implicitHeight: 74

                CompactGauge {
                    anchors.centerIn: parent
                    readonly property var d: cardRoot._hasOddRemainder ? cardRoot._dials[cardRoot._dials.length - 1] : null
                    value:    d ? d.value : 0
                    glyph:    d ? d.glyph : ""
                    gapText:  (d && d.gapText) ? d.gapText : ""
                    subGlyph: (d && d.subGlyph) === true
                    valStr:   d ? d.valStr : "--"
                    sub:      d ? d.sub : ""
                    sub2:     d ? (d.sub2 || "") : ""
                    arcColor: d ? d.arcColor : Theme.cPrimary
                }
            }

            // Bottom of inner card: Load (left-aligned) and Uptime (right-aligned)
            RowLayout {
                Layout.fillWidth: true
                Layout.leftMargin: 4
                Layout.rightMargin: 4
                Layout.topMargin: 4

                Row {
                    Layout.alignment: Qt.AlignLeft
                    spacing: 5
                    Text {
                        text: "󰒋"
                        color: Theme.cOnSecondary
                        font.pixelSize: 11
                        font.family: Config.fontFamily
                        anchors.verticalCenter: parent.verticalCenter
                    }
                    Text {
                        text: "Load: " + cardRoot.root._load
                        color: Theme.cOnPrimary
                        font.pixelSize: 10
                        font.family: Config.labelFont
                        anchors.verticalCenter: parent.verticalCenter
                    }
                }

                Item { Layout.fillWidth: true }

                Row {
                    Layout.alignment: Qt.AlignRight
                    spacing: 5
                    Text {
                        text: "󰅐"
                        color: Theme.cOnSecondary
                        font.pixelSize: 11
                        font.family: Config.fontFamily
                        anchors.verticalCenter: parent.verticalCenter
                    }
                    Text {
                        text: "Up: " + cardRoot.root._uptime
                        color: Theme.cOnPrimary
                        font.pixelSize: 10
                        font.family: Config.labelFont
                        anchors.verticalCenter: parent.verticalCenter
                    }
                }
            }
        }
    }

    component SysMonPanel: Rectangle {
        id: smPanel
        required property var root
        property bool showClose: true
        property bool popupMode: false

        width: gaugesCard.implicitWidth + 24
        implicitHeight: gaugesCard.implicitHeight + 24

        readonly property bool _fused: popupMode && Config.barMode === "fixed" && Config.fixedFusedPanels
        topLeftRadius:     (_fused && Config.barPosition !== "bottom") ? Config.shellInnerRadius : 20
        topRightRadius:    _fused ? 0 : 20
        bottomLeftRadius:  (_fused && Config.barPosition === "bottom") ? Config.shellInnerRadius : 20
        bottomRightRadius: _fused ? 0 : 20
        color: _fused ? "transparent" : (Config.barRectBgStyle === "gradient" ? "transparent" : Theme.blurBackground)
        border.width: _fused ? 0 : Config.barBorderWidth

        Rectangle {
            anchors { fill: parent; margins: parent.border.width }
            radius: 20
            visible: !smPanel._fused && Config.barRectBgStyle === "gradient"
            z: -1
            gradient: Gradient {
                orientation: Gradient.Vertical
                GradientStop { position: 0.0; color: Theme.cScrim }
                GradientStop { position: 0.5; color: Theme.cInversePrimary }
                GradientStop { position: 1.0; color: Theme.cScrim }
            }
        }
        border.color: Qt.rgba(Config.barBorderColor.r, Config.barBorderColor.g,
                      Config.barBorderColor.b, Config.barBorderAlpha)

        // Gate on _hasData: popup stays invisible until the first poll completes,
        // preventing empty-dial flash on first open.
        //
        // Fused: opacity and slide read the backdrop's own progress. This panel
        // mirrored the shape's *length* instead of its value — a fade of
        // FusedPopups.easeMs running beside a 200ms slide — which kept it alive
        // a few frames after the shape had settled. Harmless on an eased
        // retract, visible the moment that retract snaps.
        scale: (popupMode && !smPanel._fused) ? (SystemMonitorPopupState.visible && smPanel.root._hasData ? 1.0 : 0.92) : 1.0
        readonly property real _fuseProg: smPanel._fused ? FusedPopups.shapeProgress("sysmon") : 1.0
        opacity: smPanel._fused
            ? (smPanel.root._hasData ? smPanel._fuseProg : 0.0)
            : (popupMode ? (SystemMonitorPopupState.visible && smPanel.root._hasData ? 1.0 : 0.0) : 1.0)
        transformOrigin: popupMode && Config.barPosition === "bottom" ? Item.BottomRight : Item.TopRight
        Behavior on scale   { enabled: popupMode && !smPanel._fused; NumberAnimation { duration: 200; easing.type: Easing.OutCubic } }
        transform: Translate {
            y: smPanel._fused ? (1.0 - smPanel._fuseProg) * (Config.barPosition === "bottom" ? 12 : -12) : 0
        }
        Behavior on opacity { enabled: popupMode && !smPanel._fused; NumberAnimation { duration: 200; easing.type: Easing.OutCubic } }

        GaugesCard {
            id: gaugesCard
            root: smPanel.root
            anchors.centerIn: parent
        }

        MouseArea {
            anchors.fill: parent
            enabled: popupMode
            cursorShape: Qt.PointingHandCursor
            onClicked: SystemMonitorPopupState.close()
        }
    }

    PanelWindow {
        id: smPopup
        readonly property bool _barAtBottom: Config.barPosition === "bottom"
        readonly property bool _fused: Config.barMode === "fixed" && Config.fixedFusedPanels
        readonly property real _barGap: _fused
            ? (Config.shellArmThickness + Config.moduleHeight + Config.barPad + FusedPopups.barEdgeGap)
            : Config.barMode === "fixed"
                ? (Config.shellArmThickness + Config.moduleHeight + Config.barPad + 4)
                : ((Config.barMode === "shell" ? (Config.shellArmThickness + Config.outerMarginTop) : Config.outerMarginTop) + Config.barHeight + 4)
        readonly property real _barGapBot: _fused
            ? (Config.shellArmThickness + Config.moduleHeight + Config.barPad + FusedPopups.barEdgeGap)
            : Config.barMode === "fixed"
                ? (Config.shellArmThickness + Config.moduleHeight + Config.barPad + 4)
                : ((Config.barMode === "shell" ? (Config.shellArmThickness + Config.outerMarginBottom) : Config.outerMarginBottom) + Config.barHeight + 4)
        readonly property real _panelMargin: _fused ? Config.shellArmThickness : Config.barMode === "fixed" ? (Config.shellArmThickness + 4) : Config.barMode === "shell" ? Config.popupSideMargin : Config.popupSideMargin * 2

        // ── Deferred-destroy animation pattern ──────────────────────────────
        property bool _stateVisible: SystemMonitorPopupState.visible
        Timer { id: _smExitDelay; interval: 220; repeat: false }
        visible: (_stateVisible || _smExitDelay.running) && !((Config.barMode === "fixed" && Config.fixedFusedPanels) && FusedPopups.fullscreen)
        on_StateVisibleChanged: { if (!_stateVisible) _smExitDelay.restart() }

        // StartMenu-style backdrop: full width, single bar-edge anchor, tall
        // enough to reach the far screen edge so the z:-1 backdrop catches a
        // click anywhere. Single vertical anchor avoids full-height stretch on
        // bar-position toggle.
        anchors { top: !_barAtBottom; bottom: _barAtBottom; left: true; right: true }
        margins {
            top:    _barAtBottom ? 0 : _barGap
            bottom: _barAtBottom ? _barGapBot : 0
        }

        implicitHeight: (screen ? screen.height : 1080)
        exclusionMode: ExclusionMode.Ignore
        WlrLayershell.layer: FusedPopups.surfaceLayer
        WlrLayershell.namespace: "quickshell:sysmon-popup"
        WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
        color: "transparent"

        Connections {
            target: (typeof HyprlandFocusedClient !== "undefined") ? HyprlandFocusedClient : null
            ignoreUnknownSignals: true
            function onAddressChanged() {
                if (HyprlandFocusedClient.address !== "")
                    SystemMonitorPopupState.close()
            }
        }

        MouseArea { anchors.fill: parent; z: -1; onClicked: SystemMonitorPopupState.close() }

        SysMonPanel {
            id: smPanelPopup
            root: scope
            showClose: true
            popupMode: true
            anchors {
                right: parent.right
                rightMargin: smPopup._panelMargin
            }
            y: smPopup._barAtBottom ? (parent.height - height) : 0

            // The one panel whose shape size is data-derived: the dial count
            // comes from _swapOk/_gpus/npus/_hasBat, so an unpublished card
            // stands at its 3-dial placeholder height.
            //
            // Publish off the *state*, not the window: the window stays mapped
            // for the 220 ms exit animation, so following its visibility left
            // the painted backdrop up after the content had started fading out.
            //
            // But publish on the *swap tick*, not on _hasData. This is the only
            // island panel that gated its shape on data readiness, and the gate
            // cost the morph: the close of the panel being replaced and every
            // other panel's publish happen on one synchronous tick, while this one
            // landed a poll later — past the 32 ms snap retract — so the shell
            // dropped to nothing and then grew instead of reshaping.
            //
            // Publishing early can't mean publishing a guessed size either, or the
            // backdrop shows the empty card's height and then stretches into the
            // content. So the height comes from _settledH when the poll hasn't
            // landed: the size this panel measured the last time data *was* in
            // hand, which is the size it is about to be again. Only the first
            // reveal of a session has nothing to borrow, and it waits as before.
            property real _settledH: 0
            function _syncFused() {
                const on = smPopup._fused && smPopup._stateVisible
                const ready = smPanelPopup.root._hasData
                if (ready && height > 0) _settledH = height
                const sh = ready ? height : _settledH
                const sw = smPopup.screen ? smPopup.screen.width : 0
                if (on && (sh <= 0 || sw <= 0)) return   // unmapped: wait for onScreenChanged
                const sx = Math.round(sw - smPopup._panelMargin - width)
                FusedPopups.set("sysmon", "right", on, sx, width, sh)
            }
            onWidthChanged: _syncFused()
            onHeightChanged: _syncFused()
            Connections {
                target: smPopup
                function onVisibleChanged() { smPanelPopup._syncFused() }
                function on_StateVisibleChanged() { smPanelPopup._syncFused() }
                function onScreenChanged() { smPanelPopup._syncFused() }
                function on_FusedChanged() { smPanelPopup._syncFused() }
            }
            Connections {
                target: smPanelPopup.root
                ignoreUnknownSignals: true
                function on_HasDataChanged() { smPanelPopup._syncFused() }
            }
            Connections {
                target: FusedPopups
                function onClosedByFusion(id) { if (id === "sysmon") SystemMonitorPopupState.close() }
            }
            Component.onCompleted: _syncFused()
            Component.onDestruction: FusedPopups.set("sysmon", "right", false, 0, 0, 0)
        }
    }

    PinnedWidgetWindow {
        id: sysmonWidget
        active: SystemMonitorPopupState.widgetVisible
        widgetNamespace: "quickshell:sysmon-widget"
        onActiveChanged: {
            if (active) {
                sysmonWidget.posX = SystemMonitorPopupState.widgetX
                sysmonWidget.posY = SystemMonitorPopupState.widgetY
            }
        }
        onPositionCommitted: function(x, y) {
            SystemMonitorPopupState.widgetX = Math.round(x)
            SystemMonitorPopupState.widgetY = Math.round(y)
        }

        // Split-card widget: a 2-column grid of per-dial tiles plus a separate
        // full-width Load/Uptime tile. No unifying slab — each tile draws its
        // own border. The whole cluster sits in one PinnedWidgetWindow body, so
        // a single drag anywhere moves everything together.
        Item {
            id: widgetBody
            width: widgetCol.implicitWidth
            height: widgetCol.implicitHeight

            ColumnLayout {
                id: widgetCol
                anchors.left: parent.left
                anchors.top: parent.top
                spacing: 8

                GridLayout {
                    columns: 2
                    columnSpacing: 10
                    rowSpacing: 10

                    Repeater {
                        // Stable int model — delegates persist across the 2s poll
                        // instead of being recreated each cycle (which re-ran the
                        // 0→value enter animation and made the tiles "pulse").
                        model: scope._dials.length
                        delegate: WidgetDialCard {
                            required property int index
                            root: scope
                            dial: scope._dials[index]
                            // Lone tile on an odd final row spans both columns and
                            // centers, mirroring the popup's odd-remainder handling.
                            readonly property bool _lastOdd: scope._dials.length % 2 === 1
                                                             && index === scope._dials.length - 1
                            Layout.columnSpan: _lastOdd ? 2 : 1
                            Layout.alignment: _lastOdd ? Qt.AlignHCenter : Qt.AlignLeft
                        }
                    }
                }

                WidgetFooterCard {
                    root: scope
                    Layout.fillWidth: true
                }
            }
        }
    }
}
