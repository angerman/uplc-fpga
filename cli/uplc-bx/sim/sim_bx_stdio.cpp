// SPDX-License-Identifier: Apache-2.0
#include "Vsim_bx.h"
#include <cstdio>
#include <filesystem>

int main(int argc, char **argv) {
    // The checked-in CEK ROM is addressed relative to the repository root.
    std::filesystem::current_path(std::filesystem::path(__FILE__).parent_path() / "../../..");
    Verilated::commandArgs(argc, argv);
    Vsim_bx dut;
    auto tick = [&] {
        dut.clk = 1;
        dut.eval();
        dut.clk = 0;
        dut.eval();
    };
    dut.rx_valid = 0;
    dut.tx_ready = 1;
    dut.rst = 1;
    tick();
    dut.rst = 0;
    tick();

    // Stop-and-wait host: the framer lowers ready to dispatch a command.
    // EXEC can raise it again long before the first result byte arrives.
    for (int c; (c = std::getchar()) != EOF;) {
        dut.rx_data = c;
        dut.rx_valid = 1;
        tick();
        dut.rx_valid = 0;
        if (dut.rx_ready) continue;

        unsigned sent = 0, length = 0;
        while (sent < 7 + length) {
            if (dut.tx_valid) {
                if (sent == 3) length = dut.tx_data;
                if (sent == 4) length |= dut.tx_data << 8;
                if (std::putchar(dut.tx_data) == EOF) return 1;
                ++sent;
            }
            tick();
        }
        if (std::fflush(stdout)) return 1;
    }
    dut.final();
    return std::ferror(stdin) ? 1 : 0;
}
