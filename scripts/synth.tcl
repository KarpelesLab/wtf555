# Out-of-context synthesis + implementation check of the WTF555.
#   vivado -mode batch -source scripts/synth.tcl [-tclargs <part>]
set root [file normalize [file dirname [info script]]/..]
set part xc7a35tcpg236-1
if {[llength $argv] > 0} { set part [lindex $argv 0] }
set out $root/build/synth
file mkdir $out

set fh [open $root/scripts/files.f r]
foreach f [split [string trim [read $fh]] "\n"] { read_vhdl -vhdl2008 $root/$f }
close $fh
read_xdc -mode out_of_context $root/constr/wtf555.xdc

synth_design -top wtf555 -part $part -mode out_of_context -flatten_hierarchy none
opt_design
place_design
route_design

report_utilization -hierarchical -file $out/utilization.rpt
report_timing_summary -file $out/timing.rpt
report_cdc -details -file $out/cdc.rpt
report_methodology -file $out/methodology.rpt

# --- sanity checks -----------------------------------------------------------
set fail 0
# the three lanes must all still exist with identical register counts
set sizes {}
foreach i {0 1 2} {
  set n [llength [get_cells -hier -filter "PRIMITIVE_LEVEL == LEAF && REF_NAME =~ FD* && NAME =~ g_lane\[$i\].u_lane/*"]]
  lappend sizes $n
  puts "WTF555: lane $i has $n flip-flops"
}
if {[lindex $sizes 0] == 0 || [llength [lsort -unique $sizes]] != 1} {
  puts "WTF555 ERROR: TMR lanes were merged or differ"; set fail 1
}
set wns [get_property SLACK [get_timing_paths -max_paths 1 -setup]]
puts "WTF555: worst setup slack $wns ns"
if {$wns < 0} { puts "WTF555 ERROR: timing not met"; set fail 1 }
set unsafe [llength [get_cdc_violations -quiet -filter {SEVERITY == Critical}]]
puts "WTF555: critical CDC violations: $unsafe"
if {$unsafe > 0} { set fail 1 }
if {$fail} { puts "WTF555 SYNTH CHECK FAILED"; exit 1 }
puts "WTF555 SYNTH CHECK PASSED"
