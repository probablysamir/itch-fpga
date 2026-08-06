SRC = itch_parser.sv itch_parser_tb.sv

sim: $(SRC)
	iverilog -g2012 -o $@ $(SRC)

run: sim
	./sim

lint:
	verilator --lint-only -Wall --top-module itch_parser itch_parser.sv

clean:
	rm -f sim itch_parser.vcd

.PHONY: run lint clean
