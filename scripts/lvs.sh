#!/bin/bash
# scripts/lvs.sh <gds> [topcell] : vendor KLayout LVS of a routed layout against the post-route netlist (pnr/out/route.odb).
# Writes pnr/out/<top>_pnr.v, <top>.cdl (schematic), <gds base>.lvsdb (open in KLayout's netlist browser), *_extracted.cir.
# Run inside the P&R container: docker exec scl_pnr bash scripts/lvs.sh pnr/out/accel_top_fixed.gds
set -e
cd "$(dirname "$0")/.."
TOP=${2:-accel_top}; IN=$(realpath "$1"); B="${IN%.gds}"
KIT=$(ls -d pdk_kit/digital/my_dtech/*/open_source_scl_c1d/open_pdks/sclc1d)
cat > pnr/out/_wv.tcl <<EOF
read_liberty $KIT/libs.ref/digital_c1d/lib/nldm_tt_27_1p5.lib
read_lef syn/tech_snapped.lef
read_lef syn/core_snapped.lef
read_lef syn/fill_x.lef
read_db pnr/out/route.odb
write_verilog -include_pwr_gnd pnr/out/${TOP}_pnr.v
EOF
openroad -exit -no_splash pnr/out/_wv.tcl >/dev/null; rm pnr/out/_wv.tcl
python3 scripts/v2spice.py pnr/out/${TOP}_pnr.v "$(realpath $KIT/libs.ref/digital_c1d/cdl/core_iolib_c1d.cdl)" pnr/out/${TOP}.cdl
klayout -b -r $KIT/libs.tech/klayout/tech/lvs/lvs_os_scl_c1d.lvs -rd input="$IN" -rd top_cell="$TOP" \
  -rd schematic1="$(realpath pnr/out/${TOP}.cdl)" -rd target_netlist1="${B}_extracted.cir" -rd report="${B}.lvsdb" 2>&1 \
  | grep -E "ERROR|INFO :|Run time|match"   # (no sed in the librelane image)
