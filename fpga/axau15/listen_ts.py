#!/usr/bin/env python3
"""Timestamped UART listener: prints each received line with elapsed time.

Usage: listen_ts.py [device] [seconds]   (defaults /dev/ttyUSB1, 60 s)
"""
import os
import select
import sys
import termios
import time

DEV = sys.argv[1] if len(sys.argv) > 1 else "/dev/serial/by-id/usb-Silicon_Labs_CP2102N_USB_to_UART_Bridge_Controller_6074a2ace38bed1196b4fef5b86ce6f8-if00-port0"
DUR = float(sys.argv[2]) if len(sys.argv) > 2 else 60.0

fd = os.open(DEV, os.O_RDWR | os.O_NOCTTY)
attrs = termios.tcgetattr(fd)
attrs[0] = 0
attrs[1] = 0
attrs[2] = termios.B115200 | termios.CS8 | termios.CREAD | termios.CLOCAL
attrs[3] = 0
attrs[4] = termios.B115200
attrs[5] = termios.B115200
attrs[6][termios.VMIN] = 0
attrs[6][termios.VTIME] = 0
termios.tcsetattr(fd, termios.TCSANOW, attrs)
termios.tcflush(fd, termios.TCIOFLUSH)

t0 = time.time()
buf = bytearray()
while time.time() - t0 < DUR:
    r, _, _ = select.select([fd], [], [], 0.2)
    if r:
        try:
            data = os.read(fd, 4096)
        except OSError:
            break
        if data:
            buf += data
            # Flush complete lines with timestamps
            while b"\n" in buf:
                line, _, rest = buf.partition(b"\n")
                print(f"[{time.time()-t0:7.2f}s] {line.decode('utf-8','replace')}", flush=True)
                buf = bytearray(rest)
os.close(fd)
if buf:
    print(f"[{time.time()-t0:7.2f}s] <tail> {bytes(buf)!r}", flush=True)
print(f"END {DUR}s")
