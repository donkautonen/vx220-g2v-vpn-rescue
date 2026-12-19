#!/bin/sh
# wifi-ctl.sh - view / change 2.4 GHz (wl1) and 5 GHz (wl0) SSID, WPA2 key, radio state.
# Respects /data/vpn/uplink_if so an interface in STA uplink mode is never overwritten to AP.
VPN=/data/vpn
H=$VPN/vxhelp
UPLINK_IF=$(cat $VPN/uplink_if 2>/dev/null)
urldec() { $H urldec "$1"; }
param() { echo "$1" | tr '&' '\n' | grep "^$2=" | head -n 1 | cut -d= -f2-; }
json_str() { $H echo -n "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g'; }

live_ssid_of() {
  if [ "$1" = "$UPLINK_IF" ]; then
    v=$(wpa_cli -i "$1" status 2>/dev/null | sed -n 's/^ssid=//p')
    [ -n "$v" ] && { echo "STA:$v"; return; }
  fi
  v=$(hostapd_cli -i "$1" status 2>/dev/null | sed -n 's/^ssid\[0\]=//p')
  [ -z "$v" ] && v=$(wl -i "$1" ssid 2>/dev/null | sed -n 's/^Current SSID: "\(.*\)"/\1/p')
  echo "$v"
}

status_json() {
  s0=$(nvram get wl0_ssid 2>/dev/null); s1=$(nvram get wl1_ssid 2>/dev/null)
  r0=$(nvram get wl0_radio 2>/dev/null); r1=$(nvram get wl1_radio 2>/dev/null)
  a0=$(live_ssid_of wl0)
  a1=$(live_ssid_of wl1)
  $H echo -n "{\"g5\":{\"if\":\"wl0\",\"ssid\":\"$(json_str "$s0")\",\"live_ssid\":\"$(json_str "$a0")\",\"radio\":\"$r0\",\"akm\":\"$(nvram get wl0_akm 2>/dev/null)\"},"
  $H echo -n "\"g24\":{\"if\":\"wl1\",\"ssid\":\"$(json_str "$s1")\",\"live_ssid\":\"$(json_str "$a1")\",\"radio\":\"$r1\",\"akm\":\"$(nvram get wl1_akm 2>/dev/null)\"}}"
}

valid_ssid() { [ -n "$1" ] && [ ${#1} -le 32 ]; }

set_band() { # $1=prefix $2=ssid $3=pass $4=radio
  p=$1
  if valid_ssid "$2"; then nvram set ${p}_ssid="$2"; fi
  if [ -n "$3" ]; then
    l=${#3}
    if [ $l -ge 8 ] && [ $l -le 63 ]; then
      nvram set ${p}_wpa_psk="$3"; nvram set ${p}_akm=psk2; nvram set ${p}_crypto=aes; nvram set ${p}_wsec=4
    else
      echo "Password must be 8-63 characters ($p). "
    fi
  fi
  case "$4" in 0|1) nvram set ${p}_radio="$4";; esac
}

restart_single_hostapd() { # $1=wl1|wl0 $2=conf
  pat="2G_hostapd_wl1"
  [ "$1" = "wl0" ] && pat="5G_hostapd_wl0"
  for p in $(ps | grep "$pat" | grep -v grep | sed 's/^ *//' | cut -d' ' -f1); do
    kill "$p" 2>/dev/null
  done
  sleep 1
  [ -f "$2" ] && hostapd -B "$2" >/dev/null 2>&1
}

patch_hostapd_conf() { # $1=conf $2=ssid $3=pass
  conf=$1; ss=$2; pw=$3
  [ -f "$conf" ] || return 1
  if [ -n "$ss" ]; then
    grep -v '^ssid=' "$conf" > "$conf.tmp"
    echo "ssid=$ss" >> "$conf.tmp"
    cat "$conf.tmp" > "$conf" && rm -f "$conf.tmp"
  fi
  if [ -n "$pw" ]; then
    l=${#pw}
    if [ $l -ge 8 ] && [ $l -le 63 ]; then
      grep -v -E '^(wpa|wpa_passphrase|wpa_key_mgmt|wpa_pairwise|rsn_pairwise)=' "$conf" > "$conf.tmp"
      {
        echo "wpa=2"
        echo "wpa_key_mgmt=WPA-PSK"
        echo "rsn_pairwise=CCMP"
        echo "wpa_passphrase=$pw"
      } >> "$conf.tmp"
      cat "$conf.tmp" > "$conf" && rm -f "$conf.tmp"
    fi
  fi
}

apply_hostapd_if_needed() {
  if [ "$UPLINK_IF" != "wl1" ] && [ -f /var/tmp/2G_hostapd_wl1.conf ]; then
    s1=$(nvram get wl1_ssid 2>/dev/null); p1=$(nvram get wl1_wpa_psk 2>/dev/null)
    patch_hostapd_conf /var/tmp/2G_hostapd_wl1.conf "$s1" "$p1"
    restart_single_hostapd wl1 /var/tmp/2G_hostapd_wl1.conf
  fi
  if [ "$UPLINK_IF" != "wl0" ] && [ -f /var/tmp/5G_hostapd_wl0.conf ]; then
    s0=$(nvram get wl0_ssid 2>/dev/null); p0=$(nvram get wl0_wpa_psk 2>/dev/null)
    patch_hostapd_conf /var/tmp/5G_hostapd_wl0.conf "$s0" "$p0"
    restart_single_hostapd wl0 /var/tmp/5G_hostapd_wl0.conf
  fi
}

band_needs_apply() { # $1=wl0|wl1 $2=conf $3=desired_ssid $4=desired_pass
  cur=$(live_ssid_of "$1")
  [ "$cur" != "$3" ] && return 0
  if [ -n "$4" ]; then
    grep -q '^wpa=2$' "$2" 2>/dev/null || return 0
    grep -q '^wpa_passphrase=' "$2" 2>/dev/null || return 0
    ws=$(wl -i "$1" wsec 2>/dev/null)
    [ "$ws" = "0" ] && return 0
  fi
  return 1
}

save_desired() {
  (
    umask 077
    echo "SSID24=$(nvram get wl1_ssid 2>/dev/null)"
    echo "PASS24=$(nvram get wl1_wpa_psk 2>/dev/null)"
    echo "RADIO24=$(nvram get wl1_radio 2>/dev/null)"
    echo "SSID5=$(nvram get wl0_ssid 2>/dev/null)"
    echo "PASS5=$(nvram get wl0_wpa_psk 2>/dev/null)"
    echo "RADIO5=$(nvram get wl0_radio 2>/dev/null)"
  ) > $VPN/wifi.desired
  chmod 600 $VPN/wifi.desired
}

case "$1" in
  status-json) status_json ;;
  set)
    B="$2"
    apply=$(param "$B" apply)
    [ "$UPLINK_IF" != "wl1" ] && set_band wl1 "$(urldec "$(param "$B" ssid24)")" "$(urldec "$(param "$B" pass24)")" "$(param "$B" radio24)"
    [ "$UPLINK_IF" != "wl0" ] && set_band wl0 "$(urldec "$(param "$B" ssid5)")" "$(urldec "$(param "$B" pass5)")" "$(param "$B" radio5)"
    save_desired
    if [ "$apply" = "1" ]; then
      nvram commit >/dev/null 2>&1
      apply_hostapd_if_needed
      echo "Settings saved and Wi-Fi restarted."
    else
      echo "Settings written to nvram (not applied yet)."
    fi
    ;;
  apply-desired)
    [ -f $VPN/wifi.desired ] || exit 0
    SSID24=$(grep '^SSID24=' $VPN/wifi.desired | cut -d= -f2-)
    PASS24=$(grep '^PASS24=' $VPN/wifi.desired | cut -d= -f2-)
    RADIO24=$(grep '^RADIO24=' $VPN/wifi.desired | cut -d= -f2-)
    SSID5=$(grep '^SSID5=' $VPN/wifi.desired | cut -d= -f2-)
    PASS5=$(grep '^PASS5=' $VPN/wifi.desired | cut -d= -f2-)
    RADIO5=$(grep '^RADIO5=' $VPN/wifi.desired | cut -d= -f2-)
    need=0
    if [ "$UPLINK_IF" != "wl1" ]; then
      if band_needs_apply wl1 /var/tmp/2G_hostapd_wl1.conf "$SSID24" "$PASS24"; then
        set_band wl1 "$SSID24" "$PASS24" "$RADIO24"; need=1
      fi
    fi
    if [ "$UPLINK_IF" != "wl0" ]; then
      if band_needs_apply wl0 /var/tmp/5G_hostapd_wl0.conf "$SSID5" "$PASS5"; then
        set_band wl0 "$SSID5" "$PASS5" "$RADIO5"; need=1
      fi
    fi
    if [ "$need" = "1" ]; then
      nvram commit >/dev/null 2>&1
      apply_hostapd_if_needed
    fi
    ;;
  *) echo "usage: $0 status-json|set BODY|apply-desired" ;;
esac
