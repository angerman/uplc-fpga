#include "Vsim.h"
#include <iostream>
#include <vector>
#include <stdexcept>

using Bytes = std::vector<unsigned char>;
static Bytes decode(std::string s) {
    if (s == "-") return {};
    if (s.empty() || s.size()%2) throw std::runtime_error("invalid hex length");
    Bytes b;
    for (size_t i=0; i<s.size(); i+=2) b.push_back(std::stoul(s.substr(i,2),nullptr,16));
    return b;
}

int main(int argc, char **argv) {
    Verilated::commandArgs(argc,argv);
    Vsim d;
    auto tick = [&]() {
        d.clk = 1; d.eval();
        d.clk = 0; d.eval();
    };
    unsigned id, status, boolean, tests = 0;
    std::string m,s,o;
    while (std::cin >> id >> m >> s >> status >> boolean >> o) {
        auto mb = decode(m), stream = decode(s), expected = decode(o);
        if (mb.size()>1023) throw std::runtime_error("mailbox overflow");
        d.rst = 1; d.req_valid = 0; d.stream_valid = 0; d.stream_last = 0; d.mb_wr_en = 0;
        tick(); tick(); d.rst = 0;
        for (size_t i=0; i<mb.size(); i++) {
            d.mb_wr_en = 1; d.mb_addr = i; d.mb_wdata = mb[i]; tick();
        }
        d.mb_wr_en = 0;
        d.req_arg_len = mb.size(); d.req_builtin_id = id;
        d.req_valid = 1; tick(); d.req_valid = 0;
        size_t sent = 0;
        uint64_t cycles = 0;
        while (!d.resp_done) {
            if (!d.busy || ++cycles > 500000000000ULL) {
                std::cerr << "timeout or lost busy pc=" << std::hex << d.pc << "\n";
                return 1;
            }
            if (!d.stream_valid && sent < stream.size() && cycles%509 != 0) {
                d.stream_valid = 1; d.stream_byte = stream[sent];
                d.stream_last = sent+1 == stream.size();
            }
            bool accepted = d.stream_valid && d.stream_ready;
            tick();
            if (accepted) {
                sent++;
                d.stream_valid = 0;
                d.stream_last = 0;
            }
        }
        std::cout << "id=" << id << " cycles=" << cycles << " stream=" << sent
                  << " status=" << unsigned(d.resp_status) << " bool=" << unsigned(d.resp_bool)
                  << " len=" << d.resp_out_len << " pc=0x" << std::hex << d.pc << std::dec << std::endl;
        if (d.resp_status != status || d.resp_bool != boolean ||
            d.resp_out_len != expected.size() || d.busy) return 1;
        for (size_t i=0; i<expected.size(); i++) {
            d.mb_addr=i; tick();
            if (d.mb_rdata != expected[i]) {
                std::cerr << "offset " << i << " got " << unsigned(d.mb_rdata)
                          << " expected " << unsigned(expected[i]) << "\n";
                return 1;
            }
        }
        tick();
        if (d.resp_done) return 1;
        tests++;
    }
    return !tests || !std::cin.eof();
}
