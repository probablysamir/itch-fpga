RTL = itch_pkg.sv itch_reset_sync.sv itch_framer.sv itch_parser.sv itch_book.sv
SRC = $(RTL) itch_parser_tb.sv

sim: $(SRC)
	iverilog -g2012 -o $@ $(SRC)

sim_book: $(RTL) itch_book_tb.sv
	iverilog -g2012 -o $@ $(RTL) itch_book_tb.sv

run: sim sim_book
	./sim
	./sim_book

sim_file: $(RTL) itch_file_tb.sv
	iverilog -g2012 -o $@ $(RTL) itch_file_tb.sv

# ~7 MB of the gzip stream; real order traffic starts well past the
# stock directory, so two slices are needed to reach both paths
trade.itch open.itch:
	python3 tools/itch_slice.py

check: sim_file trade.itch open.itch
	@for f in open.itch trade.itch; do \
	  ./sim_file +file=$$f > $$f.dut.txt; \
	  python3 tools/itch_ref.py $$f > $$f.ref.txt 2>/dev/null; \
	  if diff -q $$f.ref.txt $$f.dut.txt >/dev/null; then \
	    echo "$$f: RTL matches reference ($$(wc -l < $$f.dut.txt) messages)"; \
	  else \
	    echo "$$f: MISMATCH"; diff $$f.ref.txt $$f.dut.txt | head -20; exit 1; \
	  fi; \
	done

# Icarus runs the book at 0.016 MB/s against 2.1 MB/s here, because
# the ladder occupancy bitmaps are thousands of bits wide and it
# copies them on every event. The directed tests are small enough to
# stay on Icarus; anything reading a capture uses this.
sim_book_vl: $(RTL) itch_book_file_tb.sv
	verilator --binary --timing -O3 -CFLAGS "-O2" --top-module itch_book_file_tb \
	  -o $@ --Mdir obj_book_vl $(RTL) itch_book_file_tb.sv
	cp obj_book_vl/$@ $@

# The reference book models the same finite order table and ladder the
# RTL has, so a mismatch means the RTL is wrong rather than that the
# hardware ran out of room. Parameters live in both files and have to
# agree.
check-book: sim_book_vl trade.itch
	@./sim_book_vl +file=trade.itch +verilator+quiet 2>book.dut.log \
	  | grep -v '^- ' > book.dut.txt
	@python3 tools/itch_book_ref.py trade.itch > book.ref.txt 2>book.ref.log
	@tail -1 book.dut.log
	@if diff -q book.ref.txt book.dut.txt >/dev/null; then \
	  echo "book: RTL matches reference ($$(wc -l < book.dut.txt) updates)"; \
	else \
	  echo "book: MISMATCH"; diff book.ref.txt book.dut.txt | head -20; exit 1; \
	fi

check-book-full: sim_book_vl full.itch.gz
	@echo "streaming a full session through the book on both sides"
	@zcat full.itch.gz | ./sim_book_vl +file=/dev/stdin +verilator+quiet 2>book.full.dut.log \
	  | grep -v '^- ' | sha256sum | cut -d' ' -f1 > book.dut.sha & \
	 zcat full.itch.gz | python3 tools/itch_book_ref.py - 2>book.full.ref.log \
	  | sha256sum | cut -d' ' -f1 > book.ref.sha & \
	 wait
	@tail -1 book.full.ref.log
	@tail -1 book.full.dut.log
	@if [ "$$(cat book.dut.sha)" = "$$(cat book.ref.sha)" ]; then \
	  echo "book, full session: RTL matches reference, sha256 $$(cut -c1-16 book.dut.sha)"; \
	else \
	  echo "book, full session: MISMATCH"; exit 1; \
	fi

lint:
	verilator --lint-only -Wall --top-module itch_parser $(RTL)
	verilator --lint-only -Wall --top-module itch_framer $(RTL)
	verilator --lint-only -Wall --top-module itch_reset_sync $(RTL)
	verilator --lint-only -Wall --top-module itch_book $(RTL)

# Same testbench Icarus runs, compiled by Verilator instead. Icarus
# manages 0.22 MB/s, which is fine for a slice and 15 hours for a
# session; this does 2.8 MB/s. Reusing the testbench rather than
# writing a C++ harness keeps one copy of the output format.
sim_file_vl: $(RTL) itch_file_tb.sv
	verilator --binary --timing -O3 -CFLAGS "-O2" --top-module itch_file_tb \
	  -o $@ --Mdir obj_vl $(RTL) itch_file_tb.sv
	cp obj_vl/$@ $@

NASDAQ_URL ?= https://emi.nasdaq.com/ITCH/Nasdaq%20ITCH/12302019.NASDAQ_ITCH50.gz

full.itch.gz:
	curl -L --fail -o $@ "$(NASDAQ_URL)"

# A full session is ~12 GB decompressed and 268.7M messages, so
# both sides stream from one gzip and are compared by digest instead of
# writing out tens of GB of text to diff. Verilator prints its own
# report lines to stdout, hence the filter.
check-full: sim_file_vl full.itch.gz
	@echo "streaming $$(du -h full.itch.gz | cut -f1) through RTL and reference, in parallel"
	@zcat full.itch.gz | ./sim_file_vl +file=/dev/stdin +verilator+quiet 2>full.dut.log \
	  | grep -v '^- ' | sha256sum | cut -d' ' -f1 > full.dut.sha & \
	 zcat full.itch.gz | python3 tools/itch_ref.py - 2>full.ref.log \
	  | sha256sum | cut -d' ' -f1 > full.ref.sha & \
	 wait
	@tail -1 full.ref.log
	@tail -1 full.dut.log
	@if [ "$$(cat full.dut.sha)" = "$$(cat full.ref.sha)" ]; then \
	  echo "full session: RTL matches reference, sha256 $$(cut -c1-16 full.dut.sha)"; \
	else \
	  echo "full session: MISMATCH"; exit 1; \
	fi

clean:
	rm -rf sim sim_book sim_book_vl sim_file sim_file_vl obj_vl obj_book_vl \
	  *.vcd *.dut.txt *.ref.txt *.sha *.log

.PHONY: run check check-book check-full check-book-full lint clean
