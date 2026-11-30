# Network On Chip

This repository contains an implementation of a Network On Chip (NOC).

Initially, the intent of this repository was to gain a practical understanding
of NOC architecture and build my skills as an ASIC engineer. Over time, the
repository developed from rudimentary ideas to a deployable IP.

## Tools

| Tool | Used for | Notes |
| ---- | -------- | ----- |
| [Verilator](https://www.veripool.org/verilator/) 5.x | Lint (`-Wall`) and directed / generated testbenches | Generated testbenches use `--timing`. |
| C++ compiler with C++20 coroutines (GCC >= 10) | Building Verilator testbenches | Override with `make sim CXX=<path/to/g++>`. |
| [svlint](https://github.com/dalance/svlint) | Style lint | Rules in `.svlint.toml`. |
| [Yosys](https://github.com/YosysHQ/yosys) + [yosys-slang](https://github.com/povik/yosys-slang) | Generic synthesis | Set `YOSYS_SLANG_LIBSTDCPP` if the plugin needs a newer libstdc++. |
| Python >= 3.7 | `autoConfiguration/nocGen.py` | Standard library only. |
| GNU Make | All flows | |
| JasperGold or SymbiYosys (optional) | Formal proof of the router (`make formalRouterTb`) | Set `GRID` to prefix a job-submission command. |
| GTKWave (optional) | Viewing waveforms | |

## Features

- 2D-Mesh topology with deterministic XY routing.
- The number of routers / Mesh width is configurable.
- Routers contain a round-robin arbiter that ensures all traffic is equally
  served.
- Each router input has a FIFO whose depth is set by `FIFO_ADDRESS_WIDTH`.
- Mesh fabric is independent of Initiator & Target communication protocol.
- Mesh fabric packet width is configured to accommodate the communication
  protocol of highest complexity.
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
  Makefile with lint, simulation and synthesis targets, and a Yosys script.

## Supported communication protocols

The NOC has been designed to support any arbitrary communication protocol.

Currently, RTL has been created to support the following (32-bit address and
data, single-beat transfers):
- AMBA 4 APB (APB4): supports `PSTRB`, `PREADY` wait states and `PSLVERR`.
  `PPROT` is not supported.
- AMBA 3 AHB-Lite: supports `HSEL`, `HTRANS`, `HSIZE`, `HREADY`/`HREADYOUT`
  wait states and 1-bit `HRESP`. `HBURST`, `HPROT` and `HMASTLOCK` are not
  supported.
- AMBA 4 AXI4-Lite: supports all 5 channels with `WSTRB`, `BRESP`, `RRESP`.
  `AWPROT`/`ARPROT` are not supported.

## Contribution

To include support for any communication <protocol>, create a Pull Request that
includes:
1. `ni<protocol>Initiator.sv` and `ni<protocol>Target.sv`
2. Create bridges from existing protocols to the <protocol>. For example,
   `<protocol>ToApbBridge.sv`.
3. Create a `<protocol>TargetBridge.sv`.
4. Create a directed a test using Verilator `noc<protocol>Integration.sv`.
5. Ensure no lint or synthesis issues.

TODO: As an example:


