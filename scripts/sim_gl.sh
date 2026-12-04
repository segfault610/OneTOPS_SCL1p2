#!/usr/bin/env bash
# Zero-delay gate-level simulation of the routed accel_top with rtl/accel/tb/tb_accel_top.sv.
# Netlist: pnr/out/accel_top_gl.v (pnr/signoff.tcl writes it: post-route, with CTS cells, without fillers).
# Timing is checked by STA (pnr/signoff.tcl), not here: Icarus 14 does not apply this SDF to the SCL cell models
# (the flip-flop clock-to-Q stays 0 with $sdf_annotate, even with -gspecify -ginterconnect).
# Writes sim/gl/ (gitignored).
set -e
ROOT="$(cd "$(dirname "$0")/.." && pwd)"; cd "$ROOT"; mkdir -p sim/gl
CELLS=$(ls pdk_kit/digital/my_dtech/*/open_source_scl_c1d/open_pdks/sclc1d/libs.ref/digital_c1d/verilog/c1d.v)
# the netlist has no parameters: drop the RTL parameter override (the netlist was synthesised with the same values)
python3 - <<'PY'
import re
t = open("rtl/accel/tb/tb_accel_top.sv").read()
t = re.sub(r"accel_top\s*#\([^;]*?\)\s*dut_g", "accel_top dut_g", t, flags=re.S)
t = t.replace("wait (done);", "fork wait (done); begin #(200000); $display(\"FAIL: timeout, done never rose\"); $finish; end join_any")
open("sim/gl/tb_accel_top_gl.sv", "w").write(t)
PY
iverilog -g2012 -Dfunctional -o sim/gl/tb.vvp sim/gl/tb_accel_top_gl.sv pnr/out/accel_top_gl.v "$CELLS"
vvp -n sim/gl/tb.vvp | tail -3
