/* Test station: sends one file to a peer station and writes the peer's file,
 * piece by piece, over an Ethernet TAP interface.
 *
 * Frame (802.3, EtherType 0x88B5): dst(6) src(6) type(2) then
 *   kind(1) seq(4, BE) total(4, BE) len(2, BE) payload(len)
 *   START  seq 0, total = number of pieces, payload = file name
 *   DATA   seq 1..total, payload = file piece
 *   ACK    seq = acknowledged seq
 * Stop-and-wait: each DATA/START is resent until its ACK arrives.
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <fcntl.h>
#include <unistd.h>
#include <poll.h>
#include <time.h>
#include <sys/ioctl.h>
#include <sys/stat.h>
#include <net/if.h>
#include <linux/if_tun.h>

#define ETH_P_STA   0x88B5
#define ETH_LEN     14
#define HDR_LEN     11
#define PIECE       1000
#define FRAME_MAX   (ETH_LEN + HDR_LEN + PIECE)
#define NAME_MAX_LEN 200
#define RTX_MS      500
#define LINGER_MS   2000
#define TIMEOUT_MS  120000

enum { K_START = 1, K_DATA = 2, K_ACK = 3 };

struct sta {
    const char *tag;
    int fd;
    uint8_t mac[6];
    uint8_t peer[6];

    FILE *src;
    char src_name[NAME_MAX_LEN + 1];
    uint32_t src_total;
    uint32_t inflight;
    int64_t sent_ms;
    int tx_done;

    FILE *dst;
    char dst_name[NAME_MAX_LEN + 1];
    uint32_t rx_total;
    uint32_t rx_next;
    long rx_bytes;
    int rx_started;
    int rx_done;

    int64_t done_ms;
};

static int64_t now_ms(void)
{
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (int64_t)ts.tv_sec * 1000 + ts.tv_nsec / 1000000;
}

static void put16(uint8_t *p, uint16_t v) { p[0] = v >> 8; p[1] = v & 0xff; }
static void put32(uint8_t *p, uint32_t v) { put16(p, v >> 16); put16(p + 2, v & 0xffff); }
static uint16_t get16(const uint8_t *p) { return (uint16_t)((p[0] << 8) | p[1]); }
static uint32_t get32(const uint8_t *p) { return ((uint32_t)get16(p) << 16) | get16(p + 2); }

static int open_tap(const char *name)
{
    int fd = open("/dev/net/tun", O_RDWR);
    if (fd < 0) {
        perror("open /dev/net/tun");
        return -1;
    }
    struct ifreq ifr;
    memset(&ifr, 0, sizeof(ifr));
    ifr.ifr_flags = IFF_TAP | IFF_NO_PI;
    strncpy(ifr.ifr_name, name, IFNAMSIZ - 1);
    if (ioctl(fd, TUNSETIFF, &ifr) < 0) {
        perror("TUNSETIFF");
        close(fd);
        return -1;
    }
    return fd;
}

static int send_frame(struct sta *s, uint8_t kind, uint32_t seq, uint32_t total,
                      const uint8_t *payload, uint16_t len)
{
    uint8_t f[FRAME_MAX];
    memcpy(f, s->peer, 6);
    memcpy(f + 6, s->mac, 6);
    put16(f + 12, ETH_P_STA);
    uint8_t *h = f + ETH_LEN;
    h[0] = kind;
    put32(h + 1, seq);
    put32(h + 5, total);
    put16(h + 9, len);
    if (len)
        memcpy(h + HDR_LEN, payload, len);
    size_t n = ETH_LEN + HDR_LEN + len;
    return write(s->fd, f, n) == (ssize_t)n ? 0 : -1;
}

static void tx_send_current(struct sta *s)
{
    if (s->inflight == 0) {
        send_frame(s, K_START, 0, s->src_total,
                   (const uint8_t *)s->src_name, (uint16_t)strlen(s->src_name));
    } else {
        uint8_t buf[PIECE];
        fseek(s->src, (long)(s->inflight - 1) * PIECE, SEEK_SET);
        size_t n = fread(buf, 1, PIECE, s->src);
        send_frame(s, K_DATA, s->inflight, s->src_total, buf, (uint16_t)n);
    }
    s->sent_ms = now_ms();
}

static void tx_on_ack(struct sta *s, uint32_t seq)
{
    if (s->tx_done || seq != s->inflight)
        return;
    s->inflight++;
    if (s->inflight > s->src_total) {
        s->tx_done = 1;
        fprintf(stderr, "[%s] sent %s (%u pieces)\n", s->tag, s->src_name, s->src_total);
        return;
    }
    tx_send_current(s);
}

static void rx_finish(struct sta *s)
{
    fclose(s->dst);
    s->dst = NULL;
    s->rx_done = 1;
    fprintf(stderr, "[%s] received %s (%ld bytes)\n", s->tag, s->dst_name, s->rx_bytes);
}

static void rx_start(struct sta *s, const char *out_dir, const uint8_t *name,
                     uint16_t name_len, uint32_t total)
{
    if (!out_dir)
        return;
    if (!s->rx_started) {
        if (name_len == 0 || name_len > NAME_MAX_LEN || memchr(name, '/', name_len)
            || (name_len == 1 && name[0] == '.') || (name_len == 2 && !memcmp(name, "..", 2))) {
            fprintf(stderr, "[%s] rejected file name\n", s->tag);
            return;
        }
        memcpy(s->dst_name, name, name_len);
        s->dst_name[name_len] = '\0';

        char path[4096];
        snprintf(path, sizeof(path), "%s/%s", out_dir, s->dst_name);
        s->dst = fopen(path, "wb");
        if (!s->dst) {
            fprintf(stderr, "[%s] cannot create %s\n", s->tag, path);
            return;
        }
        s->rx_started = 1;
        s->rx_total = total;
        s->rx_next = 1;
        fprintf(stderr, "[%s] receiving %s (%u pieces)\n", s->tag, s->dst_name, total);
        if (total == 0)
            rx_finish(s);
    }
    send_frame(s, K_ACK, 0, 0, NULL, 0);
}

static void rx_data(struct sta *s, uint32_t seq, const uint8_t *p, uint16_t len)
{
    if (!s->rx_started)
        return;
    if (seq == s->rx_next && !s->rx_done) {
        if (fwrite(p, 1, len, s->dst) != len) {
            fprintf(stderr, "[%s] write failed\n", s->tag);
            return;
        }
        s->rx_bytes += len;
        s->rx_next++;
        send_frame(s, K_ACK, seq, 0, NULL, 0);
        if (s->rx_next > s->rx_total)
            rx_finish(s);
    } else if (seq < s->rx_next) {
        send_frame(s, K_ACK, seq, 0, NULL, 0);
    }
}

static void handle_frame(struct sta *s, const char *out_dir, const uint8_t *f, size_t n)
{
    if (n < ETH_LEN + HDR_LEN)
        return;
    if (memcmp(f, s->mac, 6) != 0 || memcmp(f + 6, s->peer, 6) != 0)
        return;
    if (get16(f + 12) != ETH_P_STA)
        return;

    const uint8_t *h = f + ETH_LEN;
    uint16_t len = get16(h + 9);
    if (n < (size_t)ETH_LEN + HDR_LEN + len)
        return;

    uint32_t seq = get32(h + 1);
    uint32_t total = get32(h + 5);
    switch (h[0]) {
    case K_START:
        rx_start(s, out_dir, h + HDR_LEN, len, total);
        break;
    case K_DATA:
        rx_data(s, seq, h + HDR_LEN, len);
        break;
    case K_ACK:
        tx_on_ack(s, seq);
        break;
    }
}

static int parse_mac(const char *str, uint8_t mac[6])
{
    unsigned v[6];
    if (sscanf(str, "%x:%x:%x:%x:%x:%x", &v[0], &v[1], &v[2], &v[3], &v[4], &v[5]) != 6)
        return -1;
    for (int i = 0; i < 6; i++)
        mac[i] = (uint8_t)v[i];
    return 0;
}

static void usage(void)
{
    fprintf(stderr,
            "usage: capwap-sta --tap IF --mac MAC --peer MAC [--send FILE] [--out DIR] [--name TAG]\n");
}

int main(int argc, char **argv)
{
    const char *tap = NULL, *mac = NULL, *peer = NULL, *send_path = NULL, *out_dir = NULL;
    struct sta s;
    memset(&s, 0, sizeof(s));
    s.tag = "sta";

    for (int i = 1; i < argc; i++) {
        if (i + 1 >= argc)
            break;
        if (!strcmp(argv[i], "--tap")) tap = argv[++i];
        else if (!strcmp(argv[i], "--mac")) mac = argv[++i];
        else if (!strcmp(argv[i], "--peer")) peer = argv[++i];
        else if (!strcmp(argv[i], "--send")) send_path = argv[++i];
        else if (!strcmp(argv[i], "--out")) out_dir = argv[++i];
        else if (!strcmp(argv[i], "--name")) s.tag = argv[++i];
        else break;
    }
    if (!tap || !mac || !peer || parse_mac(mac, s.mac) < 0 || parse_mac(peer, s.peer) < 0) {
        usage();
        return 2;
    }

    s.fd = open_tap(tap);
    if (s.fd < 0)
        return 1;

    if (send_path) {
        s.src = fopen(send_path, "rb");
        if (!s.src) {
            perror("open --send file");
            return 1;
        }
        const char *base = strrchr(send_path, '/');
        base = base ? base + 1 : send_path;
        if (strlen(base) == 0 || strlen(base) > NAME_MAX_LEN) {
            fprintf(stderr, "bad file name\n");
            return 1;
        }
        strcpy(s.src_name, base);
        struct stat st;
        if (stat(send_path, &st) < 0) {
            perror("stat");
            return 1;
        }
        s.src_total = (uint32_t)((st.st_size + PIECE - 1) / PIECE);
        s.inflight = 0;
        fprintf(stderr, "[%s] sending %s (%ld bytes, %u pieces)\n",
                s.tag, s.src_name, (long)st.st_size, s.src_total);
        tx_send_current(&s);
    } else {
        s.tx_done = 1;
    }

    if (!out_dir) {
        s.rx_done = 1;
    }

    int64_t start = now_ms();
    s.done_ms = -1;
    while (1) {
        int64_t now = now_ms();
        if (s.tx_done && s.rx_done && s.done_ms < 0)
            s.done_ms = now;
        if (s.done_ms >= 0 && now - s.done_ms >= LINGER_MS)
            break;
        if (now - start > TIMEOUT_MS) {
            fprintf(stderr, "[%s] timeout (tx_done=%d rx_done=%d)\n", s.tag, s.tx_done, s.rx_done);
            return 1;
        }

        struct pollfd p = { .fd = s.fd, .events = POLLIN };
        if (poll(&p, 1, 50) > 0 && (p.revents & POLLIN)) {
            uint8_t f[FRAME_MAX + 64];
            ssize_t n = read(s.fd, f, sizeof(f));
            if (n > 0)
                handle_frame(&s, out_dir, f, (size_t)n);
        }
        if (!s.tx_done && now_ms() - s.sent_ms >= RTX_MS)
            tx_send_current(&s);
    }
    return 0;
}
