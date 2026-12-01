/* rvbench: benchmark suite for the QuantV core, run under Linux on the
 * board.
 *
 * The pipeline, branch, memory-latency and atomic tests are hand-written
 * RV32 loops, so the numbers describe the core rather than the compiler:
 * each loop body repeats one instruction pattern 16 or 64 times and the
 * result is cycles per instruction (the clock comes from the device tree).
 * The bandwidth, kernel and CoreMark tests measure the whole system.
 *
 * Every test runs long enough for the 1 MHz timebase not to matter (0.2 s by
 * default) and keeps the best of three runs.
 *
 *   rvbench            all sections
 *   rvbench -q         shorter runs, no CoreMark
 *   rvbench -s mem     one section: pipe, branch, mem, atomic, kernel, coremark
 *   rvbench -o f.json  also write the results as JSON
 *
 * Build: riscv32 Buildroot gcc -O2 (scripts/build_board_apps.sh). */
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/syscall.h>
#include <sys/utsname.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

#define R4(x) x x x x
#define R16(x) R4(x) R4(x) R4(x) R4(x)
#define R64(x) R16(x) R16(x) R16(x) R16(x)

static double clock_hz = 50e6;
static double target = 0.2;      /* seconds per measurement */
static int color;
static FILE *json;
static int json_first = 1;
static const char *section_id = "";
static volatile uint32_t sink;

static double now(void) {
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return ts.tv_sec + ts.tv_nsec * 1e-9;
}

/* ------------------------------------------------------------------ output */

static const char *bold(void) { return color ? "\033[1m" : ""; }
static const char *dim(void) { return color ? "\033[2m" : ""; }
static const char *off(void) { return color ? "\033[0m" : ""; }

static void section(const char *id, const char *title, const char *cols) {
  section_id = id;
  printf("\n%s%-40s%s%s%s\n", bold(), title, off(), dim(), cols);
  printf("%s", off());
}

static void record(const char *name, double value, const char *unit) {
  if (!json) return;
  fprintf(json, "%s\n  {\"section\": \"%s\", \"name\": \"%s\", \"value\": %.4f, \"unit\": \"%s\"}",
          json_first ? "" : ",", section_id, name, value, unit);
  json_first = 0;
}

/* One row of a cycles/ns table; note is printed dimmed after the numbers. */
static void row_cyc(const char *name, double ns, const char *note) {
  double cyc = ns * clock_hz / 1e9;
  printf("  %-38s%9.2f %9.1f   %s%s%s\n", name, cyc, ns, dim(), note ? note : "", off());
  record(name, cyc, "cycles");
}

/* One row of a single-value table; the unit is in the section header. */
static void row_val(const char *name, double v, const char *unit, const char *fmt) {
  char buf[32];
  snprintf(buf, sizeof buf, fmt, v);
  printf("  %-38s%9s\n", name, buf);
  record(name, v, unit);
}

/* --------------------------------------------------------------- measuring */

typedef void (*kernel_t)(long n, void *arg);

/* Seconds per call of k(n) with n chosen so one run takes about `target`;
 * best of three runs. */
static double run(kernel_t k, void *arg, long *n_out) {
  long n = 16;
  double t;
  for (;;) {
    double t0 = now();
    k(n, arg);
    t = now() - t0;
    if (t >= target / 4 || n > (1L << 28)) break;
    n *= t > 0 ? (target / 4 / t > 8 ? 8 : 2) : 8;
  }
  n = (long)(n * (target / t)) + 1;
  double best = 1e30;
  for (int r = 0; r < 3; r++) {
    double t0 = now();
    k(n, arg);
    t = now() - t0;
    if (t < best) best = t;
  }
  *n_out = n;
  return best;
}

/* Nanoseconds per operation, where each of the n loop iterations does ops. */
static double ns_per_op(kernel_t k, void *arg, double ops) {
  long n;
  double t = run(k, arg, &n);
  return t * 1e9 / (n * ops);
}

/* ---------------------------------------------------------------- pipeline */

static void k_add_dep(long n, void *a) {
  (void)a; uint32_t x = 1, y = 3;
  __asm__ volatile("1:\n" R64("add %0,%0,%2\n") "addi %1,%1,-1\nbnez %1,1b\n"
                   : "+r"(x), "+r"(n) : "r"(y));
  sink = x;
}

static void k_add_ind(long n, void *a) {
  (void)a; uint32_t y = 3;
  __asm__ volatile("1:\n" R16("add t0,t0,%1\nadd t1,t1,%1\nadd t2,t2,%1\nadd t3,t3,%1\n")
                   "addi %0,%0,-1\nbnez %0,1b\n"
                   : "+r"(n) : "r"(y) : "t0", "t1", "t2", "t3");
}

static void k_shift_dep(long n, void *a) {
  (void)a; uint32_t x = 0x12345678;
  __asm__ volatile("1:\n" R64("srli %0,%0,1\n") "addi %1,%1,-1\nbnez %1,1b\n" : "+r"(x), "+r"(n));
  sink = x;
}

static void k_mul_dep(long n, void *a) {
  (void)a; uint32_t x = 3, y = 0x9e3779b9u;
  __asm__ volatile("1:\n" R64("mul %0,%0,%2\n") "addi %1,%1,-1\nbnez %1,1b\n"
                   : "+r"(x), "+r"(n) : "r"(y));
  sink = x;
}

static void k_mul_ind(long n, void *a) {
  (void)a; uint32_t y = 0x9e3779b9u;
  __asm__ volatile("1:\n" R16("mul t0,%1,%1\nmul t1,%1,%1\nmul t2,%1,%1\nmul t3,%1,%1\n")
                   "addi %0,%0,-1\nbnez %0,1b\n"
                   : "+r"(n) : "r"(y) : "t0", "t1", "t2", "t3");
}

static void k_mulh_dep(long n, void *a) {
  (void)a; uint32_t x = 0x7fffffff, y = 0x9e3779b9u;
  __asm__ volatile("1:\n" R64("mulh %0,%0,%2\naddi %0,%0,7\n") "addi %1,%1,-1\nbnez %1,1b\n"
                   : "+r"(x), "+r"(n) : "r"(y));
  sink = x;
}

static void k_div(long n, void *a) {
  uint32_t num = ((uint32_t *)a)[0], den = ((uint32_t *)a)[1];
  __asm__ volatile("1:\n" R16("divu t0,%1,%2\n") "addi %0,%0,-1\nbnez %0,1b\n"
                   : "+r"(n) : "r"(num), "r"(den) : "t0");
}

/* ----------------------------------------------------------------- branches */

static void k_taken(long n, void *a) {
  (void)a;
  __asm__ volatile("1:\n" R16("beq zero,zero,2f\n2:\n") "addi %0,%0,-1\nbnez %0,1b\n" : "+r"(n));
}

static void k_not_taken(long n, void *a) {
  (void)a;
  __asm__ volatile("1:\n" R16("bne zero,zero,2f\n2:\n") "addi %0,%0,-1\nbnez %0,1b\n" : "+r"(n));
}

/* xorshift32 each iteration, then a branch on bit 0 (mask 1: random, 50%
 * taken; mask 0: always taken). The not-taken path adds one instruction. */
static void k_branch_mask(long n, void *a) {
  uint32_t x = 0x2545f491u, mask = *(uint32_t *)a, c = 0;
  __asm__ volatile(
      "1:\n"
      "slli t0,%1,13\nxor %1,%1,t0\nsrli t0,%1,17\nxor %1,%1,t0\nslli t0,%1,5\nxor %1,%1,t0\n"
      "and t0,%1,%3\n"
      "beqz t0,2f\n"
      "addi %2,%2,1\n"
      "2:\n"
      "addi %0,%0,-1\nbnez %0,1b\n"
      : "+r"(n), "+r"(x), "+r"(c) : "r"(mask) : "t0");
  sink = c;
}

__asm__(".text\n.align 2\n.globl rvbench_leaf\n.type rvbench_leaf,@function\n"
        "rvbench_leaf:\nret\n.size rvbench_leaf,.-rvbench_leaf\n");

static void k_call(long n, void *a) {
  (void)a;
  __asm__ volatile("1:\n" R16("call rvbench_leaf\n") "addi %0,%0,-1\nbnez %0,1b\n"
                   : "+r"(n) : : "ra");
}

/* ------------------------------------------------------------------ memory */

/* Pointer chase: one dependent load per step through a random cycle of
 * 32-byte lines (one pointer per cache line). */
static void k_chase(long n, void *a) {
  uint32_t *p = a;
  __asm__ volatile("1:\n" R16("lw %0,0(%0)\n") "addi %1,%1,-1\nbnez %1,1b\n" : "+r"(p), "+r"(n));
  sink = (uint32_t)p;
}

static uint32_t *make_chain(size_t bytes) {
  size_t lines = bytes / 32;
  uint32_t *buf = aligned_alloc(4096, bytes);
  uint32_t *order = malloc(lines * sizeof *order);
  if (!buf || !order) { perror("alloc"); exit(1); }
  memset(buf, 0, bytes);
  for (size_t i = 0; i < lines; i++) order[i] = i;
  uint32_t s = 0x9e3779b9u;
  for (size_t i = lines - 1; i > 0; i--) {     /* Sattolo: one single cycle */
    s ^= s << 13; s ^= s >> 17; s ^= s << 5;
    size_t j = s % i;
    uint32_t t = order[i]; order[i] = order[j]; order[j] = t;
  }
  for (size_t i = 0; i < lines; i++)
    buf[order[i] * 8] = (uint32_t)(uintptr_t)&buf[order[(i + 1) % lines] * 8];
  free(order);
  return buf;
}

struct span { uint8_t *p; size_t bytes; };

static void k_read(long n, void *a) {
  struct span *s = a;
  for (long i = 0; i < n; i++) {
    uint8_t *p = s->p, *end = s->p + s->bytes;
    __asm__ volatile("1:\n"
                     "lw t0,0(%0)\nlw t1,4(%0)\nlw t2,8(%0)\nlw t3,12(%0)\n"
                     "lw t4,16(%0)\nlw t5,20(%0)\nlw t6,24(%0)\nlw t0,28(%0)\n"
                     "addi %0,%0,32\nbltu %0,%1,1b\n"
                     : "+r"(p) : "r"(end) : "t0", "t1", "t2", "t3", "t4", "t5", "t6", "memory");
  }
}

static void k_write(long n, void *a) {
  struct span *s = a;
  for (long i = 0; i < n; i++) {
    uint8_t *p = s->p, *end = s->p + s->bytes;
    __asm__ volatile("1:\n"
                     "sw zero,0(%0)\nsw zero,4(%0)\nsw zero,8(%0)\nsw zero,12(%0)\n"
                     "sw zero,16(%0)\nsw zero,20(%0)\nsw zero,24(%0)\nsw zero,28(%0)\n"
                     "addi %0,%0,32\nbltu %0,%1,1b\n"
                     : "+r"(p) : "r"(end) : "memory");
  }
}

static void k_memcpy(long n, void *a) {
  struct span *s = a;
  for (long i = 0; i < n; i++) memcpy(s->p + s->bytes, s->p, s->bytes);
}

static void k_memset(long n, void *a) {
  struct span *s = a;
  for (long i = 0; i < n; i++) memset(s->p, (int)i, s->bytes);
}

/* A load that reads the word just stored (the core has no store-to-load
 * forwarding: the load waits for the store buffer to drain that entry). */
static void k_store_load(long n, void *a) {
  uint32_t v = 1;
  __asm__ volatile("1:\n" R16("sw %0,0(%2)\nlw %0,0(%2)\n") "addi %1,%1,-1\nbnez %1,1b\n"
                   : "+r"(v), "+r"(n) : "r"(a) : "memory");
}

/* ----------------------------------------------------------------- atomics */

static void k_amoadd(long n, void *a) {
  uint32_t one = 1;
  __asm__ volatile("1:\n" R16("amoadd.w zero,%2,(%1)\n") "addi %0,%0,-1\nbnez %0,1b\n"
                   : "+r"(n) : "r"(a), "r"(one) : "memory");
}

static void k_lrsc(long n, void *a) {
  __asm__ volatile("1:\n"
                   R4("2:\nlr.w t0,(%1)\naddi t0,t0,1\nsc.w t1,t0,(%1)\nbnez t1,2b\n")
                   "addi %0,%0,-1\nbnez %0,1b\n"
                   : "+r"(n) : "r"(a) : "t0", "t1", "memory");
}

/* ------------------------------------------------------------------ kernel */

static void k_syscall(long n, void *a) {
  (void)a;
  for (long i = 0; i < n; i++) syscall(SYS_getppid);
}

static int pipe_ab[2], pipe_ba[2];

static void k_pingpong(long n, void *a) {
  (void)a; char c = 0;
  for (long i = 0; i < n; i++) {
    if (write(pipe_ab[1], &c, 1) != 1 || read(pipe_ba[0], &c, 1) != 1) { perror("pipe"); exit(1); }
  }
}

static void k_fork(long n, void *a) {
  (void)a;
  for (long i = 0; i < n; i++) {
    pid_t p = fork();
    if (p == 0) _exit(0);
    waitpid(p, NULL, 0);
  }
}

/* One page fault per 4 KiB page of a fresh anonymous mapping. */
static void k_fault(long n, void *a) {
  size_t pages = *(size_t *)a;
  for (long i = 0; i < n; i++) {
    uint8_t *m = mmap(NULL, pages * 4096, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    if (m == MAP_FAILED) { perror("mmap"); exit(1); }
    for (size_t p = 0; p < pages; p++) m[p * 4096] = 1;
    munmap(m, pages * 4096);
  }
}

/* --------------------------------------------------------------- sections */

static void pipe_section(void) {
  section("pipe", "Pipeline", "   cycles     ns/op");
  double add_dep = ns_per_op(k_add_dep, NULL, 64);
  double add_ind = ns_per_op(k_add_ind, NULL, 64);
  char note[64];
  row_cyc("add, dependent chain", add_dep, "latency");
  snprintf(note, sizeof note, "IPC %.2f", 1e9 / clock_hz / add_ind);
  row_cyc("add, 4 independent chains", add_ind, note);
  row_cyc("srli, dependent chain", ns_per_op(k_shift_dep, NULL, 64), "latency");
  row_cyc("mul, dependent chain", ns_per_op(k_mul_dep, NULL, 64), "latency");
  double mul_ind = ns_per_op(k_mul_ind, NULL, 64);
  snprintf(note, sizeof note, "IPC %.2f", 1e9 / clock_hz / mul_ind);
  row_cyc("mul, 4 independent", mul_ind, note);
  row_cyc("mulh + addi, dependent pair", ns_per_op(k_mulh_dep, NULL, 64), "latency of the pair");
  uint32_t full[2] = {0xfffffff1u, 7}, small[2] = {100, 7};
  row_cyc("divu, 32-bit dividend", ns_per_op(k_div, full, 16), "occupancy");
  row_cyc("divu, 7-bit dividend", ns_per_op(k_div, small, 16), "occupancy, early out");
}

static void branch_section(void) {
  section("branch", "Branches", "   cycles     ns/op");
  row_cyc("taken, predicted", ns_per_op(k_taken, NULL, 16), "per branch");
  row_cyc("not taken", ns_per_op(k_not_taken, NULL, 16), "per branch");
  uint32_t m0 = 0, m1 = 1;
  double pred = ns_per_op(k_branch_mask, &m0, 1);
  double rnd = ns_per_op(k_branch_mask, &m1, 1);
  row_cyc("data branch, always taken", pred, "per loop iteration");
  row_cyc("data branch, random 50%", rnd, "per loop iteration");
  /* Random adds half an addi and about half a mispredict per iteration. */
  double penalty = ((rnd - pred) * clock_hz / 1e9 - 0.5) / 0.5;
  printf("  %-38s%9.1f %9s   %sestimate from the two rows above%s\n",
         "mispredict penalty", penalty, "", dim(), off());
  record("mispredict penalty", penalty, "cycles");
  row_cyc("call + return", ns_per_op(k_call, NULL, 16), "no return-address stack");
}

/* Memory tests run on PLACEMENTS buffers allocated together, so they sit on
 * different physical pages. The caches are physically indexed and direct
 * mapped, and the D-cache's same-cycle hit needs a correct address hint whose
 * bit 12 comes from the virtual address; so results depend on where Linux
 * puts the pages. Both the best and the worst placement are reported. */
#define PLACEMENTS 4

static void mem_section(void) {
  section("mem", "Load latency by working set", "  best cycles  worst");
  static const size_t sizes[] = {2 << 10, 4 << 10, 8 << 10, 16 << 10, 32 << 10, 64 << 10,
                                 256 << 10, 1 << 20, 4 << 20};
  for (unsigned i = 0; i < sizeof sizes / sizeof *sizes; i++) {
    uint32_t *c[PLACEMENTS];
    double lo = 1e30, hi = 0;
    for (int k = 0; k < PLACEMENTS; k++) c[k] = make_chain(sizes[i]);
    for (int k = 0; k < PLACEMENTS; k++) {
      double v = ns_per_op(k_chase, c[k], 16) * clock_hz / 1e9;
      if (v < lo) lo = v;
      if (v > hi) hi = v;
    }
    for (int k = 0; k < PLACEMENTS; k++) free(c[k]);
    char name[16], bar[32], key[48];
    if (sizes[i] >= (1 << 20)) snprintf(name, sizeof name, "%u MiB", (unsigned)(sizes[i] >> 20));
    else snprintf(name, sizeof name, "%u KiB", (unsigned)(sizes[i] >> 10));
    /* Bar length is log2(cycles) x 3: 2 cycles is 3 marks, 128 is 21. */
    int w = (int)(3 * log2(lo > 1 ? lo : 1) + 0.5);
    if (w < 1) w = 1;
    if (w > 24) w = 24;
    memset(bar, '#', w); bar[w] = 0;
    printf("  %8s    %-26s%9.2f %9.2f\n", name, bar, lo, hi);
    snprintf(key, sizeof key, "load latency %s, best", name);
    record(key, lo, "cycles");
    snprintf(key, sizeof key, "load latency %s, worst", name);
    record(key, hi, "cycles");
  }
  printf("  %sL1 D$ 8 KiB, D-TLB 8 entries (32 KiB reach), then DDR3. Best and worst of%s\n", dim(), off());
  printf("  %s%d page placements: physically indexed, direct-mapped caches.%s\n", dim(), PLACEMENTS, off());

  section("mem", "Bandwidth", "    best MB/s  worst");
  static const size_t bw_sizes[] = {4 << 10, 4 << 20};
  for (unsigned i = 0; i < 2; i++) {
    struct span sp[PLACEMENTS];
    for (int k = 0; k < PLACEMENTS; k++) {
      sp[k].p = aligned_alloc(4096, 2 * bw_sizes[i]);
      sp[k].bytes = bw_sizes[i];
      if (!sp[k].p) { perror("alloc"); exit(1); }
      memset(sp[k].p, 1, 2 * sp[k].bytes);
    }
    const char *where = i == 0 ? "4 KiB, in L1" : "4 MiB, DDR3";
    struct { const char *what; kernel_t k; } t[] = {
      {"read (lw x8 per line)", k_read}, {"write (sw x8 per line)", k_write},
      {"memcpy (libc)", k_memcpy}, {"memset (libc)", k_memset}};
    for (unsigned j = 0; j < 4; j++) {
      double lo = 1e30, hi = 0;
      for (int k = 0; k < PLACEMENTS; k++) {
        long n;
        double secs = run(t[j].k, &sp[k], &n), mbs = n * (double)sp[k].bytes / secs / 1e6;
        if (mbs < lo) lo = mbs;
        if (mbs > hi) hi = mbs;
      }
      char name[64], key[80];
      snprintf(name, sizeof name, "%s, %s", t[j].what, where);
      printf("  %-38s%9.1f %9.1f\n", name, hi, lo);
      snprintf(key, sizeof key, "%s, best", name);
      record(key, hi, "MB/s");
      snprintf(key, sizeof key, "%s, worst", name);
      record(key, lo, "MB/s");
    }
    for (int k = 0; k < PLACEMENTS; k++) free(sp[k].p);
  }

  section("mem", "Store to load", "   cycles     ns/op");
  uint32_t *w = aligned_alloc(64, 64);
  row_cyc("sw then lw, same word", ns_per_op(k_store_load, w, 16), "per pair, no forwarding");
  free(w);
}

static void atomic_section(void) {
  section("atomic", "Atomics, uncontended", "   cycles     ns/op");
  uint32_t *w = aligned_alloc(64, 64);
  *w = 0;
  row_cyc("amoadd.w", ns_per_op(k_amoadd, w, 16), "throughput");
  row_cyc("lr.w / addi / sc.w loop", ns_per_op(k_lrsc, w, 4), "per increment");
  free(w);
}

static void kernel_section(void) {
  section("kernel", "Linux", "                  us");
  long n;
  double t = run(k_syscall, NULL, &n);
  row_val("system call (getppid)", t * 1e6 / n, "us", "%.2f");

  if (pipe(pipe_ab) || pipe(pipe_ba)) { perror("pipe"); exit(1); }
  pid_t child = fork();
  if (child == 0) {
    /* Keep only the child's ends, so closing the parent's ends gives EOF. */
    close(pipe_ab[1]); close(pipe_ba[0]);
    char c;
    while (read(pipe_ab[0], &c, 1) == 1) if (write(pipe_ba[1], &c, 1) != 1) break;
    _exit(0);
  }
  close(pipe_ab[0]); close(pipe_ba[1]);
  t = run(k_pingpong, NULL, &n);
  row_val("pipe round trip, 2 processes", t * 1e6 / n, "us", "%.1f");
  close(pipe_ab[1]); close(pipe_ba[0]);
  waitpid(child, NULL, 0);

  double save = target;
  target = save * 2;
  t = run(k_fork, NULL, &n);
  row_val("fork + exit + wait", t * 1e6 / n, "us", "%.0f");
  size_t pages = 256;
  t = run(k_fault, &pages, &n);
  row_val("page fault, anonymous 4 KiB", t * 1e6 / (n * (double)pages), "us", "%.1f");
  target = save;
}

/* CoreMark (EEMBC), built by scripts/build_board_apps.sh, if it is installed. */
static void coremark_section(const char *self) {
  char path[512] = "";
  const char *candidates[] = {"/usr/bin/coremark", NULL};
  const char *slash = strrchr(self, '/');
  char local[512];
  if (slash) {
    snprintf(local, sizeof local, "%.*s/coremark", (int)(slash - self), self);
    if (access(local, X_OK) == 0) snprintf(path, sizeof path, "%s", local);
  }
  for (int i = 0; !path[0] && candidates[i]; i++)
    if (access(candidates[i], X_OK) == 0) snprintf(path, sizeof path, "%s", candidates[i]);
  section("coremark", "CoreMark", "");
  if (!path[0]) { printf("  %snot installed (scripts/build_board_apps.sh)%s\n", dim(), off()); return; }
  printf("  %srunning %s, about 20 s%s\n", dim(), path, off());
  fflush(stdout);
  char cmd[600];
  snprintf(cmd, sizeof cmd, "%s 0x0 0x0 0x66 0 7 1 2000 2>&1", path);
  FILE *f = popen(cmd, "r");
  if (!f) { perror("popen"); return; }
  char line[256];
  double ips = 0;
  int valid = 0;
  while (fgets(line, sizeof line, f)) {
    if (sscanf(line, "Iterations/Sec : %lf", &ips) == 1) continue;
    if (strstr(line, "Correct operation validated")) valid = 1;
  }
  pclose(f);
  if (ips <= 0) { printf("  %sno result%s\n", dim(), off()); return; }
  row_val("iterations per second", ips, "iter/s", "%.2f");
  row_val("CoreMark/MHz", ips / (clock_hz / 1e6), "CoreMark/MHz", "%.3f");
  if (!valid) printf("  %svalidation line missing: not a valid CoreMark result%s\n", dim(), off());
}

/* ------------------------------------------------------------------- main */

static void read_dt_clock(void) {
  FILE *f = fopen("/proc/device-tree/cpus/cpu@0/clock-frequency", "rb");
  unsigned char b[4];
  if (f && fread(b, 1, 4, f) == 4) clock_hz = (double)((uint32_t)b[0] << 24 | b[1] << 16 | b[2] << 8 | b[3]);
  if (f) fclose(f);
}

static void header(void) {
  char core[64] = "rv32", isa[64] = "rv32ima";
  FILE *f = fopen("/proc/device-tree/cpus/cpu@0/compatible", "rb");
  if (f) {
    size_t n = fread(core, 1, sizeof core - 1, f);
    core[n] = 0;
    fclose(f);
  }
  if (!strcmp(core, "quantv,rv32-ooo")) strcpy(core, "QuantV, out-of-order");
  else strcpy(core, "QuantV");
  f = fopen("/proc/cpuinfo", "r");
  char line[128];
  while (f && fgets(line, sizeof line, f))
    if (sscanf(line, "isa : %63s", isa) == 1) break;
  if (f) fclose(f);
  struct utsname u;
  uname(&u);
  /* The board has no RTC: leave the date out unless the clock was set. */
  time_t t = time(NULL);
  char date[32] = "";
  if (t > 1700000000) strftime(date, sizeof date, "%Y-%m-%d %H:%M, ", localtime(&t));
  printf("%srvbench%s  %s, %s, %.0f MHz\n", bold(), off(), core, isa, clock_hz / 1e6);
  char load[16] = "?";
  FILE *la = fopen("/proc/loadavg", "r");
  if (la) { if (fscanf(la, "%15s", load) != 1) strcpy(load, "?"); fclose(la); }
  printf("%sLinux %s, %s%.2f s per test, best of 3, load %s%s\n", dim(), u.release, date, target, load, off());
  if (json) fprintf(json, "{\n\"core\": \"%s\", \"isa\": \"%s\", \"clock_hz\": %.0f, \"kernel\": \"%s\", \"date\": \"%s\",\n\"results\": [",
                    core, isa, clock_hz, u.release, date);
}

int main(int argc, char **argv) {
  const char *only = NULL, *json_path = NULL;
  int quick = 0;
  for (int i = 1; i < argc; i++) {
    if (!strcmp(argv[i], "-q")) quick = 1;
    else if (!strcmp(argv[i], "-s") && i + 1 < argc) only = argv[++i];
    else if (!strcmp(argv[i], "-o") && i + 1 < argc) json_path = argv[++i];
    else {
      fprintf(stderr, "usage: rvbench [-q] [-s pipe|branch|mem|atomic|kernel|coremark] [-o file.json]\n");
      return 2;
    }
  }
  if (quick) target = 0.05;
  color = isatty(1);
  setvbuf(stdout, NULL, _IOLBF, 0);
  if (json_path && !(json = fopen(json_path, "w"))) { perror(json_path); return 1; }
  read_dt_clock();
  header();
  struct { const char *id; void (*fn)(void); } s[] = {
    {"pipe", pipe_section}, {"branch", branch_section}, {"mem", mem_section},
    {"atomic", atomic_section}, {"kernel", kernel_section}};
  for (unsigned i = 0; i < sizeof s / sizeof *s; i++)
    if (!only || !strcmp(only, s[i].id)) s[i].fn();
  if ((!only && !quick) || (only && !strcmp(only, "coremark"))) coremark_section(argv[0]);
  printf("\n");
  if (json) { fprintf(json, "\n]}\n"); fclose(json); }
  return 0;
}
