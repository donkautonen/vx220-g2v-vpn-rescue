/* vxhttpd: tiny static HTTP server + CGI runner for TP-Link VX220-G2v custom admin UI.
 * Static musl ARMv7. Usage: vxhttpd -p PORT -h DOCROOT [-b BINDADDR] [-a AUTHFILE]
 * AUTHFILE (optional): one line "user:password" -> HTTP Basic auth required.
 * Requests under /cgi-bin/ are executed as CGI (BusyBox ash scripts).
 */
#define _GNU_SOURCE
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <ctype.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <netinet/in.h>
#include <arpa/inet.h>

#define MAXHDR 16384
#define MAXBODY (512*1024)

static const char *docroot = "/data/vpn/www";
static char authline[256];
static int auth_required = 0;

static void urldecode(char *s) {
    char *o = s;
    for (; *s; s++, o++) {
        if (*s == '%' && isxdigit((unsigned char)s[1]) && isxdigit((unsigned char)s[2])) {
            char h[3] = {s[1], s[2], 0};
            *o = (char)strtol(h, NULL, 16);
            s += 2;
        } else *o = *s;
    }
    *o = 0;
}

static int writeall(int fd, const void *buf, size_t n) {
    const char *p = buf;
    while (n) {
        ssize_t w = write(fd, p, n);
        if (w < 0) { if (errno == EINTR) continue; return -1; }
        p += w; n -= w;
    }
    return 0;
}

static void send_simple(int fd, const char *status, const char *extra, const char *body) {
    char hdr[512];
    int n = snprintf(hdr, sizeof hdr,
        "HTTP/1.0 %s\r\nServer: vxhttpd\r\nContent-Type: text/plain; charset=utf-8\r\n"
        "Content-Length: %zu\r\nConnection: close\r\n%s\r\n",
        status, strlen(body), extra ? extra : "");
    writeall(fd, hdr, n);
    writeall(fd, body, strlen(body));
}

static const char *mime(const char *p) {
    const char *e = strrchr(p, '.');
    if (!e) return "application/octet-stream";
    if (!strcmp(e, ".html")) return "text/html; charset=utf-8";
    if (!strcmp(e, ".css")) return "text/css";
    if (!strcmp(e, ".js")) return "application/javascript";
    if (!strcmp(e, ".svg")) return "image/svg+xml";
    if (!strcmp(e, ".png")) return "image/png";
    if (!strcmp(e, ".ico")) return "image/x-icon";
    if (!strcmp(e, ".json")) return "application/json";
    return "application/octet-stream";
}

static char *hdr_value(char *hdrs, const char *name) {
    size_t nl = strlen(name);
    char *p = hdrs;
    while (p && *p) {
        if (!strncasecmp(p, name, nl) && p[nl] == ':') {
            p += nl + 1;
            while (*p == ' ' || *p == '\t') p++;
            return p;
        }
        p = strstr(p, "\r\n");
        if (p) p += 2;
    }
    return NULL;
}

static void hdr_copy(char *hdrs, const char *name, char *dst, size_t sz) {
    dst[0] = 0;
    char *v = hdr_value(hdrs, name);
    if (!v) return;
    size_t i = 0;
    while (v[i] && v[i] != '\r' && v[i] != '\n' && i < sz - 1) { dst[i] = v[i]; i++; }
    dst[i] = 0;
}

/* base64 decode (small) */
static int b64val(char c) {
    if (c >= 'A' && c <= 'Z') return c - 'A';
    if (c >= 'a' && c <= 'z') return c - 'a' + 26;
    if (c >= '0' && c <= '9') return c - '0' + 52;
    if (c == '+') return 62;
    if (c == '/') return 63;
    return -1;
}
static void b64decode(const char *in, char *out, size_t osz) {
    int val = 0, bits = 0; size_t o = 0;
    for (; *in && *in != '\r' && *in != '\n' && *in != ' '; in++) {
        int v = b64val(*in);
        if (v < 0) continue;
        val = (val << 6) | v; bits += 6;
        if (bits >= 8) { bits -= 8; if (o < osz - 1) out[o++] = (char)((val >> bits) & 0xff); }
    }
    out[o] = 0;
}

static void set_nonblock(int fd, int nb) {
    int fl = fcntl(fd, F_GETFL, 0);
    fcntl(fd, F_SETFL, nb ? (fl | O_NONBLOCK) : (fl & ~O_NONBLOCK));
}

static void run_cgi(int cfd, const char *method, const char *script, const char *query,
                    char *hdrs, const char *body, size_t bodylen, const char *peer) {
    char path[1024];
    snprintf(path, sizeof path, "%s/cgi-bin/%s", docroot, script);
    struct stat st;
    if (strchr(script, '/') || strstr(script, "..") || stat(path, &st) || !S_ISREG(st.st_mode)) {
        send_simple(cfd, "404 Not Found", NULL, "404\n"); return;
    }
    int inpipe[2], outpipe[2];
    if (pipe(inpipe) || pipe(outpipe)) { send_simple(cfd, "500 Internal Server Error", NULL, "pipe\n"); return; }
    pid_t pid = fork();
    if (pid < 0) { send_simple(cfd, "500 Internal Server Error", NULL, "fork\n"); return; }
    if (pid == 0) {
        dup2(inpipe[0], 0); dup2(outpipe[1], 1);
        close(inpipe[0]); close(inpipe[1]); close(outpipe[0]); close(outpipe[1]);
        char cl[32]; snprintf(cl, sizeof cl, "%zu", bodylen);
        char ctype[256], cookie[512];
        hdr_copy(hdrs, "Content-Type", ctype, sizeof ctype);
        hdr_copy(hdrs, "Cookie", cookie, sizeof cookie);
        setenv("GATEWAY_INTERFACE", "CGI/1.1", 1);
        setenv("REQUEST_METHOD", method, 1);
        setenv("QUERY_STRING", query, 1);
        setenv("CONTENT_LENGTH", cl, 1);
        setenv("CONTENT_TYPE", ctype, 1);
        setenv("HTTP_COOKIE", cookie, 1);
        setenv("REMOTE_ADDR", peer, 1);
        setenv("SCRIPT_NAME", script, 1);
        char sn[300]; snprintf(sn, sizeof sn, "/cgi-bin/%s", script);
        setenv("SCRIPT_NAME", sn, 1);
        setenv("PATH", "/bin:/sbin:/usr/bin:/usr/sbin:/data/vpn", 1);
        execl("/bin/sh", "sh", path, (char *)NULL);
        _exit(127);
    }
    close(inpipe[0]); close(outpipe[1]);
    if (bodylen) writeall(inpipe[1], body, bodylen);
    close(inpipe[1]);
    size_t cap = 65536, len = 0;
    char *out = malloc(cap);
    while (out) {
        if (len == cap) { if (cap > 4*1024*1024) break; cap *= 2; char *n = realloc(out, cap); if (!n) break; out = n; }
        ssize_t r = read(outpipe[0], out + len, cap - len);
        if (r < 0 && errno == EINTR) continue;
        if (r <= 0) break;
        len += r;
    }
    close(outpipe[0]);
    kill(pid, SIGTERM);
    waitpid(pid, NULL, 0);
    if (!out || len == 0) { send_simple(cfd, "500 Internal Server Error", NULL, "CGI ei tuottanut vastausta\n"); free(out); return; }
    /* If CGI provided a Status/Content-Type header block, pass through; ensure it starts with HTTP */
    char hdr[256];
    int n = snprintf(hdr, sizeof hdr, "HTTP/1.0 200 OK\r\nServer: vxhttpd\r\nConnection: close\r\n");
    if (!strncasecmp(out, "HTTP/", 5)) { writeall(cfd, out, len); }
    else {
        writeall(cfd, hdr, n);
        if (!strstr(out, "Content-Type:") || (strstr(out, "Content-Type:") > strstr(out, "\r\n\r\n") && strstr(out, "\r\n\r\n")))
            writeall(cfd, "Content-Type: text/plain; charset=utf-8\r\n", 42);
        writeall(cfd, out, len);
    }
    free(out);
}

static void handle(int cfd, const char *peer) {
    char *buf = malloc(MAXHDR + MAXBODY + 1);
    if (!buf) return;
    size_t len = 0; char *hend = NULL;
    while (len < MAXHDR) {
        ssize_t r = read(cfd, buf + len, MAXHDR - len);
        if (r < 0 && errno == EINTR) continue;
        if (r <= 0) break;
        len += r; buf[len] = 0;
        if ((hend = strstr(buf, "\r\n\r\n"))) break;
    }
    if (!hend) { free(buf); return; }
    hend += 4;
    size_t hdrlen = hend - buf;
    char method[8] = {0}, url[1024] = {0};
    if (sscanf(buf, "%7s %1023s", method, url) != 2) { free(buf); return; }
    char *hdrs = strstr(buf, "\r\n"); hdrs = hdrs ? hdrs + 2 : buf;

    if (auth_required) {
        char a[400]; hdr_copy(hdrs, "Authorization", a, sizeof a);
        int ok = 0;
        if (!strncasecmp(a, "Basic ", 6)) {
            char dec[300]; b64decode(a + 6, dec, sizeof dec);
            ok = !strcmp(dec, authline);
        }
        if (!ok) {
            send_simple(cfd, "401 Unauthorized", "WWW-Authenticate: Basic realm=\"TP-Link VX220-G2v\"\r\n", "Kirjautuminen vaaditaan\n");
            free(buf); return;
        }
    }
    if (strcmp(method, "GET") && strcmp(method, "POST") && strcmp(method, "HEAD")) {
        send_simple(cfd, "405 Method Not Allowed", NULL, "405\n"); free(buf); return;
    }
    /* body */
    size_t clen = 0; char cls[32]; hdr_copy(hdrs, "Content-Length", cls, sizeof cls);
    if (cls[0]) clen = strtoul(cls, NULL, 10);
    if (clen > MAXBODY) { send_simple(cfd, "413 Payload Too Large", NULL, "Tiedosto on liian suuri\n"); free(buf); return; }
    size_t have = len - hdrlen;
    while (have < clen) {
        ssize_t r = read(cfd, buf + hdrlen + have, clen - have);
        if (r < 0 && errno == EINTR) continue;
        if (r <= 0) break;
        have += r;
    }
    char *body = buf + hdrlen;

    char *query = strchr(url, '?');
    if (query) { *query++ = 0; } else query = "";
    urldecode(url);
    if (strstr(url, "..")) { send_simple(cfd, "403 Forbidden", NULL, "403\n"); free(buf); return; }

    if (!strncmp(url, "/cgi-bin/", 9)) {
        run_cgi(cfd, method, url + 9, query, hdrs, body, have < clen ? have : clen, peer);
        free(buf); return;
    }
    if (!strcmp(url, "/")) strcpy(url, "/index.html");
    char path[1200]; snprintf(path, sizeof path, "%s%s", docroot, url);
    int fd = open(path, O_RDONLY);
    struct stat st;
    if (fd < 0 || fstat(fd, &st) || !S_ISREG(st.st_mode)) {
        if (fd >= 0) close(fd);
        send_simple(cfd, "404 Not Found", NULL, "404\n"); free(buf); return;
    }
    char hdr[512];
    int n = snprintf(hdr, sizeof hdr, "HTTP/1.0 200 OK\r\nServer: vxhttpd\r\nContent-Type: %s\r\nContent-Length: %lld\r\nCache-Control: no-cache\r\nConnection: close\r\n\r\n",
                     mime(path), (long long)st.st_size);
    writeall(cfd, hdr, n);
    if (strcmp(method, "HEAD")) {
        char tmp[8192]; ssize_t r;
        while ((r = read(fd, tmp, sizeof tmp)) > 0) writeall(cfd, tmp, r);
    }
    close(fd);
    free(buf);
}

int main(int argc, char **argv) {
    int port = 80; const char *bindaddr = "0.0.0.0"; const char *authfile = NULL;
    for (int i = 1; i < argc; i++) {
        if (!strcmp(argv[i], "-p") && i + 1 < argc) port = atoi(argv[++i]);
        else if (!strcmp(argv[i], "-h") && i + 1 < argc) docroot = argv[++i];
        else if (!strcmp(argv[i], "-b") && i + 1 < argc) bindaddr = argv[++i];
        else if (!strcmp(argv[i], "-a") && i + 1 < argc) authfile = argv[++i];
    }
    if (authfile) {
        FILE *f = fopen(authfile, "r");
        if (f) {
            if (fgets(authline, sizeof authline, f)) {
                authline[strcspn(authline, "\r\n")] = 0;
                if (strchr(authline, ':')) auth_required = 1;
            }
            fclose(f);
        }
    }
    signal(SIGPIPE, SIG_IGN);
    signal(SIGCHLD, SIG_DFL);
    int s = socket(AF_INET, SOCK_STREAM, 0);
    int one = 1; setsockopt(s, SOL_SOCKET, SO_REUSEADDR, &one, sizeof one);
    struct sockaddr_in sa; memset(&sa, 0, sizeof sa);
    sa.sin_family = AF_INET; sa.sin_port = htons(port); sa.sin_addr.s_addr = inet_addr(bindaddr);
    if (bind(s, (struct sockaddr *)&sa, sizeof sa) || listen(s, 16)) { perror("bind/listen"); return 1; }
    fprintf(stderr, "vxhttpd: port %d root %s auth %s\n", port, docroot, auth_required ? "on" : "off");
    for (;;) {
        struct sockaddr_in ca; socklen_t cl = sizeof ca;
        int c = accept(s, (struct sockaddr *)&ca, &cl);
        if (c < 0) { if (errno == EINTR) continue; break; }
        struct timeval tv = {10, 0};
        setsockopt(c, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof tv);
        setsockopt(c, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof tv);
        pid_t p = fork();
        if (p == 0) { close(s); handle(c, inet_ntoa(ca.sin_addr)); close(c); _exit(0); }
        close(c);
        while (waitpid(-1, NULL, WNOHANG) > 0) {}
    }
    return 0;
}
