#include "Vtb_cycle.h"
#include "verilated.h"
#include <cstdio>

static void tick(Vtb_cycle* top) {
    top->clk_sys = 0;
    top->clk_link2 = 0;
    top->eval();
    top->clk_sys = 1;
    top->clk_link2 = 1;
    top->eval();
}

int main(int argc, char** argv) {
    Verilated::commandArgs(argc, argv);
    Vtb_cycle* top = new Vtb_cycle;
    top->clk_sys = 0;
    top->clk_link2 = 0;
    top->rst_n = 0;
    top->eval();
    for (int i = 0; i < 10; ++i) tick(top);
    top->rst_n = 1;
    // The harness is intentionally bounded; the SV side can also finish.
    for (long i = 0; i < 100000000L; ++i) {
        tick(top);
        if (Verilated::gotFinish()) break;
    }
    top->final();
    delete top;
    return 0;
}
