// Read independent hashlib test vectors from stdin. The byte source stalls
// deterministically, and presents the next byte even when the core is busy.
#ifdef TEST_BLAKE2B
#include "Vblake2b_core.h"
using Core = Vblake2b_core;
#else
#include "Vsha256_core.h"
using Core = Vsha256_core;
#endif
#include <cstdint>
#include <iostream>
#include <string>

static void tick(Core &dut) {
    dut.clk = 1;
    dut.eval();
    dut.clk = 0;
    dut.eval();
}

int main() {
    Core dut;
    dut.rst = 1;
    tick(dut);
    dut.rst = 0;
    unsigned length, size;
    std::string expected, hex;
    while (std::cin >> length >> size >> expected >> hex) {
        std::string bytes;
        for (unsigned i = 0; i < length; ++i)
            bytes += static_cast<char>(std::stoul(hex.substr(i*2, 2), nullptr, 16));
        dut.msg_len = length;
#ifdef TEST_BLAKE2B
        dut.out_len_224 = (size == 28);
#endif
        dut.start = 1;
        tick(dut);
        dut.start = 0;
        dut.msg_len = 0;
#ifdef TEST_BLAKE2B
        dut.out_len_224 ^= 1;
#endif
        unsigned count = 0;
        unsigned cycles = 0;
        while (!dut.done && cycles < (length + 256) * 40) {
            dut.din_valid = (cycles % 7 != 3);
            dut.din_byte = count < length ? static_cast<uint8_t>(bytes[count]) : 0xa5;
            dut.eval();
            if (dut.din_ready && dut.din_valid) ++count;
            tick(dut);
            ++cycles;
        }
        dut.din_valid = 0;
        std::string got;
        for (unsigned i = 0; i < size * 2; ++i) {
            unsigned nibble = dut.digest[7 - i/8] >> (28 - (i%8)*4);
            got += "0123456789abcdef"[nibble & 15];
        }
        if (!dut.done || count != length || got != expected) {
            std::cerr << "length=" << length << " consumed=" << count
                      << " cycles=" << cycles << " done=" << unsigned(dut.done)
                      << "\nexpected " << expected << "\ngot      " << got << "\n";
            return 1;
        }
        tick(dut);
        if (dut.done || dut.din_ready) return 1;
        std::cout << "PASS " << size * 8 << " bits, " << length << " B, "
                  << cycles << " cycles with stalls\n";
    }
    return 0;
}
