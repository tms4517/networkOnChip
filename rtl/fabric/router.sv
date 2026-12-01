// Copyright (c) 2023 Tej Sanghavi.
// This module implements a simple router for a network-on-chip (NoC).

// It receives packets from a Network Interface (NI) and neighboring routers
// if their respective `i_<>Valid` signal is asserted and stores them in FIFOs.
// The `fifoHasPacket[x]` signal is asserted when the FIFO holds a packet.

// The head packet of every input FIFO is decoded with a basic XY routing
// algorithm: the packet moves East/West until it reaches the destination
// column, then North/South until it reaches the destination row, then to the
// local NI. The decode raises a request to exactly one output port.

// Each output port has its own `arbiter`, which grants one of the input FIFOs
// requesting that output following a round-robin scheme and muxes the granted
// FIFO head onto the output (a 5x5 crossbar). The five outputs arbitrate in
// parallel, so packets heading to different outputs are forwarded in the same
// cycle and a stalled output only blocks the inputs waiting for it.

// The granted packet is loaded into the output register whenever the register
// is empty or is being emptied by a downstream handshake in the same cycle, so
// each output forwards one packet per cycle. A load pops the granted FIFO.
// The packet is presented by asserting the corresponding `o_<>Valid` signal
// and placing the packet on the `o_<>` bus. A handshake occurs when the
// corresponding `i_<>Ready` signal from the neighboring router or NI is also
// asserted.

`default_nettype none

module router
  import pa_noc::*;
#(parameter int unsigned GRID_WIDTH = 4
, parameter int unsigned PACKET_WIDTH = 77
, parameter int unsigned FIFO_ADDRESS_WIDTH = pa_noc::FIFO_ADDRESS_W
, localparam int unsigned COORD_WIDTH = $clog2(GRID_WIDTH)
, parameter bit [COORD_WIDTH-1:0] ROUTER_ROW = 0
, parameter bit [COORD_WIDTH-1:0] ROUTER_COL = 0
)
( input  var logic i_clk
, input  var logic i_arst_n

// From network interface
, input  var logic [PACKET_WIDTH-1:0] i_ni
, input  var logic                    i_niValid
, output var logic                    o_niReady

// From North neighbouring router
, input  var logic [PACKET_WIDTH-1:0] i_north
, input  var logic                    i_northValid
, output var logic                    o_northReady

// From South neighbouring router
, input  var logic [PACKET_WIDTH-1:0] i_south
, input  var logic                    i_southValid
, output var logic                    o_southReady

// From East neighbouring router
, input  var logic [PACKET_WIDTH-1:0] i_east
, input  var logic                    i_eastValid
, output var logic                    o_eastReady

// From West neighbouring router
, input  var logic [PACKET_WIDTH-1:0] i_west
, input  var logic                    i_westValid
, output var logic                    o_westReady

// To network interface
, output var logic [PACKET_WIDTH-1:0] o_ni
, output var logic                    o_niValid
, input  var logic                    i_niReady

// To North neighbouring router
, output var logic [PACKET_WIDTH-1:0] o_north
, output var logic                    o_northValid
, input  var logic                    i_northReady

// To South neighbouring router
, output var logic [PACKET_WIDTH-1:0] o_south
, output var logic                    o_southValid
, input  var logic                    i_southReady

// To East neighbouring router
, output var logic [PACKET_WIDTH-1:0] o_east
, output var logic                    o_eastValid
, input  var logic                    i_eastReady

// To West neighbouring router
, output var logic [PACKET_WIDTH-1:0] o_west
, output var logic                    o_westValid
, input  var logic                    i_westReady
);

  // {{{ Buffer inputs
  // If the FIFO is not full, it asserts the `o_<>Ready` signal to indicate it
  // can accept incoming packets. A handshake occurs and the FIFO stores the
  // packet when both `i_<>Valid` and `o_<>Ready` are asserted.

  // FIFO to buffer incoming packets from NI
  logic niFifoEmpty;
  logic niFifoFull;
  logic niFifoHasPacket;
  logic niFifoReadEn;
  logic [PACKET_WIDTH-1:0] niPacketFromFifo;

  always_comb
    niFifoHasPacket = !niFifoEmpty;

  // FIFO has a memory region to store incoming packets from NI.
  always_comb
    o_niReady = !niFifoFull;

  synchronousFifo
  #(.DATA_W (PACKET_WIDTH)
  , .ADDR_W (FIFO_ADDRESS_WIDTH)
  ) u_niFifo
  ( .i_clk
  , .i_arst_n
  , .i_writeEn   (i_niValid && o_niReady)
  , .i_readEn    (niFifoReadEn)
  , .i_writeData (i_ni)
  , .o_readData  (niPacketFromFifo)
  , .o_full      (niFifoFull)
  , .o_empty     (niFifoEmpty)
  );

  // FIFO to buffer incoming packets from North neighbouring router
  logic northFifoEmpty;
  logic northFifoFull;
  logic northFifoHasPacket;
  logic northFifoReadEn;
  logic [PACKET_WIDTH-1:0] northPacketFromFifo;

  always_comb
    northFifoHasPacket = !northFifoEmpty;

  always_comb
    o_northReady = !northFifoFull;

  synchronousFifo
  #(.DATA_W (PACKET_WIDTH)
  , .ADDR_W (FIFO_ADDRESS_WIDTH)
  ) u_northFifo
  ( .i_clk
  , .i_arst_n
  , .i_writeEn   (i_northValid && o_northReady)
  , .i_readEn    (northFifoReadEn)
  , .i_writeData (i_north)
  , .o_readData  (northPacketFromFifo)
  , .o_full      (northFifoFull)
  , .o_empty     (northFifoEmpty)
  );

  // FIFO to buffer incoming packets from South neighbouring router
  logic southFifoEmpty;
  logic southFifoFull;
  logic southFifoHasPacket;
  logic southFifoReadEn;
  logic [PACKET_WIDTH-1:0] southPacketFromFifo;

  always_comb
    southFifoHasPacket = !southFifoEmpty;

  always_comb
    o_southReady = !southFifoFull;

  synchronousFifo
  #(.DATA_W (PACKET_WIDTH)
  , .ADDR_W (FIFO_ADDRESS_WIDTH)
  ) u_southFifo
  ( .i_clk
  , .i_arst_n
  , .i_writeEn   (i_southValid && o_southReady)
  , .i_readEn    (southFifoReadEn)
  , .i_writeData (i_south)
  , .o_readData  (southPacketFromFifo)
  , .o_full      (southFifoFull)
  , .o_empty     (southFifoEmpty)
  );

  // FIFO to buffer incoming packets from East neighbouring router
  logic eastFifoEmpty;
  logic eastFifoFull;
  logic eastFifoHasPacket;
  logic eastFifoReadEn;
  logic [PACKET_WIDTH-1:0] eastPacketFromFifo;

  always_comb
    eastFifoHasPacket = !eastFifoEmpty;

  always_comb
    o_eastReady = !eastFifoFull;

  synchronousFifo
  #(.DATA_W (PACKET_WIDTH)
  , .ADDR_W (FIFO_ADDRESS_WIDTH)
  ) u_eastFifo
  ( .i_clk
  , .i_arst_n
  , .i_writeEn   (i_eastValid && o_eastReady)
  , .i_readEn    (eastFifoReadEn)
  , .i_writeData (i_east)
  , .o_readData  (eastPacketFromFifo)
  , .o_full      (eastFifoFull)
  , .o_empty     (eastFifoEmpty)
  );

  // FIFO to buffer incoming packets from West neighbouring router
  logic westFifoEmpty;
  logic westFifoFull;
  logic westFifoHasPacket;
  logic westFifoReadEn;
  logic [PACKET_WIDTH-1:0] westPacketFromFifo;

  always_comb
    westFifoHasPacket = !westFifoEmpty;

  always_comb
    o_westReady = !westFifoFull;

  synchronousFifo
  #(.DATA_W (PACKET_WIDTH)
  , .ADDR_W (FIFO_ADDRESS_WIDTH)
  ) u_westFifo
  ( .i_clk
  , .i_arst_n
  , .i_writeEn   (i_westValid && o_westReady)
  , .i_readEn    (westFifoReadEn)
  , .i_writeData (i_west)
  , .o_readData  (westPacketFromFifo)
  , .o_full      (westFifoFull)
  , .o_empty     (westFifoEmpty)
  );
  // }}} Buffer inputs

  // {{{ Gather input FIFOs
  // Pack the five input FIFOs into arrays indexed by `ty_DIRECTION` so the
  // route decode and crossbar can be repeated per port.

  logic [NUM_INPUT_FIFOS-1:0]                   fifoHasPacket;
  logic [NUM_INPUT_FIFOS-1:0]                   fifoReadEn;
  logic [NUM_INPUT_FIFOS-1:0][PACKET_WIDTH-1:0] fifoReadData;

  always_comb
    fifoHasPacket[NI] = niFifoHasPacket;

  always_comb
    fifoHasPacket[NORTH] = northFifoHasPacket;

  always_comb
    fifoHasPacket[SOUTH] = southFifoHasPacket;

  always_comb
    fifoHasPacket[EAST] = eastFifoHasPacket;

  always_comb
    fifoHasPacket[WEST] = westFifoHasPacket;

  always_comb
    fifoReadData[NI] = niPacketFromFifo;

  always_comb
    fifoReadData[NORTH] = northPacketFromFifo;

  always_comb
    fifoReadData[SOUTH] = southPacketFromFifo;

  always_comb
    fifoReadData[EAST] = eastPacketFromFifo;

  always_comb
    fifoReadData[WEST] = westPacketFromFifo;

  always_comb
    niFifoReadEn    = fifoReadEn[NI];

  always_comb
    northFifoReadEn = fifoReadEn[NORTH];

  always_comb
    southFifoReadEn = fifoReadEn[SOUTH];

  always_comb
    eastFifoReadEn  = fifoReadEn[EAST];

  always_comb
    westFifoReadEn  = fifoReadEn[WEST];
  // }}} Gather input FIFOs

  // {{{ XY route decode
  // Each input FIFO head requests exactly one output. Destination column
  // occupies packet[COORD_WIDTH-1:0], destination row occupies
  // packet[2*COORD_WIDTH-1:COORD_WIDTH]. The packet moves East/West until it
  // reaches the destination column, then North/South, then to the local NI.
  // `outputRequest[i][j]` is input FIFO i requesting output j.

  logic [NUM_INPUT_FIFOS-1:0][NUM_INPUT_FIFOS-1:0] outputRequest;

  for (genvar i = 0; i < NUM_INPUT_FIFOS; i++) begin: genRouteDecode

    logic [COORD_WIDTH-1:0] destinationRow, destinationCol;

    always_comb
      destinationRow = fifoReadData[i][2*COORD_WIDTH-1 -: COORD_WIDTH];

    always_comb
      destinationCol = fifoReadData[i][COORD_WIDTH-1 -: COORD_WIDTH];

    always_comb
      outputRequest[i][NI] =
        &{fifoHasPacket[i]
        , (destinationRow == ROUTER_ROW)
        , (destinationCol == ROUTER_COL)
        };

    // For edge routers some comparisons are always false (optimized away by
    // synthesis).
    /* verilator lint_off CMPCONST */
    /* verilator lint_off UNSIGNED */
    always_comb
      outputRequest[i][EAST] = fifoHasPacket[i]
                            && (destinationCol > ROUTER_COL);

    always_comb
      outputRequest[i][WEST] = fifoHasPacket[i]
                            && (destinationCol < ROUTER_COL);

    always_comb
      outputRequest[i][SOUTH] = &{fifoHasPacket[i]
                                , (destinationCol == ROUTER_COL)
                                , (destinationRow > ROUTER_ROW)
                                };

    always_comb
      outputRequest[i][NORTH] = &{fifoHasPacket[i]
                                , (destinationCol == ROUTER_COL)
                                , (destinationRow < ROUTER_ROW)
                                };
    /* verilator lint_on UNSIGNED */
    /* verilator lint_on CMPCONST */

  end: genRouteDecode

  // Transpose so each output's arbiter sees the input FIFOs requesting it.
  logic [NUM_INPUT_FIFOS-1:0][NUM_INPUT_FIFOS-1:0] requestToOutput;

  for (genvar j = 0; j < NUM_INPUT_FIFOS; j++) begin: genRequestToOutput
    for (genvar i = 0; i < NUM_INPUT_FIFOS; i++) begin: genInput

      always_comb
        requestToOutput[j][i] = outputRequest[i][j];

    end: genInput
  end: genRequestToOutput
  // }}} XY route decode

  // {{{ Gather output readys
  logic [NUM_INPUT_FIFOS-1:0] outputReady;

  always_comb
    outputReady[NI] = i_niReady;

  always_comb
    outputReady[NORTH] = i_northReady;

  always_comb
    outputReady[SOUTH] = i_southReady;

  always_comb
    outputReady[EAST] = i_eastReady;

  always_comb
    outputReady[WEST] = i_westReady;
  // }}} Gather output readys

  // {{{ Per-output arbitration and output register
  // Each output has its own arbiter (one slice of the 5x5 crossbar) and output
  // register. The granted packet is loaded when the register is empty or is
  // being emptied by a downstream handshake in the same cycle, so an output
  // forwards one packet per cycle while the downstream keeps accepting.
  // `fifoReadEnByOutput[j][i]` is output j popping input FIFO i.

  logic [NUM_INPUT_FIFOS-1:0][NUM_INPUT_FIFOS-1:0] fifoReadEnByOutput;
  logic [NUM_INPUT_FIFOS-1:0][PACKET_WIDTH-1:0]    outputPacket;
  logic [NUM_INPUT_FIFOS-1:0]                      outputPacketIsValid;
  logic [NUM_INPUT_FIFOS-1:0]                      outputLoad;
  logic [NUM_INPUT_FIFOS-1:0][PACKET_WIDTH-1:0]    outputData_q;
  logic [NUM_INPUT_FIFOS-1:0]                      outputValid_q;

  for (genvar j = 0; j < NUM_INPUT_FIFOS; j++) begin: genOutput

    arbiter
    #(.PACKET_WIDTH (PACKET_WIDTH)
    ) u_arbiter
    ( .i_clk
    , .i_arst_n
    , .i_request       (requestToOutput[j])
    , .i_fifoReadData  (fifoReadData)
    , .i_load          (outputLoad[j])
    , .o_fifoReadEn    (fifoReadEnByOutput[j])
    , .o_packet        (outputPacket[j])
    , .o_packetIsValid (outputPacketIsValid[j])
    );

    always_comb
      outputLoad[j] = outputPacketIsValid[j]
                    && (!outputValid_q[j] || outputReady[j]);

    always_ff @(posedge i_clk)
      if (outputLoad[j])
        outputData_q[j] <= outputPacket[j];
      else
        outputData_q[j] <= outputData_q[j];

    always_ff @(posedge i_clk, negedge i_arst_n)
      if (!i_arst_n)
        outputValid_q[j] <= '0;
      else if (outputLoad[j])
        outputValid_q[j] <= '1;
      else if (outputReady[j])
        outputValid_q[j] <= '0;
      else
        outputValid_q[j] <= outputValid_q[j];

  end: genOutput

  // A FIFO head requests exactly one output, so at most one output pops it.
  for (genvar i = 0; i < NUM_INPUT_FIFOS; i++) begin: genFifoReadEn

    always_comb
      fifoReadEn[i] = |{fifoReadEnByOutput[NI][i]
                      , fifoReadEnByOutput[NORTH][i]
                      , fifoReadEnByOutput[SOUTH][i]
                      , fifoReadEnByOutput[EAST][i]
                      , fifoReadEnByOutput[WEST][i]
                      };

  end: genFifoReadEn
  // }}} Per-output arbitration and output register

  // {{{ Drive output ports
  always_comb
    o_ni = outputData_q[NI];

  always_comb
    o_niValid = outputValid_q[NI];

  always_comb
    o_north = outputData_q[NORTH];

  always_comb
    o_northValid = outputValid_q[NORTH];

  always_comb
    o_south = outputData_q[SOUTH];

  always_comb
    o_southValid = outputValid_q[SOUTH];

  always_comb
    o_east = outputData_q[EAST];

  always_comb
    o_eastValid = outputValid_q[EAST];

  always_comb
    o_west = outputData_q[WEST];

  always_comb
    o_westValid = outputValid_q[WEST];
  // }}} Drive output ports

endmodule

`resetall
