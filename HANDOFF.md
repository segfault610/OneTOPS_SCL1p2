# Handoff log (state as of 2026-12-02)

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

yosys 0.71 with the slang plugin, Icarus Verilog 14 (devel), Verilator 5.047, ngspice 46+, xschem 3.4.8RC,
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
scripts/lvs.sh pnr/out/accel_top_fixed.gds            # vendor LVS against the post-route netlist (in the container)
openroad -exit -no_splash /work/pnr/signoff.tcl > pnr/out/signoff.txt   # RC extraction, STA, power, IR drop, EM (in the container)
scripts/sim_gl.sh                                      # zero-delay gate-level sim of the routed netlist (host)
```

- Partial run: `STAGE=fp|place|cts scripts/run_pnr.sh`. Other variables: `DIE` (um, default 4200), `CLK_NS` (default 40),
  `DENSITY` (0.3), `SETUP_MARGIN` (2 ns), `HF_FANOUT` / `HF_CAP` / `HF_GROUP` (8 / 0.5 pF / 8, high-fanout trees),
  `USE_DELBUF` (0 makes DELBUF dont_use). The full run took about 2 h on 2026-12-02 (detailed routing 1 h 50 min).
- Run long jobs in `tmux`: the P&R process dies with the shell that started `docker exec`.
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
| `tb_accel_top` (RTL, Icarus) | PASS 2026-12-02, signature `514CCFE2` (RTL timing changes, below); `tb_dvs_ctrl` PASS 2026-11-25 |
| Synthesis | yosys 0.71: 2639 cells, area 7398.32; ss slack +9.1 ns at 40 ns without wires |
| Place and route (v7) | Router: 0 violations, 0 pin-access errors, 35 % utilisation; 404 CDRI01 in high-fanout trees |
| KLayout DRC (v7) | **0 violations** on `accel_top_fixed.gds` (`pnr/out/drc_fixed.lyrdb`); 3 (guideline 6) before `fix_pin_vias.py` |
| KLayout LVS (v7) | **Match** on `accel_top_fixed.gds`: 3229 cells (fillers excluded), 34 pins |
| Gate-level sim (routed netlist, zero delay) | PASS, signature `514CCFE2` as RTL |
| STA at 40 ns, OpenRCX parasitics | **Met at all corners.** Setup ss +8.05, tt +12.86, ff +17.93 ns; hold ss +3.02, tt +2.13, ff +1.03 ns. fmax 31.3 MHz at ss. Clock skew about 9 ns |
| Slew / fanout / cap (vendor libs) | ss: 419 max-slew (worst 3.26 ns against 2.5), 757 max-fanout, 4 max-cap. tt 77 / ff 15 slew. Many slew and all max-cap violators are clock-tree nets (CDRI01 Q above 0.806 pF). P&R used 5 ns slew and no fanout limit (below) |
| Power (tt, 5 V, input activity 0.2) | 0.49 W estimate (activity propagated by OpenSTA, no VCD) |
| Power grid | VDD/VSS fully connected; worst IR drop 0.106 V (2.1 %) at 5 V; worst EM 1.78 mA on a 9 um metal1 rail, 33 % of the 0.6 mA/um limit |
| Antenna | **Not checkable**: the PDK has no antenna rules (LEF, DRC deck and reference document) |
| `scripts/build_lef.sh` | Also writes the P&R library copies `syn/nofo_*.lib` |
| Analog | Logs exist for bias_mirror, vset_gen, rdac4, ldo_core dc/ac/tran (not re-run or reviewed for this log) |

### DRC history

| Run | Total | Change |
|---|---|---|
| v3 | 363 | 4.2 um site, custom fillers, signal pins on metal2 |
| v4 | 244 | `-dont_use` cells, placement padding, metal1 pin fallback |
| v5 | 9 | `scripts/lef_obs.py` |
| v6 (baseline) | 12 | Same flow, new yosys 0.71 netlist: 6x 9.4.1, 4x guideline 6, 2x 10.1.1 |
| v6 | 0 | via1 OBS over poly/diffusion edges away from pins, missing GDS metal2 as OBS, `fix_pin_vias.py` |
| v7 | 0 | Timing-closure netlist and flow (below); 7 x DRT-0073 fixed by adding the new cells to `PIN_FALLBACK` |

### Timing closure at 40 ns (v7, 2026-12-02)

v6 failed setup at ss by 3.8 ns. Static timing without wires showed the logic itself was too deep, and the first
`repair_design` runs made it far worse (ss down to -35 ns) by fixing high-fanout nets with long DELBUF chains.

RTL (`accel_top.sv`, `pe.sv`, `systolic_array.sv`; the PE change is behind a new `PIPE_MUL` parameter, default off):
- The activation vector is registered. The PE splits the 8x8 multiply into two registered half-products
  (`PIPE_MUL=1`; all 65536 operand pairs checked). The column sum is registered before the signature fold, and
  the signature compare has its own state `S_CHECK`. Latency grows: testbench offset `OFS` 5, new `GOLD` `514CCFE2`.
- `rnd` reload and the `sig` enable/clear come from registered flags, one copy per byte (`accel_ff`), instead of one
  decoded net fanned out to 32 flops. `syn_accel.sh` marks those flops `keep` so synthesis does not merge them.
- `tb_accel_top` now drives `start` with nonblocking assignments. The blocking version raced the DUT flops.

Synthesis: Kogge-Stone carry trees (`techmap ... +/choices/kogge-stone.v`).

P&R (`pnr/flow.tcl`):
- Three liberty corners. P&R reads `syn/nofo_*.lib`: the vendor libraries without `max_fanout` (2-4 on most cells)
  and with `max_transition` 5 ns instead of 2.5 (`PNR_MAX_SLEW`). With the vendor limits, `repair_design` puts a
  DELBUF (the only buffer a weak gate can drive by its rules, about 3 ns a stage at ss) on almost every net.
  Sign-off uses the vendor libraries, hence the slew and fanout counts above.
- After global placement, a CDRI01 tree goes on every net with 8 or more loads or over 0.5 pF of input pins
  (clock excluded). It is built in odb because `insert_buffer` segfaults in this OpenROAD build. Then `repair_design`.
- CTS uses CDRI01: with INVR01 as its buffer, some flops ended up on an inverted clock.
- `repair_timing -setup -hold -skip_buffering` after CTS (buffering moves crash with RSZ-2021), then
  `global_connect` again so CTS and repair cells have VDD/VSS.
- Tried and dropped: placement density 0.65, `-buffer_gain` (deprecated, EST-0104),
  `set_opt_config -disable_buffer_pruning` (no effect, then `repair_timing` segfaults).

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

`fix_pin_vias.py` edits the routed layout outside the router; LVS (below) confirms it broke no connection.

### LVS

`scripts/lvs.sh` writes the post-route netlist from `route.odb`, turns it into SPICE with `scripts/v2spice.py` and runs
the vendor deck `lvs_os_scl_c1d.lvs`.
- The vendor cell CDL declares `ORND01` with only `OUT1 VSS VDD` (inputs A, B, C missing). `v2spice.py` writes a
  patched copy (`pnr/out/cells_patched.cdl`); without it ORND01 fails and the top cell is skipped.
  VDDCON/VSSCON also miss their tie pin in the CDL, but this design does not use them.
- Clock-tree cells are added after `global_connect`, so the netlist has no VDD/VSS on them; `v2spice.py` ties them
  to the global VDD/VSS (106 pins). The CTS dummy load `clkload0` has a floating output.
- Deleting one routing via makes LVS fail on that net, so the check does see broken connections.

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

1. Reduce the sign-off slew and max-cap violations, starting with the clock tree (CTS buffers drive more than
   0.806 pF; try a smaller `-sink_clustering_size` or a CTS max-cap setting). Max-fanout (vendor 2-4) cannot be met
   with these cells without far more buffering; ask SCL whether it is a hard limit.
2. Pick the clock target for the real supply. The libraries are characterised at 5.0 V (tt), 4.5 V (ss), 5.5 V (ff)
   despite their file names; the LDO gives 3.90-4.20 V, below even ss, so the STA here is optimistic.
3. Ask SCL for antenna rules, and report the ORND01 CDL header bug.
4. Check timing at the real supply. There is 8 ns of ss slack at 4.5 V, but no 3.9-4.2 V library to confirm it.

## Not done or not checked

- Timed gate-level simulation: Icarus 14 does not apply the SDF to the SCL cell models, so STA is the only timing check.
- Antenna checks (no rules in the PDK).
- Analog testbenches with no log in `results/`: `tb_ams_dvs_ctrl`, `tb_chip_workload`, `tb_ldo_top_dvs`.
- Load-transient under/overshoot in `results/tb_ldo_core_tran.log` is large (hundreds of mV). Compare with your spec.
- `scripts/run_corners.sh` is left over from the sky130 version (sky130 corner names, 1.8 V supply). Port it before use.
- No pad ring, and no integration of the analog and digital layouts, is in this repo.
