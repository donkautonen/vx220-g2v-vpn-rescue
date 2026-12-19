# VX220-G2v VPN Rescue

**Rescuing an ISP-locked TP-Link VX220-G2v from the e-waste pile and turning it into a standalone, wirelessly uplinked Starlink → OpenVPN router.**

Somewhere, an ISP handed out a perfectly capable dual-band router/modem, locked it down with remote management, and eventually left it surplus. This repository is the story of prying one open with a PH1 screwdriver and a flathead, talking to its Broadcom SoC through the serial header with a recycled Arduino Uno, politely evicting the ISP's TR-069 remote management, and giving the box a second career: one radio joins the upstream Wi-Fi (a Starlink router, in our case), the other broadcasts a VPN-protected Wi-Fi network, and a tiny custom web UI on port 80 runs the whole thing.

> **Disclaimer.** This project modifies a device **you own**. Opening the case voids any warranty, serial access can brick a device if done carelessly, and bypassing an ISP lock on equipment you do not own may violate your contract or local law. No TP-Link firmware or proprietary binaries are included here. Use at your own risk.

![Annotated underside of the VX220-G2v PCB showing the J2 UART header and pinout](docs/images/vx220-g2v-j2-uart.jpg)

## Contents

- [What it becomes](#what-it-becomes)
- [Repository layout](#repository-layout)
- [Hardware & Disassembly](#hardware--disassembly)
- [Serial console with an Arduino Uno](#serial-console-with-an-arduino-uno)
- [ISP Hardening & Audit](#isp-hardening--audit)
- [Architecture & Dual-Radio Wireless Uplink](#architecture--dual-radio-wireless-uplink)
- [Build & Installation](#build--installation)
- [Cloning to a Second Unit](#cloning-to-a-second-unit)
- [Configuration files](#configuration-files)
- [Web UI](#web-ui)
- [Troubleshooting](#troubleshooting)
- [Field Notes & Lessons Learned](#field-notes--lessons-learned)
- [License](#license)

## What it becomes

| Stock ISP unit | After the rescue |
| --- | --- |
| Locked to the ISP, remotely managed via TR-069/CWMP | No ISP remote management; hardening re-applied every 60 s |
| Stock web UI, plus remote HTTPS on 443 | Lightweight custom web UI (`vxhttpd`) on port 80, LAN only |
| WAN via DSL / Ethernet | Wireless WAN: one radio in station mode joins the upstream Wi-Fi |
| No VPN client for the LAN | Static OpenVPN 2.6.14 client with kill switch for all LAN/Wi-Fi clients |

## Repository layout

```
.
├── README.md
├── LICENSE                      MIT
├── docs/images/                 annotated PCB photo (J2 UART header)
├── arduino/bridge.ino           Arduino Uno 115200 baud open-drain UART bridge
├── src/                         vxdhcpc.c, vxhttpd.c, vxhelp.c + Makefile (static ARMv7 musl)
├── tools/vxget.c                optional tiny HTTP GET client used for testing
├── build/build-openvpn-armv7.sh static OpenVPN 2.6.14 + OpenSSL 3.0.16 + libcap-ng build
└── router/data/vpn/             files that live in /data/vpn on the router
    ├── boot-hook.sh             started once at boot by /etc/init.d/rcS
    ├── harden.sh                stops/blocks ISP remote-management services
    ├── ssh-ctl.sh               LAN-only maintenance access toggle (default OFF)
    ├── svc-guard.sh             60 s watchdog: hardening, uplink, kill switch, VPN, UI
    ├── start-ui.sh              starts the custom web UI
    ├── uplink-wifi.sh           wireless STA uplink + LAN 192.168.50.1
    ├── wifi-ctl.sh              AP SSID / WPA2 key / radio control
    ├── vpn-ctl.sh               OpenVPN start/stop/status + kill switch
    ├── vpn-up.sh, vpn-down.sh   OpenVPN route-up / down hooks (NAT, MSS, DNS)
    ├── net-status.sh, sec-status.sh   JSON status for the web UI
    ├── *.example                configuration templates (no real credentials)
    ├── profiles/                where your .ovpn profiles go (none included)
    └── www/                     web UI (index.html + cgi-bin/api.cgi)
```

## Hardware & Disassembly

**Tools:** PH1 Phillips screwdriver, a flathead screwdriver (or plastic spudger), a USB-to-serial adapter or the Arduino Uno described below, and three jumper wires.

1. Unplug the power adapter and all cables.
2. Remove the **4 screws on the back cover**.
3. Use the flathead screwdriver to **pop the front plastic cover** off the clips. Work around the edges gently; the clips are plastic and will crack if forced.
4. Remove the **2 screws inside that hold the green PCB**.
5. Lift the PCB out and turn it over. The **J2** 4-pin UART header is near one corner on the underside (see the annotated photo above).

### J2 UART pinout

The header runs at **115200 baud, 8N1, 3.3 V logic**. Pin 1 is marked on the component side by the `J2` silkscreen, a small triangle and a square pad. Viewed from the underside, as in the photo, the row is mirrored, so pin 1 is at the right-hand end.

| J2 pin | Signal | Connect to Arduino Uno |
| --- | --- | --- |
| 1 | TX (router transmits) | **D8** |
| 2 | RX (router receives) | **D9** |
| 3 | GND | **GND** |
| 4 | 3.3 V | **Do not connect** |

> **Warning:** The router uses 3.3 V logic. Never connect J2 pin 4 (3.3 V) to the Arduino, and never connect a 5 V serial adapter's power or 5 V TX line to the router. Power the router only from its own power adapter.

Header pins or soldered wires both work; jumper wires pushed into the through-holes are enough for a console session.

## Serial console with an Arduino Uno

A stock Arduino Uno cannot simply be wired as a 3.3 V USB-serial adapter: its ATmega16U2 USB-serial chip and I/O pins are 5 V. [`arduino/bridge.ino`](arduino/bridge.ino) solves this with a software UART bridge:

- **D8** listens to the router's TX line (3.3 V is read as HIGH by the 5 V input).
- **D9** transmits to the router's RX line in **open-drain** mode: it only pulls the line LOW and releases it to high impedance for HIGH, so the router's own 3.3 V pull-up sets the HIGH level and the pin never drives 5 V into the router.
- Bit timing uses **Timer1 at 16 MHz** with interrupts disabled, for 115200 baud with minimal jitter.
- The USB side talks to the computer at 115200 baud through the Uno's built-in USB serial.

Steps:

1. Open `arduino/bridge.ino` in the Arduino IDE, select **Arduino Uno** and upload it.
2. Wire J2 as in the table above (TX→D8, RX→D9, GND→GND, 3.3 V left open).
3. Open a serial terminal at 115200 8N1 on the Uno's port (for example `screen /dev/cu.usbmodemXXXX 115200` on macOS or `screen /dev/ttyACM0 115200` on Linux).
4. Power on the router. You should see the boot log, and eventually a shell prompt (`~ #`) on this firmware. Press Enter if the prompt does not appear.

The serial console is the way in: it gives a root shell without needing the ISP's admin password.

## ISP Hardening & Audit

With a root shell, the running services and listening ports were audited (`ps`, `netstat -tln`). The ISP firmware was found running a collection of services that a standalone home router does not need, several of them intended for remote management by the provider:

| Service | Purpose | Action |
| --- | --- | --- |
| `cwmp` | TR-069/CWMP client, lets the ISP's ACS configure and manage the router remotely (TCP **7547**) | stopped; TCP 7547 dropped on non-LAN interfaces |
| remote HTTPS | Provider remote management over HTTPS (TCP **443**) | TCP 443 dropped on non-LAN interfaces |
| `tr143d` | TR-143 remote diagnostics | stopped |
| `snmpd` | SNMP agent (UDP 161) | stopped; UDP 161 dropped on non-LAN interfaces |
| `upnpd` | UPnP IGD (automatic port mapping) | stopped |
| `minidlnad` | DLNA media server | stopped |
| `smbd`, `nmbd` | Samba file sharing | stopped |
| `dyndns`, `noipdns` | Dynamic DNS clients | stopped |
| `diagTool` | Vendor diagnostics helper | stopped |
| stock `httpd` | Stock web UI on port 80 | stopped when the custom UI takes port 80 |

`harden.sh` does this work and is re-run every 60 seconds by `svc-guard.sh`, because the firmware's `cos` manager may restart some daemons. It deliberately does **not** touch `cos`, `hostapd`, `dnsmasq`, `dhcpd`, DNS proxying or NAT, so Wi-Fi, LAN and routing keep working.

Hardening is enabled by the presence of `/data/vpn/harden_enabled` and can be toggled from the **Security & System** tab of the web UI, which also shows the live state of each service.

### Hardware reset button

Holding the reset button restores the factory/ISP **configuration** (the bootloader prints `Button Press -- Hold for 5s to do restore to default`; hold it for around 10 seconds to be safe). A configuration reset restores settings such as the stock Wi-Fi names and passwords and the ISP defaults, but it does not reflash the root filesystem. Consequences:

- The boot hook line added to `/etc/init.d/rcS` lives in the root filesystem and is expected to survive a configuration reset, so `/data/vpn/boot-hook.sh` still runs.
- `/data` is a separate JFFS2 partition. Files under `/data/vpn` (scripts, binaries, profiles) are not part of the stock configuration, but a reset may change Wi-Fi settings in NVRAM, which `wifi.desired` then re-applies.
- After any reset, check over serial that `/data/vpn` is intact and that the custom UI answers on port 80. If you reflashed the stock firmware image, the `rcS` hook must be added again.

This behaviour was reasoned from the firmware and boot logs; if you test a reset on your unit, please report what survived.

## Architecture & Dual-Radio Wireless Uplink

```
              upstream Wi-Fi                       VX220-G2v                          clients
  Starlink router  ))))))   radio A (STA, wpa_supplicant + vxdhcpc)   radio B (AP, hostapd)   (())))))  phones, laptops
   192.168.1.1              e.g. wl0 = 5 GHz or wl1 = 2.4 GHz          the other radio, bridged to br0   192.168.50.100-200
                                          │                                        │
                                          └──────────  OpenVPN 2.6.14 tun0  ───────┘
                                                       NAT + kill switch (iptables)
```

- **Wireless uplink.** The radio named in `/data/vpn/uplink_if` (`wl0` = 5 GHz or `wl1` = 2.4 GHz; default `wl1`, see Field Notes) is removed from the LAN bridge and switched to station mode. `wpa_supplicant` joins the upstream network defined in `/data/vpn/uplink.conf`. Choose the band on which the upstream network is strongest.
- **DHCP client.** BusyBox on this firmware has no `printf`/`dd`, and the firewall rules get in the way of ordinary clients, so [`vxdhcpc`](src/vxdhcpc.c) is a minimal DHCPv4 client that uses `AF_PACKET` sockets and prints shell variables (`IP=`, `MASK=`, `GW=`, `DNS=`, `LEASE=`). After the lease, the clock is synced with NTP so TLS certificate checks in OpenVPN succeed.
- **Access point / LAN.** The other radio keeps beaconing as the access point (bridged into `br0`). The LAN is moved to **192.168.50.1/24**, and the DHCP server hands out 192.168.50.100–200. Using a different subnet from the upstream router (often 192.168.1.0/24) avoids routing conflicts.
- **OpenVPN 2.6.14.** A static ARMv7 build with OpenSSL 3.0.16 and the compression stub. The compressed binary is stored as `/data/vpn/openvpn.tar.gz` and unpacked to RAM (`/tmp/vpn`) to reduce flash writes. Profiles live in `/data/vpn/profiles/`.
- **Kill switch.** When enabled, the `VX_KILLSWITCH` iptables chain in `FORWARD` drops LAN traffic that is not going into the tunnel, so clients lose internet rather than leaking if the VPN drops.
- **DNS.** When the tunnel is up, DNS servers pushed by the VPN replace the uplink DNS; when it goes down, the uplink DNS is restored so OpenVPN can resolve the server again.
- **Web UI.** [`vxhttpd`](src/vxhttpd.c) is a tiny static HTTP server with CGI support. It serves `www/index.html` and runs `www/cgi-bin/api.cgi`, a BusyBox `ash` CGI that calls the shell scripts. [`vxhelp`](src/vxhelp.c) supplies `echo -e`, byte-exact body reads, URL decoding and JSON escaping that this BusyBox lacks.
- **Persistence.** One line appended to `/etc/init.d/rcS` starts `/data/vpn/boot-hook.sh` at boot. The boot hook waits for `cos` to finish starting LAN/Wi-Fi, then applies hardening, starts the UI, re-applies the desired Wi-Fi settings, brings up the uplink and VPN, and starts `svc-guard.sh`.

## Build & Installation

### 1. Cross toolchain

```sh
wget https://musl.cc/arm-linux-musleabi-cross.tgz
tar -xzf arm-linux-musleabi-cross.tgz
export PATH="$PWD/arm-linux-musleabi-cross/bin:$PATH"
```

### 2. Helper tools

```sh
cd src
make            # builds vxdhcpc, vxhttpd, vxhelp (static ARM)
file vxhttpd    # ELF 32-bit LSB executable, ARM, statically linked
```

### 3. OpenVPN

```sh
cd build
./build-openvpn-armv7.sh    # downloads and builds OpenSSL 3.0.16, libcap-ng 0.8.5, OpenVPN 2.6.14
# produces build/out/openvpn and build/out/openvpn.tar.gz
```

### 4. Assemble the deployment bundle

On your computer:

```sh
mkdir -p bundle/data
cp -r router/data/vpn bundle/data/
cp src/vxdhcpc src/vxhttpd src/vxhelp bundle/data/vpn/
cp build/out/openvpn.tar.gz bundle/data/vpn/
cd bundle && tar -czf ../vx220-bundle.tar.gz data && cd ..
```

Add your own `.ovpn` profiles to `bundle/data/vpn/profiles/` if you want, or upload them later from the web UI.

### 5. Copy the bundle to the router

From the serial root shell. The router has a BusyBox `tftp` client; run a TFTP server on your computer (for example `tftpd-hpa`, or macOS `tftp` in server mode) serving `vx220-bundle.tar.gz`, and connect the computer to a LAN port of the router. Replace the address with your computer's LAN IP:

```sh
tftp -g -r vx220-bundle.tar.gz -l /tmp/vx220-bundle.tar.gz 192.168.1.100
tar -xzf /tmp/vx220-bundle.tar.gz -C /
rm -f /tmp/vx220-bundle.tar.gz
chmod 755 /data/vpn/*.sh /data/vpn/vxhttpd /data/vpn/vxhelp /data/vpn/vxdhcpc /data/vpn/www/cgi-bin/api.cgi
ls -la /data/vpn
```

If TFTP is not convenient, small files can also be transferred over serial, but that is slow and error-prone for the OpenVPN archive.

### 6. Initial configuration

```sh
cd /data/vpn
echo 80 > ui_port            # custom UI on port 80 (replaces stock httpd)
touch harden_enabled         # enable ISP service blocking
echo 1 > killswitch          # enable the VPN kill switch
echo 0 > enabled             # VPN stays off until configured
echo wl1 > uplink_if         # radio used as uplink: wl1 (2.4 GHz, recommended) or wl0 (5 GHz)
echo wifi > uplink_mode      # wifi (STA on uplink_if) or eth4 (wired WAN port)
echo 192.168.50.1 > lan_ip
```

Create the uplink configuration (or do it later from the web UI):

```sh
cat > /data/vpn/uplink.conf <<'EOF'
ctrl_interface=/var/run/wpa_supplicant
country=AU
network={
    ssid="YOUR_UPSTREAM_SSID"
    psk="YOUR_UPSTREAM_PASSWORD"
    key_mgmt=WPA-PSK
}
EOF
chmod 600 /data/vpn/uplink.conf
```

Optional: protect the web UI with HTTP Basic authentication by writing one line `user:password` to `/data/vpn/web.pass` (chmod 600). The UI is only reachable from the LAN.

### 7. Make it start at boot

The root filesystem is UBIFS and mounted read-only, so remount it explicitly:

```sh
mount -t ubifs -o remount,rw ubi:rootfs_ubifs /
[ -f /data/vpn/rcS.orig ] || cp -p /etc/init.d/rcS /data/vpn/rcS.orig
grep -q '/data/vpn/boot-hook.sh' /etc/init.d/rcS || echo '[ -x /data/vpn/boot-hook.sh ] && /data/vpn/boot-hook.sh &' >> /etc/init.d/rcS
sh -n /etc/init.d/rcS && tail -n 3 /etc/init.d/rcS
```

> If the shell prompt shows a continuation prompt (`> `) instead of `~ #`, a quote was left open. Press **Ctrl-C** and retype the command. A broken `/etc/init.d/rcS` prevents a normal boot, so always run `sh -n /etc/init.d/rcS` before rebooting. To undo, restore the backup: `cp /data/vpn/rcS.orig /etc/init.d/rcS`.

```sh
sync 2>/dev/null; fsync /etc/init.d/rcS 2>/dev/null
mount -t ubifs -o remount,ro ubi:rootfs_ubifs /
reboot
```

### 8. First run

After the reboot (give it a couple of minutes), connect a computer to a LAN port or to the router's Wi-Fi and open **http://192.168.50.1/**.

1. **Wi-Fi tab:** check the upstream connection, and set the names and WPA2 passwords of your VPN Wi-Fi network.
2. **VPN tab:** upload your `.ovpn` profiles, save the VPN service credentials, choose a profile, enable the kill switch and start the VPN.
3. **Security & System tab:** confirm that the ISP services are stopped.

## Cloning to a Second Unit

Once one unit works, the whole setup can be copied to another identical VX220-G2v as a single tarball. Do this over the serial console of the second unit, the same way as the first installation.

### 1. Pack the working unit

On the working unit (serial root shell):

```sh
cd / && tar -czf /tmp/vx220-clone.tar.gz data/vpn
ls -l /tmp/vx220-clone.tar.gz
```

Copy `/tmp/vx220-clone.tar.gz` to your computer with TFTP in the other direction, for example by running a TFTP server that accepts writes, or rebuild the bundle from this repository plus your own configuration. Then remove the temporary file: `rm -f /tmp/vx220-clone.tar.gz`.

> **Warning:** the clone tarball contains your VPN credentials, `.ovpn` profiles, the upstream Wi-Fi password and the Wi-Fi keys in `wifi.desired`. Keep it private, never commit or share it, and delete copies you no longer need.

### 2. Avoid SSID collisions

Two identical routers fresh from the same ISP often have the same factory Wi-Fi name, and that name may also be the name of your upstream network. If the second unit boots with the same SSID as the upstream router, clients (and the unit's own uplink) can roam to the wrong box. Give the second unit its own AP name:

- Before or right after extracting the clone, set a unique name in NVRAM and commit it, so the stock configuration does not bring back the factory SSID on the next boot:

  ```sh
  nvram set wl0_ssid="MyVPNNetwork2"
  nvram set wl1_ssid="MyVPNNetwork2"
  nvram commit
  ```

- Edit `/data/vpn/wifi.desired` on the second unit so `SSID24=` and `SSID5=` use the new name (keep the `PASS24`/`PASS5` lines unless you want new keys), and keep the file private: `chmod 600 /data/vpn/wifi.desired`. `boot-hook.sh` and `svc-guard.sh` re-apply this file, so it wins over the stock settings after boot.
- The upstream SSID in `/data/vpn/uplink.conf` must stay the name of the upstream network, not the new AP name.
- If the clone tarball does not contain `wifi.desired`, create it from [`router/data/vpn/wifi.desired.example`](router/data/vpn/wifi.desired.example).

### 3. Deploy over TFTP

Connect your computer to a LAN port of the second unit and serve the tarball from a TFTP server. From the serial root shell:

```sh
tftp -g -r vx220-clone.tar.gz -l /tmp/vx220-clone.tar.gz 192.168.1.100
tar -tzf /tmp/vx220-clone.tar.gz | head -n 5
tar -xzf /tmp/vx220-clone.tar.gz -C /
rm -f /tmp/vx220-clone.tar.gz
chmod 755 /data/vpn/*.sh /data/vpn/vxhttpd /data/vpn/vxhelp /data/vpn/vxdhcpc /data/vpn/www/cgi-bin/api.cgi
chmod 600 /data/vpn/auth.txt /data/vpn/uplink.conf /data/vpn/profiles/*.ovpn
touch /data/vpn/harden_enabled
ls -la /data/vpn; ls /data/vpn/profiles | grep -c '\.ovpn$'; df /data
```

Keep each serial command short (well under 120 characters); long lines can lose characters on a software UART bridge.

### 4. Install the boot hook

The tarball only fills `/data/vpn`; the second unit's root filesystem still needs the hook:

```sh
mount -t ubifs -o remount,rw ubi:rootfs_ubifs /
[ -f /data/vpn/rcS.orig ] || cp -p /etc/init.d/rcS /data/vpn/rcS.orig
grep -q '/data/vpn/boot-hook.sh' /etc/init.d/rcS || echo '[ -x /data/vpn/boot-hook.sh ] && /data/vpn/boot-hook.sh &' >> /etc/init.d/rcS
sh -n /etc/init.d/rcS && tail -n 3 /etc/init.d/rcS
sync 2>/dev/null
mount -t ubifs -o remount,ro ubi:rootfs_ubifs /
reboot
```

### 5. Verify after reboot

Wait two to three minutes, then check over serial and from a computer:

```sh
wl -i wl0 status | head -n 3; wl -i wl1 status | head -n 3
wpa_cli -i wl1 status | grep -E 'wpa_state|ssid'
ifconfig br0 | grep 'inet addr'; ifconfig tun0 | grep 'inet addr'
ping -c 3 1.1.1.1
ls /data/vpn/profiles | grep -c '\.ovpn$'
ps | grep -E 'vxhttpd|openvpn|cwmp|tr143d|snmpd' | grep -v grep
```

- The AP radio shows the new, unique SSID, and a Wi-Fi scan from a computer lists it.
- The uplink radio is associated with the upstream network and has an address from it.
- `br0` is `192.168.50.1`, `http://192.168.50.1/` answers, and the VPN is connected with no packet loss.
- ISP remote-management services (`cwmp`, `tr143d`, `snmpd`, the stock `httpd`) are not running.

## Configuration files

All live in `/data/vpn` on the router. Templates are in [`router/data/vpn/`](router/data/vpn/).

| File | Meaning |
| --- | --- |
| `uplink.conf` | `wpa_supplicant` config for the upstream Wi-Fi ([example](router/data/vpn/uplink.conf.example)) |
| `uplink_if` | Radio used as uplink: `wl1` (2.4 GHz, default) or `wl0` (5 GHz) |
| `uplink_mode` | `wifi` (default, STA uplink on `uplink_if`) or `eth4` (wired Ethernet WAN) |
| `ssh_enabled` | Maintenance access state; reset to `0` on every boot by `boot-hook.sh` |
| `uplink_country` | Country code written into `uplink.conf` by the web UI (default `AU`) |
| `lan_ip` | LAN address (default `192.168.50.1`) |
| `wifi.desired` | AP SSIDs, WPA2 keys and radio states re-applied at boot ([example](router/data/vpn/wifi.desired.example)) |
| `auth.txt` | VPN username and password, two lines ([example](router/data/vpn/auth.txt.example)) |
| `profiles/*.ovpn` | OpenVPN client profiles |
| `profile` | File name of the selected profile |
| `enabled` | `1` = VPN should run |
| `killswitch` | `1` = kill switch enabled |
| `harden_enabled` | Present = ISP service blocking enabled |
| `ui_port` | Web UI port (`80` also stops the stock `httpd`) |
| `web.pass` | Optional `user:password` for HTTP Basic auth |

Never commit real credentials, profiles or keys; `.gitignore` excludes them.

## Web UI

- **VPN:** status, start/stop, profile selection with search and optional favourites, profile upload/delete, service credentials, kill switch, OpenVPN log.
- **Wi-Fi:** upstream network status and change, 2.4 GHz and 5 GHz AP settings (the uplink radio is shown but not overwritten).
- **Network & DHCP:** LAN/WAN addresses, gateway, connected devices.
- **Security & System:** hardening toggle, service states, uptime, memory, free `/data` space, reboot.

### Uplink mode selector

The **Wi-Fi** tab has an *Uplink mode* selector:

- **Wi-Fi (wl1)** (default, `uplink_mode=wifi`): the STA radio joins the upstream network from `uplink.conf`.
- **Wired WAN (eth4)** (`uplink_mode=eth4`): `wpa_supplicant` is stopped, `eth4` is removed from `br0`, and DHCP runs on the WAN port. Switching back to Wi-Fi re-bridges `eth4` and restarts the STA.

The choice is stored in `/data/vpn/uplink_mode` (and mirrored as a `# UPLINK_MODE=` comment in `uplink.conf`). NAT, the kill switch and OpenVPN are re-applied automatically after a switch.

### LAN-only maintenance access

The **Security** tab has a *Maintenance access (LAN only)* toggle, handled by `ssh-ctl.sh`:

- **Off by default** and forced off on every boot (`boot-hook.sh` writes `ssh_enabled=0`).
- When enabled it starts `utelnetd -i br0 -p 2323 -l /bin/login` (reachable at `192.168.50.1:2323`) and inserts iptables rules that ACCEPT port 2323 only on `-i br0` and DROP it on every other interface.
- While enabled, the `maint_upload` API action accepts updated `*.sh`, `api.cgi` or `index.html` files (plain file names only). It refuses uploads while maintenance access is off.

Turn the toggle off again when finished.

## Troubleshooting

| Symptom | Things to check |
| --- | --- |
| No serial output | TX/RX swapped (J2 pin 1 TX goes to D8), GND missing, wrong baud (115200), bridge sketch not uploaded |
| Garbled serial output | Loose jumper wires; keep wires short; make sure nothing drives 5 V into the router |
| Custom UI not reachable | `ps \| grep vxhttpd`, `cat /data/vpn/ui_port`, `/tmp/vpn/httpd.log` |
| Uplink not connecting | `/tmp/vpn/uplink.log`, `/tmp/vpn/wpa.log`, `wpa_cli -i wl0 status` (or `wl1`) |
| AP not beaconing | `wl -i wl1 bss`; `uplink-wifi.sh` removes `country_code` from the AP hostapd config because the STA uplink resets the regulatory domain |
| VPN stuck connecting | `/tmp/vpn/openvpn.log`; clock not synced (NTP); wrong credentials; profile requires compression |
| Nothing starts after reboot | Check `tail -n 3 /etc/init.d/rcS` over serial and restore `/data/vpn/rcS.orig` if needed |

## Field Notes & Lessons Learned

Practical discoveries from building a second unit.

### 2025 ISP OTA lock & CFE dual-image rollback

Newer ISP OTA updates (2025) install a SquashFS image into the second image slot (`mtd5`, `image_update`) and lock the serial console with a password. The Broadcom CFE bootloader (`1.0.38`) is unaffected:

1. Power on with the UART attached and press lowercase **`t`** during the 1-second prompt `*** Press 't' to stop auto run ***`. No password is required.
2. From CFE, boot the original 2022 image (writable UBIFS slot).
3. Back up and then clear the incompatible 2025 `misc_rw` configuration.
4. Erase **only** `mtd5` (`image_update`). The 2022 UBIFS firmware then boots by itself on every cold power-on.

Always back up the flash partitions before erasing anything, and never touch the bootloader or the active image slot.

### Radio role swap (5 GHz AP / 2.4 GHz STA)

Running the client access point on 5 GHz (`wl0`) and the upstream Wi-Fi station on 2.4 GHz (`wl1`) avoids single-radio contention and gives much cleaner throughput. This is now the default (`uplink_if=wl1`).

### Realistic OpenVPN throughput ceiling

Expect about **20 Mbps** through OpenVPN on the BCM63177 (ARM Cortex-A7, no hardware AES acceleration), even if the raw uplink is faster. That is plenty for HD/4K streaming.

### Never solder twice

Keep the default-OFF, LAN-only maintenance toggle in the web UI. It lets you iterate on scripts over LAN/Wi-Fi without ever opening the case or reconnecting serial wires again.


- **Stock `hostapd.conf` can come back with `wpa=0`.** After a `misc_rw` reset the firmware regenerated `/var/tmp/*_hostapd_*.conf` with `wpa=0` and no passphrase line, so merely substituting `wpa_passphrase=` left the AP open. `wifi-ctl.sh` now always writes `wpa=2`, `wpa_key_mgmt=WPA-PSK`, `rsn_pairwise=CCMP` and `wpa_passphrase=...`, and `apply-desired` re-applies when the live SSID differs or the file lacks `^wpa=2$`.
- **The router's BusyBox is stripped.** It has no `mv` (nor `awk`, `wc`, `md5sum`). All scripts replace files with `cat tmp > dst && rm -f tmp`; avoid these applets in new code.

- **Wired WAN (`eth4`) got a DHCP lease but no DNS/NTP.** The stock firmware installs the bridge-filter rule `ebtables -A INPUT -i eth4+ -j DROP`, which drops frames arriving on the WAN port. `vxdhcpc` still succeeds because its `AF_PACKET` socket sees frames before that filter, so `eth4` shows an address and answers ARP, but unicast replies to the router (DNS on UDP/53, NTP on UDP/123) can be discarded. The symptom is an OpenVPN log full of `RESOLVE: Cannot resolve host address` and a clock stuck at 2016-01-01. In `eth4` mode `uplink-wifi.sh` now removes that drop (and re-checks every watchdog cycle), adds explicit `INPUT` accepts on `eth4` for `RELATED,ESTABLISHED`, DNS replies and NTP replies, and restores `/var/tmp/resolv.conf` from `/tmp/vpn/resolv.uplink` if it disappears. Switching back to the Wi-Fi uplink puts the stock `eth4` drop back, because `eth4` is then returned to `br0`.

## License

The original code in this repository is released under the [MIT License](LICENSE), copyright (c) 2026 Don Kautonen.

OpenVPN (GPLv2), OpenSSL (Apache 2.0) and libcap-ng (LGPLv2.1+) are downloaded and built from their own sources and keep their own licenses. TP-Link and Starlink are trademarks of their respective owners; this project is not affiliated with or endorsed by either.
