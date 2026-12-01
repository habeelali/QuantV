/* boardd: board daemon on the RISC-V (Linux).
 *
 * - Writes a heartbeat with its CLOCK_MONOTONIC_RAW time into the ARM mailbox
 *   once a second (software/board/mailbox.h); the ARM board controller uses it
 *   to measure the RISC-V clock and to blink the green LED.
 * - Serves the board dashboard on port 80: static files from WWW_DIR and a
 *   JSON API. One process, poll() based: at 50 MHz a fork costs about half a
 *   second, so nothing forks per request. The only child is a benchmark run.
 *
 *   GET  /api/status            core, Linux and ARM board controller state
 *   GET  /api/log               kernel log (text)
 *   GET  /api/bench             benchmark state and last result
 *   POST /api/bench?mode=quick  start rvbench -q (mode=full: with CoreMark)
 *   POST /api/reboot            ask the ARM to reboot the RISC-V
 *   POST /api/watchdog?on=1|0   ARM reboots the RISC-V if heartbeats stop
 *   POST /api/clear             reset the temperature min/max
 *
 * Build: riscv32 Buildroot gcc (scripts/build_board_apps.sh). */
#define _GNU_SOURCE
#include <ctype.h>
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <arpa/inet.h>
#include <net/if.h>
#include <netinet/in.h>
#include <poll.h>
#include <sys/ioctl.h>
#include <signal.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/klog.h>
#include <sys/mman.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/utsname.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>
#include "../board/mailbox.h"

#define WWW_DIR "/usr/share/boardd"
#define BENCH_JSON "/tmp/rvbench.json"
#define BENCH_TEXT "/tmp/rvbench.txt"

static volatile uint8_t *mbox;
static volatile struct rv_block *rvb;
static struct arm_block armv;            /* last copy of the ARM block */
static int arm_online;
static uint32_t arm_last_seq;
static double arm_seq_time;
static double cpu_busy;
static pid_t bench_pid;
static char bench_mode[8];
static double bench_start;

static double now_s(void) {
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return ts.tv_sec + ts.tv_nsec * 1e-9;
}

/* ---------------------------------------------------------------- mailbox */

#define MBOX_NODE "/proc/device-tree/reserved-memory/board-mailbox@f100000"

static int mbox_open(void) {
  /* Without the reservation the page is ordinary RAM: never touch it then. */
  struct stat st;
  if (stat(MBOX_NODE, &st) != 0) { fprintf(stderr, "boardd: no %s, running without the ARM\n", MBOX_NODE); return -1; }
  int fd = open("/dev/mem", O_RDWR | O_SYNC);
  if (fd < 0) { perror("/dev/mem"); return -1; }
  void *p = mmap(NULL, MBOX_SIZE, PROT_READ | PROT_WRITE, MAP_SHARED, fd, MBOX_PHYS);
  close(fd);
  if (p == MAP_FAILED) { perror("mmap mailbox"); return -1; }
  mbox = p;
  rvb = (volatile struct rv_block *)(mbox + MBOX_RV_OFFSET);
  return 0;
}

/* The ARM writes DDR behind the D-cache: touch the same indexes 8 KiB higher
 * so the next reads of the ARM block miss and fetch DDR. */
static void arm_read(void) {
  if (!mbox) return;
  volatile uint32_t sink = 0;
  for (unsigned off = 0; off < sizeof(struct arm_block) + 32; off += 32)
    sink += *(volatile uint32_t *)(mbox + MBOX_EVICT + off);
  (void)sink;
  const volatile uint32_t *src = (const volatile uint32_t *)mbox;
  uint32_t *dst = (uint32_t *)&armv;
  for (unsigned i = 0; i < sizeof armv / 4; i++) dst[i] = src[i];
  double t = now_s();
  if (armv.magic == ARM_MAGIC && armv.seq != arm_last_seq) { arm_last_seq = armv.seq; arm_seq_time = t; }
  arm_online = armv.magic == ARM_MAGIC && t - arm_seq_time < 3.0;
}

static void heartbeat(void) {
  if (!rvb) return;
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC_RAW, &ts);
  uint64_t us = (uint64_t)ts.tv_sec * 1000000u + ts.tv_nsec / 1000;
  rvb->magic = RV_MAGIC;
  rvb->time_us_lo = (uint32_t)us;
  rvb->time_us_hi = (uint32_t)(us >> 32);
  __sync_synchronize();
  rvb->seq = rvb->seq + 1;
}

static void arm_command(uint32_t cmd, uint32_t arg) {
  if (!rvb) return;
  arm_read();
  rvb->cmd = cmd;
  rvb->cmd_arg = arg;
  __sync_synchronize();
  rvb->cmd_seq = armv.cmd_ack + 1;
}

/* ------------------------------------------------------------ system info */

static int read_line(const char *path, char *buf, size_t n) {
  FILE *f = fopen(path, "r");
  if (!f) { buf[0] = 0; return 0; }
  if (!fgets(buf, n, f)) buf[0] = 0;
  fclose(f);
  buf[strcspn(buf, "\n")] = 0;
  return 1;
}
static unsigned long long read_ull(const char *path) {
  char b[64];
  read_line(path, b, sizeof b);
  return strtoull(b, NULL, 10);
}

static unsigned long long cpu_prev_total, cpu_prev_idle;
static void sample_cpu(void) {
  char b[256];
  read_line("/proc/stat", b, sizeof b);
  unsigned long long v[8] = {0}, total = 0;
  sscanf(b, "cpu %llu %llu %llu %llu %llu %llu %llu %llu", &v[0], &v[1], &v[2], &v[3], &v[4], &v[5], &v[6], &v[7]);
  for (int i = 0; i < 8; i++) total += v[i];
  unsigned long long idle = v[3] + v[4];
  if (cpu_prev_total && total > cpu_prev_total)
    cpu_busy = 100.0 * (1.0 - (double)(idle - cpu_prev_idle) / (double)(total - cpu_prev_total));
  cpu_prev_total = total;
  cpu_prev_idle = idle;
}

static uint32_t dt_u32(const char *path) {
  unsigned char b[4];
  FILE *f = fopen(path, "rb");
  uint32_t v = 0;
  if (f && fread(b, 1, 4, f) == 4) v = (uint32_t)b[0] << 24 | b[1] << 16 | b[2] << 8 | b[3];
  if (f) fclose(f);
  return v;
}

/* ------------------------------------------------------------------- JSON */

struct buf { char *p; size_t len, cap; };
static void put(struct buf *b, const char *fmt, ...) {
  va_list ap;
  for (;;) {
    va_start(ap, fmt);
    int n = vsnprintf(b->p + b->len, b->cap - b->len, fmt, ap);
    va_end(ap);
    if (n < 0) return;
    if (b->len + n < b->cap) { b->len += n; return; }
    b->cap = (b->cap + n) * 2;
    b->p = realloc(b->p, b->cap);
  }
}
static void put_str(struct buf *b, const char *s) {
  put(b, "\"");
  for (; *s; s++) {
    unsigned char c = *s;
    if (c == '"' || c == '\\') put(b, "\\%c", c);
    else if (c < 0x20) put(b, "\\u%04x", c);
    else put(b, "%c", c);
  }
  put(b, "\"");
}

static void status_json(struct buf *b) {
  char core[64] = "", isa[64] = "", mmu[16] = "", line[256], ip[32] = "", os[64] = "";
  FILE *f = fopen("/proc/device-tree/cpus/cpu@0/compatible", "rb");
  if (f) { size_t n = fread(core, 1, sizeof core - 1, f); core[n] = 0; fclose(f); }
  f = fopen("/proc/cpuinfo", "r");
  while (f && fgets(line, sizeof line, f)) {
    sscanf(line, "isa : %63s", isa);
    sscanf(line, "mmu : %15s", mmu);
  }
  if (f) fclose(f);
  f = fopen("/etc/os-release", "r");
  while (f && fgets(line, sizeof line, f)) sscanf(line, "PRETTY_NAME=\"%63[^\"]", os);
  if (f) fclose(f);
  struct utsname u;
  uname(&u);
  double up = 0, l1 = 0, l5 = 0, l15 = 0;
  read_line("/proc/uptime", line, sizeof line); sscanf(line, "%lf", &up);
  read_line("/proc/loadavg", line, sizeof line); sscanf(line, "%lf %lf %lf", &l1, &l5, &l15);
  unsigned long mem_total = 0, mem_avail = 0;
  f = fopen("/proc/meminfo", "r");
  while (f && fgets(line, sizeof line, f)) {
    sscanf(line, "MemTotal: %lu", &mem_total);
    sscanf(line, "MemAvailable: %lu", &mem_avail);
  }
  if (f) fclose(f);
  int procs = 0;
  DIR *d = opendir("/proc");
  for (struct dirent *e; d && (e = readdir(d));) if (isdigit((unsigned char)e->d_name[0])) procs++;
  if (d) closedir(d);
  {
    int s = socket(AF_INET, SOCK_DGRAM, 0);
    struct ifreq r;
    memset(&r, 0, sizeof r);
    strcpy(r.ifr_name, "eth0");
    if (s >= 0 && ioctl(s, SIOCGIFADDR, &r) == 0)
      inet_ntop(AF_INET, &((struct sockaddr_in *)&r.ifr_addr)->sin_addr, ip, sizeof ip);
    if (s >= 0) close(s);
  }
  arm_read();

  put(b, "{\"rv\":{\"core\":"); put_str(b, core);
  put(b, ",\"isa\":"); put_str(b, isa);
  put(b, ",\"mmu\":"); put_str(b, mmu);
  put(b, ",\"hostname\":"); put_str(b, u.nodename);
  put(b, ",\"kernel\":"); put_str(b, u.release);
  put(b, ",\"os\":"); put_str(b, os);
  put(b, ",\"clock_hz\":%u", dt_u32("/proc/device-tree/cpus/cpu@0/clock-frequency"));
  put(b, ",\"uptime_s\":%.0f,\"load\":[%.2f,%.2f,%.2f]", up, l1, l5, l15);
  put(b, ",\"mem_total_kb\":%lu,\"mem_avail_kb\":%lu,\"procs\":%d,\"cpu_busy\":%.1f", mem_total, mem_avail, procs, cpu_busy);
  put(b, ",\"eth0\":{\"ip\":"); put_str(b, ip);
  put(b, ",\"rx_bytes\":%llu,\"tx_bytes\":%llu}}",
      read_ull("/sys/class/net/eth0/statistics/rx_bytes"), read_ull("/sys/class/net/eth0/statistics/tx_bytes"));

  const struct arm_block *a = &armv;
  put(b, ",\"arm\":{\"online\":%s,\"state\":%u,\"uptime_s\":%u", arm_online ? "true" : "false", a->state, a->uptime_s);
  put(b, ",\"xadc_ok\":%s", a->xadc_ok ? "true" : "false");
  put(b, ",\"temp_c\":%.2f,\"temp_min_c\":%.2f,\"temp_max_c\":%.2f",
      a->temp_mc / 1000.0, a->temp_min_mc / 1000.0, a->temp_max_mc / 1000.0);
  put(b, ",\"rails_mv\":{\"vccint\":%u,\"vccaux\":%u,\"vccbram\":%u,\"vccpint\":%u,\"vccpaux\":%u,\"vccoddr\":%u}",
      a->vccint_mv, a->vccaux_mv, a->vccbram_mv, a->vccpint_mv, a->vccpaux_mv, a->vccoddr_mv);
  put(b, ",\"cpu_hz\":%u,\"ddr_hz\":%u,\"fclk0_hz\":%u,\"fclk3_hz\":%u,\"timer_hz\":%u",
      a->cpu_hz, a->ddr_hz, a->fclk0_hz, a->fclk3_hz, a->timer_hz);
  put(b, ",\"rv_hz\":%u,\"rv_window_s\":%u,\"heartbeats\":%u,\"alive\":%s,\"restarts\":%u",
      a->rv_hz, a->rv_window_s, a->rv_heartbeats, a->rv_alive ? "true" : "false", a->rv_restarts);
  put(b, ",\"watchdog\":%s,\"led\":%s,\"snapshot_bytes\":%u,\"snapshot_ms\":%u,\"last_reboot_ms\":%u",
      a->watchdog ? "true" : "false", a->led ? "true" : "false", a->snapshot_bytes, a->snapshot_ms, a->last_reboot_ms);
  put(b, ",\"faults\":%u,\"fault_addr\":%u,\"fault_status\":%u,\"fault_pc\":%u}",
      a->faults, a->fault_addr, a->fault_status, a->fault_pc);
  put(b, ",\"bench\":{\"running\":%s}}", bench_pid ? "true" : "false");
}

/* ------------------------------------------------------------------- HTTP */

static void send_all(int fd, const char *p, size_t n) {
  while (n) {
    ssize_t w = write(fd, p, n);
    if (w <= 0) { if (w < 0 && errno == EINTR) continue; return; }
    p += w; n -= w;
  }
}
static void respond(int fd, int code, const char *type, const char *body, size_t len) {
  char h[256];
  const char *msg = code == 200 ? "OK" : code == 404 ? "Not Found" : code == 405 ? "Method Not Allowed" : "Error";
  int n = snprintf(h, sizeof h, "HTTP/1.1 %d %s\r\nContent-Type: %s\r\nContent-Length: %zu\r\n"
                   "Cache-Control: no-store\r\nConnection: close\r\n\r\n", code, msg, type, len);
  send_all(fd, h, n);
  send_all(fd, body, len);
}
static void respond_json(int fd, struct buf *b) { respond(fd, 200, "application/json", b->p, b->len); }

static char *slurp(const char *path, size_t *len) {
  FILE *f = fopen(path, "rb");
  if (!f) return NULL;
  struct buf b = {malloc(4096), 0, 4096};
  size_t n;
  while ((n = fread(b.p + b.len, 1, b.cap - b.len, f)) > 0) {
    b.len += n;
    if (b.len == b.cap) { b.cap *= 2; b.p = realloc(b.p, b.cap); }
  }
  fclose(f);
  *len = b.len;
  return b.p;
}

static const char *mime(const char *path) {
  const char *e = strrchr(path, '.');
  if (!e) return "application/octet-stream";
  if (!strcmp(e, ".html")) return "text/html; charset=utf-8";
  if (!strcmp(e, ".js")) return "text/javascript";
  if (!strcmp(e, ".css")) return "text/css";
  if (!strcmp(e, ".svg")) return "image/svg+xml";
  if (!strcmp(e, ".json")) return "application/json";
  return "application/octet-stream";
}

static void start_bench(const char *mode) {
  if (bench_pid) return;
  unlink(BENCH_JSON);
  pid_t p = fork();
  if (p == 0) {
    int fd = open(BENCH_TEXT, O_WRONLY | O_CREAT | O_TRUNC, 0644);
    if (fd >= 0) { dup2(fd, 1); dup2(fd, 2); close(fd); }
    if (!strcmp(mode, "full")) execl("/usr/bin/rvbench", "rvbench", "-o", BENCH_JSON, (char *)NULL);
    else execl("/usr/bin/rvbench", "rvbench", "-q", "-o", BENCH_JSON, (char *)NULL);
    _exit(127);
  }
  if (p > 0) {
    bench_pid = p;
    snprintf(bench_mode, sizeof bench_mode, "%s", strcmp(mode, "full") ? "quick" : "full");
    bench_start = now_s();
  }
}

static void handle(int fd) {
  char req[4096];
  size_t n = 0;
  struct timeval tv = {3, 0};
  setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof tv);
  setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof tv);
  while (n < sizeof req - 1) {
    ssize_t r = read(fd, req + n, sizeof req - 1 - n);
    if (r <= 0) break;
    n += r;
    req[n] = 0;
    if (strstr(req, "\r\n\r\n")) break;
  }
  req[n] = 0;
  char method[8] = "", target[256] = "";
  if (sscanf(req, "%7s %255s", method, target) != 2) return;
  char *query = strchr(target, '?');
  if (query) *query++ = 0; else query = "";
  int post = !strcmp(method, "POST"), get = !strcmp(method, "GET");
  struct buf b = {malloc(8192), 0, 8192};

  if (!strcmp(target, "/api/status") && get) {
    status_json(&b);
    respond_json(fd, &b);
  } else if (!strcmp(target, "/api/log") && get) {
    int size = klogctl(10, NULL, 0);                     /* SYSLOG_ACTION_SIZE_BUFFER */
    char *log = malloc(size > 0 ? size : 1);
    int got = size > 0 ? klogctl(3, log, size) : 0;      /* SYSLOG_ACTION_READ_ALL */
    if (got < 0) got = 0;
    size_t keep = got > 12000 ? 12000 : got;
    respond(fd, 200, "text/plain; charset=utf-8", log + got - keep, keep);
    free(log);
  } else if (!strcmp(target, "/api/bench") && get) {
    size_t jl = 0, tl = 0;
    char *j = bench_pid ? NULL : slurp(BENCH_JSON, &jl);
    char *t = slurp(BENCH_TEXT, &tl);
    put(&b, "{\"running\":%s,\"mode\":", bench_pid ? "true" : "false");
    put_str(&b, bench_mode);
    put(&b, ",\"elapsed_s\":%.0f,\"text\":", bench_pid ? now_s() - bench_start : 0.0);
    if (t) { t = realloc(t, tl + 1); t[tl] = 0; put_str(&b, t); } else put(&b, "\"\"");
    put(&b, ",\"result\":");
    if (j && jl) { put(&b, "%.*s", (int)jl, j); } else put(&b, "null");
    put(&b, "}");
    free(j); free(t);
    respond_json(fd, &b);
  } else if (!strcmp(target, "/api/bench") && post) {
    start_bench(strstr(query, "mode=full") ? "full" : "quick");
    put(&b, "{\"ok\":true}");
    respond_json(fd, &b);
  } else if (!strcmp(target, "/api/reboot") && post) {
    put(&b, "{\"ok\":%s}", arm_online ? "true" : "false");
    respond_json(fd, &b);
    if (arm_online) { sync(); arm_command(CMD_REBOOT, 0); }
  } else if (!strcmp(target, "/api/watchdog") && post) {
    arm_command(CMD_WATCHDOG, strstr(query, "on=1") != NULL);
    put(&b, "{\"ok\":true}");
    respond_json(fd, &b);
  } else if (!strcmp(target, "/api/clear") && post) {
    arm_command(CMD_CLEAR_MINMAX, 0);
    put(&b, "{\"ok\":true}");
    respond_json(fd, &b);
  } else if (get && target[0] == '/' && !strstr(target, "..")) {
    char path[300];
    snprintf(path, sizeof path, WWW_DIR "%s", strcmp(target, "/") ? target : "/index.html");
    size_t len;
    char *body = slurp(path, &len);
    if (body) respond(fd, 200, mime(path), body, len);
    else respond(fd, 404, "text/plain", "not found\n", 10);
    free(body);
  } else {
    respond(fd, 405, "text/plain", "method not allowed\n", 19);
  }
  free(b.p);
}

int main(void) {
  signal(SIGPIPE, SIG_IGN);
  if (mbox_open() == 0) {
    arm_read();
    if (armv.magic == ARM_MAGIC) rvb->cmd_seq = armv.cmd_ack;   /* no replay */
  }
  int s = socket(AF_INET, SOCK_STREAM, 0), one = 1;
  setsockopt(s, SOL_SOCKET, SO_REUSEADDR, &one, sizeof one);
  struct sockaddr_in a = {.sin_family = AF_INET, .sin_port = htons(80), .sin_addr.s_addr = htonl(INADDR_ANY)};
  if (s < 0 || bind(s, (struct sockaddr *)&a, sizeof a) || listen(s, 8)) { perror("port 80"); return 1; }
  double next = 0;
  for (;;) {
    double t = now_s();
    if (t >= next) {
      heartbeat();
      sample_cpu();
      arm_read();
      next = t + 1.0;
      if (bench_pid && waitpid(bench_pid, NULL, WNOHANG) == bench_pid) bench_pid = 0;
    }
    struct pollfd p = {s, POLLIN, 0};
    int ms = (int)((next - now_s()) * 1000);
    if (poll(&p, 1, ms > 0 ? ms : 0) > 0 && (p.revents & POLLIN)) {
      int c = accept(s, NULL, NULL);
      if (c >= 0) { handle(c); close(c); }
    }
  }
}
