#!/bin/sh
# sec-status.sh - status of ISP/remote services (JSON)
VPN=/data/vpn
H=$VPN/vxhelp
st() { pidof "$1" >/dev/null 2>&1 && echo running || echo stopped; }
listen() { netstat -tln 2>/dev/null | grep -q ":$1 " && echo true || echo false; }
h=false; [ -f $VPN/harden_enabled ] && h=true
$H echo -n "{\"harden_enabled\":$h,\"services\":{"
$H echo -n "\"cwmp\":\"$(st cwmp)\",\"tr143d\":\"$(st tr143d)\",\"upnpd\":\"$(st upnpd)\",\"minidlnad\":\"$(st minidlnad)\",\"smbd\":\"$(st smbd)\",\"nmbd\":\"$(st nmbd)\",\"snmpd\":\"$(st snmpd)\",\"dyndns\":\"$(st dyndns)\",\"noipdns\":\"$(st noipdns)\",\"httpd\":\"$(st httpd)\",\"telnetd\":\"$(st telnetd)\""
$H echo -n "},\"ports\":{\"tr069_7547\":$(listen 7547),\"https_443\":$(listen 443),\"http_80\":$(listen 80),\"dlna_8200\":$(listen 8200),\"smb_445\":$(listen 445),\"upnp_1900\":$(listen 1900)},"
$H echo -n "\"uptime\":\"$(cut -d' ' -f1 /proc/uptime)\",\"load\":\"$(cut -d' ' -f1-3 /proc/loadavg)\","
$H echo -n "\"mem_total_kb\":$(grep MemTotal /proc/meminfo | tr -dc '0-9'),\"mem_avail_kb\":$(grep MemAvailable /proc/meminfo | tr -dc '0-9'),"
$H echo -n "\"data_free_kb\":$(df /data | tail -n 1 | tr -s ' ' | cut -d' ' -f4)}"
