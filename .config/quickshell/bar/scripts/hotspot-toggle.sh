#!/bin/bash
# HyprCandy Wi-Fi hotspot — keeps the client Wi-Fi connection up and opens a
# virtual AP (hc-hotspot) on the SAME control channel (single-radio constraint),
# NAT'd through the active uplink. hostapd does the WPA2 state machine,
# dnsmasq the DHCP. Status reads are unprivileged; on/off self-elevate via
# `sudo` (a NOPASSWD sudoers entry for this script is installed by the
# HyprCandy installer/updater). Optional overrides in
# ~/.config/hyprcandy/hotspot.conf:  SSID_OVR / PASSWORD_OVR
set -uo pipefail

# Private, HyprCandy-only interface name. We deliberately do NOT use the
# conventional "ap0": NetworkManager auto-creates/reclaims ap0 for its own
# hotspot connection on reload, which races our script and yields
# "RTNETLINK: Name not unique on network" (observed on an ath10k/QCA6174 box
# even with stale-iface cleanup present). A unique name collides with nothing.
AP="hc-hotspot"
STATE="/run/hyprcandy-hotspot.state"    # "<upstream> <ssid>" while active
NMEXCL="/etc/NetworkManager/conf.d/99-hyprcandy-hotspot.conf"
HSCONF="/tmp/hyprcandy-hostapd.conf"    # fixed path; the on/off branch runs as root

# sudo/pkexec run the elevated branch as root with HOME=/root; recover the
# invoking user's real home so their hotspot.conf (SSID/password) is honoured.
if [ -n "${SUDO_UID:-}" ]; then
    REALHOME=$(getent passwd "$SUDO_UID" | cut -d: -f6)
elif [ -n "${PKEXEC_UID:-}" ]; then
    REALHOME=$(getent passwd "$PKEXEC_UID" | cut -d: -f6)
else
    REALHOME="$HOME"
fi
[ -n "$REALHOME" ] || REALHOME="$HOME"
CONF="$REALHOME/.config/hyprcandy/hotspot.conf"

hotspot_status() {
    local ap_iface=""
    if iw dev "$AP" info >/dev/null 2>&1; then
        ap_iface="$AP"
    else
        ap_iface=$(iw dev 2>/dev/null | awk '$1=="Interface"{iface=$2} $1=="type" && $2=="AP"{print iface; exit}')
    fi

    if [ -n "$ap_iface" ] || [ -f "$STATE" ]; then
        echo on
    else
        echo off
    fi
}

hotspot_count() {
    local ap_iface=""
    if iw dev "$AP" info >/dev/null 2>&1; then
        ap_iface="$AP"
    else
        ap_iface=$(iw dev 2>/dev/null | awk '$1=="Interface"{iface=$2} $1=="type" && $2=="AP"{print iface; exit}')
    fi

    if [ -n "$ap_iface" ]; then
        local cnt
        cnt=$(iw dev "$ap_iface" station dump 2>/dev/null | grep -c '^Station' || true)
        cnt=$(echo "$cnt" | head -n 1 | tr -dc '0-9')
        echo "${cnt:-0}"
    else
        echo 0
    fi
}

do_on() {
    local upl wifidev wificonn ssid phych hsfreq hwmodeset pw psk ssid_raw phyinfo phyname hsctry hsdrv rc
    local phyfeat chans pick hsdfs hs11n hs11ac hs11ax hs11h hs11w hskeymgmt hspsk hshtcap
    # The AP always broadcasts on the Wi-Fi radio, so the radio must be on even
    # when the uplink is Ethernet (Ethernet-only tethering). Idempotent.
    nmcli radio wifi on >/dev/null 2>&1 || true
    # Prefer a CONNECTED Wi-Fi client iface: its band/channel is mirrored so the
    # hotspot follows whichever network the user is on (never a hardcoded 2.4G).
    wificonn=$(nmcli -t -f DEVICE,TYPE,STATE dev | awk -F: '$2=="wifi" && $3=="connected"{print $1; exit}')
    wifidev="$wificonn"
    # No connected Wi-Fi (Ethernet uplink): still broadcast on the radio, just
    # disconnected. Give a freshly-enabled radio a moment to expose its iface.
    rc=0
    while [ -z "$wifidev" ] && [ "$rc" -lt 10 ]; do
        wifidev=$(nmcli -t -f DEVICE,TYPE,STATE dev | awk -F: -v ap="$AP" '$2=="wifi" && $1!=ap{print $1; exit}')
        [ -n "$wifidev" ] && break
        sleep 0.2; rc=$((rc+1))
    done
    [ -z "$wifidev" ] && { echo "no Wi-Fi radio present — the hotspot needs a Wi-Fi adapter to broadcast" >&2; exit 1; }

    # Uplink to NAT through: prefer a connected wired iface (it wins routing by
    # metric, so clients egress the wire and the radio isn't double-used); else
    # share the same Wi-Fi link (single-radio AP+STA, the original behaviour).
    upl=$(nmcli -t -f DEVICE,TYPE,STATE dev | awk -F: '$2=="ethernet" && $3=="connected"{print $1; exit}')
    if [ -z "$upl" ]; then
        [ -z "$wificonn" ] && { echo "connect to a Wi-Fi network or Ethernet first — the hotspot shares that uplink" >&2; exit 1; }
        upl="$wificonn"
    fi

    phyinfo=$(iw dev "$wifidev" info)
    ssid_raw=$(printf '%s\n' "$phyinfo" | awk '/ssid/{print $2; exit}')
    [ -z "$ssid_raw" ] && ssid_raw="HyprCandy"
    phych=$(printf '%s\n' "$phyinfo" | awk '/channel/{print $2; exit}')
    hsfreq=$(printf '%s\n' "$phyinfo" | awk '/channel/{gsub(/[(),]/,"");print $3; exit}')
    phyname=$(printf '%s\n' "$phyinfo" | awk '/wiphy/{print "phy"$2; exit}')
    [ -z "$phyname" ] && phyname=phy0
    # Some drivers expose no AP interface mode at all — notably the proprietary
    # Broadcom 'wl' (e.g. BCM4313: supported modes are only IBSS + managed).
    # There hostapd can never start, so fail fast with a clear reason instead of
    # creating ap0, silently bailing, and leaving the button not lighting up.
    if ! iw phy "$phyname" info 2>/dev/null \
          | awk '/Supported interface modes:/{f=1;next} f&&/Band/{f=0} f' \
          | grep -qE '^[[:space:]]*\*[[:space:]]*AP[[:space:]]*$'; then
        hsdrv=$(basename "$(readlink -f "/sys/class/net/$wifidev/device/driver" 2>/dev/null)" 2>/dev/null)
        echo "This Wi-Fi card (driver: ${hsdrv:-unknown}) has no AP/hotspot mode — it can only be a client. To tether on Wi-Fi use a USB adapter (Intel/Atheros/MediaTek) or the open b43/brcmsmac driver." >&2
        exit 1
    fi

    # ── PHY feature census + usable-channel table (capability-gated emission) ──
    phyfeat=$(iw phy "$phyname" info 2>/dev/null)
    hs11n=0; hs11ac=0; hs11ax=0
    printf '%s\n' "$phyfeat" | grep -q 'HT Capability overrides'   && hs11n=1
    printf '%s\n' "$phyfeat" | grep -q 'VHT Capabilities'          && hs11ac=1
    printf '%s\n' "$phyfeat" | grep -qE 'HE Capabilities|he_capab' && hs11ax=1
    # Usable AP channels: drop disabled / no-IR (regulatory-forbidden) so we never
    # pick a channel the card+regdomain cannot beacon on; tag DFS (radar) ones.
    chans=$(printf '%s\n' "$phyfeat" | awk '
        /MHz \[/ {
            f=0; c="";
            for (i=1;i<=NF;i++) {
                if ($i=="MHz") f=$(i-1)+0;
                if ($i ~ /^\[/) { c=$i; gsub(/[\[\]]/,"",c); }
            }
            if (f<=0 || c=="") next;
            if ($0 ~ /\(disabled\)/ || $0 ~ /\(no IR\)/) next;
            printf "%d %d %d\n", f, c, ($0 ~ /radar detection/)?1:0;
        }')

    # ── AP+STA concurrency gate: only when the uplink IS the Wi-Fi client ──
    # A card may list AP mode yet forbid managed+AP together; such parts can
    # still tether over Ethernet (radio idle). Fail clearly instead of hostapd.
    if [ -n "$wificonn" ] && [ "$upl" = "$wificonn" ]; then
        if ! printf '%s\n' "$phyfeat" \
             | sed -n '/valid interface combinations:/,/HT Capability overrides:/p' \
             | grep 'managed' | grep -q 'AP'; then
            echo "this Wi-Fi card supports AP mode but not AP+client at once — disconnect Wi-Fi and tether over Ethernet, or use a card with AP+STA concurrency" >&2
            exit 1
        fi
    fi

    # ── Channel / band choice ──
    hsdfs=0
    if [ -n "$wificonn" ] && [ -n "$phych" ]; then
        # Mirror the client channel (single-radio AP+STA); tag DFS so hostapd
        # runs radar CAC (ieee80211h) instead of failing on a DFS channel.
        hsdfs=$(printf '%s\n' "$chans" | awk -v f="${hsfreq%%.*}" '$1==f{print $3; exit}')
        hsdfs=${hsdfs:-0}
    else
        # Free choice (Ethernet uplink / idle radio): reg-aware, prefer non-DFS
        # 5 GHz, then 2.4 ch6, then any non-DFS sub-6, then any usable sub-6.
        pick=$(printf '%s\n' "$chans" | awk '$1>=4900 && $1<5925 && $3==0{print; exit}')
        [ -z "$pick" ] && pick=$(printf '%s\n' "$chans" | awk '$1<4900 && $3==0 && $2==6{print; exit}')
        [ -z "$pick" ] && pick=$(printf '%s\n' "$chans" | awk '$1<4900 && $3==0{print; exit}')
        [ -z "$pick" ] && pick=$(printf '%s\n' "$chans" | awk '$1<5925 && $3==0{print; exit}')
        [ -z "$pick" ] && pick=$(printf '%s\n' "$chans" | awk '$1<5925{print; exit}')
        [ -z "$pick" ] && { echo "no usable hotspot channel under the current regulatory domain — set a country (iw reg set XX) or connect to Wi-Fi to mirror its channel" >&2; exit 1; }
        hsfreq=$(printf '%s\n' "$pick" | awk '{print $1}')
        phych=$(printf '%s\n' "$pick" | awk '{print $2}')
        hsdfs=$(printf '%s\n' "$pick" | awk '{print $3}')
    fi

    # regulatory country so hostapd/firmware TX beacons+EAPOL on the 5 GHz
    # channel without falling back to a passive/scan state (a common cause of
    # clients looping in the WPA2 handshake on iwlwifi).
    hsctry=$(iw reg get 2>/dev/null | awk '/^country/{print substr($2,1,2); exit}')
    [ -n "$hsctry" ] || hsctry=00

    SSID_OVR="" PASSWORD_OVR=""
    [ -f "$CONF" ] && . "$CONF"
    ssid="${SSID_OVR:-${ssid_raw}-HS}"
    ssid="${ssid:0:32}"
    pw="${PASSWORD_OVR:-hyprcandy123}"
    # WPA2 pre-shared keys must be 8-63 ASCII chars (or 64 raw hex). A shorter
    # key makes wpa_passphrase emit no psk and hostapd then aborts with an empty
    # PSK — the AP never broadcasts, so clients see nothing. Fail fast & clearly
    # before touching the system.
    if [ "${#pw}" -lt 8 ] || [ "${#pw}" -gt 63 ]; then
        echo "hotspot password must be 8-63 characters (got ${#pw}); set PASSWORD_OVR in ~/.config/hyprcandy/hotspot.conf or use Control Center ▸ System ▸ Hotspot" >&2
        exit 1
    fi
    # wpa_passphrase emits a network={} block with a "#psk=" comment line and a
    # real "psk=<hex>" line; take only the hex (robust to spaces in the phrase).
    psk=$(wpa_passphrase "$ssid" "$pw" | sed -n 's/^[[:space:]]*psk=\(.*\)/\1/p' | head -1)

    # ── Band emission + security per range (2.4 / 5 / 6 GHz) ──
    hs11h=0; hs11w=""; hshtcap=""; hskeymgmt="wpa_key_mgmt=WPA-PSK"; hspsk="wpa_psk=$psk"
    [ "$hsdfs" = 1 ] && hs11h=1
    if [ "${hsfreq:-0}" -ge 5925 ]; then
        # 6 GHz: WPA2-PSK is not permitted; needs HE + WPA3-SAE + PMF and an
        # IR-allowed channel. Refuse clearly when the phy/regdomain can't emit.
        if [ "$hs11ax" != 1 ] || ! printf '%s\n' "$chans" | awk -v f="$hsfreq" '$1==f{f=1} END{exit !f}'; then
            echo "6 GHz channel $phych can't host this hotspot (needs HE + WPA3-SAE and regulatory approval); use a 2.4/5 GHz network or an Ethernet uplink" >&2
            exit 1
        fi
        hwmodeset=a; hs11n=0; hs11ac=0; hs11ax=1
        hskeymgmt="wpa_key_mgmt=SAE"; hspsk="sae_password=$pw"; hs11w="ieee80211w=2"
    elif [ "${hsfreq:-0}" -ge 4900 ]; then
        hwmodeset=a                      # 5 GHz: HT + VHT when the phy has them
    else
        hwmodeset=g; hs11ac=0            # 2.4 GHz: HT only, never VHT
    fi
    [ "$hs11n" = 1 ] && hshtcap="ht_capab="   # HT20 baseline; omit line if no HT

    # hold NetworkManager off the virtual iface for the session
    printf '[keyfile]\nunmanaged-devices=interface-name:%s\n' "$AP" >"$NMEXCL"
    kill -HUP "$(pidof NetworkManager)" 2>/dev/null || true
    sleep 1

    # Reclaim a clean slate on EVERY start. A leftover hc-hotspot — orphaned
    # from a crashed run (a live hostapd keeps the iface, so a plain "iw del"
    # can't remove it) or an older version — otherwise collides
    # ("RTNETLINK: Name not unique on network") or eats the radio's AP slot.
    # Kill our daemons first, then drop the iface and any stale rules, so
    # turning the hotspot on is always self-healing. (Uses our private
    # hc-hotspot name, so we never touch a foreign/NM-owned ap0.)
    for pf in /run/hyprcandy-hostapd.pid /run/hyprcandy-hotspot.pid; do
        [ -f "$pf" ] && kill "$(cat "$pf")" 2>/dev/null || true
    done
    pkill -f "hostapd .*$HSCONF" 2>/dev/null || true   # orphaned AP whose pidfile is gone
    pkill -f "dnsmasq -i $AP" 2>/dev/null || true
    # Delete any existing iface and WAIT for the kernel/firmware to finish the
    # teardown. On ath10k (QCA6174) wdev destruction is asynchronous and slow, so
    # a rapid del->add races and returns EEXIST ("RTNETLINK: Name not unique")
    # even though we just deleted it. Poll until it's gone, then retry the create.
    if iw dev "$AP" info >/dev/null 2>&1; then
        ip link set "$AP" down 2>/dev/null || true
        iw dev "$AP" del 2>/dev/null || true
    fi
    hc=0
    while iw dev "$AP" info >/dev/null 2>&1; do
        hc=$((hc+1)); [ "$hc" -ge 30 ] && break    # up to ~6s for slow firmware
        sleep 0.2
    done
    iptables -D INPUT   -i "$AP" -j ACCEPT 2>/dev/null || true
    iptables -D FORWARD -i "$AP" -o "$upl" -j ACCEPT 2>/dev/null || true
    iptables -D FORWARD -o "$AP" -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT 2>/dev/null || true
    rm -f /run/hyprcandy-hostapd.pid /run/hyprcandy-hotspot.pid
    hc=0
    until iw phy "$phyname" interface add "$AP" type __ap 2>/dev/null; do
        hc=$((hc+1))
        if [ "$hc" -ge 20 ]; then
            echo "could not create $AP (firmware still busy?) — try toggling again" >&2
            iw dev "$AP" del 2>/dev/null || true
            exit 1
        fi
        sleep 0.3
    done
    # Do NOT bring the iface up or assign an address here. On some ath10k parts
    # (QCA6174), pre-setting IFF_UP makes hostapd's OWN bring-up fail with
    # "Could not set interface flags (UP): Name not unique" and abort. hostapd must
    # own the bring-up; we give the iface its gateway address only after it's up
    # (below). Proven: leaving it DOWN and running hostapd reaches ENABLED/beacons.
    cat >"$HSCONF" <<EOF
ctrl_interface=/var/run/hostapd
interface=$AP
driver=nl80211
ssid=$ssid
hw_mode=$hwmodeset
channel=$phych
country_code=$hsctry
ieee80211n=$hs11n
$hshtcap
ieee80211ac=$hs11ac
ieee80211ax=$hs11ax
ieee80211h=$hs11h
$hs11w
wpa=2
$hskeymgmt
wpa_pairwise=CCMP
rsn_pairwise=CCMP
$hspsk
EOF
    hostapd -B -P /run/hyprcandy-hostapd.pid "$HSCONF" || {
        echo "hostapd failed to start (see $HSCONF)" >&2
        ip link set "$AP" down 2>/dev/null; iw dev "$AP" del 2>/dev/null
        rm -f "$NMEXCL" "$HSCONF"; kill -HUP "$(pidof NetworkManager)" 2>/dev/null || true
        exit 1; }

    # hostapd owns the bring-up: it has now set the AP iface UP and is beaconing.
    # Wait briefly for carrier, then give the iface its gateway address so the
    # firewall + dnsmasq below have something to bind to.
    hc=0
    while ! ip -br link show "$AP" 2>/dev/null | grep -q 'LOWER_UP'; do
        hc=$((hc+1)); [ "$hc" -ge 25 ] && break    # up to ~5s
        sleep 0.2
    done
    ip link set "$AP" up
    ip addr flush dev "$AP"
    ip addr add 10.42.0.1/24 dev "$AP"

    sysctl -qw net.ipv4.ip_forward=1
    iptables -t nat   -C POSTROUTING -o "$upl" -j MASQUERADE 2>/dev/null || \
        iptables -t nat -A POSTROUTING -o "$upl" -j MASQUERADE
    iptables -C FORWARD -i "$AP" -o "$upl" -j ACCEPT 2>/dev/null || \
        iptables -I FORWARD 1 -i "$AP" -o "$upl" -j ACCEPT
    iptables -C FORWARD -o "$AP" -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT 2>/dev/null || \
        iptables -I FORWARD 1 -o "$AP" -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT
    # A default-deny INPUT (e.g. active UFW) otherwise drops the clients'
    # DHCPDISCOVER to 10.42.0.1:67, so they complete WPA but never get an IP and
    # loop in "connecting". Accept host-terminated traffic from the AP subnet
    # (only associated stations can send on the AP iface). Inserted ahead of UFW's chains.
    iptables -C INPUT -i "$AP" -j ACCEPT 2>/dev/null || \
        iptables -I INPUT 1 -i "$AP" -j ACCEPT

    pkill -f "dnsmasq -i $AP" 2>/dev/null || true
    # DHCP-only (--port=0: systemd-resolved already owns :53); advertise the AP
    # as gateway + public DNS so clients resolve without a local resolver.
    # --bind-interfaces ensures dnsmasq binds only to the AP interface/address
    # instead of the wildcard DHCP socket (0.0.0.0:67), preventing conflicts with
    # other services like libvirt dnsmasq (virbr0).
    dnsmasq -i "$AP" --bind-interfaces --port=0 --no-resolv \
        --dhcp-range=10.42.0.50,10.42.0.250,12h \
        --dhcp-option=3,10.42.0.1 --dhcp-option=6,1.1.1.1,8.8.8.8 \
        --pid-file=/run/hyprcandy-hotspot.pid || {
        echo "dnsmasq failed to start" >&2; exit 1; }

    printf '%s %s' "$upl" "$ssid" >"$STATE"
    echo "on $ssid"
}

do_off() {
    local upl
    upl=$(awk '{print $1}' "$STATE" 2>/dev/null)
    [ -f /run/hyprcandy-hostapd.pid ] && kill "$(cat /run/hyprcandy-hostapd.pid)" 2>/dev/null
    [ -f /run/hyprcandy-hotspot.pid ] && kill "$(cat /run/hyprcandy-hotspot.pid)" 2>/dev/null
    [ -n "$upl" ] && {
        iptables -t nat -D POSTROUTING -o "$upl" -j MASQUERADE 2>/dev/null
        iptables -D FORWARD -i "$AP" -o "$upl" -j ACCEPT 2>/dev/null
        iptables -D FORWARD -o "$AP" -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT 2>/dev/null
    }
    iptables -D INPUT -i "$AP" -j ACCEPT 2>/dev/null
    ip link set "$AP" down 2>/dev/null
    iw dev "$AP" del 2>/dev/null
    rm -f "$STATE" /run/hyprcandy-hostapd.pid /run/hyprcandy-hotspot.pid "$HSCONF"
    rm -f "$NMEXCL"; kill -HUP "$(pidof NetworkManager)" 2>/dev/null || true
    echo off
}

case "${1:-status}" in
    status)
        hotspot_status
        ;;
    on)
        [ "$(id -u)" = 0 ] || exec sudo -n "$0" on
        do_on
        ;;
    off)
        [ "$(id -u)" = 0 ] || exec sudo -n "$0" off
        do_off
        ;;
    toggle)
        [ "$(id -u)" = 0 ] || exec sudo -n "$0" toggle
        if iw dev "$AP" info >/dev/null 2>&1 || [ -f "$STATE" ]; then do_off; else do_on; fi
        ;;
    count)
        hotspot_count
        ;;
    *)
        echo "usage: $0 {status|on|off|toggle|count}" >&2; exit 2
        ;;
esac
