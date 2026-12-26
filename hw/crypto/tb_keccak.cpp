// tb_keccak.cpp -- Verilator harness for keccak_core (PROTOCOL.md 7.2b).
// Reads vector lines: <mode> <out_len> <msg_hex|""> <expected_hex>
// mode 0=SHAKE128 1=SHAKE256 2=SHA3_256 3=KECCAK_256 (ethereum).
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <fstream>
#include <iostream>
#include <sstream>
#include <string>
#include <vector>
#include "Vkeccak_core.h"

static Vkeccak_core* dut;
static long cycles;

static void cycle() {
    dut->clk = 0; dut->eval();
    dut->clk = 1; dut->eval();
    dut->clk = 0; dut->eval();
    cycles++;
}
static void idle_inputs() {
    dut->init = 0; dut->absorb_valid = 0; dut->finalize = 0; dut->squeeze_next = 0;
}
static bool wait_ready() {
    idle_inputs();
    for (long i = 0; i < 2000000L; i++) {
        if (dut->ready) return true;
        cycle();
    }
    return dut->ready != 0;
}
static bool wait_squeeze() {
    idle_inputs();
    for (long i = 0; i < 2000000L; i++) {
        if (dut->squeeze_valid) return true;
        cycle();
    }
    return dut->squeeze_valid != 0;
}
static std::vector<uint8_t> unhex(const std::string& s) {
    std::vector<uint8_t> v;
    for (size_t i = 0; i + 1 < s.size(); i += 2)
        v.push_back((uint8_t)std::stoi(s.substr(i, 2), nullptr, 16));
    return v;
}
static std::string tohex(const std::vector<uint8_t>& v) {
    static const char* h = "0123456789abcdef";
    std::string s;
    for (uint8_t b : v) { s += h[b >> 4]; s += h[b & 15]; }
    return s;
}
int main(int argc, char** argv) {
    if (argc < 2) { std::fprintf(stderr, "usage: tb_keccak vectors.txt\n"); return 2; }
    dut = new Vkeccak_core;
    dut->clk = 0; dut->rst = 0; dut->mode = 0; idle_inputs(); dut->absorb_byte = 0;
    dut->rst = 1; cycle(); cycle(); dut->rst = 0; dut->eval();

    std::ifstream in(argv[1]);
    if (!in) { std::fprintf(stderr, "cannot open %s\n", argv[1]); return 2; }
    std::string line;
    int total = 0, fails = 0;
    while (std::getline(in, line)) {
        if (line.empty()) continue;
        int mode = 0, outlen = 0;
        std::string msghex, exphex;
        {
            std::istringstream ss(line);
            ss >> mode >> outlen >> msghex >> exphex;
        }
        std::vector<uint8_t> msg = (msghex == "-") ? std::vector<uint8_t>() : unhex(msghex);
        long c0 = cycles;
        // init pulse
        idle_inputs(); dut->mode = (uint8_t)mode; dut->init = 1; cycle(); dut->init = 0;
        bool ok = wait_ready();
        for (uint8_t b : msg) {
            if (!wait_ready()) { ok = false; break; }
            dut->absorb_valid = 1; dut->absorb_byte = b; cycle(); dut->absorb_valid = 0;
        }
        if (ok && !wait_ready()) ok = false;
        if (ok) {
            dut->finalize = 1; cycle(); dut->finalize = 0;
            if (!wait_squeeze()) ok = false;
        }
        std::vector<uint8_t> got;
        if (ok) {
            for (int i = 0; i < outlen; i++) {
                if (!wait_squeeze()) { ok = false; break; }
                got.push_back((uint8_t)dut->squeeze_byte);
                dut->squeeze_next = 1; cycle(); dut->squeeze_next = 0;
            }
        }
        total++;
        if (!ok || tohex(got) != exphex) {
            fails++;
            std::printf("FAIL mode=%d outlen=%d msglen=%zu got=%s exp=%s\n",
                        mode, outlen, msg.size(), tohex(got).c_str(), exphex.c_str());
        } else {
            std::printf("PASS mode=%d outlen=%d msglen=%zu cycles=%ld\n",
                        mode, outlen, msg.size(), cycles - c0);
        }
        std::cout.flush();
    }
    std::printf("keccak: %d/%d passed\n", total - fails, total);
    return fails ? 1 : 0;
}
