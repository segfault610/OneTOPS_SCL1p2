# OpenROAD flow for accel_top on SCL 1.2um (C1D): floorplan -> PDN -> place -> CTS -> fill -> route.
# Modelled on the vendor scripts_template/*.tcl (alternate rows removed, 2 metal layers). Run inside the
# librelane container via scripts/run_pnr.sh. Env: DIE (um, square side), CLK_NS, STAGE (fp|place|cts|route),
# SETUP_MARGIN (ns, default 2), DENSITY (global placement target, default 0.3), HF_FANOUT / HF_CAP / HF_GROUP (high-fanout
# trees, below), USE_DELBUF (0: DELBUF dont_use)
set root /work
set pdk [glob $root/pdk_kit/digital/my_dtech/*/open_source_scl_c1d/open_pdks/sclc1d/libs.ref/digital_c1d]
set die  [expr {[info exists ::env(DIE)] ? $::env(DIE) : 4200}]
set clk  [expr {[info exists ::env(CLK_NS)] ? $::env(CLK_NS) : 40.0}]
set out  $root/pnr/out; file mkdir $out

# all three corners so repair_timing fixes the slow one. Despite their names the libraries are characterised at
# 4.5 V (ss), 5.0 V (tt), 5.5 V (ff): nom_voltage in each file. syn/nofo_*: max_fanout removed (scripts/build_lef.sh)
define_corners ss tt ff
read_liberty -corner ss $root/syn/nofo_ss_125_2p45.lib
read_liberty -corner tt $root/syn/nofo_tt_27_1p5.lib
read_liberty -corner ff $root/syn/nofo_ff_m25_1p55.lib
read_lef $root/syn/tech_snapped.lef   ;# vendor tech LEF with the CORE site widened to 4.2 um (scripts/snap_lef.py)
read_lef $root/syn/core_snapped.lef
read_lef $root/syn/fill_x.lef   ;# scripts/mkfill.py
read_verilog $root/syn/accel_net.v
link_design accel_top
create_clock -name clk -period $clk [get_ports clk]
set_input_delay  [expr {$clk*0.2}] -clock clk [lsearch -inline -all -not -exact [all_inputs] [get_ports clk]]
set_output_delay [expr {$clk*0.2}] -clock clk [all_outputs]
# as syn_accel.sh (off-grid widths / pin access), plus CDRI02 (two outputs: repair_design loops on it). DELBUF
# stays allowed: with only CDRI01 (input 0.16 pF) weak gates cannot drive any buffer and repair_design loops forever
set_dont_use [get_lib_cells [concat {*/MX2101 */MX201B */TBUF01 */MX4122 */CDRI02} [expr {[info exists ::env(USE_DELBUF)] && !$::env(USE_DELBUF) ? {*/DELBUF} : {}}]]]
set_wire_rc -signal -layer metal2   ;# per-um R/C from the tech LEF, for estimate_parasitics before routing
set_wire_rc -clock  -layer metal2
set margin [expr {[info exists ::env(SETUP_MARGIN)] ? $::env(SETUP_MARGIN) : 2.0}]   ;# ns kept for real RC vs estimate
proc slack_report {tag} {
  foreach c {ss tt ff} {
    puts [format "%-6s %s setup %8.3f ns  hold %8.3f ns" $tag $c [expr {1e9*[sta::worst_slack_corner [sta::find_corner $c] max]}] \
                 [expr {1e9*[sta::worst_slack_corner [sta::find_corner $c] min]}]]
  }
}

initialize_floorplan -site CORE -die_area "0 0 $die $die" -core_area "30 30 [expr {$die-30}] [expr {$die-30}]"
# vendor style: no row flipping, drop every other row so rails never overlap
set n 0
foreach row [[ord::get_db_block] getRows] { if {$n % 2 != 0} { odb::dbRow_destroy $row }; incr n }
make_tracks metal1 -x_offset 0.0 -x_pitch 4.0 -y_offset 0.0 -y_pitch 4.0
make_tracks metal2 -x_offset 0.0 -x_pitch 4.2 -y_offset 0.0 -y_pitch 4.2
place_pins -hor_layers metal1 -ver_layers metal2
write_db $out/fp.odb

add_global_connection -net VDD -pin_pattern VDD -power
add_global_connection -net VSS -pin_pattern VSS -ground
global_connect
set_voltage_domain -name CORE -power VDD -ground VSS
define_pdn_grid -name Core_1 -voltage_domain CORE -pins metal2
add_pdn_stripe -grid Core_1 -layer metal1 -width 9.0 -followpins -extend_to_core_ring
add_pdn_connect -grid Core_1 -layers {metal1 metal2}
add_pdn_ring -grid Core_1 -layer {metal1 metal2} -widths "3 3" -spacings "3 3" -core_offsets "10 10"
pdngen
write_db $out/pdn.odb
if {[info exists ::env(STAGE)] && $::env(STAGE) eq "fp"} { exit }

set_placement_padding -global -left 1 -right 1   ;# 4.2 um: keeps neighbouring metal2 pin pads from blocking each other
global_placement -density [expr {[info exists ::env(DENSITY)] ? $::env(DENSITY) : 0.3}]
# High fanout: a CDRI01 tree on each net with HF_FANOUT (8) or more cell loads or over HF_CAP (0.5 pF) of input pins,
# clock excluded (CTS). Left to repair_design these nets get serial DELBUF chains (the only buffer a weak gate can drive
# by its rules), ~3 ns a stage at ss: a 16-load register output got 3 stages, a 33-load enable 16. Each tree buffer
# drives <= HF_GROUP (8) placed-together pins of <= HF_CAP in all (a flop D pin is 0.17 pF, CDRI01's input 0.16 pF),
# leaving room for wire under every cell's 0.806 pF max_capacitance, and sits at the centroid of what it drives
# (detailed_placement legalizes). Built in odb: rsz insert_buffer segfaults in this OpenROAD build.
set hf [expr {[info exists ::env(HF_FANOUT)] ? $::env(HF_FANOUT) : 8}]
set hcap [expr {[info exists ::env(HF_CAP)] ? $::env(HF_CAP) : 0.5}]
set hg [expr {[info exists ::env(HF_GROUP)] ? $::env(HF_GROUP) : 8}]
set block [ord::get_db_block]; set hfm [[ord::get_db] findMaster CDRI01]; set n_hfb 0
proc hf_cap {it} {   ;# input pin capacitance (pF, ss library)
  global hf_capd
  set k "[[[$it getInst] getMaster] getName]/[[$it getMTerm] getName]"
  if {![info exists hf_capd($k)]} { set hf_capd($k) [get_property [lindex [get_lib_pins ss_125_2p45/$k] 0] capacitance] }
  return $hf_capd($k)
}
proc hf_sum {its} { set s 0.0; foreach it $its { set s [expr {$s + [hf_cap $it]}] }; return $s }
proc hf_split {loads g} {   ;# recursive bisection across the wider extent, to <= g pins and <= HF_CAP per group
  global hcap
  if {[llength $loads] <= $g && ([llength $loads] == 1 || [hf_sum $loads] <= $hcap)} { return [list $loads] }
  set xs {}; set ys {}
  foreach it $loads { lassign [[$it getInst] getLocation] x y; lappend xs $x; lappend ys $y }
  set k [expr {([tcl::mathfunc::max {*}$xs] - [tcl::mathfunc::min {*}$xs]) >= ([tcl::mathfunc::max {*}$ys] - [tcl::mathfunc::min {*}$ys]) ? 0 : 1}]
  set s [lsort -integer -index 1 [lmap it $loads { list $it [lindex [[$it getInst] getLocation] $k] }]]
  set h [expr {[llength $s] / 2}]
  return [concat [hf_split [lmap e [lrange $s 0 [expr {$h-1}]] {lindex $e 0}] $g] [hf_split [lmap e [lrange $s $h end] {lindex $e 0}] $g]]
}
proc hf_tree {src sinks g} {   ;# buffers sinks (input ITerms, now on src) in groups, then those buffers' inputs, up to one root
  global block hfm n_hfb
  set ins {}
  foreach grp [hf_split $sinks $g] {
    set nn [odb::dbNet_create $block "hf_net$n_hfb"]; set bi [odb::dbInst_create $block $hfm "hf_buf$n_hfb"]; incr n_hfb
    set cx 0; set cy 0
    foreach it $grp { lassign [[$it getInst] getLocation] x y; incr cx $x; incr cy $y; $it disconnect; $it connect $nn }
    [$bi findITerm Q] connect $nn; [$bi findITerm IN1] connect $src; lappend ins [$bi findITerm IN1]
    $bi setLocation [expr {$cx / [llength $grp]}] [expr {$cy / [llength $grp]}]; $bi setPlacementStatus PLACED
  }
  if {[llength $ins] > 1} { hf_tree $src $ins $g }
}
set n_hf 0
foreach net [$block getNets] {
  if {[$net getSigType] ne "SIGNAL" || [$net getName] eq "clk" || [string match hf_net* [$net getName]]} continue
  set loads {}
  foreach it [$net getITerms] { if {[$it getIoType] eq "INPUT"} { lappend loads $it } }
  if {[llength $loads] < $hf && ([llength $loads] < 2 || [hf_sum $loads] <= $hcap)} continue
  hf_tree $net $loads $hg; incr n_hf
}
puts "high-fanout: $n_hf nets (>= $hf loads or > $hcap pF), $n_hfb CDRI01 in trees"
global_connect
# synthesis used drive strength 1 everywhere and nothing buffers high fanout (arr_rst_n: 117 pins, slew ~43 ns):
# buffer and size to the library max_slew / max_cap limits (syn/nofo_*: no max_fanout, max_transition PNR_MAX_SLEW)
estimate_parasitics -placement
repair_design
detailed_placement
check_placement -verbose
write_db $out/place.odb
if {[info exists ::env(STAGE)] && $::env(STAGE) eq "place"} { report_design_area; exit }

set_propagated_clock [all_clocks]
# a real buffer: CTS treats its buffer list as non-inverting, so INVR01 left some flops on an inverted clock
clock_tree_synthesis -root_buf CDRI01 -buf_list "CDRI01" -sink_clustering_enable
repair_clock_nets
detailed_placement
estimate_parasitics -placement
slack_report pre-repair
repair_timing -setup -hold -setup_margin $margin -skip_buffering   ;# buffering moves hit a logger crash (RSZ-2021)
detailed_placement
estimate_parasitics -placement
slack_report repaired
add_global_connection -net VDD -pin_pattern VDD -power   ;# CTS and repair cells were added after the first connect
add_global_connection -net VSS -pin_pattern VSS -ground
global_connect
filler_placement -prefix FILLER [list FILLX8 FILLX4 FILLX2 FILLX1]
write_db $out/cts.odb
if {[info exists ::env(STAGE)] && $::env(STAGE) eq "cts"} { report_design_area; exit }

foreach nm {zero_ one_} { set n [[ord::get_db_block] findNet $nm]; if {$n ne "NULL"} { $n setSigType SIGNAL } }
set_routing_layers -signal metal1-metal2 -clock metal1-metal2
global_route -allow_congestion -congestion_iterations 0   ;# extra iterations crash est:: on this build
detailed_route -via_in_pin_bottom_layer metal1 -via_in_pin_top_layer metal2 -output_drc $out/drc.rpt
write_db $out/route.odb
write_def $out/accel_top.def
report_design_area
