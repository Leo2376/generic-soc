#!/usr/bin/env python3
"""Diagnostic for the AXAU15 UART pins (top_axau15_diag).

The diag design streams 0x55 ('U') continuously on its TX pin at 115200 8N1.
This script opens the CP2102 console and checks for that stream. Separately,
LED2 on the board mirrors the RX pin: send bytes and watch LED2 blink.

Usage: diag_uart.py [device]   (default /dev/ttyUSB1)
"""
import os
import select
import sys
import termios
import time

DEV = sys.argv[1] if len(sys.argv) > 1 else "/dev/ttyUSB1"
BAUD = termios.B115200


def open_raw(dev):
    fd = os.open(dev, os.O_RDWR | os.O_NOCTTY)
    attrs = termios.tcgetattr(fd)
    attrs[0] = 0
    attrs[1] = 0
    attrs[2] = BAUD | termios.CS8 | termios.CREAD | termios.CLOCAL
    attrs[3] = 0
    attrs[4] = BAUD
    attrs[5] = BAUD
    attrs[6][termios.VMIN] = 0
    attrs[6][termios.VTIME] = 0
    termios.tcsetattr(fd, termios.TCSANOW, attrs)
    termios.tcflush(fd, termios.TCIOFLUSH)
    return fd


def main():
    fd = open_raw(DEV)
    print(f"Opened {DEV} at 115200 8N1, listening 2 s...")
    end = time.time() + 2.0
    buf = b""
    while time.time() < end:
        r, _, _ = select.select([fd], [], [], max(0.0, end - time.time()))
        if r:
            chunk = os.read(fd, 4096)
            if chunk:
                buf += chunk
    print(f"Received {len(buf)} bytes, first 32: {buf[:32]!r}")
    good = buf.count(b"U")
    print(f"'U' (0x55) count: {good}")
    if len(buf) >= 50 and good >= 50:
        print("TX DIAG: PASS (stream of 0x55)")
        return 0
    print("TX DIAG: FAIL")
    return 1


if __name__ == "__main__":
    sys.exit(main())
