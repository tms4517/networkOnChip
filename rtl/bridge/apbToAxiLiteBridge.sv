// Copyright (c) 2023 Tej Sanghavi.
// APB to AXI4-Lite bridge (single-beat, single outstanding).
//
// Presents an APB SUBORDINATE interface (driven by niApbTarget manager) and an
// AXI4-Lite MANAGER interface (driving a local AXI peripheral). Each APB access
// is translated into one AXI access; PREADY is held low until the AXI response.
// PSTRB maps to WSTRB and BRESP/RRESP to PSLVERR.

`default_nettype none

module apbToAxiLiteBridge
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

  // AXI4-Lite manager interface (this module is the manager)
, output var logic [31:0] o_awaddr
, output var logic        o_awvalid
, input  var logic        i_awready
, output var logic [31:0] o_wdata
, output var logic [3:0]  o_wstrb
, output var logic        o_wvalid
, input  var logic        i_wready
, input  var logic [1:0]  i_bresp
, input  var logic        i_bvalid
, output var logic        o_bready
, output var logic [31:0] o_araddr
, output var logic        o_arvalid
, input  var logic        i_arready
, input  var logic [31:0] i_rdata
, input  var logic [1:0]  i_rresp
, input  var logic        i_rvalid
, output var logic        o_rready
);

  typedef enum logic [2:0]
  { ST_IDLE   // Wait for the APB access phase
  , ST_WRITE  // AXI write address and write data
  , ST_B      // AXI write response
  , ST_AR     // AXI read address
  , ST_R      // AXI read data
  , ST_DONE   // Complete the APB access (PREADY high)
  } ty_state;

  ty_state state_q, state_d;

  logic [31:0] paddr_q;
  logic [31:0] pwdata_q;
  logic [3:0]  pstrb_q;
  logic        pwrite_q;
  logic [31:0] rdata_q;
  logic [1:0]  resp_q;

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
      pstrb_q <= '0;
    else if (accept)
      pstrb_q <= i_pstrb;
    else
      pstrb_q <= pstrb_q;

  always_ff @(posedge i_clk, negedge i_arst_n)
    if (!i_arst_n)
      pwrite_q <= 1'b0;
    else if (accept)
      pwrite_q <= i_pwrite;
    else
      pwrite_q <= pwrite_q;

  always_ff @(posedge i_clk, negedge i_arst_n)
    if (!i_arst_n)
      rdata_q <= '0;
    else if (state_q == ST_R && i_rvalid)
      rdata_q <= i_rdata;
    else
      rdata_q <= rdata_q;

  always_ff @(posedge i_clk, negedge i_arst_n)
    if (!i_arst_n)
      resp_q <= pa_noc::AXI_RESP_OKAY;
    else if (state_q == ST_B && i_bvalid)
      resp_q <= i_bresp;
    else if (state_q == ST_R && i_rvalid)
      resp_q <= i_rresp;
    else
      resp_q <= resp_q;
  // }}} Latched fields

  // {{{ Write address/data handshakes
  // AXI forbids a manager from waiting for AWREADY before asserting WVALID, so
  // AW and W are presented together; each valid drops once its own handshake
  // completes.

  logic awDone_q;

  always_ff @(posedge i_clk, negedge i_arst_n)
    if (!i_arst_n)
      awDone_q <= '0;
    else if (state_q != ST_WRITE)
      awDone_q <= '0;
    else if (o_awvalid && i_awready)
      awDone_q <= '1;
    else
      awDone_q <= awDone_q;

  logic wDone_q;

  always_ff @(posedge i_clk, negedge i_arst_n)
    if (!i_arst_n)
      wDone_q <= '0;
    else if (state_q != ST_WRITE)
      wDone_q <= '0;
    else if (o_wvalid && i_wready)
      wDone_q <= '1;
    else
      wDone_q <= wDone_q;

  logic writeHandshakesDone;

  always_comb
    writeHandshakesDone = (awDone_q || i_awready) && (wDone_q || i_wready);
  // }}} Write address/data handshakes

  // {{{ FSM
  always_ff @(posedge i_clk, negedge i_arst_n)
    if (!i_arst_n)
      state_q <= ST_IDLE;
    else
      state_q <= state_d;

  always_comb
    case (state_q)
      ST_IDLE:
        if (accept)
          state_d = i_pwrite ? ST_WRITE : ST_AR;
        else
          state_d = ST_IDLE;
      ST_WRITE:
        state_d = writeHandshakesDone ? ST_B : ST_WRITE;
      ST_B:
        state_d = i_bvalid ? ST_DONE : ST_B;
      ST_AR:
        state_d = i_arready ? ST_R : ST_AR;
      ST_R:
        state_d = i_rvalid ? ST_DONE : ST_R;
      ST_DONE:
        state_d = ST_IDLE;
      default:
        state_d = ST_IDLE;
    endcase
  // }}} FSM

  // {{{ AXI manager outputs
  always_comb
    o_awvalid = (state_q == ST_WRITE) && !awDone_q;

  always_comb
    o_awaddr = paddr_q;

  always_comb
    o_wvalid = (state_q == ST_WRITE) && !wDone_q;

  always_comb
    o_wdata = pwdata_q;

  always_comb
    o_wstrb = pstrb_q;

  always_comb
    o_bready = (state_q == ST_B);

  always_comb
    o_arvalid = (state_q == ST_AR);

  always_comb
    o_araddr = paddr_q;

  always_comb
    o_rready = (state_q == ST_R);
  // }}} AXI manager outputs

  // {{{ APB subordinate outputs
  always_comb
    o_pready = (state_q == ST_DONE);

  always_comb
    o_pslverr = (state_q == ST_DONE) && (resp_q != pa_noc::AXI_RESP_OKAY);

  always_comb
    o_prdata = rdata_q;
  // }}} APB subordinate outputs

endmodule

`resetall
