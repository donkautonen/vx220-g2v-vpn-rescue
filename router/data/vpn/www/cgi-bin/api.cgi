#!/bin/sh
# api.cgi - backend for TP-Link VX220-G2v custom admin UI (BusyBox 1.23 ash: no printf, no dd)
VPN=/data/vpn
H=$VPN/vxhelp
PATH=/bin:/sbin:/usr/bin:/usr/sbin:$VPN:$PATH
export PATH

urldec() { $H urldec "$1"; }
param() { echo "$1" | tr '&' '\n' | grep "^$2=" | head -n 1 | cut -d= -f2-; }
json_esc() { $H jsonesc; }

BODY=""
if [ "$REQUEST_METHOD" = "POST" ] && [ -n "$CONTENT_LENGTH" ] && [ "$CONTENT_LENGTH" -gt 0 ]; then
  BODY=$($H read "$CONTENT_LENGTH")
fi
ACT=$(param "$QUERY_STRING" action)
[ -z "$ACT" ] && ACT=$(param "$BODY" action)

hdr_json() { $H echo -e 'Content-Type: application/json; charset=utf-8\r'; $H echo -e 'Cache-Control: no-cache\r'; $H echo -e '\r'; }

case "$ACT" in
status)
  hdr_json
  $VPN/vpn-ctl.sh status-json
  ;;
profiles)
  hdr_json
  $H echo -n '{"profiles":['
  first=1
  for f in $VPN/profiles/*.ovpn; do
    [ -f "$f" ] || continue
    n=$(basename "$f")
    [ $first = 1 ] || $H echo -n ','
    first=0
    $H echo -n "\"$n\""
  done
  cur=$(cat $VPN/profile 2>/dev/null)
  $H echo -n "],\"selected\":\"$cur\"}"
  ;;
vpn)
  v=$(param "$BODY" value); p=$(urldec "$(param "$BODY" profile)")
  case "$p" in *[!A-Za-z0-9._-]*|.*|'') ;; *) [ -f "$VPN/profiles/$p" ] && echo "$p" > $VPN/profile ;; esac
  hdr_json
  if [ "$v" = "on" ]; then $VPN/vpn-ctl.sh start >/dev/null 2>&1; else $VPN/vpn-ctl.sh stop >/dev/null 2>&1; fi
  $VPN/vpn-ctl.sh status-json
  ;;
profile)
  p=$(urldec "$(param "$BODY" profile)")
  hdr_json
  case "$p" in *[!A-Za-z0-9._-]*|.*|'') echo '{"ok":false,"msg":"Invalid profile"}'; exit 0;; esac
  [ -f "$VPN/profiles/$p" ] && echo "$p" > $VPN/profile
  echo '{"ok":true}'
  ;;
killswitch)
  v=$(param "$BODY" value)
  if [ "$v" = "on" ]; then echo 1 > $VPN/killswitch; else echo 0 > $VPN/killswitch; fi
  $VPN/vpn-ctl.sh killswitch-apply >/dev/null 2>&1
  hdr_json; $VPN/vpn-ctl.sh status-json
  ;;
auth)
  u=$(urldec "$(param "$BODY" user)"); pw=$(urldec "$(param "$BODY" pass)")
  hdr_json
  if [ -z "$u" ] || [ -z "$pw" ]; then echo '{"ok":false,"msg":"Username and password are required"}'; exit 0; fi
  ( umask 077; { echo "$u"; echo "$pw"; } > $VPN/auth.txt.tmp ) && cat $VPN/auth.txt.tmp > $VPN/auth.txt && rm -f $VPN/auth.txt.tmp && chmod 600 $VPN/auth.txt
  echo '{"ok":true,"msg":"Credentials saved"}'
  ;;
upload)
  n=$(urldec "$(param "$QUERY_STRING" name)")
  hdr_json
  case "$n" in *[!A-Za-z0-9._-]*|.*|'') echo '{"ok":false,"msg":"Invalid file name"}'; exit 0;; esac
  case "$n" in *.ovpn) ;; *) n="$n.ovpn";; esac
  if [ -z "$BODY" ] || ! echo "$BODY" | grep -q '^remote \|^client\|^dev '; then
    echo '{"ok":false,"msg":"File does not look like an .ovpn profile"}'; exit 0
  fi
  mkdir -p $VPN/profiles
  ( umask 077; echo "$BODY" | sed -e 's/^comp-lzo.*/#&/' -e 's/^compress.*/#&/' > "$VPN/profiles/$n" )
  echo '{"ok":true,"msg":"Profile saved"}'
  ;;
delete)
  n=$(urldec "$(param "$BODY" profile)")
  case "$n" in *[!A-Za-z0-9._-]*|.*|'') ;; *) rm -f "$VPN/profiles/$n";; esac
  hdr_json; echo '{"ok":true}'
  ;;
wifi)
  hdr_json
  if [ "$REQUEST_METHOD" = "POST" ]; then
    msg=$($VPN/wifi-ctl.sh set "$BODY" 2>&1)
    $H echo -n "{\"ok\":true,\"msg\":\"$(echo "$msg" | json_esc)\"}"
  else
    $VPN/wifi-ctl.sh status-json
  fi
  ;;
uplink)
  WIF=$(cat $VPN/uplink_if 2>/dev/null); [ -z "$WIF" ] && WIF=wl1
  MODE=$(cat $VPN/uplink_mode 2>/dev/null)
  [ -z "$MODE" ] && MODE=$(sed -n 's/^# *UPLINK_MODE=\([a-z0-9]*\).*/\1/p' $VPN/uplink.conf 2>/dev/null | head -n 1)
  [ "$MODE" = "eth4" ] || MODE=wifi
  hdr_json
  if [ "$REQUEST_METHOD" = "POST" ]; then
    nm=$(urldec "$(param "$BODY" mode)")
    [ "$nm" = "eth4" ] && MODE=eth4 || MODE=wifi
    echo "$MODE" > $VPN/uplink_mode
    if [ "$MODE" = "eth4" ]; then
      if [ -f $VPN/uplink.conf ]; then
        grep -v '^# *UPLINK_MODE=' $VPN/uplink.conf > $VPN/uplink.conf.tmp
        { echo "# UPLINK_MODE=eth4"; cat $VPN/uplink.conf.tmp; } > $VPN/uplink.conf
        rm -f $VPN/uplink.conf.tmp
        chmod 600 $VPN/uplink.conf
      else
        echo "# UPLINK_MODE=eth4" > $VPN/uplink.conf && chmod 600 $VPN/uplink.conf
      fi
      ( sleep 1; $VPN/uplink-wifi.sh restart; [ "$(cat $VPN/enabled 2>/dev/null)" = 1 ] && $VPN/vpn-ctl.sh restart ) >/dev/null 2>&1 &
      echo '{"ok":true,"msg":"Uplink switched to wired WAN (eth4). Please wait about 30 seconds."}'
      exit 0
    fi
    ss=$(urldec "$(param "$BODY" ssid)")
    pw=$(urldec "$(param "$BODY" pass)")
    if [ -z "$ss" ]; then
      ss=$(sed -n 's/^[[:space:]]*ssid="\(.*\)"$/\1/p' $VPN/uplink.conf 2>/dev/null | head -n 1 | tr -d '\n')
    fi
    if [ -z "$ss" ] || [ ${#ss} -gt 32 ]; then echo '{"ok":false,"msg":"Network name must be 1-32 characters"}'; exit 0; fi
    mkdir -p /tmp/vpn
    umask 077
    CC=$(cat $VPN/uplink_country 2>/dev/null); [ -z "$CC" ] && CC=AU
    $H echo "Q$ss" | sed 's/^Q//' > /tmp/vpn/ul_ssid
    if [ -n "$pw" ]; then
      l=${#pw}
      hex=0; case "$pw" in *[!0-9A-Fa-f]*) ;; *) [ $l = 64 ] && hex=1;; esac
      if [ $hex = 0 ] && { [ $l -lt 8 ] || [ $l -gt 63 ]; }; then echo '{"ok":false,"msg":"Password must be 8-63 characters"}'; rm -f /tmp/vpn/ul_ssid; exit 0; fi
      $H echo "Q$pw" | sed 's/^Q//' > /tmp/vpn/ul_pw
    else
      grep '^[[:space:]]*psk=' $VPN/uplink.conf 2>/dev/null | head -n 1 | sed 's/^[[:space:]]*//' > /tmp/vpn/ul_pskline
      if [ ! -s /tmp/vpn/ul_pskline ]; then echo '{"ok":false,"msg":"Enter the network password"}'; rm -f /tmp/vpn/ul_ssid; exit 0; fi
    fi
    {
      echo '# UPLINK_MODE=wifi'
      echo 'ctrl_interface=/var/run/wpa_supplicant'
      echo "country=$CC"
      echo 'network={'
      $H echo -n '    ssid="'
      sed -e 's/\\\\/\\\\\\\\/g' -e 's/"/\\"/g' /tmp/vpn/ul_ssid | tr -d '\n'
      echo '"'
      if [ -n "$pw" ]; then
        if [ $hex = 1 ]; then $H echo -n '    psk='; tr -d '\n' < /tmp/vpn/ul_pw; echo
        else
          $H echo -n '    psk="'
          sed -e 's/\\\\/\\\\\\\\/g' -e 's/"/\\"/g' /tmp/vpn/ul_pw | tr -d '\n'
          echo '"'
        fi
      else
        $H echo -n '    '; cat /tmp/vpn/ul_pskline
      fi
      echo '    key_mgmt=WPA-PSK'
      echo '}'
    } > $VPN/uplink.conf.tmp && cat $VPN/uplink.conf.tmp > $VPN/uplink.conf && rm -f $VPN/uplink.conf.tmp && chmod 600 $VPN/uplink.conf
    rm -f /tmp/vpn/ul_ssid /tmp/vpn/ul_pw /tmp/vpn/ul_pskline
    ( sleep 1; $VPN/uplink-wifi.sh restart; [ "$(cat $VPN/enabled 2>/dev/null)" = 1 ] && $VPN/vpn-ctl.sh restart ) >/dev/null 2>&1 &
    echo '{"ok":true,"msg":"Saved (Wi-Fi uplink). The router is connecting to the new network, please wait about a minute."}'
    exit 0
  fi
  if [ "$MODE" = "eth4" ]; then
    IF=eth4
    ip=$(ifconfig eth4 2>/dev/null | sed -n 's/.*inet addr:\([0-9.]*\).*/\1/p')
    car=$(cat /sys/class/net/eth4/carrier 2>/dev/null)
    if [ -n "$ip" ]; then st=COMPLETED; elif [ "$car" = "1" ]; then st=LINK; else st=DOWN; fi
    ss=""; sig=""
  else
    IF=$WIF
    st=$(wpa_cli -i "$IF" status 2>/dev/null | sed -n 's/^wpa_state=//p')
    ss=$(wpa_cli -i "$IF" status 2>/dev/null | sed -n 's/^ssid=//p')
    ip=$(ifconfig "$IF" 2>/dev/null | sed -n 's/.*inet addr:\([0-9.]*\).*/\1/p')
    sig=$(wpa_cli -i "$IF" signal_poll 2>/dev/null | sed -n 's/^RSSI=//p')
  fi
  cs=$(sed -n 's/^[[:space:]]*ssid="\(.*\)"$/\1/p' $VPN/uplink.conf 2>/dev/null | head -n 1 | tr -d '\n')
  $H echo -n "{\"mode\":\"$MODE\",\"if\":\"$IF\",\"state\":\"$st\",\"ssid\":\"$($H echo -n "x$ss" | sed 's/^x//' | json_esc)\",\"configured_ssid\":\"$($H echo -n "x$cs" | sed 's/^x//' | json_esc)\",\"ip\":\"$ip\",\"signal\":\"$sig\"}"
  ;;
network)
  hdr_json
  $VPN/net-status.sh
  ;;
security)
  hdr_json
  $VPN/sec-status.sh
  ;;
svc)
  v=$(param "$BODY" value)
  if [ "$v" = "block" ]; then touch $VPN/harden_enabled; $VPN/harden.sh >/dev/null 2>&1; else rm -f $VPN/harden_enabled; fi
  hdr_json; $VPN/sec-status.sh
  ;;
ssh)
  hdr_json
  if [ "$REQUEST_METHOD" = "POST" ]; then
    v=$(param "$BODY" value)
    if [ "$v" = "on" ]; then $VPN/ssh-ctl.sh on; else $VPN/ssh-ctl.sh off; fi
  else
    $VPN/ssh-ctl.sh status
  fi
  ;;
maint_upload)
  # Script update endpoint: only active while LAN maintenance access is ON.
  hdr_json
  if [ ! -f /tmp/vpn/maint_on ]; then echo '{"ok":false,"msg":"Maintenance access is not enabled"}'; exit 0; fi
  n=$(urldec "$(param "$QUERY_STRING" name)")
  case "$n" in
    *.sh|api.cgi|index.html)
      case "$n" in */*|*..*) echo '{"ok":false,"msg":"Invalid file name"}'; exit 0 ;; esac
      if [ "$n" = "api.cgi" ]; then dst="$VPN/www/cgi-bin/api.cgi"; m=755
      elif [ "$n" = "index.html" ]; then dst="$VPN/www/index.html"; m=644
      else dst="$VPN/$n"; m=755; fi
      $H echo -n "$BODY" > "$dst.tmp" && cat "$dst.tmp" > "$dst" && rm -f "$dst.tmp" && chmod $m "$dst"
      echo '{"ok":true,"msg":"File updated"}'
      ;;
    *) echo '{"ok":false,"msg":"Allowed files: *.sh, api.cgi, index.html"}' ;;
  esac
  ;;
reboot)
  hdr_json; echo '{"ok":true,"msg":"Router is rebooting..."}'
  (sleep 2; reboot) >/dev/null 2>&1 &
  ;;
*)
  hdr_json; echo '{"ok":false,"msg":"Unknown action"}'
  ;;
esac
