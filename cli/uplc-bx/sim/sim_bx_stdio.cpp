// SPDX-License-Identifier: Apache-2.0
#include "Vsim_bx.h"
#include <cerrno>
#include <cstdint>
#include <cstdio>
#include <filesystem>
#include <poll.h>
#include <unistd.h>

int main(int argc, char **argv) {
    // The checked-in CEK ROM and XIP flash image are addressed relative to the repository root.
    if (auto root = std::filesystem::path(__FILE__).parent_path() / "../../..";
        std::filesystem::exists(root / "hw/xip/build/crypto_xip.bin")) {
        std::filesystem::current_path(root);
    }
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

    // Full-duplex async byte bridge supporting both stop-and-wait commands and
    // interleaved EXEC + chunked CMD_STREAM while the engine is busy.
    uint8_t inbuf[4096];
    size_t in_pos = 0, in_len = 0;
    bool eof = false;

    uint8_t tx_frame[600];
    unsigned sent = 0, expected = 7;
    unsigned idle_ticks = 0;
    unsigned poll_div = 0;

    auto write_all = [&](const uint8_t *buf, size_t n) -> bool {
        size_t off = 0;
        while (off < n) {
            ssize_t w = ::write(STDOUT_FILENO, buf + off, n - off);
            if (w < 0) {
                if (errno == EINTR) continue;
                return false;
            }
            off += (size_t)w;
        }
        return true;
    };

    auto refill = [&](int timeout_ms) {
        if (eof || in_pos < in_len) return;
        struct pollfd pfd { STDIN_FILENO, POLLIN, 0 };
        int pr = ::poll(&pfd, 1, timeout_ms);
        if (pr <= 0) return;
        ssize_t r = ::read(STDIN_FILENO, inbuf, sizeof(inbuf));
        if (r > 0) {
            in_pos = 0;
            in_len = (size_t)r;
        } else if (r == 0) {
            eof = true;
        }
    };

    for (;;) {
        // Only check stdin periodically during tight compute loops to avoid syscall overhead.
        if (in_pos >= in_len && !eof) {
            if (!dut.active && !dut.tx_valid && dut.rx_ready && sent == 0) {
                if (idle_ticks < 64) {
                    ++idle_ticks;
                    refill(0);
                } else {
                    refill(-1);
                    idle_ticks = 0;
                }
            } else {
                idle_ticks = 0;
                if ((poll_div++ & 0x3ff) == 0) {
                    refill(0);
                }
            }
        } else {
            idle_ticks = 0;
        }

        if (eof && in_pos >= in_len && !dut.active && !dut.tx_valid && sent == 0 && dut.rx_ready) {
            // Drain quiet cycles so any last response starts if pending.
            bool quiet = true;
            for (int k = 0; k < 64; ++k) {
                tick();
                if (dut.tx_valid || dut.active) { quiet = false; break; }
            }
            if (quiet) break;
        }

        bool feed = (in_pos < in_len) && dut.rx_ready;
        dut.rx_valid = feed ? 1 : 0;
        if (feed) dut.rx_data = inbuf[in_pos++];

        if (dut.tx_valid) {
            uint8_t b = dut.tx_data;
            if (sent < sizeof(tx_frame)) tx_frame[sent] = b;
            if (sent == 3) expected = 7 + b;
            else if (sent == 4) expected = 7 + (tx_frame[3] | ((unsigned)b << 8));
            ++sent;
            if (sent >= expected) {
                if (!write_all(tx_frame, sent)) return 1;
                sent = 0;
                expected = 7;
                idle_ticks = 0;
                poll_div = 0;
            }
        }
        tick();
        dut.rx_valid = 0;
    }

    dut.final();
    return 0;
}
