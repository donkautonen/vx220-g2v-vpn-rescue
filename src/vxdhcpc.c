/* vxdhcpc.c - minimal standalone RFC 2131 DHCPv4 client for ARMv7 Linux
 * Uses AF_PACKET SOCK_DGRAM so it works with 0.0.0.0 and bypasses iptables INPUT.
 * Usage: vxdhcpc <ifname> [timeout_sec]
 * Prints shell-safe IP=..., MASK=..., GW=..., DNS="...", LEASE=... on stdout.
 */
#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
#include <string.h>
#include <unistd.h>
#include <errno.h>
#include <time.h>
#include <sys/socket.h>
#include <sys/ioctl.h>
#include <sys/select.h>
#include <net/if.h>
#include <netinet/in.h>
#include <netinet/ip.h>
#include <netinet/udp.h>
#include <arpa/inet.h>
#include <linux/if_packet.h>
#include <linux/if_ether.h>

#define DHCP_CLIENT_PORT 68
#define DHCP_SERVER_PORT 67
#define DHCP_MAGIC 0x63825363U

struct dhcp_pkt {
    uint8_t op, htype, hlen, hops;
    uint32_t xid;
    uint16_t secs, flags;
    uint32_t ciaddr, yiaddr, siaddr, giaddr;
    uint8_t chaddr[16];
    uint8_t sname[64];
    uint8_t file[128];
    uint32_t magic;
    uint8_t options[308];
} __attribute__((packed));

struct ip_udp_dhcp {
    struct iphdr ip;
    struct udphdr udp;
    struct dhcp_pkt dhcp;
} __attribute__((packed));

static uint16_t csum16(const void *buf, size_t len) {
    const uint16_t *p = (const uint16_t *)buf;
    uint32_t sum = 0;
    while (len > 1) { sum += *p++; len -= 2; }
    if (len == 1) sum += *(const uint8_t *)p;
    while (sum >> 16) sum = (sum & 0xffff) + (sum >> 16);
    return (uint16_t)(~sum);
}

static uint16_t udp_csum(const struct iphdr *ip, const struct udphdr *udp, const void *payload, size_t plen) {
    uint32_t sum = 0;
    sum += (ip->saddr >> 16) & 0xffff; sum += ip->saddr & 0xffff;
    sum += (ip->daddr >> 16) & 0xffff; sum += ip->daddr & 0xffff;
    sum += htons(IPPROTO_UDP);
    sum += udp->len;
    const uint16_t *p = (const uint16_t *)udp;
    for (int i = 0; i < 4; i++) sum += p[i];
    p = (const uint16_t *)payload;
    size_t l = plen;
    while (l > 1) { sum += *p++; l -= 2; }
    if (l == 1) sum += *(const uint8_t *)p;
    while (sum >> 16) sum = (sum & 0xffff) + (sum >> 16);
    uint16_t res = (uint16_t)(~sum);
    return res ? res : 0xffff;
}

static int send_dhcp(int fd, int ifindex, const uint8_t mac[6], uint32_t xid,
                     uint8_t msgtype, uint32_t req_ip, uint32_t srv_id) {
    struct ip_udp_dhcp pkt;
    memset(&pkt, 0, sizeof(pkt));

    pkt.dhcp.op = 1; /* BOOTREQUEST */
    pkt.dhcp.htype = 1; /* Ethernet */
    pkt.dhcp.hlen = 6;
    pkt.dhcp.xid = htonl(xid);
    pkt.dhcp.flags = htons(0x8000); /* Broadcast reply */
    memcpy(pkt.dhcp.chaddr, mac, 6);
    pkt.dhcp.magic = htonl(DHCP_MAGIC);

    uint8_t *o = pkt.dhcp.options;
    *o++ = 53; *o++ = 1; *o++ = msgtype;
    if (msgtype == 3 && req_ip) {
        *o++ = 50; *o++ = 4; memcpy(o, &req_ip, 4); o += 4;
    }
    if (msgtype == 3 && srv_id) {
        *o++ = 54; *o++ = 4; memcpy(o, &srv_id, 4); o += 4;
    }
    /* Parameter request list: subnet(1), router(3), dns(6), lease(51) */
    *o++ = 55; *o++ = 4; *o++ = 1; *o++ = 3; *o++ = 6; *o++ = 51;
    *o++ = 255;

    size_t dhcp_len = sizeof(pkt.dhcp);
    pkt.udp.source = htons(DHCP_CLIENT_PORT);
    pkt.udp.dest = htons(DHCP_SERVER_PORT);
    pkt.udp.len = htons((uint16_t)(sizeof(pkt.udp) + dhcp_len));
    pkt.udp.check = 0;

    pkt.ip.ihl = 5;
    pkt.ip.version = 4;
    pkt.ip.tot_len = htons((uint16_t)(sizeof(pkt.ip) + sizeof(pkt.udp) + dhcp_len));
    pkt.ip.id = htons((uint16_t)(xid & 0xffff));
    pkt.ip.ttl = 64;
    pkt.ip.protocol = IPPROTO_UDP;
    pkt.ip.saddr = 0;
    pkt.ip.daddr = 0xffffffffU;
    pkt.ip.check = csum16(&pkt.ip, sizeof(pkt.ip));
    pkt.udp.check = udp_csum(&pkt.ip, &pkt.udp, &pkt.dhcp, dhcp_len);

    struct sockaddr_ll sll;
    memset(&sll, 0, sizeof(sll));
    sll.sll_family = AF_PACKET;
    sll.sll_protocol = htons(ETH_P_IP);
    sll.sll_ifindex = ifindex;
    sll.sll_halen = 6;
    memset(sll.sll_addr, 0xff, 6);

    ssize_t n = sendto(fd, &pkt, sizeof(pkt), 0, (struct sockaddr *)&sll, sizeof(sll));
    return (n == (ssize_t)sizeof(pkt)) ? 0 : -1;
}

struct lease_info {
    uint8_t msgtype;
    uint32_t yiaddr;
    uint32_t mask;
    uint32_t gw;
    uint32_t srv_id;
    uint32_t lease;
    uint32_t dns[4];
    int ndns;
};

static int parse_reply(const uint8_t *buf, ssize_t len, uint32_t xid, const uint8_t mac[6], struct lease_info *out) {
    if (len < (ssize_t)(sizeof(struct iphdr) + sizeof(struct udphdr) + 240)) return 0;
    const struct iphdr *ip = (const struct iphdr *)buf;
    if (ip->version != 4 || ip->protocol != IPPROTO_UDP) return 0;
    size_t ihl = ip->ihl * 4;
    if (len < (ssize_t)(ihl + sizeof(struct udphdr) + 240)) return 0;
    const struct udphdr *udp = (const struct udphdr *)(buf + ihl);
    if (ntohs(udp->dest) != DHCP_CLIENT_PORT) return 0;

    const struct dhcp_pkt *d = (const struct dhcp_pkt *)(buf + ihl + sizeof(struct udphdr));
    if (d->op != 2 || ntohl(d->xid) != xid || memcmp(d->chaddr, mac, 6) != 0) return 0;
    if (ntohl(d->magic) != DHCP_MAGIC) return 0;

    memset(out, 0, sizeof(*out));
    out->yiaddr = d->yiaddr;
    out->lease = 3600;

    const uint8_t *opt = d->options;
    const uint8_t *end = buf + len;
    while (opt < end) {
        uint8_t code = *opt++;
        if (code == 0) continue;
        if (code == 255) break;
        if (opt >= end) break;
        uint8_t olen = *opt++;
        if (opt + olen > end) break;
        if (code == 53 && olen >= 1) out->msgtype = opt[0];
        else if (code == 1 && olen >= 4) memcpy(&out->mask, opt, 4);
        else if (code == 3 && olen >= 4) memcpy(&out->gw, opt, 4);
        else if (code == 54 && olen >= 4) memcpy(&out->srv_id, opt, 4);
        else if (code == 51 && olen >= 4) { uint32_t t; memcpy(&t, opt, 4); out->lease = ntohl(t); }
        else if (code == 6 && olen >= 4) {
            for (int i = 0; i + 4 <= olen && out->ndns < 4; i += 4) {
                memcpy(&out->dns[out->ndns++], opt + i, 4);
            }
        }
        opt += olen;
    }
    return out->msgtype != 0;
}

static int recv_dhcp(int fd, uint32_t xid, const uint8_t mac[6], uint8_t want_type, int wait_sec, struct lease_info *out) {
    time_t deadline = time(NULL) + wait_sec;
    uint8_t buf[2048];
    while (time(NULL) <= deadline) {
        int rem = (int)(deadline - time(NULL));
        if (rem < 0) rem = 0;
        fd_set rfds;
        FD_ZERO(&rfds);
        FD_SET(fd, &rfds);
        struct timeval tv = { rem > 1 ? 1 : rem, rem == 0 ? 200000 : 0 };
        int r = select(fd + 1, &rfds, NULL, NULL, &tv);
        if (r <= 0) continue;
        ssize_t n = recv(fd, buf, sizeof(buf), 0);
        if (n > 0 && parse_reply(buf, n, xid, mac, out) && out->msgtype == want_type) {
            return 1;
        }
    }
    return 0;
}

int main(int argc, char **argv) {
    if (argc < 2) {
        fprintf(stderr, "usage: %s <ifname> [timeout_sec]\n", argv[0]);
        return 1;
    }
    const char *ifname = argv[1];
    int timeout = (argc >= 3) ? atoi(argv[2]) : 20;
    if (timeout < 3) timeout = 3;

    int ifindex = if_nametoindex(ifname);
    if (ifindex == 0) { perror("if_nametoindex"); return 1; }

    int s = socket(AF_INET, SOCK_DGRAM, 0);
    if (s < 0) { perror("socket"); return 1; }
    struct ifreq ifr;
    memset(&ifr, 0, sizeof(ifr));
    strncpy(ifr.ifr_name, ifname, IFNAMSIZ - 1);
    if (ioctl(s, SIOCGIFHWADDR, &ifr) < 0) { perror("SIOCGIFHWADDR"); close(s); return 1; }
    close(s);
    uint8_t mac[6];
    memcpy(mac, ifr.ifr_hwaddr.sa_data, 6);

    int fd = socket(AF_PACKET, SOCK_DGRAM, htons(ETH_P_IP));
    if (fd < 0) { perror("AF_PACKET"); return 1; }
    struct sockaddr_ll bind_addr;
    memset(&bind_addr, 0, sizeof(bind_addr));
    bind_addr.sll_family = AF_PACKET;
    bind_addr.sll_protocol = htons(ETH_P_IP);
    bind_addr.sll_ifindex = ifindex;
    if (bind(fd, (struct sockaddr *)&bind_addr, sizeof(bind_addr)) < 0) {
        perror("bind"); close(fd); return 1;
    }

    srand((unsigned)time(NULL) ^ (unsigned)getpid() ^ ((unsigned)mac[4] << 8) ^ mac[5]);
    uint32_t xid = ((uint32_t)rand() << 16) ^ (uint32_t)rand();

    struct lease_info offer, ack;
    time_t end = time(NULL) + timeout;
    int got_offer = 0;
    while (time(NULL) < end && !got_offer) {
        if (send_dhcp(fd, ifindex, mac, xid, 1, 0, 0) < 0) perror("send DISCOVER");
        if (recv_dhcp(fd, xid, mac, 2, 3, &offer)) got_offer = 1;
    }
    if (!got_offer) { fprintf(stderr, "vxdhcpc: no DHCPOFFER on %s\n", ifname); close(fd); return 2; }

    int got_ack = 0;
    while (time(NULL) < end + 5 && !got_ack) {
        if (send_dhcp(fd, ifindex, mac, xid, 3, offer.yiaddr, offer.srv_id) < 0) perror("send REQUEST");
        if (recv_dhcp(fd, xid, mac, 5, 3, &ack)) got_ack = 1;
    }
    close(fd);
    if (!got_ack) { fprintf(stderr, "vxdhcpc: no DHCPACK on %s\n", ifname); return 3; }

    if (!ack.mask) ack.mask = offer.mask ? offer.mask : htonl(0xffffff00U);
    if (!ack.gw) ack.gw = offer.gw;
    if (ack.ndns == 0 && offer.ndns > 0) {
        ack.ndns = offer.ndns;
        memcpy(ack.dns, offer.dns, sizeof(ack.dns));
    }

    char ip_s[32], mask_s[32], gw_s[32];
    struct in_addr a;
    a.s_addr = ack.yiaddr; strncpy(ip_s, inet_ntoa(a), sizeof(ip_s)-1); ip_s[31]=0;
    a.s_addr = ack.mask; strncpy(mask_s, inet_ntoa(a), sizeof(mask_s)-1); mask_s[31]=0;
    a.s_addr = ack.gw; strncpy(gw_s, inet_ntoa(a), sizeof(gw_s)-1); gw_s[31]=0;

    printf("IP=%s\nMASK=%s\nGW=%s\nLEASE=%u\nDNS=\"", ip_s, mask_s, gw_s, ack.lease);
    for (int i = 0; i < ack.ndns; i++) {
        a.s_addr = ack.dns[i];
        printf("%s%s", i ? " " : "", inet_ntoa(a));
    }
    printf("\"\n");
    return 0;
}
