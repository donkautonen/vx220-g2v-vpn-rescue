#include <sys/time.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>
#include <netdb.h>
#include <sys/socket.h>
int main(int argc, char **argv) {
    const char *host = argc > 1 ? argv[1] : "ip-api.com";
    const char *path = argc > 2 ? argv[2] : "/line/?fields=status,country,city,isp,query";
    struct addrinfo hints = {0}, *res = NULL;
    hints.ai_family = AF_INET; hints.ai_socktype = SOCK_STREAM;
    if (getaddrinfo(host, "80", &hints, &res) != 0) { perror("getaddrinfo"); return 1; }
    int fd = socket(res->ai_family, res->ai_socktype, res->ai_protocol);
    struct timeval tv = {10, 0};
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof(tv));
    if (connect(fd, res->ai_addr, res->ai_addrlen) != 0) { perror("connect"); return 2; }
    char req[512];
    int n = snprintf(req, sizeof(req), "GET %s HTTP/1.0\r\nHost: %s\r\nUser-Agent: vxget\r\n\r\n", path, host);
    write(fd, req, n);
    char buf[4096];
    while ((n = read(fd, buf, sizeof(buf) - 1)) > 0) { buf[n] = 0; fputs(buf, stdout); }
    close(fd);
    return 0;
}
