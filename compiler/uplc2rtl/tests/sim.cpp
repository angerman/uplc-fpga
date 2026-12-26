#include "Vbank.h"
#include <fstream>
#include <iostream>
#include <tuple>

int main(int argc, char **argv) {
    Verilated::commandArgs(argc,argv);
    Vbank d;
    auto tick = [&] { d.clk=0; d.eval(); d.clk=1; d.eval(); };
    d.rst=1; tick(); d.rst=0;
    auto snapshot = [&] { return std::make_tuple(d.res_status, d.res_val_type, d.res_val_i64,
                                                d.res_val_len, d.res_steps, d.res_peak_heap, d.res_peak_stack); };
    std::ifstream data(argv[1]);
    int select, status, kind, limit, count=0;
    int64_t value;
    std::string name, hex, result;
    while (data >> select >> name >> hex >> status >> kind >> value >> limit >> result) {
        d.select_dut=select; d.eval();
        auto held=snapshot();
        if (hex=="-") hex.clear();
        d.arg_wr_en=1;
        for (size_t i=0; i<hex.size(); i+=2) {
            d.arg_wr_addr=i/2;
            d.arg_wr_data=std::stoi(hex.substr(i,2),nullptr,16);
            tick();
            if (d.exec_done || snapshot()!=held) return 2;
        }
        d.arg_wr_en=0; d.exec_arg_len=hex.size()/2;
        d.exec_start=1; tick(); d.exec_start=0;
        int cycles=1;
        while (!d.exec_done && cycles<limit) {
            if (!d.exec_busy) return 3;
            tick(); ++cycles;
        }
        std::cout << name << " status=" << unsigned(d.res_status) << " type=" << unsigned(d.res_val_type)
                  << " value=" << int64_t(d.res_val_i64) << " cycles=" << cycles << std::endl;
        if (result=="-") result.clear();
        if (!d.exec_done || d.res_status!=status || d.res_val_type!=kind ||
            int64_t(d.res_val_i64)!=value || d.res_val_len!=result.size()/2 ||
            d.res_peak_heap || d.res_peak_stack || (status==0 && !d.res_steps)) {
            std::cerr << "Expected " << status << " " << kind << " " << value << " within " << limit << " cycles\n";
            return 4;
        }
        held=snapshot();
        for (size_t i=0;i<result.size();i+=2) {
            d.res_rd_addr=i/2; tick();
            if (d.res_rd_data!=std::stoi(result.substr(i,2),nullptr,16)) return 5;
        }
        tick();
        if (d.exec_done || d.exec_busy || held!=snapshot()) return 6;
        ++count;
    }
    d.final();
    std::cout << count << " differential cases passed\n";
    return data.eof() && count>=100 ? 0 : 7;
}
