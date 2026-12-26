// SPDX-License-Identifier: Apache-2.0
#include "Vbx_shell_core.h"
#include "verilated.h"
#include <algorithm>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <vector>
static Vbx_shell_core *dut = nullptr;
static int passed = 0, failed = 0;
static uint64_t sim_cycles = 0;
static void check(bool ok, const char *name) {
  if (ok) {
    passed++;
    std::printf("PASS %s\n", name);
  } else {
    failed++;
    std::printf("FAIL %s\n", name);
  }
}
static uint16_t crc16(const uint8_t *p,
                      size_t n) { // CRC-16/CCITT-FALSE poly1021 initFFFF
  uint16_t c = 0xFFFF;
  for (size_t i = 0; i < n; i++) {
    c ^= (uint16_t)p[i] << 8;
    for (int b = 0; b < 8; b++)
      c = (c & 0x8000) ? (uint16_t)((c << 1) ^ 0x1021) : (uint16_t)(c << 1);
  }
  return c;
}
static uint16_t rd16(const std::vector<uint8_t> &v, size_t o) {
  return (uint16_t)(v[o] | (v[o + 1] << 8));
}
static uint32_t rd32(const std::vector<uint8_t> &v, size_t o) {
  return (uint32_t)rd16(v, o) | ((uint32_t)rd16(v, o + 2) << 16);
}
static uint64_t rd64(const std::vector<uint8_t> &v, size_t o) {
  return (uint64_t)rd32(v, o) | ((uint64_t)rd32(v, o + 4) << 32);
}
static void put16(std::vector<uint8_t> &v, uint16_t x) {
  v.push_back(x & 0xFF);
  v.push_back(x >> 8);
}
static void put64(std::vector<uint8_t> &v, uint64_t x) {
  for (int i = 0; i < 8; i++)
    v.push_back((x >> (8 * i)) & 0xFF);
}
// ---- fake engine (§5) ----
static bool eng_busy = false, eng_done = false;
static int eng_countdown = 0, exec_delay = 1;
static uint8_t f_status = 0, f_vtype = 0;
static uint64_t f_i64 = 0;
static uint16_t f_vlen = 0, f_heap = 0, f_stack = 0;
static uint32_t f_steps = 0;
static bool echo_i64 = false;
static std::vector<uint8_t> prog_mem(8192, 0), arg_mem(512, 0), res_mem(512, 0),
    stream_mem(512, 0);
static int load_wr_count = 0, arg_wr_count = 0, stream_wr_count = 0,
           eng_reset_seen = 0;
static int exec_start_seen = 0, last_arg_len = -1;
static uint8_t last_stream_flags = 0, last_stream_id = 0;
static int last_count = 0;
static bool overflow_seen = false;
static std::vector<uint8_t> txbuf;
static std::vector<uint8_t> led_hist;
static int tx_stall_cycles = 0, stall_violations = 0;
static bool prev_stalled = false;
static uint8_t prev_stall_data = 0;
static bool step() { // one clk cycle; returns rx handshake accepted this cycle
  dut->clk = 0;
  dut->tx_ready = (tx_stall_cycles > 0) ? 0 : 1;
  if (tx_stall_cycles > 0)
    tx_stall_cycles--;
  dut->exec_busy = eng_busy ? 1 : 0;
  dut->exec_done = eng_done ? 1 : 0;
  dut->res_status = f_status;
  dut->res_val_type = f_vtype;
  dut->res_val_i64 = f_i64;
  dut->res_val_len = f_vlen;
  dut->res_steps = f_steps;
  dut->res_peak_heap = f_heap;
  dut->res_peak_stack = f_stack;
  static uint8_t read_pipeline;
  dut->res_rd_data = read_pipeline;
  dut->eval();
  read_pipeline = res_mem[dut->res_rd_addr];
  dut->load_overflow = dut->load_wr_en && dut->load_wr_addr >= 4095;
  dut->eval();
  if (prev_stalled && (!dut->tx_valid || dut->tx_data != prev_stall_data))
    stall_violations++;
  bool rx_acc = (dut->rx_valid && dut->rx_ready);
  if (dut->tx_valid && dut->tx_ready) {
    txbuf.push_back(dut->tx_data);
    prev_stalled = false;
  }
  if (dut->tx_valid && !dut->tx_ready) {
    prev_stalled = true;
    prev_stall_data = dut->tx_data;
  }
  if (dut->load_overflow)
    overflow_seen = true;
  led_hist.push_back(dut->LED);
  if (dut->load_wr_en) {
    if (dut->load_wr_addr < (int)prog_mem.size())
      prog_mem[dut->load_wr_addr] = dut->load_wr_data;
    load_wr_count++;
  }
  static unsigned replayed;
  if (dut->arg_wr_en) {
    if (dut->arg_wr_addr != replayed++)
      std::abort();
    if (dut->arg_wr_addr < (int)arg_mem.size())
      arg_mem[dut->arg_wr_addr] = dut->arg_wr_data;
    arg_wr_count++;
  }
  if (dut->stream_last && !dut->stream_wr_en) {
    last_count++;
  }
  if (dut->stream_wr_en && dut->stream_ready) {
    last_count += dut->stream_last;
    if (stream_wr_count < (int)stream_mem.size())
      stream_mem[stream_wr_count] = dut->stream_wr_data;
    stream_wr_count++;
    last_stream_flags = dut->stream_flags;
    last_stream_id = dut->stream_builtin_id;
  }
  if (dut->eng_reset) {
    eng_reset_seen++;
    eng_busy = eng_done = false;
  }
  bool start = dut->exec_start;
  if ((replayed && !dut->arg_wr_en && !start) ||
      (start && replayed != dut->exec_arg_len))
    std::abort();
  if (start)
    replayed = 0;
  uint16_t alen = dut->exec_arg_len;
  dut->clk = 1;
  dut->eval();
  sim_cycles++;
  if (start) { // done during cycle after exec_start => shell cycles==1 (§5.3)
    eng_busy = true;
    eng_done = false;
    exec_start_seen++;
    last_arg_len = alen;
    if (echo_i64 && alen >= 11 && arg_mem[2] == 0x01) {
      uint64_t x = 0;
      for (int i = 0; i < 8; i++)
        x |= (uint64_t)arg_mem[3 + i] << (8 * i);
      f_i64 = x;
    }
    if (exec_delay <= 1)
      eng_done = true;
    else
      eng_countdown = exec_delay - 1;
  } else if (eng_done) {
    eng_done = false;
    eng_busy = false;
  } else if (eng_busy) {
    if (--eng_countdown <= 0)
      eng_done = true;
  }
  dut->exec_busy = eng_busy ? 1 : 0;
  dut->exec_done = eng_done ? 1 : 0;
  return rx_acc;
}
static void ticks(int n) {
  for (int i = 0; i < n; i++)
    step();
}
static void do_reset() {
  dut->rst = 1;
  dut->stream_ready = 1;
  last_count = 0;
  dut->rx_valid = 0;
  dut->tx_ready = 1;
  eng_busy = eng_done = false;
  ticks(5);
  dut->rst = 0;
  ticks(5);
  txbuf.clear();
  led_hist.clear();
  eng_reset_seen = 0;
  load_wr_count = arg_wr_count = stream_wr_count = 0;
  overflow_seen = false;
  stall_violations = 0;
  prev_stalled = false;
  tx_stall_cycles = 0;
  echo_i64 = false;
}
static void send_byte(uint8_t b) {
  dut->rx_data = b;
  dut->rx_valid = 1;
  for (int g = 0; !step(); g++)
    if (g == 100000)
      std::abort();
  dut->rx_valid = 0;
}
static void send_bytes(const std::vector<uint8_t> &v) {
  for (uint8_t b : v)
    send_byte(b);
}
struct Frame {
  uint8_t type = 0;
  std::vector<uint8_t> payload;
  bool crc_ok = false;
  bool ok = false;
};
static Frame try_parse() {
  Frame f;
  if (txbuf.size() < 7)
    return f;
  if (txbuf[0] != 0x55 || txbuf[1] != 0x50)
    return f;
  uint16_t len = rd16(txbuf, 3);
  if (txbuf.size() < (size_t)(7 + len))
    return f;
  f.type = txbuf[2];
  f.payload.assign(txbuf.begin() + 5, txbuf.begin() + 5 + len);
  uint16_t got = rd16(txbuf, 5 + len), exp = crc16(&txbuf[2], 3 + len);
  f.crc_ok = (got == exp);
  if (!f.crc_ok)
    std::abort();
  f.ok = true;
  txbuf.erase(txbuf.begin(), txbuf.begin() + 7 + len);
  return f;
}
static Frame recv_frame(int timeout_cycles = 30000) {
  for (int i = 0; i < timeout_cycles; i++) {
    Frame f = try_parse();
    if (f.ok)
      return f;
    step();
  }
  return try_parse();
}
static std::vector<uint8_t> build_frame(uint8_t type,
                                        const std::vector<uint8_t> &payload,
                                        bool bad_crc = false) {
  std::vector<uint8_t> v = {0x55, 0x50, type};
  put16(v, (uint16_t)payload.size());
  v.insert(v.end(), payload.begin(), payload.end());
  uint16_t c = crc16(&v[2], v.size() - 2);
  if (bad_crc)
    c ^= 0xFFFF;
  put16(v, c);
  return v;
}
static Frame send_recv(uint8_t type, const std::vector<uint8_t> &payload,
                       bool bad_crc = false, int timeout = 30000) {
  txbuf.clear();
  send_bytes(build_frame(type, payload, bad_crc));
  return recv_frame(timeout);
}
static void set_result(uint8_t st, uint8_t vt, uint64_t i64,
                       const std::vector<uint8_t> &bytes, int delay,
                       uint32_t steps, uint16_t heap, uint16_t stack) {
  f_status = st;
  f_vtype = vt;
  f_i64 = i64;
  f_vlen = (uint16_t)bytes.size();
  f_steps = steps;
  f_heap = heap;
  f_stack = stack;
  exec_delay = delay;
  std::fill(res_mem.begin(), res_mem.end(), 0);
  std::copy(bytes.begin(), bytes.end(), res_mem.begin());
}
static bool got_error(const Frame &f, uint8_t code) {
  return f.ok && f.type == 0xFF && f.payload.size() == 1 &&
         f.payload[0] == code;
}
static bool got_ok4(const Frame &f, uint16_t a, uint16_t b) {
  return f.ok && f.type == 0x80 && f.payload.size() == 4 &&
         rd16(f.payload, 0) == a && rd16(f.payload, 2) == b;
}
static int led_transitions(size_t from, size_t to) {
  int t = 0;
  for (size_t i = from + 1; i < to && i < led_hist.size(); i++)
    if (led_hist[i] != led_hist[i - 1])
      t++;
  return t;
}
static bool led_seen(size_t from, size_t to, uint8_t v) {
  for (size_t i = from; i < to && i < led_hist.size(); i++)
    if (led_hist[i] == v)
      return true;
  return false;
}
int main(int argc, char **argv) {
  Verilated::commandArgs(argc, argv);
  dut = new Vbx_shell_core;
  dut->clk = 0;
  dut->rst = 1;
  dut->stream_ready = 1;
  last_count = 0;
  dut->rx_valid = 0;
  dut->rx_data = 0;
  dut->tx_ready = 1;
  dut->load_overflow = 0;
  dut->exec_busy = 0;
  dut->exec_done = 0;
  dut->res_rd_data = 0;
  // CRC self-check vector (§2)
  check(crc16((const uint8_t *)"123456789", 9) == 0x29B1,
        "crc16 check vector 0x29B1");
  do_reset();
  // LED idle heartbeat: 1 Hz at 32 ticks/s * 4 cycles/tick = 128 cycles period
  {
    size_t m = led_hist.size();
    ticks(256);
    check(led_seen(m, led_hist.size(), 0) && led_seen(m, led_hist.size(), 1) &&
              led_transitions(m, led_hist.size()) >= 2,
          "led idle heartbeat toggles");
  }
  // PING echo (binary, max 64B)
  {
    std::vector<uint8_t> p(64);
    for (int i = 0; i < 64; i++)
      p[i] = (uint8_t)(i * 37 + 5);
    Frame f = send_recv(0x01, p);
    check(f.ok && f.crc_ok && f.type == 0x81 && f.payload == p,
          "PING echo 64B");
  }
  // INFO exact fields (§3.1)
  {
    Frame f = send_recv(0x02, {});
    bool ok = f.ok && f.type == 0x82 && f.payload.size() == 32 &&
              f.payload[16] == 1 && f.payload[17] == 16 &&
              rd16(f.payload, 18) == 15 && rd16(f.payload, 20) == 4660 &&
              rd16(f.payload, 22) == 4096 && rd32(f.payload, 24) == 0x10b &&
              rd32(f.payload, 28) == 0 &&
              std::memcmp(&f.payload[0], "CEK-BX\0\0", 8) == 0 &&
              std::memcmp(&f.payload[8], "TEST    ", 8) == 0;
    check(ok, "INFO design/build/proto/clk/bram/lut/maxprog/caps/reserved");
  }
  // RESET -> RSP_OK + eng_reset pulse
  {
    eng_reset_seen = 0;
    Frame f = send_recv(0x03, {});
    check(f.ok && f.type == 0x80 && f.payload.empty() && eng_reset_seen == 1,
          "RESET ok + eng_reset pulse");
  }
  // LOAD normal (+zero-len chunk)
  {
    std::fill(prog_mem.begin(), prog_mem.end(), 0);
    load_wr_count = 0;
    overflow_seen = false;
    std::vector<uint8_t> p;
    put16(p, 5);
    p.insert(p.end(), {'a', 'b', 'c'});
    Frame f = send_recv(0x04, p);
    check(got_ok4(f, 8, 3) && prog_mem[5] == 'a' && prog_mem[6] == 'b' &&
              prog_mem[7] == 'c' && load_wr_count == 3 && !overflow_seen,
          "LOAD normal offset5 len3");
    std::vector<uint8_t> z;
    put16(z, 8);
    Frame f2 = send_recv(0x04, z);
    check(got_ok4(f2, 8, 0), "LOAD zero-length chunk");
  }
  // LOAD combinational overflow on final write, then shell preflight limit
  {
    load_wr_count = 0;
    overflow_seen = false;
    std::vector<uint8_t> p;
    put16(p, 4094);
    p.push_back(0x11);
    p.push_back(0x22);
    Frame f = send_recv(0x04, p);
    check(got_error(f, 0x05) && overflow_seen,
          "LOAD overflow -> ERR_LOAD_OVERFLOW");
    check(got_error(send_recv(4, {255, 15, 1, 2}), 5) && load_wr_count == 2,
          "LOAD preflight");
  }
  // LOAD bad CRC: atomic rejection, no mutation / no engine writes
  {
    prog_mem[10] = 0xAA;
    prog_mem[11] = 0xBB;
    int before = load_wr_count;
    std::vector<uint8_t> p;
    put16(p, 10);
    p.push_back(0x00);
    p.push_back(0x00);
    Frame f = send_recv(0x04, p, true);
    ticks(20);
    check(got_error(f, 0x01) && prog_mem[10] == 0xAA && prog_mem[11] == 0xBB &&
              load_wr_count == before,
          "bad CRC LOAD atomic rejection");
  }
  // PING bad CRC
  {
    Frame f = send_recv(0x01, {'x'}, true);
    check(got_error(f, 0x01), "bad CRC PING -> ERR_BAD_CRC");
  }
  // Oversized header: reply immediately on LEN=513 header alone, no payload
  // sent (§2)
  {
    txbuf.clear();
    send_bytes({0x55, 0x50, 0x01, 0x01, 0x02});
    Frame f = recv_frame(500);
    check(got_error(f, 0x03), "oversized LEN=513 header immediate ERR_BAD_LEN");
    send_bytes(build_frame(3, {}));
    send_bytes(std::vector<uint8_t>(508));
    check(got_error(send_recv(99, {}), 2) && eng_reset_seen == 1,
          "discard embedded RESET and reject unknown cmd");
    do_reset();
  }
  {
    send_bytes({0x55, 0x50, 1, 1, 2});
    bool immediate = got_error(recv_frame(50), 3);
    ticks(300);
    auto reset = send_recv(3, {}, false, 100);
    auto ping = send_recv(1, {42}, false, 100);
    check(immediate && reset.type == 0x80 && eng_reset_seen == 1 &&
              ping.type == 0x81 && ping.payload == std::vector<uint8_t>{42},
          "truncated oversized PING expires before RESET and PING");
    do_reset();
    send_bytes({0x55, 0x50, 1, 32, 0, 0x55});
    ticks(256);
    check(send_recv(1, {}, false, 100).type == 0x81,
          "incomplete payload expires after 256 idle clocks");
    do_reset();
    for (auto b : build_frame(1, {0x55, 0x50})) {
      send_byte(b);
      ticks(255);
    }
    auto pong = recv_frame(100);
    check(pong.type == 0x81 && pong.payload == std::vector<uint8_t>{0x55, 0x50},
          "each accepted byte restarts the frame timeout");
    do_reset();
  }
  // EXEC zero args, INT64 result, exact cycles==1 (1-cycle engine)
  {
    set_result(0x00, 0x01, 42, {}, 1, 1, 0, 0);
    arg_wr_count = 0;
    Frame f = send_recv(0x05, {});
    bool ok = f.ok && f.type == 0x85 && f.payload.size() == 28 &&
              f.payload[0] == 0 && f.payload[1] == 0x01 &&
              rd16(f.payload, 2) == 0 && (int64_t)rd64(f.payload, 4) == 42 &&
              rd64(f.payload, 12) == 1 && rd32(f.payload, 20) == 1 &&
              last_arg_len == 0 && arg_wr_count == 0;
    check(ok, "EXEC zero-args INT64=42 cycles==1");
  }
  // LED accept: solid ON after STATUS_OK (sample shortly after done+frame)
  {
    size_t m = led_hist.size();
    ticks(24);
    bool all1 = led_hist.size() > m;
    for (size_t i = m; i < led_hist.size(); i++)
      all1 = all1 && led_hist[i] == 1;
    check(all1, "led accept solid ON after STATUS_OK");
  }
  // EXEC typed args: INT64(-5) BOOL UNIT BYTESTRING("hi"); fake echoes arg0;
  // cycles==5
  {
    std::vector<uint8_t> a = {0x00, 4};
    a.push_back(0x01);
    put64(a, (uint64_t)-5);
    a.push_back(0x02);
    a.push_back(0x01);
    a.push_back(0x03);
    a.push_back(0x04);
    put16(a, 2);
    a.push_back('h');
    a.push_back('i');
    set_result(0x00, 0x01, 0, {}, 5, 11, 2, 3);
    echo_i64 = true;
    arg_wr_count = 0;
    Frame f = send_recv(0x05, a);
    echo_i64 = false;
    bool streamed = last_arg_len == (int)a.size() &&
                    arg_wr_count == (int)a.size() &&
                    std::memcmp(arg_mem.data(), a.data(), a.size()) == 0;
    bool ok = f.ok && f.payload.size() == 28 &&
              (int64_t)rd64(f.payload, 4) == -5 && rd64(f.payload, 12) == 5 &&
              rd32(f.payload, 20) == 11 && rd16(f.payload, 24) == 2 &&
              rd16(f.payload, 26) == 3;
    check(ok && streamed,
          "EXEC typed args streamed verbatim, INT64 echo cycles==5");
  }
  // EXEC BYTESTRING result via res_rd port, cycles==3
  {
    std::vector<uint8_t> bytes = {0xDE, 0xAD, 0x00, 0xFF, 0x55};
    set_result(0x00, 0x04, 0, bytes, 3, 7, 1, 2);
    Frame f = send_recv(0x05, {0x00, 0});
    bool ok = f.ok && f.payload.size() == 33 && f.payload[1] == 0x04 &&
              rd16(f.payload, 2) == 5 && rd64(f.payload, 12) == 3 &&
              std::equal(bytes.begin(), bytes.end(), f.payload.begin() + 28);
    check(ok, "EXEC BYTESTRING result len5 cycles==3");
  }
  // EXEC BIGINT result (val_type 0x07, signed LE bytes in trailing val_bytes),
  // cycles==2
  {
    std::vector<uint8_t> bytes = {0x85, 0xFF, 0xFF, 0xFF,
                                  0xFF, 0xFF, 0xFF, 0xFF}; // -123
    set_result(0x00, 0x07, 0, bytes, 2, 9, 0, 4);
    Frame f = send_recv(0x05, {});
    bool ok = f.ok && f.payload.size() == 36 && f.payload[1] == 0x07 &&
              rd16(f.payload, 2) == 8 && rd64(f.payload, 12) == 2 &&
              std::equal(bytes.begin(), bytes.end(), f.payload.begin() + 28);
    check(ok, "EXEC BIGINT result len8 cycles==2");
  }
  // EXEC ERROR result (STATUS_ERR_EVAL, VAL_NONE), cycles==4 + LED error blink
  {
    set_result(0x01, 0x00, 0, {}, 4, 3, 0, 1);
    Frame f = send_recv(0x05, {});
    check(f.ok && f.payload.size() == 28 && f.payload[0] == 0x01 &&
              f.payload[1] == 0x00 && rd64(f.payload, 12) == 4,
          "EXEC ERROR status cycles==4");
    size_t m = led_hist.size();
    ticks(64);
    check(led_seen(m, led_hist.size(), 0) && led_seen(m, led_hist.size(), 1),
          "led error pattern not solid");
  }
  // LED busy flicker during long exec
  {
    set_result(0x00, 0x01, 1, {}, 300, 300, 0, 0);
    txbuf.clear();
    int starts = exec_start_seen;
    send_bytes(build_frame(0x05, {}));
    for (int i = 0; i < 5000 && exec_start_seen == starts; i++)
      step();
    size_t m = led_hist.size();
    ticks(160);
    check(led_transitions(m, led_hist.size()) >= 2,
          "led busy flicker while exec_busy");
    check(got_error(send_recv(4, {0, 0, 1}), 4) &&
              got_error(send_recv(5, {}), 4),
          "busy LOAD and EXEC");
    Frame f = recv_frame(5000);
    check(f.ok && f.payload.size() == 28 && rd64(f.payload, 12) == 300,
          "EXEC long cycles==300");
  }
  auto start_stream = [] {
    do_reset();
    set_result(0, 1, 42, {}, 1000000, 1, 0, 0);
    send_bytes(build_frame(5, {0, 2, 1, 0xe0, 0, 0, 0, 0, 0, 0, 0, 4, 0, 0}));
    ticks(20);
    if (!eng_busy)
      std::abort();
    dut->stream_ready = 0;
  };
  auto result_ok = [] {
    Frame result = recv_frame(200);
    return result.type == 0x85 && result.payload.size() == 28 &&
           rd64(result.payload, 4) == 42;
  };
  {
    start_stream();
    check(got_error(send_recv(6, {0, 0, 1}), 3) &&
              got_error(send_recv(6, {0, 0, 1, 224, 1}, true), 1),
          "busy STREAM validates length and CRC");
    auto rejected = [](uint8_t seq, uint8_t flags, uint8_t id = 224) {
      return got_error(send_recv(6, {seq, 0, flags, id, 99}, false, 100), 2);
    };
    check(rejected(0, 0) && rejected(1, 1) && rejected(0, 5),
          "STREAM requires FIRST, seq=0 and no reserved flags");
    auto stream_once = [](uint16_t seq, uint8_t flags,
                          const std::vector<uint8_t> &chunk, bool finish) {
      std::vector<uint8_t> p;
      put16(p, seq);
      p.push_back(flags);
      p.push_back(224);
      p.insert(p.end(), chunk.begin(), chunk.end());
      stream_wr_count = 0;
      send_bytes(build_frame(6, p));
      ticks(2);
      bool stable = true;
      for (size_t i = 0; i < chunk.size(); ++i) {
        for (int stall = 0; stall < 5; ++stall) {
          stable &= dut->stream_wr_en && dut->stream_wr_data == chunk[i] &&
                    dut->stream_flags == flags && dut->stream_builtin_id == 224 &&
                    dut->stream_last == ((flags & 2) && i + 1 == chunk.size()) &&
                    txbuf.empty() && stream_wr_count == int(i);
          step();
        }
        dut->stream_ready = 1;
        step();
        dut->stream_ready = 0;
      }
      if (finish) {
        tx_stall_cycles = 20;
        eng_done = true;
      }
      Frame f = recv_frame(200);
      return stable && got_ok4(f, seq, chunk.size()) &&
             stream_wr_count == int(chunk.size()) &&
             std::equal(chunk.begin(), chunk.end(), stream_mem.begin()) &&
             last_stream_flags == flags && last_stream_id == 224;
    };
    std::vector<uint8_t> first(508);
    for (unsigned i = 0; i < first.size(); ++i)
      first[i] = i * 37;
    check(stream_once(0, 1, first, false) && !last_count,
          "STREAM 508 bytes stable through stalls, ACK after acceptance");
    check(rejected(2, 0) && rejected(1, 1) && rejected(1, 2, 225),
          "STREAM rejects sequence gap, repeated FIRST and changed builtin");
    check(stream_once(1, 0, {1, 2}, false) && !last_count,
          "STREAM middle chunk counts bytes independently");
    check(stream_once(2, 2, {'a', 'b', 'c'}, true) && last_count == 1,
          "STREAM FINAL last only on accepted final byte");
    check(result_ok() && !stall_violations, "STREAM final ACK precedes RESULT");
    start_stream();
    check(got_ok4(send_recv(6, {0, 0, 3, 224}), 0, 0) && !stream_wr_count &&
              last_count == 1 && rejected(1, 2),
          "empty FINAL closes stream with stream_last EOF and zero byte writes");
    eng_done = true;
    check(result_ok(), "RESULT after empty FINAL");
  }
  {
    start_stream();
    send_bytes(build_frame(6, {0, 0, 3, 224, 11, 12}));
    ticks(4);
    dut->stream_ready = 1;
    step();
    dut->stream_ready = 0;
    ticks(300);
    bool stalled = dut->stream_wr_en && dut->stream_last && txbuf.empty();
    eng_done = true;
    check(stalled && result_ok() && !dut->stream_wr_en && stream_wr_count == 1 &&
              send_recv(1, {}).type == 0x81,
          "early done aborts stalled replay, RESULT without false ACK");
    start_stream();
    send_bytes(build_frame(6, {0, 0, 3, 224, 11, 12}));
    ticks(4);
    check(got_error(send_recv(3, {}, true), 1) && dut->stream_wr_en &&
              dut->stream_wr_data == 11 && !eng_reset_seen,
          "bad CRC RESET cannot cancel stalled STREAM");
    auto f = send_recv(3, {}, false, 100);
    check(f.type == 0x80 && f.payload.empty() && eng_reset_seen == 1 &&
              !dut->stream_wr_en && !stream_wr_count &&
              send_recv(1, {}).type == 0x81,
          "RESET interrupts stalled STREAM and releases receiver");
    start_stream();
    send_bytes(build_frame(6, {0, 0, 3, 224, 11, 12}));
    ticks(2);
    bool busy = got_error(send_recv(6, {1, 0, 2, 225, 55, 66}), 4);
    dut->stream_ready = 1;
    auto ack = recv_frame(100);
    check(busy && got_ok4(ack, 0, 2) && stream_wr_count == 2 &&
              stream_mem[0] == 11 && stream_mem[1] == 12 && last_count == 1 &&
              last_stream_flags == 3 && last_stream_id == 224,
          "overlapping payload cannot overwrite the replay RAM or metadata");
    start_stream();
    send_bytes(build_frame(6, {0, 0, 3, 224, 42}));
    ticks(2);
    eng_done = true;
    dut->stream_ready = 1;
    check(result_ok() && !stream_wr_count && !last_count,
          "early done takes priority over ready on the final byte");
    do_reset();
  }
  // TX stall: hold tx_ready=0 mid-response; tx_valid/tx_data must hold, frame
  // intact after
  {
    tx_stall_cycles = 0;
    stall_violations = 0;
    prev_stalled = false;
    txbuf.clear();
    send_bytes(build_frame(0x01, {'s', 't', 'a', 'l', 'l', 'm', 'e'}));
    tx_stall_cycles = 40; // engaged before/during response drain in recv loop
    Frame f = recv_frame(30000);
    bool ok = f.ok && f.type == 0x81 &&
              f.payload ==
                  std::vector<uint8_t>({'s', 't', 'a', 'l', 'l', 'm', 'e'}) &&
              stall_violations == 0;
    check(ok, "TX stall holds valid/data, frame intact on release");
  }
  {
    std::vector<uint8_t> args(512), bytes(256);
    args[1] = 1;
    args[2] = 4;
    args[3] = 251;
    args[4] = 1;
    for (unsigned i = 5; i < 512; ++i)
      args[i] = (i * 137) ^ (i >> 8);
    for (unsigned i = 0; i < 256; ++i)
      bytes[i] = i ^ 0x5a;
    set_result(0, 4, 0, bytes, 65539, 0x12345678, 0xabcd, 0x3456);
    arg_wr_count = 0;
    Frame f = send_recv(5, args, false, 70000);
    check(f.ok && f.type == 0x85 && f.payload.size() == 284 &&
              rd16(f.payload, 2) == 256 && rd64(f.payload, 12) == 65539 &&
              rd32(f.payload, 20) == 0x12345678 &&
              rd16(f.payload, 24) == 0xabcd && rd16(f.payload, 26) == 0x3456 &&
              std::equal(bytes.begin(), bytes.end(), f.payload.begin() + 28) &&
              arg_wr_count == 512 && last_arg_len == 512 && arg_mem == args,
          "512-byte replay, 256-byte synchronous result and counter carry");
    int starts = exec_start_seen;
    check(got_error(send_recv(5, args, true), 1) && starts == exec_start_seen &&
              arg_wr_count == 512,
          "bad CRC EXEC has no engine side effects");
    check(got_error(send_recv(1, std::vector<uint8_t>(65)), 3) &&
              got_error(send_recv(2, {0}), 3) &&
              got_error(send_recv(3, {0}), 3) &&
              got_error(send_recv(4, {0}), 3) &&
              got_error(send_recv(6, {0, 0, 0}), 3),
          "command-specific length limits");
  }
  std::printf("passed=%d failed=%d cycles=%llu\n", passed, failed,
              (unsigned long long)sim_cycles);
  delete dut;
  dut = nullptr;
  return failed ? 1 : 0;
}
