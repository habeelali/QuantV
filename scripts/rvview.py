"""Viewer for the FPGA framebuffer stream (rtl/rv32_fb_stream.vhd).

Usage: python scripts/rvview.py [BOARD_IP] [--fps N] [--scale S]
       (default 10.10.10.2, 12 fps, scale 1; e.g. --scale 0.5 for a small window)

Sends a subscription ("RVFB" + frame period in ms, big-endian) to UDP 5004
on the board once a second; the Ethernet block in the FPGA replies to this
socket with one UDP packet per display line, read straight from DDR.
Keyboard and mouse go back to rvinput on the board (UDP 5005).
Needs numpy and Pillow; tkinter ships with Python on Windows.
"""
import argparse, socket, struct, sys, threading, time
import tkinter as tk
import numpy as np
from PIL import Image, ImageTk

HDR = 10  # frame, line, width, height, format (big-endian 16-bit each)

# RGB565 -> RGB888 for every 16-bit value: one table lookup per pixel.
_v = np.arange(65536, dtype=np.uint32)
RGB_LUT = np.stack([((_v >> 11) & 0x1F) * 255 // 31, ((_v >> 5) & 0x3F) * 255 // 63,
                    (_v & 0x1F) * 255 // 31], axis=1).astype(np.uint8)


class Stream:
    def __init__(self, board, fps):
        self.board = board
        self.period = max(1, round(1000 / fps))
        self.sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        self.sock.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, 8 << 20)
        if hasattr(socket, 'SIO_UDP_CONNRESET'):
            # The board's Linux answers the subscription with ICMP port
            # unreachable; without this Windows turns that into recv errors.
            self.sock.ioctl(socket.SIO_UDP_CONNRESET, False)
        self.sock.bind(('0.0.0.0', 0))
        self.sock.settimeout(0.5)
        self.width, self.height = 640, 480
        self.pixels = np.zeros((self.height, self.width), dtype='<u2')
        self.lock = threading.Lock()
        self.frames = self.lines = self.lost = 0
        self.last_frame = None
        self.dirty = False
        self.alive = True

    def subscribe_loop(self):
        while self.alive:
            try:
                self.sock.sendto(b'RVFB' + struct.pack('>H', self.period), (self.board, 5004))
            except OSError:
                pass
            time.sleep(1)

    def receive_loop(self):
        buf = bytearray(2048)
        expect = None
        while self.alive:
            try:
                n, _ = self.sock.recvfrom_into(buf)
            except (socket.timeout, ConnectionResetError):
                continue
            if n < HDR:
                continue
            frame, line, w, h, fmt = struct.unpack_from('>5H', buf)
            if fmt != 0x0565 or line >= h:
                continue
            with self.lock:
                if (w, h) != (self.width, self.height):
                    self.width, self.height = w, h
                    self.pixels = np.zeros((h, w), dtype='<u2')
                row = np.frombuffer(buf, dtype='<u2', count=min(w, (n - HDR) // 2), offset=HDR)
                self.pixels[line, :row.size] = row
                self.lines += 1
                if expect is not None and (frame, line) != expect:
                    self.lost += 1
                expect = (frame, line + 1) if line + 1 < h else ((frame + 1) & 0xFFFF, 0)
                if frame != self.last_frame:
                    self.frames += 1
                    self.last_frame = frame
                self.dirty = True

    def rgb(self):
        with self.lock:
            p = self.pixels.copy()
            self.dirty = False
        return RGB_LUT[p]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('board', nargs='?', default='10.10.10.2')
    ap.add_argument('--fps', type=float, default=12)
    ap.add_argument('--scale', type=float, default=1.0,
                    help='window size factor, e.g. 0.5 (smaller, cheaper) or 2')
    args = ap.parse_args()
    st = Stream(args.board, args.fps)
    for loop in (st.subscribe_loop, st.receive_loop):
        threading.Thread(target=loop, daemon=True).start()
    inp = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)

    root = tk.Tk()
    root.title('rv32 screen')
    label = tk.Label(root, bd=0, highlightthickness=0, cursor='crosshair')
    label.pack()
    label.focus_set()
    state = dict(photo=None, buttons=0, last_motion=0.0, t0=time.time(), f0=0, pos=(320, 240))

    # Windows delivers a key's release to whichever window has focus, so a key
    # held while focus moves (Alt-Tab, screenshot hotkeys) would stay pressed in
    # X: a stuck Alt makes xterm turn every letter into an 8-bit character.
    # Release held keys and all modifiers on start and on every focus change.
    held = set()
    modifiers = (0xffe1, 0xffe2, 0xffe3, 0xffe4, 0xffe5, 0xffe7, 0xffe8, 0xffe9, 0xffea,
                 0xffeb, 0xffec, 0xfe03, 0xff7e)

    def key_packet(keysym, down):
        inp.sendto(struct.pack('>BBI', ord('K'), down, keysym), (args.board, 5005))

    def release_all(_event=None):
        for keysym in held | set(modifiers):
            key_packet(keysym, 0)
        held.clear()
        # A lost button release would leave twm mid-move with the X server
        # grabbed, freezing every other client: report all buttons up too.
        state['buttons'] = 0
        x, y = state['pos']
        inp.sendto(struct.pack('>BHHB', ord('M'), x, y, 0), (args.board, 5005))

    def send_key(event, down):
        if event.keysym_num:
            (held.add if down else held.discard)(event.keysym_num)
            key_packet(event.keysym_num, down)

    def send_mouse(event, extra=0):
        x = max(0, min(st.width - 1, int(event.x / args.scale)))
        y = max(0, min(st.height - 1, int(event.y / args.scale)))
        state['pos'] = (x, y)
        inp.sendto(struct.pack('>BHHB', ord('M'), x, y, state['buttons'] | extra), (args.board, 5005))

    def motion(event):
        now = time.time()
        if now - state['last_motion'] > 1 / 30:
            state['last_motion'] = now
            send_mouse(event)

    def button(event, down):
        bit = {1: 1, 2: 2, 3: 4}.get(event.num, 0)
        state['buttons'] = state['buttons'] | bit if down else state['buttons'] & ~bit
        label.focus_set()
        send_mouse(event)

    def wheel(event):
        send_mouse(event, 8 if event.delta > 0 else 16)

    root.bind('<FocusIn>', release_all)
    root.bind('<FocusOut>', release_all)
    release_all()
    root.bind('<KeyPress>', lambda e: send_key(e, 1))
    root.bind('<KeyRelease>', lambda e: send_key(e, 0))
    label.bind('<Motion>', motion)
    label.bind('<ButtonPress>', lambda e: button(e, True))
    label.bind('<ButtonRelease>', lambda e: button(e, False))
    label.bind('<MouseWheel>', wheel)

    def refresh():
        if st.dirty or state['photo'] is None:
            img = Image.fromarray(st.rgb(), 'RGB')
            if args.scale != 1:
                img = img.resize((max(1, int(img.width * args.scale)), max(1, int(img.height * args.scale))),
                                 Image.NEAREST if args.scale >= 1 else Image.BILINEAR)
            state['photo'] = ImageTk.PhotoImage(img)
            label.configure(image=state['photo'])
        now = time.time()
        if now - state['t0'] >= 1:
            fps = (st.frames - state['f0']) / (now - state['t0'])
            state['t0'], state['f0'] = now, st.frames
            status = f'{fps:.1f} fps' if st.lines else f'waiting for {args.board} ...'
            root.title(f'rv32 screen  {status}  lines {st.lines}  out-of-order {st.lost}')
        root.after(30, refresh)

    def close():
        release_all()  # Alt+F4 closes the window before Alt and F4 come back up
        st.alive = False
        root.destroy()

    root.protocol('WM_DELETE_WINDOW', close)
    refresh()
    root.mainloop()


if __name__ == '__main__':
    main()
