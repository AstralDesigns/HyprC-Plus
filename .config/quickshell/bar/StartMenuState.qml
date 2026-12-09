pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Io

// ═══════════════════════════════════════════════════════════════════════════
//  StartMenuState — brightness, volume, network, bluetooth, recorder,
//  screenshot, user icon. All state + processes live in the bar process.
// ═══════════════════════════════════════════════════════════════════════════

Item {
    id: sm
    visible: false

    // ── Visibility ────────────────────────────────────────────────────────
    property bool menuVisible: false
    function toggle() { sm.menuVisible = !sm.menuVisible }
    function open()   {
        sm.menuVisible = true
        if (!volReadProc.running) volReadProc.running = true
        if (!micReadProc.running) micReadProc.running = true
        if (!micActiveProc.running) micActiveProc.running = true
        if (!micSourcesProc.running) micSourcesProc.running = true
        if (!nightLightStatusProc.running) nightLightStatusProc.running = true
    }
    function close()  { sm.menuVisible = false }

    readonly property bool _pollActive: menuVisible

    onMenuVisibleChanged: {
        if (!menuVisible) return
        // Mutual exclusion in every bar mode, not only fused (FusedPopups.closeOtherPanels).
        // Reuses this handler rather than adding a second one: QML allows only
        // one onXChanged per object, and the later declaration would win.
        FusedPopups.closeOtherPanels("start")
        if (!volReadProc.running) volReadProc.running = true
        if (!micReadProc.running) micReadProc.running = true
        if (!micActiveProc.running) micActiveProc.running = true
        if (!micSourcesProc.running) micSourcesProc.running = true
        if (!blReadProc.running) blReadProc.running = true
        if (!netStatusProc.running) netStatusProc.running = true
        if (!netSavedProc.running) netSavedProc.running = true
        if (!btStatusProc.running) btStatusProc.running = true
        if (!nightLightStatusProc.running) nightLightStatusProc.running = true
        if (!netRateProc.running) netRateProc.running = true
        if (!sm.hotspotBusy && !hotspotStatusProc.running) hotspotStatusProc.running = true
    }

    // ── Network scan state ──────────────────────────────────────────────
    property bool netScanProcRunning: false
    property bool netSavedProcRunning: false
    function startNetScan() {
        if (sm.netPasswordSSID !== "") return
        // Open the gate immediately so the follow-up auto-scan after this
        // manual refresh isn't blocked by the 30-second cooldown.
        _autoScanGate.open()
        if (!netSavedProc.running) netSavedProc.running = true
        if (!netRescanProc.running) netRescanProc.running = true
        if (!netEthProc.running) netEthProc.running = true
    }

    // ── BT status state ─────────────────────────────────────────────────
    property bool btStatusProcRunning: false
    function startBtStatus() {
        if (!btStatusProc.running) btStatusProc.running = true
    }

    // ── Brightness ───────────────────────────────────────────────────────────
    property real backlightValue: 1.0; property real backlightMax: 100
    property bool _backlightUserChanging: false
    Timer { id: backlightUserChangingTimer; interval: 400; repeat: false
        onTriggered: { sm._backlightUserChanging = false } }
    Process { id: blReadProc
        command:["brightnessctl","-m"]
        stdout: SplitParser { splitMarker:"\n"; onRead: function(l){
            const p=l.split(",")
            if(p.length>=5){
                sm.backlightMax=parseFloat(p[4])||4882
                if (!sm._backlightUserChanging)
                    sm.backlightValue=parseFloat(p[3].replace("%",""))/100
            }
        }}
    }
    Process { id: blSetProc; property string _val:""; property string _queued:""
        command:["brightnessctl","s",blSetProc._val]
        onExited: { if(_queued!==""){ _val=_queued; _queued=""; running=true } else { backlightUserChangingTimer.restart() } }
    }
    function setBacklight(v){
        sm._backlightUserChanging = true
        backlightUserChangingTimer.restart()
        const n=String(Math.round(v*sm.backlightMax))
        if(blSetProc.running){ blSetProc._queued=n } else { blSetProc._val=n; blSetProc.running=true }
    }
    // Fast poll only while start menu is open (slider responsiveness).
    Timer { interval:200; repeat:true; running: sm._pollActive
        onTriggered: { if(!blReadProc.running) blReadProc.running=true } }

    // ── Volume ────────────────────────────────────────────────────────────────
    property real volumeValue: 0.5; property bool volumeMuted: false
    Process { id: volReadProc; property var _b:[]
        command:["bash","-c","pactl get-sink-volume @DEFAULT_SINK@ && pactl get-sink-mute @DEFAULT_SINK@"]
        stdout: SplitParser { splitMarker:"\n"; onRead: function(l){ const vm=l.match(/(\d+)%/); if(vm) sm.volumeValue=parseInt(vm[1])/100; if(l.includes("Mute:")) sm.volumeMuted=l.includes("yes") } }
        onRunningChanged: if(running) _b=[]
    }
    Process { id: volSetProc; property string _cmd:""; property string _queued:""
        command:["bash","-c",volSetProc._cmd]
        onExited: { if(_queued!==""){ _cmd=_queued; _queued=""; running=true } else muteRefreshTimer.restart() }
    }
    function setVolume(v){ const c="pactl set-sink-volume @DEFAULT_SINK@ "+Math.round(v*100)+"%"; NotificationsState._armVolumeSuppress(3000); if(volSetProc.running){ volSetProc._queued=c } else { volSetProc._cmd=c; volSetProc.running=true } }
    function toggleMute(){ const c="pactl set-sink-mute @DEFAULT_SINK@ toggle"; if(volSetProc.running){ volSetProc._queued=c } else { volSetProc._cmd=c; volSetProc.running=true; muteRefreshTimer.restart() } }
    Timer { id:muteRefreshTimer; interval:350; repeat:false; onTriggered: if(!volReadProc.running) volReadProc.running=true }
    Timer { interval:200; repeat:true; running: sm._pollActive
        onTriggered: { if(!volReadProc.running) volReadProc.running=true } }

    // ── Microphone ───────────────────────────────────────────────────────────
    // micActive tracks whether any app currently holds an open recording
    // stream against a genuine input device (not a sink .monitor). Used to
    // pulse the mute toggle like the recorder button. See micActiveProc.
    property real micValue: 0.5; property bool micMuted: false; property bool micActive: false
    property var micInputs: []
    property string micDefaultName: ""
    Process { id: micReadProc
        command:["bash","-c","pactl get-source-volume @DEFAULT_SOURCE@ && pactl get-source-mute @DEFAULT_SOURCE@"]
        stdout: SplitParser { splitMarker:"\n"; onRead: function(l){ const vm=l.match(/(\d+)%/); if(vm) sm.micValue=parseInt(vm[1])/100; if(l.includes("Mute:")) sm.micMuted=l.includes("yes") } }
    }
    Process { id: micSetProc; property string _cmd:""; property string _queued:""
        command:["bash","-c",micSetProc._cmd]
        onExited: { if(_queued!==""){ _cmd=_queued; _queued=""; running=true } else micMuteRefreshTimer.restart() }
    }
    function setMic(v){ const c="pactl set-source-volume @DEFAULT_SOURCE@ "+Math.round(v*100)+"%"; if(micSetProc.running){ micSetProc._queued=c } else { micSetProc._cmd=c; micSetProc.running=true } }
    function toggleMicMute(){ sm.micMuted = !sm.micMuted; const c="pactl set-source-mute @DEFAULT_SOURCE@ toggle"; if(micSetProc.running){ micSetProc._queued=c } else { micSetProc._cmd=c; micSetProc.running=true; micMuteRefreshTimer.restart() } }
    Timer { id:micMuteRefreshTimer; interval:350; repeat:false; onTriggered: if(!micReadProc.running) micReadProc.running=true }
    Timer { interval:200; repeat:true; running: sm._pollActive
        onTriggered: { if(!micReadProc.running) micReadProc.running=true } }

    // Only source-outputs attached to a genuine (non-monitor) input device
    // count as "mic active" — a plain `source-outputs` list also includes
    // streams capturing a sink's .monitor (e.g. Cava, screen/system-audio
    // recorders), which run continuously and would otherwise make this
    // look permanently active regardless of whether the mic itself is used.
    Process { id: micActiveProc
        command:["bash","-c",
            "MONS=$(pactl list short sources 2>/dev/null | awk -F'\\t' '$2 ~ /\\.monitor$/ {print $1}'); " +
            "pactl list source-outputs 2>/dev/null | awk -v mons=\"$MONS\" '" +
            "BEGIN { n = split(mons, arr, \"\\n\"); for (i = 1; i <= n; i++) monset[arr[i]] = 1 } " +
            "/^Source Output #/ { active = 1 } " +
            "active && /^[[:space:]]*Source:/ { split($0, a, \": \"); if (!(a[2] in monset)) print \"REAL\"; active = 0 }" +
            "'"
        ]
        stdout: StdioCollector { onStreamFinished: { sm.micActive = this.text.includes("REAL") } }
    }
    Timer { interval:1000; repeat:true; running: sm._pollActive; triggeredOnStart: true
        onTriggered: { if(!micActiveProc.running) micActiveProc.running=true } }

    Process { id: micSourcesProc
        command:["bash","-c",
            "DEF=$(pactl get-default-source 2>/dev/null); " +
            "pactl list sources 2>/dev/null | awk -v def=\"$DEF\" '" +
            "function esc(s) { gsub(/\\\\/,\"\\\\\\\\\",s); gsub(/\"/,\"\\\\\\\"\",s); return s } " +
            "function flush() { " +
            "  if (name != \"\" && name !~ /\\.monitor$/) { " +
            "    if (n++) printf \",\"; " +
            "    lab = (desc != \"\" ? desc : name); " +
            "    printf \"{\\\"name\\\":\\\"%s\\\",\\\"label\\\":\\\"%s\\\",\\\"isDefault\\\":%s}\", esc(name), esc(lab), (name==def?\"true\":\"false\") " +
            "  } name=\"\"; desc=\"\" " +
            "} " +
            "BEGIN { printf \"[\" } " +
            "/^Source #/ { flush() } " +
            "$1==\"Name:\" { name=$2 } " +
            "$1==\"Description:\" { desc=$0; sub(/^[^:]+:[ \\t]*/,\"\",desc) } " +
            "END { flush(); printf \"]\" }'"
        ]
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    const arr = JSON.parse(this.text.trim() || "[]")
                    const out = []
                    let defName = ""
                    for (let i = 0; i < arr.length; i++) {
                        const it = arr[i]
                        if (!it || !it.name) continue
                        let lab = String(it.label || it.name)
                            .replace(/\s+Analog Stereo$/i, "")
                            .replace(/\s+Digital Stereo$/i, "")
                            .replace(/\s+Multichannel$/i, "")
                        out.push({ name: it.name, label: lab, isDefault: !!it.isDefault })
                        if (it.isDefault) defName = it.name
                    }
                    sm.micInputs = out
                    sm.micDefaultName = defName
                } catch (e) { }
            }
        }
    }
    Process { id: micInputSetProc; property string _cmd:""
        command:["bash","-c",micInputSetProc._cmd]
        onExited: {
            if (!micSourcesProc.running) micSourcesProc.running = true
            if (!micReadProc.running) micReadProc.running = true
        }
    }
    function setMicInput(name) {
        if (!name || name === sm.micDefaultName) return
        const n = String(name).replace(/'/g, "'\\''")
        micInputSetProc._cmd =
            "pactl set-default-source '" + n + "' && " +
            "pactl list short source-outputs 2>/dev/null | awk '{print $1}' | " +
            "xargs -r -I{} pactl move-source-output {} '" + n + "' 2>/dev/null; true"
        micInputSetProc.running = true
        const next = []
        for (let i = 0; i < sm.micInputs.length; i++) {
            const it = sm.micInputs[i]
            next.push({ name: it.name, label: it.label, isDefault: it.name === name })
        }
        sm.micInputs = next
        sm.micDefaultName = name
    }
    Timer { interval:2500; repeat:true; running: sm._pollActive; triggeredOnStart: true
        onTriggered: { if(!micSourcesProc.running) micSourcesProc.running=true } }

    // ── Clock tick ────────────────────────────────────────────────────────
    property date _now: new Date()
    Timer { interval:10000; repeat:true; running: sm._pollActive
        onTriggered: sm._now = new Date() }

    // ── Night light (hyprsunset) ────────────────────────────────────────
    readonly property string _scriptDir: Quickshell.env("HOME") + "/.config/quickshell/bar/scripts"
    property bool nightLightOn: false
    Process { id: nightLightStatusProc
        command:[sm._scriptDir + "/hyprland-hyprsunset.sh", "status"]
        stdout: SplitParser { splitMarker:"\n"; onRead: function(l){ sm.nightLightOn = l.trim() === "on" } }
        Component.onCompleted: running = true
    }
    Process { id: nightLightToggleProc
        command:[sm._scriptDir + "/hyprland-hyprsunset.sh", "toggle"]
        onExited: { if(!nightLightStatusProc.running) nightLightStatusProc.running = true }
    }
    function toggleNightLight() {
        if (!nightLightToggleProc.running) nightLightToggleProc.running = true
    }

    // ── Network ────────────────────────────────────────────────────────────────
    property bool networkExpanded: false
    onNetworkExpandedChanged: {
        if (networkExpanded) {
            // Open the gate so the first expand always triggers an immediate scan.
            _autoScanGate.open()
        }
    }
    property var networkList: []
    property string networkStatus: ""; property string networkSSID: ""
    property string netDevice: ""          // active interface name (wlan0, eth0, …)
    property bool   netIsWifi:     false   // derived: device matches wlan/wifi/wlp
    property bool   netIsEthernet: false   // derived: device matches eth/enp/ens/eno
    property bool   netRadioEnabled: true  // wifi radio on/off (wifi only)
    property bool netConnecting_: false
    property string netConnectTarget: ""; property bool netPasswordVisible: false
    // SSID of the network whose password row is currently open, and the
    // text typed into it — both live in State so networkList refreshes
    // don't destroy either the open row or the partially-typed password.
    property string netPasswordSSID: ""
    property string netPasswordText: ""
    // Identity (username) typed for 802-1X enterprise networks; lives in State
    // so it survives networkList refreshes just like netPasswordText.
    property string netIdentityText: ""

    // Status proc — picks up wifi first, falls back to ethernet if no wifi iface found
    Process { id: netStatusProc
        command:["bash","-c",
            // Print wifi line if present, otherwise first ethernet line
            "nmcli --escape no -t -f DEVICE,STATE,CONNECTION dev | " +
            "awk -F: '/wlan|wifi|wlp/{found=1;print;exit} !found&&/eth|enp|ens|eno/{eth=$0} " +
            "END{if(!found&&eth)print eth}'"]
        stdout: SplitParser { splitMarker:"\n"; onRead: function(l){
            const idx1=l.indexOf(":"), idx2=l.indexOf(":",idx1+1)
            if(idx1>0&&idx2>0){
                const dev = l.substring(0,idx1)
                sm.netDevice      = dev
                sm.networkStatus  = l.substring(idx1+1,idx2)
                sm.networkSSID    = l.substring(idx2+1)
                const dl = dev.toLowerCase()
                sm.netIsWifi      = /wlan|wifi|wlp/.test(dl)
                sm.netIsEthernet  = /^(eth|enp|ens|eno)/.test(dl)
            }
        }}
        onExited: {
            if (!netRadioProc.running) netRadioProc.running = true
            // NOTE: wired link speed is refreshed by netEthProc (which knows the
            // active wired device independently of this wifi-first status probe),
            // so it is not touched here.
            // Refresh captive-portal state (NM caches it, so this is cheap).
            if (sm.networkStatus === "connected") {
                if (!portalCheckProc.running) portalCheckProc.running = true
            } else {
                sm.netPortalDetected = false
            }
            if (sm.networkExpanded && sm.netPasswordSSID === "" && !sm._forgetInFlight && !netScanProc.running
                    && _autoScanGate.elapsed)
                netScanProc.running = true
        }
        // Only run if the menu is visible or we need an initial seed
        running: sm.menuVisible
    }
    Timer { interval:8000; repeat:true; running: sm._pollActive
        onTriggered: if(!netStatusProc.running) netStatusProc.running=true }

    // ── Network traffic rates ───────────────────────────────────────────
    property real   netRxRate: 0
    property real   netTxRate: 0
    property string netRxRateStr: "0 B/s"
    property string netTxRateStr: "0 B/s"
    property var    _prevNetTraffic: null
    // Negotiated wired link capacity (Mb/s → formatted), distinct from the live
    // rx/tx throughput above. Read from /sys/class/net/<dev>/speed when ethernet is up.
    property string netLinkSpeedStr: ""

    function _fmtRate(bps) {
        if (bps < 1024)    return Math.round(bps) + " B/s"
        if (bps < 1048576) return (bps / 1024).toFixed(1) + " KB/s"
        return (bps / 1048576).toFixed(1) + " MB/s"
    }

    Process {
        id: netRateProc
        command: ["bash", "-c", "awk 'NR>2{gsub(\":\",\" \",$1);if($1!=\"lo\"){rx+=$2;tx+=$10}}END{printf \"%d:%d\\n\",rx,tx}' /proc/net/dev"]
        stdout: SplitParser {
            splitMarker: "\n"
            onRead: function(l) {
                const p = l.trim().split(":")
                if (p.length >= 2) {
                    const rx = parseInt(p[0]) || 0, tx = parseInt(p[1]) || 0
                    const now = Date.now() / 1000
                    if (sm._prevNetTraffic) {
                        const dt = Math.max(0.1, now - sm._prevNetTraffic.ts)
                        sm.netRxRate = Math.max(0, (rx - sm._prevNetTraffic.rx) / dt)
                        sm.netTxRate = Math.max(0, (tx - sm._prevNetTraffic.tx) / dt)
                        sm.netRxRateStr = sm._fmtRate(sm.netRxRate)
                        sm.netTxRateStr = sm._fmtRate(sm.netTxRate)
                    }
                    sm._prevNetTraffic = { rx, tx, ts: now }
                }
            }
        }
        running: false
    }
    Timer {
        interval: 1500; repeat: true; running: sm.menuVisible
        onTriggered: if (!netRateProc.running) netRateProc.running = true
    }

    // Reads the active wired NIC's negotiated speed (Mb/s) and formats it.
    Process { id: netLinkSpeedProc; property string _cmd:""
        command:["bash","-c",netLinkSpeedProc._cmd]
        stdout: SplitParser { splitMarker:"\n"; onRead: function(l){
            const mbps = parseInt(l) || 0
            sm.netLinkSpeedStr = mbps <= 0 ? ""
                : (mbps >= 1000 ? (mbps/1000).toFixed(mbps % 1000 ? 1 : 0) + " Gb/s" : mbps + " Mb/s")
        }}
    }

    // ── Captive-portal detection ────────────────────────────────────────
    // nmcli never emits the portal URL, but NetworkManager's connectivity
    // check reports "portal" when the gateway intercepts HTTP. On that state
    // the delegate surfaces an "Open login page" button that launches the
    // browser at a known non-HTTPS probe (neverssl.com), which the gateway
    // redirects to its real login page.
    property bool netPortalDetected: false
    Process { id: portalCheckProc
        command:["bash","-c","nmcli -t -f CONNECTIVITY general status 2>/dev/null"]
        stdout: SplitParser { splitMarker:"\n"; onRead: function(l){
            sm.netPortalDetected = /portal/i.test(l)
        }}
    }
    Process { id: portalLaunchProc
        command:["bash","-c","xdg-open http://neverssl.com/ >/dev/null 2>&1; true"]
    }
    function openPortalPage() { if (!portalLaunchProc.running) portalLaunchProc.running = true }

    // Auto-scan gate — allows at most one background nmcli wifi list call per
    // 30 seconds.  Resets whenever the network panel is first expanded or when
    // startNetScan() (the manual refresh button) fires.
    QtObject {
        id: _autoScanGate
        property bool elapsed: true   // open at startup so the first expand scans immediately
        function reset() { elapsed = false; _gateTimer.restart() }
        function open()  { _gateTimer.stop(); elapsed = true }
    }
    Timer {
        id: _gateTimer
        interval: 30000   // 30 seconds between automatic background scans
        repeat:   false
        onTriggered: _autoScanGate.elapsed = true
    }

    // Wi-Fi radio on/off toggle
    Process { id: netRadioProc
        command:["bash","-c","nmcli radio wifi 2>/dev/null"]
        stdout: SplitParser { splitMarker:"\n"; onRead: function(l){
            const en = l.trim() === "enabled"
            if (sm.netRadioEnabled !== en) {
                sm.netRadioEnabled = en
                if (!en) {
                    sm._netBuf = []
                    rebuildNetworkList()
                } else {
                    sm.startNetScan()
                }
            }
        }}
    }
    Process { id: netRadioSetProc; property string _cmd:""
        command:["bash","-c",netRadioSetProc._cmd]
        onExited: { if(!netStatusProc.running) netStatusProc.running=true }
    }
    function toggleNetRadio() {
        netRadioSetProc._cmd = sm.netRadioEnabled
            ? "nmcli radio wifi off"
            : "nmcli radio wifi on"
        if(!netRadioSetProc.running) netRadioSetProc.running=true
    }

    // ── Hotspot toggle (virtual-AP tethering via hotspot-toggle.sh) ──────
    // Status reads are unprivileged; on/off self-elevate inside the script
    // via a NOPASSWD sudoers entry installed by the HyprCandy installer.
    property bool hotspotOn: false
    property bool hotspotBusy: false
    property int hotspotClients: 0     // associated stations on the AP (tooltip)
    Process { id: hotspotStatusProc
        command: [sm._scriptDir + "/hotspot-toggle.sh", "status"]
        running: false
        stdout: SplitParser { splitMarker:"\n"; onRead: function(l){
            const t = l.trim()
            if (t === "on" || t === "off") { sm.hotspotOn = (t === "on"); if (t === "off") sm.hotspotClients = 0 }
        }}
        onExited: { sm.hotspotBusy = false
            // Refresh the station count only while the AP is actually up.
            if (sm.hotspotOn && !hotspotCountProc.running) hotspotCountProc.running = true }
    }
    Process { id: hotspotCountProc
        command: [sm._scriptDir + "/hotspot-toggle.sh", "count"]
        running: false
        stdout: SplitParser { splitMarker:"\n"; onRead: function(l){
            const n = parseInt(l.trim(), 10);
            if (!isNaN(n)) {
                sm.hotspotClients = n
                if (n > 0) sm.hotspotOn = true
            }
        }}
    }
    Process { id: hotspotToggleProc
        command: [sm._scriptDir + "/hotspot-toggle.sh", "toggle"]
        running: false
        onExited: { if(!hotspotStatusProc.running) hotspotStatusProc.running = true }
    }
    function toggleHotspot() {
        if (sm.hotspotBusy) return
        sm.hotspotBusy = true
        hotspotToggleProc.running = true
    }
    // Re-query the station count (used when the hotspot tooltip is hovered so
    // the number is fresh, not just the value from the last menu open).
    function pollHotspotClients() {
        if (!hotspotStatusProc.running) hotspotStatusProc.running = true
        if (!hotspotCountProc.running) hotspotCountProc.running = true
    }

    // Seamless band switch: a single-radio card cannot keep the AP up while the
    // STA hops to a new network (especially 2.4↔5G). When the user connects a new
    // network while the hotspot is ON, we lower the AP first, connect, then raise
    // the AP again on the new band (see netConnProc.onExited + hotspotResumeTimer).
    property bool hotspotAutoResume: false
    Process { id: hotspotOffForSwitchProc
        command: [sm._scriptDir + "/hotspot-toggle.sh", "off"]
        running: false
        onExited: { sm.hotspotOn = false; sm.hotspotClients = 0
            // AP is down; now safe to move the STA.
            if (!netConnProc.running) netConnProc.running = true }
    }
    Process { id: hotspotResumeProc
        command: [sm._scriptDir + "/hotspot-toggle.sh", "on"]
        running: false
        onExited: { if (!hotspotStatusProc.running) hotspotStatusProc.running = true }
    }
    // Short settle delay so NM finishes associating on the new channel before
    // the AP is rebuilt (do_on mirrors the STA's new band/channel).
    Timer { id: hotspotResumeTimer; interval: 1500; repeat: false
        onTriggered: { if (!hotspotResumeProc.running) hotspotResumeProc.running = true } }

    property var _netBuf: []
    property var _netIncomingBuf: []
    property var _ethBuf: []         // cached wired (802-3-ethernet) profiles
    property var _ethIncomingBuf: []
    property string _activeEthDev: "" // NIC the active wired profile is up on (for link-speed read)
    property var _savedNets: []
    property var _savedNetsIncoming: []
    property bool _forgetPending: false
    // True while a forget delete+saved-rebuild cycle is in flight.
    // Any code path that wants to start netScanProc must check this first;
    // netSavedProc.onRunningChanged will fire the deferred scan when it finishes.
    property bool _forgetInFlight: false
    // True when a successful connect has asked netSavedProc to rebuild so the
    // newly-created NM profile is in _savedNets before the follow-up scan runs.
    property bool _connSavedPending: false

    Process { id: netSavedProc
        command: ["bash", "-c", "nmcli --escape no -t -f NAME con show 2>/dev/null"]
        stdout: SplitParser { splitMarker: "\n"; onRead: function(l) {
            const n = l.trim(); if (n) sm._savedNetsIncoming.push(n)
        }}
        onRunningChanged: {
            sm.netSavedProcRunning = running
            if (running) { sm._savedNetsIncoming = [] }
            else {
                sm._savedNets = sm._savedNetsIncoming
                if (sm._forgetPending) {
                    sm._forgetPending  = false
                    sm._forgetInFlight = false
                    if (sm.netPasswordSSID === "" && !netScanProc.running) netScanProc.running = true
                } else if (sm._connSavedPending) {
                    sm._connSavedPending = false
                    if (sm.networkExpanded && sm.netPasswordSSID === "" && !netScanProc.running)
                        netScanProc.running = true
                }
            }
        }
    }
    // netRescanProc: asks the driver for a fresh scan, then kicks netScanProc.
    // This is what the rescan button triggers so nmcli list shows new APs.
    Process { id: netRescanProc
        command: ["bash", "-c", "nmcli dev wifi rescan 2>/dev/null; true"]
        onRunningChanged: {
            if (running) { sm.netScanProcRunning = true }
            else if (!sm._forgetInFlight && sm.netPasswordSSID === "" && !netScanProc.running) netScanProc.running = true
        }
    }
    Process { id: netScanProc
        command:["bash","-c","nmcli --escape no -t -f IN-USE,SECURITY,SIGNAL,FREQ,SSID dev wifi list 2>/dev/null | head -25"]
        stdout: SplitParser { splitMarker:"\n"; onRead: function(l){
            // SSID is placed last so its (possibly colon-bearing, nmcli-escaped)
            // value is simply "everything after the 4th delimiter".
            const c1=l.indexOf(":"), c2=l.indexOf(":",c1+1), c3=l.indexOf(":",c2+1), c4=l.indexOf(":",c3+1)
            if(c4<0) return
            const inuse=l.substring(0,c1)
            const sec=l.substring(c1+1,c2)
            const sig=l.substring(c2+1,c3)
            const freq=l.substring(c3+1,c4)
            const ssid=l.substring(c4+1).replace(/\\:/g,":")
            const mhz=parseInt(freq)||0
            // Band derived purely from channel frequency: <3GHz=2.4G, <5925MHz=5G, else 6G (Wi-Fi 6E).
            const band = mhz>0 ? (mhz<3000 ? "2.4G" : (mhz<5925 ? "5G" : "6G")) : ""
            const saved = sm._savedNets.indexOf(ssid) >= 0
            if(ssid) sm._netIncomingBuf.push({active:inuse==="*",secure:sec!=="",signal:parseInt(sig)||0,ssid:ssid,saved:saved,band:band,enterprise:/802-1X/i.test(sec)})
        }}

        onRunningChanged: {
            sm.netScanProcRunning = running
            if (running) {
                sm._netIncomingBuf = []
                if (!netEthProc.running) netEthProc.running = true
            } else {
                if (sm.netRadioEnabled) {
                    if (sm._netIncomingBuf.length > 0 || sm._netBuf.length === 0) {
                        sm._netBuf = sm._netIncomingBuf
                    }
                } else {
                    sm._netBuf = []
                }
                rebuildNetworkList()
                // Start the 30-second cooldown so the next STATUS→scan cycle
                // won't re-run nmcli wifi list until the gate reopens.
                _autoScanGate.reset()
            }
        }
    }
    // netEthProc — enumerate saved/available wired profiles so they appear in
    // the same list as the Wi-Fi APs, ONLY when a physical wired link (carrier)
    // is present on an ethernet device.
    Process { id: netEthProc
        command:["bash","-c",
            "eth=$(nmcli -t -f DEVICE,TYPE,STATE dev 2>/dev/null | awk -F: '$2==\"ethernet\" && $3!=\"unavailable\" && $3!=\"unmanaged\" && $1!~/^veth/ {print $1; exit}'); " +
            "[ -n \"$eth\" ] && nmcli --escape no -t -f NAME,TYPE,DEVICE con show 2>/dev/null || true"]
        property string token: ":802-3-ethernet:"
        stdout: SplitParser { splitMarker:"\n"; onRead: function(l){
            const idxT = l.indexOf(netEthProc.token)
            if (idxT < 0) return
            const name = l.substring(0, idxT).replace(/\\:/g, ":")
            const dev = l.substring(idxT + netEthProc.token.length)
            if (name) {
                if (dev !== "") sm._activeEthDev = dev   // profile currently up on this NIC
                sm._ethIncomingBuf.push({active:dev!=="", secure:false, signal:100, ssid:name, saved:true, isEthernet:true})
            }
        }}
        onRunningChanged: {
            if (running) { sm._ethIncomingBuf = []; sm._activeEthDev = "" }
            else {
                sm._ethBuf = sm._ethIncomingBuf
                // Read the active wired NIC's link speed here (not from the wifi-first
                // status proc), so it works even when Wi-Fi is also connected.
                if (sm._activeEthDev !== "") {
                    netLinkSpeedProc._cmd = "cat /sys/class/net/" + sm._activeEthDev + "/speed 2>/dev/null"
                    netLinkSpeedProc.running = true
                } else {
                    sm.netLinkSpeedStr = ""
                }
                rebuildNetworkList()
            }
        }
    }
    // Merge the Wi-Fi scan (_netBuf) + wired profiles (_ethBuf) into networkList,
    // de-duplicating by name, always keeping the connected one at the top. Called
    // by both scan processes so the list updates whenever either finishes.
    function rebuildNetworkList() {
        if (sm.netPasswordSSID !== "") return
        // Merge same-SSID Wi-Fi BSSes (e.g. one network broadcasting on 2.4G + 5G)
        // into a single row whose band badge reads "2.4G/5G". Signal is the best
        // across bands; active/secure/saved/enterprise are OR'd.
        const rank = { "2.4G": 0, "5G": 1, "6G": 2 }
        const merged = []
        for (const w of sm._netBuf) {
            let m = null
            for (const x of merged) { if (x.ssid === w.ssid) { m = x; break } }
            if (m) {
                if (w.band && m.bands.indexOf(w.band) < 0) m.bands.push(w.band)
                m.active = m.active || w.active
                m.secure = m.secure || w.secure
                m.saved  = m.saved  || w.saved
                m.enterprise = m.enterprise || w.enterprise
                if (w.signal > m.signal) m.signal = w.signal
            } else {
                merged.push({ active:w.active, secure:w.secure, signal:w.signal, ssid:w.ssid,
                              saved:w.saved, enterprise:w.enterprise, bands: w.band ? [w.band] : [] })
            }
        }
        let list = []
        for (const m of merged) {
            m.bands.sort(function(a, b) { return (rank[a] !== undefined ? rank[a] : 9) - (rank[b] !== undefined ? rank[b] : 9) })
            m.band = m.bands.join("/")   // kept for any single-string consumers
            list.push(m)                 // m.bands array drives the per-band pills
        }
        // Append wired profiles (de-duped against Wi-Fi names).
        let ethActiveSeen = false
        for (const e of sm._ethBuf) {
            if (e.active) ethActiveSeen = true
            if (!list.some(x => x.ssid === e.ssid)) list.push(e)
        }
        // Fallback: wired link is up but its profile wasn't captured above — still
        // represent it so the header/list never loses the active ethernet row.
        if (!ethActiveSeen && sm.netIsEthernet && sm.networkStatus === "connected") {
            const ethName = sm.networkSSID || "Ethernet"
            if (!list.some(x => x.ssid === ethName))
                list.unshift({ active:true, secure:false, signal:100, ssid:ethName, saved:true, isEthernet:true })
        }
        list.sort(function(a, b) {
            if (b.active !== a.active) return (b.active ? 1 : 0) - (a.active ? 1 : 0)
            if (b.isEthernet !== a.isEthernet) return (b.isEthernet ? 1 : 0) - (a.isEthernet ? 1 : 0)
            if (b.saved !== a.saved) return (b.saved ? 1 : 0) - (a.saved ? 1 : 0)
            if (b.signal !== a.signal) return b.signal - a.signal
            return a.ssid.localeCompare(b.ssid)
        })

        // Avoid reassigning if the list items have not meaningfully changed
        if (sm.networkList && sm.networkList.length === list.length) {
            let unchanged = true
            for (let i = 0; i < list.length; i++) {
                const a = sm.networkList[i]
                const b = list[i]
                if (a.ssid !== b.ssid || a.active !== b.active || a.isEthernet !== b.isEthernet ||
                    a.saved !== b.saved || a.secure !== b.secure || a.band !== b.band ||
                    Math.abs((a.signal || 0) - (b.signal || 0)) > 6) {
                    unchanged = false
                    break
                }
            }
            if (unchanged) return
        }
        sm.networkList = list
    }

    Process { id: netConnProc; property string _cmd:""; property string _lastSSID:"";
        command:["bash","-c",netConnProc._cmd]
        onExited: function(code) {
            sm.netConnecting_=false
            sm.netPasswordSSID = ""
            sm.netPasswordText = ""
            sm.netIdentityText = ""
            if (code === 0) {
                sm.netConnectedSSID = netConnProc._lastSSID
                netConnFeedbackTimer.restart()
                // Kick status so the header updates. netStatusProc.onExited will
                // then trigger the list scan once NM has settled — avoids reading
                // a stale IN-USE marker from nmcli dev wifi list which lags 1-2s.
                if (!netStatusProc.running) netStatusProc.running = true
                // Belt-and-suspenders: second scan after a short settling delay
                // for cases where dev wifi list still lags behind netStatusProc.
                netPostConnTimer.restart()
            } else {
                if (!netStatusProc.running) netStatusProc.running = true
            }
            // Band switch triggered by this connect: rebuild the AP now the STA has
            // (re)settled — on success OR failure, so the user is never left without
            // the hotspot they had before the attempt.
            if (sm.hotspotAutoResume) {
                sm.hotspotAutoResume = false
                sm.hotspotBusy = true
                hotspotResumeTimer.restart()
            }
        }
    }
    Timer { id: netConnFeedbackTimer; interval: 2500; repeat: false
        onTriggered: sm.netConnectedSSID = "" }
    // Fires 1.4 s after a successful connect — by then the NM profile exists and
    // nmcli dev wifi list reliably reflects IN-USE, so rebuilding _savedNets first
    // then scanning gives a list where the network shows both active AND saved:true.
    Timer { id: netPostConnTimer; interval: 1400; repeat: false
        onTriggered: {
            if (!sm._forgetInFlight) {
                sm._connSavedPending = true
                if (!netSavedProc.running) netSavedProc.running = true
            }
        }
    }
    function connectNetwork(ssid, password, identity){
        const esc=ssid.replace(/'/g,"'\\''")
        const escPw=(password||"").replace(/'/g,"'\\''")
        if (identity && identity !== "") {
            // 802-1X PEAP/MSCHAPv2 (username + password) — the common campus/enterprise setup.
            netConnProc._cmd = "nmcli device wifi connect '"+esc+"' 802-1x.eap peap " +
                "802-1x.phase2-auth mschapv2 802-1x.identity '"+identity.replace(/'/g,"'\\''")+"' " +
                "802-1x.password '"+escPw+"'"
        } else if (password) {
            netConnProc._cmd = "nmcli device wifi connect '"+esc+"' password '"+escPw+"'"
        } else {
            netConnProc._cmd = "nmcli connection up '"+esc+"' 2>/dev/null || nmcli device wifi connect '"+esc+"'"
        }
        sm.netConnecting_=true; sm.netConnectTarget=ssid; netConnProc._lastSSID=ssid
        if (sm.hotspotOn) {
            // Drop the AP now; netConnProc is started by hotspotOffForSwitchProc
            // and the AP is auto-raised again once the connect attempt finishes.
            sm.hotspotAutoResume = true
            sm.hotspotBusy = true
            if (!hotspotOffForSwitchProc.running) hotspotOffForSwitchProc.running = true
            return
        }
        if(!netConnProc.running) netConnProc.running=true
    }

    // Disconnect the active connection on the wifi interface
    Process { id: netDisconnProc; property string _cmd:""
        command:["bash","-c",netDisconnProc._cmd]
        onExited: {
            if(!netStatusProc.running) netStatusProc.running=true
            // Guard: don't race a scan against an in-flight forget/saved-rebuild cycle.
            if(!sm._forgetInFlight && sm.netPasswordSSID === "" && !netScanProc.running) netScanProc.running=true
        }
    }
    function disconnectNetwork() {
        const dev = sm.netDevice || ""
        if (!dev) return
        netDisconnProc._cmd = "nmcli device disconnect '" + dev.replace(/'/g,"'\\\\''")+"' 2>/dev/null; true"
        if(!netDisconnProc.running) netDisconnProc.running=true
    }

    // Forget a saved connection profile — removes it from NM so it won't auto-reconnect
    Process { id: netForgetProc; property string _cmd:""
        command:["bash","-c",netForgetProc._cmd]
        onExited: {
            // Chain: rebuild _savedNets first via _forgetPending, then netScanProc.
            // _forgetInFlight blocks every other netScanProc trigger until the chain
            // completes, so no concurrent scan can read a stale _savedNets and restore
            // saved:true for the forgotten network.
            sm._forgetPending = true
            if (netSavedProc.running) {
                // Already running — it will see _forgetPending=true when it finishes.
            } else {
                netSavedProc.running = true
            }
            if (!netStatusProc.running) netStatusProc.running = true
        }
    }
    function forgetNetwork(ssid) {
        // 1. Raise the in-flight flag immediately — blocks all concurrent scan triggers.
        sm._forgetInFlight = true
        sm.netPasswordSSID = ""
        sm.netPasswordText = ""

        // 2. Remove from in-memory _savedNets immediately.
        sm._savedNets = sm._savedNets.filter(function(n) { return n !== ssid })

        // 3. Patch networkList instantly for immediate UI feedback:
        //    saved:false  → hides Forget button
        //    active:false → hides Disconnect button
        //    secure preserved so clicking the row triggers password re-entry
        sm.networkList = sm.networkList.map(function(n) {
            if (n.ssid !== ssid) return n
            return { ssid: n.ssid, signal: n.signal, secure: n.secure, saved: false, active: false }
        })

        // 4. Fire nmcli delete async — same single-quote escaping as connectNetwork.
        const esc = ssid.replace(/'/g, "'\\''")
        netForgetProc._cmd = "nmcli connection delete '" + esc + "' 2>/dev/null; true"
        if (!netForgetProc.running) netForgetProc.running = true
    }

    // ── Bluetooth ─────────────────────────────────────────────────────────────
    property bool   btExpanded:    false
    property bool   btPowered:     false
    property bool   btScanning:    false
    property var    btDevices:     []
    property string btConnecting:  ""
    property string btExpandedMac: ""
    property var    btActiveProfile: ({})
    property var    btHasAudioCard:  ({})
    property string btConnectedMac: ""
    property string netConnectedSSID: ""
    property var    btTrusted: ({})
    property bool   btDiscoverable: false
    property bool   _btAutoReconnDone: false

    // ── BT pairing agent state ────────────────────────────────────────────────
    // NotificationsState owns the bt-agent process and FIFO at /tmp/qs_bt_cmd.
    // Pairing/file-transfer dialogs arrive as notification toasts via
    // NotificationsPopup.  All agent commands go through
    // NotificationsState.btAgentSend().

    property string _btTrustDir: Quickshell.env("HOME") + "/.config/hyprcandy/bt-trust"

    function _btTrustFile(mac) {
        return sm._btTrustDir + "/" + mac.replace(/:/g, "_") + ".trust"
    }
    function btIsTrusted(mac) {
        return sm.btTrusted[mac] === true
    }
    function btIsAutoTrust(mac) {
        const dev = sm.btDevices.find(function(d) { return d.mac === mac })
        if (!dev) return false
        const ic = (dev.icon || "").toLowerCase()
        return ic === "audio-headset"        || ic === "audio-headset-gateway" ||
               ic === "audio-headphones"     || ic === "audio-card"            ||
               ic.includes("speaker")        ||
               ic === "phone"                || ic === "computer"              ||
               ic.includes("watch")          || ic.includes("wearable")
    }

    // ── Status poll ──────────────────────────────────────────────────────────
    Process { id: btStatusProc
        property var _buf: []
        command: ["bash", "-c",
            "POWERED=$(bluetoothctl show 2>/dev/null | grep 'Powered:' | awk '{print $2}'); " +
            "DISC=$(bluetoothctl show 2>/dev/null | grep 'Discoverable:' | awk '{print $2}'); " +
            "echo \"POWERED:$POWERED\"; " +
            "echo \"DISCOVERABLE:$DISC\"; " +
            "ALL=$(bluetoothctl devices 2>/dev/null); " +
            "CONN=$(bluetoothctl devices Connected 2>/dev/null); " +
            "echo \"$ALL\" | while read -r line; do " +
            "  mac=$(echo \"$line\" | awk '{print $2}'); " +
            "  [ -z \"$mac\" ] && continue; " +
            "  name=$(echo \"$line\" | cut -d' ' -f3-); " +
            "  [ -z \"$name\" ] && name=$mac; " +
            "  if echo \"$CONN\" | grep -q \"$mac\"; then c=1; else c=0; fi; " +
            "  cls=$(bluetoothctl info \"$mac\" 2>/dev/null | grep 'Class:' | awk '{print $2}'); " +
            "  ico=$(bluetoothctl info \"$mac\" 2>/dev/null | grep 'Icon:' | awk '{print $2}'); " +
            "  echo \"DEV:$mac|$name|$c|$ico\"; " +
            "done"
        ]
        stdout: SplitParser { splitMarker: "\n"; onRead: function(l) {
            if (l.startsWith("POWERED:"))
                sm.btPowered = l.slice(8).trim() === "yes"
            else if (l.startsWith("DISCOVERABLE:"))
                sm.btDiscoverable = l.slice(13).trim() === "yes"
            else if (l.startsWith("DEV:")) {
                const p = l.slice(4).split("|")
                if (p.length >= 3)
                    btStatusProc._buf.push({ mac:p[0], name:p[1]||p[0], connected:p[2]==="1", icon:p[3]||"" })
            }
        }}
        onRunningChanged: {
            sm.btStatusProcRunning = running
            if (running) _buf = []
        }
        onExited: {
            sm.btDevices = _buf.slice()
            btTrustReadProc._macs = sm.btDevices.map(function(d) { return d.mac })
            if (!btTrustReadProc.running) btTrustReadProc.running = true
            sm.btDevices.forEach(function(d) {
                if (sm.btIsAutoTrust(d.mac) && sm.btTrusted[d.mac] === undefined) {
                    sm.btSetTrust(d.mac, true)
                }
            })
        }
        // Run once at startup to seed device list and trigger auto-reconnect,
        // then only on demand (menu open, poll timer, post-connect refresh).
        Component.onCompleted: running = true
    }

    Process { id: btAutoReconnProc; property var _macs: []
        command: ["bash", "-c",
            "for mac in " + btAutoReconnProc._macs.join(" ") + "; do " +
            "  bluetoothctl connect $mac 2>/dev/null; sleep 1; " +
            "done"]
        onExited: { if (!btStatusProc.running) btStatusProc.running = true }
    }

    // ── Trust management ──────────────────────────────────────────────────────
    Process { id: btTrustReadProc; property var _macs: []
        command: ["bash", "-c",
            "mkdir -p '" + sm._btTrustDir + "'; " +
            "for mac in " + btTrustReadProc._macs.join(" ") + "; do " +
            "  f='" + sm._btTrustDir + "/'$(echo $mac | tr ':' '_')'.trust'; " +
            "  [ -f \"$f\" ] && echo \"TRUSTED:$mac\" || echo \"UNTRUSTED:$mac\"; " +
            "done"]
        stdout: SplitParser { splitMarker: "\n"; onRead: function(l) {
            if (l.startsWith("TRUSTED:")) {
                const mac = l.slice(8).trim()
                const o = Object.assign({}, sm.btTrusted); o[mac] = true; sm.btTrusted = o
            } else if (l.startsWith("UNTRUSTED:")) {
                const mac = l.slice(10).trim()
                const o = Object.assign({}, sm.btTrusted); o[mac] = false; sm.btTrusted = o
            }
        }}
        onExited: {
            // Auto-reconnect to trusted, disconnected devices — but only once,
            // and ONLY to already-trusted devices (not devices mid-pairing).
            if (!sm._btAutoReconnDone && sm.btPowered) {
                sm._btAutoReconnDone = true
                const trustedDisconnected = sm.btDevices.filter(function(x) {
                    return !x.connected && sm.btTrusted[x.mac] === true
                })
                if (trustedDisconnected.length > 0) {
                    btAutoReconnProc._macs = trustedDisconnected.map(function(x) { return x.mac })
                    if (!btAutoReconnProc.running) btAutoReconnProc.running = true
                }
            }
        }
    }

    Process { id: btTrustSetProc; property string _cmd: ""
        command: ["bash", "-c", btTrustSetProc._cmd]
        onExited: {
            btTrustReadProc._macs = sm.btDevices.map(function(d) { return d.mac })
            if (!btTrustReadProc.running) btTrustReadProc.running = true
        }
    }
    function btSetTrust(mac, trusted) {
        const f = "'" + sm._btTrustDir + "/'$(echo " + mac + " | tr ':' '_')'.trust'"
        if (trusted) {
            btTrustSetProc._cmd =
                "mkdir -p '" + sm._btTrustDir + "' && touch " + f + " && " +
                "bluetoothctl trust " + mac + " 2>/dev/null"
        } else {
            btTrustSetProc._cmd =
                "rm -f " + f + " && bluetoothctl untrust " + mac + " 2>/dev/null"
        }
        if (!btTrustSetProc.running) btTrustSetProc.running = true
    }
    Timer { interval: 8000; repeat: true; running: sm._pollActive
        onTriggered: if (!btStatusProc.running) btStatusProc.running = true }

    // ── Power toggle ─────────────────────────────────────────────────────────
    Process { id: btPowerProc; property string _cmd: ""
        command: ["bash", "-c", btPowerProc._cmd]
        onExited: { if (!btStatusProc.running) btStatusProc.running = true }
    }
    function toggleBtPower() {
        btPowerProc._cmd = sm.btPowered ? "bluetoothctl power off" : "bluetoothctl power on"
        if (!btPowerProc.running) btPowerProc.running = true
    }
    function toggleBtDiscoverable() {
        btPowerProc._cmd = sm.btDiscoverable
            ? "bluetoothctl discoverable off"
            : "bluetoothctl discoverable on && bluetoothctl pairable on"
        if (!btPowerProc.running) btPowerProc.running = true
    }
    function btRepair(mac) {
        // Remove stale pairing entry; the agent handles any passkey exchange
        sm.btConnecting = mac; btConnProc._lastMac = mac
        btConnProc._cmd =
            "bluetoothctl remove " + mac + " 2>/dev/null; sleep 0.5; " +
            "bluetoothctl pair "   + mac + " 2>/dev/null; sleep 0.3; " +
            "bluetoothctl connect "+ mac + " 2>/dev/null"
        if (!btConnProc.running) btConnProc.running = true
    }

    // ── Discovery scan ─────────────────────────────────────────────────────────
    Process { id: btScanProc
        command: ["bash", "-c",
            "bluetoothctl --timeout 20 scan on 2>/dev/null; " +
            "bluetoothctl scan off 2>/dev/null"
        ]
        onExited: {
            sm.btScanning = false
            btScanLiveTimer.stop()
            if (!btStatusProc.running) btStatusProc.running = true
        }
    }
    Timer { id: btScanLiveTimer; interval: 3000; repeat: true
        onTriggered: if (!btStatusProc.running) btStatusProc.running = true }
    function toggleBtScan() {
        if (sm.btScanning) {
            sm.btScanning = false
            btScanLiveTimer.stop()
            if (btScanProc.running) btScanProc.running = false
            if (!btStatusProc.running) btStatusProc.running = true
        } else {
            sm.btScanning = true
            if (!btScanProc.running) btScanProc.running = true
            btScanLiveTimer.restart()
        }
    }

    // ── Connect / disconnect / forget ─────────────────────────────────────────
    Process { id: btConnProc; property string _cmd: ""; property string _lastMac: ""; property string _capturedPct: ""
        command: ["bash", "-c", btConnProc._cmd]
        onExited: function(code) {
            sm.btConnecting = ""
            if (code === 0) {
                sm.btConnectedMac = btConnProc._lastMac
                btConnFeedbackTimer.restart()
                sm.btSetSinkVolume(btConnProc._lastMac, btConnProc._capturedPct)
            }
            if (!btStatusProc.running) btStatusProc.running = true
        }
    }
    Timer { id: btConnFeedbackTimer; interval: 2500; repeat: false
        onTriggered: sm.btConnectedMac = "" }

    // ── BT volume preservation ────────────────────────────────────────────────
    Process { id: btSinkVolProc; property string _cmd: ""
        command: ["bash", "-c", btSinkVolProc._cmd]
        onExited: { if (!volReadProc.running) volReadProc.running = true }
    }
    function btSetSinkVolume(mac, capturedPct) {
        const macFrag = mac.replace(/:/g, "_").toLowerCase()
        const pct = capturedPct || (Math.round(sm.volumeValue * 100) + "%")
        btSinkVolProc._cmd =
            "PCT='" + pct + "'; FRAG='" + macFrag + "'; " +
            "for i in $(seq 1 12); do " +
            "  SINK=$(pactl list short sinks 2>/dev/null | awk '{print $2}' | grep -i \"$FRAG\" | head -1); " +
            "  [ -n \"$SINK\" ] && break; sleep 0.5; " +
            "done; " +
            "[ -z \"$SINK\" ] && exit 0; " +
            "pactl set-sink-volume \"$SINK\" \"$PCT\" 2>/dev/null; " +
            "sleep 0.8; pactl set-sink-volume \"$SINK\" \"$PCT\" 2>/dev/null; " +
            "pactl set-sink-volume @DEFAULT_SINK@ \"$PCT\" 2>/dev/null; true"
        if (!btSinkVolProc.running) btSinkVolProc.running = true
    }

    Process { id: btDefaultSinkProc; property string _cmd: ""
                                     property string _capturedPct: ""
                                     property string _mac: ""
        command: ["bash", "-c", btDefaultSinkProc._cmd]
        onExited: {
            if (_mac !== "") sm.btSetSinkVolume(_mac, _capturedPct)
            if (!volReadProc.running) volReadProc.running = true
        }
    }
    function btSetDefaultSink(mac) {
        const macFrag = mac.replace(/:/g, "_").toLowerCase()
        btDefaultSinkProc._capturedPct = Math.round(sm.volumeValue * 100) + "%"
        btDefaultSinkProc._mac = mac
        btDefaultSinkProc._cmd =
            "FRAG='" + macFrag + "'; " +
            "SINK=$(pactl list short sinks 2>/dev/null | awk '{print $2}' | grep -i \"$FRAG\" | head -1); " +
            "[ -z \"$SINK\" ] && SINK=$(pactl list short sinks 2>/dev/null | awk '{print $2}' | grep -i '" + mac.toLowerCase() + "' | head -1); " +
            "[ -z \"$SINK\" ] && { echo 'No BT sink found for " + mac + "' >&2; exit 1; }; " +
            "pactl set-default-sink \"$SINK\"; " +
            "pactl list short sink-inputs 2>/dev/null | awk '{print $1}' | " +
            "  xargs -r -I{} pactl move-sink-input {} \"$SINK\" 2>/dev/null; " +
            "command -v wpctl >/dev/null && wpctl set-default \"$SINK\" 2>/dev/null; true"
        if (!btDefaultSinkProc.running) btDefaultSinkProc.running = true
    }
    function btConnect(mac) {
        sm.btConnecting = mac; btConnProc._lastMac = mac
        btConnProc._capturedPct = Math.round(sm.volumeValue * 100) + "%"
        btConnProc._cmd = "bluetoothctl connect " + mac
        if (!btConnProc.running) btConnProc.running = true
    }
    function btDisconnect(mac) {
        sm.btConnecting = mac; btConnProc._lastMac = mac
        btConnProc._cmd = "bluetoothctl disconnect " + mac
        if (!btConnProc.running) btConnProc.running = true
    }
    function btForget(mac) {
        if (sm.btExpandedMac === mac) sm.btExpandedMac = ""
        btConnProc._cmd = "bluetoothctl remove " + mac
        if (!btConnProc.running) btConnProc.running = true
        if (!sm.btScanning) sm.toggleBtScan()
    }

    // ── Audio profile query ────────────────────────────────────────────────────────
    Process { id: btProfileQueryProc; property string _mac: ""; property var _lines: []
        command: ["bash", "-c",
            "CARD=\"bluez_card.$(echo '" + btProfileQueryProc._mac + "' | tr ':' '_')\"; " +
            "pw-dump 2>/dev/null | grep -qF \"$CARD\" && echo CARD_EXISTS; " +
            "pactl list cards 2>/dev/null | awk \"/Name: $CARD/{f=1} f&&/Active Profile:/{print; f=0}\""
        ]
        stdout: SplitParser { splitMarker: "\n"; onRead: function(l) { btProfileQueryProc._lines.push(l.trim()) }}
        onRunningChanged: if (running) _lines = []
        onExited: {
            const mac = btProfileQueryProc._mac
            const hasCard = btProfileQueryProc._lines.some(function(x) { return x === "CARD_EXISTS" })
            const h = Object.assign({}, sm.btHasAudioCard)
            h[mac] = hasCard
            sm.btHasAudioCard = h
            const line = _lines.find(function(x) { return x.startsWith("Active Profile:") })
            if (line) {
                const o = Object.assign({}, sm.btActiveProfile)
                o[mac] = line.replace("Active Profile:", "").trim()
                sm.btActiveProfile = o
            }
        }
    }
    function btQueryProfile(mac) {
        btProfileQueryProc._mac = mac
        if (!btProfileQueryProc.running) btProfileQueryProc.running = true
    }

    Process { id: btSetProfileProc; property string _cmd: ""
        command: ["bash", "-c", btSetProfileProc._cmd]
        onExited: if (!btProfileQueryProc.running) btProfileQueryProc.running = true
    }
    function btSetProfile(mac, profile) {
        const card = "bluez_card." + mac.replace(/:/g, "_")
        btSetProfileProc._cmd = "pactl set-card-profile " + card + " " + profile
        if (!btSetProfileProc.running) btSetProfileProc.running = true
    }

    // ── File send ─────────────────────────────────────────────────────────────
    Process { id: btSendProc; property string _cmd: ""; property string _pendingMac: ""; property string _selectedFile: ""
        command: ["bash", "-c", btSendProc._cmd]
        stdout: SplitParser { splitMarker: "\n"; onRead: function(l) {
            const p = l.trim()
            if (p) btSendProc._selectedFile = p
        }}
        onExited: function(code) {
            const filePath = btSendProc._selectedFile.trim()
            const mac = btSendProc._pendingMac
            btSendProc._selectedFile = ""
            btSendProc._pendingMac = ""
            if (code === 0 && filePath && mac) {
                // Route file send through bt-agent.py via FIFO — the agent uses
                // the D-Bus OBEX client API (CreateSession + ObjectPush1.SendFile)
                // and monitors Transfer1.Status for completion. This avoids the
                // broken bluetooth-sendto approach where the D-Bus session dies
                // as soon as the bash -c subprocess exits.
                NotificationsState.btAgentSend("send_file " + mac + " " + filePath)
            }
        }
    }
    function btSendFile(mac) {
        btSendProc._pendingMac = mac
        btSendProc._selectedFile = ""
        btSendProc._cmd =
            "FILE=$(zenity --file-selection --title='Send via Bluetooth' 2>/dev/null) && " +
            "[ -n \"$FILE\" ] && " +
            "printf '%s\\n' \"$FILE\""
        if (!btSendProc.running) btSendProc.running = true
    }

    // ── Recorder ─────────────────────────────────────────────────────────
    readonly property bool isRecording: RecorderPopupState.isRecording

    function toggleRecorder(){
        if(RecorderPopupState.isRecording){
            RecorderPopupState.stopRecording()
        } else {
            StartMenuState.close()
            RecorderPopupState.toggle()
        }
    }

    // ── Power/logout ──────────────────────────────────────────────────────
    Process { id: logoutProc; command:["bash","-c",Quickshell.env("HOME")+"/.config/hypr/scripts/power.sh exit"] }
    Process { id: powerProc; property string _cmd:""; command:["bash","-c",powerProc._cmd] }
    property bool hibernateAvailable: false
    Process {
        id: _hibCheckProc
        // Authoritative hibernation check: logind's CanHibernate method reports
        // "yes" only when suspend-to-disk is genuinely usable (persistent swap
        // of sufficient size + a configured resume target). The previous probe
        // (`grep -qw hibernate /sys/power/state`) was ALWAYS false because that
        // sysfs file reads "freeze mem disk" -- it never contains the literal
        // word "hibernate" -- so the Hibernate button was permanently hidden.
        // CachyOS ships without hibernation configured, so this correctly returns
        // no here; the button auto-appears once swap+resume are set up.
        command: ["bash","-c",
            "busctl call org.freedesktop.login1 /org/freedesktop/login1 " +
            "org.freedesktop.login1.Manager CanHibernate 2>/dev/null | grep -q '\"yes\"' && echo yes || echo no"]
        running: true
        stdout: SplitParser {
            splitMarker: "\n"
            onRead: function(line) { sm.hibernateAvailable = line.trim() === "yes" }
        }
        onExited: running = false
    }

    function runPowerCmd(cmd) {
        powerProc._cmd = cmd
        if (!powerProc.running) powerProc.running = true
    }
    function logout() {
        if (!logoutProc.running) logoutProc.running = true
    }

    // ── User icon ────────────────────────────────────────────────────────────────
    property string _userIconPath: ""
    property string _lastIconTime: "0"

    Process { id: smIconProc
        property string _dst: "/tmp/qs_sm_user_circle.png"
        property string _src: Quickshell.env("HOME")+"/.config/hyprcandy/user-icon.png"
        command:["bash","-c",
            "SRC='" + smIconProc._src + "'; DST='" + smIconProc._dst + "'; "+
            "[ -f \"$SRC\" ] || exit 1; "+
            "magick \"$SRC\" -resize 96x96^ -gravity center -extent 96x96 "+
            "  \\( +clone -alpha extract -fill black -colorize 100 "+
            "     -fill white -draw 'circle 48,48 48,0' \\) "+
            "  -alpha off -compose CopyOpacity -composite -strip \"$DST\""]
        onExited: function(code){
            if(code===0) sm._userIconPath = smIconProc._dst+"?"+Date.now()
        }
    }
    
    Timer {
        id: smIconPreloadTimer
        interval: 1500   // after bar settles; avoids competing with heavier startup work
        repeat: false
        running: true    // fires once at bar startup so the icon is ready before first menu open
        onTriggered: {
            if (sm._userIconPath === "" && !smIconProc.running)
                smIconProc.running = true
        }
    }

    Timer {
        id: smNetPreloadTimer
        interval: 1500   // after bar settles; prepopulates saved networks and available wifi list on session startup
        repeat: false
        running: true
        onTriggered: sm.startNetScan()
    }

    Timer {
        id: smIconWatchTimer
        interval: 2000; running: sm._pollActive; repeat: true
        onTriggered: { if (!_smIconCheck.running) _smIconCheck.running = true }
    }

    Process { id: _smIconCheck
        command: ["bash", "-c",
            "SRC=\"$HOME/.config/hyprcandy/user-icon.png\"; "+
            "[ -f \"$SRC\" ] && stat -c %Y \"$SRC\" || echo 0"]
        onExited: function(code) {
            const newTime = _smIconCheck._stdout.trim()
            if (newTime && newTime !== "0" && newTime !== sm._lastIconTime) {
                sm._lastIconTime = newTime
                if (!smIconProc.running) smIconProc.running = true
            }
        }
        stdout: SplitParser {
            splitMarker: "\n"
            onRead: function(line) { _smIconCheck._stdout = line.trim() }
        }
        property string _stdout: ""
    }
}
