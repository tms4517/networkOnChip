NOC_ROOT ?= ../..
TB_DIR ?= .
VERILATOR ?= verilator
CXX = /tool/pandora64/.package/gcc-15.2.0/bin/g++
GRID_WIDTH ?= 2
PACKETS_PER_SOURCE ?= 256
BUILD_DIR = build/obj_dir

.PHONY: all build run clean

all: run

build:
	mkdir -p build
	$(VERILATOR) --binary --timing -Wall --top-module noc_perf_tb \
	  -F $(NOC_ROOT)/rtl/noc.f $(TB_DIR)/noc_perf_tb.sv \
	  --Mdir $(BUILD_DIR) \
	  -GGRID_WIDTH=$(GRID_WIDTH) \
	  -GPACKETS_PER_SOURCE=$(PACKETS_PER_SOURCE) \
	  -MAKEFLAGS "CXX=$(CXX) LINK=$(CXX)" \
	  -CFLAGS -std=c++20 -LDFLAGS "-pthread -static-libstdc++"

run: build
	./$(BUILD_DIR)/Vnoc_perf_tb

clean:
	rm -rf build
