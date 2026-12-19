#!/bin/sh
VPN=/data/vpn
# keep kill-switch if enabled (blocks leak), otherwise remove
$VPN/vpn-ctl.sh killswitch-apply
# Restore uplink DNS so OpenVPN can re-resolve server hostname on reconnect
if [ -f /tmp/vpn/resolv.uplink ]; then
  cp /tmp/vpn/resolv.uplink /var/tmp/resolv.conf
  killall -HUP dnsmasq 2>/dev/null
fi
exit 0
