# OpenVPN profiles

Put your provider's `.ovpn` client profiles in this directory on the router
(`/data/vpn/profiles/`). No profiles are included in this repository because
provider profiles usually embed certificates, keys or account-specific data.

* Upload profiles from the web UI (VPN tab -> *Upload .ovpn profile*), or copy
  them over the serial console / TFTP.
* Select the active profile in the web UI, or write its file name to
  `/data/vpn/profile`.
* `comp-lzo` / `compress` lines are commented out on upload, and OpenVPN is
  started with `--allow-compression yes`; the shipped build uses the
  compression stub (`--enable-comp-stub`).
* Store the service username/password in `/data/vpn/auth.txt`
  (see `../auth.txt.example`).
