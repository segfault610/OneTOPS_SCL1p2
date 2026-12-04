#!/usr/bin/env bash
# Native yosys(+slang) synthesis of accel_top onto the SCL std cells -> syn/accel_net.v (+ syn/stat_accel.txt).
# Kogge-Stone carry trees instead of ripple adders (the accumulate and column-sum adders set the 40 ns timing at ss).
# Usage: scripts/syn_accel.sh [N] [DW]      (generated files in syn/ are PDK-derived: gitignored)
set -e
ROOT="$(cd "$(dirname "$0")/.." && pwd)"; cd "$ROOT"; mkdir -p syn
N=${1:-2}; DW=${2:-8}
LIB=$(ls pdk_kit/digital/my_dtech/*/open_source_scl_c1d/open_pdks/sclc1d/libs.ref/digital_c1d/lib/nldm_tt_27_1p5.lib)
# yosys' liberty reader needs next_state/clocked_on/clear/preset strings without padding spaces
sed -E "/(next_state|clocked_on|clear|preset) :/ s/\"[[:space:]]*([A-Za-z]+'?)[[:space:]]*\"/\"\1\"/" "$LIB" > syn/scl_tt_clean.lib
# ABC in yosys >= 0.71 rejects the 1-D load-only 'tran' transition tables ("Template cannot be found"): rewrite each as
# an equivalent 2-D table (same row at two input slews, so transition stays independent of input slew)
python3 - syn/scl_tt_clean.lib <<'PY'
import re, sys
f = sys.argv[1]; t = open(f).read()
t = t.replace("  lu_table_template(tran) {", "  lu_table_template(tran2d) {\n    variable_1 : input_net_transition ;\n"
              "    variable_2 : total_output_net_capacitance ;\n    index_1(\"0.1, 3\");\n    index_2(\"0.124, 0.248, 0.372, 0.496, 0.62, 1.364, 1.488, 1.612, 1.736, 1.86\");\n  }\n\n  lu_table_template(tran) {", 1)
def two_d(m):
    vals = re.sub(r"\\\s*\n\s*", "", m.group(3)).strip()
    return f'{m.group(1)}(tran2d) {{\n{m.group(4)}index_1("0.1, 3");\n{m.group(4)}index_2({m.group(2)});\n{m.group(4)}values({vals}, {vals});'
t, n = re.subn(r"((?:rise|fall)_transition)\(tran\)\s*\{\s*\n\s*index_1\(([^)]*)\);\s*values\(((?:[^)]|\\\n)*)\);(?=\s*\n(\s*)\})",
               lambda m: two_d(m), t)
open(f, "w").write(t); print("tran tables made 2-D:", n, file=sys.stderr)
PY
yosys -m slang -q -p "read_slang --top accel_top -G N=$N -G DW=$DW rtl/accel/accel_top.sv third_party/tiny-tpu/rtl/pe.sv third_party/tiny-tpu/rtl/systolic_array.sv
hierarchy -top accel_top
proc
flatten
setattr -set keep 1 accel_top/*.u_ld.* accel_top/*.u_en.*   # accel_ff copies (rnd/sig control flags, one per byte): opt_merge would fold them into one
synth -top accel_top -run :fine
opt -fast -full
memory_map
opt -full
techmap -map +/techmap.v -map +/choices/kogge-stone.v
synth -top accel_top -run fine:
dfflegalize -cell \$_DFF_PN0_ 01 -cell \$_DFF_P_ 01
dfflibmap -liberty syn/scl_tt_clean.lib
abc -liberty syn/scl_tt_clean.lib -dont_use MX2101 -dont_use MX201B -dont_use TBUF01 -dont_use MX4122   # off-grid widths (4.2 um site) / no metal2 pin access (MX4122 D3)
opt_clean
hilomap -singleton -hicell VDDCON OUT1 -locell VSSCON OUT1
opt_clean -purge
tee -o syn/stat_accel.txt stat -liberty syn/scl_tt_clean.lib
write_verilog -noattr -noexpr -nohex syn/accel_net.v"
grep -E "Chip area" syn/stat_accel.txt
