import serial, time
s = serial.Serial('/dev/ttyUSB1', 115200, timeout=1)
s.dtr=False; s.rts=False; time.sleep(1)

# wait for the shell prompt (boot takes ~2 min after JTAG load)
s.reset_input_buffer()
end=time.time()+300
got=False
while time.time()<end:
    s.write(b"\n")
    time.sleep(2)
    if b'~ #' in s.read(4096):
        got=True; break
print('shell up:', got, flush=True)
s.write(b"dmesg -n 1\ndmesg -n 1\n")
time.sleep(3)

# run the embedded manual SPI init (CMD0/CMD59/CMD8/ACMD41 x8/CMD58)
s.reset_input_buffer()
s.write(b"sdtest3\necho SDFULL_END\n")
buf=b''; end=time.time()+280
while time.time()<end:
    d=s.read(8192)
    if d: buf+=d
    if b'SDFULL_END' in buf: break
print(buf.decode('utf-8','replace')[-2500:], flush=True)
