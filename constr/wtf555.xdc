# Two unrelated clocks: that is the point.
create_clock -name clk_sys -period 10.000 [get_ports clk_sys]
create_clock -name clk_wdg -period 83.000 [get_ports clk_wdg]
set_clock_groups -asynchronous -group clk_sys -group clk_wdg
