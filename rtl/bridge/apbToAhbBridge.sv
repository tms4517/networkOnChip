// Copyright (c) 2023 Tej Sanghavi.
// APB to AHB-Lite bridge (single-beat).
//
// Presents an APB SUBORDINATE interface (driven by niApbTarget manager) and an
// AHB-Lite MANAGER interface (driving a local AHB peripheral).  Each APB access
// is translated into one AHB single-beat transfer; PREADY is held low until the
// AHB data phase completes.  HRESP maps to PSLVERR.
//
// A write's PSTRB selects the AHB transfer: one byte, an aligned halfword or
// the full word sets HSIZE and HADDR[1:0].  Any other strobe (including none)
// cannot be expressed as a single AHB transfer, so it is not issued and the
// write returns PSLVERR.  Reads are always word transfers.

`default_nettype none

module apbToAhbBridge
( input  var logic i_clk
, input  var logic i_arst_n

  // APB subordinate interface (this module is the subordinate)
, input  var logic [31:0] i_paddr
, input  var logic [31:0] i_pwdata
, input  var logic        i_pwrite
, input  var logic [3:0]  i_pstrb
, input  var logic        i_psel
, input  var logic        i_penable
, output var logic        o_pready
, output var logic        o_pslverr
, output var logic [31:0] o_prdata

  // AHB-Lite manager interface (this module is the manager)
, output var logic        o_hsel
, output var logic [31:0] o_haddr
, output var logic        o_hwrite
, output var logic [2:0]  o_hsize
, output var logic [1:0]  o_htrans
, output var logic [31:0] o_hwdata
, input  var logic [31:0] i_hrdata
, input  var logic        i_hready
, input  var logic        i_hresp
);

  typedef enum logic [1:0]
  { ST_IDLE   // Wait for the APB access phase
  , ST_ADDR   // AHB address phase
  , ST_DATA   // AHB data phase (capture HRDATA/HRESP)
  , ST_DONE   // Complete the APB access (PREADY high)
  } ty_state;

  ty_state state_q, state_d;

  logic [31:0] paddr_q;
  logic [31:0] pwdata_q;
  logic        pwrite_q;
  logic [3:0]  pstrb_q;
  logic [31:0] rdata_q;
  logic        hresp_q;

  // APB access phase begins when both PSEL and PENABLE are asserted.
  logic accept;

  always_comb
    accept = (state_q == ST_IDLE) && i_psel && i_penable;

  // {{{ Latched fields
  always_ff @(posedge i_clk, negedge i_arst_n)
    if (!i_arst_n)
      paddr_q <= '0;
    else if (accept)
      paddr_q <= i_paddr;
    else
      paddr_q <= paddr_q;

  always_ff @(posedge i_clk, negedge i_arst_n)
    if (!i_arst_n)
      pwdata_q <= '0;
    else if (accept)
      pwdata_q <= i_pwdata;
    else
      pwdata_q <= pwdata_q;

  always_ff @(posedge i_clk, negedge i_arst_n)
    if (!i_arst_n)
      pwrite_q <= 1'b0;
    else if (accept)
      pwrite_q <= i_pwrite;
    else
      pwrite_q <= pwrite_q;

  always_ff @(posedge i_clk, negedge i_arst_n)
    if (!i_arst_n)
      pstrb_q <= '0;
    else if (accept)
      pstrb_q <= i_pstrb;
    else
      pstrb_q <= pstrb_q;

  always_ff @(posedge i_clk, negedge i_arst_n)
    if (!i_arst_n)
      rdata_q <= '0;
    else if (state_q == ST_DATA && i_hready)
      rdata_q <= i_hrdata;
    else
      rdata_q <= rdata_q;
  // }}} Latched fields

  // {{{ PSTRB -> AHB transfer size and byte address
  logic       strobeSupported;
  logic [2:0] strobeHsize;
  logic [1:0] strobeAddrLsb;

  always_comb
    case (pstrb_q)
      4'b0001, 4'b0010, 4'b0100, 4'b1000, 4'b0011, 4'b1100, 4'b1111:
        strobeSupported = 1'b1;
      default:
        strobeSupported = 1'b0;
    endcase

  always_comb
    case (pstrb_q)
      4'b0011, 4'b1100: strobeHsize = 3'd1; // halfword
      4'b1111:          strobeHsize = 3'd2; // word
      default:          strobeHsize = 3'd0; // byte
    endcase

  always_comb
    case (pstrb_q)
      4'b0010:          strobeAddrLsb = 2'd1;
      4'b0100, 4'b1100: strobeAddrLsb = 2'd2;
      4'b1000:          strobeAddrLsb = 2'd3;
      default:          strobeAddrLsb = 2'd0;
    endcase

  // An unsupported write strobe skips the AHB transfer and returns PSLVERR.
  logic skipAhb;

  always_comb
    skipAhb = (state_q == ST_ADDR) && pwrite_q && !strobeSupported;

  always_ff @(posedge i_clk, negedge i_arst_n)
    if (!i_arst_n)
      hresp_q <= 1'b0;
    else if (skipAhb)
      hresp_q <= 1'b1;
    else if (state_q == ST_DATA && i_hready)
      hresp_q <= i_hresp;
    else
      hresp_q <= hresp_q;
  // }}} PSTRB -> AHB transfer size and byte address

  // {{{ FSM
  always_ff @(posedge i_clk, negedge i_arst_n)
    if (!i_arst_n)
      state_q <= ST_IDLE;
    else
      state_q <= state_d;

  always_comb
    case (state_q)
      ST_IDLE:
        state_d = accept ? ST_ADDR : ST_IDLE;
      ST_ADDR:
        if (skipAhb)
          state_d = ST_DONE;
        else
          state_d = i_hready ? ST_DATA : ST_ADDR;
      ST_DATA:
        state_d = i_hready ? ST_DONE : ST_DATA;
      ST_DONE:
        state_d = ST_IDLE;
      default:
        state_d = ST_IDLE;
    endcase
  // }}} FSM

  // {{{ APB subordinate outputs
  always_comb
    o_pready = (state_q == ST_DONE);

  always_comb
    o_pslverr = (state_q == ST_DONE) && hresp_q;

  always_comb
    o_prdata = rdata_q;
  // }}} APB subordinate outputs

  // {{{ AHB manager outputs
  always_comb
    o_hsel = ((state_q == ST_ADDR) && !skipAhb) || (state_q == ST_DATA);

  always_comb
    o_htrans = ((state_q == ST_ADDR) && !skipAhb) ? pa_noc::AHB_TRANS_NONSEQ
                                                  : pa_noc::AHB_TRANS_IDLE;

  always_comb
    o_haddr = pwrite_q ? {paddr_q[31:2], strobeAddrLsb} : paddr_q;

  always_comb
    o_hwrite = pwrite_q;

  always_comb
    o_hsize = pwrite_q ? strobeHsize : 3'd2;

  always_comb
    o_hwdata = pwdata_q;
  // }}} AHB manager outputs

endmodule

`resetall
