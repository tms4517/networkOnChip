# Formal Verification Plan — `router`

## 1. Purpose

This document describes the formal verification (FV) plan for the NoC
`router` ([rtl/fabric/router.sv](../../../rtl/fabric/router.sv)). The router
buffers packets from its local NI and four mesh neighbours in five input
FIFOs, decodes each FIFO head with XY routing into a request for one output,
and has one round-robin `arbiter` per output (a 5x5 crossbar). Each output
loads its granted packet into a registered valid/ready output whenever the
register is empty or being emptied, so all five outputs can forward in the
same cycle and each output forwards one packet per cycle.

The goal is an unbounded proof that, for every legal stimulus, the router
never loses, duplicates, corrupts or misroutes a packet, obeys valid/ready,
arbitrates fairly and always makes forward progress.

## 2. Design under test

| Item          | Value                                                        |
|---------------|--------------------------------------------------------------|
| Top module    | `router` (+ 5x `arbiter`, `roundRobinArbiter`, `synchronousFifo`) |
| Parameters    | `GRID_WIDTH`, `PACKET_WIDTH`, `FIFO_ADDRESS_WIDTH`, `ROUTER_ROW`, `ROUTER_COL` |
| Clock         | `i_clk`                                                      |
| Reset         | `i_arst_n` (async, active-low)                               |
| FV config     | `GRID_WIDTH=4`, `PACKET_WIDTH=8`, `FIFO_ADDRESS_WIDTH=2`, `ROUTER_ROW=1`, `ROUTER_COL=1` |

`PACKET_WIDTH=8` keeps the destination coordinates (`[3:0]`) plus 4 payload
bits; the datapath is bit-symmetric so wider packets add nothing. Row/column 1
is an interior router so all four neighbour directions are reachable.

### 2.1 Ports

Packed into `[5]` arrays indexed by `pa_noc::ty_DIRECTION`
(`NI`, `NORTH`, `SOUTH`, `EAST`, `WEST`):

- Input side: `i_<dir>`, `i_<dir>Valid`, `o_<dir>Ready` (= FIFO not full).
- Output side: `o_<dir>`, `o_<dir>Valid` (registered), `i_<dir>Ready`.
- Packet layout (LSB first): `dstCol[COORD_WIDTH-1:0]`,
  `dstRow[2*COORD_WIDTH-1:COORD_WIDTH]`, payload above.

### 2.2 Key internal signals (white-box references)

Arrays indexed `[j][i]` are output `j`, input FIFO `i`.

| Signal                       | Description                                         |
|------------------------------|-----------------------------------------------------|
| `u_dut.genOutput[j].u_arbiter.grant` | One-hot round-robin grant of output `j` (registered `grant_q`) |
| `u_dut.requestToOutput`      | `[j][i]`: FIFO `i` head is XY-routed to output `j`   |
| `u_dut.outputPacket`, `u_dut.outputPacketIsValid` | Per-output arbiter output (granted FIFO head) |
| `u_dut.outputLoad`           | Per-output load of the output register = `outputPacketIsValid && (!o_valid \|\| i_ready)` |
| `u_dut.fifoReadEnByOutput`   | `[j][i]`: output `j` pops FIFO `i` (= `grant & outputLoad`) |
| `u_dut.fifoReadEn`           | Per-FIFO pop, OR over outputs                        |
| `u_dut.u_<dir>Fifo.{readPointer_q,writePointer_q,mem}` | FIFO state, used only by helper invariants |

## 3. Verification strategy

- **Tool:** JasperGold FPV, run by `make formalRouterTb` from the repo root.
- **Files:** [routerTb.sv](routerTb.sv) (DUT + checker, all inputs free),
  [routerAssertions.sv](routerAssertions.sv) (checker),
  [jg/jg.tcl](jg/jg.tcl).
- **Style:** auxiliary modelling logic plus single-cycle booleans
  (`assert_*`, `assume_*`, `cover_*`), each checked by a concurrent
  `assert/assume/cover property`. Every boolean includes a `!i_arst_n` term.
- **Reference models in the checker:**
  - *Occupancy model*: per-port packet count (+1 on input handshake, -1 on
    FIFO pop). Gives the expected ready.
  - *Wait counters*: per output `j` and input `i`, loads output `j` gives to
    other inputs while input `i` requests output `j` and is not granted.
  - *Symbolic tracked packet*: on a free `i_trackPick`, the packet pushed into
    free port `i_trackPort` is recorded with the number of packets ahead of it.
    Each pop of that FIFO decrements the count; the pop at zero moves the
    tracked packet into the output register of the output that popped it,
    and the handshake on that output delivers it. Because the pick is free,
    the proof covers every packet on every port (Wolper-style data
    independence).
- **Coverage:** `check_cov` stimuli (reachability) and COI (checker
  observability) on `u_dut`.

## 4. Assumptions (constraints)

| ID | Assumption | Rationale |
|----|------------|-----------|
| A1 | `i_clk` free-running, `i_arst_n` asserted at start then deasserted. | JasperGold `clock` / `reset`. |
| A2 | `i_trackPort < 5`. | Selector names a real port (checker only). |

No constraints are placed on input packets, input valids or output readys:
the properties hold against an arbitrary environment (including
a neighbour that drops valid without a handshake or sends a packet that is not
XY-legal for the port it arrives on).

## 5. Assertions to be proved

Legend: **Dir** = Assertion (A), Cover (C).

### 5.1 Output interface

| ID | Dir | Property | Checker name |
|----|-----|----------|--------------|
| O2 | A | Per output: valid && !ready ⇒ next cycle valid stays high and data is unchanged. | `genAssertOutStable[*].assert_outStableWhileStalled` |

The old O1 (one output valid at a time) and O3 (no back-to-back forwards)
were removed: outputs now forward in parallel and back to back (see C5, C6).

### 5.2 XY routing

| ID | Dir | Property | Checker name |
|----|-----|----------|--------------|
| X1 | A | `o_niValid` ⇒ dst == (ROUTER_ROW, ROUTER_COL). | `assert_niRouteCorrect` |
| X2 | A | `o_northValid` ⇒ dstCol == COL && dstRow < ROW. | `assert_northRouteCorrect` |
| X3 | A | `o_southValid` ⇒ dstCol == COL && dstRow > ROW. | `assert_southRouteCorrect` |
| X4 | A | `o_eastValid` ⇒ dstCol > COL. | `assert_eastRouteCorrect` |
| X5 | A | `o_westValid` ⇒ dstCol < COL. | `assert_westRouteCorrect` |

### 5.3 Input FIFOs (no loss / no duplication)

| ID | Dir | Property | Checker name |
|----|-----|----------|--------------|
| F1 | A | Per output: each load pops exactly one FIFO; no pop without a load. | `genAssertLoadPops[*].loadPopsOneFifo` |
| F4 | A | Per FIFO: popped by at most one output (no duplication). | `genAssertFifo[*].fifoPoppedByOneOutput` |
| F2 | A | A FIFO is only popped while it holds a packet. | `genAssertFifo[*].assert_popOnlyNonEmpty` |
| F3 | A | `o_<dir>Ready` == occupancy < DEPTH (no overflow, no needless back-pressure). | `genAssertFifo[*].assert_readyMatchesOccupancy` |

### 5.4 Arbitration (per output `j`)

| ID | Dir | Property | Checker name |
|----|-----|----------|--------------|
| R1 | A | Grant is one-hot or zero. | `genAssertArbiter[*].grantOneHot` |
| R2 | A | A grant to an input still requesting output `j` is held until its packet is loaded. | `genAssertArbiter[*].grantHeldUntilLoad` |
| R3 | A | Strict round-robin: an input waiting for output `j` is granted before more than 4 (N-1) other packets are loaded into output `j`. | `genAssertArbiter[*].genAssertFairness[*].roundRobinFair` |
| R4 | A | Starvation freedom at 8 (2(N-1)) loads. | `genAssertArbiter[*].genAssertFairness[*].starvationFree` |

### 5.5 Data integrity

| ID | Dir | Property | Checker name |
|----|-----|----------|--------------|
| H1 | A | Helper: occupancy model == FIFO `writePointer - readPointer`. | `genAssertOccupancyModel[*].occupancyMatchesPointers` |
| H3 | A | Helper: tracked packet is in FIFO memory at `readPointer + ahead`. | `trackedInMemory` |
| D1 | A | Helper invariant: a tracked packet is still inside its FIFO (`ahead < occupancy`). | `assert_trackedInFifo` |
| D3 | A | The tracked packet is loaded into an output register unmodified and in FIFO order. | `assert_trackedLoadIntegrity` |
| D2 | A | While in the output register the tracked packet is valid and unmodified until handshaked, so it leaves the router intact. | `assert_trackedPacketIntegrity` |

H1 and H3 make D3 inductive.

D2 + D3 + F1 + F4 together give: every output packet is exactly one
previously accepted packet, unmodified, and every packet leaves exactly once.

### 5.6 Work conserving (per output `j`)

| ID | Dir | Property | Checker name |
|----|-----|----------|--------------|
| W1 | A | Arbiter work-conserving: an input requesting output `j` is presented next cycle unless output `j` just loaded. | `arbiterWorkConserving` |
| W2 | A | Output work-conserving: a presented packet is loaded into an empty output register, so the output is valid next cycle. | `outputWorkConserving` |
| W3 | A | No bubble: a presented packet is loaded in the same cycle the output register is emptied by a handshake. | `noBubble` |

With R4 and O2, W1–W3 mean every accepted packet is delivered as long as
the downstream keeps accepting, at one packet per cycle per output.

### 5.7 Covers (reachability)

| ID | Dir | Property | Checker name |
|----|-----|----------|--------------|
| C1 | C | Each output handshakes. | `genCover[*].outHandshakeSeen` |
| C2 | C | Each input FIFO fills (ready low). | `genCover[*].inFifoFull` |
| C3 | C | All five FIFOs non-empty at once. | `allPortsContending` |
| C4 | C | A tracked packet is delivered. | `trackedDeliveredSeen` |
| C5 | C | Peak throughput: each output handshakes on consecutive cycles. | `genCover[*].peakThroughput` |
| C6 | C | Two outputs handshake in the same cycle. | `parallelForward` |
| C7 | C | All five outputs handshake in the same cycle. | `allOutputsForward` |

## 6. Proof bring-up order

1. Covers C1–C7 (sanity: environment not over-constrained).
2. Shallow safety: R1, F2, F3, F4, X1–X5.
3. Handshake/arbitration: O2, F1, R2.
4. Data integrity D1, D3, D2 (H1, H3, D1 are induction helpers).
5. Fairness R3, R4.
6. Work conserving W1–W3.
7. Coverage: stimuli and COI on `u_dut` ≈ 100%.

## 7. Results (2026-12-01, JasperGold 2026.09p002, per-output arbitration)

Re-run with `make formalRouterTb`; logs in `logs/formalRouterTb/`
(`jg.log`, `router_fv_summary.rpt`, `router_cov.rpt`).

| Group | Properties | Result |
|-------|------------|--------|
| Output interface | O2 (x5) | Proven |
| XY routing | X1–X5 | Proven |
| Input FIFOs | F1 (x5), F2 (x5), F3 (x5), F4 (x5) | Proven |
| Arbitration | R1 (x5), R2 (x5), R3 (x25), R4 (x25) | Proven |
| Helpers | H1 (x5), H3, D1 | Proven |
| Data integrity | D2, D3 | Proven |
| Work conserving | W1 (x5), W2 (x5), W3 (x5) | Proven |
| Covers | C1–C7 | All covered |

114 assertions proven, 19 covers covered; every property proves in under
3 s. All five outputs forwarding in the same cycle (C7) is reached 4 cycles
after reset.

Stimuli coverage of `u_dut` is 91.7%. Every unreachable item is caused by
reset (the `!i_arst_n` branch of each flop and toggles of the reset nets),
because the reset is only applied at the start of the proof.

### History: single shared arbiter (before 2026-12-01)

The router previously had one arbiter for all five outputs and only acked it
on the registered output handshake. O1 proved that at most one output was
ever valid and O3 that a router never forwarded on two consecutive cycles
(one packet every two cycles per router). Both were removed when the router
moved to per-output arbitration.

### F-1: round-robin arbiter grants each port twice in a row (FIXED)

Before the fix R3 failed (CEX 13–15 cycles) and a wait depth of 8 was
reachable (temporary depth covers, since removed).

`roundRobinArbiter` computes the next grant (`grant_d`) from `mask_q`, but on
an ack `mask_q` only advances to the mask after the *previous* grant
(`mask_d` is decoded from `grant_q`). The mask therefore lags the grant by
one ack, so a port that still has packets is re-granted once before priority
moves on. With all five FIFOs busy the grant order is 0,0,1,1,2,2,3,3,4,4,...

- Impact: not a starvation bug — R4 proves the worst case wait is 8 forwards.
  But fairness is half that
  of true round-robin (4), and the header comment ("the next-highest-numbered
  client becomes highest priority") is not what the RTL does.
- A side effect: when the acked FIFO held only one packet the re-grant points
  at an empty FIFO, costing one dead cycle before re-arbitration.
- Fix (2026-11-11): `maskedReq = i_request & mask_d;` in `roundRobinArbiter`,
  so the next grant is picked with the mask after the current grant. R3 now
  proves on all ports. All runnable
  directed TBs still pass.

## 8. Open items / notes

- Edge/corner routers (row/col 0 or GRID_WIDTH-1): re-run with
  `ROUTER_ROW/ROUTER_COL` overridden to confirm no output toward a
  non-existent neighbour.
- `FIFO_ADDRESS_WIDTH` is proven at the default (2, depth 4); the logic is
  depth-generic.
- Mesh-level deadlock (request/response sharing one network) is out of scope
  for a single router; see the system-level item in the NoC FV backlog.
