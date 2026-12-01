// Copyright (c) 2026 Tej Sanghavi.

// Properties of the NoC `router`. Each property is expressed with auxiliary
// modelling logic and a single-cycle boolean checked by a concurrent assertion.
// `assert_*` booleans are the failing condition (high = violation) and are
// checked with `assert property (!assert_*)`; `assume_*` and `cover_*` are
// positive.
//
// The five router ports are packed into arrays indexed by
// `pa_noc::ty_DIRECTION` (NI, NORTH, SOUTH, EAST, WEST) so per-port properties
// can be repeated with a for loop. The router has one arbiter per output, so
// white-box arrays indexed [j][i] are output j, input FIFO i. Port-level
// properties are black-box; the per-output grants, requests, loads and FIFO
// pops are white-box references used to prove arbitration fairness and to
// track a packet through the router.

`default_nettype none

// Reset nets are referenced both as async resets and inside the assertion
// booleans (the disable-under-reset term), which is benign here.
/* verilator lint_off SYNCASYNCNET */

module routerAssertions
  import pa_noc::*;
#(parameter int unsigned GRID_WIDTH = 4
, parameter int unsigned PACKET_WIDTH = 8
, parameter int unsigned FIFO_ADDRESS_WIDTH = 2
, localparam int unsigned COORD_WIDTH = $clog2(GRID_WIDTH)
, parameter bit [COORD_WIDTH-1:0] ROUTER_ROW = 1
, parameter bit [COORD_WIDTH-1:0] ROUTER_COL = 1
, localparam int unsigned NUM_PORTS = NUM_INPUT_FIFOS
, localparam int unsigned PORT_WIDTH = $clog2(NUM_PORTS)
, localparam int unsigned DEPTH = 1 << FIFO_ADDRESS_WIDTH
)
( input var logic i_clk
, input var logic i_arst_n

  // Router input ports (packet into the router)
, input var logic [NUM_PORTS-1:0][PACKET_WIDTH-1:0] i_inData
, input var logic [NUM_PORTS-1:0]                   i_inValid
, input var logic [NUM_PORTS-1:0]                   i_inReady

  // Router output ports (packet out of the router)
, input var logic [NUM_PORTS-1:0][PACKET_WIDTH-1:0] i_outData
, input var logic [NUM_PORTS-1:0]                   i_outValid
, input var logic [NUM_PORTS-1:0]                   i_outReady

  // White-box: per-output arbiters ([output][input FIFO]) and FIFO pops
, input var logic [NUM_PORTS-1:0][NUM_PORTS-1:0]    i_grant
, input var logic [NUM_PORTS-1:0][NUM_PORTS-1:0]    i_request
, input var logic [NUM_PORTS-1:0][NUM_PORTS-1:0]    i_fifoReadEnByOutput
, input var logic [NUM_PORTS-1:0]                   i_fifoReadEn
, input var logic [NUM_PORTS-1:0]                   i_outputLoad
, input var logic [NUM_PORTS-1:0][PACKET_WIDTH-1:0] i_outputPacket
, input var logic [NUM_PORTS-1:0]                   i_outputPacketIsValid

  // White-box: FIFO state (helper invariants only)
, input var logic [NUM_PORTS-1:0][FIFO_ADDRESS_WIDTH:0]        i_fifoReadPointer
, input var logic [NUM_PORTS-1:0][FIFO_ADDRESS_WIDTH:0]        i_fifoWritePointer
, input var logic [NUM_PORTS-1:0][DEPTH-1:0][PACKET_WIDTH-1:0] i_fifoMem

  // Free inputs choosing which accepted packet is tracked end to end
, input var logic [PORT_WIDTH-1:0] i_trackPort
, input var logic                  i_trackPick
);

  localparam int unsigned OCCUPANCY_WIDTH = FIFO_ADDRESS_WIDTH + 1;
  localparam int unsigned WAIT_WIDTH = 4;

  // {{{ Auxiliary logic

  // {{{ Handshakes
  // A packet enters an input FIFO on `push`, moves into an output register on
  // a load, and leaves the router on an output handshake.

  logic [NUM_PORTS-1:0] push;

  always_comb
    push = i_inValid & i_inReady;

  logic [NUM_PORTS-1:0] outHandshake;

  always_comb
    outHandshake = i_outValid & i_outReady;
  // }}} Handshakes

  // {{{ Previous-cycle values
  // Used for stability, grant-hold and work-conserving checks.

  logic [NUM_PORTS-1:0] outValid_q;

  always_ff @(posedge i_clk, negedge i_arst_n)
    if (!i_arst_n)
      outValid_q <= '0;
    else
      outValid_q <= i_outValid;

  logic [NUM_PORTS-1:0] outReady_q;

  always_ff @(posedge i_clk, negedge i_arst_n)
    if (!i_arst_n)
      outReady_q <= '0;
    else
      outReady_q <= i_outReady;

  logic [NUM_PORTS-1:0][PACKET_WIDTH-1:0] outData_q;

  always_ff @(posedge i_clk, negedge i_arst_n)
    if (!i_arst_n)
      outData_q <= '0;
    else
      outData_q <= i_outData;

  logic [NUM_PORTS-1:0] outHandshake_q;

  always_ff @(posedge i_clk, negedge i_arst_n)
    if (!i_arst_n)
      outHandshake_q <= '0;
    else
      outHandshake_q <= outHandshake;

  logic [NUM_PORTS-1:0][NUM_PORTS-1:0] grant_q;

  always_ff @(posedge i_clk, negedge i_arst_n)
    if (!i_arst_n)
      grant_q <= '0;
    else
      grant_q <= i_grant;

  logic [NUM_PORTS-1:0][NUM_PORTS-1:0] request_q;

  always_ff @(posedge i_clk, negedge i_arst_n)
    if (!i_arst_n)
      request_q <= '0;
    else
      request_q <= i_request;

  logic [NUM_PORTS-1:0] outputLoad_q;

  always_ff @(posedge i_clk, negedge i_arst_n)
    if (!i_arst_n)
      outputLoad_q <= '0;
    else
      outputLoad_q <= i_outputLoad;

  logic [NUM_PORTS-1:0] outputPacketIsValid_q;

  always_ff @(posedge i_clk, negedge i_arst_n)
    if (!i_arst_n)
      outputPacketIsValid_q <= '0;
    else
      outputPacketIsValid_q <= i_outputPacketIsValid;
  // }}} Previous-cycle values

  // {{{ Input FIFO occupancy model
  // Reference count of packets held in each input FIFO: +1 on push, -1 on pop.

  logic [NUM_PORTS-1:0][OCCUPANCY_WIDTH-1:0] occupancy_d, occupancy_q;
  logic [NUM_PORTS-1:0]                      hasPacket;

  for (genvar i = 0; i < NUM_PORTS; i++) begin: genOccupancy

    always_ff @(posedge i_clk, negedge i_arst_n)
      if (!i_arst_n)
        occupancy_q[i] <= '0;
      else
        occupancy_q[i] <= occupancy_d[i];

    always_comb
      occupancy_d[i] = occupancy_q[i]
                      + OCCUPANCY_WIDTH'(push[i])
                      - OCCUPANCY_WIDTH'(i_fifoReadEn[i]);

    always_comb
      hasPacket[i] = (occupancy_q[i] != '0);

  end: genOccupancy
  // }}} Input FIFO occupancy model

  // {{{ Pops seen per input FIFO
  // `popByOutput[i][j]` transposes the router's [output][input] pop matrix so
  // each input FIFO can be checked for being popped by at most one output.

  logic [NUM_PORTS-1:0][NUM_PORTS-1:0] popByOutput;

  for (genvar i = 0; i < NUM_PORTS; i++) begin: genPopByOutput
    for (genvar j = 0; j < NUM_PORTS; j++) begin: genOutput

      always_comb
        popByOutput[i][j] = i_fifoReadEnByOutput[j][i];

    end: genOutput
  end: genPopByOutput
  // }}} Pops seen per input FIFO

  // {{{ Arbitration wait counters
  // Number of loads output j gives to other inputs while input i is requesting
  // output j and is not granted. Bounds the round-robin fairness.

  logic [NUM_PORTS-1:0][NUM_PORTS-1:0][WAIT_WIDTH-1:0] waitLoads_d;
  logic [NUM_PORTS-1:0][NUM_PORTS-1:0][WAIT_WIDTH-1:0] waitLoads_q;

  for (genvar j = 0; j < NUM_PORTS; j++) begin: genWaitLoads
    for (genvar i = 0; i < NUM_PORTS; i++) begin: genInput

      always_ff @(posedge i_clk, negedge i_arst_n)
        if (!i_arst_n)
          waitLoads_q[j][i] <= '0;
        else
          waitLoads_q[j][i] <= waitLoads_d[j][i];

      always_comb
        if (!i_request[j][i] || i_grant[j][i])
          waitLoads_d[j][i] = '0;
        else if (i_outputLoad[j])
          waitLoads_d[j][i] = waitLoads_q[j][i] + 1'b1;
        else
          waitLoads_d[j][i] = waitLoads_q[j][i];

    end: genInput
  end: genWaitLoads
  // }}} Arbitration wait counters

  // {{{ Tracked packet (symbolic scoreboard)
  // On a free `i_trackPick`, the packet pushed into port `i_trackPort` is
  // recorded together with the number of packets ahead of it in that FIFO.
  // Each pop of that FIFO moves it one place closer to the head; the pop with
  // nothing ahead moves the tracked packet into the output register of the
  // output that popped it, and the handshake on that output delivers it.
  // Because the pick is free, the proof covers every packet on every port.

  logic tracking_d, tracking_q;
  logic inOutput_d, inOutput_q;
  logic pick;
  logic trackedPop;
  logic trackedDelivered;

  always_ff @(posedge i_clk, negedge i_arst_n)
    if (!i_arst_n)
      tracking_q <= '0;
    else
      tracking_q <= tracking_d;

  always_comb
    pick = &{!tracking_q
          , !inOutput_q
          , i_trackPick
          , push[i_trackPort]
          };

  always_comb
    if (pick)
      tracking_d = '1;
    else if (trackedPop)
      tracking_d = '0;
    else
      tracking_d = tracking_q;

  logic [PORT_WIDTH-1:0] trackedPort_q;

  always_ff @(posedge i_clk, negedge i_arst_n)
    if (!i_arst_n)
      trackedPort_q <= '0;
    else if (pick)
      trackedPort_q <= i_trackPort;
    else
      trackedPort_q <= trackedPort_q;

  logic [PACKET_WIDTH-1:0] trackedPacket_q;

  always_ff @(posedge i_clk, negedge i_arst_n)
    if (!i_arst_n)
      trackedPacket_q <= '0;
    else if (pick)
      trackedPacket_q <= i_inData[i_trackPort];
    else
      trackedPacket_q <= trackedPacket_q;

  logic [OCCUPANCY_WIDTH-1:0] ahead_d, ahead_q;

  always_ff @(posedge i_clk, negedge i_arst_n)
    if (!i_arst_n)
      ahead_q <= '0;
    else
      ahead_q <= ahead_d;

  always_comb
    if (pick)
      ahead_d = occupancy_q[i_trackPort]
              - OCCUPANCY_WIDTH'(i_fifoReadEn[i_trackPort]);
    else if (tracking_q && i_fifoReadEn[trackedPort_q])
      ahead_d = ahead_q - 1'b1;
    else
      ahead_d = ahead_q;

  always_comb
    trackedPop = &{tracking_q
                , i_fifoReadEn[trackedPort_q]
                , (ahead_q == '0)
                };

  // Output that popped the tracked FIFO (one-hot pop matrix -> index).
  logic [NUM_PORTS-1:0][PORT_WIDTH-1:0] popOutputTerm;

  for (genvar j = 0; j < NUM_PORTS; j++) begin: genPopOutputTerm

    always_comb
      popOutputTerm[j] = i_fifoReadEnByOutput[j][trackedPort_q]
                       ? PORT_WIDTH'(j)
                       : '0;

  end: genPopOutputTerm

  logic [PORT_WIDTH-1:0] popOutput;

  always_comb
    popOutput = popOutputTerm[NI]
              | popOutputTerm[NORTH]
              | popOutputTerm[SOUTH]
              | popOutputTerm[EAST]
              | popOutputTerm[WEST];

  always_ff @(posedge i_clk, negedge i_arst_n)
    if (!i_arst_n)
      inOutput_q <= '0;
    else
      inOutput_q <= inOutput_d;

  logic [PORT_WIDTH-1:0] trackedOutput_q;

  always_ff @(posedge i_clk, negedge i_arst_n)
    if (!i_arst_n)
      trackedOutput_q <= '0;
    else if (trackedPop)
      trackedOutput_q <= popOutput;
    else
      trackedOutput_q <= trackedOutput_q;

  always_comb
    trackedDelivered = inOutput_q && outHandshake[trackedOutput_q];

  always_comb
    if (trackedPop)
      inOutput_d = '1;
    else if (trackedDelivered)
      inOutput_d = '0;
    else
      inOutput_d = inOutput_q;
  // }}} Tracked packet (symbolic scoreboard)

  // }}} Auxiliary logic

  // {{{ Stimulus constraints

  // The tracked port selector must name a real router port.
  logic assume_trackPortLegal;

  always_comb
    assume_trackPortLegal = (i_trackPort < PORT_WIDTH'(NUM_PORTS));

  trackPortLegal: assume property (@(posedge i_clk) assume_trackPortLegal);

  // }}} Stimulus constraints

  // {{{ Output interface assertions

  // Valid/ready: once presented, an output holds valid and data stable until
  // the downstream accepts it.
  for (genvar i = 0; i < NUM_PORTS; i++) begin: genAssertOutStable

    logic assert_outStableWhileStalled;

    always_comb
      assert_outStableWhileStalled =
        &{i_arst_n
        , outValid_q[i] && !outReady_q[i]
        , !(i_outValid[i] && (i_outData[i] == outData_q[i]))
        };

    outStableWhileStalled:
      assert property (@(posedge i_clk) !assert_outStableWhileStalled);

  end: genAssertOutStable

  // }}} Output interface assertions

  // {{{ XY routing assertions
  // Packets move along the row (east/west) until the destination column is
  // reached, then along the column (north/south), then to the local NI.

  logic [COORD_WIDTH-1:0] niRow, niCol;

  always_comb
    niRow = i_outData[NI][2*COORD_WIDTH-1 -: COORD_WIDTH];

  always_comb
    niCol = i_outData[NI][COORD_WIDTH-1 -: COORD_WIDTH];

  logic assert_niRouteCorrect;

  always_comb
    assert_niRouteCorrect = &{i_arst_n
                            , i_outValid[NI]
                            , !((niRow == ROUTER_ROW) && (niCol == ROUTER_COL))
                            };

  niRouteCorrect: assert property (@(posedge i_clk) !assert_niRouteCorrect);

  logic [COORD_WIDTH-1:0] northRow, northCol;

  always_comb
    northRow = i_outData[NORTH][2*COORD_WIDTH-1 -: COORD_WIDTH];

  always_comb
    northCol = i_outData[NORTH][COORD_WIDTH-1 -: COORD_WIDTH];

  logic assert_northRouteCorrect;

  always_comb
    assert_northRouteCorrect =
      &{i_arst_n
      , i_outValid[NORTH]
      , !((northCol == ROUTER_COL) && (northRow < ROUTER_ROW))
      };

  northRouteCorrect:
    assert property (@(posedge i_clk) !assert_northRouteCorrect);

  logic [COORD_WIDTH-1:0] southRow, southCol;

  always_comb
    southRow = i_outData[SOUTH][2*COORD_WIDTH-1 -: COORD_WIDTH];

  always_comb
    southCol = i_outData[SOUTH][COORD_WIDTH-1 -: COORD_WIDTH];

  logic assert_southRouteCorrect;

  always_comb
    assert_southRouteCorrect =
      &{i_arst_n
      , i_outValid[SOUTH]
      , !((southCol == ROUTER_COL) && (southRow > ROUTER_ROW))
      };

  southRouteCorrect:
    assert property (@(posedge i_clk) !assert_southRouteCorrect);

  logic [COORD_WIDTH-1:0] eastCol;

  always_comb
    eastCol = i_outData[EAST][COORD_WIDTH-1 -: COORD_WIDTH];

  logic assert_eastRouteCorrect;

  always_comb
    assert_eastRouteCorrect = &{i_arst_n
                              , i_outValid[EAST]
                              , (eastCol <= ROUTER_COL)
                              };

  eastRouteCorrect:
    assert property (@(posedge i_clk) !assert_eastRouteCorrect);

  logic [COORD_WIDTH-1:0] westCol;

  always_comb
    westCol = i_outData[WEST][COORD_WIDTH-1 -: COORD_WIDTH];

  logic assert_westRouteCorrect;

  always_comb
    assert_westRouteCorrect = &{i_arst_n
                              , i_outValid[WEST]
                              , (westCol >= ROUTER_COL)
                              };

  westRouteCorrect:
    assert property (@(posedge i_clk) !assert_westRouteCorrect);

  // }}} XY routing assertions

  // {{{ Input FIFO assertions

  for (genvar i = 0; i < NUM_PORTS; i++) begin: genAssertFifo

    // A FIFO head requests one output, so at most one output pops it (no
    // duplication).
    logic assert_fifoPoppedByOneOutput;

    always_comb
      assert_fifoPoppedByOneOutput = &{i_arst_n
                                     , !$onehot0(popByOutput[i])
                                     };

    fifoPoppedByOneOutput:
      assert property (@(posedge i_clk) !assert_fifoPoppedByOneOutput);

    // A FIFO is only popped while it holds a packet.
    logic assert_popOnlyNonEmpty;

    always_comb
      assert_popOnlyNonEmpty = &{i_arst_n
                              , i_fifoReadEn[i]
                              , !hasPacket[i]
                              };

    popOnlyNonEmpty:
      assert property (@(posedge i_clk) !assert_popOnlyNonEmpty);

    // Ready is deasserted exactly when the FIFO is full (no overflow, no
    // needless back-pressure).
    logic assert_readyMatchesOccupancy;

    always_comb
      assert_readyMatchesOccupancy =
        &{i_arst_n
        , i_inReady[i] != (occupancy_q[i] < OCCUPANCY_WIDTH'(DEPTH))
        };

    readyMatchesOccupancy:
      assert property (@(posedge i_clk) !assert_readyMatchesOccupancy);

  end: genAssertFifo

  // Every output load pops exactly one input FIFO, and nothing is popped
  // without a load (no loss, no duplication, no spurious packets).
  for (genvar j = 0; j < NUM_PORTS; j++) begin: genAssertLoadPops

    logic assert_loadPopsOneFifo;

    always_comb
      assert_loadPopsOneFifo =
        &{i_arst_n
        , !$onehot0(i_fifoReadEnByOutput[j])
          || ((|i_fifoReadEnByOutput[j]) != i_outputLoad[j])
        };

    loadPopsOneFifo:
      assert property (@(posedge i_clk) !assert_loadPopsOneFifo);

  end: genAssertLoadPops

  // }}} Input FIFO assertions

  // {{{ Arbitration assertions

  for (genvar j = 0; j < NUM_PORTS; j++) begin: genAssertArbiter

    logic assert_grantOneHot;

    always_comb
      assert_grantOneHot = &{i_arst_n
                          , !$onehot0(i_grant[j])
                          };

    grantOneHot: assert property (@(posedge i_clk) !assert_grantOneHot);

    // A grant to an input still requesting this output is held until its
    // packet is loaded, so a stalled output never sees its packet change.
    logic assert_grantHeldUntilLoad;

    always_comb
      assert_grantHeldUntilLoad = &{i_arst_n
                                 , (grant_q[j] != '0)
                                 , |(grant_q[j] & request_q[j])
                                 , !outputLoad_q[j]
                                 , (i_grant[j] != grant_q[j])
                                 };

    grantHeldUntilLoad:
      assert property (@(posedge i_clk) !assert_grantHeldUntilLoad);

    for (genvar i = 0; i < NUM_PORTS; i++) begin: genAssertFairness

      // Round-robin fairness: an input waiting for output j is granted before
      // more than NUM_PORTS-1 other packets are loaded into output j.
      logic assert_roundRobinFair;

      always_comb
        assert_roundRobinFair =
          &{i_arst_n
          , (waitLoads_q[j][i] > WAIT_WIDTH'(NUM_PORTS - 1))
          };

      roundRobinFair:
        assert property (@(posedge i_clk) !assert_roundRobinFair);

      // Starvation freedom at a looser bound.
      logic assert_starvationFree;

      always_comb
        assert_starvationFree =
          &{i_arst_n
          , (waitLoads_q[j][i] > WAIT_WIDTH'(2 * (NUM_PORTS - 1)))
          };

      starvationFree:
        assert property (@(posedge i_clk) !assert_starvationFree);

    end: genAssertFairness

  end: genAssertArbiter

  // }}} Arbitration assertions

  // {{{ Data integrity assertions

  // Helper invariant: the occupancy model matches the FIFO pointers.
  for (genvar i = 0; i < NUM_PORTS; i++) begin: genAssertOccupancyModel

    logic [OCCUPANCY_WIDTH-1:0] pointerOccupancy;

    always_comb
      pointerOccupancy = i_fifoWritePointer[i] - i_fifoReadPointer[i];

    logic assert_occupancyMatchesPointers;

    always_comb
      assert_occupancyMatchesPointers = &{i_arst_n
                                        , (occupancy_q[i] != pointerOccupancy)
                                        };

    occupancyMatchesPointers:
      assert property (@(posedge i_clk) !assert_occupancyMatchesPointers);

  end: genAssertOccupancyModel

  // Helper invariant: the tracked packet sits in FIFO memory `ahead` slots
  // after the read pointer.
  logic [FIFO_ADDRESS_WIDTH-1:0] trackedSlot;

  always_comb
    trackedSlot =
      FIFO_ADDRESS_WIDTH'(i_fifoReadPointer[trackedPort_q] + ahead_q);

  logic assert_trackedInMemory;

  always_comb
    assert_trackedInMemory =
      &{i_arst_n
      , tracking_q
      , (i_fifoMem[trackedPort_q][trackedSlot] != trackedPacket_q)
      };

  trackedInMemory: assert property (@(posedge i_clk) !assert_trackedInMemory);

  // Helper invariant: while tracked, the packet is still inside its FIFO.
  logic assert_trackedInFifo;

  always_comb
    assert_trackedInFifo = &{i_arst_n
                          , tracking_q
                          , (ahead_q >= occupancy_q[trackedPort_q])
                          };

  trackedInFifo: assert property (@(posedge i_clk) !assert_trackedInFifo);

  // The tracked packet is loaded into an output register unmodified, in FIFO
  // order.
  logic assert_trackedLoadIntegrity;

  always_comb
    assert_trackedLoadIntegrity =
      &{i_arst_n
      , trackedPop
      , (i_outputPacket[popOutput] != trackedPacket_q)
      };

  trackedLoadIntegrity:
    assert property (@(posedge i_clk) !assert_trackedLoadIntegrity);

  // While in an output register the tracked packet is presented unmodified
  // until the downstream accepts it, so it leaves the router intact.
  logic assert_trackedPacketIntegrity;

  always_comb
    assert_trackedPacketIntegrity =
      &{i_arst_n
      , inOutput_q
      , !(i_outValid[trackedOutput_q]
          && (i_outData[trackedOutput_q] == trackedPacket_q))
      };

  trackedPacketIntegrity:
    assert property (@(posedge i_clk) !assert_trackedPacketIntegrity);

  // }}} Data integrity assertions

  // {{{ Work-conserving assertions
  // With starvationFree, these imply every packet is delivered as long as
  // the downstream keeps accepting.

  for (genvar j = 0; j < NUM_PORTS; j++) begin: genAssertWorkConserving

    // An input requesting output j is presented by its arbiter next cycle,
    // unless output j just loaded a packet.
    logic assert_arbiterWorkConserving;

    always_comb
      assert_arbiterWorkConserving = &{i_arst_n
                                     , |request_q[j]
                                     , !outputLoad_q[j]
                                     , !i_outputPacketIsValid[j]
                                     };

    arbiterWorkConserving:
      assert property (@(posedge i_clk) !assert_arbiterWorkConserving);

    // A presented packet is loaded into an empty output register, so the
    // output is valid next cycle.
    logic assert_outputWorkConserving;

    always_comb
      assert_outputWorkConserving = &{i_arst_n
                                    , outputPacketIsValid_q[j]
                                    , !outValid_q[j]
                                    , !i_outValid[j]
                                    };

    outputWorkConserving:
      assert property (@(posedge i_clk) !assert_outputWorkConserving);

    // No bubble: a presented packet is loaded in the same cycle the output
    // register is emptied, so back-to-back packets forward every cycle.
    logic assert_noBubble;

    always_comb
      assert_noBubble = &{i_arst_n
                        , outputPacketIsValid_q[j]
                        , outHandshake_q[j]
                        , !i_outValid[j]
                        };

    noBubble: assert property (@(posedge i_clk) !assert_noBubble);

  end: genAssertWorkConserving

  // }}} Work-conserving assertions

  // {{{ Cover properties

  for (genvar i = 0; i < NUM_PORTS; i++) begin: genCover

    // Each output can forward a packet.
    logic cover_outHandshake;

    always_comb
      cover_outHandshake = outHandshake[i];

    outHandshakeSeen: cover property (@(posedge i_clk) cover_outHandshake);

    // Each output can forward packets on consecutive cycles (peak throughput
    // of one packet per cycle per output).
    logic cover_peakThroughput;

    always_comb
      cover_peakThroughput = outHandshake[i] && outHandshake_q[i];

    peakThroughput: cover property (@(posedge i_clk) cover_peakThroughput);

    // Each input FIFO can fill and apply back-pressure.
    logic cover_inFifoFull;

    always_comb
      cover_inFifoFull = i_arst_n && !i_inReady[i];

    inFifoFull: cover property (@(posedge i_clk) cover_inFifoFull);

  end: genCover

  // All five input FIFOs hold packets at once (full contention).
  logic cover_allPortsContending;

  always_comb
    cover_allPortsContending = &hasPacket;

  allPortsContending:
    cover property (@(posedge i_clk) cover_allPortsContending);

  // Two outputs forward in the same cycle (parallel arbitration).
  logic cover_parallelForward;

  always_comb
    cover_parallelForward = !$onehot0(outHandshake);

  parallelForward: cover property (@(posedge i_clk) cover_parallelForward);

  // All five outputs forward in the same cycle.
  logic cover_allOutputsForward;

  always_comb
    cover_allOutputsForward = &outHandshake;

  allOutputsForward:
    cover property (@(posedge i_clk) cover_allOutputsForward);

  // A tracked packet is delivered.
  logic cover_trackedDelivered;

  always_comb
    cover_trackedDelivered = trackedDelivered;

  trackedDeliveredSeen:
    cover property (@(posedge i_clk) cover_trackedDelivered);

  // }}} Cover properties

endmodule

/* verilator lint_on SYNCASYNCNET */
`resetall
