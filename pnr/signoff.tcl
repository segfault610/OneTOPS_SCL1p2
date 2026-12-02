# Sign-off checks on pnr/out/route.odb: RC extraction (OpenRCX, PDK rules), multi-corner STA, power, power grid / IR drop / EM.
# Run: docker exec scl_pnr openroad -exit -no_splash /work/pnr/signoff.tcl | tee pnr/out/signoff.txt
# Env: CLK_NS (default 40, as flow.tcl), VDD_V (supply for IR drop, default 5.0 = library nominal), ACT (input activity, 0.2)
set root /work
set kit [glob $root/pdk_kit/digital/my_dtech/*/open_source_scl_c1d/open_pdks/sclc1d]
set lib $kit/libs.ref/digital_c1d/lib
set out $root/pnr/out
set clk  [expr {[info exists ::env(CLK_NS)] ? $::env(CLK_NS) : 40.0}]
set vdd  [expr {[info exists ::env(VDD_V)] ? $::env(VDD_V) : 5.0}]
set act  [expr {[info exists ::env(ACT)] ? $::env(ACT) : 0.2}]

# library corners: names say 1p5/2p45/1p55 but the files are characterised at 5.0 V / 4.5 V / 5.5 V (nom_voltage)
define_corners ss tt ff
read_liberty -corner ss $lib/nldm_ss_125_2p45.lib
read_liberty -corner tt $lib/nldm_tt_27_1p5.lib
read_liberty -corner ff $lib/nldm_ff_m25_1p55.lib
read_lef $root/syn/tech_snapped.lef
read_lef $root/syn/core_snapped.lef
read_lef $root/syn/fill_x.lef
read_db $out/route.odb

# supply pins of cells added after global_connect in flow.tcl (CTS buffers): connect them so power/IR see them
add_global_connection -net VDD -pin_pattern VDD -power
add_global_connection -net VSS -pin_pattern VSS -ground
global_connect

create_clock -name clk -period $clk [get_ports clk]
set_input_delay  [expr {$clk*0.2}] -clock clk [lsearch -inline -all -not -exact [all_inputs] [get_ports clk]]
set_output_delay [expr {$clk*0.2}] -clock clk [all_outputs]
set_propagated_clock [all_clocks]

puts "\n######## RC extraction (OpenRCX, $kit/libs.tech/openrcx/scl_c1d.rcx.lib)"
define_process_corner -ext_model_index 0 X
extract_parasitics -ext_model_file $kit/libs.tech/openrcx/scl_c1d.rcx.lib
write_spef $out/accel_top.spef
foreach c {ss tt ff} { read_spef -corner $c $out/accel_top.spef }

puts "\n######## Timing, clock period $clk ns"
puts "all corners:"; report_wns -max; report_tns -max; report_worst_slack -max; report_worst_slack -min
foreach c {ss tt ff} {
  puts "\n==== corner $c (worst setup / hold slack, ns)"
  report_check_types -max_delay -min_delay -format slack_only -corner $c
  puts "slew/cap/fanout violators:"
  report_check_types -max_slew -max_capacitance -max_fanout -violators -corner $c
}
puts "\n==== worst setup path (ss)"
report_checks -path_delay max -corner ss -format full_clock_expanded -fields {slew cap fanout} -digits 3
puts "\n==== worst hold path (ff)"
report_checks -path_delay min -corner ff -digits 3
puts "\n==== clock skew"
report_clock_skew
puts "\n==== fmax, worst corner: [format %.2f [expr {1000.0 / ($clk - 1e9 * [sta::worst_slack_cmd max])}]] MHz"
write_verilog -remove_cells {FILLX1 FILLX2 FILLX4 FILLX8} $out/accel_top_gl.v   ;# for scripts/sim_gl.sh
write_sdf -corner tt -divider . $out/accel_top_tt.sdf
write_sdf -corner ss -divider . $out/accel_top_ss.sdf

puts "\n######## Power (tt, input activity $act)"
set_power_activity -input -activity $act
report_power -corner tt

puts "\n######## Power grid"
check_power_grid -net VDD
check_power_grid -net VSS
set_layer_rc -via via1 -resistance 0.17   ;# tech LEF has no via1 layer resistance; 0.17 ohm from its VIA definition
set_pdnsim_net_voltage -net VDD -voltage $vdd
set_pdnsim_net_voltage -net VSS -voltage 0
analyze_power_grid -net VDD -corner tt -enable_em -em_outfile $out/em_vdd.rpt -error_file $out/ir_vdd_err.rpt
analyze_power_grid -net VSS -corner tt -enable_em -em_outfile $out/em_vss.rpt -error_file $out/ir_vss_err.rpt
