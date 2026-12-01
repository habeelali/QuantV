/* fbvnc: serve the Linux framebuffer (/dev/fb0) over VNC with libvncserver,
 * and feed VNC keyboard input back to Linux through uinput.
 *
 * The framebuffer is a DDR region described as simple-framebuffer in the board
 * DT (no display hardware). Changed 32x32 tiles are found by comparing the
 * framebuffer with a shadow copy, so an idle screen costs no network traffic.
 * The scan runs only while a viewer is connected and at most every SCAN_MS;
 * all pending VNC messages are handled before each scan, so a burst of pointer
 * events cannot queue key presses behind full-screen scans.
 * Usage: fbvnc [fbdev] (default /dev/fb0), listens on TCP 5901 (the X desktop
 * served by x11vnc takes 5900). */
#include <errno.h>
#include <fcntl.h>
#include <linux/fb.h>
#include <linux/uinput.h>
#include <rfb/keysym.h>
#include <rfb/rfb.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <time.h>
#include <unistd.h>

#define TILE 32
#define SCAN_MS 200

static long long now_ms(void) {
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return (long long)ts.tv_sec * 1000 + ts.tv_nsec / 1000000;
}

static int uinput_fd = -1;

static void emit(int type, int code, int value) {
  struct input_event ev;
  memset(&ev, 0, sizeof(ev));
  ev.type = type;
  ev.code = code;
  ev.value = value;
  if (write(uinput_fd, &ev, sizeof(ev)) < 0) { /* best effort */ }
}

/* US layout: X11 keysym -> Linux key code. Shifted symbols map to the key that
 * produces them; the client sends Shift itself. */
static int keysym_to_key(rfbKeySym k) {
  static const char *row_num = "1234567890";
  static const int num_keys[] = {KEY_1, KEY_2, KEY_3, KEY_4, KEY_5, KEY_6, KEY_7, KEY_8, KEY_9, KEY_0};
  static const char *shifted_num = "!@#$%^&*()";
  static const int letters[] = {KEY_A, KEY_B, KEY_C, KEY_D, KEY_E, KEY_F, KEY_G, KEY_H, KEY_I,
                                KEY_J, KEY_K, KEY_L, KEY_M, KEY_N, KEY_O, KEY_P, KEY_Q, KEY_R,
                                KEY_S, KEY_T, KEY_U, KEY_V, KEY_W, KEY_X, KEY_Y, KEY_Z};
  if (k >= 'a' && k <= 'z') return letters[k - 'a'];
  if (k >= 'A' && k <= 'Z') return letters[k - 'A'];
  for (int i = 0; i < 10; i++)
    if (k == (rfbKeySym)row_num[i] || k == (rfbKeySym)shifted_num[i]) return num_keys[i];
  switch (k) {
    case ' ': return KEY_SPACE;
    case '-': case '_': return KEY_MINUS;
    case '=': case '+': return KEY_EQUAL;
    case '[': case '{': return KEY_LEFTBRACE;
    case ']': case '}': return KEY_RIGHTBRACE;
    case '\\': case '|': return KEY_BACKSLASH;
    case ';': case ':': return KEY_SEMICOLON;
    case '\'': case '"': return KEY_APOSTROPHE;
    case '`': case '~': return KEY_GRAVE;
    case ',': case '<': return KEY_COMMA;
    case '.': case '>': return KEY_DOT;
    case '/': case '?': return KEY_SLASH;
    case XK_Return: case XK_KP_Enter: return KEY_ENTER;
    case XK_BackSpace: return KEY_BACKSPACE;
    case XK_Tab: return KEY_TAB;
    case XK_Escape: return KEY_ESC;
    case XK_Delete: return KEY_DELETE;
    case XK_Insert: return KEY_INSERT;
    case XK_Home: return KEY_HOME;
    case XK_End: return KEY_END;
    case XK_Page_Up: return KEY_PAGEUP;
    case XK_Page_Down: return KEY_PAGEDOWN;
    case XK_Left: return KEY_LEFT;
    case XK_Right: return KEY_RIGHT;
    case XK_Up: return KEY_UP;
    case XK_Down: return KEY_DOWN;
    case XK_Shift_L: return KEY_LEFTSHIFT;
    case XK_Shift_R: return KEY_RIGHTSHIFT;
    case XK_Control_L: return KEY_LEFTCTRL;
    case XK_Control_R: return KEY_RIGHTCTRL;
    case XK_Alt_L: return KEY_LEFTALT;
    case XK_Alt_R: return KEY_RIGHTALT;
    case XK_Caps_Lock: return KEY_CAPSLOCK;
    default:
      if (k >= XK_F1 && k <= XK_F10) return KEY_F1 + (int)(k - XK_F1);
      return -1;
  }
}

static void on_key(rfbBool down, rfbKeySym k, rfbClientPtr cl) {
  (void)cl;
  int key = keysym_to_key(k);
  if (uinput_fd < 0 || key < 0) return;
  emit(EV_KEY, key, down ? 1 : 0);
  emit(EV_SYN, SYN_REPORT, 0);
}

static void open_uinput(void) {
  uinput_fd = open("/dev/uinput", O_WRONLY | O_NONBLOCK);
  if (uinput_fd < 0) { perror("fbvnc: /dev/uinput (keyboard disabled)"); return; }
  ioctl(uinput_fd, UI_SET_EVBIT, EV_KEY);
  ioctl(uinput_fd, UI_SET_EVBIT, EV_SYN);
  for (int key = 1; key < 256; key++) ioctl(uinput_fd, UI_SET_KEYBIT, key);
  struct uinput_setup setup;
  memset(&setup, 0, sizeof(setup));
  setup.id.bustype = BUS_VIRTUAL;
  setup.id.vendor = 0x7232;
  setup.id.product = 0x0001;
  strcpy(setup.name, "fbvnc keyboard");
  if (ioctl(uinput_fd, UI_DEV_SETUP, &setup) < 0 || ioctl(uinput_fd, UI_DEV_CREATE) < 0) {
    perror("fbvnc: uinput setup (keyboard disabled)");
    close(uinput_fd);
    uinput_fd = -1;
  }
}

int main(int argc, char **argv) {
  const char *dev = argc > 1 ? argv[1] : "/dev/fb0";
  int fd = open(dev, O_RDONLY);
  if (fd < 0) { perror(dev); return 1; }
  struct fb_var_screeninfo var;
  struct fb_fix_screeninfo fix;
  if (ioctl(fd, FBIOGET_VSCREENINFO, &var) < 0 || ioctl(fd, FBIOGET_FSCREENINFO, &fix) < 0) {
    perror("fbvnc: FBIOGET"); return 1;
  }
  if (var.bits_per_pixel != 16 && var.bits_per_pixel != 32) {
    fprintf(stderr, "fbvnc: unsupported %u bpp\n", var.bits_per_pixel); return 1;
  }
  const int w = (int)var.xres, h = (int)var.yres, bpp = (int)var.bits_per_pixel / 8;
  const int stride = (int)fix.line_length;
  uint8_t *fb = mmap(NULL, (size_t)stride * h, PROT_READ, MAP_SHARED, fd, 0);
  if (fb == MAP_FAILED) { perror("fbvnc: mmap"); return 1; }

  rfbScreenInfoPtr screen = rfbGetScreen(&argc, argv, w, h, 8, 3, bpp);
  if (!screen) return 1;
  rfbPixelFormat *pf = &screen->serverFormat;
  pf->redShift = (uint8_t)var.red.offset;   pf->redMax = (uint16_t)((1 << var.red.length) - 1);
  pf->greenShift = (uint8_t)var.green.offset; pf->greenMax = (uint16_t)((1 << var.green.length) - 1);
  pf->blueShift = (uint8_t)var.blue.offset;  pf->blueMax = (uint16_t)((1 << var.blue.length) - 1);
  screen->desktopName = "RV32 VHDL core";
  screen->alwaysShared = TRUE;
  screen->kbdAddEvent = on_key;
  uint8_t *shadow = calloc((size_t)w * h, (size_t)bpp);
  if (!shadow) return 1;
  screen->frameBuffer = (char *)shadow;
  screen->port = 5901;
  screen->ipv6port = 5901;
  rfbInitServer(screen);
  open_uinput();
  fprintf(stderr, "fbvnc: %dx%d %d bpp on port %d\n", w, h, bpp * 8, screen->port);

  const int row_bytes = w * bpp;
  long long last_scan = 0;
  while (rfbIsActive(screen)) {
    /* Wait up to 50 ms for input, then drain everything already queued. */
    rfbProcessEvents(screen, 50000);
    while (rfbProcessEvents(screen, 0)) {}
    if (!screen->clientHead || now_ms() - last_scan < SCAN_MS) continue;
    last_scan = now_ms();
    for (int ty = 0; ty < h; ty += TILE) {
      const int th = ty + TILE > h ? h - ty : TILE;
      for (int tx = 0; tx < w; tx += TILE) {
        const int tw = tx + TILE > w ? w - tx : TILE;
        int changed = 0;
        for (int y = ty; y < ty + th; y++) {
          uint8_t *src = fb + (size_t)y * stride + (size_t)tx * bpp;
          uint8_t *dst = shadow + (size_t)y * row_bytes + (size_t)tx * bpp;
          if (memcmp(src, dst, (size_t)tw * bpp)) { memcpy(dst, src, (size_t)tw * bpp); changed = 1; }
        }
        if (changed) rfbMarkRectAsModified(screen, tx, ty, tx + tw, ty + th);
      }
    }
  }
  return 0;
}
