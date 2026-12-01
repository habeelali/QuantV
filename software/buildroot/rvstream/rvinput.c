/* rvinput: keyboard and mouse from the PC stream viewer (scripts/rvview.py).
 * Listens on UDP 5005. Packets (big-endian):
 *   'K' down(1) keysym(4)            key press/release, X keysym
 *   'M' x(2) y(2) buttons(1)         absolute pointer, buttons bit0 left,
 *                                    bit1 middle, bit2 right, bit3/4 wheel
 * With an X display (:0) input goes in through XTEST; without one, keys go to
 * the Linux console through a uinput keyboard (mouse is ignored there).
 * Usage: rvinput [display] */
#include <X11/Xlib.h>
#include <X11/extensions/XTest.h>
#include <X11/keysym.h>
#include <arpa/inet.h>
#include <fcntl.h>
#include <linux/uinput.h>
#include <netinet/in.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/socket.h>
#include <unistd.h>

#define PORT 5005

static int uinput_fd = -1;

static void emit(int type, int code, int value) {
  struct input_event ev;
  memset(&ev, 0, sizeof(ev));
  ev.type = type;
  ev.code = code;
  ev.value = value;
  if (write(uinput_fd, &ev, sizeof(ev)) < 0) { /* best effort */ }
}

/* US layout: X keysym -> Linux key code (console fallback). */
static int keysym_to_key(KeySym k) {
  static const char *row_num = "1234567890", *shifted_num = "!@#$%^&*()";
  static const int num_keys[] = {KEY_1, KEY_2, KEY_3, KEY_4, KEY_5, KEY_6, KEY_7, KEY_8, KEY_9, KEY_0};
  static const int letters[] = {KEY_A, KEY_B, KEY_C, KEY_D, KEY_E, KEY_F, KEY_G, KEY_H, KEY_I,
                                KEY_J, KEY_K, KEY_L, KEY_M, KEY_N, KEY_O, KEY_P, KEY_Q, KEY_R,
                                KEY_S, KEY_T, KEY_U, KEY_V, KEY_W, KEY_X, KEY_Y, KEY_Z};
  if (k >= 'a' && k <= 'z') return letters[k - 'a'];
  if (k >= 'A' && k <= 'Z') return letters[k - 'A'];
  for (int i = 0; i < 10; i++)
    if (k == (KeySym)row_num[i] || k == (KeySym)shifted_num[i]) return num_keys[i];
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
    default:
      if (k >= XK_F1 && k <= XK_F12) return KEY_F1 + (int)(k - XK_F1);
      return -1;
  }
}

static void open_uinput(void) {
  uinput_fd = open("/dev/uinput", O_WRONLY | O_NONBLOCK);
  if (uinput_fd < 0) { perror("rvinput: /dev/uinput"); return; }
  ioctl(uinput_fd, UI_SET_EVBIT, EV_KEY);
  ioctl(uinput_fd, UI_SET_EVBIT, EV_SYN);
  for (int key = 1; key < 256; key++) ioctl(uinput_fd, UI_SET_KEYBIT, key);
  struct uinput_setup setup;
  memset(&setup, 0, sizeof(setup));
  setup.id.bustype = BUS_VIRTUAL;
  setup.id.vendor = 0x7232;
  setup.id.product = 0x0002;
  strcpy(setup.name, "rvinput keyboard");
  if (ioctl(uinput_fd, UI_DEV_SETUP, &setup) < 0 || ioctl(uinput_fd, UI_DEV_CREATE) < 0) {
    perror("rvinput: uinput setup");
    close(uinput_fd);
    uinput_fd = -1;
  }
}

int main(int argc, char **argv) {
  const char *name = argc > 1 ? argv[1] : ":0";
  Display *dpy = XOpenDisplay(name);
  int ev, er, maj, min;
  if (dpy && !XTestQueryExtension(dpy, &ev, &er, &maj, &min)) { XCloseDisplay(dpy); dpy = NULL; }
  if (!dpy) open_uinput();
  int s = socket(AF_INET, SOCK_DGRAM, 0);
  struct sockaddr_in addr;
  memset(&addr, 0, sizeof(addr));
  addr.sin_family = AF_INET;
  addr.sin_port = htons(PORT);
  addr.sin_addr.s_addr = htonl(INADDR_ANY);
  if (s < 0 || bind(s, (struct sockaddr *)&addr, sizeof(addr)) < 0) { perror("rvinput: bind"); return 1; }
  fprintf(stderr, "rvinput: UDP %d -> %s\n", PORT, dpy ? "X (XTEST)" : "console (uinput)");
  unsigned char p[16], buttons = 0;
  for (;;) {
    ssize_t n = recv(s, p, sizeof(p), 0);
    if (n == 6 && p[0] == 'K') {
      KeySym ks = ((KeySym)p[2] << 24) | ((KeySym)p[3] << 16) | ((KeySym)p[4] << 8) | p[5];
      if (dpy) {
        KeyCode kc = XKeysymToKeycode(dpy, ks);
        if (kc) { XTestFakeKeyEvent(dpy, kc, p[1] ? True : False, CurrentTime); XFlush(dpy); }
      } else if (uinput_fd >= 0) {
        int key = keysym_to_key(ks);
        if (key >= 0) { emit(EV_KEY, key, p[1] ? 1 : 0); emit(EV_SYN, SYN_REPORT, 0); }
      }
    } else if (n == 6 && p[0] == 'M' && dpy) {
      int x = (p[1] << 8) | p[2], y = (p[3] << 8) | p[4];
      XTestFakeMotionEvent(dpy, -1, x, y, CurrentTime);
      static const unsigned int map[3] = {1, 2, 3};
      for (int b = 0; b < 3; b++)
        if (((p[5] ^ buttons) >> b) & 1) XTestFakeButtonEvent(dpy, map[b], (p[5] >> b) & 1, CurrentTime);
      if (p[5] & 8) { XTestFakeButtonEvent(dpy, 4, True, CurrentTime); XTestFakeButtonEvent(dpy, 4, False, CurrentTime); }
      if (p[5] & 16) { XTestFakeButtonEvent(dpy, 5, True, CurrentTime); XTestFakeButtonEvent(dpy, 5, False, CurrentTime); }
      buttons = p[5] & 7;
      XFlush(dpy);
    }
  }
}
