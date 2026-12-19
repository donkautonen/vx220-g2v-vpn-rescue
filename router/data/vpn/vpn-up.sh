#!/bin/sh
# called by OpenVPN --route-up
VPN=/data/vpn
$VPN/vpn-ctl.sh killswitch-apply
# NAT LAN clients out through the tunnel
iptables -t nat -C POSTROUTING -o tun+ -j MASQUERADE 2>/dev/null || iptables -t nat -I POSTROUTING 1 -o tun+ -j MASQUERADE
# MSS clamp for tunnel
iptables -t mangle -C FORWARD -o tun+ -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --clamp-mss-to-pmtu 2>/dev/null || \
  iptables -t mangle -A FORWARD -o tun+ -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --clamp-mss-to-pmtu 2>/dev/null
# Apply pushed VPN DNS servers so LAN/Wi-Fi clients have zero DNS leaks
dns_list=""
i=1
while :; do
  eval "opt=\$foreign_option_$i"
  [ -z "$opt" ] && break
  case "$opt" in
    "dhcp-option DNS "*)
      ip=$(echo "$opt" | sed 's/^dhcp-option DNS //')
      dns_list="$dns_list $ip"
      ;;
  esac
  i=$((i+1))
done
if [ -n "$dns_list" ]; then
  {
    for d in $dns_list; do echo "nameserver $d"; done
  } > /var/tmp/resolv.conf
  killall -HUP dnsmasq 2>/dev/null
fi
exit 0
