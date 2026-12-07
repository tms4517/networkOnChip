# Network On Chip

This repository contains an implementation of a Network On Chip (NOC).

Initially, the intent of this repository was to gain a practical understanding
of NOC architecture and build my skills as an ASIC engineer. Over time, with
aid of AI, the repository developed from rudimentary ideas to a deployable IP.

## TL;DR

Connect APB, AHB-Lite and AXI4-Lite endpoints in separate clock domains through
one 2D mesh, generated from a single JSON description. Any initiator can reach
any target regardless of protocol: bridges at the target convert the protocol,
and clock domain crossings are inserted wherever an endpoint's clock differs
from the fabric's. The generator outputs a self-contained project with RTL, a
self-checking testbench, slave models, and lint, simulation and synthesis
flows.

Best suited to control and peripheral traffic: single-beat 32-bit accesses
with one outstanding transaction per initiator. It is not intended for burst
or high-bandwidth data paths.

## Features

- 2D-Mesh topology with deterministic XY routing.
- Square mesh: `GRID_WIDTH` x `GRID_WIDTH` routers, with `GRID_WIDTH` configurable.
- Each router output has its own round-robin arbiter (a 5x5 crossbar), so
  packets heading to different outputs are forwarded in the same cycle and
  every input competing for an output gets a fair share of it.
- Each router output forwards one packet per cycle (up to 5 packets per cycle
  per router).
- Each router input has a FIFO whose depth is set by `FIFO_ADDRESS_WIDTH`.
- Mesh fabric is independent of Initiator & Target communication protocol.
- Mesh fabric payload width (`PAYLOAD_WIDTH`) is sized to the widest
  protocol payload; a mixed-protocol mesh adds a 2-bit protocol opcode on top.
- Mesh fabric, initiators and targets can exist in their own clock domain.
- Simple repeated structure.
    1. A mesh of routers each connected to an initiator / target network
       interface that is connected to an initiator/target.

       ```mermaid
       flowchart LR
           I[Initiator] --> NII[Initiator NI] --> R0((Router 0,0))
           R0 <--> R1((Router 0,1))
           R1 --> NIT[Target NI] --> T[Target]
       ```

    2. A router can be connected to multiple initiators and/or targets.

       ```mermaid
       flowchart LR
           I0[Initiator A] --> NI0[Initiator NI<br/>NI_ID 0]
           T0[Target B] <--> NI1[Target NI<br/>NI_ID 1]
           I1[Initiator C] --> NI2[Initiator NI<br/>NI_ID 2]
           NI0 --> P
           NI1 <--> P
           NI2 --> P
           P[niRouterPort<br/>arbiter + NI_ID demux] <--> R((Router))
           R <--> MESH[Rest of mesh]
       ```

    3. A CDC bridge can exist between the mesh routers and network interface if
       they exist in different clock domains.

       ```mermaid
       flowchart LR
           subgraph CLK_A[Initiator clock domain]
               I0[Initiator A] --> NI0[Initiator NI]
           end
           subgraph CLK_B[Target clock domain]
               T0[Target B] <--> NI1[Target NI]
           end
           subgraph CLK_F[Fabric clock domain]
               P[niRouterPort] <--> R((Router)) <--> MESH[Rest of mesh]
           end
           NI0 --> C0[cdcNiBridge<br/>2x asyncFifo] --> P
           NI1 <--> C1[cdcNiBridge<br/>2x asyncFifo] <--> P
       ```

    4. Each initiator/target communicates in its native protocol. At the
       receiving end a bridge is responsible for converting the payload to the
       initiator/target's native protocol.

       ```mermaid
       flowchart LR
           subgraph INIT[Initiators - native payload + protocol opcode]
               AXI[AXI-Lite CPU] --> NIA[niAxiLiteInitiator]
               AHB[AHB DMA] --> NIH[niAhbInitiator]
               APB[APB IO] --> NIP[niApbInitiator]
           end
           subgraph FAB[2D mesh fabric - protocol agnostic]
               R00((0,0)) <--> R01((0,1))
               R00 <--> R10((1,0))
               R01 <--> R11((1,1))
               R10 <--> R11
           end
           NIA --> CA[cdcNiBridge] --> R00
           NIH --> R01
           NIP --> R10
           subgraph TGT[apbTargetBridge - opcode demux]
               D{opcode} -->|AXI-Lite| TA[niAxiLiteTarget] --> BA[axiLiteToApbBridge]
               D -->|AHB| TH[niAhbTarget] --> BH[ahbToApbBridge]
               D -->|APB| TP[niApbTarget]
               BA --> M[APB bus mux]
               BH --> M
               TP --> M
           end
           R11 --> CT[cdcNiBridge] --> D
           M --> PER[APB Peripheral]
       ```
- A NOC can be auto-configured from a JSON file describing the endpoints. The
  generator produces a self-contained project: RTL, testbench, slave models,
  Makefile with lint, simulation and synthesis targets, a Yosys script and a
  Mermaid architecture diagram (`architecture.md`).

## Tools

| Tool | Used for | Notes |
| ---- | -------- | ----- |
| [Verilator](https://www.veripool.org/verilator/) 5.x | Lint and directed / generated testbenches | Generated testbenches use `--timing`. |
| C++ compiler with C++20 coroutines (GCC >= 10) | Building Verilator testbenches | Override with `make sim CXX=<path/to/g++>`. |
| [svlint](https://github.com/dalance/svlint) | Style lint | Rules in `.svlint.toml`. |
| [Yosys](https://github.com/YosysHQ/yosys) + [yosys-slang](https://github.com/povik/yosys-slang) | Generic synthesis | Set `YOSYS_SLANG_LIBSTDCPP` if the plugin needs a newer libstdc++. |
| Python >= 3.7 | `autoConfiguration/nocGen.py` | Standard library only. |
| GNU Make | All flows | |
| JasperGold (optional) | Formal proof of the router (`make formalRouterTb`) | Set `GRID` to prefix a job-submission command. A SymbiYosys flow is on branch `useSbyInsteadOfJasper`. |
| GTKWave (optional) | Viewing waveforms | |

## Quick start

All flows run from the repository root and write their output to
`logs/<target>/`.

```sh
git clone https://github.com/tms4517/networkOnChip.git
cd networkOnChip

make lint                   # Verilator + svlint on rtl/noc.f
make nocApbIntegration1Tb   # build and run one directed testbench (any <name>Tb)
make synthesis              # generic Yosys synthesis of the noc top level
make formalRouterTb         # formal proof of the router (needs JasperGold)
make clean                  # remove logs/
```

The testbench names are listed in `DIRECTED_TBS` in the [Makefile](Makefile)
and described in the
[Verification wiki](https://github.com/tms4517/networkOnChip/wiki/Verification).

To generate a NoC for your own system from a JSON description:

```sh
python3 autoConfiguration/nocGen.py autoConfiguration/examples/mixedProtocol.json -o build/myNoc
cd build/myNoc
make lint sim synth
```

## Supported communication protocols

The NOC has been designed to support any arbitrary communication protocol.

Currently, RTL has been created to support the following (32-bit address and
data, single-beat transfers):
- AMBA 3 APB with the APB4 `PSTRB` write strobe: supports `PREADY` wait states
  and `PSLVERR`. `PPROT` and other APB4/APB5 signals are not supported.
- AMBA 3 AHB-Lite: supports `HSEL`, `HTRANS`, `HSIZE`, `HREADY`/`HREADYOUT`
  wait states and 1-bit `HRESP`. `HBURST`, `HPROT` and `HMASTLOCK` are not
  supported.
- AMBA 4 AXI4-Lite: supports all 5 channels with `WSTRB`, `BRESP`, `RRESP`.
  `AWPROT`/`ARPROT` are not supported.

## Architecture
See: [Architecture wiki](https://github.com/tms4517/networkOnChip/wiki/Architecture)

## RTL

```
rtl/
  pa_noc.sv     package: payload structs, protocol opcode, address-map entry
  noc.f         file list: package, fabric and NIs (bridges are added separately)
  fabric/       noc, mesh, router, arbiter, roundRobinArbiter, synchronousFifo,
                asyncFifo, cdcNiBridge
  ni/           ni{Apb,Ahb,AxiLite}{Initiator,Target}, niRouterPort
  bridge/       {apb,ahb,axi}TargetBridge and six <from>To<to>Bridge converters
tb/
  directedTb/   Verilator testbenches, one directory per bench, plus assertions/
  formal/       formal property sets (router)
autoConfiguration/
  nocGen.py     JSON -> NoC project generator
  templates/    Makefile, Yosys script and slave models for generated projects
  examples/     example JSON configurations
synthesis/
  yosys.ys      generic synthesis script used by `make synthesis`
```

See: [RTL wiki](https://github.com/tms4517/networkOnChip/wiki/RTL)

## Constraints

`nocGen.py` generates `synth/noc<ProjectName>.sdc` alongside the RTL: one
clock per clock domain, asynchronous clock groups, I/O delays for every
protocol port, and Gray-pointer max-delay constraints for every async FIFO.
Clock periods come from the optional `clockPeriods` configuration key.

See: [Constraints wiki](https://github.com/tms4517/networkOnChip/wiki/Constraints)

## Verification

The design is verified bottom-up with self-checking Verilator testbenches. Each
driver checks responses against expected values and reports a pass/fail count.

- **Unit tests:** every NI, `niRouterPort`, `asyncFifo` and `cdcNiBridge` in
  isolation.
- **Fabric tests (`nocStructure`):** random traffic, a single deterministic
  packet, and multi-source contention on the mesh, checking XY routing and
  payload integrity.
- **Integration tests:** for each protocol, two initiators and two targets on a
  4x4 mesh, with and without shared router ports (`noc<Protocol>Integration1/2`).
  The cross-protocol benches (`nocBridgeIntegration1-4`) cover the full 3x3
  initiator x peripheral matrix. `nocAsyncIntegration1` runs initiators, fabric
  and targets on three unrelated clocks.
- **Generated projects:** `nocGen.py` emits a self-checking SystemVerilog
  testbench with slave models for every configuration it generates.

**Assertions.** The AXI4-Lite benches bind `axil_checker` (adapted from
[verilaxi](https://github.com/nelsoncsc/verilaxi)) to every AXI4-Lite port and
compile with `--assert`. It checks VALID and payload stability, no X on VALID or
RDATA, and legal responses, and covers a handshake on each of the five
channels. APB and AHB handshakes are checked procedurally in the C++ drivers.

**Formal.** The `router` (five per-output arbiters with their round-robin
arbiters, and five input FIFOs) is
proven with JasperGold for every input sequence: packets, valids and downstream
readys are left unconstrained. Proven properties cover valid/ready output
behaviour, XY routing on every output, no packet loss, duplication or
corruption (via a symbolic tracked packet), per-output round-robin fairness and
forward progress at one packet per cycle per output. The property list and
results are in
[router_fv_plan.md](tb/formal/router/router_fv_plan.md).

See: [Verification wiki](https://github.com/tms4517/networkOnChip/wiki/Verification)

## Performance Testing

For the mesh performance benchmark and baseline results, see the
[Performance Testing page](https://github.com/tms4517/networkOnChip/wiki/PerformanceTesting).

## Auto-configuration

See: [Auto-Configuration wiki](https://github.com/tms4517/networkOnChip/wiki/Auto-Configuration)

This section also details an example ASIC interconnected using the NOC. See:
[example_networkOnChip_1](https://github.com/tms4517/example_networkOnChip_1)

## Contribution

To include support for any communication <protocol>, create a Pull Request that
includes:
1. A packed payload struct `ty_<PROTOCOL>_PAYLOAD` and a `PROTO_<PROTOCOL>`
   opcode in `ty_PROTOCOL`, both in `rtl/pa_noc.sv`. `PROTOCOL_WIDTH = 2` leaves
   one free opcode; a further protocol needs `PROTOCOL_WIDTH` widened.
2. `rtl/ni/ni<protocol>Initiator.sv` and `rtl/ni/ni<protocol>Target.sv`, with
   `PAYLOAD_WIDTH`, `MAX_NI_PER_ROUTER` and `NI_ID` parameters like the existing
   NIs. Add both to `rtl/noc.f`.
3. Bridges in both directions between the new protocol and every existing one in
   `rtl/bridge/`, e.g. `<protocol>ToApbBridge.sv` and `apbTo<Protocol>Bridge.sv`.
4. A `rtl/bridge/<protocol>TargetBridge.sv`, and a new opcode branch in each
   existing `*TargetBridge.sv` that routes the new protocol through its bridge.
5. Directed Verilator tests in `tb/directedTb/`: unit tests for both NIs,
   `noc<protocol>Integration1/` and a cross-protocol bridge test. Add each to
   `DIRECTED_TBS` in the root Makefile.
6. Support in `autoConfiguration/nocGen.py` (ports, NI and bridge
   instantiation) plus a `templates/tb/<protocol>SlaveModel.sv`.
7. Updates to this README and the
   [wiki](https://github.com/tms4517/networkOnChip/wiki).
8. No lint or synthesis issues (`make lint`, `make synthesis`).

TODO: As an example see the PR which adds support for Wishbone:
`supportWishbone`.
