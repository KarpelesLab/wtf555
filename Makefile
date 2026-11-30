VIVADO ?= $(HOME)/Xilinx/2026.1/Vivado
PART   ?= xc7a35tcpg236-1

.PHONY: all sim synth clean
all: sim synth

sim:
	XILINX_VIVADO=$(VIVADO) ./scripts/sim.sh

synth:
	mkdir -p build && cd build && $(VIVADO)/bin/vivado -mode batch -nojournal \
		-log synth.log -source ../scripts/synth.tcl -tclargs $(PART)

clean:
	rm -rf build
