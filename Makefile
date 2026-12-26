.PHONY: help golden clean synth-all test-all

SHELL := /usr/bin/env bash
BUILD := build

## Show this help message
help:
	@echo "uplc-fpga — Untyped Plutus Core on TinyFPGA BX (iCE40LP8K-CM81)"
	@echo ""
	@echo "Targets:"
	@grep -E '^## ' -A1 Makefile | awk '/^## /{doc=substr($$0,4)} /^[a-zA-Z0-9_-]+:/{printf "  %-22s %s\n", substr($$1,1,length($$1)-1), doc}'

## Regenerate .flat golden vectors and cross-check vs uplcrane
golden:
	python3 tests/golden/ref_cek.py build-golden .

## Remove generated build artifacts
clean:
	rm -rf $(BUILD) obj_dir
