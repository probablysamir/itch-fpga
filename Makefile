RTL = itch_pkg.sv itch_framer.sv itch_parser.sv
SRC = $(RTL) itch_parser_tb.sv

sim: $(SRC)
	iverilog -g2012 -o $@ $(SRC)

run: sim
	./sim

lint:
	verilator --lint-only -Wall --top-module itch_parser $(RTL)
	verilator --lint-only -Wall --top-module itch_framer $(RTL)

clean:
	rm -f sim itch_parser.vcd

.PHONY: run lint clean
