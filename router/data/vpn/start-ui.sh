#!/bin/sh
# Start custom admin UI (port from /data/vpn/ui_port, default 8080).
VPN=/data/vpn
PORT=$(cat $VPN/ui_port 2>/dev/null); [ -z "$PORT" ] && PORT=8080
pidof vxhttpd >/dev/null 2>&1 && exit 0
if [ "$PORT" = "80" ] && pidof httpd >/dev/null 2>&1; then
  killall httpd 2>/dev/null
  sleep 1
fi
AUTH=""
[ -s $VPN/web.pass ] && AUTH="-a $VPN/web.pass"
$VPN/vxhttpd -p $PORT -h $VPN/www $AUTH >/tmp/vpn/httpd.log 2>&1 &
iptables -C INPUT -i br+ -p tcp --dport $PORT -j ACCEPT 2>/dev/null || iptables -I INPUT 1 -i br+ -p tcp --dport $PORT -j ACCEPT
