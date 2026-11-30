#!/bin/bash
# Compile and run the self-checking testbench with Vivado xsim.
set -euo pipefail
XILINX_VIVADO=${XILINX_VIVADO:-$HOME/Xilinx/2026.1/Vivado}
export PATH="$XILINX_VIVADO/bin:$PATH"
ROOT=$(cd "$(dirname "$0")/.." && pwd)
mkdir -p "$ROOT/build/sim"
cd "$ROOT/build/sim"
xvhdl -2008 -nolog $(sed "s|^|$ROOT/|" "$ROOT/scripts/files.f") "$ROOT/tb/wtf555_tb.vhd"
xelab -nolog -debug off wtf555_tb -s wtf555_tb_sim
xsim wtf555_tb_sim -nolog -R | tee sim.out
grep -q "WTF555 TESTBENCH PASSED" sim.out
