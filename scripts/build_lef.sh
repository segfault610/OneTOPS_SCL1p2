#!/usr/bin/env bash
# Build every generated LEF/filler file that P&R and def2gds need (syn/, PDK-derived: gitignored). Run before scripts/run_pnr.sh.
set -e
cd "$(dirname "$0")/.."; mkdir -p syn
REF=$(ls -d pdk_kit/digital/my_dtech/*/open_source_scl_c1d/open_pdks/sclc1d/libs.ref/digital_c1d)
# cells whose signal pins keep metal1 access: with metal2 only, TritonRoute fails pin access (DRT-0073)
export PIN_FALLBACK=${PIN_FALLBACK-ADNR01,AND201,AND301,AND401,AND501,AOI401,CDRI01,DELBUF,DFCL11,INVR01,INVR02,INVR03,INVR04,INVR05,INVR06,NND201,NND300,NND401,NND501,NND601,NOR200,NOR201,NOR300,NOR601,OR2101,OR3101,OR4101,OR5101,ORND01,XNR201,XOR201}
python3 scripts/snap_lef.py "$REF/lef/core_c1d.lef" syn/core_snapped.lef "$REF/lef/tech_c1d.lef" syn/tech_snapped.lef
klayout -b -r scripts/mkfill.py
klayout -b -r scripts/lef_obs.py   # edits core_snapped.lef, so must follow snap_lef.py
# P&R copies of the libraries without max_fanout (pnr/flow.tcl): with SCL's 2-4 load limits repair_design puts a slow
# DELBUF on almost every multi-load net, carry chains included. max_transition 2.5 ns -> PNR_MAX_SLEW (5): at ss the
# weak gates are near 2.5 ns unloaded, and the only buffer they can drive (DELBUF) costs ~2.3 ns per stage, so
# repair_design fixes only the bad nets (resets: 40-70 ns). Capacitance limits stay; sign-off uses the original libs.
for c in ss_125_2p45 tt_27_1p5 ff_m25_1p55; do
  python3 -c "import re,sys; t=re.sub(r'\n\s*max_fanout\s*:\s*[\d.]+\s*;', '', open(sys.argv[1]).read()); open(sys.argv[2],'w').write(re.sub(r'(max_transition\s*:\s*)2\.5\b', r'\g<1>' + sys.argv[3], t))" "$REF/lib/nldm_$c.lib" "syn/nofo_$c.lib" "${PNR_MAX_SLEW:-5}"
done
