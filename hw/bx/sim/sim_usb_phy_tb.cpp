// SPDX-License-Identifier: Apache-2.0
// Host-side FS bus functional model. No accesses to internal device state.
#include "Vusb_cdc_core.h"
#include <algorithm>
#include <cstdio>
#include <cstdlib>
#include <vector>

using Bytes = std::vector<uint8_t>;
static Vusb_cdc_core dut;
static unsigned checks, clocks;
static Bytes received;
static uint8_t address;
enum {
  OUT = 1,
  IN = 9,
  SETUP = 13,
  DATA0 = 3,
  DATA1 = 11,
  ACK = 2,
  NAK = 10,
  STALL = 14
};

static void require(bool ok, const char *message) {
  if (!ok) {
    std::fprintf(stderr, "clock %u after %u checks: %s\n", clocks, checks,
                 message);
    std::exit(1);
  }
}
static void pass(const char *test) {
  std::printf("PASS %s\n", test);
  ++checks;
}
static void tick() {
  dut.clk = 0;
  dut.eval();
  if (dut.rx_ready && dut.rx_valid)
    received.push_back(dut.rx_data);
  dut.clk = 1;
  dut.eval();
  ++clocks;
}
static void line(bool p, bool n, unsigned cycles = 4) {
  dut.dp_in = p;
  dut.dn_in = n;
  for (unsigned i = 0; i < cycles; i++) {
    require(!dut.oe, "host/device collision");
    tick();
  }
}
static void idle(unsigned cycles = 12) { line(1, 0, cycles); }
static void reset_bus() {
  line(0, 0, 480000);
  require(dut.bus_reset && !dut.usb_configured, "bus reset");
  idle(48);
  address = 0;
}
static uint16_t crc16(const Bytes &bytes) {
  uint16_t c = 0xffff;
  for (auto b : bytes) {
    c ^= b;
    for (int i = 0; i < 8; i++)
      c = (c >> 1) ^ ((c & 1) ? 0xa001 : 0);
  }
  return ~c;
}
static uint8_t pid(int id) { return id | ((15 - id) << 4); }
static Bytes packet(int id, Bytes body = {}) {
  if (id == DATA0 || id == DATA1) {
    uint16_t c = crc16(body);
    body.push_back(c & 255);
    body.push_back(c >> 8);
  }
  body.insert(body.begin(), pid(id));
  return body;
}
struct End {
  unsigned se0 = 8, stretch = 0;
  bool wrong_j = false, extra_zero = false;
  bool se0_crossover = false, se1_crossover = false;
};
static void send(Bytes bytes, bool stuff = true, bool skew = false,
                 End end = {}) {
  bytes.insert(bytes.begin(), 0x80);
  bool j = true;
  int ones = 0, bit = 0;
  auto emit_bit = [&](bool next_j, bool transition, unsigned cycles) {
    if (transition && ((next_j && end.se0_crossover) ||
                       (!next_j && end.se1_crossover))) {
      bool p = next_j ? false : true;
      bool n = next_j ? false : true;
      line(p, n, 1);
      line(next_j, !next_j, cycles > 1 ? cycles - 1 : 1);
    } else {
      line(next_j, !next_j, cycles);
    }
  };
  for (auto b : bytes)
    for (int i = 0; i < 8; i++) {
      bool transition = false;
      if ((b >> i) & 1)
        ++ones;
      else {
        ones = 0;
        j = !j;
        transition = true;
      }
      // Optional isolated one-sample phase changes in a long packet.
      emit_bit(j, transition, skew && (++bit % 101) == 0 ? 5 : 4);
      if (ones == 6 && stuff) {
        ones = 0;
        j = !j;
        emit_bit(j, true, 4);
      }
    }
  line(j, !j, end.stretch);
  if (end.extra_zero)
    line(!j, j);
  line(0, 0, end.se0);
  if (end.wrong_j)
    line(0, 1);
  idle(4);
}
static void token(int id, int ep, bool damage = false, End end = {}) {
  unsigned word = address | (ep << 7);
  int crc = 31;
  for (int i = 0; i < 11; i++)
    crc = (crc >> 1) ^ (((crc ^ (word >> i)) & 1) ? 0x14 : 0);
  word |= ((crc ^ 31) ^ damage) << 11;
  send({pid(id), uint8_t(word), uint8_t(word >> 8)}, true, false, end);
}
static void expect(Bytes wanted) {
  unsigned wait = 0;
  while (!dut.oe && wait < 40) {
    tick();
    ++wait;
  }
  require(dut.oe && wait >= 8 && wait <= 30,
          "device turnaround outside 2..7.5 bit times");
  bool j = true;
  unsigned ones = 0, bits = 0, se0 = 0;
  Bytes got;
  while (dut.oe) {
    bool p = dut.dp_out, n = dut.dn_out;
    for (int i = 0; i < 4; i++) {
      require(dut.oe && dut.dp_out == p && dut.dn_out == n, "short bit");
      tick();
    }
    require(!(p && n), "SE1");
    if (!p && !n) {
      ++se0;
      continue;
    }
    if (se0) {
      require(p && se0 == 2 && !dut.oe, "bad EOP");
      break;
    }
    bool b = (p == j);
    j = p;
    if (ones == 6) {
      require(!b, "missing stuff bit");
      ones = 0;
      continue;
    }
    ones = b ? ones + 1 : 0;
    if ((bits % 8) == 0)
      got.push_back(0);
    got.back() |= b << (bits % 8);
    ++bits;
    require(bits < 600, "runaway TX");
  }
  wanted.insert(wanted.begin(), 0x80);
  if (got != wanted) {
    for (auto &bytes : {got, wanted}) {
      for (auto b : bytes)
        std::fprintf(stderr, "%02x ", b);
      std::fprintf(stderr, "\n");
    }
  }
  require(got == wanted && bits % 8 == 0 && se0 == 2 && ones != 6,
          "packet mismatch (actual, expected)");
  idle();
}
static void ack() {
  send(packet(ACK));
  idle();
}
static void out(int ep, int id, Bytes payload, int reply = ACK) {
  token(OUT, ep);
  idle();
  send(packet(id, payload));
  expect(packet(reply));
}
static void setup(int type, int req, unsigned value, unsigned len,
                  unsigned index = 0) {
  token(SETUP, 0);
  idle();
  send(packet(DATA0,
              {uint8_t(type), uint8_t(req), uint8_t(value), uint8_t(value >> 8),
               uint8_t(index), uint8_t(index >> 8), uint8_t(len),
               uint8_t(len >> 8)}));
  expect(packet(ACK));
}
static void status_in() {
  token(IN, 0);
  expect(packet(DATA1));
  ack();
}
static void read_ctrl(int type, int req, int value, unsigned len,
                      const Bytes &response) {
  setup(type, req, value, len);
  int toggle = DATA1;
  for (size_t i = 0; i < response.size(); i += 64) {
    Bytes part(response.begin() + i,
               response.begin() + std::min(i + 64, response.size()));
    token(IN, 0);
    expect(packet(toggle, part));
    ack();
    toggle = toggle == DATA1 ? DATA0 : DATA1;
  }
  out(0, DATA1, {});
}
static void enqueue(const Bytes &bytes) {
  for (auto b : bytes) {
    dut.tx_data = b;
    dut.tx_valid = 1;
    require(dut.tx_ready, "device IN queue unexpectedly full");
    tick();
  }
  dut.tx_valid = 0;
}
int main(int argc, char **argv) {
  Verilated::commandArgs(argc, argv);
  dut.rst = 1;
  idle(10);
  dut.rst = 0;
  reset_bus();
  const Bytes device = {18,   1, 0,    2, 0xef, 2, 1, 64, 9,
                        0x12, 1, 0x21, 0, 1,    0, 0, 0,  1};
  const Bytes config = {
      9, 2, 75,   0, 2,  1,  0,  0x80, 50, 8, 11,   0,    2,    2, 2,
      1, 0, 9,    4, 0,  0,  1,  2,    2,  1, 0,    5,    0x24, 0, 0x10,
      1, 5, 0x24, 1, 0,  1,  4,  0x24, 2,  2, 5,    0x24, 6,    0, 1,
      7, 5, 0x81, 3, 16, 0,  16, 9,    4,  1, 0,    2,    10,   0, 0,
      0, 7, 5,    2, 2,  64, 0,  0,    7,  5, 0x82, 2,    64,   0, 0};
  read_ctrl(0x80, 6, 0x100, 8, Bytes(device.begin(), device.begin() + 8));
  pass("bus reset and first 8 device bytes");
  setup(0, 5, 37, 0);
  token(IN, 0);
  expect(packet(DATA1)); // no ACK yet
  status_in();
  token(IN, 0);
  idle(48); // old address is silent
  address = 37;
  read_ctrl(0x80, 6, 0x100, 255, device);
  pass("SET_ADDRESS after ACK and full device descriptor");
  read_ctrl(0x80, 6, 0x200, 9, Bytes(config.begin(), config.begin() + 9));
  read_ctrl(0x80, 6, 0x200, 255, config);
  pass("configuration header, IAD, CDC functions and 64+11 byte transfer");
  setup(0x80, 6, 0x600, 10);
  token(IN, 0);
  expect(packet(STALL));
  read_ctrl(0x80, 0, 0, 2, {0, 0});
  pass("unsupported descriptor STALL followed by GET_STATUS");
  setup(0, 9, 1, 0);
  status_in();
  require(dut.usb_configured, "SET_CONFIGURATION not committed");
  read_ctrl(0x80, 8, 0, 1, {1});
  token(IN, 1);
  expect(packet(DATA0, {0xa1, 0x20, 0, 0, 0, 0, 2, 0, 3, 0}));
  ack();
  token(IN, 1);
  expect(packet(NAK));
  pass("configuration and SERIAL_STATE notification");
  read_ctrl(0xa1, 0x21, 0, 7, {0, 0xc2, 1, 0, 0, 0, 8});
  Bytes coding = {0x80, 0x25, 0, 0, 0, 0, 8};
  setup(0x21, 0x20, 0, 7);
  out(0, DATA1, coding);
  status_in();
  read_ctrl(0xa1, 0x21, 0, 7, coding);
  setup(0x21, 0x22, 3, 0);
  status_in();
  pass("CDC GET/SET_LINE_CODING and SET_CONTROL_LINE_STATE");

  Bytes block(64, 0xff);
  for (int i = 1; i < 64; i += 2)
    block[i] = i;
  token(IN, 2, true);
  idle(48);
  token(OUT, 2);
  idle();
  auto corrupt = packet(DATA0, block);
  corrupt.back() ^= 1;
  send(corrupt);
  idle(48);
  token(OUT, 2);
  idle();
  send(packet(DATA0, block), false);
  idle(48);
  require(!dut.rx_valid, "unvalidated bytes leaked");
  pass("bad CRC5, CRC16 and stuffing rejected");
  token(OUT, 2);
  idle();
  send(packet(DATA0, block), true, true);
  expect(packet(ACK));
  out(2, DATA0, block);
  out(2, DATA1, {1, 2}, NAK);
  dut.rx_ready = 1;
  idle(256);
  require(received == block, "bulk OUT content or duplicate");
  out(2, DATA1, {1, 2});
  block.push_back(1);
  block.push_back(2);
  require(received == block, "second OUT content");
  block.resize(64);
  pass("bulk OUT with phase drift, duplicate ACK, backpressure and retry");
  token(IN, 2);
  expect(packet(NAK));
  enqueue(block);
  token(IN, 2);
  expect(packet(DATA0, block));
  require(!dut.tx_ready, "unacked IN overwritten");
  token(IN, 2);
  expect(packet(DATA0, block));
  ack();
  token(IN, 2);
  expect(packet(DATA1));
  ack();
  token(IN, 2);
  expect(packet(NAK));
  pass("bulk IN retransmission, stuffing and terminating ZLP");
  enqueue({0x55, 0x50, 0xff, 0, 0xff});
  token(IN, 2);
  expect(packet(DATA0, {0x55, 0x50, 0xff, 0, 0xff}));
  ack();
  pass("short bulk IN");
  // Exercise both token CRC5 and data CRC16 at the actual USB pins.
  setup(0, 5, 5, 0);
  status_in();
  address = 5;
  auto transfer = [](End end, uint8_t b, int toggle) {
    token(OUT, 2, false, end);
    idle();
    size_t before = received.size();
    send(packet(toggle, {b}), true, false, end);
    expect(packet(ACK));
    require(received.size() == before + 1 && received.back() == b,
            "OUT byte after varied EOP");
  };
  transfer({6, 0}, 0, DATA0);
  pass("OUT addr 5 ep 2 with 125 ns SE0");
  transfer({8, 3}, 1, DATA1);
  pass("OUT addr 5 ep 2 with three-clock dribble");

  // Select CRC tails ending in 0..5 ones and in a required stuff bit.
  // Count the actual run after stuffing, including runs crossing octets.
  int samples[7] = {-1, -1, -1, -1, -1, -1, -1};
  for (int b = 0; b < 256; ++b) {
    int run = 0;
    for (auto byte : packet(DATA0, {uint8_t(b)}))
      for (int bit = 0; bit < 8; ++bit)
        run = (byte >> bit) & 1 ? run % 6 + 1 : 0;
    samples[run] = b;
  }
  int toggle = DATA0;
  for (unsigned run = 0; run <= 6; ++run) {
    require(samples[run] >= 0, "missing terminal stuffing pattern");
    for (unsigned width = 4; width <= 10; ++width)
      for (unsigned phase = 0; phase < 4; ++phase) {
        transfer({width, phase}, samples[run], toggle);
        toggle = toggle == DATA0 ? DATA1 : DATA0;
      }
  }
  pass("196 SE0 width, terminal phase and CRC stuffing combinations");

  for (End end : {End{1}, End{2}, End{16}, End{8, 0, true},
                  End{8, 0, false, true}, End{8, 28}}) {
    token(OUT, 2);
    idle();
    send(packet(DATA0, {0}), true, false, end);
    idle(48); // no ACK
  }
  token(OUT, 2, true, {6, 3});
  idle();
  send(packet(DATA0, {1}));
  idle(48);
  token(OUT, 2);
  idle();
  send(corrupt, true, false, {6, 3});
  idle(48);
  token(OUT, 2);
  idle();
  send(packet(DATA0, {uint8_t(samples[6])}), false);
  idle(48);
  transfer({8, 0}, 0x55, DATA0);
  pass("reject malformed SE0/J, partial data, bad CRC and missing stuffing");

  // Regression: 1-clock SE0 (K->J) and 1-clock SE1 (J->K) transition crossovers
  // simulating differential rise/fall skew on real iCE40 pins.
  {
    End glitch{8, 0, false, false, true, true};
    size_t before = received.size();
    token(OUT, 2, false, glitch);
    idle();
    send(packet(DATA1, block), true, true, glitch);
    expect(packet(ACK));
    idle(256);
    require(received.size() == before + block.size() &&
                std::equal(block.begin(), block.end(),
                           received.begin() + before),
            "64B OUT with 1-clock SE0/SE1 crossover glitches");
    pass("64B bulk OUT with 1-clock SE0 and SE1 crossover glitches");
  }

  // Regression: CLEAR_FEATURE(ENDPOINT_HALT) on EP 0x02 and EP 0x82 resets
  // data toggles to DATA0 without STALLing EP0 (required by macOS ACM / libusb).
  {
    setup(0x02, 1, 0, 0, 0x02);
    status_in();
    size_t before = received.size();
    out(2, DATA0, {0xaa, 0x55});
    idle(64);
    require(received.size() == before + 2 && received[before] == 0xaa &&
                received[before + 1] == 0x55,
            "CLEAR_FEATURE(EP 0x02) toggle reset");

    enqueue({0xde, 0xad});
    token(IN, 2);
    expect(packet(DATA1, {0xde, 0xad}));
    // Simulate missed ACK, then host calls CLEAR_FEATURE(ENDPOINT_HALT) on EP 0x82.
    setup(0x02, 1, 0, 0, 0x82);
    status_in();
    token(IN, 2);
    expect(packet(DATA0, {0xde, 0xad}));
    ack();
    pass("CLEAR_FEATURE(ENDPOINT_HALT) resets EP 0x02 and EP 0x82 toggles");
  }

  reset_bus();
  read_ctrl(0x80, 8, 0, 1, {0});
  pass("bus reset restores address and configuration");
  std::printf("USB passed=%u clocks=%u\n", checks, clocks);
  dut.final();
}
