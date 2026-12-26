{
  description = "uplc-fpga: Untyped Plutus Core (UPLC) on TinyFPGA BX (iCE40LP8K-CM81)";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    # Binary-cached Darwin/Linux pin for iCE40 FPGA synthesis & PnR (avoids libftdi-1.6rc1 Python 3.14 SWIG breakage)
    nixpkgs-fpga.url = "github:NixOS/nixpkgs/da469ebd170db5b0c9b958cd98ae48f78a39aaf4";
  };

  outputs = { self, nixpkgs, nixpkgs-fpga }:
    let
      systems = [ "aarch64-darwin" "x86_64-darwin" "x86_64-linux" "aarch64-linux" ];
      forAllSystems = f: nixpkgs.lib.genAttrs systems (system:
        f nixpkgs.legacyPackages.${system} nixpkgs-fpga.legacyPackages.${system});
    in
    {
      devShells = forAllSystems (pkgs: fpgaPkgs: {
        default = pkgs.mkShell {
          name = "uplc-fpga";
          packages = [
            # Lattice iCE40 open-source FPGA synthesis & PnR toolchain (binary-cached)
            fpgaPkgs.yosys
            fpgaPkgs.nextpnr
            fpgaPkgs.icestorm

            # TinyFPGA BX programmer (from Python 3.12 pin so pkg_resources works)
            fpgaPkgs.tinyprog

            # Verilog simulation & verification
            pkgs.verilator
            pkgs.iverilog

            # Rust toolchain (uplc2rtl compiler + uplc-bx host CLI)
            pkgs.rustc
            pkgs.cargo

            # Bare-metal RV32I cross-compiler (Clang/LLD/LLVM for Phase 2 SPI-Flash XIP firmware)
            pkgs.llvmPackages.clang-unwrapped
            pkgs.llvmPackages.lld
            pkgs.llvmPackages.llvm

            # Python + pyserial (reference CEK oracle, golden vector generator, USB-CDC helpers)
            (pkgs.python3.withPackages (ps: [ ps.pyserial ]))

            # Build tooling
            pkgs.gnumake
          ];

          shellHook = ''
            export UPLC_FPGA_ROOT="$PWD"
          '';
        };
      });
    };
}
