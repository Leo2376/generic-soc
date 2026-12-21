# Guidance: boot Linux on the CVA6 FPGA SoC (lessons from the failed 4-day attempt)

1. Start from a pristine upstream CVA6 checkout at a release tag (not a floating submodule HEAD).
2. Before ANY custom work, build and run upstream's own testbench (`corev_apu/tb/ariane_testharness.sv`) with upstream's own Linux image. If that does not boot in sim, nothing else matters — fix that first.
3. Treat upstream as the specification, not as inspiration: copy the exact CVA6 instantiation, parameters, and AXI wiring from `corev_apu` / `fpga_linux_cv64a6`, then diff your SoC against it line by line.
4. Port in one-change-at-a-time steps, and boot Linux after every single change. Never stack untested changes.
5. Do NOT write your own AMO shim. Instantiate PULP `axi_riscv_atomics` (as `axi_riscv_amos_wrap`) between CVA6's AXI master and everything else, from day one, with widths matching the CVA6 config exactly.
6. Do NOT hand-write an SBI firmware. Use upstream OpenSBI (`fw_dynamic`) or CVA6's shipped firmware; a custom ROM SBI cost days (register clobbering, timer handling bugs).
7. Simulate with the ASIC register file (`ariane_regfile_ff`) first; switch to the FPGA regfile only once Linux boots, so any regfile-variant divergence is instantly visible in isolation.
8. The one unresolved bug from the old attempt: with `ariane_regfile_fpga`, upper 32 bits of registers were lost at writeback (kernel oops, `t0`/`a0` truncated in `__memset`). First experiment of the new session: run upstream's testbench with the FPGA regfile and the same image to see if it reproduces there — if not, the bug is in our SoC's instantiation of it (parameters, reset, or testbench forcing), not in CVA6.
9. Order of bring-up that worked and should be kept: DTB correct (memory node = full RAM, UART at 0x10000000) → UART works (8250 with TEMT/LSR behavior right) → CLINT mtime wired to CVA6 `time` CSR → LR/SC correct EXOKAY → atomics adapter → kernel.
10. Kernel command line that reached deepest: `earlycon=uart8250,mmio,0x10000000 console=ttyS0,115200 rdinit=/init no4lvl`.
11. Keep the existing Linux build pipeline and BusyBox initramfs — they are proven; don't rebuild them.
12. Keep the existing sim build scripts and Verilator harness — but rebuild them from the pristine CVA6 checkout, only re-adding the custom SoC top.
13. Cap every sim run with a timeout and always log to a file; grep the log for the last kernel message before touching any RTL.
14. A store page fault deep in kernel init with a correct page-table dump is a CPU/register-corruption symptom, not a software bug — check the kernel's own Oops register dump first; it names the corrupted registers.
15. On the FPGA: bring up the board with a trivial known-good bitstream (LED blink + UART hello from ROM) before ever attempting Linux; only program Linux after sim boots to a shell.
16. Program the board via MCS into QSPI flash (not JTAG-only bitstream) so power cycles behave; verify `ddr: ok` from the ROM loader before expecting kernel output.
17. Every FPGA failure mode seen was reproduced in Verilator first — never debug on hardware what you can reproduce in sim; sim iteration is minutes, hardware is hours.
18. Use `picodem`/`minicom` on `/dev/ttyUSB0` at 115200 and capture to a log file; eyeballing the terminal loses evidence.
19. Commit to git after every verified step (each boot milestone), with the log hash/evidence in the message; the old session had working states that were hard to reproduce because nothing was tagged.
20. The AXI interconnect must answer B AND R for atomic loads/swaps; if awatop != 0 ever reaches a plain AXI4 slave, the core hangs forever — assert in the tb that awatop==0 downstream of the AMO adapter.
21. Prefer `HPDCACHE_WT` (write-through) for bring-up; move to write-back only after a shell is reached.
22. Single core, single commit port config (`NrCommitPorts=1`) to shrink the state space; only widen later.
23. When a boot hangs, bisect with heartbeat traces printing PC every N cycles — cheap and decisive; don't guess.
24. Reuse upstream's `cva6_generate_verilog` / verilator flow if possible instead of compiling the whole corev_apu tree by hand.
25. Keep a `STATUS.md` in the repo recording: what boots, what fails, the exact command, and the log path — updated every session, so context loss never costs progress again.
26. Timebox: if a hypothesis doesn't produce a change in the log within one sim run, drop it and move to the next; don't re-run the same config with new hopes.
27. Ask for a second opinion (fresh subagent review of the failing waveform/log) before committing to a deep-dive — fresh eyes beat accumulated assumptions.
28. Never modify files under `deps/cva6` unless a bug is proven against upstream's own testbench; keep all customization in the SoC top level.
29. Total realistic budget for a redo with this method: sim boot in 1 session, FPGA boot in a second — not 4 days.
30. If day 2 ends without a sim boot of the pristine reference, stop and reassess instead of pushing deeper into custom debugging.
