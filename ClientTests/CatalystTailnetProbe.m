// Local synthetic Tailnet test. No real account, server, or persistent node identity.
#import <Foundation/Foundation.h>
#import <TailscaleKit/TailscaleKit.h>
#include <arpa/inet.h>
#include <errno.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <unistd.h>

static void require(BOOL condition, const char *message) {
    if (!condition) { fprintf(stderr, "FAIL: %s\n", message); exit(1); }
}
static void checked(int code, const char *operation) {
    if (code) { fprintf(stderr, "FAIL: %s (%d)\n", operation, code); exit(1); }
}
static void writeAll(int fd, const void *bytes, size_t count) {
    const unsigned char *p = bytes;
    while (count) {
        ssize_t n = write(fd, p, count);
        if (n < 0 && errno == EINTR) continue;
        require(n > 0, "write");
        p += n; count -= n;
    }
}
static void readAll(int fd, void *bytes, size_t count) {
    unsigned char *p = bytes;
    while (count) {
        ssize_t n = read(fd, p, count);
        if (n < 0 && errno == EINTR) continue;
        require(n > 0, "read");
        p += n; count -= n;
    }
}
static int startNode(const char *name, NSString *path, const char *url) {
    int n = tailscale_new();
    checked(tailscale_set_hostname(n, name), "hostname");
    checked(tailscale_set_dir(n, path.fileSystemRepresentation), "state directory");
    checked(tailscale_set_control_url(n, url), "local control URL");
    checked(tailscale_set_ephemeral(n, 1), "ephemeral");
    checked(tailscale_start(n), "start");
    checked(tailscale_up(n), "up");
    char *status = NULL;
    checked(tailscale_status_json(n, &status), "status");
    require(status != NULL, "status JSON");
    NSData *data = [NSData dataWithBytes:status length:strlen(status)];
    free(status);
    NSDictionary *object = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    require([object[@"BackendState"] isEqualToString:@"Running"], "running state");
    return n;
}
static void transfer(int listener, int client) {
    int conn;
    checked(tailscale_accept(listener, &conn), "accept");
    const char hello[] = "catalyst-ok"; char got[sizeof hello];
    writeAll(client, hello, sizeof hello); readAll(conn, got, sizeof got);
    require(memcmp(got, hello, sizeof hello) == 0, "data mismatch");
    close(conn); close(client);
}
static int proxyConnect(int node, struct in_addr destination) {
    char address[128] = {0}, password[33] = {0}, localAPI[33] = {0};
    checked(tailscale_loopback(node, address, sizeof address, password, localAPI), "loopback");
    const char *prefix = "127.0.0.1:";
    require(strncmp(address, prefix, strlen(prefix)) == 0, "local-only proxy");
    int port = atoi(address + strlen(prefix));
    require(port > 0 && port <= 65535 && strlen(password) == 32, "proxy endpoint");
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    require(fd >= 0, "socket");
    struct sockaddr_in endpoint = {.sin_len = sizeof endpoint, .sin_family = AF_INET, .sin_port = htons(port)};
    inet_pton(AF_INET, "127.0.0.1", &endpoint.sin_addr);
    require(connect(fd, (struct sockaddr *)&endpoint, sizeof endpoint) == 0, "connect proxy");
    unsigned char hello[] = {5, 1, 2}, response[2];
    writeAll(fd, hello, sizeof hello); readAll(fd, response, sizeof response);
    require(response[0] == 5 && response[1] == 2, "SOCKS5 auth method");
    unsigned char auth[40] = {1, 5, 't','s','n','e','t', 32};
    memcpy(auth + 8, password, 32);
    writeAll(fd, auth, sizeof auth);
    memset(auth, 0, sizeof auth); memset(password, 0, sizeof password); memset(localAPI, 0, sizeof localAPI);
    readAll(fd, response, sizeof response);
    require(response[0] == 1 && response[1] == 0, "SOCKS5 authentication");
    unsigned char request[10] = {5, 1, 0, 1}; memcpy(request + 4, &destination, 4);
    uint16_t remotePort = htons(8081); memcpy(request + 8, &remotePort, 2);
    writeAll(fd, request, sizeof request);
    unsigned char header[4], rest[255];
    readAll(fd, header, sizeof header);
    require(header[0] == 5 && header[1] == 0, "SOCKS5 connect");
    size_t count = header[3] == 1 ? 4 : header[3] == 4 ? 16 : 0;
    if (header[3] == 3) { unsigned char n; readAll(fd, &n, 1); count = n; }
    require(count > 0, "SOCKS5 address");
    readAll(fd, rest, count); readAll(fd, response, 2);
    return fd;
}

int main(int argc, char **argv) {
    @autoreleasepool {
        require(argc == 2, "provide a local test control URL");
        NSURL *url = [NSURL URLWithString:[NSString stringWithUTF8String:argv[1]]];
        require([url.scheme isEqualToString:@"http"] && [url.host isEqualToString:@"127.0.0.1"] &&
                url.port && !url.user && !url.password && url.path.length == 0, "local test control only");
        alarm(75);
        NSString *root = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        NSString *aPath = [root stringByAppendingPathComponent:@"a"];
        NSString *bPath = [root stringByAppendingPathComponent:@"b"];
        NSFileManager *fm = NSFileManager.defaultManager;
        require([fm createDirectoryAtPath:aPath withIntermediateDirectories:YES attributes:nil error:NULL], "create a directory");
        require([fm createDirectoryAtPath:bPath withIntermediateDirectories:YES attributes:nil error:NULL], "create b directory");
        int a = startNode("catalyst-a", aPath, argv[1]), b = startNode("catalyst-b", bPath, argv[1]);
        char ips[1024] = {0}, target[128] = {0};
        checked(tailscale_getips(a, ips, sizeof ips), "node IPs");
        char *ip = strtok(ips, ","); struct in_addr ipv4;
        require(ip && inet_pton(AF_INET, ip, &ipv4) == 1, "IPv4");
        snprintf(target, sizeof target, "%s:8081", ip);
        int listener, conn;
        checked(tailscale_listen(a, "tcp", ":8081", &listener), "listen");
        checked(tailscale_dial(b, "tcp", target, &conn), "dial");
        transfer(listener, conn);
        transfer(listener, proxyConnect(b, ipv4));
        close(listener);
        checked(tailscale_close(b), "close b"); checked(tailscale_close(a), "close a");
        [fm removeItemAtPath:root error:NULL];
        puts("PASS Catalyst local nodes: running status, direct TCP and authenticated loopback SOCKS5 transfer");
    }
    return 0;
}
