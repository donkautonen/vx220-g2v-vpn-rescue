#!/bin/sh
# build-openvpn-armv7.sh - cross-compile a static ARMv7 OpenVPN 2.6.14 for the
# TP-Link VX220-G2v (musl libc, no shared libraries on the device).
#
# Builds, in order:
#   1. OpenSSL 3.0.16   (static, linux-armv4)
#   2. libcap-ng 0.8.5  (static)
#   3. OpenVPN 2.6.14   (static, --enable-comp-stub so provider profiles that
#                       still carry "comp-lzo"/"compress" directives connect)
#
# Requirements (Debian/Ubuntu): build-essential perl make wget tar xz-utils
#   and the musl.cc "arm-linux-musleabi" cross toolchain in PATH, e.g.
#   wget https://musl.cc/arm-linux-musleabi-cross.tgz && tar -xzf arm-linux-musleabi-cross.tgz
#   export PATH="$PWD/arm-linux-musleabi-cross/bin:$PATH"
#
# Output: build/out/openvpn (static ARM ELF) and build/out/openvpn.tar.gz
# (the archive that vpn-ctl.sh unpacks into RAM on the router).

set -eu

OPENSSL_VER=3.0.16
CAPNG_VER=0.8.5
OPENVPN_VER=2.6.14
CROSS=${CROSS:-arm-linux-musleabi-}
JOBS=${JOBS:-$(nproc 2>/dev/null || echo 2)}

HERE=$(cd "$(dirname "$0")" && pwd)
DL=$HERE/downloads
SRC=$HERE/src
PREFIX=$HERE/prefix-armv7
OUT=$HERE/out

command -v "${CROSS}gcc" >/dev/null 2>&1 || {
  echo "error: ${CROSS}gcc not found in PATH (see header of this script)" >&2
  exit 1
}

mkdir -p "$DL" "$SRC" "$PREFIX" "$OUT"

fetch() { # url file
  [ -f "$DL/$2" ] || wget -O "$DL/$2" "$1"
}

echo "==> Downloading sources"
fetch "https://www.openssl.org/source/openssl-$OPENSSL_VER.tar.gz" "openssl-$OPENSSL_VER.tar.gz"
fetch "https://github.com/stevegrubb/libcap-ng/archive/refs/tags/v$CAPNG_VER.tar.gz" "libcap-ng-$CAPNG_VER.tar.gz"
fetch "https://swupdate.openvpn.org/community/releases/openvpn-$OPENVPN_VER.tar.gz" "openvpn-$OPENVPN_VER.tar.gz"

echo "==> OpenSSL $OPENSSL_VER"
rm -rf "$SRC/openssl-$OPENSSL_VER"
tar -xzf "$DL/openssl-$OPENSSL_VER.tar.gz" -C "$SRC"
cd "$SRC/openssl-$OPENSSL_VER"
./Configure linux-armv4 -static --prefix="$PREFIX" no-shared no-tests no-engine no-dso no-async no-comp \
  --cross-compile-prefix="$CROSS"
make -j"$JOBS" build_libs
make install_dev

echo "==> libcap-ng $CAPNG_VER"
rm -rf "$SRC/libcap-ng-$CAPNG_VER"
tar -xzf "$DL/libcap-ng-$CAPNG_VER.tar.gz" -C "$SRC"
cd "$SRC/libcap-ng-$CAPNG_VER"
[ -x ./configure ] || ./autogen.sh
./configure --host=arm-linux-musleabi --prefix="$PREFIX" --enable-static --disable-shared \
  --without-python --without-python3
make -j"$JOBS"
make install

echo "==> OpenVPN $OPENVPN_VER"
rm -rf "$SRC/openvpn-$OPENVPN_VER"
tar -xzf "$DL/openvpn-$OPENVPN_VER.tar.gz" -C "$SRC"
cd "$SRC/openvpn-$OPENVPN_VER"
./configure --host=arm-linux-musleabi \
  --disable-lzo --disable-lz4 --enable-comp-stub \
  --disable-plugins --disable-dco --disable-debug \
  OPENSSL_CFLAGS="-I$PREFIX/include" \
  OPENSSL_LIBS="-L$PREFIX/lib -lssl -lcrypto" \
  LIBCAPNG_CFLAGS="-I$PREFIX/include" \
  LIBCAPNG_LIBS="-L$PREFIX/lib -lcap-ng" \
  CFLAGS="-Os -static" \
  LDFLAGS="-static -L$PREFIX/lib"
make -j"$JOBS"
"${CROSS}strip" src/openvpn/openvpn

cp src/openvpn/openvpn "$OUT/openvpn"
chmod 755 "$OUT/openvpn"
tar -czf "$OUT/openvpn.tar.gz" -C "$OUT" openvpn

echo
echo "==> Done"
file "$OUT/openvpn" 2>/dev/null || true
ls -l "$OUT/openvpn" "$OUT/openvpn.tar.gz"
echo "Copy $OUT/openvpn.tar.gz to /data/vpn/openvpn.tar.gz on the router."
