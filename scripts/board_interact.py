import serial, time

s = serial.Serial('/dev/ttyUSB1', 115200, timeout=1)
s.dtr = False
s.rts = False
time.sleep(1)
s.write(b'\nuname -a\ncat /proc/cpuinfo\necho TOPCORE_SHELL_OK\n')
end = time.time() + 90
while time.time() < end:
    d = s.read(4096)
    if d:
        print(d.decode('utf-8', 'replace'), end='', flush=True)
    if b'TOPCORE_SHELL_OK' in open('logs_boot/board_topcore_interact.log', 'rb').read():
        break
print('\nINTERACT_SCRIPT_DONE')
