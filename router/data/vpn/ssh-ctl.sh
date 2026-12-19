#!/bin/sh
# ssh-ctl.sh - LAN-only maintenance shell toggle (default OFF, never auto-started at boot)
# Uses utelnetd bound strictly to br0 (192.168.50.1) port 2323 with /bin/login + iptables -i br0 only.
VPN=/data/vpn
PORT=2323
PATH=/bin:/sbin:/usr/bin:/usr/sbin:$PATH
export PATH

is_running() { ps | grep "utelnetd.*-p $PORT" | grep -v grep >/dev/null 2>&1; }
fw_off() {
  iptables -D INPUT -i br0 -p tcp --dport $PORT -j ACCEPT 2>/dev/null
  iptables -D INPUT ! -i br0 -p tcp --dport $PORT -j DROP 2>/dev/null
}
fw_on() {
  fw_off
  iptables -I INPUT 1 ! -i br0 -p tcp --dport $PORT -j DROP 2>/dev/null
  iptables -I INPUT 1 -i br0 -p tcp --dport $PORT -j ACCEPT 2>/dev/null
}
stop_svc() {
  for p in $(ps | grep "utelnetd.*-p $PORT" | grep -v grep | sed 's/^ *//' | cut -d' ' -f1); do
    kill "$p" 2>/dev/null
  done
  fw_off
  rm -f /tmp/vpn/maint_on
  echo 0 > $VPN/ssh_enabled
}
start_svc() {
  mkdir -p /tmp/vpn
  stop_svc
  fw_on
  /usr/sbin/utelnetd -i br0 -p $PORT -l /bin/login -d >/dev/null 2>&1
  touch /tmp/vpn/maint_on
  echo 1 > $VPN/ssh_enabled
}
status_json() {
  lan=$(ifconfig br0 2>/dev/null | sed -n 's/.*inet addr:\([0-9.]*\).*/\1/p')
  [ -z "$lan" ] && lan=192.168.50.1
  if is_running; then on=true; else on=false; fi
  echo "{\"enabled\":$on,\"port\":$PORT,\"bind\":\"$lan\",\"proto\":\"telnet-lan\"}"
}

case "$1" in
  start|on) start_svc; status_json ;;
  stop|off) stop_svc; status_json ;;
  status) status_json ;;
  *) echo "usage: $0 on|off|status"; exit 1 ;;
esac
