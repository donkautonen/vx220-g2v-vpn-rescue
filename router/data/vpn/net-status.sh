#!/bin/sh
# net-status.sh - LAN/WAN status + connected clients (JSON)
H=/data/vpn/vxhelp
MODE=$(cat /data/vpn/uplink_mode 2>/dev/null)
if [ "$MODE" = "eth4" ]; then UPLINK_IF=eth4; else UPLINK_IF=$(cat /data/vpn/uplink_if 2>/dev/null); fi
j() { $H echo -n "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g'; }
ipof() { ifconfig "$1" 2>/dev/null | sed -n 's/.*inet addr:\([0-9.]*\).*/\1/p'; }
lan=$(ipof br0)
wan=""; wanif=""
if [ -n "$UPLINK_IF" ]; then
  a=$(ipof "$UPLINK_IF"); [ -n "$a" ] && { wan=$a; wanif=$UPLINK_IF; }
fi
if [ -z "$wan" ]; then
  for i in $(ls /sys/class/net); do
    case "$i" in ppp*|eth4*|nas*|wl0.1|wl1.1)
      a=$(ipof $i); if [ -n "$a" ]; then wan=$a; wanif=$i; break; fi;;
    esac
  done
fi
gw=$(route -n 2>/dev/null | sed -n 's/^0\.0\.0\.0 *\([0-9.]*\).*/\1/p' | head -n 1)
$H echo -n "{\"lan_ip\":\"$lan\",\"wan_if\":\"$wanif\",\"wan_ip\":\"$wan\",\"gateway\":\"$gw\",\"clients\":["
first=1
grep -v '^IP' /proc/net/arp > /tmp/vpn/arp.txt
while read ip t fl mac mask dev; do
  [ "$fl" = "0x0" ] && continue
  case "$dev" in br*) ;; *) continue;; esac
  name=""
  for lf in /var/tmp/udhcpd.leases /var/lib/misc/dnsmasq.leases /tmp/dhcp.leases; do
    [ -f "$lf" ] && name=$(grep -a -i "$mac" "$lf" 2>/dev/null | tr -d '\0' | cut -d' ' -f4 | head -n 1)
  done
  sep=","; [ $first = 1 ] && sep=""
  $H echo -n "$sep{\"ip\":\"$ip\",\"mac\":\"$mac\",\"name\":\"$(j "$name")\"}"
  first=0
done < /tmp/vpn/arp.txt
$H echo -n ']}'
