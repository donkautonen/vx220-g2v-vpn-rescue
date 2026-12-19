#!/bin/sh
# harden.sh - stop/block ISP remote-management, UPnP, DLNA, Samba, SNMP, DDNS.
# Also stops stock httpd when custom UI is configured for port 80.
# Does NOT touch cos, hostapd, eapd, acsd, dnsmasq, dhcpd, dnsProxy or NAT.
VPN=/data/vpn
LOG=/tmp/vpn/harden.log
mkdir -p /tmp/vpn
SVCS="cwmp tr143d upnpd minidlnad smbd nmbd snmpd dyndns noipdns diagTool"
[ "$(cat $VPN/ui_port 2>/dev/null)" = "80" ] && SVCS="$SVCS httpd"
for s in $SVCS; do
  if pidof $s >/dev/null 2>&1; then killall $s 2>/dev/null; sleep 1; pidof $s >/dev/null 2>&1 && killall -9 $s 2>/dev/null; echo "$(date) stopped $s" >> $LOG; fi
done
# Block TR-069 (7547), provider remote HTTPS (443), and SNMP (161) from WAN side; keep LAN access.
iptables -C INPUT ! -i br+ -p tcp --dport 7547 -j DROP 2>/dev/null || iptables -I INPUT 1 ! -i br+ -p tcp --dport 7547 -j DROP
iptables -C INPUT ! -i br+ -p tcp --dport 443 -j DROP 2>/dev/null || iptables -I INPUT 1 ! -i br+ -p tcp --dport 443 -j DROP
iptables -C INPUT ! -i br+ -p udp --dport 161 -j DROP 2>/dev/null || iptables -I INPUT 1 ! -i br+ -p udp --dport 161 -j DROP
exit 0
