#!/usr/bin/env python3
"""UART echo verification for the AXAU15 bring-up test.

Opens the CP2102 console at 115200 8N1, sends a probe string, and requires
the same bytes back (the test design echoes every received byte).
The startup banner "AXAU15 test OK" is reported if caught (it is sent once
at configuration, so it may be missed if the port opens late).

Usage: verify_uart.py [device]   (default /dev/ttyUSB1)
Run as a user in the dialout group (or via `sg dialout -c ...`).
"""
import os
import select
import sys
import termios
import time

DEV = sys.argv[1] if len(sys.argv) > 1 else "/dev/ttyUSB1"
BAUD = termios.B115200
PROBE = b"AXAU15-PING-1234"
TIMEOUT_S = 5.0


def open_raw(dev):
    fd = os.open(dev, os.O_RDWR | os.O_NOCTTY)
    attrs = termios.tcgetattr(fd)
    # Raw 8N1, no flow control.
    attrs[0] = 0  # iflag: no IXON/ICRNL/etc.
    attrs[1] = 0  # oflag
    attrs[2] = BAUD | termios.CS8 | termios.CREAD | termios.CLOCAL
    attrs[3] = 0  # lflag: no ICANON/ECHO
    attrs[4] = BAUD
    attrs[5] = BAUD
    attrs[6][termios.VMIN] = 0
    attrs[6][termios.VTIME] = 0
    termios.tcsetattr(fd, termios.TCSANOW, attrs)
    termios.tcflush(fd, termios.TCIOFLUSH)
    return fd


def read_for(fd, seconds):
    end = time.time() + seconds
    buf = b""
    while time.time() < end:
        r, _, _ = select.select([fd], [], [], max(0.0, end - time.time()))
        if r:
            chunk = os.read(fd, 256)
            if chunk:
                buf += chunk
    return buf


def main():
    fd = open_raw(DEV)
    print(f"Opened {DEV} at 115200 8N1")
    # Drain anything already queued (banner may arrive while opening).
    banner = read_for(fd, 1.5)
    if banner:
        print(f"RX (pre-probe): {banner!r}")
        if b"AXAU15 test OK" in banner:
            print("BANNER: OK")
    else:
        print("BANNER: not seen (may have been sent before port opened)")

    os.write(fd, PROBE)
    echo = read_for(fd, TIMEOUT_S)
    print(f"Sent: {PROBE!r}\nEcho: {echo!r}")
    if echo == PROBE:
        print("ECHO: PASS")
        return 0
    print("ECHO: FAIL")
    return 1


if __name__ == "__main__":
    sys.exit(main())
