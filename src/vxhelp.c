/* vxhelp: small helpers for TP-Link VX220-G2v BusyBox 1.23 (no printf, no dd).
 *   vxhelp echo [-n] [-e] ARGS...      like printf-style echo
 *   vxhelp read N                     copy N bytes from stdin to stdout (body reader)
 *   vxhelp urldec STRING              percent-decode STRING
 *   vxhelp jsonesc                    escape stdin for a JSON string
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <ctype.h>

static int hex(int c){ if(c>='0'&&c<='9')return c-'0'; c=tolower(c); if(c>='a'&&c<='f')return c-'a'+10; return -1; }

int main(int argc, char **argv){
    if (argc < 2) return 1;
    if (!strcmp(argv[1], "echo")) {
        int nl = 1, esc = 0, i = 2;
        for (; i < argc; i++) {
            if (!strcmp(argv[i], "-n")) nl = 0;
            else if (!strcmp(argv[i], "-e")) esc = 1;
            else break;
        }
        for (int j = i; j < argc; j++) {
            if (j > i) putchar(' ');
            const char *s = argv[j];
            if (!esc) { fputs(s, stdout); continue; }
            for (; *s; s++) {
                if (*s != '\\') { putchar(*s); continue; }
                s++;
                switch (*s) {
                case 'n': putchar('\n'); break;
                case 'r': putchar('\r'); break;
                case 't': putchar('\t'); break;
                case '\\': putchar('\\'); break;
                case '0': { int v = 0, k = 0; while (k < 3 && s[1] >= '0' && s[1] <= '7') { v = v*8 + (s[1]-'0'); s++; k++; } putchar(v); break; }
                case 0: putchar('\\'); s--; break;
                default: putchar('\\'); putchar(*s);
                }
            }
        }
        if (nl) putchar('\n');
        return 0;
    }
    if (!strcmp(argv[1], "read") && argc > 2) {
        long n = atol(argv[2]);
        char buf[4096];
        while (n > 0) {
            size_t want = n < (long)sizeof buf ? (size_t)n : sizeof buf;
            size_t r = fread(buf, 1, want, stdin);
            if (!r) break;
            fwrite(buf, 1, r, stdout);
            n -= r;
        }
        return 0;
    }
    if (!strcmp(argv[1], "urldec") && argc > 2) {
        const char *s = argv[2];
        for (; *s; s++) {
            if (*s == '+') putchar(' ');
            else if (*s == '%' && hex(s[1]) >= 0 && hex(s[2]) >= 0) { putchar(hex(s[1])*16 + hex(s[2])); s += 2; }
            else putchar(*s);
        }
        return 0;
    }
    if (!strcmp(argv[1], "jsonesc")) {
        int c;
        while ((c = getchar()) != EOF) {
            if (c == '"') fputs("\\\"", stdout);
            else if (c == '\\') fputs("\\\\", stdout);
            else if (c == '\n') fputs("\\n", stdout);
            else if (c == '\r') continue;
            else if (c == '\t') fputs("\\t", stdout);
            else if (c < 0x20) continue;
            else putchar(c);
        }
        return 0;
    }
    return 1;
}
