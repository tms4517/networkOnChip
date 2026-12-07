// Copyright (c) 2026 Tej Sanghavi.
//
// Measures packet latency and throughput through the networkOnChip mesh using
// real ready/valid handshakes at the router NI ports. It runs a saturated
// single-source stream and three-source contention to one destination.

`default_nettype none

timeunit 1ns;
timeprecision 1ps;

module noc_perf_tb;

  parameter int unsigned GRID_WIDTH = 2;
  parameter int unsigned PACKETS_PER_SOURCE = 256;

  localparam int unsigned COORD_WIDTH = $clog2(GRID_WIDTH);
  localparam int unsigned PAYLOAD_WIDTH = 34;
  localparam int unsigned PACKET_WIDTH = PAYLOAD_WIDTH + (4 * COORD_WIDTH);
  localparam int unsigned SOURCE_COUNT = 3;
  localparam int unsigned MAX_CYCLES = 100000;

  logic clk;
  logic arst_n;

  logic [GRID_WIDTH-1:0][GRID_WIDTH-1:0][PACKET_WIDTH-1:0] niToRouter;
  logic [GRID_WIDTH-1:0][GRID_WIDTH-1:0] niToRouterValid;
  logic [GRID_WIDTH-1:0][GRID_WIDTH-1:0] niToRouterReady;
  logic [GRID_WIDTH-1:0][GRID_WIDTH-1:0][PACKET_WIDTH-1:0] routerToNi;
  logic [GRID_WIDTH-1:0][GRID_WIDTH-1:0] routerToNiValid;
  logic [GRID_WIDTH-1:0][GRID_WIDTH-1:0] routerToNiReady;

  logic [SOURCE_COUNT-1:0][PACKETS_PER_SOURCE-1:0][31:0] acceptedCycle;
  logic [SOURCE_COUNT-1:0][31:0] sentCount;
  logic [SOURCE_COUNT-1:0][31:0] receivedCount;
  logic [SOURCE_COUNT-1:0][COORD_WIDTH-1:0] sourceRow;
  logic [SOURCE_COUNT-1:0][COORD_WIDTH-1:0] sourceCol;

  noc
  #(.GRID_WIDTH (GRID_WIDTH)
  , .PAYLOAD_WIDTH (PAYLOAD_WIDTH)
  ) u_noc
  ( .i_clk (clk)
  , .i_arst_n (arst_n)
  , .i_niToRouter (niToRouter)
  , .i_niToRouterValid (niToRouterValid)
  , .o_niToRouterReady (niToRouterReady)
  , .o_routerToNi (routerToNi)
  , .o_routerToNiValid (routerToNiValid)
  , .i_routerToNiReady (routerToNiReady)
  );

  initial begin
    clk = 1'b0;
    forever #5 clk = !clk;
  end

  function automatic logic [PACKET_WIDTH-1:0] f_makePacket
  ( input logic [COORD_WIDTH-1:0] srcRow
  , input logic [COORD_WIDTH-1:0] srcCol
  , input logic [COORD_WIDTH-1:0] dstRow
  , input logic [COORD_WIDTH-1:0] dstCol
  , input logic [1:0] sourceId
  , input int unsigned packetIndex
  );
    logic [PAYLOAD_WIDTH-1:0] payload;
    payload = '0;
    payload[31:0] = packetIndex;
    payload[33:32] = sourceId;
    return {payload, srcRow, srcCol, dstRow, dstCol};
  endfunction

  task automatic runCase(input bit contention, input string caseName);
    int unsigned activeSources;
    logic [COORD_WIDTH-1:0] destinationRow;
    logic [COORD_WIDTH-1:0] destinationCol;
    int unsigned totalExpected;
    int unsigned totalSent;
    int unsigned totalReceived;
    int unsigned cycleCount;
    int unsigned firstDeliveryCycle;
    int unsigned lastDeliveryCycle;
    int unsigned deliverySpan;
    logic [1:0] sourceId;
    int unsigned packetIndex;
    int unsigned latency;
    int unsigned maxLatency;
    longint unsigned latencySum;
    logic [PAYLOAD_WIDTH-1:0] receivedPayload;

    activeSources = contention ? SOURCE_COUNT : 1;
    destinationRow = COORD_WIDTH'(GRID_WIDTH - 1);
    destinationCol = COORD_WIDTH'(GRID_WIDTH - 1);
    totalExpected = activeSources * PACKETS_PER_SOURCE;
    totalSent = 0;
    totalReceived = 0;
    cycleCount = 0;
    firstDeliveryCycle = 0;
    lastDeliveryCycle = 0;
    maxLatency = 0;
    latencySum = 0;

    sourceRow[0] = 0;
    sourceCol[0] = 0;
    sourceRow[1] = 0;
    sourceCol[1] = COORD_WIDTH'(GRID_WIDTH - 1);
    sourceRow[2] = COORD_WIDTH'(GRID_WIDTH - 1);
    sourceCol[2] = 0;
    for (int unsigned i = 0; i < SOURCE_COUNT; i++) begin
      sentCount[i] = 0;
      receivedCount[i] = 0;
      for (int unsigned j = 0; j < PACKETS_PER_SOURCE; j++) begin
        acceptedCycle[i][j] = 0;
      end
    end

    niToRouter = '0;
    niToRouterValid = '0;
    routerToNiReady = '0;
    arst_n = 1'b0;
    repeat (5) @(posedge clk);
    @(negedge clk);
    arst_n = 1'b1;
    routerToNiReady = '1;

    while (totalReceived < totalExpected) begin
      @(negedge clk);
      niToRouter = '0;
      niToRouterValid = '0;
      for (int unsigned i = 0; i < activeSources; i++) begin
        if (sentCount[i] < PACKETS_PER_SOURCE) begin
          niToRouter[sourceRow[i]][sourceCol[i]] = f_makePacket(
            sourceRow[i], sourceCol[i], destinationRow, destinationCol,
            i[1:0], sentCount[i]);
          niToRouterValid[sourceRow[i]][sourceCol[i]] = 1'b1;
        end
      end

      @(posedge clk);
      cycleCount++;
      for (int unsigned i = 0; i < activeSources; i++) begin
        if (niToRouterValid[sourceRow[i]][sourceCol[i]]
            && niToRouterReady[sourceRow[i]][sourceCol[i]]) begin
          acceptedCycle[i][sentCount[i]] = cycleCount;
          sentCount[i]++;
          totalSent++;
        end
      end

      if (routerToNiValid[destinationRow][destinationCol]
          && routerToNiReady[destinationRow][destinationCol]) begin
        receivedPayload = routerToNi[destinationRow][destinationCol]
              [PACKET_WIDTH-1:(4 * COORD_WIDTH)];
        sourceId = receivedPayload[33:32];
        packetIndex = receivedPayload[31:0];

        if (!contention && (sourceId != 0)) begin
          $fatal(1, "%s: invalid source id %0d", caseName, sourceId);
        end
        if (packetIndex != receivedCount[sourceId]) begin
             $fatal(1,
               "%s: out-of-order packet from source %0d: got %0d, expected %0d",
               caseName, sourceId, packetIndex, receivedCount[sourceId]);
        end
        if (packetIndex >= sentCount[sourceId]) begin
          $fatal(1, "%s: received packet before source handshake", caseName);
        end

        latency = cycleCount - acceptedCycle[sourceId][packetIndex];
        latencySum += {32'b0, latency};
        if (totalReceived == 0) begin
          firstDeliveryCycle = cycleCount;
        end
        lastDeliveryCycle = cycleCount;
        if (latency > maxLatency) begin
          maxLatency = latency;
        end
        receivedCount[sourceId]++;
        totalReceived++;
      end

      if (cycleCount >= MAX_CYCLES) begin
        $fatal(1, "%s: timeout after %0d cycles (%0d/%0d received)",
               caseName, cycleCount, totalReceived, totalExpected);
      end
    end

    deliverySpan = lastDeliveryCycle - firstDeliveryCycle + 1;
    $display("CASE %s", caseName);
    $display("  cycles: %0d", cycleCount);
    $display("  packets accepted/delivered: %0d/%0d", totalSent, totalReceived);
    $display("  injection throughput: %.4f packets/cycle",
             real'(totalSent) / real'(cycleCount));
    $display("  delivery throughput: %.4f packets/cycle",
             real'(totalReceived) / real'(cycleCount));
    $display("  delivery-window throughput: %.4f packets/cycle",
         real'(totalReceived) / real'(deliverySpan));
    $display("  latency average/max: %.2f/%0d cycles",
             real'(latencySum) / real'(totalReceived), maxLatency);
  endtask

  initial begin
    if (GRID_WIDTH < 2) begin
      $fatal(1, "GRID_WIDTH must be at least 2");
    end

    runCase(1'b0, "single_source_corner_to_corner");
    runCase(1'b1, "three_sources_to_one_corner");
    $display("PERFORMANCE TESTS PASSED");
    $finish;
  end

endmodule

`resetall
