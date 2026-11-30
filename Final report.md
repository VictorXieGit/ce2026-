# Project Report — Cryptographic Engineering 2026

## Part A: Optimization of SHAKE256 on Arm Cortex-M4

### 1. Introduction, Choice of Topic, and AI Usage Disclosure

For Part A of the project (Classical Cryptography), I chose to optimize the **SHAKE256** extendable-output hash function (FIPS 202 standard) on the **STM32F407VG** microcontroller (Arm Cortex-M4 architecture).

The primary objective is to rewrite the core **Keccak-$f[1600]$** permutation (`KeccakF1600_StatePermute`) in Armv7E-M assembly language to maximize execution speed (reducing clock cycle count) compared to the C reference implementation, while strictly satisfying the project constraints:

* **Binary Code Size Limit:** The compiled permutation code must not exceed **4,096 bytes** (prohibiting full unrolling of all 24 rounds).
* **Constant-Time Execution:** Complete absence of secret-dependent branches or secret-dependent memory accesses to prevent timing side-channel attacks.
* **Functional Correctness:** Full validation against the official test vectors under both QEMU emulation and the physical STM32F407 hardware.

#### AI Tools Usage Statement
In accordance with the course AI policy, I disclose that I used an AI assistant during the development and coding phase of this project. Specifically, AI was used to help translate the C reference logic into initial Armv7E-M assembly macros, debug assembler syntax and register-allocation issues, and structure the bit-interleaving implementation based on the algorithms presented in the lecture slides. All AI-assisted code was thoroughly reviewed, adapted to match the course methodology, tested, and validated on both QEMU and the physical STM32F407VG target board.

---

### 2. Environment Setup and Hardware Measurement Protocol

#### 2.1 Toolchain Configuration
Development was carried out under **Ubuntu 22.04 LTS (via WSL2 on Windows)** using the `gcc-arm-none-eabi` toolchain (version 10.3.1), the `qemu-system-arm` emulator, and `stlink-tools` for flashing.

During initial compilation for the hardware target (`PLATFORM=stm32`), a linker (`ld`) compatibility issue occurred with GCC 10.3 regarding the `--no-warn-rwx-segments` flag (introduced in binutils 2.39). Removing this flag from `common/stm32f407.mk` allowed `bin/stm32f407.bin` to build cleanly without errors.

#### 2.2 Flashing and Cycle Measurement on STM32F407VG
Because QEMU emulation only verifies functional correctness and memory footprint (cycle counts are not representative of real hardware), the following protocol was used to measure actual hardware performance:

1. **USB Passthrough under WSL2:** Used `usbipd-win` from Windows PowerShell to attach both the **ST-LINK/V2** debug interface and the **USB-TTL** serial adapter to the Ubuntu environment.
2. **Firmware Flashing:** Programmed the microcontroller flash memory at address `0x8000000` using `make flash-stm32 PLATFORM=stm32`.
3. **External UART Wiring:** Because the ST-LINK UART pins on the **STM32F407G-DISC1** board are not routed directly to the microcontroller, an external USB-TTL converter was connected to **USART2**:
   * **GND** $\rightarrow$ **GND** (common ground)
   * **RXD** (white wire) $\rightarrow$ **PA2** (board TX)
   * **TXD** (green wire) $\rightarrow$ **PA3** (board RX)
   * *(The 5V power wire was left disconnected since the board is already powered via Mini-USB).*
4. **Log Acquisition:** Opened a serial terminal via `picocom` at **115,200 baud** (`/dev/ttyUSB0`) and triggered a hardware reset (pressing the *RESET* button) to read the hardware DWT cycle counters.

---

### 3. Reference Results (Baseline C)

Before writing any assembly code, the C reference implementation was benchmarked on the STM32F407VG board. All FIPS 202 test vectors passed (`✓ SHAKE256 test vector PASSED`).

| Measured Metric | C Implementation (Baseline) | Constraint / Goal |
| :--- | :---: | :---: |
| **Cycles `SHAKE256` (full)** | **304,294 cycles** | Minimize |
| **Cycles `KeccakF1600_StatePermute`** | **19,730 cycles** | Minimize (~822 cycles/round in C) |
| **Stack Usage (`SHAKE256`)** | **900 bytes** | Informational |
| **Stack Usage (`KeccakF1600`)** | **292 bytes** | Informational |
| **Code Size (`shake256.c.o`)** | **5,316 bytes** | ASM permutation **< 4,096 bytes** |

#### Bottleneck Analysis
At **19,730 cycles** per permutation (roughly **822 cycles per round** across 24 rounds), `KeccakF1600_StatePermute` is the dominant bottleneck of SHAKE256. This high cost stems from the 32-bit architecture of the Cortex-M4: each 64-bit lane of the Keccak state requires two 32-bit registers, forcing the C compiler to emit numerous shift-and-mask instructions to emulate 64-bit rotations in the $\rho$ step as well as frequent stack spills due to the limited number of general-purpose registers (`r0`–`r12`).

---

### 4. Optimization Plan

1. **Assembly Integration:** Create the assembly source file (`KeccakF1600_StatePermute.S`) and integrate it into the build system.
2. **Functional Assembly Port (Baseline ASM — Translation from C):** Directly translate the 24-round C permutation into Armv7E-M assembly (managing 64-bit lanes across pairs of 32-bit registers) and verify functional correctness against the test vectors.
3. **Optimized Implementation (Bit-Interleaving & Class Techniques):** Apply the 32-bit optimization techniques covered in the lectures—specifically **bit-interleaving** (separating even and odd bits to turn 64-bit rotations into 1-cycle 32-bit `ROR` instructions via the Arm barrel shifter), **3-phase plane-per-plane processing**, and the native **`BIC`** instruction for the $\chi$ step.
4. **Validation & Final Evaluation:** Verify all constraints (< 4,096 bytes code size, constant-time execution) on the STM32F407VG board and compare our cycle count against the C baseline and state-of-the-art implementations.

---

### 5. Baseline Assembly Implementation (Direct Translation from C)

#### 5.1 Architecture and Implementation Choices
The first assembly implementation (`KeccakF1600_StatePermute.S`) is a direct, structured translation of the C reference's 2-round unrolled loop into the **Armv7E-M** instruction set:
* **64-bit Lane Management on a 32-bit Architecture:** Each 64-bit state lane (`uint64_t`) is handled using a pair of 32-bit registers `(lo, hi)` loaded and stored with double-word memory instructions (`LDRD` and `STRD`).
* **Ping-Pong Stack Buffers:** Two 200-byte state buffers (`A` and `E`) are allocated on the stack to alternate reads and writes over 12 iterations of 2 rounds (24 rounds total), while keeping the 5 column parities `BCa..BCu` in registers `r2` through `r11`.
* **Hardware `BIC` in the $\chi$ Step:** Uses Arm's single-cycle `BIC` (*Bit Clear*, computing `Rn & ~Rm`) to combine bitwise inversion and logical AND without needing lane complementing.
* **Constraint Compliance:** The routine runs strictly in **constant time** (no data-dependent branches or memory offsets) and stays below the **4,096-byte** limit by encapsulating repeated round logic into assembly macros.

#### 5.2 Measured Results on STM32F407VG (Baseline C vs. Baseline ASM)

After validating functionality on both QEMU and the physical board (`✓ SHAKE256 test vector PASSED`), the following metrics were recorded:

| Measured Metric | Baseline C | Baseline ASM (C Translation) | Improvement / Change |
| :--- | :---: | :---: | :---: |
| **Cycles `SHAKE256` (full)** | 304,294 | **285,399** | **-18,895 cycles (-6.2%)** |
| **Cycles `KeccakF1600_StatePermute`** | 19,730 | **18,466** | **-1,264 cycles (-6.4%)** |
| **Binary Code Size (`KeccakF1600`)** | 5,316 bytes (`shake256.c.o`) | **3,776 bytes** (`KeccakF1600_StatePermute.S.o`) | **Compliant (< 4,096 bytes)** |
| **Stack Usage (`KeccakF1600`)** | 292 bytes | **492 bytes** | +200 bytes (ping-pong buffer) |
| **Stack Usage (`SHAKE256`)** | 900 bytes | **1,100 bytes** | +200 bytes |

#### 5.3 Analysis and Limitations of the Direct C Translation
This initial assembly port reduces `KeccakF1600_StatePermute` execution time by **1,264 cycles (-6.4%)** while cleanly integrating into the build system under the 4,096-byte limit (**3,776 bytes**).

However, the speedup remains bounded by the standard `(lo, hi)` 64-bit word layout: every circular bit rotation in the $\rho$ step still requires **5 cross-register shift and mask instructions** (`LSL`, `LSR`, `ORR`) between the upper and lower 32-bit halves.

---

### 6. Optimized Implementation (Bit-Interleaving & Course Techniques)

To overcome the 64-bit rotation bottleneck on Cortex-M4, I redesigned the permutation by applying the specific 32-bit optimization techniques covered in the course lectures:

#### 6.1 Techniques Applied from Class
1. **Bit-Interleaving Representation (Lecture Slides 37–40):**
   * At the start of `KeccakF1600_StatePermute`, each 64-bit lane is split into two 32-bit words containing all **even-indexed bits** ($b_0, b_2, \dots, b_{62}$) and all **odd-indexed bits** ($b_1, b_3, \dots, b_{63}$).
   * To perform this conversion cleanly and efficiently, I implemented Henry S. Warren's *Hacker's Delight* bit-swap algorithm shown on Slide 40 using the masks `0x22222222`, `0x0C0C0C0C`, `0x00F000F0`, and `0x0000FF00`, and reversed the process at the end of the 24 rounds.
2. **Single-Cycle Rotations via the Arm Barrel Shifter (Lecture Slides 38–39 & 48):**
   * In bit-interleaved form, any 64-bit rotation splits into two independent 32-bit rotations (`ROR` instructions executed in 1 cycle).
   * In the $\theta$ step, computing $D[x] = C[x-1] \oplus \text{ROL}(C[x+1], 1)$ fuses the 1-bit rotation directly into the `EOR` instruction (`eor r0, r10, r5, ror #31`), leveraging the Cortex-M4 barrel shifter as highlighted in class.
3. **3-Phase Plane-per-Plane Structure & Native `BIC` (Lecture Slides 43 & 48):**
   * Each round is structured into the three explicit phases from Slide 43 (`PHASE1_THETA_PARITY`, `PHASE2_THETA_DIFF`, and `PHASE3_PLANE`).
   * Instead of the lane-complementing transform (used on architectures without a combined AND-NOT instruction), the $\chi$ step uses Arm's native `BIC` instruction directly on the interleaved words.

#### 6.2 Measured Results (Optimized Implementation)
* **Cycles `KeccakF1600_StatePermute`:** **17,659 cycles** (-2,071 cycles / **-10.5%** compared to the C baseline).
* **Cycles `SHAKE256`:** **273,294 cycles** (-31,000 cycles / **-10.2%** compared to the C baseline).
* **Binary Code Size (`Keccakv2.S.o`):** **3,536 bytes** (240 bytes smaller than the initial assembly port, and **560 bytes below** the 4,096-byte limits).
* **Stack Usage:** **492 bytes** for `KeccakF1600` (**1,100 bytes** for `SHAKE256`).

---

### 7. Summary and Conclusion (Part A)

#### 7.1 Performance Comparison on STM32F407VG

| Version | `KeccakF1600` (Cycles) | `SHAKE256` (Cycles) | Stack (`KeccakF1600`) | Code Size | Speedup (`KeccakF1600`) |
| :--- | :---: | :---: | :---: | :---: | :---: |
| **Baseline C** | 19,730 | 304,294 | 292 bytes | 5,316 bytes (`shake256.c.o`) | Reference |
| **Baseline ASM (C Translation)** | 18,466 | 285,399 | 492 bytes | 3,776 bytes | -6.4% |
| **Optimized ASM (Bit-Interleaving)** | **17,659** | **273,294** | 492 bytes | **3,536 bytes** | **-10.5%** |

#### 7.2 Comparison with the State of the Art and Constraint Verification
* **Comparison with the State of the Art (XKCP / *pqm4*):** Highly optimized Cortex-M4 implementations such as XKCP (~12,969 cycles) and recent automated instruction-scheduled / lazy-rotation implementations (Adomnicăi, 2023: ~9,242 cycles) achieve lower cycle counts than our **17,659 cycles**. This remaining gap of roughly 4,700 cycles relative to XKCP comes primarily from two factors:
  1. Our `KeccakF1600_StatePermute` performs the bit-interleaving and de-interleaving conversions on every call in order to preserve the standard `uint64_t *state` interface expected by `shake256.c`, whereas state-of-the-art libraries keep the state bit-interleaved across the entire absorb and squeeze phases.
  2. Top-performing implementations rely on exhaustive register-allocation and instruction-scheduling tools (such as *SLOTHY*) as well as lazy rotations to eliminate pipeline stalls between memory loads and ALU operations.
* **Requirement Compliance:** Our final optimized assembly implementation passes all FIPS 202 test vectors on both QEMU and the physical **STM32F407VG** board, stays well within the **4,096-byte** code size limit (**3,536 bytes**), achieves a **10.5% cycle reduction** over the C reference, and guarantees **constant-time execution**.