#!/bin/sh
H=/data/vpn/vxhelp
# vpn-ctl.sh - OpenVPN control for TP-Link VX220-G2v
# usage: vpn-ctl.sh start|stop|restart|status|status-json|killswitch-apply|killswitch-off|prepare
VPN=/data/vpn
RUN=/tmp/vpn
BIN=$RUN/openvpn
PIDF=$RUN/openvpn.pid
LOG=$RUN/openvpn.log
PATH=/bin:/sbin:/usr/bin:/usr/sbin:$PATH
export PATH

mkdir -p $RUN $VPN/profiles

prepare() {
  # keep flash writes low: compressed binary lives on /data, unpacked to RAM
  if [ ! -x $BIN ] || [ $VPN/openvpn.tar.gz -nt $BIN ]; then
    if [ -f $VPN/openvpn.tar.gz ]; then
      tar -xzf $VPN/openvpn.tar.gz -C $RUN && chmod 755 $BIN
    elif [ -x $VPN/openvpn ]; then
      cp $VPN/openvpn $BIN && chmod 755 $BIN
    fi
  fi
  [ -x $BIN ]
}

running() { [ -f $PIDF ] && kill -0 $(cat $PIDF) 2>/dev/null; }

profile() {
  p=$(cat $VPN/profile 2>/dev/null)
  [ -n "$p" ] && [ -f "$VPN/profiles/$p" ] && { echo "$p"; return; }
  for f in $VPN/profiles/*.ovpn; do
    [ -f "$f" ] && { basename "$f"; return; }
  done
}

wan_ifs() {
  # non-LAN, non-tunnel interfaces that could carry WAN traffic
  for i in $(ls /sys/class/net); do
    case "$i" in br*|lo|tun*|ifb*|archer|bcmsw|wl*|eth[0-3]) ;; *) echo $i;; esac
  done
}

killswitch_off() {
  iptables -D FORWARD -j VX_KILLSWITCH 2>/dev/null
  iptables -F VX_KILLSWITCH 2>/dev/null
  iptables -X VX_KILLSWITCH 2>/dev/null
}

killswitch_apply() {
  if [ "$(cat $VPN/killswitch 2>/dev/null)" != "1" ] || [ "$(cat $VPN/enabled 2>/dev/null)" != "1" ]; then
    killswitch_off; return
  fi
  iptables -N VX_KILLSWITCH 2>/dev/null
  iptables -F VX_KILLSWITCH
  # allow LAN<->LAN and traffic into the tunnel; drop LAN->WAN outside tunnel
  iptables -A VX_KILLSWITCH -o br+ -j RETURN
  iptables -A VX_KILLSWITCH -o tun+ -j RETURN
  iptables -A VX_KILLSWITCH -i tun+ -j RETURN
  iptables -A VX_KILLSWITCH -i br+ -j DROP
  iptables -C FORWARD -j VX_KILLSWITCH 2>/dev/null || iptables -I FORWARD 1 -j VX_KILLSWITCH
}

start() {
  if running; then echo "already running"; return 0; fi
  prepare || { echo "openvpn binary missing" >> $LOG; return 1; }
  p=$(profile)
  [ -z "$p" ] && { echo "no profile" >> $LOG; return 1; }
  echo 1 > $VPN/enabled
  [ -e /dev/net/tun ] || mknod /dev/net/tun c 10 200 2>/dev/null
  AUTH=""
  [ -s $VPN/auth.txt ] && AUTH="--auth-user-pass $VPN/auth.txt"
  # strip directives the no-compression build rejects, keep original intact
  cp "$VPN/profiles/$p" $RUN/active.ovpn
  : > $LOG
  $BIN --config $RUN/active.ovpn $AUTH \
    --dev tun0 --writepid $PIDF --log-append $LOG \
    --script-security 2 --route-up $VPN/vpn-up.sh --down $VPN/vpn-down.sh \
    --allow-compression yes --connect-retry 5 30 --resolv-retry infinite --verb 3 --daemon vx-openvpn
  sleep 1
  killswitch_apply
}

stop() {
  echo 0 > $VPN/enabled
  if [ -f $PIDF ]; then kill $(cat $PIDF) 2>/dev/null; sleep 2; fi
  running && kill -9 $(cat $PIDF) 2>/dev/null
  killall vx-openvpn 2>/dev/null
  rm -f $PIDF
  killswitch_off
}

tun_ip() { ifconfig tun0 2>/dev/null | sed -n 's/.*inet addr:\([0-9.]*\).*/\1/p'; }

status_json() {
  st=disconnected; running && st=connecting
  grep -q 'Initialization Sequence Completed' $LOG 2>/dev/null && running && st=connected
  ip=$(tun_ip)
  ks=$(cat $VPN/killswitch 2>/dev/null); [ "$ks" = 1 ] && ks=true || ks=false
  en=$(cat $VPN/enabled 2>/dev/null); [ "$en" = 1 ] && en=true || en=false
  up=$(cut -d' ' -f1 /proc/uptime)
  mem=$(grep MemAvailable /proc/meminfo | tr -dc '0-9')
  auth=false; [ -s $VPN/auth.txt ] && auth=true
  log=$(tail -n 25 $LOG 2>/dev/null | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' | sed 's/$/\\n/' | tr -d '\n')
  $H echo -n "{\"state\":\"$st\",\"tun_ip\":\"$ip\",\"profile\":\"$(profile)\",\"killswitch\":$ks,\"enabled\":$en,\"auth_set\":$auth,\"uptime\":$up,\"mem_avail_kb\":$mem,\"log\":\"$log\"}"
}

case "$1" in
  start) start ;;
  stop) stop ;;
  restart) stop; start ;;
  prepare) prepare ;;
  killswitch-apply) killswitch_apply ;;
  killswitch-off) killswitch_off ;;
  status) status_json; echo ;;
  status-json) status_json ;;
  *) echo "usage: $0 start|stop|restart|status|status-json|killswitch-apply|killswitch-off|prepare"; exit 1 ;;
esac
