/*
 * port_redirect.c - LD_PRELOAD library to redirect nsgcepa's bind from 3118 to 3119
 *
 * This allows our Python EPA proxy server to hold port 3118 (for browser communication)
 * while nsgcepa.real listens on 3119 (for the actual EPA crypto/scan flow).
 *
 * Build: gcc -shared -fPIC -o port_redirect.so port_redirect.c -ldl
 */

#define _GNU_SOURCE
#include <dlfcn.h>
#include <netinet/in.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/socket.h>

typedef int (*real_bind_t)(int, const struct sockaddr *, socklen_t);

int bind(int sockfd, const struct sockaddr *addr, socklen_t addrlen) {
    real_bind_t real_bind = dlsym(RTLD_NEXT, "bind");
    if (!real_bind) return -1;

    if (addr->sa_family == AF_INET) {
        struct sockaddr_in *sin = (struct sockaddr_in *)addr;
        int port = ntohs(sin->sin_port);
        if (port == 3118) {
            int new_port = 3119;
            const char *env = getenv("EPA_REDIRECT_PORT");
            if (env) new_port = atoi(env);
            sin->sin_port = htons(new_port);
        }
    }
    return real_bind(sockfd, addr, addrlen);
}
