# Static ARMv7 (musl) builds of the small helper tools.
#
#   make                 cross-compile with arm-linux-musleabi-gcc
#   make CROSS=...       use a different cross toolchain prefix
#   make CROSS= CC=gcc    native build with the host gcc (for testing only)
#
# The musl.cc "arm-linux-musleabi" cross toolchain produces fully static
# binaries that run on the VX220-G2v firmware (BusyBox 1.23 userland).

CROSS   ?= arm-linux-musleabi-
CC       = $(CROSS)gcc
STRIP    = $(CROSS)strip
CFLAGS  ?= -Os -Wall -static -D_GNU_SOURCE
LDFLAGS ?= -static -no-pie

BINS = vxdhcpc vxhttpd vxhelp

.PHONY: all clean
all: $(BINS)

vxdhcpc: vxdhcpc.c
	$(CC) $(CFLAGS) -o $@ $< $(LDFLAGS)
	-$(STRIP) $@

vxhttpd: vxhttpd.c
	$(CC) $(CFLAGS) -o $@ $< $(LDFLAGS)
	-$(STRIP) $@

vxhelp: vxhelp.c
	$(CC) $(CFLAGS) -o $@ $< $(LDFLAGS)
	-$(STRIP) $@

clean:
	rm -f $(BINS)
