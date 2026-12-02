// Testbench: niAhbInitiator
// Drives AHB-Lite write transactions through niAhbInitiator and verifies
// packets arrive at the correct destination router NI output.
// Writes are non-posted: an echo responder at every other node (in the SV
// top) returns an OKAY response, and HREADYOUT must not complete the data
// phase before the request has reached its destination.
// The second half of the tests is pipelined: each address phase is driven in
// the cycle the previous data phase completes (HREADYOUT high), with no IDLE
// cycle in between.

#include <cstdlib>
#include <iomanip>
#include <iostream>

#include "Vtb_niAhbInitiator_top.h"
#include <verilated.h>
#include <verilated_vcd_c.h>

#define RESET_CYCLES 5

#ifndef GRID_WIDTH
#define GRID_WIDTH 4
#endif
#ifndef TIMEOUT_CYCLES
#define TIMEOUT_CYCLES 512
#endif
#ifndef MAX_SIM_TIME
#define MAX_SIM_TIME 5000
#endif

#define NUM_ROUTERS (GRID_WIDTH * GRID_WIDTH)
#define COORD_WIDTH 2 // clog2(4)
#define PAYLOAD_WIDTH 71
#define PACKET_WIDTH (PAYLOAD_WIDTH + COORD_WIDTH * 4) // 79

// AHB HTRANS encodings
#define HTRANS_IDLE   0
#define HTRANS_NONSEQ 2

vluint64_t sim_time = 0;
vluint64_t posedge_cnt = 0;

// ----------------------------------------------------------------
// AHB helper: drive a single AHB write transaction
// ----------------------------------------------------------------
enum AhbPhase { AHB_ADDR, AHB_DATA, AHB_ACCESS };

struct AhbTransaction {
  uint32_t addr;
  uint32_t wdata;
  uint8_t  size;
  bool     write;
  // Expected destination
  int      exp_dst_row;
  int      exp_dst_col;
  // Address phase overlaps the completion cycle of the previous transfer
  bool     back_to_back;
};

static inline int routerIndex(int row, int col) {
  return row * GRID_WIDTH + col;
}

// Extract an arbitrary bit range from the flat output bus
// Returns up to 32 bits starting at 'start_bit' from the flat array
static uint32_t extractBits(Vtb_niAhbInitiator_top *dut, int start_bit, int width) {
  const int BITS_PER_WORD = 32;
  int word_idx = start_bit / BITS_PER_WORD;
  int bit_off  = start_bit % BITS_PER_WORD;

  uint64_t raw = (uint64_t)(dut->o_routerToNi_flat[word_idx]) >> bit_off;
  if (bit_off > 0) {
    raw |= (uint64_t)(dut->o_routerToNi_flat[word_idx + 1]) << (32 - bit_off);
  }
  return (uint32_t)(raw & ((1ULL << width) - 1));
}

// Decode AHB payload fields directly from packet bits for a given router.
// Packet layout (79 bits):
//   [1:0]   = dstCol
//   [3:2]   = dstRow
//   [5:4]   = srcCol
//   [7:6]   = srcRow
//   [8]     = HRESP
//   [9]     = HWRITE
//   [12:10] = HSIZE
//   [14:13] = HTRANS
//   [46:15] = HDATA
//   [78:47] = HADDR
struct DecodedPayload {
  uint32_t haddr;
  uint32_t hdata;
  bool     hwrite;
  uint8_t  hsize;
};

static DecodedPayload decodePacketAtRouter(Vtb_niAhbInitiator_top *dut, int row, int col) {
  int pkt_start = routerIndex(row, col) * PACKET_WIDTH;
  DecodedPayload d;
  d.hwrite = extractBits(dut, pkt_start + 9,  1);
  d.hsize  = extractBits(dut, pkt_start + 10, 3);
  d.hdata  = extractBits(dut, pkt_start + 15, 32);
  d.haddr  = extractBits(dut, pkt_start + 47, 32);
  return d;
}

int main(int argc, char **argv, char **env) {
  (void)env;
  Verilated::commandArgs(argc, argv);
  Vtb_niAhbInitiator_top *dut = new Vtb_niAhbInitiator_top;

  Verilated::traceEverOn(true);
  VerilatedVcdC *m_trace = new VerilatedVcdC;
  dut->trace(m_trace, 5);
  m_trace->open("waveform_niAhbInitiator.vcd");

  // Test transactions
  AhbTransaction tests[] = {
    // addr,        wdata,       size, write, dst_row, dst_col, back_to_back
    {0x00001000,  0xDEADBEEF,  2,    true,  0, 1, false},  // Entry 0 -> (0,1)
    {0x10000004,  0xCAFEBABE,  2,    true,  1, 0, false},  // Entry 1 -> (1,0)
    {0x20000008,  0x12345678,  2,    true,  1, 1, false},  // Entry 2 -> (1,1)
    {0x3000000C,  0xA5A5A5A5,  2,    true,  3, 3, false},  // Entry 3 -> (3,3)
    {0x00002000,  0x11111111,  2,    true,  0, 1, true},   // pipelined
    {0x10002004,  0x22222222,  2,    true,  1, 0, true},   // pipelined
    {0x20002008,  0x33333333,  2,    true,  1, 1, true},   // pipelined
    {0x3000200C,  0x44444444,  2,    true,  3, 3, true},   // pipelined
  };
  const int NUM_TESTS = sizeof(tests) / sizeof(tests[0]);
  int current_test = 0;
  int tests_passed = 0;

  AhbPhase ahb_phase = AHB_ADDR;
  vluint64_t access_start = 0;
  bool dest_seen = false;
  bool dest_ok = false;

  // Drive the AHB address phase of tests[idx]
  auto driveAddressPhase = [&](int idx) {
    AhbTransaction &n = tests[idx];
    dut->i_hsel   = 1;
    dut->i_htrans = HTRANS_NONSEQ;
    dut->i_haddr  = n.addr;
    dut->i_hwrite = n.write ? 1 : 0;
    dut->i_hsize  = n.size;
    dut->i_hwdata = n.wdata;
    ahb_phase = AHB_DATA;
    dest_seen = false;
    dest_ok   = false;
    std::cout << "Test " << idx << ": AHB write addr=0x"
              << std::hex << n.addr << " wdata=0x" << n.wdata << std::dec
              << (n.back_to_back ? " (back-to-back)" : "") << std::endl;
  };

  std::cout << "=== niAhbInitiator Testbench ===" << std::endl;
  std::cout << "Running " << NUM_TESTS << " AHB write transactions" << std::endl;

  // Reset
  dut->i_clk = 0;
  dut->i_arst_n = 0;
  dut->i_hsel = 0;
  dut->i_htrans = HTRANS_IDLE;
  dut->i_haddr = 0;
  dut->i_hwdata = 0;
  dut->i_hwrite = 0;
  dut->i_hsize = 0;

  while (sim_time < MAX_SIM_TIME) {
    dut->i_clk ^= 1;
    dut->eval();

    if (dut->i_clk == 1) {
      posedge_cnt++;

      // Hold reset for RESET_CYCLES
      if (posedge_cnt <= RESET_CYCLES) {
        dut->i_arst_n = 0;
        dut->i_hsel = 0;
        dut->i_htrans = HTRANS_IDLE;
      } else {
        dut->i_arst_n = 1;
      }

      if (!dut->i_arst_n) {
        // In reset — do nothing
      } else if (current_test >= NUM_TESTS) {
        // All tests done
        break;
      } else {
        // AHB state machine
        AhbTransaction &t = tests[current_test];

        switch (ahb_phase) {
          case AHB_ADDR:
            driveAddressPhase(current_test);
            break;

          case AHB_DATA:
            // Data phase: deassert new-transfer request, hold HWDATA stable
            dut->i_htrans = HTRANS_IDLE;
            ahb_phase = AHB_ACCESS;
            access_start = posedge_cnt;
            break;

          case AHB_ACCESS:
            // Watch for the request packet at its destination
            if (!dest_seen &&
                (dut->o_routerToNiValid &
                 (1U << routerIndex(t.exp_dst_row, t.exp_dst_col)))) {
              DecodedPayload d = decodePacketAtRouter(dut, t.exp_dst_row, t.exp_dst_col);
              dest_seen = true;
              dest_ok   = (d.haddr == t.addr) &&
                          (d.hdata == t.wdata) &&
                          (d.hwrite == t.write) &&
                          (d.hsize == t.size);
              if (!dest_ok) {
                std::cout << "    Expected: addr=0x" << std::hex << t.addr
                          << " wdata=0x" << t.wdata << " hwrite=" << t.write
                          << " hsize=0x" << (int)t.size << std::dec << std::endl;
                std::cout << "    Got:      addr=0x" << std::hex << d.haddr
                          << " wdata=0x" << d.hdata << " hwrite=" << d.hwrite
                          << " hsize=0x" << (int)d.hsize << std::dec << std::endl;
              }
            }

            // Wait for HREADYOUT (only after the write response returns)
            if (dut->o_hreadyout) {
              if (dut->o_hresp) {
                std::cout << "  FAIL: Test " << current_test
                          << " — ERROR response on AHB transaction" << std::endl;
                m_trace->close();
                delete dut;
                return EXIT_FAILURE;
              }
              if (!dest_seen) {
                std::cout << "  FAIL: Test " << current_test
                          << " — HREADYOUT before the packet reached ("
                          << t.exp_dst_row << "," << t.exp_dst_col
                          << "): transfer completed without reaching the NoC"
                          << std::endl;
              } else if (dest_ok) {
                std::cout << "  PASS: Test " << current_test
                          << " — packet arrived at (" << t.exp_dst_row << ","
                          << t.exp_dst_col << ") with correct payload, then "
                          << "write response completed after "
                          << (posedge_cnt - access_start) << " cycles"
                          << std::endl;
                tests_passed++;
              } else {
                std::cout << "  FAIL: Test " << current_test
                          << " — payload mismatch at (" << t.exp_dst_row << ","
                          << t.exp_dst_col << ")" << std::endl;
              }
              // Transaction complete: start the next one in this same cycle
              // if it is pipelined, otherwise return the bus to IDLE.
              current_test++;
              if (current_test < NUM_TESTS && tests[current_test].back_to_back) {
                driveAddressPhase(current_test);
              } else {
                dut->i_hsel   = 0;
                dut->i_htrans = HTRANS_IDLE;
                ahb_phase = AHB_ADDR;
              }
            } else if ((posedge_cnt - access_start) > TIMEOUT_CYCLES) {
              std::cout << "  FAIL: Test " << current_test
                        << " — AHB HREADYOUT timeout" << std::endl;
              m_trace->close();
              delete dut;
              return EXIT_FAILURE;
            }
            break;

          default:
            break;
        }
      }
    }

    m_trace->dump(sim_time);
    sim_time++;
  }

  m_trace->close();

  std::cout << "\n=== Results: " << tests_passed << "/" << NUM_TESTS
            << " passed ===" << std::endl;

  delete dut;
  return (tests_passed == NUM_TESTS) ? EXIT_SUCCESS : EXIT_FAILURE;
}
