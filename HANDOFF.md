# Handoff log (state as of 2026-11-25)

OneTOPS-SCL: DVS-LDO plus a self-testing INT8 accelerator (`accel_top`) on the SCL 1.2 um (C1D) PDK.

**Do not commit or push PDK files or anything derived from them** (see `.gitignore`).

## What git does not carry

Get these from the previous owner. They are gitignored.

| Path | What it is | Needed? |
|---|---|---|
| `pdk_kit/` | NDA PDK kit (`analog/`, `digital/`, dated vendor drop) | Yes, only through channels your PDK licence allows |
| `docs/model_notes.txt` | **Read first:** device-model pitfall, synthesis notes, area estimates | Yes |
| `results/`, `char/` | Simulation logs, device characterisation data | Reference |
| `pnr/out/`, `pnr/*.txt`, `pnr/last.log` | Layout, databases, DRC reports, logs | Reference (rebuildable) |
| `comp/poster.png` | Image | Optional |
| `sim/dbg.sh` | Helper: rerun a netlisted testbench with your own ngspice control commands | Optional |
| `syn/`, `xschem/`, rest of `sim/` | Generated | No, rebuild them |

`xschem/` matched the output of `scripts/gen_xschem.py` exactly on 2026-11-25. Hand edits there are not tracked and
the generator overwrites them.

## Tools used

yosys 0.64 with the slang plugin, Icarus Verilog 14 (devel), Verilator 5.047, ngspice 46+, xschem 3.4.8RC,
KLayout 0.30.0, Docker image `ghcr.io/librelane/librelane:3.0.16`.
`run_tb.sh` also copies a `spinit` from `/usr/local/share/pdk/sky130A/`, and `build_ams.sh` uses
`/usr/local/share/ngspice/scripts/vlnggen`.

## Digital flow

```bash
scripts/syn_accel.sh          # RTL -> syn/accel_net.v (default N=2, DW=8)
scripts/build_lef.sh          # syn/*.lef and fillers
scripts/run_pnr.sh            # floorplan -> PDN -> place -> CTS -> fill -> route (route takes about 1 h)
klayout -b -r scripts/def2gds.py                       # -> pnr/out/accel_top.gds
klayout -b -r scripts/fix_pin_vias.py -rd out=pnr/out/accel_top_fixed.gds   # drop redundant router vias on pin pads
scripts/drc.sh pnr/out/accel_top_fixed.gds accel_top pnr/out/drc_fixed.lyrdb
```

- Partial run: `STAGE=fp|place|cts scripts/run_pnr.sh`. Other variables: `DIE` (um, default 4200), `CLK_NS` (default 40).
- Reroute only, from `pnr/out/cts.odb`: `docker exec scl_pnr openroad -exit -no_splash /work/pnr/route.tcl > pnr/route_run.txt 2>&1`
- `cts.odb` stores the cell LEF. After any LEF change, rerun CTS before rerouting.
- The container `scl_pnr` mounts the repo path it was created with. If the repo moves, run `docker rm -f scl_pnr`.
- KLayout is not part of oss-cad-suite. The image above has it (0.30.7): run the KLayout steps as
  `docker exec scl_pnr <command>`, e.g. `docker exec scl_pnr bash scripts/build_lef.sh`.
- PDK kit source on this machine: `~/tools/SCL 1.2 µm PDK/OS_C1D_SCL_PDK_31-07-2026/`. Unzip
  `C1D_OSPDK_KIT_Digital/my_dtech.zip` into `pdk_kit/digital/` and link the analog kit as `pdk_kit/analog`.

## Status (updated 2026-12-02)

| Item | State |
|---|---|
| `tb_accel_top`, `tb_dvs_ctrl` (RTL, Icarus) | Both PASS on 2026-11-25 |
| Synthesis | Re-run 2026-12-02 on yosys 0.71: 2735 cells, area 6913.87 (netlist differs from v5) |
| Place and route (v6) | Router: 0 violations, 0 pin-access errors, about 25% utilisation |
| KLayout DRC (v6) | **0 violations** on `accel_top_fixed.gds` (`pnr/out/drc_fixed.lyrdb`); 6 before `fix_pin_vias.py` |
| `scripts/build_lef.sh` | Reproduces the v6 LEF files byte for byte |
| Analog | Logs exist for bias_mirror, vset_gen, rdac4, ldo_core dc/ac/tran (not re-run or reviewed for this log) |

### DRC history

| Run | Total | Change |
|---|---|---|
| v3 | 363 | 4.2 um site, custom fillers, signal pins on metal2 |
| v4 | 244 | `-dont_use` cells, placement padding, metal1 pin fallback |
| v5 | 9 | `scripts/lef_obs.py` |
| v6 (baseline) | 12 | Same flow, new yosys 0.71 netlist: 6x 9.4.1, 4x guideline 6, 2x 10.1.1 |
| v6 | 0 | via1 OBS over poly/diffusion edges away from pins, missing GDS metal2 as OBS, `fix_pin_vias.py` |

### How the last violations were removed (v6)

Every remaining violation was a router-placed via1 over a `PIN_FALLBACK` cell, never a via inside a cell.

- **Via on a pin pad** (NND401 IN3, OR4101 IN4, AOI401 A, ADNR01 B): each signal pin already is a metal1 + via1 +
  metal2 pad, but TritonRoute adds its own via1 in it, off centre to sit on its tracks. `scripts/fix_pin_vias.py`
  removes such vias from the GDS when every routed shape touching the via also touches the pad (9257 removed, 0 kept).
- **Via over the cell, off any pin** (XNR201, NOR200, AND201): `lef_obs.py` now adds cell poly (shrunk 0.3 um, so the
  1.5 um via1 spacing gives the 1.2 um of 9.4.1) and diffusion edges as via1 OBS, except within `PIN_KEEPOUT` (2 um)
  of signal pins. Blocking poly under the pins too left no pin access (205-307 x DRT-0073). `VIA_OBS=0` turns it off.
- **10.1.1 at ADNR01 B**: the GDS pad is 0.2 um taller than the LEF pin. `lef_obs.py` now adds GDS metal2 missing from
  the LEF as OBS (15 cells), as it already did for metal1.

`fix_pin_vias.py` edits the routed layout outside the router. No LVS has been run, so check connectivity with LVS
before trusting the fixed GDS.

## Why the flow looks like this

- The vendor LEF does not match what the router needs, so `snap_lef.py` snaps it to grid, moves signal pins to
  metal2 and widens the CORE site. `mkfill.py` makes fillers that fit that site.
- `PIN_FALLBACK` (list in `build_lef.sh`) keeps metal1 pin access on cells that fail pin access without it.
  Narrowing it to single pins was tried: the pin-access errors moved to other pins of the same cells.
- The vendor LEF also omits some metal1 that is in the GDS. The router dropped vias there, mostly under NND201 IN2.
  `lef_obs.py` adds the missing metal1 as obstruction. Many added rectangles are thin (about 0.1 um) edge
  mismatches; no router or pin-access errors came from them.
- `syn_accel.sh` rewrites the 1-D load-only `tran` transition tables as 2-D for ABC in yosys >= 0.71 (synthesis copy only).
- `syn_accel.sh` excludes MX2101, MX201B, TBUF01 (off-grid widths) and MX4122 (pin access).
- `route.tcl`/`flow.tcl` use `-congestion_iterations 0` because more iterations crashed this OpenROAD build.

## Next steps

1. Run LVS on `accel_top_fixed.gds`, which also checks the vias `fix_pin_vias.py` removed.
2. Port the rest of the flow to the new tools if needed (yosys 0.71 needed the `tran` table rewrite in `syn_accel.sh`).

## Not done or not checked

- LVS, antenna checks, gate-level simulation of the netlist or layout.
- Timing: the flow sets constraints but writes no timing report. The library is characterised at a higher voltage than
  the LDO supplies (see `docs/model_notes.txt`), so its timing is optimistic.
- Power grid connectivity. The flow deletes every other cell row, so check that every rail is connected.
- Analog testbenches with no log in `results/`: `tb_ams_dvs_ctrl`, `tb_chip_workload`, `tb_ldo_top_dvs`.
- Load-transient under/overshoot in `results/tb_ldo_core_tran.log` is large (hundreds of mV). Compare with your spec.
- `scripts/run_corners.sh` is left over from the sky130 version (sky130 corner names, 1.8 V supply). Port it before use.
- No pad ring, and no integration of the analog and digital layouts, is in this repo.
