.PHONY: help golden clean build-uplc2rtl fw-xip synth-cek synth-pq-xip synth-rtl synth-all flash-meta flash-cek flash-pq-xip flash-fib flash-vesting test-bx test-crypto test-xip-smoke test-cek test-uplc2rtl test-cli test-all

SHELL := /usr/bin/env bash
BUILD := build
UPLC2RTL := compiler/uplc2rtl/target/release/uplc2rtl

BX_SRCS := hw/bx/pll_48mhz.v hw/bx/usb_fs_rx.v hw/bx/usb_fs_tx.v hw/bx/usb_fs_pe.v \
           hw/bx/usb_serial_ctrl_ep.v hw/bx/usb_uart_bridge_ep.v hw/bx/usb_cdc_core.v \
           hw/bx/cdc_byte_sync.v hw/bx/proto_framer.v hw/bx/led_status.v \
           hw/bx/bx_shell_core.v hw/bx/bx_shell.v

## Show this help message
help:
	@echo "uplc-fpga — Untyped Plutus Core on TinyFPGA BX (iCE40LP8K-CM81)"
	@echo ""
	@echo "Targets:"
	@grep -E '^## ' -A1 Makefile | awk '/^## /{doc=substr($$0,4)} /^[a-zA-Z0-9_-]+:/{printf "  %-22s %s\n", substr($$1,1,length($$1)-1), doc}'

## Regenerate .flat golden vectors and cross-check vs uplcrane
golden:
	python3 tests/golden/ref_cek.py build-golden .

## Build freestanding RV32I SPI-Flash XIP crypto + QuantumDingo PQ firmware (0x50000+)
fw-xip:
	fw/crypto_xip/build.sh

## Build release uplc2rtl Rust compiler (always checks Cargo freshness)
build-uplc2rtl:
	cargo build --release --manifest-path compiler/uplc2rtl/Cargo.toml

## Synthesize + PnR uplc-cek-bx.bin (USB-CDC + Hardware CEK + SHA-256 + BLAKE2b)
synth-cek:
	@set -euo pipefail; mkdir -p $(BUILD); \
	yosys -q -p "synth_ice40 -top uplc_cek_bx_top -json $(BUILD)/uplc-cek-bx.json" \
	  $(BX_SRCS) hw/crypto/sha256_core.v hw/crypto/blake2b_core.v hw/cek/uplc_cek_engine.v hw/cek/uplc_cek_bx_top.v; \
	nextpnr-ice40 --lp8k --package cm81 --pcf hw/bx/pins.pcf --pre-pack hw/bx/clocks.py --pre-place hw/xip/constant_lut.py \
	  --json $(BUILD)/uplc-cek-bx.json --asc $(BUILD)/uplc-cek-bx.asc > $(BUILD)/uplc-cek-bx.pnr.log 2>&1; \
	icepack -s $(BUILD)/uplc-cek-bx.asc $(BUILD)/uplc-cek-bx.bin.tmp; \
	mv $(BUILD)/uplc-cek-bx.bin.tmp $(BUILD)/uplc-cek-bx.bin; \
	grep -E "ICESTORM_LC:|ICESTORM_RAM:|Max frequency for clock" $(BUILD)/uplc-cek-bx.pnr.log | tail -n 6

## Synthesize + PnR uplc-pq-xip-bx.bin (USB-CDC + RV32I SPI-Flash XIP + SHA-256 + Keccak-f[1600])
synth-pq-xip:
	@set -euo pipefail; mkdir -p $(BUILD); \
	yosys -q -p "synth_ice40 -top pq_xip_bx_top -json $(BUILD)/uplc-pq-xip-bx.json" \
	  $(BX_SRCS) hw/crypto/sha256_core.v hw/crypto/keccak_core.v hw/xip/rv32i_xip_cpu.v \
	  hw/xip/spi_flash_xip.v hw/xip/crypto_xip_coproc.v hw/xip/pq_xip_engine.v hw/xip/pq_xip_bx_top.v; \
	nextpnr-ice40 --lp8k --package cm81 --pcf hw/bx/pins_xip.pcf --pre-pack hw/bx/clocks.py --pre-place hw/xip/constant_lut.py \
	  --json $(BUILD)/uplc-pq-xip-bx.json --asc $(BUILD)/uplc-pq-xip-bx.asc > $(BUILD)/uplc-pq-xip-bx.pnr.log 2>&1; \
	icepack -s $(BUILD)/uplc-pq-xip-bx.asc $(BUILD)/uplc-pq-xip-bx.bin.tmp; \
	mv $(BUILD)/uplc-pq-xip-bx.bin.tmp $(BUILD)/uplc-pq-xip-bx.bin; \
	grep -E "ICESTORM_LC:|ICESTORM_RAM:|Max frequency for clock" $(BUILD)/uplc-pq-xip-bx.pnr.log | tail -n 6

## Synthesize + PnR uplc2rtl TinyFPGA BX bitstreams (fib, vesting, escrow, hashlock)
synth-rtl: build-uplc2rtl
	@set -euo pipefail; mkdir -p $(BUILD)/rtl; \
	for spec in "fib:examples/fib_fn.uplc:" "vesting:examples/vesting_validator.uplc:" "escrow:examples/escrow_validator.uplc:" "hashlock:examples/hashlock_sha256_validator.uplc:hw/crypto/sha256_core.v"; do \
	  name="$${spec%%:*}"; rest="$${spec#*:}"; src="$${rest%%:*}"; extra="$${rest#*:}"; \
	  echo "=== Building $${name}-rtl-bx.bin ==="; \
	  rm -rf "$(BUILD)/rtl/$$name" "$(BUILD)/$${name}-rtl-bx.bin.tmp"; \
	  $(UPLC2RTL) "$$src" --out "$(BUILD)/rtl/$$name" --name "$$name" --clock-mhz 16; \
	  yosys -q -p "synth_ice40 -top $${name}_bx_top -json $(BUILD)/$${name}-rtl-bx.json" \
	    $(BX_SRCS) $$extra "$(BUILD)/rtl/$${name}/$${name}_core.v" "$(BUILD)/rtl/$${name}/$${name}_bx_top.v"; \
	  nextpnr-ice40 --lp8k --package cm81 --pcf hw/bx/pins.pcf --pre-pack hw/bx/clocks.py --pre-place hw/xip/constant_lut.py \
	    --json "$(BUILD)/$${name}-rtl-bx.json" --asc "$(BUILD)/$${name}-rtl-bx.asc" > "$(BUILD)/$${name}-rtl-bx.pnr.log" 2>&1; \
	  icepack -s "$(BUILD)/$${name}-rtl-bx.asc" "$(BUILD)/$${name}-rtl-bx.bin.tmp"; \
	  mv "$(BUILD)/$${name}-rtl-bx.bin.tmp" "$(BUILD)/$${name}-rtl-bx.bin"; \
	  grep -E "ICESTORM_LC:|ICESTORM_RAM:|Max frequency for clock" "$(BUILD)/$${name}-rtl-bx.pnr.log" | tail -n 6; \
	done

## Synthesize + PnR all TinyFPGA BX bitstreams
synth-all: synth-cek synth-pq-xip synth-rtl

## Inspect TinyFPGA BX bootloader metadata over direct libusb (read-only)
flash-meta:
	python3 scripts/flash_bx.py --meta

## Flash uplc-cek-bx.bin to TinyFPGA BX (press reset button first)
flash-cek:
	python3 scripts/flash_bx.py -p $(BUILD)/uplc-cek-bx.bin

## Flash crypto_xip.bin @ 0x50000 + uplc-pq-xip-bx.bin in one pass (press reset button first)
flash-pq-xip:
	python3 scripts/flash_bx.py -u hw/xip/build/crypto_xip.bin -a 0x50000 -p $(BUILD)/uplc-pq-xip-bx.bin

## Flash fib-rtl-bx.bin to TinyFPGA BX (press reset button first)
flash-fib:
	python3 scripts/flash_bx.py -p $(BUILD)/fib-rtl-bx.bin

## Flash vesting-rtl-bx.bin to TinyFPGA BX (press reset button first)
flash-vesting:
	python3 scripts/flash_bx.py -p $(BUILD)/vesting-rtl-bx.bin

## Run Track 1 USB-CDC & bx_shell Verilator + PnR tests
test-bx:
	hw/bx/test_bx.sh

## Run Phase 1 hardware SHA-256, BLAKE2b, Keccak-f[1600], and BigInt tests
test-crypto:
	hw/crypto/test_crypto.sh

## Run Phase 2 RV32I SPI-Flash XIP smoke tests
test-xip-smoke:
	hw/xip/test_xip.sh smoke

## Run uplc-cek-bx Verilator differential suite (with real SHA-256 & BLAKE2b cores)
test-cek:
	hw/cek/test_cek.sh

## Run uplc2rtl Rust + Verilator differential + LP8K synthesis suite
test-uplc2rtl:
	cargo test --manifest-path compiler/uplc2rtl/Cargo.toml

## Run uplc-bx host CLI unit + E2E --sim Verilator tests
test-cli:
	cargo test --manifest-path cli/uplc-bx/Cargo.toml

## Run full verification suite
test-all: test-bx test-crypto test-xip-smoke test-cek test-uplc2rtl test-cli

## Remove generated build artifacts
clean:
	rm -rf $(BUILD) obj_dir
