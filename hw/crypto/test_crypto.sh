#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
if [[ -z ${IN_NIX_SHELL:-} ]]; then
    exec timeout 3600 nix develop -c bash hw/crypto/test_crypto.sh
fi
hw/crypto/test_hashes.sh
hw/crypto/test_keccak.sh
hw/crypto/test_bigint.sh
