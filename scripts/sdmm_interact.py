import serial, time
s = serial.Serial('/dev/ttyUSB1', 115200, timeout=1)
s.dtr=False; s.rts=False; time.sleep(1)

def run(cmds, marker, dur=200):
    s.reset_input_buffer()
    s.write(cmds.encode()+f"\necho {marker}\n".encode())
    buf=b''; end=time.time()+dur
    while time.time()<end:
        d=s.read(8192)
        if d: buf+=d
        if marker.encode() in buf: break
    return buf.decode('utf-8','replace')

out = run("dmesg -n 1", "Q1", 20)
script = open('/home/leo/prj/github/generic-soc/scripts/sdmm_push.txt').read()
out = run(script, "SCRIPT_OK", 30)
print('script written:', 'SCRIPT_OK' in out)
out = run("echo spi0.0 > /sys/bus/spi/drivers/mmc_spi/unbind\nsleep 1\nsh /tmp/sdmm.sh", "DONE_BITBANG", 200)
print(out[-300:])
