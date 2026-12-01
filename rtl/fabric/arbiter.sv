// Copyright (c) 2023 Tej Sanghavi.

// Per-output arbiter of a router.
//
// A router instantiates one arbiter per output port (NI, North, South, East,
// West). Each input FIFO head requests exactly one output, so the five
// arbiters work in parallel and packets heading to different outputs are
// forwarded in the same cycle.
//
// - `roundRobinArbiter` generates a fair one-hot grant across the input FIFOs
//   requesting this output.
// - The granted FIFO head is muxed onto `o_packet`, and `o_packetIsValid` is
//   asserted while the granted FIFO still requests this output.
// - `i_load` is asserted by the router when `o_packet` is captured into the
//   output register. It acknowledges the grant and pops the granted FIFO via
//   `o_fifoReadEn`.

`default_nettype none

module arbiter
#(parameter int unsigned PACKET_WIDTH = 77
, localparam int unsigned NUM_INPUT_FIFOS = pa_noc::NUM_INPUT_FIFOS
)
( input  var logic                                         i_clk
, input  var logic                                         i_arst_n
, input  var logic [NUM_INPUT_FIFOS-1:0]                   i_request
, input  var logic [NUM_INPUT_FIFOS-1:0][PACKET_WIDTH-1:0] i_fifoReadData
, input  var logic                                         i_load
, output var logic [NUM_INPUT_FIFOS-1:0]                   o_fifoReadEn
, output var logic [PACKET_WIDTH-1:0]                      o_packet
, output var logic                                         o_packetIsValid
);

  // {{{ Round-robin grant
  // The grant is held until the packet is loaded into the output register so
  // the presented packet never changes while the output is stalled.

  logic [NUM_INPUT_FIFOS-1:0] grant;

  roundRobinArbiter u_roundRobinArbiter
  ( .i_clk
  , .i_rst_n   (i_arst_n)
  , .i_request (i_request)
  , .i_ack     (i_load)
  , .o_grant   (grant)
  );

  // A grant is stale for a cycle after its FIFO is popped or its new head
  // requests another output, so qualify it with the live request.
  always_comb
    o_packetIsValid = |(grant & i_request);
  // }}} Round-robin grant

  // {{{ Packet mux
  // AND-OR mux of the granted FIFO head onto the output packet.

  logic [NUM_INPUT_FIFOS-1:0][PACKET_WIDTH-1:0] packetSource;

  for (genvar i = 0; i < NUM_INPUT_FIFOS; i++) begin: genPacketMux

    always_comb
      packetSource[i] = grant[i] ? i_fifoReadData[i] : '0;

  end: genPacketMux

  always_comb
    o_packet =  packetSource[0]
              | packetSource[1]
              | packetSource[2]
              | packetSource[3]
              | packetSource[4];
  // }}} Packet mux

  // {{{ FIFO pop
  // Pop the granted FIFO when its packet is loaded into the output register.

  always_comb
    o_fifoReadEn = grant & {NUM_INPUT_FIFOS{i_load}};
  // }}} FIFO pop

endmodule

`resetall
