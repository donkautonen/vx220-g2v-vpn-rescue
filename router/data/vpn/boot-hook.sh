#!/bin/sh
# boot-hook.sh - run once at boot (after cos finishes init). Starts custom UI, hardening,
# re-applies desired Wi-Fi, connects wireless STA uplink + LAN 192.168.50.1, and starts OpenVPN.
VPN=/data/vpn
mkdir -p /tmp/vpn
[ -f /tmp/vpn/boothook.done ] && exit 0
touch /tmp/vpn/boothook.done
# wait for cos to finish bringing up LAN/Wi-Fi and stock daemons
i=0
while [ $i -lt 60 ]; do
  pidof cos >/dev/null 2>&1 && ifconfig br0 2>/dev/null | grep -q 'inet addr' && break
  i=$((i+1))
  sleep 2
done
# wait until cos has finished spawning hostapd + httpd (or up to 65s)
i=0
while [ $i -lt 32 ]; do
  pidof hostapd >/dev/null 2>&1 && pidof httpd >/dev/null 2>&1 && break
  i=$((i+1))
  sleep 2
done
sleep 8
chmod 755 $VPN/*.sh $VPN/vxhttpd $VPN/vxhelp $VPN/vxdhcpc $VPN/www/cgi-bin/api.cgi 2>/dev/null
$VPN/vpn-ctl.sh prepare
[ -f $VPN/harden_enabled ] && $VPN/harden.sh
echo 0 > $VPN/ssh_enabled
rm -f /tmp/vpn/maint_on
$VPN/start-ui.sh
[ -f $VPN/wifi.desired ] && $VPN/wifi-ctl.sh apply-desired >/tmp/vpn/wifi-boot.log 2>&1
if [ -f $VPN/uplink.conf ] && [ -x $VPN/uplink-wifi.sh ]; then
  $VPN/uplink-wifi.sh start >/tmp/vpn/uplink-boot.log 2>&1
fi
[ "$(cat $VPN/enabled 2>/dev/null)" = 1 ] && $VPN/vpn-ctl.sh start >/dev/null 2>&1
$VPN/svc-guard.sh >/dev/null 2>&1 &
exit 0
