#!/bin/sh
# uplink-wifi.sh - Wireless STA uplink (wl0 -> Starlink/upstream Wi-Fi) + LAN 192.168.50.1/24
VPN=/data/vpn
RUN=/tmp/vpn
LOG=$RUN/uplink.log
PATH=/bin:/sbin:/usr/bin:/usr/sbin:$PATH
export PATH

mkdir -p $RUN /var/run/wpa_supplicant
IF=$(cat $VPN/uplink_if 2>/dev/null)
[ -z "$IF" ] && IF=wl0
LAN_IP=$(cat $VPN/lan_ip 2>/dev/null)
[ -z "$LAN_IP" ] && LAN_IP=192.168.50.1
LAN_NET=$(echo "$LAN_IP" | sed 's/\.[0-9]*$//')

log() { echo "$(date '+%H:%M:%S') $*" >> $LOG; }

ip_of() { ifconfig "$1" 2>/dev/null | sed -n 's/.*inet addr:\([0-9.]*\).*/\1/p'; }

# Keep the AP radio (the one NOT used as uplink) beaconing across boots.
# hostapd on this firmware stalls in COUNTRY_UPDATE when the config carries
# country_code (regulatory domain is reset to 00 by the STA uplink), so drop it.
ap_if() { [ "$IF" = "wl0" ] && echo wl1 || echo wl0; }
fix_ap_conf() {
  c="$1"
  [ -f "$c" ] || return 0
  sed -i -e '/^country_code=/d' -e 's/^ieee80211d=.*/ieee80211d=0/' -e 's/^ieee80211h=.*/ieee80211h=0/' "$c"
}
ensure_ap() {
  A=$(ap_if)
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
    cat > /var/tmp/dconf/udhcpd.conf <<EOF
interface br0
start ${LAN_NET}.100
end ${LAN_NET}.200
option lease 86400
option subnet 255.255.255.0
option router ${LAN_IP}
option dns ${LAN_IP},0.0.0.0
EOF
    killall dhcpd 2>/dev/null
    sleep 1
    dhcpd /var/tmp/dconf/udhcpd.conf >/dev/null 2>&1 &
    log "Restarted dhcpd on ${LAN_NET}.100-200"
  fi
}

setup_sta() {
  [ -f "$VPN/uplink.conf" ] || { log "Missing $VPN/uplink.conf"; return 1; }
  kill_hostapd_for "$IF"
  sleep 1
  for sub in "$IF" "${IF}.2" "${IF}.3" "${IF}.4"; do
    brctl delif br0 "$sub" 2>/dev/null
  done
  for sub in "${IF}.2" "${IF}.3" "${IF}.4"; do
    ifconfig "$sub" down 2>/dev/null
  done
  killall wpa_supplicant 2>/dev/null
  sleep 1
  ifconfig "$IF" down 2>/dev/null
  wl -i "$IF" down 2>/dev/null
  wl -i "$IF" ap 0 2>/dev/null
  wl -i "$IF" infra 1 2>/dev/null
  iw dev "$IF" set type managed 2>/dev/null
  wl -i "$IF" up 2>/dev/null
  ifconfig "$IF" up 2>/dev/null
  /usr/sbin/wpa_supplicant -B -D nl80211 -i "$IF" -c "$VPN/uplink.conf" -f "$RUN/wpa.log" >/dev/null 2>&1
  i=0
  while [ $i -lt 25 ]; do
    if wpa_cli -i "$IF" status 2>/dev/null | grep -q '^wpa_state=COMPLETED'; then
      log "$IF associated (COMPLETED)"
      return 0
    fi
    i=$((i+1))
    sleep 1
  done
  log "$IF did not reach COMPLETED within 25s"
  return 1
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
  iptables -C INPUT -i "$IF" -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT 2>/dev/null ||     iptables -I INPUT 1 -i "$IF" -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT 2>/dev/null
  # Sync system clock via NTP so OpenVPN TLS certificate verification succeeds after boot
  if [ -x /usr/sbin/ntpclient ]; then
    /usr/sbin/ntpclient -c 1 -s -h time.cloudflare.com >/dev/null 2>&1 || \
      /usr/sbin/ntpclient -c 1 -s -h pool.ntp.org >/dev/null 2>&1 || \
      /usr/sbin/ntpclient -c 1 -s -h 162.159.200.1 >/dev/null 2>&1
  fi
  log "DHCP lease on $IF: IP=$IP MASK=$MASK GW=$GW DNS=$DNS LEASE=$LEASE date=$(date '+%Y-%m-%d %H:%M:%S')"
  return 0
}

case "$1" in
  lan)
    apply_lan
    ;;
  start|restart)
    apply_lan
    setup_sta && run_dhcp
    ensure_ap
    ;;
  ensure)
    apply_lan
    if ! wpa_cli -i "$IF" status 2>/dev/null | grep -q '^wpa_state=COMPLETED'; then
      log "ensure: $IF not COMPLETED, reconnecting"
      setup_sta && run_dhcp
    elif [ -z "$(ip_of "$IF")" ]; then
      log "ensure: $IF has no IP, running DHCP"
      run_dhcp
    elif ! route -n | grep -q '^0\.0\.0\.0'; then
      log "ensure: missing default route, running DHCP"
      run_dhcp
    fi
    ensure_ap
    ;;
  *)
    echo "usage: $0 start|restart|ensure|lan"
    exit 1
    ;;
esac
