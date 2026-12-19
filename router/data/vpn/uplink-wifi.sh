#!/bin/sh
# uplink-wifi.sh - Wireless STA (wl1) or wired WAN (eth4) uplink + LAN 192.168.50.1/24
VPN=/data/vpn
RUN=/tmp/vpn
LOG=$RUN/uplink.log
PATH=/bin:/sbin:/usr/bin:/usr/sbin:$PATH
export PATH

mkdir -p $RUN /var/run/wpa_supplicant
get_mode() {
  m=$(cat $VPN/uplink_mode 2>/dev/null)
  [ -z "$m" ] && m=$(sed -n 's/^# *UPLINK_MODE=\([a-z0-9]*\).*/\1/p' $VPN/uplink.conf 2>/dev/null | head -n 1)
  [ "$m" = "eth4" ] && echo eth4 || echo wifi
}
MODE=$(get_mode)
WIFI_IF=$(cat $VPN/uplink_if 2>/dev/null)
[ "$WIFI_IF" = "wl0" ] || [ "$WIFI_IF" = "wl1" ] || WIFI_IF=wl1
if [ "$MODE" = "eth4" ]; then IF=eth4; else IF=$WIFI_IF; fi
LAN_IP=$(cat $VPN/lan_ip 2>/dev/null)
[ -z "$LAN_IP" ] && LAN_IP=192.168.50.1
LAN_NET=$(echo "$LAN_IP" | sed 's/\.[0-9]*$//')

log() { echo "$(date '+%H:%M:%S') $*" >> $LOG; }
ip_of() { ifconfig "$1" 2>/dev/null | sed -n 's/.*inet addr:\([0-9.]*\).*/\1/p'; }

# Keep the AP radio (the one NOT used as uplink) beaconing across boots.
# hostapd on this firmware stalls in COUNTRY_UPDATE when the config carries
# country_code (regulatory domain is reset to 00 by the STA uplink), so drop it.
ap_if() { [ "$WIFI_IF" = "wl0" ] && echo wl1 || echo wl0; }
fix_ap_conf() {
  c="$1"
  [ -f "$c" ] || return 0
  sed -i -e '/^country_code=/d' -e 's/^ieee80211d=.*/ieee80211d=0/' -e 's/^ieee80211h=.*/ieee80211h=0/' "$c"
}
ensure_ap() {
  A=$(ap_if)
  need=0
  if [ "$A" = "wl0" ]; then c=/var/tmp/5G_hostapd_wl0.conf; pat=5G_hostapd_wl0; want=$(grep '^SSID5=' $VPN/wifi.desired 2>/dev/null | cut -d= -f2-)
  else c=/var/tmp/2G_hostapd_wl1.conf; pat=2G_hostapd_wl1; want=$(grep '^SSID24=' $VPN/wifi.desired 2>/dev/null | cut -d= -f2-); fi
  [ -f "$c" ] || return 0
  fix_ap_conf "$c"
  if [ -n "$want" ] && ! grep -q "^ssid=$want$" "$c"; then
    sed -i "s/^ssid=.*/ssid=$want/" "$c"
    if [ "$A" = "wl0" ]; then pk=$(grep '^PASS5=' $VPN/wifi.desired 2>/dev/null | cut -d= -f2-)
    else pk=$(grep '^PASS24=' $VPN/wifi.desired 2>/dev/null | cut -d= -f2-); fi
    [ -n "$pk" ] && sed -i "s/^wpa_passphrase=.*/wpa_passphrase=$pk/" "$c"
    need=1
  fi
  running=0
  ps | grep "$pat" | grep -v grep >/dev/null 2>&1 && running=1
  bss=$(wl -i "$A" bss 2>/dev/null)
  if [ "$running" = 0 ] || [ "$bss" != "up" ] || [ "$need" = 1 ]; then
    log "ensure_ap: $A running=$running bss=$bss need=$need, (re)starting AP"
    for p in $(ps | grep "$pat" | grep -v grep | sed 's/^ *//' | cut -d' ' -f1); do kill "$p" 2>/dev/null; done
    sleep 1
    rm -f /var/run/hostapd/$A
    ifconfig "$A" 0.0.0.0 2>/dev/null
    ifconfig "$A" down 2>/dev/null
    wl -i "$A" down 2>/dev/null
    wl -i "$A" ap 1 2>/dev/null
    iw dev "$A" set type __ap 2>/dev/null
    wl -i "$A" up 2>/dev/null
    ifconfig "$A" up 2>/dev/null
    brctl addif br0 "$A" 2>/dev/null
    hostapd -B "$c" >/dev/null 2>&1
    ifconfig "$A" 0.0.0.0 2>/dev/null
  fi
}

kill_hostapd_for() {
  pat="5G_hostapd_wl0"
  [ "$1" = "wl1" ] && pat="2G_hostapd_wl1"
  for p in $(ps | grep "$pat" | grep -v grep | sed 's/^ *//' | cut -d' ' -f1); do
    kill "$p" 2>/dev/null
  done
}

apply_lan() {
  echo 1 > /proc/sys/net/ipv4/ip_forward
  cur=$(ip_of br0)
  if [ "$cur" != "$LAN_IP" ]; then
    log "Moving br0 from $cur to $LAN_IP/24"
    ifconfig br0 "$LAN_IP" netmask 255.255.255.0 up
  fi
  if ! grep -q "option router $LAN_IP" /var/tmp/dconf/udhcpd.conf 2>/dev/null || ! pidof dhcpd >/dev/null 2>&1; then
    mkdir -p /var/tmp/dconf
    cat > /var/tmp/dconf/udhcpd.conf <<DHCP_EOF
interface br0
start ${LAN_NET}.100
end ${LAN_NET}.200
option lease 86400
option subnet 255.255.255.0
option router ${LAN_IP}
option dns ${LAN_IP},0.0.0.0
DHCP_EOF
    killall dhcpd 2>/dev/null
    sleep 1
    dhcpd /var/tmp/dconf/udhcpd.conf >/dev/null 2>&1 &
    log "Restarted dhcpd on ${LAN_NET}.100-200"
  fi
}

# The stock firmware installs bridge-filter rules that drop every frame arriving
# on the WAN port (eth4): "ebtables -A INPUT -i eth4+ -j DROP" and the same in
# EB_FORWARD_BEFORE_LAN. They stop the WAN port from leaking into the LAN bridge.
# DHCP still works because vxdhcpc uses AF_PACKET sockets, which see frames before
# the bridge filter, but unicast replies (DNS, NTP, OpenVPN) delivered to the
# router can be discarded. While eth4 is used as a routed uplink it is not a
# bridge port, so lift those drops; restore them when eth4 goes back to br0.
ETH4_EB_DROPS="INPUT"
eth4_wan_unlock() {
  for ch in $ETH4_EB_DROPS; do
    n=0
    while ebtables -L $ch 2>/dev/null | grep -q '^-i eth4+ -j DROP' && [ $n -lt 4 ]; do
      ebtables -D $ch -i eth4+ -j DROP 2>/dev/null || break
      n=$((n+1))
    done
  done
  # Stock INPUT policy is DROP; make sure replies to router-originated traffic on eth4 are accepted.
  iptables -C INPUT -i eth4 -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT 2>/dev/null || \
    iptables -I INPUT 1 -i eth4 -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT 2>/dev/null
  iptables -C INPUT -i eth4 -p udp --sport 53 -j ACCEPT 2>/dev/null || \
    iptables -I INPUT 1 -i eth4 -p udp --sport 53 -j ACCEPT 2>/dev/null
  iptables -C INPUT -i eth4 -p udp --sport 123 -j ACCEPT 2>/dev/null || \
    iptables -I INPUT 1 -i eth4 -p udp --sport 123 -j ACCEPT 2>/dev/null
}
eth4_bridge_lock() {
  for ch in $ETH4_EB_DROPS; do
    ebtables -L $ch 2>/dev/null | grep -q '^-i eth4+ -j DROP' || \
      ebtables -A $ch -i eth4+ -j DROP 2>/dev/null
  done
}

setup_sta() {
  [ -f "$VPN/uplink.conf" ] || { log "Missing $VPN/uplink.conf"; return 1; }
  if [ -n "$(ip_of eth4)" ]; then
    ifconfig eth4 0.0.0.0 2>/dev/null
    brctl addif br0 eth4 2>/dev/null
  fi
  eth4_bridge_lock
  kill_hostapd_for "$WIFI_IF"
  sleep 1
  for sub in "$WIFI_IF" "${WIFI_IF}.2" "${WIFI_IF}.3" "${WIFI_IF}.4"; do
    brctl delif br0 "$sub" 2>/dev/null
  done
  for sub in "${WIFI_IF}.2" "${WIFI_IF}.3" "${WIFI_IF}.4"; do
    ifconfig "$sub" down 2>/dev/null
  done
  killall wpa_supplicant 2>/dev/null
  sleep 1
  ifconfig "$WIFI_IF" down 2>/dev/null
  wl -i "$WIFI_IF" down 2>/dev/null
  wl -i "$WIFI_IF" ap 0 2>/dev/null
  wl -i "$WIFI_IF" infra 1 2>/dev/null
  iw dev "$WIFI_IF" set type managed 2>/dev/null
  wl -i "$WIFI_IF" up 2>/dev/null
  ifconfig "$WIFI_IF" up 2>/dev/null
  /usr/sbin/wpa_supplicant -B -D nl80211 -i "$WIFI_IF" -c "$VPN/uplink.conf" -f "$RUN/wpa.log" >/dev/null 2>&1
  i=0
  while [ $i -lt 25 ]; do
    if wpa_cli -i "$WIFI_IF" status 2>/dev/null | grep -q '^wpa_state=COMPLETED'; then
      log "$WIFI_IF associated (COMPLETED)"
      return 0
    fi
    i=$((i+1))
    sleep 1
  done
  log "$WIFI_IF did not reach COMPLETED within 25s"
  return 1
}

setup_eth4() {
  killall wpa_supplicant 2>/dev/null
  eth4_wan_unlock
  ifconfig "$WIFI_IF" 0.0.0.0 2>/dev/null
  brctl delif br0 eth4 2>/dev/null
  ifconfig eth4 0.0.0.0 up 2>/dev/null
  i=0
  while [ $i -lt 8 ]; do
    [ "$(cat /sys/class/net/eth4/carrier 2>/dev/null)" = "1" ] && break
    i=$((i+1))
    sleep 1
  done
  log "eth4 prepared (carrier=$(cat /sys/class/net/eth4/carrier 2>/dev/null))"
  return 0
}

run_dhcp() {
  [ -x "$VPN/vxdhcpc" ] || { log "Missing $VPN/vxdhcpc"; return 1; }
  if ! "$VPN/vxdhcpc" "$IF" 20 > "$RUN/dhcp.env" 2>>"$LOG"; then
    log "vxdhcpc failed on $IF"
    return 1
  fi
  . "$RUN/dhcp.env"
  [ -z "$IP" ] && { log "Empty IP from vxdhcpc"; return 1; }
  [ -z "$MASK" ] && MASK=255.255.255.0
  ifconfig "$IF" "$IP" netmask "$MASK" up
  if [ -n "$GW" ]; then
    route del default 2>/dev/null
    route add default gw "$GW" dev "$IF" 2>/dev/null
  fi
  {
    for d in $DNS; do echo "nameserver $d"; done
    echo "nameserver 1.1.1.1"
    echo "nameserver 8.8.8.8"
  } > "$RUN/resolv.uplink"
  if ! ifconfig tun0 >/dev/null 2>&1; then
    cp "$RUN/resolv.uplink" /var/tmp/resolv.conf
    killall -HUP dnsmasq 2>/dev/null || dnsmasq -C /var/tmp/dconf/dnsmasq.conf >/dev/null 2>&1 &
  fi
  iptables -C INPUT -i "$IF" -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT 2>/dev/null || \
    iptables -I INPUT 1 -i "$IF" -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT 2>/dev/null
  iptables -t nat -C POSTROUTING -o "$IF" -j MASQUERADE 2>/dev/null || \
    iptables -t nat -A POSTROUTING -o "$IF" -j MASQUERADE 2>/dev/null
  [ -x "$VPN/vpn-ctl.sh" ] && "$VPN/vpn-ctl.sh" killswitch-apply >/dev/null 2>&1
  # Sync system clock via NTP so OpenVPN TLS certificate verification succeeds after boot
  if [ -x /usr/sbin/ntpclient ]; then
    /usr/sbin/ntpclient -c 1 -s -h time.cloudflare.com >/dev/null 2>&1 || \
      /usr/sbin/ntpclient -c 1 -s -h pool.ntp.org >/dev/null 2>&1 || \
      /usr/sbin/ntpclient -c 1 -s -h 162.159.200.1 >/dev/null 2>&1
  fi
  log "DHCP lease on $IF ($MODE): IP=$IP MASK=$MASK GW=$GW DNS=$DNS LEASE=$LEASE date=$(date '+%Y-%m-%d %H:%M:%S')"
  return 0
}

case "$1" in
  lan) apply_lan ;;
  start|restart)
    apply_lan
    if [ "$MODE" = "eth4" ]; then setup_eth4 && run_dhcp; else setup_sta && run_dhcp; fi
    ensure_ap
    ;;
  ensure)
    apply_lan
    if [ "$MODE" = "eth4" ]; then
      brctl delif br0 eth4 2>/dev/null
      eth4_wan_unlock
      if [ -s "$RUN/resolv.uplink" ] && ! grep -q '^nameserver' /var/tmp/resolv.conf 2>/dev/null && ! ifconfig tun0 >/dev/null 2>&1; then
        cp "$RUN/resolv.uplink" /var/tmp/resolv.conf
        log "ensure: restored uplink DNS to /var/tmp/resolv.conf"
      fi
      if [ -z "$(ip_of eth4)" ] || ! route -n | grep -q '^0\.0\.0\.0.*eth4$'; then
        log "ensure: eth4 missing IP/route, running DHCP"
        setup_eth4 && run_dhcp
      fi
    else
      if ! wpa_cli -i "$WIFI_IF" status 2>/dev/null | grep -q '^wpa_state=COMPLETED'; then
        log "ensure: $WIFI_IF not COMPLETED, reconnecting"
        setup_sta && run_dhcp
      elif [ -z "$(ip_of "$WIFI_IF")" ]; then
        log "ensure: $WIFI_IF has no IP, running DHCP"
        run_dhcp
      elif ! route -n | grep -q '^0\.0\.0\.0'; then
        log "ensure: missing default route, running DHCP"
        run_dhcp
      fi
    fi
    ensure_ap
    ;;
  *) echo "usage: $0 start|restart|ensure|lan"; exit 1 ;;
esac
