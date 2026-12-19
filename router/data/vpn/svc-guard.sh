#!/bin/sh
# Re-applies hardening, wireless STA uplink + LAN 192.168.50.1, Wi-Fi desired state,
# kill-switch, OpenVPN, and custom UI every 60 s.
VPN=/data/vpn
while :; do
  [ -f $VPN/harden_enabled ] && $VPN/harden.sh
  [ -f $VPN/uplink.conf ] && [ -x $VPN/uplink-wifi.sh ] && $VPN/uplink-wifi.sh ensure >/dev/null 2>&1
  [ -f $VPN/wifi.desired ] && $VPN/wifi-ctl.sh apply-desired >/dev/null 2>&1
  [ "$(cat $VPN/killswitch 2>/dev/null)" = 1 ] && ! iptables -C FORWARD -j VX_KILLSWITCH 2>/dev/null && $VPN/vpn-ctl.sh killswitch-apply
  if [ "$(cat $VPN/enabled 2>/dev/null)" = 1 ]; then
    if ! { [ -f /tmp/vpn/openvpn.pid ] && kill -0 $(cat /tmp/vpn/openvpn.pid) 2>/dev/null; }; then
      $VPN/vpn-ctl.sh start >/dev/null 2>&1
    fi
  fi
  pidof vxhttpd >/dev/null 2>&1 || $VPN/start-ui.sh
  sleep 60
done
