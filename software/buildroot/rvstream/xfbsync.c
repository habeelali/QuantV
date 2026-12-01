/* xfbsync: mirror an X screen (Xvfb :0, 16 bpp) into /dev/fb0, copying only
 * the rectangles X reports as damaged. The FPGA framebuffer streamer
 * (rtl/rv32_fb_stream.vhd) sends /dev/fb0 to the PC, so this is the only CPU
 * work the display costs: one shared-memory copy per changed area, no polling,
 * no encoding and no network stack.
 * Usage: xfbsync [display] [fbdev]   (defaults :0 and /dev/fb0) */
#include <X11/Xlib.h>
#include <X11/Xutil.h>
#include <X11/extensions/XShm.h>
#include <X11/extensions/Xdamage.h>
#include <X11/extensions/Xfixes.h>
#include <fcntl.h>
#include <linux/fb.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/ipc.h>
#include <sys/mman.h>
#include <sys/shm.h>
#include <time.h>
#include <unistd.h>

static void pause_ms(int ms) {
  struct timespec ts = {ms / 1000, (ms % 1000) * 1000000L};
  nanosleep(&ts, NULL);
}

int main(int argc, char **argv) {
  const char *name = argc > 1 ? argv[1] : ":0";
  const char *dev = argc > 2 ? argv[2] : "/dev/fb0";
  int fd = open(dev, O_RDWR);
  if (fd < 0) { perror(dev); return 1; }
  struct fb_var_screeninfo var;
  struct fb_fix_screeninfo fix;
  if (ioctl(fd, FBIOGET_VSCREENINFO, &var) < 0 || ioctl(fd, FBIOGET_FSCREENINFO, &fix) < 0) {
    perror("xfbsync: FBIOGET"); return 1;
  }
  const int bpp = (int)var.bits_per_pixel / 8, stride = (int)fix.line_length;
  uint8_t *fb = mmap(NULL, (size_t)stride * var.yres, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
  if (fb == MAP_FAILED) { perror("xfbsync: mmap"); return 1; }

  Display *dpy = NULL;
  for (int i = 0; i < 120 && !(dpy = XOpenDisplay(name)); i++) pause_ms(1000);
  if (!dpy) { fprintf(stderr, "xfbsync: cannot open display %s\n", name); return 1; }
  int scr = DefaultScreen(dpy);
  Window root = RootWindow(dpy, scr);
  int depth = DefaultDepth(dpy, scr);
  const int w = DisplayWidth(dpy, scr) < (int)var.xres ? DisplayWidth(dpy, scr) : (int)var.xres;
  const int h = DisplayHeight(dpy, scr) < (int)var.yres ? DisplayHeight(dpy, scr) : (int)var.yres;
  int ev_base, err_base, fx_ev, fx_err;
  if (!XShmQueryExtension(dpy) || !XDamageQueryExtension(dpy, &ev_base, &err_base) ||
      !XFixesQueryExtension(dpy, &fx_ev, &fx_err)) {
    fprintf(stderr, "xfbsync: X server lacks MIT-SHM, DAMAGE or XFIXES\n"); return 1;
  }
  XShmSegmentInfo shm;
  XImage *img = XShmCreateImage(dpy, DefaultVisual(dpy, scr), depth, ZPixmap, NULL, &shm, w, h);
  if (!img || img->bits_per_pixel / 8 != bpp) {
    fprintf(stderr, "xfbsync: X depth %d does not match the %d bpp framebuffer\n", depth, bpp * 8); return 1;
  }
  shm.shmid = shmget(IPC_PRIVATE, (size_t)img->bytes_per_line * h, IPC_CREAT | 0600);
  shm.shmaddr = img->data = shmat(shm.shmid, NULL, 0);
  shm.readOnly = False;
  if (shm.shmid < 0 || shm.shmaddr == (char *)-1 || !XShmAttach(dpy, &shm)) {
    fprintf(stderr, "xfbsync: shared memory setup failed\n"); return 1;
  }
  XSync(dpy, False);
  shmctl(shm.shmid, IPC_RMID, NULL);

  Damage damage = XDamageCreate(dpy, root, XDamageReportNonEmpty);
  XserverRegion region = XFixesCreateRegion(dpy, NULL, 0);
  fprintf(stderr, "xfbsync: %s %dx%d -> %s\n", name, w, h, dev);
  XRectangle all = {0, 0, (unsigned short)w, (unsigned short)h};
  XRectangle *rects = &all;
  int count = 1;
  for (;;) {
    for (int i = 0; i < count; i++) {
      int x = rects[i].x, y = rects[i].y, rw = rects[i].width, rh = rects[i].height;
      if (x < 0) { rw += x; x = 0; }
      if (y < 0) { rh += y; y = 0; }
      if (x + rw > w) rw = w - x;
      if (y + rh > h) rh = h - y;
      if (rw <= 0 || rh <= 0) continue;
      /* Fetch just this rectangle: rows land packed at the image's pitch. */
      img->width = rw;
      img->height = rh;
      img->bytes_per_line = (rw * bpp + 3) & ~3;
      if (!XShmGetImage(dpy, root, img, x, y, AllPlanes)) continue;
      for (int row = 0; row < rh; row++)
        memcpy(fb + (size_t)(y + row) * stride + (size_t)x * bpp,
               img->data + (size_t)row * img->bytes_per_line, (size_t)rw * bpp);
    }
    if (rects != &all) XFree(rects);
    /* Wait for damage, then let a burst of drawing settle for 15 ms. */
    XEvent ev;
    do XNextEvent(dpy, &ev); while (ev.type != ev_base + XDamageNotify);
    pause_ms(15);
    while (XPending(dpy)) XNextEvent(dpy, &ev);
    XDamageSubtract(dpy, damage, None, region);
    rects = XFixesFetchRegion(dpy, region, &count);
    if (!rects) { rects = &all; count = 1; }
  }
}
