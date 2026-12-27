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
//  Layout  : popup = chart-donut dials, 4 main source targets per row, each
//            target carrying ALL of its data types; rows fill 1→4 then wrap,
//            and the trailing partial row is centered. Battery is the last
//            data radial (Load/Uptime/Storage trail it). Widget = mini
//            vertical twin (2-col circular cards).
//
//  Polling : tiered to keep the idle cost far below the old 2s sweep —
//    • battery         2s  (user-approved rate; the radial's charge state
//                           should track the charger click)
//    • core sweep      5s  (CPU, RAM incl. cache split, temps, GPUs; GPU
//                           hwmon/power rides every 3rd tick while idle so
//                           gfxoff is not exited each poll)
//    • load           10s
//    • uptime         60s (display refresh is per-minute by construction)
//    • storage       120s + a quiet inotifywait listener on /run/media that
//                           kicks one rescan when drives appear/disappear
//    All sweeps are fork-free builtin reads; fills ease through their
//    troughs on BOTH surfaces with the legacy 800ms OutCubic Behavior —
//    integer-stepped values mean an animation only runs when the readout
//    actually changes, so the ambient widget costs nothing while idle.
//    ONE shared poller set serves both surfaces: it runs while either the
//    popup or the widget is visible and goes completely quiet when both are
//    hidden (the popup panel and the pinned widget are children of this same
//    always-live scope, so a single gate already isolates them — no separate
//    per-surface pollers exist to double up).
//  Colors  : donut FILLS rotate through the Material You containers —
//            data 1 cOnPrimaryFixedVariant, data 2 cInversePrimary,
//            data 3 cWc9 (repeating for more). Single-data
//            targets keep a full-circle radial; multi-data targets split the
//            circumference into equal sectors, each with its own trough and
//            proportional fill (Battery.qml's side-arc language). Temps
//            switch to matugen cErr at high/critical; battery is cErr <= 20%
//            and green while charging. Troughs stay tonal (onSecondary wash).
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
    property real   _ramCache:  0     // reclaimable (Buffers+Cached+SReclaimable), clamped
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
    property real   _uptimeSec: 0
    property string _load:      "--"
    property string _load5:     ""
    property string _load15:    ""
    property int    _ncores:    1
    property var    _disks:     []     // [{target,label,size,used}] static-ish, 120s poll
    property var    _prevCpu:   null
    // Set true after the first successful _parse(); gates the popup enter-animation
    // so dials never appear empty. Resets when popup/widget both go inactive.
    property bool   _hasData:   false

    on_ActiveChanged: {
        // Fresh activation (neither widget nor popup was already running) — reset
        // so the popup waits for the first data batch before animating in.
        if (_active && !SystemMonitorPopupState.widgetVisible) _hasData = false
        // Mount listener starts once per activation and is killed with it (it
        // never binds to _active: an absent /run/media would exit-immediately
        // and a binding would re-fork the watcher forever).
        if (_active) {
            if (!mntWatch.running) mntWatch.running = true
        } else {
            mntWatch.running = false
            storageKick.stop()
        }
    }

    // ── Helpers ───────────────────────────────────────────────────────────
    function _fmtBytes(b) {
        if (b <= 0) return "0 B"
        const k = 1024, s = ["B","KB","MB","GB","TB"]
        const i = Math.min(Math.floor(Math.log(b) / Math.log(k)), 4)
        return parseFloat((b / Math.pow(k, i)).toFixed(1)) + " " + s[i]
    }
    // Compact used/total pair for the dial sub-line ("10M/2.0G"): no space and
    // single-letter units so it fits the ring interior.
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
    // Material You fill rotation for donut segments: data 1 cOnPrimaryFixedVariant,
    // data 2 cInversePrimary, data 3 cWc9, data 4 cWc6, repeating for targets
    // with more data types. Four distinct tones so a 4-series GPU (util + VRAM +
    // clock + temp) never wraps a sector back onto the first colour.
    function _fill(i) {
        const pal = [Theme.cOnPrimaryFixedVariant, Theme.cInversePrimary,
                     Theme.cWc9, Theme.cWc6]
        return pal[i % 4]
    }
    // Integer-step quantisation for arc fractions (keeps the 800ms ease idle
    // against fractional jitter) — but a nonzero value must never round DOWN
    // to zero, or tiny data (10M/2.0G VRAM ≈ 0.5%) vanishes before the canvas
    // min-tick gate can even see it. Smallest visible step: 1%.
    function _step(v) {
        const q = Math.round(v * 100) / 100
        return (q === 0 && v > 0) ? 0.01 : q
    }
    // Human label for a mount target on a storage dial.
    function _diskLabel(t) {
        if (t === "/") return "System"
        if (t === "/home") return "Home"
        const seg = t.split("/").filter(function(s) { return s !== "" })
        // /run/media/NAME, /media/NAME, /mnt/NAME → NAME (the volume label)
        if (seg.length >= 3 && (t.startsWith("/run/media/") || t.startsWith("/media/") || t.startsWith("/mnt/")))
            return _trunc(seg[seg.length - 1], 10)
        return _trunc(seg.length ? seg[seg.length - 1] : t, 10)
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

    // ── Core sweep (5s): CPU, memory, thermals, GPUs ──────────────────────
    // Notes on separator choice:
    //   ZONE lines use | between type and value — zone type strings never
    //   contain | but may contain spaces/colons (e.g. "acpi_tz0").
    //   GPUBUSY lines use § (U+00A7) as field separator — GPU names from
    //   lspci often contain colons, so : cannot be used safely here.
    // Battery/load/uptime/storage live in their own tiered processes below.
    Process {
        id: sysProc
        property var _buf: []

        command: ["bash", "-c",
            // ── CPU ──
            "IFS= read -r l < /proc/stat && printf '%s\\n' \"$l\";" +
            // ── Memory (builtin read loop — no grep fork per tick) ──
            "while read -r k v _; do case \"$k\" in MemTotal:|MemAvailable:|MemFree:|Buffers:|Cached:|SReclaimable:|SwapTotal:|SwapFree:) printf '%s %s kB\\n' \"$k\" \"$v\";; esac; done < /proc/meminfo;" +
            // ── Logical core count (load dial normaliser; builtin, no nproc fork) ──
            "nc=0; while read -r c _; do case \"$c\" in processor) nc=$((nc+1));; esac; done < /proc/cpuinfo; printf 'NCPU:%s\\n' \"$nc\";" +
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
            // nvidia-smi forces a sleeping dGPU into D0 (full wake + power draw
            // on every poll), so gate it exactly like btop: scan the PCI bus for
            // an NVIDIA vendor (0x10de) whose power_state is D0. Reading
            // vendor/power_state is served by the kernel PCI PM core and NEVER
            // wakes the device. Card present but asleep -> emit NVIDIASUSP and
            // QML shows the cached identity with 0 stats.
            " _nvfound=0; _nvwake=0;" +
            " for _pd in /sys/bus/pci/devices/*/; do" +
            "   [ -f \"${_pd}vendor\" ] || continue;" +
            "   _v=$(<\"${_pd}vendor\");" +
            "   [ \"$_v\" = \"0x10de\" ] || continue;" +
            "   _nvfound=1;" +
            "   _ps=\"\"; [ -f \"${_pd}power_state\" ] && _ps=$(<\"${_pd}power_state\");" +
            "   [ \"$_ps\" = \"D0\" ] && _nvwake=1 && break;" +
            " done;" +
            " if [ \"$_nvwake\" = 1 ]; then" +
            "   command -v nvidia-smi >/dev/null 2>&1 &&" +
            "   nvidia-smi --query-gpu=utilization.gpu,temperature.gpu,clocks.current.graphics,clocks.max.graphics,name --format=csv,noheader,nounits 2>/dev/null" +
            "   | while IFS=, read pct temp ccur cmax name; do printf 'NVIDIA:%s:%s:%s:%s:%s\\n' \"${pct// /}\" \"${temp// /}\" \"${ccur// /}\" \"${cmax// /}\" \"${name# }\"; done;" +
            " elif [ \"$_nvfound\" = 1 ]; then" +
            "   printf 'NVIDIASUSP\\n';" +
            " fi;" +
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
            " case \"$drv\" in amdgpu|radeon|i915|xe|asahi|nouveau) ;; *) continue ;; esac;" +
            " pname=\"\"; [ -f \"$_d/product_name\" ] && pname=$(<\"$_d/product_name\");" +
            // Real engine-busy capability (universal, read-based): drivers that
            // expose gpu_busy_percent (amdgpu/radeon/nouveau) yield a true util %;
            // i915/xe, Apple asahi and legacy/unknown parts do not, so their dial
            // leads with the clock. Stat-only — never wakes the device and stays
            // valid while the board is suspended, so an asleep dGPU still reads 0%.
            " hb=0; [ -f \"$_d/gpu_busy_percent\" ] && hb=1;" +
            // Power-state gate (btop's technique, applied to every vendor):
            // reading busy/hwmon/VRAM on a sleeping GPU runtime-resumes it
            // (power + util spike every poll, keeping a dGPU out of D3cold).
            // power_state is served by the kernel PCI PM core and is safe to
            // read; runtime_status is the secondary RPM hint (absent on some
            // drivers/kernels). If either says asleep, emit zeros + susp=1 and
            // let QML reuse the cached VRAM/temp from the last awake cycle.
            " ps=\"\"; [ -f \"$_d/power_state\" ] && ps=$(<\"$_d/power_state\");" +
            " st=\"\"; [ -f \"$_d/power/runtime_status\" ] && st=$(<\"$_d/power/runtime_status\");" +
            " busy=0; vu=\"\"; vt=\"\"; gtemp=0; gw=0; gfreq=0; gfmax=0; susp=0;" +
            " if { [ -n \"$ps\" ] && [ \"$ps\" != \"D0\" ]; } || [ \"$st\" = suspended ]; then susp=1; else" +
            // Utilization: only drivers exposing gpu_busy_percent yield a real
            // engine-load figure (amdgpu incl. APUs, radeon, nouveau); NVIDIA uses
            // nvidia-smi above. i915/xe expose NO busy file and have no root-free
            // load source — their engine busy lives behind the i915 perf PMU (which
            // perf_event_open rejects at perf_event_paranoid=2), RC6 residency never
            // engages while a compositor keeps the iGPU awake (so it reads ~100%),
            // and RPS boosts gt_act independently of load. So busy stays 0 and QML
            // leads the iGPU dial with the real clock instead of a fabricated %.
            "   busy=\"\"; [ -f \"$_d/gpu_busy_percent\" ] && busy=$(<\"$_d/gpu_busy_percent\" 2>/dev/null);" +
            "   [ -z \"$busy\" ] && busy=0;" +
            "   [ \"$busy\" -gt 100 ] 2>/dev/null && busy=100;" +
            // i915/xe live clock read EVERY tick (the iGPU is always D0, so a gt_*
            // read never wakes anything) — it is the dial's headline metric. The
            // hwmon/devfreq clock reads below stay cadence-gated for discrete/ARM.
            "   case \"$drv\" in i915|xe)" +
            "     [ -f \"/sys/class/drm/$card/gt_act_freq_mhz\" ] && gfreq=$(<\"/sys/class/drm/$card/gt_act_freq_mhz\");" +
            "     [ \"$gfreq\" -eq 0 ] 2>/dev/null && [ -f \"/sys/class/drm/$card/gt_cur_freq_mhz\" ] && gfreq=$(<\"/sys/class/drm/$card/gt_cur_freq_mhz\");" +
            "     [ -f \"/sys/class/drm/$card/gt_max_freq_mhz\" ] && gfmax=$(<\"/sys/class/drm/$card/gt_max_freq_mhz\");" +
            "     ;; esac;" +
            "   [ -f \"$_d/mem_info_vram_total\" ] && vt=$(<\"$_d/mem_info_vram_total\");" +
            "   [ -f \"$_d/mem_info_vram_used\" ] && vu=$(<\"$_d/mem_info_vram_used\");" +
            // Temperature: prefer labelled edge then junction across ALL
            // temp*_input of this card's hwmon; watts from power1_* (µW).
            // Cadence-gated ($1 = hw): hwmon/power reads exit gfxoff / runtime-
            // suspend, so while the board is idle they ride every 3rd tick of
            // the 5s sweep (15s) instead of every poll; busy boards read live.
            // Skipped ticks emit 0 and QML reuses the cached temp/watts.
            "   if [ \"$1\" = hw ] || [ \"$busy\" -gt 0 ] 2>/dev/null; then" +
            "   gedge=0; gjunc=0;" +
            "   for hw in $_d/hwmon/hwmon*/; do" +
            "     [ -d \"$hw\" ] || continue;" +
            "     [ \"$gw\" -eq 0 ] && [ -f \"${hw}power1_input\" ] && gw=$(<\"${hw}power1_input\");" +
            "     [ \"$gw\" -eq 0 ] && [ -f \"${hw}power1_average\" ] && gw=$(<\"${hw}power1_average\");" +
            // GPU clock (MHz): hwmon freq1_input/freq1_max cover amdgpu/nouveau
            // (Hz → MHz); i915/xe use the card-level gt_*_freq_mhz files below.
            // A board exposing neither keeps 0 → its clock sector is dropped.
            "     [ \"$gfreq\" -eq 0 ] 2>/dev/null && [ -f \"${hw}freq1_input\" ] && gfreq=$(( $(<\"${hw}freq1_input\") / 1000000 ));" +
            "     [ \"$gfmax\" -eq 0 ] 2>/dev/null && [ -f \"${hw}freq1_max\" ] && gfmax=$(( $(<\"${hw}freq1_max\") / 1000000 ));" +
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
            // i915/xe clock is read every tick ABOVE (outside the cadence gate),
            // so it is intentionally NOT re-read here.
            // devfreq fallback: Apple (asahi/Metal) and most ARM GPUs expose the
            // live clock under the device's devfreq node (Hz) rather than gt_*
            // or hwmon freq1, so a third generic source keeps the clock sector
            // universal across x86 and Arm SoC graphics.
            "   if [ \"$gfreq\" -eq 0 ] 2>/dev/null; then" +
            "     for df in $_d/devfreq/*/; do" +
            "       [ -f \"${df}cur_freq\" ] || continue;" +
            "       gfreq=$(( $(<\"${df}cur_freq\") / 1000000 ));" +
            "       [ -f \"${df}max_freq\" ] && gfmax=$(( $(<\"${df}max_freq\") / 1000000 ));" +
            "       break;" +
            "     done;" +
            "   fi;" +
            "   fi;" +
            " fi;" +
            // Emit: drv§pname§busy§gtemp§vu§vt§gw§pci§susp§gfreq§gfmax§hasBusy.
            // Clock is read cadence-gated with temp/power (a freq read can wake a
            // suspended board); vendors without an exposed clock emit 0 and the
            // dial simply drops that sector (data-gated, universal). hasBusy=1 only
            // when the driver exposes gpu_busy_percent, so QML knows a 0 is a real
            // idle rather than an absent metric (those dials lead with MHz).
            " printf 'GPUBUSY:%s§%s§%s§%s§%s§%s§%s§%s§%s§%s§%s§%s\\n' \"$drv\" \"$pname\" \"$busy\" \"$gtemp\" \"$vu\" \"$vt\" \"$gw\" \"$pci\" \"$susp\" \"$gfreq\" \"$gfmax\" \"$hb\";" +
            " done",
            "sh", sysProc._hw
        ]
        // "hw" = this tick may read GPU hwmon/power (every 3rd tick while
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

            // ── Logical cores ──
            if (l.startsWith("NCPU:")) { _ncores = Math.max(1, parseInt(l.slice(5)) || 1); continue }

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

            // ── NVIDIA asleep (dGPU in D3, nvidia-smi skipped so it can sleep):
            // render the card with cached identity + 0 utilisation so the dial
            // stays stable without ever forcing a wake read. ──
            if (l === "NVIDIASUSP") {
                const st = _gpuStatic["_nvidia"] || (_gpuStatic["_nvidia"] = {})
                gpus.push({ name: st.name || "NVIDIA", pct: 0, temp: st.temp || 0, type: "nvidia", isIgpu: false,
                            vramUsed: 0, vramTotal: 0, watts: 0, freq: st.freq || 0, freqMax: st.freqMax || 0, hasBusy: true })
                continue
            }

            // ── NVIDIA (format: NVIDIA:pct:temp:curClock:maxClock:name) ──
            if (l.startsWith("NVIDIA:")) {
                const parts = l.slice(7).split(":")
                const pct  = parseInt(parts[0]) || 0
                const temp = parseInt(parts[1]) || 0
                const ccur = parseInt(parts[2]) || 0
                const cmax = parseInt(parts[3]) || 0
                // name may contain colons — rejoin the tail after the numerics
                const name = parts.slice(4).join(":")
                              .replace(/NVIDIA\s*GeForce\s*/i, "").replace(/\s+\(.*\)$/, "").trim().slice(0, 14)
                // Cache identity + last awake temp/clock for the NVIDIASUSP tick.
                const st = _gpuStatic["_nvidia"] || (_gpuStatic["_nvidia"] = {})
                if (name) st.name = name
                if (temp > 0) st.temp = temp
                if (ccur > 0) { st.freq = ccur; st.freqMax = cmax }
                gpus.push({ name: name || "NVIDIA", pct: Math.max(0, pct), temp, type: "nvidia", isIgpu: false,
                            vramUsed: 0, vramTotal: 0, watts: 0, freq: ccur, freqMax: cmax, hasBusy: true })
                continue
            }

            // ── AMD/Intel/other DRM (GPUBUSY:drv§pname§busy§gtemp§vu§vt§gw§pci§susp§gfreq§gfmax§hasBusy) ──
            if (l.startsWith("GPUBUSY:")) {
                const inner = l.slice(8)  // strip "GPUBUSY:"
                const p     = inner.split("§")
                if (p.length < 12) continue
                const drv  = p[0] || ""
                const key  = p[7] || drv
                const susp = p[8] === "1"
                const hasBusy = p[11] === "1"
                const st   = _gpuStatic[key] || (_gpuStatic[key] = {})
                // Static identity: sysfs product_name, else a ONE-SHOT lspci
                // resolve cached per PCI address (never re-run per tick).
                const rawName = p[1] || st.name || ""
                if (!p[1] && !st.name && !st.pending) { st.pending = true; _queueGpuName(key) }
                // Clean verbose vendor prefixes from lspci/sysfs names.
                // IMPORTANT: apply cleaning only to rawName; the fallback drv
                // (e.g. 'amdgpu') must NOT be cleaned — regexes like /\bAMD\b/i
                // would match 'amd' inside 'amdgpu' and corrupt it to 'gpu'
                // (the \b guard already prevents that, but keep the rule).
                // Brackets are unwrapped FIRST so "[AMD/ATI]" becomes reachable
                // by the vendor regexes; bare "Corporation"/"Inc."/"Technologies"
                // residue is stripped too, otherwise labels like
                // "iGPU Corporation…"/"dGPU Inc. AMD…" leak onto the dial.
                const cleanedName = rawName
                    .replace(/\[([^\]]+)\]/g, "$1")
                    .replace(/Advanced Micro Devices,?\s*(Inc\.?)?\s*/i, "")
                    .replace(/ATI\s+Technologies,?\s*(Inc\.?)?\s*/i, "")
                    .replace(/\bIntel\s+Corporation,?\s*/i, "")
                    .replace(/\bApple\s+Inc\.?,?\s*/i, "")
                    .replace(/\bNVIDIA\s+Corporation,?\s*/i, "")
                    .replace(/\bAMD\/ATI\s*/i, "")
                    .replace(/\bATI\b,?\s*/i, "")
                    .replace(/\bAMD\b,?\s*/i, "")           // \b: never hits 'amdgpu'
                    .replace(/\bIntel\b,?\s*/i, "")
                    .replace(/\bCorporation\b,?\s*/i, "")
                    .replace(/\bInc\.?\s*/i, "")
                    .replace(/\s*\(rev[^)]*\)/i, "")
                    .replace(/^[^\w]+/, "")
                    .replace(/\s+/g, " ").trim()
                const name = (cleanedName.slice(0, 14) || drv.slice(0, 14) || "GPU")
                let pct  = parseInt(p[2]) || 0
                let temp = Math.round(parseInt(p[3]) / 1000) || 0
                let vu   = parseInt(p[4]) || 0
                let vt   = parseInt(p[5]) || 0
                let watts = (parseInt(p[6]) || 0) / 1e6
                let freq = parseInt(p[9]) || 0
                let freqMax = parseInt(p[10]) || 0
                if (susp) {
                    // Suspended board: sensors are unreadable without waking
                    // it; reuse last awake VRAM/temp/watts/clock, zero the util.
                    pct = 0; temp = st.temp || 0; vu = st.vu || 0; vt = st.vt || 0
                    watts = st.watts || 0; freq = st.freq || 0; freqMax = st.freqMax || 0
                } else {
                    // Idle-gated ticks emit 0 for temp/watts/clock: keep the last
                    // real reading so the dial never flickers to empty.
                    if (temp > 0) st.temp = temp; else temp = st.temp || 0
                    if (watts > 0) st.watts = watts; else watts = st.watts || 0
                    if (freq > 0) { st.freq = freq; st.freqMax = freqMax }
                    else { freq = st.freq || 0; freqMax = st.freqMax || 0 }
                    st.vu = vu; st.vt = vt
                }
                gpus.push({ name, pct, temp, type: drv, isIgpu: _isIgpu(drv, cleanedName),
                            vramUsed: vu, vramTotal: vt, watts, freq, freqMax, hasBusy })
                continue
            }
        }

        // ── Memory ──
        if (mi.MemTotal) {
            _ramTotal = mi.MemTotal
            _ramUsed  = mi.MemTotal - (mi.MemAvailable || 0)
            _ram      = _ramTotal > 0 ? _ramUsed / _ramTotal : 0
            // Reclaimable band for the RAM donut's size sector: file cache
            // (Buffers+Cached+SReclaimable) clamped to the room left after
            // the used segment — MemAvailable already treats that cache as
            // available, so it lives exactly in the not-used part of the
            // ring. (Subtracting MemFree from it zeroed the band whenever
            // free RAM outnumbered cache, leaving the sector permanently
            // empty on a healthy system.)
            const cache = (mi.Buffers || 0) + (mi.Cached || 0) + (mi.SReclaimable || 0)
            _ramCache = Math.min(cache, Math.max(0, _ramTotal - _ramUsed))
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
        // dial(s) are inserted ahead of all GPUs in the target list.
        gpus.sort((a, b) => (b.isIgpu ? 1 : 0) - (a.isIgpu ? 1 : 0))
        _gpus = gpus
        // Mark data as ready — unlocks the popup enter-animation
        _hasData = true
    }

    // ── Battery sweep (2s — user-approved rate) ────────────────────────────
    Process {
        id: batProc
        command: ["bash", "-c",
            "for b in /sys/class/power_supply/BAT* /sys/class/power_supply/bat*; do" +
            " [ -d \"$b\" ] || continue;" +
            " cf=\"$b/capacity\"; [ -f \"$cf\" ] || continue; cap=$(<\"$cf\");" +
            " sf=\"$b/status\"; sta=\"\"; [ -f \"$sf\" ] && sta=$(<\"$sf\");" +
            " [ -n \"$cap\" ] && printf 'BAT:%s:%s\\n' \"$cap\" \"$sta\" && break;" +
            " done"
        ]
        running: false
        stdout: StdioCollector { id: batOut }
        onExited: function() {
            const t = batOut.text.trim()
            if (t.startsWith("BAT:")) {
                const p = t.split(":")
                _hasBat  = true
                _batPct  = parseInt(p[1]) || 0
                _batStatus = p[2] || ""
            } else {
                _hasBat = false
            }
        }
    }

    // ── Slow sweep (10s load; uptime rides every 6th tick = 60s) ──────────
    Process {
        id: slowProc
        property bool _withUp: false
        command: ["bash", "-c",
            "read la l5 l15 _ < /proc/loadavg && printf 'LOAD:%s %s %s\\n' \"$la\" \"$l5\" \"$l15\";" +
            " if [ \"$1\" = up ]; then read ut _ < /proc/uptime && printf 'UPTIME:%s\\n' \"$ut\"; fi",
            "sh", slowProc._withUp ? "up" : "no"
        ]
        running: false
        stdout: SplitParser {
            splitMarker: "\n"
            onRead: function(l) {
                l = l.trim()
                if (l.startsWith("LOAD:")) {
                    const p = l.slice(5).split(" ")
                    scope._load   = (parseFloat(p[0]) || 0).toFixed(2)
                    scope._load5  = (parseFloat(p[1]) || 0).toFixed(2)
                    scope._load15 = (parseFloat(p[2]) || 0).toFixed(2)
                } else if (l.startsWith("UPTIME:")) {
                    const s = parseFloat(l.slice(7)) || 0
                    scope._uptimeSec = s
                    scope._uptime = scope._fmtUptime(s)
                }
            }
        }
    }

    // ── Storage sweep (120s + attach/detach kick) ─────────────────────────
    // Real block filesystems only, deduped by source device. findmnt is one
    // short-lived process per rescan, so a 2-minute cadence plus mount-event
    // kicks keeps this essentially free.
    Process {
        id: storageProc
        command: ["bash", "-c",
            "findmnt -rno TARGET,SOURCE,SIZE,USED,FSTYPE --bytes | while read -r tg src sz us fs; do" +
            " case \"$fs\" in ext4|btrfs|xfs|f2fs|ntfs|exfat|vfat) ;; *) continue;; esac;" +
            " case \"$tg\" in /|/home|/var|/srv|/mnt/*|/media/*|/run/media/*) ;; *) continue;; esac;" +
            // Drive-kind probe: resolve the block device's sysfs parent — a
            // path through /usb/ marks a USB attachment; removable=1 on top
            // of that is a genuine flash drive; everything else (NVMe/SATA,
            // including this host's SK668 in its device case) is internal.
            // One readlink per disk, only on the 120s rescan — negligible.
            // The btrfs subvolume tail ("sda2[/@home]") is cut before the
            // partition-digit strip, and the strip breaks when it stops
            // shortening — otherwise a non-digit tail loops forever.
            " b=${src#/dev/}; b=${b%%[*}; bd=$b;" +
            " while [ -n \"$bd\" ] && [ ! -d \"/sys/block/$bd\" ]; do" +
            "   nd=${bd%[0-9]}; [ \"$nd\" = \"$bd\" ] && break; bd=$nd;" +
            " done;" +
            " kind=int;" +
            " if [ -n \"$bd\" ] && [ -d \"/sys/block/$bd\" ]; then" +
            "   devp=$(readlink -f \"/sys/block/$bd/device\" 2>/dev/null);" +
            // USB core dirs are usbN (usb1, usb2, …) — a bare */usb/* never
            // matches; SATA/NVMe parents carry ata/host or nvme path segments.
            "   case \"$devp\" in */usb[0-9]/*) kind=usb;" +
            "     [ \"$(<\"/sys/block/$bd/removable\" 2>/dev/null)\" = 1 ] && kind=flash;;" +
            "   esac;" +
            " fi;" +
            " printf 'DISK:%s§%s§%s§%s§%s§%s\\n' \"$tg\" \"$src\" \"$sz\" \"$us\" \"$fs\" \"$kind\";" +
            " done"
        ]
        running: false
        property var _buf: []
        stdout: SplitParser {
            splitMarker: "\n"
            onRead: function(l) { if (l.trim() !== "") storageProc._buf.push(l.trim()) }
        }
        onRunningChanged: if (running) _buf = []
        onExited: function() {
            const seen = {}
            let disks = []
            for (const l of storageProc._buf) {
                if (!l.startsWith("DISK:")) continue
                const p = l.slice(5).split("§")
                const tg = p[0], src = p[1]
                const sz = parseInt(p[2]) || 0, us = parseInt(p[3]) || 0
                if (sz <= 0) continue
                // Dedup by the underlying device: btrfs subvolume mounts
                // report "/dev/sda2[/@]", "[/@home]", "[/@srv]" — distinct
                // SOURCE strings for ONE filesystem. The bracket tail is
                // stripped so /, /home and /srv collapse into a single dial
                // (the ranked-first one, i.e. System).
                const base = src.split("[")[0]
                if (seen[base]) continue
                seen[base] = true
                disks.push({ target: tg, label: scope._diskLabel(tg),
                             size: sz, used: us, kind: p[5] || "int" })
            }
            // Stable, useful order: system roots first, then mounts, then
            // attached media (the hot-plug tail).
            const rank = function(d) {
                if (d.target === "/") return 0
                if (d.target === "/home") return 1
                if (d.target.startsWith("/run/media/") || d.target.startsWith("/media/")) return 4
                return 3
            }
            disks.sort((a, b) => rank(a) - rank(b) || a.target.localeCompare(b.target))
            scope._disks = disks.slice(0, 6)   // clutter guard; gnome-disks covers deep views
            storageProc._buf = []
        }
    }
    // Debounced rescan kick: a plug event fires several inotify lines; one
    // sweep should follow.
    Timer {
        id: storageKick
        interval: 900; repeat: false
        onTriggered: { if (!storageProc.running) storageProc.running = true }
    }
    // Quiet hot-plug listener. Started once per activation (never bound to
    // running: an absent /run/media would make the process exit-immediately
    // and a binding would re-fork it forever). Kills with the activation.
    Process {
        id: mntWatch
        command: ["bash", "-c",
            "[ -d /run/media ] || exit 0; exec inotifywait -m -q -e create,move,delete /run/media 2>/dev/null"
        ]
        running: false
        stdout: SplitParser {
            splitMarker: "\n"
            onRead: function() { storageKick.restart() }
        }
    }

    // ── Static GPU identity cache (keyed by PCI address) ────────────────────
    // Name / iGPU class never change at runtime; caching them (plus the last
    // awake VRAM/temp for suspended boards) keeps the sweep fork-free and
    // wake-free. lspci runs once per GPU, only when sysfs has no product_name.
    // ({}) not {}: a bare {} after a var binding parses as an empty statement
    // block (undefined), which made _gpuStatic[key] throw and abort every parse.
    property var _gpuStatic: ({})
    property var _nameWait: []
    // iGPU heuristics (ported from the old bash grep forks): Apple Silicon
    // (asahi / Metal) is a unified-SoC GPU so it is always integrated; Intel
    // i915/xe is integrated unless the name says Arc; AMD APU codenames /
    // integrated Radeon branding mark APUs. Everything else is a dGPU.
    function _isIgpu(drv, name) {
        const n = name || ""
        if (drv === "asahi") return true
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

    // ── Tiered pollers (single shared set; quiet while both surfaces hidden) ─
    // Core sweep: 5s — the fastest cadence any non-battery target may use.
    // GPU hwmon/power rides every 3rd tick (15s) while the board is idle so
    // gfxoff / runtime-suspend is not exited every poll; busy ticks read live.
    property int _tick: 0
    Timer {
        interval: 5000; repeat: true; triggeredOnStart: true
        running: scope._active
        onTriggered: {
            sysProc._hw = (scope._tick % 3 === 0) ? "hw" : "no"
            scope._tick++
            if (!sysProc.running) sysProc.running = true
        }
    }
    // Battery: keeps the old 2s rate (charger-response feel), tiny sysfs reads.
    Timer {
        interval: 2000; repeat: true; triggeredOnStart: true
        running: scope._active
        onTriggered: { if (!batProc.running) batProc.running = true }
    }
    // Load 10s; uptime folded in every 6th tick (60s — its display only
    // changes by the minute anyway).
    property int _slowTick: 0
    Timer {
        interval: 10000; repeat: true; triggeredOnStart: true
        running: scope._active
        onTriggered: {
            slowProc._withUp = (scope._slowTick % 6 === 0)
            scope._slowTick++
            if (!slowProc.running) slowProc.running = true
        }
    }
    // Storage: slow sizes + one mount-watch launch per activation.
    Timer {
        interval: 120000; repeat: true; triggeredOnStart: true
        running: scope._active
        onTriggered: { if (!storageProc.running) storageProc.running = true }
    }

    // ── Unified target list ───────────────────────────────────────────────
    // Single source of truth shared by the popup rows and the widget tiles.
    // Each target declares how many data series it carries (`n`) and feeds
    // their fractions as s1..s3: n=1 stays a full circle, n=2/3 split the
    // circumference into equal sectors (one trough + proportional fill each).
    // Fill colors follow the Material You rotation: data 1
    // cOnPrimaryFixedVariant, data 2 cInversePrimary, data 3 cWc9,
    // repeating for more. Order: CPU, RAM, Temp, Swap?, NPUs, GPUs, Battery,
    // Load, Uptime, Storage (popup tail). widget:false marks the targets that
    // only earn a dial on the popup — the pinned widget keeps them in its
    // Load/Uptime text footer instead.
    // Integer-step values: the displayed numbers are whole %/degrees, so
    // feeding the same rounded step to the arcs means the 800ms ease only
    // runs when the readout actually changes — not on every poll's fractional
    // jitter (which repainted every canvas at 60fps for nothing).
    readonly property var _targets: {
        let list = []
        // 1. CPU
        list.push({
            key: "cpu", glyph: "󰻠", label: "CPU",
            valStr: Math.round(scope._cpu * 100) + "%", sub: "", sub2: "",
            s1: Math.round(scope._cpu * 100) / 100, c1: scope._fill(0),
            widget: true,
        })
        // 2. RAM — split donut: used + reclaimable cache bands of total
        list.push({
            key: "ram", glyph: "󰍛", label: "RAM",
            valStr: Math.round(scope._ram * 100) + "%",
            sub: scope._fmtVram(scope._ramUsed, scope._ramTotal), sub2: "",
            n: 2,   // used + reclaimable cache → two half sectors
            s1: scope._step(scope._ram), c1: scope._fill(0),
            s2: scope._ramTotal > 0
                ? scope._step(scope._ramCache / scope._ramTotal) : 0,
            c2: scope._fill(1),
            widget: true,
        })
        // 3. Temp — Error palette past the high/critical mark
        const tempHot = scope._tempOk && scope._temp >= 80
        list.push({
            key: "temp", glyph: "󰔏", label: "Temp",
            valStr: scope._tempOk ? Math.round(scope._temp) + "°" : "N/A",
            sub: "", sub2: "",
            s1: scope._tempOk ? Math.min(Math.round(scope._temp), 100) / 100 : 0,
            c1: tempHot ? Theme.cErr : scope._fill(0),
            widget: true,
        })
        // 4. Swap (if present) — same two-sector contract as RAM: percentage
        // arc + size arc. A configured swap device is permanent identity data,
        // so both sectors exist from the start (the gating rule is data
        // availability, not nonzero value) — at 0 use they simply sit empty
        // in their troughs and ease up the moment swap fills. The size sector
        // is used-bytes against the tighter of swap capacity / RAM size, so a
        // huge-but-light swap still reads proportionally (same spirit as the
        // RAM cache band clamp).
        if (scope._swapOk) {
            // Denominator: swap capacity, tightened to RAM size when RAM is
            // the smaller yardstick (mirrors the old spill-pressure feel).
            const den = Math.min(scope._swapTotal,
                scope._ramTotal > 0 ? scope._ramTotal : scope._swapTotal)
            const sizeFrac = den > 0 ? Math.min(1, scope._swapUsed / den) : 0
            list.push({
                key: "swap", glyph: "\u{F04E1}", label: "Swap",
                valStr: Math.round(scope._swap * 100) + "%",
                sub: scope._fmtBytes(scope._swapUsed), sub2: "",
                n: 2,
                s1: scope._step(scope._swap), c1: scope._fill(0),
                s2: scope._step(sizeFrac), c2: scope._fill(1),
                widget: true,
            })
        }
        // 5. NPUs (from SystemMonitorPopupState.npus — identity + busy scanned
        // once per activation, the slowest "poll" of all). Same universal
        // packing as the GPUs: util always, plus a sector for every extra
        // telemetry the accel exposes (temp today; the 5-sector model keeps
        // memory/power ready for NPUs on devices that report them).
        for (let i = 0; i < SystemMonitorPopupState.npus.length; i++) {
            const npu = SystemMonitorPopupState.npus[i]
            const nser = [{ v: (npu.pct || 0) / 100, c: scope._fill(0) }]
            if (npu.temp > 0)
                nser.push({ v: Math.min(npu.temp, 110) / 110,
                            c: npu.temp >= 90 ? Theme.cErr : scope._fill(1) })
            list.push({
                key: "npu" + i, glyph: "󰧑",
                label: "NPU" + (npu.name ? " " + scope._trunc(npu.name, 8) : ""),
                valStr: (npu.pct || 0) + "%",
                sub: "", sub2: npu.temp > 0 ? npu.temp + "°" : "",
                n: nser.length,
                s1: nser[0].v, c1: nser[0].c,
                s2: nser[1] ? nser[1].v : 0, c2: nser[1] ? nser[1].c : Theme.cInversePrimary,
                s3: nser[2] ? nser[2].v : 0, c3: nser[2] ? nser[2].c : Theme.cWc9,
                s4: nser[3] ? nser[3].v : 0, c4: nser[3] ? nser[3].c : Theme.cWc6,
                s5: nser[4] ? nser[4].v : 0, c5: nser[4] ? nser[4].c : Theme.cInversePrimary,
                widget: true,
            })
        }
        // 6. GPUs — one sector per data type the board actually reports, in a
        // fixed priority order (util, VRAM, temp, clock, power). Sectors are
        // gated on data EXISTENCE, not the vendor, so the packing is universal
        // across NVIDIA/AMD/Intel and hybrid / non-hybrid rigs: an iGPU that
        // reports util + a live clock gets two arcs, a discrete board exposing
        // everything gets quarters/fifths. Caption stays vendor-only
        // ("iGPU Intel" / "dGPU AMD") while the cleaned product name still
        // feeds the iGPU heuristic behind it.
        for (let i = 0; i < scope._gpus.length; i++) {
            const gpu = scope._gpus[i]
            const vramFrac = gpu.vramTotal > 0 ? gpu.vramUsed / gpu.vramTotal : 0
            // Clock arc is data-gated on freq EXISTENCE, not on a known ceiling.
            // amdgpu only publishes freq1_input (no freq1_max / pp_dpm_sclk), so
            // when the max is unknown normalise against a nominal boost ceiling
            // instead of dropping the sector — a live 300MHz still reads as a low
            // arc rather than vanishing the way a zero denominator would.
            const clockFrac = gpu.freq > 0
                ? Math.min(1, gpu.freq / (gpu.freqMax > 0 ? gpu.freqMax : 2000)) : 0
            const vendor = (gpu.type === "nvidia" || gpu.type === "nouveau") ? "NVIDIA"
                : (gpu.type === "i915" || gpu.type === "xe") ? "Intel"
                : (gpu.type === "amdgpu" || gpu.type === "radeon") ? "AMD"
                : gpu.type === "asahi" ? "Apple"
                : scope._trunc(gpu.name, 10)
            // Build the value series first (util, VRAM, clock, temp, power) then
            // colour each sector by its POSITION, not its semantic type. A board
            // reporting only util + clock (Intel iGPU, no VRAM/temp) still gets two
            // distinct tones; a full discrete board gets four (util _fill0, VRAM
            // _fill1, clock _fill2, temp _fill3=cWc6). Clock sits above temp so the
            // frequency arc reads before the thermal arc. Temp past the critical
            // mark keeps its error override regardless of position.
            const freqTxt = gpu.freq > 0 ? Math.round(gpu.freq) + "MHz" : ""
            const wattTxt = gpu.watts > 0 ? gpu.watts.toFixed(1) + "W" : ""
            const vramTxt = gpu.vramTotal > 0
                ? scope._fmtVram(gpu.vramUsed, gpu.vramTotal) : ""
            const tempTxt = gpu.temp > 0 ? gpu.temp + "°" : ""
            const tempPow = [tempTxt, wattTxt]
                .filter(function(s) { return s !== "" }).join(" ")
            // Universal, read-based: a GPU whose system read yielded a real
            // engine-busy source (gpu_busy_percent, or NVIDIA via nvidia-smi)
            // shows a util %; everything else — Intel i915/xe, Apple asahi,
            // legacy/unknown parts with no busy node — has no root-free load
            // figure, so lead the dial with the REAL clock instead: headline =
            // live MHz, single arc = clock position (a frequency ratio and RC6
            // both read high on a compositor-driven iGPU, so neither is honest).
            const noUtil = gpu.hasBusy !== true
            let ser, valStr, sub, sub2, sub3
            if (noUtil) {
                ser = [{ v: clockFrac > 0 ? scope._step(clockFrac) : 0 }]
                valStr = freqTxt || "--"
                sub = tempPow; sub2 = ""; sub3 = ""
            } else {
                ser = [{ v: (gpu.pct || 0) / 100 }]
                if (gpu.vramTotal > 0) ser.push({ v: scope._step(vramFrac) })
                if (clockFrac > 0) ser.push({ v: scope._step(clockFrac) })
                if (gpu.temp > 0)
                    ser.push({ v: Math.min(gpu.temp, 110) / 110, hot: gpu.temp >= 90 })
                valStr = (gpu.pct || 0) + "%"
                sub = vramTxt || freqTxt
                sub2 = (vramTxt && freqTxt) ? freqTxt : ""
                sub3 = tempPow
            }
            for (let s = 0; s < ser.length; s++)
                ser[s].c = ser[s].hot ? Theme.cErr : scope._fill(s)
            list.push({
                key: "gpu" + i,
                glyph: gpu.isIgpu ? "󱤓" : "󰢮",
                label: (gpu.isIgpu ? "iGPU " : "dGPU ") + vendor,
                valStr: valStr, sub: sub, sub2: sub2, sub3: sub3,
                n: ser.length,
                s1: ser[0].v, c1: ser[0].c,
                s2: ser[1] ? ser[1].v : 0, c2: ser[1] ? ser[1].c : Theme.cInversePrimary,
                s3: ser[2] ? ser[2].v : 0, c3: ser[2] ? ser[2].c : Theme.cWc9,
                s4: ser[3] ? ser[3].v : 0, c4: ser[3] ? ser[3].c : Theme.cWc6,
                s5: ser[4] ? ser[4].v : 0, c5: ser[4] ? ser[4].c : Theme.cInversePrimary,
                widget: true,
            })
        }
        // 7. Battery — laptops only; hidden on desktops. 2s tier.
        if (scope._hasBat) {
            const bPct = scope._batPct
            const bSta = scope._batStatus
            list.push({
                key: "bat",
                // The arc already encodes charge level, and the fill colour
                // encodes state (green charging / cErr low), so no extra
                // battery icon inside the ring — the caption glyph only
                // signals power state: bolt when plugged/charging, alert
                // battery when very low, plain otherwise.
                glyph: bSta !== "Discharging" ? "\u{F140C}"
                       : bPct <= 20 ? "\u{F12A1}" : "\u{F0EC3}",
                label: "Battery",
                valStr: bPct + "%",
                sub: "", sub2: "",
                s1: bPct / 100,
                c1: bPct <= 20 ? Theme.cErr
                   : bSta === "Charging" ? Qt.rgba(0.3, 0.9, 0.5, 1)
                     : scope._fill(0),
                widget: true,
            })
        }
        // 8. Load — slow tier (10s); radial normalised by logical cores.
        // Popup-only: the widget keeps the text footer.
        list.push({
            key: "load", glyph: "󰒋", label: "Load",
            valStr: scope._load,
            // Ring-width budget: short strings only — the 5/15 averages ride
            // the dimmed third line, core count the second.
            sub: scope._ncores > 1 ? scope._ncores + " cores" : "",
            sub2: scope._load5 && scope._load5 !== "0.00"
                ? scope._load5 + " / " + scope._load15 : "",
            // Single arc (load1 vs core count): the 5/15 averages are text
            // lines, not extra sectors — Load doesn't earn split arcs.
            s1: Math.min(1, (parseFloat(scope._load) || 0) / scope._ncores),
            c1: scope._fill(0),
            widget: false,
        })
        // 9. Uptime — minute tier; the ring rides a 24 h day cycle.
        list.push({
            key: "up", glyph: "󰅐", label: "Uptime",
            valStr: scope._uptime, sub: "", sub2: "",
            smallText: true,
            s1: (scope._uptimeSec % 86400) / 86400,
            c1: scope._fill(0),
            widget: false,
        })
        // 10. Storage — one used-fraction dial per real filesystem. Free space
        // IS the trough; no second band is painted over the ring (that made
        // the data arc indistinguishable from the track). 120s sizes +
        // hot-plug kicks. Popup-only. Glyph encodes the drive kind: internal
        // NVMe/SATA — including enclosed drives like this host's SK668 in its
        // device case — share the System disk icon; USB-attached volumes get
        // U+F0553; genuine flash drives (USB + removable=1) get U+F129E.
        for (let i = 0; i < scope._disks.length; i++) {
            const d = scope._disks[i]
            const frac = d.size > 0 ? d.used / d.size : 0
            list.push({
                key: "disk" + i,
                glyph: d.kind === "flash" ? "\u{F129E}"
                       : d.kind === "usb" ? "\u{F0553}" : "󰋊",
                label: d.label,
                valStr: Math.round(frac * 100) + "%",
                sub: scope._fmtVram(d.used, d.size), sub2: "",
                s1: scope._step(frac), c1: scope._fill(0),
                widget: false,
            })
        }
        return list
    }
    // Targets that earn a widget tile (Load/Uptime/Storage stay popup-side).
    readonly property var _widgetTargets: _targets.filter(function(t) { return t.widget !== false })

    // ── Chart donut dial ──────────────────────────────────────────────────
    // Chart donut in Battery.qml's arc language: a single-data target keeps a
    // full-circle trough + proportional fill; a multi-data target (splits 2
    // or 3) divides the circumference into EQUAL SECTORS — each data type
    // owns one sector with its OWN tonal trough, its fill growing only along
    // that sector, series colours rotating through the Material You
    // containers. No stacking, no sum-scaling, no overdraw — a fill can
    // never be mistaken for the track. Center carries value + sub(+sub2);
    // the widget variant also stacks the metric glyph above the value.
    component DonutGauge: Item {
        id: dg
        property real  s1: 0
        property real  s2: 0
        property real  s3: 0
        property real  s4: 0
        property real  s5: 0
        property color c1: Theme.cOnPrimaryFixedVariant
        property color c2: Theme.cInversePrimary
        property color c3: Theme.cWc9
        property color c4: Theme.cWc6
        property color c5: Theme.cInversePrimary
        property string glyph:    ""
        property string valStr:   "--"
        property string sub:      ""
        property string sub2:     ""
        property string sub3:     ""   // 4th stacked line (popup GPU: clock above
                                        // temp so a wide string never shrinks
                                        // into the arc; widget folds it into sub2)
        property bool   subGlyph: false   // sub is a Nerd-Font icon (battery state)
        property bool   glyphIn:  false   // draw the metric glyph inside the ring (widget)
        property bool   smallText: false  // long strings ("2d 5h 12m") drop a size
        property int    splits: 1         // data-series count: 1 = full circle,
                                          // 2..5 = equal circumference sectors
        property int    ringSize: 84
        property bool   animate:  true    // both surfaces ease between syncs

        // Smooth fills across the slow polls: every split rides an eased
        // 800 ms animation, so a 5s sync still looks alive.
        Behavior on s1 { enabled: dg.animate; NumberAnimation { duration: 800; easing.type: Easing.OutCubic } }
        Behavior on s2 { enabled: dg.animate; NumberAnimation { duration: 800; easing.type: Easing.OutCubic } }
        Behavior on s3 { enabled: dg.animate; NumberAnimation { duration: 800; easing.type: Easing.OutCubic } }
        Behavior on s4 { enabled: dg.animate; NumberAnimation { duration: 800; easing.type: Easing.OutCubic } }
        Behavior on s5 { enabled: dg.animate; NumberAnimation { duration: 800; easing.type: Easing.OutCubic } }

        implicitWidth:  ringSize
        implicitHeight: ringSize

        Canvas {
            id: donutC
            anchors.fill: parent

            property real   _s1: dg.s1
            property real   _s2: dg.s2
            property real   _s3: dg.s3
            property real   _s4: dg.s4
            property real   _s5: dg.s5
            property color  _c1: dg.c1
            property color  _c2: dg.c2
            property color  _c3: dg.c3
            property color  _c4: dg.c4
            property color  _c5: dg.c5
            property string _vt: dg.valStr
            property string _sb: dg.sub
            property string _s2t: dg.sub2
            property string _s3t: dg.sub3
            property string _gl: dg.glyphIn ? dg.glyph : ""
            property bool   _sg: dg.subGlyph
            property bool   _sm: dg.smallText
            on_S1Changed: requestPaint()
            on_S2Changed: requestPaint()
            on_S3Changed: requestPaint()
            on_S4Changed: requestPaint()
            on_S5Changed: requestPaint()
            on_C1Changed: requestPaint()
            on_C2Changed: requestPaint()
            on_C3Changed: requestPaint()
            on_C4Changed: requestPaint()
            on_C5Changed: requestPaint()
            on_VtChanged: requestPaint()
            on_SbChanged: requestPaint()
            on_S2tChanged: requestPaint()
            on_S3tChanged: requestPaint()
            on_GlChanged: requestPaint()
            on_SgChanged: requestPaint()
            on_SmChanged: requestPaint()
            Component.onCompleted: requestPaint()

            onPaint: {
                const ctx = getContext("2d")
                ctx.clearRect(0, 0, width, height)
                const cx = width/2, cy = height/2
                const lw = dg.ringSize >= 98 ? 8 : (dg.ringSize >= 80 ? 7 : 6)
                const r = cx - lw / 2 - 1
                const TAU = Math.PI * 2
                const onS = Theme.cOnSecondary
                const trough = Qt.rgba(onS.r, onS.g, onS.b, 0.20).toString()
                const vs = [Math.max(0, Math.min(1, _s1)),
                           Math.max(0, Math.min(1, _s2)),
                           Math.max(0, Math.min(1, _s3)),
                           Math.max(0, Math.min(1, _s4)),
                           Math.max(0, Math.min(1, _s5))]
                const cs = [_c1, _c2, _c3, _c4, _c5]
                ctx.lineWidth = lw
                ctx.lineCap = "round"
                const n = Math.max(1, Math.min(5, dg.splits))
                // Small-but-real data stays visible: a nonzero value always
                // paints at least a ~8° tick in its sector (10M/2.0G VRAM is
                // ~0.5% — without this it vanishes into the round cap).
                const minA = 0.14
                if (n === 1) {
                    // Single data type: tonal full-circle trough + one
                    // proportional fill arc from 12 o'clock.
                    ctx.beginPath(); ctx.arc(cx, cy, r, 0, TAU)
                    ctx.strokeStyle = trough; ctx.stroke()
                    if (vs[0] > 0.001) {
                        ctx.beginPath()
                        ctx.arc(cx, cy, r, -Math.PI/2,
                                -Math.PI/2 + Math.max(vs[0]*TAU, minA))
                        ctx.strokeStyle = cs[0].toString(); ctx.stroke()
                    }
                } else {
                    // Multi-data source: split the circumference into n equal
                    // sectors (the Battery.qml side-arc language) — sector i
                    // carries data type i: its own trough across the sector,
                    // its own fill grown proportionally along it. Round gaps
                    // at the sector borders keep the series distinct.
                    const span = TAU / n
                    const gap = span * 0.14
                    for (let i = 0; i < n; i++) {
                        const a0 = -Math.PI/2 + i*span + gap/2
                        const a1 = -Math.PI/2 + (i+1)*span - gap/2
                        ctx.beginPath(); ctx.arc(cx, cy, r, a0, a1)
                        ctx.strokeStyle = trough; ctx.stroke()
                        if (vs[i] > 0.001) {
                            const sweep = Math.min(a1 - a0, Math.max((a1 - a0)*vs[i], minA))
                            ctx.beginPath()
                            ctx.arc(cx, cy, r, a0, a0 + sweep)
                            ctx.strokeStyle = cs[i].toString(); ctx.stroke()
                        }
                    }
                }

                // Ring interior: [glyph] value / sub / sub2 stacked. Every
                // line is font-fitted to the circle's inner width, so long
                // telemetry strings ("28.6G/461.8G") shrink instead of
                // extending over the arc stroke (Material supporting-text
                // hierarchy: bold primary, then two dimmed lines).
                ctx.textAlign = "center"
                const innerW = 2 * (r - lw / 2) - 10
                const fit = function(prefix, px, fam, txt) {
                    let s = px
                    ctx.font = prefix + s + "px '" + fam + "'"
                    while (s > 6 && ctx.measureText(txt).width > innerW) {
                        s--
                        ctx.font = prefix + s + "px '" + fam + "'"
                    }
                }
                ctx.fillStyle = Qt.rgba(onS.r, onS.g, onS.b, 0.94).toString()
                if (_gl) {
                    if (_s3t) {
                        // dGPU widget: glyph + value + VRAM + clock + temp —
                        // five rows. The glyph and value shrink so the clock
                        // sits directly above the temp instead of folding into
                        // one wide "300MHz 43°" string that reaches the arc.
                        ctx.font = "10px '" + Config.fontFamily + "'"
                        ctx.textBaseline = "bottom"
                        ctx.fillStyle = Theme.cInversePrimary.toString()
                        ctx.fillText(_gl, cx, cy - 23)
                        ctx.fillStyle = Qt.rgba(onS.r, onS.g, onS.b, 0.94).toString()
                        fit("bold ", 14, Config.labelFont, _vt)
                        ctx.textBaseline = "middle"
                        ctx.fillText(_vt, cx, cy - 12)
                        const dsubs = [_sb, _s2t, _s3t].filter(function(s) { return s })
                        let dy = cy - 3
                        for (let li = 0; li < dsubs.length; li++) {
                            fit("", 9, Config.labelFont, dsubs[li])
                            ctx.textBaseline = "top"
                            ctx.fillStyle = Qt.rgba(onS.r, onS.g, onS.b,
                                            li === 0 ? 0.82 : 0.7).toString()
                            ctx.fillText(dsubs[li], cx, dy)
                            dy += 10
                        }
                    } else {
                        // Widget stack: glyph / value / sub / sub2. Non-dense
                        // dials keep the roomy 4-row layout (iGPU reads its MHz
                        // on the sub row; nothing overflows the arc).
                        ctx.font = "12px '" + Config.fontFamily + "'"
                        ctx.textBaseline = "bottom"
                        ctx.fillStyle = Theme.cInversePrimary.toString()
                        ctx.fillText(_gl, cx, _s2t ? cy - 16 : cy - 12)
                        ctx.fillStyle = Qt.rgba(onS.r, onS.g, onS.b, 0.94).toString()
                        fit("bold ", _sm ? 13 : 17, Config.labelFont, _vt)
                        ctx.textBaseline = "middle"
                        ctx.fillText(_vt, cx, _s2t ? cy - 5 : cy - 1)
                        if (_sb) {
                            // Battery state glyph in icon font; shifted ~1px
                            // left to cancel its extra left side-bearing.
                            if (_sg) ctx.font = "13px '" + Config.fontFamily + "'"
                            else fit("", 10, Config.labelFont, _sb)
                            ctx.textBaseline = "top"
                            ctx.fillStyle = Qt.rgba(onS.r, onS.g, onS.b, 0.78).toString()
                            ctx.fillText(_sb, _sg ? cx - 1 : cx, _s2t ? cy + 3 : cy + 8)
                        }
                        if (_s2t) {
                            fit("", 10, Config.labelFont, _s2t)
                            ctx.textBaseline = "top"
                            ctx.fillStyle = Qt.rgba(onS.r, onS.g, onS.b, 0.7).toString()
                            ctx.fillText(_s2t, cx, cy + 15)
                        }
                    }
                } else if (_sb) {
                    // Popup stack: value + up to three supporting lines (sub /
                    // sub2 / sub3). GPU tiles use the third to sit the clock
                    // directly above the temp, so a wide "300MHz 43°" reads as
                    // two short lines instead of shrinking into the ring stroke.
                    const subs = [_sb, _s2t, _s3t].filter(function(s) { return s })
                    const nn = subs.length
                    fit("bold ", _sm ? 13 : 17, Config.labelFont, _vt)
                    ctx.textBaseline = "bottom"
                    ctx.fillText(_vt, cx, cy - (nn >= 3 ? 9 : nn === 2 ? 4 : 2))
                    let yy = cy - (nn >= 3 ? 7 : nn === 2 ? 2 : 0)
                    const step = nn >= 3 ? 11 : 12
                    for (let li = 0; li < nn; li++) {
                        const g1 = (_sg && li === 0)
                        if (g1) ctx.font = "14px '" + Config.fontFamily + "'"
                        else fit("", li === 0 ? 11 : 10, Config.labelFont, subs[li])
                        ctx.textBaseline = "top"
                        ctx.fillStyle = Qt.rgba(onS.r, onS.g, onS.b,
                                        li === 0 ? 0.94 : 0.7).toString()
                        ctx.fillText(subs[li], g1 ? cx - 1 : cx, yy)
                        yy += step
                    }
                } else {
                    fit("bold ", _sm ? 13 : 17, Config.labelFont, _vt)
                    ctx.textBaseline = "middle"
                    ctx.fillText(_vt, cx, cy - 2)
                }
            }
        }
    }

    // ── Popup dial tile: donut + glyph/label caption row ──────────────────
    component DialCard: Item {
        id: dc
        // t is bound at instantiation (and re-points as scope._targets
        // rebuilds); the inner Repeater's injected `index` is declared on
        // the delegate instantiation — required properties on the component
        // DEFINITION are not satisfied by view injection.
        required property var t
        implicitWidth: 134
        implicitHeight: 128

        DonutGauge {
            id: dial
            anchors.horizontalCenter: parent.horizontalCenter
            anchors.top: parent.top
            ringSize: 102
            splits: dc.t ? (dc.t.n || 1) : 1
            s1: dc.t ? dc.t.s1 : 0
            s2: dc.t ? (dc.t.s2 || 0) : 0
            s3: dc.t ? (dc.t.s3 || 0) : 0
            s4: dc.t ? (dc.t.s4 || 0) : 0
            s5: dc.t ? (dc.t.s5 || 0) : 0
            c1: dc.t ? dc.t.c1 : Theme.cOnPrimaryFixedVariant
            c2: dc.t ? (dc.t.c2 || Theme.cInversePrimary) : Theme.cInversePrimary
            c3: dc.t ? (dc.t.c3 || Theme.cWc9) : Theme.cWc9
            c4: dc.t ? (dc.t.c4 || Theme.cWc6) : Theme.cWc6
            c5: dc.t ? (dc.t.c5 || Theme.cInversePrimary) : Theme.cInversePrimary
            valStr:   dc.t ? dc.t.valStr : "--"
            sub:      dc.t ? (dc.t.sub || "") : ""
            sub2:     dc.t ? (dc.t.sub2 || "") : ""
            sub3:     dc.t ? (dc.t.sub3 || "") : ""
            subGlyph: dc.t ? dc.t.subGlyph === true : false
            smallText: dc.t ? dc.t.smallText === true : false
        }

        // Caption under the ring: metric glyph + short label. GPU tiles carry
        // the vendor-prefixed name in the label itself, so no gap text needed.
        Row {
            anchors.horizontalCenter: parent.horizontalCenter
            anchors.bottom: parent.bottom
            spacing: 4
            Text {
                visible: dc.t ? (dc.t.label || "") !== "" : false
                text: dc.t ? dc.t.glyph : ""
                color: Theme.cInversePrimary
                font.pixelSize: 13; font.family: Config.fontFamily
                anchors.verticalCenter: parent.verticalCenter
            }
            Text {
                visible: dc.t ? (dc.t.label || "") !== "" : false
                text: dc.t ? dc.t.label : ""
                color: Theme.cOnSecondary
                font.pixelSize: 11; font.family: Config.labelFont
                anchors.verticalCenter: parent.verticalCenter
            }
        }
    }

    // ── Widget per-dial mini card ──────────────────────────────────────────
    // Each dial gets its own circular tile so the widget reads as a clean
    // vertical cluster of Material You mini dials instead of one slab. All
    // tiles live inside the single PinnedWidgetWindow body, so one drag
    // anywhere still moves the whole grid.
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

        // Mini twin of the popup donut: same sector splits (used/cache, GPU
        // util/VRAM/temp), the same 800ms eased fills (legacy parity — the
        // widget animates smoothly too now), and the metric glyph stacked
        // inside the ring since there is no caption row. Integer-stepped
        // inputs keep repaint bursts rare: the ease only runs when the
        // displayed number actually changed.
        DonutGauge {
            anchors.centerIn: parent
            ringSize: 96
            glyphIn: true
            splits: wdc.dial ? (wdc.dial.n || 1) : 1
            s1: wdc.dial ? wdc.dial.s1 : 0
            s2: wdc.dial ? (wdc.dial.s2 || 0) : 0
            s3: wdc.dial ? (wdc.dial.s3 || 0) : 0
            s4: wdc.dial ? (wdc.dial.s4 || 0) : 0
            s5: wdc.dial ? (wdc.dial.s5 || 0) : 0
            c1: wdc.dial ? wdc.dial.c1 : Theme.cOnPrimaryFixedVariant
            c2: wdc.dial ? (wdc.dial.c2 || Theme.cInversePrimary) : Theme.cInversePrimary
            c3: wdc.dial ? (wdc.dial.c3 || Theme.cWc9) : Theme.cWc9
            c4: wdc.dial ? (wdc.dial.c4 || Theme.cWc6) : Theme.cWc6
            c5: wdc.dial ? (wdc.dial.c5 || Theme.cInversePrimary) : Theme.cInversePrimary
            glyph:    wdc.dial ? (wdc.dial.glyph || "") : ""
            valStr:   wdc.dial ? wdc.dial.valStr : "--"
            sub:      wdc.dial ? (wdc.dial.sub || "") : ""
            sub2:     wdc.dial ? (wdc.dial.sub2 || "") : ""
            sub3:     wdc.dial ? (wdc.dial.sub3 || "") : ""
            subGlyph: wdc.dial ? wdc.dial.subGlyph === true : false
            smallText: wdc.dial ? wdc.dial.smallText === true : false
        }
    }

    // ── Widget Load / Uptime footer card (bars, no radials — popup-only) ──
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
                Layout.alignment: Qt.AlignVCenter
            }
            Text {
                text: "Load: " + wfc.root._load; color: Theme.cOnPrimary
                font.pixelSize: 10; font.family: Config.labelFont
                Layout.alignment: Qt.AlignVCenter
            }
            Item { Layout.fillWidth: true; Layout.preferredWidth: 1 }
            Text {
                text: "󰅐"; color: Theme.cOnSecondary
                font.pixelSize: 11; font.family: Config.fontFamily
                Layout.alignment: Qt.AlignVCenter
            }
            Text {
                text: "Up: " + wfc.root._uptime; color: Theme.cOnPrimary
                font.pixelSize: 10; font.family: Config.labelFont
                Layout.alignment: Qt.AlignVCenter
            }
        }
    }

    // ── Dials Card (popup panel) ──────────────────────────────────────────
    // 4 main source targets per row, each row centered, so a trailing row of
    // 1–3 sits in the middle before the layout wraps (battery is the last
    // data radial; Load/Uptime/Storage trail it on the utility tail).
    component GaugesCard: Rectangle {
        id: cardRoot
        required property var root

        radius: 16
        color: Qt.rgba(Theme.cSurfaceTint.r, Theme.cSurfaceTint.g,
                       Theme.cSurfaceTint.b, 0.65)
        border.width: 1
        border.color: Qt.rgba(Theme.cScrim.r, Theme.cScrim.g, Theme.cScrim.b, 0.85)

        // Unified target list lives on `scope._targets` so the popup rows and
        // the widget's per-dial cards read from a single source.
        readonly property var _targets: cardRoot.root._targets
        readonly property int _rowCount: Math.ceil(_targets.length / 4)

        implicitWidth:  4 * 134 + 3 * 14 + 28
        implicitHeight: _rowCount * 128 + Math.max(0, _rowCount - 1) * 8 + 24

        ColumnLayout {
            anchors {
                top: parent.top
                bottom: parent.bottom
                horizontalCenter: parent.horizontalCenter
                topMargin: 12
                bottomMargin: 12
            }
            width: cardRoot.implicitWidth - 28
            spacing: 8

            Repeater {
                model: cardRoot._rowCount
                delegate: RowLayout {
                    id: rowDel
                    required property int index
                    Layout.alignment: Qt.AlignHCenter
                    spacing: 14

                    Repeater {
                        // INTEGER models on both levels. The previous
                        // JS-slice model handed the Repeater a brand-new
                        // array on every recompute — and _targets rebuilds
                        // with each 2s battery tick — and a model-identity
                        // change destroys + recreates every tile. That was
                        // the flicker, and fresh tiles initialise at their
                        // final value, so the 800ms Behaviors never ran
                        // (the snapping). With count models the delegates
                        // persist and only their bindings update, so fills
                        // ease through their troughs again.
                        model: Math.min(4, Math.max(0, cardRoot._targets.length - rowDel.index * 4))
                        delegate: DialCard {
                            required property int index
                            // rowDel can already be null when the row is being
                            // torn down (rowCount shrink / popup close) and the
                            // binding re-evaluates once more — guard it.
                            t: rowDel ? cardRoot._targets[rowDel.index * 4 + index] : null
                        }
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
            // comes from _swapOk/_gpus/npus/_hasBat/_disks, so an unpublished
            // card stands at its 3-dial placeholder height.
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

        // Split-card widget: a 2-column vertical grid of per-dial mini donuts
        // plus a separate full-width Load/Uptime text tile. No unifying slab —
        // each tile draws its own border. The whole cluster sits in one
        // PinnedWidgetWindow body, so a single drag anywhere moves everything
        // together.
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
                        // Stable int model — delegates persist across the polls
                        // instead of being recreated each cycle (which re-ran the
                        // 0→value enter animation and made the tiles "pulse").
                        model: scope._widgetTargets.length
                        delegate: WidgetDialCard {
                            required property int index
                            root: scope
                            dial: scope._widgetTargets[index]
                            // Lone tile on an odd final row spans both columns and
                            // centers, mirroring the popup's partial-row centering.
                            readonly property bool _lastOdd: scope._widgetTargets.length % 2 === 1
                                                             && index === scope._widgetTargets.length - 1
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
