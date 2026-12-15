# Project Report — Cryptographic Engineering 2026

This report combines **Part A** (SHAKE256 / Keccak-f[1600], Sections 1–8), **Part B** (ML-KEM-768, Sections 9–15) and **Part C** (Section 16), which lists the research papers that were the starting point of the optimizations, with pseudocode for every trick used in Parts A and B.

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
4. **Log Acquisition:** Opened a serial terminal via `picocom` at **115,200 baud** (`/dev/ttyUSB0`) and triggered a hardware reset (pressing the *RESET* button) to read the cycle counts (`hal_get_time()`, based on the SysTick counter at the core clock).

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
4. **Version 3 (Lazy Rotation & Early Parity):** On top of Version 2, remove the explicit $\rho$ rotations with **lazy rotation** [BK22, HAZ+24] and the separate $\theta$ parity pass with **early parity** [BDPVV12 §2.4.1] (Section 7).
5. **Validation & Final Evaluation:** Verify all constraints (< 4,096 bytes code size, constant-time execution) on the STM32F407VG board and compare our cycle count against the C baseline and state-of-the-art implementations.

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

### 7. Version 3: Lazy Rotation and Early Theta Parity

Version 2 still spends most of its time on two things that the literature (Section 16) showed how to remove: the explicit $\rho$ rotations (about 64 rotate or move instructions per round) and the separate $\theta$ parity pass that reloads all 25 lanes at the start of every round. Version 3 keeps **every technique of Version 2** (bit-interleaving, barrel-shifter `EOR`, `BIC` for $\chi$, plane-per-plane processing, ping-pong buffers, two rounds per loop iteration) and adds the following on top.

* **File / function:** `shake256/KeccakF1600_StatePermute_LazyRot.S`, function `KeccakF1600_StatePermute_LazyRot`. Version 2 (`KeccakF1600_StatePermute.S`) is unchanged.
* **Build switch:** `make PLATFORM=...` links Version 3 (it defines `KECCAK_LAZYROT`, which maps `KeccakF1600_StatePermute` to the new function in `shake256.h`, so `test.c` is unchanged). `make clean && make KECCAK=v2 PLATFORM=...` links Version 2.
* **Generator:** the assembly is produced by `shake256/tools/gen_keccak_lazy.py`, because the rotation bookkeeping of lazy rotation is done at build time and is error-prone by hand.

#### 7.1 Lazy rotation (Becker & Kannwischer 2022; Huang, Adomnicăi et al. 2024)
Every 32-bit word in the state buffer now carries a **pending rotation** $o$ known at assembly time: the real value of the word $W$ is $\text{ROR}(W, o)$. Instead of rotating, the code folds the pending rotation into the **shifted second operand** of the next instruction that reads the word, which is free on the Cortex-M4 barrel shifter:

* **$\theta$ + $\rho$:** $B = \text{ROT}(A \oplus D, r)$ is computed with **one** `EOR`, either `eor T, V, D, ror #(-o)` (pending rotation $o + r$) or `eor T, D, V, ror #o` (pending rotation $r$). The rotation $r$ itself is never executed; it only changes the bookkeeping. Odd rotations, which swap the even and odd words, become a simple renaming of registers (no `MOV`).
* **$\chi$:** $E_x = B_x \oplus (\lnot B_{x+1} \wedge B_{x+2})$ with three operands that each carry a different pending rotation is done with **two** instructions, `bic e, T[x+2], T[x+1], ror #(s1-s2)` then `eor e, e, T[x], ror #(s0-s2)`, exactly like Version 2. The result carries the rotation $s_{x+2}$ (or $s_x$ with the operands swapped).
* **$\iota$:** the round-constant table is pre-rotated by the pending rotation of lane $(0,0)$, so iota is still one `EOR`.
* **Periodicity:** the code is a loop over 2 rounds, so the pending rotations at the end of the second round must be the same as at the start of the first (zero). The second round therefore normalises the words whose rotation is not zero with one explicit `ROR`. The generator searches the choices left in round 1 (which `EOR` form, which $\chi$ form) so that round 2 needs as few of them as possible: **37 explicit `ROR` per 2 rounds**, compared with about 128 rotate/move instructions in Version 2.

#### 7.2 Early parity for $\theta$ (Keccak implementation overview, Sec. 2.4.1)
In Version 2, each round starts by loading the 25 lanes again (25 `LDRD`) only to compute the 5 column parities $C[x]$. In Version 3 the parities of round $i+1$ are **accumulated while $\chi$ of round $i$ produces its outputs**: each output word is XORed into its column parity right after it is computed (`eor C[x], C[x], e, ror #o`, where the pending rotation is applied by the barrel shifter for free). The parities of the very first round are computed once before the loop. The 25-lane parity pass is gone.

#### 7.3 Changes needed to make it fit in registers
* **Half-wise processing.** In bit-interleaved form the even and odd words of a lane are independent in $\theta$-XOR, $\chi$ and $\iota$ (a rotation only decides *which* half is read). Each plane is therefore processed in two passes (first all even output words, then all odd ones). One pass needs only 5 parity registers, 5 $B$ registers and 4 temporaries, which fits in `r0`–`r12` + `lr`. The even parities are parked on the stack between the two passes, and $D[x]$ is computed at the end of the round for the next one.
* **Grouped memory accesses** (the "memory access pipelining" of Huang, Adomnicăi et al.). On the Cortex-M4, consecutive single `LDR`/`STR` pipeline (about 1 cycle each), while an `LDRD` costs 3 cycles and isolated loads 2. All loads of a plane (5 state words + 4 $D$ words) and all 5 stores are grouped, so the stores of one plane and the loads of the next form one long pipelined run.
* **Plane 0 initialises the parities** directly (the $\chi$ output is written into the parity register), which removes the `MOV` that would otherwise be needed.
* **`PKHBT`/`PKHTB` in (de)interleaving.** The last packing step of the Hacker's Delight conversion (`UXTH`, `ORR`, `LSR`, `LSR`, `ORR`) is replaced by the two DSP pack instructions, saving 3 instructions per lane in each direction.

#### 7.4 Verification (QEMU and STM32F407)
* `make run-qemu PLATFORM=qemu` with the unmodified `test.c`: `✓ SHAKE256 test vector PASSED`, `*** ALL GOOD ***`, also with `CFLAGS=-Werror`. Version 2 still passes with `KECCAK=v2`.
* Extra check during development (not committed): the new permutation and the C reference permutation were run on 200 states (all-zero state plus 199 pseudo-random states): **0 mismatches**.
* **STM32F407VG board** (same protocol as Section 2.2, `make flash-stm32 PLATFORM=stm32`, GCC 10.3.1): `✓ SHAKE256 test vector PASSED` and `*** ALL GOOD ***` in all 3 runs of Version 3 (Version 2 was run twice in the same session for comparison).
* **Constant time:** the only branches are the fixed loop ends, and all addresses are fixed offsets from `sp` (no data-dependent address or branch).

#### 7.5 Results

| Metric | Version 2 | Version 3 (lazy rotation + early parity) |
| :--- | :---: | :---: |
| **Cycles `KeccakF1600_StatePermute` (STM32F407)** | 17,659 | **14,915** (-15.5%) |
| **Cycles `SHAKE256` (STM32F407)** | 273,294 | **232,167** (-15.0%) |
| Code size (`.S.o`, incl. round constants) | 3,536 bytes | **3,368 bytes** (< 4,096) |
| Stack (`KeccakF1600`, `test.c` on QEMU) | 492 bytes | 508 bytes |
| Stack (`SHAKE256`, `test.c` on QEMU) | 1,108 bytes | 1,124 bytes |
| Stack (`KeccakF1600`, STM32F407) | 492 bytes | 508 bytes |
| Stack (`SHAKE256`, STM32F407) | 1,100 bytes | 1,116 bytes |
| Executed instructions, `KeccakF1600` (QEMU, `tools/icount.sh`) | 11,075 | 11,487 |
| Executed instructions, `SHAKE256` (QEMU) | 171,433 | 177,613 |
| Explicit rotate/move instructions per permutation (trace) | 1,542 | 446 |
| `LDRD` / `STRD` per permutation | 1,874 / 770 | 75 / 175 (only in setup and $D$) |
| Single `LDR` / `STR` per permutation | 61 / – | 2,629 / 1,346 (grouped, pipelined) |

*Reading the table:* Version 3 executes slightly **more** instructions than Version 2, because the 64-bit `LDRD`/`STRD` are replaced by pairs of single `LDR`/`STR`, and because the 50 parity `EOR` per round are still needed (they are just moved into $\chi$). The gain is in **cycles**, not in instruction count: about 1,100 rotate/move instructions disappear, the 25-lane parity reload disappears, and most memory accesses now pipeline at about 1 cycle each instead of 3 cycles per `LDRD`. The measurement on the STM32F407 confirms this: 14,915 cycles instead of 17,659 (-2,744 cycles / **-15.5%**), although about 400 more instructions are executed. `test.c` was run 3 times for Version 3 and 2 times for Version 2 on the same board; the cycle counts were identical in every run, and the SHAKE256 test vector passed each time.

---

### 8. Summary and Conclusion (Part A)

#### 8.1 Performance Comparison on STM32F407VG

| Version | `KeccakF1600` (Cycles) | `SHAKE256` (Cycles) | Stack (`KeccakF1600`) | Code Size | Speedup (`KeccakF1600`) |
| :--- | :---: | :---: | :---: | :---: | :---: |
| **Baseline C** | 19,730 | 304,294 | 292 bytes | 5,316 bytes (`shake256.c.o`) | Reference |
| **Baseline ASM (C Translation)** | 18,466 | 285,399 | 492 bytes | 3,776 bytes | -6.4% |
| Optimized ASM v2 (Bit-Interleaving) | 17,659 | 273,294 | 492 bytes | 3,536 bytes | -10.5% |
| **ASM v3 (v2 + Lazy Rotation + Early Parity)** | **14,915** | **232,167** | 508 bytes | **3,368 bytes** | **-24.4%** |

#### 8.2 Comparison with the State of the Art and Constraint Verification
* **Comparison with the State of the Art (XKCP / *pqm4*):** Highly optimized Cortex-M4 implementations reach 11,749 cycles (XKCP, as measured in [HAZ+24]) and 9,242 cycles ([HAZ+24], lazy rotation and memory access pipelining). Version 3 applies the same two ideas on top of our Version 2, which reduces the cost of explicit rotations, the parity pass and non-pipelined `LDRD`. At 14,915 cycles it closes about 46% of the gap between Version 2 and XKCP, and about 33% of the gap to [HAZ+24]; it still takes 1.27× the cycles of XKCP and 1.61× those of [HAZ+24]. The remaining difference comes mainly from:
  1. Our `KeccakF1600_StatePermute` performs the bit-interleaving and de-interleaving conversions on every call (roughly 1,900 executed instructions) in order to preserve the standard `uint64_t *state` interface expected by `shake256.c` and `test.c`, whereas state-of-the-art libraries keep the state bit-interleaved across the entire absorb and squeeze phases (trick T7, used in Part B).
  2. 37 explicit rotations per two rounds remain, because our loop body covers two rounds to stay below 4,096 bytes; [HAZ+24] unroll more rounds to make the lazy rotations periodic, and tune the instruction scheduling further.
* **Requirement Compliance:** Version 2 passes all FIPS 202 test vectors on both QEMU and the physical **STM32F407VG** board, stays within the **4,096-byte** limit (**3,536 bytes**), achieves a **10.5% cycle reduction** over the C reference, and is **constant time**. Version 3 passes the test vector on both QEMU and the board, is **3,368 bytes** and constant time, and achieves a **24.4% cycle reduction** over the C reference (**15.5%** over Version 2); SHAKE256 drops to **232,167 cycles** (−23.7% vs. C).

---

## Part B: Optimization of ML-KEM-768 on Arm Cortex-M4

### 9. Introduction and Choice of Topic

For Part B (Post-Quantum Cryptography), I chose **ML-KEM-768** (FIPS 203, formerly Kyber768), starting from the reference C implementation provided in `ml-kem/`. The course requirements for ML-KEM are:

* **NTT in assembly**, with a code size limit of **1,024 bytes** (twiddle factors excluded). The NTT is graded on **code size first**, then speed.
* **At least two other polynomial functions in assembly**, each **faster** than the C reference.
* Constant-time code, all tests passing on QEMU and on the STM32F407 board, and `test.c` left unmodified.
* A fast Keccak from the literature may be used (no code size constraint).

The AI usage statement from Part A also applies here: an AI assistant was used to help write and debug the assembly, the benchmark tooling and this report. All code was reviewed, tested against the C reference and against the official test vectors.

### 10. Profiling and Optimization Plan

An earlier profiling run of the reference implementation gave the following approximate breakdown of the run time:

| Component | Share of ML-KEM-768 run time (reference C) |
| :--- | :---: |
| Keccak (SHAKE128 / SHAKE256 / SHA3) | ~54% |
| NTT + inverse NTT | ~12% |
| Modular reductions (Barrett / Montgomery) | ~12% |
| Base multiplication in the NTT domain | ~7% |

The plan for this first version follows this profile:

1. **Keccak:** replace the C permutation by a state-of-the-art Cortex-M4 assembly implementation (Section 11).
2. **NTT:** write the smallest possible looped NTT in assembly (Section 12).
3. **Other polynomial functions:** inverse NTT, base multiplication, Barrett reduction, conversion to Montgomery form, addition and subtraction (Section 13).
4. **Measure** every function against the C reference and the whole KEM against the professor's baseline (Section 14).

**File organisation.** All work stays in `ml-kem/`. The original C files that were changed are kept verbatim in `ml-kem/ref/` (`ntt.c`, `poly.c`, `reduce.c`, `fips202.c`). In the main code, the C functions (`ntt`, `invntt`, `poly_basemul_montgomery`, `poly_reduce`, `poly_tomont`, `poly_add`, `poly_sub`) became thin wrappers that call the assembly, so the rest of the KEM code is unchanged.

| File | Content |
| :--- | :--- |
| `keccakf1600.S`, `keccakf1600.h` | Keccak-f[1600] from pqm4 (Section 11) |
| `ntt_asm.S` | Forward NTT (only this function, so its object size is the NTT size) |
| `invntt_asm.S` | Inverse NTT |
| `poly_asm.S` | `poly_basemul_asm`, `poly_reduce_asm`, `poly_tomont_asm`, `poly_add_asm`, `poly_sub_asm` |
| `macros.i` | Shared Montgomery and Barrett macros |
| `bench.c`, `bench_ref.c` | Separate benchmark firmware: C reference vs assembly |
| `tools/icount.sh`, `tools/bench-qemu.sh` | Instruction counting in QEMU |

### 11. Keccak: State-of-the-Art Implementation from pqm4

Keccak takes more than half of the run time, so it gives the largest gain. As allowed by the project description, I use a published implementation instead of my Part A code:

* **Source:** `common/keccakf1600.S` from **pqm4** (https://github.com/mupq/pqm4, commit `0dd10ee`), with the glue header `keccakf1600.h` from **mupq** (https://github.com/mupq/mupq).
* **Authors:** the Keccak team (G. Bertoni, J. Daemen, M. Peeters, G. Van Assche, R. Van Keer) through the **XKCP** package, with additional optimizations by **A. Adomnicăi**. Released under **CC0** (public domain).
* **Why this one:** it is the Keccak used by every ML-KEM implementation in pqm4 (the reference benchmark suite for Cortex-M4), it targets exactly ARMv7-M, and it is a drop-in replacement for our hash layer.

This implementation keeps the state in **bit-interleaved** form permanently (the technique I used inside my Part A permutation, but without converting back after every call). The conversion is only done when bytes enter or leave the state, in `KeccakF1600_StateXORBytes` and `KeccakF1600_StateExtractBytes`. I therefore rewrote the internal functions of `fips202.c` (`keccak_absorb`, `keccak_finalize`, `keccak_squeeze`, `keccak_absorb_once`, `keccak_squeezeblocks`, `sha3_256`, `sha3_512`) to access the state only through these two functions. The public `fips202.h` API is unchanged.

Correctness was checked by comparing SHA3-512 and SHAKE128 outputs with the original C `fips202.c` for message lengths 0 to 195 bytes (in `bench.c`), in addition to the KEM test vectors.

### 12. NTT in Assembly (`ntt_asm.S`)

#### 12.1 Design for Minimal Code Size
The NTT is graded mainly on code size, so this first version is written to be as small as possible:

* **One loop nest, nothing unrolled:** layer loop (7 layers, `len` = 128 … 2), group loop (one twiddle per group), butterfly loop.
* **Two butterflies per iteration with packed halfwords:** since `len ≥ 2`, the coefficients `r[j]` and `r[j+1]` always use the same twiddle. One `LDR` loads `(a1 | a0)`, one `LDR` loads `(b1 | b0)`, and the two results are written back with one `STR` each.
* **2-instruction Montgomery multiplication** with the DSP instructions:
  `SMULBT t, a, qq` then `SMLABB a, qq, t, a`, where `qq` holds `q = 3329` in its bottom half and `-q⁻¹ mod 2¹⁶ = 3327` in its top half. The reduced value ends up in the top half of `a`.
* **SIMD additions:** `PKHTB` packs the two products `(t1 | t0)`, then `SADD16` and `SSUB16` compute `a ± t` for both coefficients at once.
* **Pointer-based loop counters:** the loop ends are compared against pointers (`cmp r3, r5`), so no separate counter registers are needed.
* **Twiddles:** the existing `zetas[128]` table of `ntt.c` is reused (not counted in the code size).

No reduction is done between layers (same as the C code): each layer adds less than `q` to the coefficient bound, so after 7 layers `|c| < 8q < 2¹⁵`. The final Barrett reduction is done by `poly_reduce` inside `poly_ntt`, as in the reference.

#### 12.2 Result

| | C reference (`-O3`) | Assembly |
| :--- | :---: | :---: |
| **Code size of `ntt`** | 196 bytes | **108 bytes** (incl. 4-byte literal pool) |
| **Limit** | — | 1,024 bytes (10.5% used) |

### 13. Other Polynomial Functions in Assembly

All functions use the packed representation (two coefficients per 32-bit word) and the Cortex-M4 DSP instructions.

* **Inverse NTT (`invntt_asm.S`, 196 bytes):** Gentleman–Sande butterflies with two butterflies per iteration. The sum is Barrett-reduced, the difference is multiplied by the twiddle with Montgomery. Register-pressure trick: the twiddle (top half) and the Barrett constant `v = 20159` (bottom half) share one register, built with one `PKHBT` per group, so the rounding constant `2²⁵` can stay in a register. A last loop multiplies by `f = 1441` (mont²/128), as in the C code.
* **Base multiplication (`poly_basemul_asm`, 152 bytes):** for each pair, `r0 = a1·b1·ζ + a0·b0` and `r1 = a0·b1 + a1·b0`. The C code uses 5 Montgomery reductions per pair. The assembly uses **3**: `r1` is a single `SMUADX` (dual multiply with exchanged halves) followed by one reduction, and `a0·b0` is accumulated with `SMLABB` into `(a1b1)·ζ` before reducing (**lazy reduction**).
* **Barrett reduction (`poly_reduce_asm`, 98 bytes):** packed Barrett with the same constant and rounding as the C code, so the result is **bit-exact** (important because the result is serialized). Verified on all 65,536 possible `int16` inputs.
* **To Montgomery form (`poly_tomont_asm`, 58 bytes):** multiplication by `2³² mod q = 1353` and Montgomery reduction, two coefficients per word.
* **Addition / subtraction (`poly_add_asm`, `poly_sub_asm`, 40 bytes each):** `LDM`/`STM` move 4 words (8 coefficients) per instruction and `SADD16`/`SSUB16` process two coefficients per instruction. Bit-exact with the C code (same 16-bit wrap-around).

**Constant time.** None of the assembly functions has a data-dependent branch or memory address: all loop bounds depend only on the fixed polynomial size, all twiddle accesses are sequential, and the DSP multiply instructions have a fixed latency on the Cortex-M4.

**Alignment.** Because the assembly reads two coefficients per word and `LDM`/`STM` need word-aligned addresses, the `poly` type was declared with `__attribute__((aligned(4)))` in `poly.h`.

### 14. Measurement Method and Results (QEMU)

#### 14.1 How speed is measured in QEMU
QEMU does not model the Cortex-M4 pipeline, so `hal_get_time()` does not return meaningful cycle counts there. To compare versions before testing on the board, I count **executed instructions**:

* QEMU is run with `-accel tcg,one-insn-per-tb=on -d exec,nochain`, which logs one line per executed instruction.
* `tools/icount.c` reads that log and counts the instructions executed between two consecutive calls to `hal_get_time()`. Both `test.c` and `bench.c` call `hal_get_time()` right before and right after each benchmarked function, so no test code had to be changed.
* `bench.c` is a **separate firmware** (`make bench PLATFORM=qemu|stm32`) that first checks every assembly function against the original C (compiled from `ref/` under a `baseline_` prefix in `bench_ref.c`) on random inputs, then times the C and assembly versions one after the other.

Instruction counts are a good first indicator but are **not cycles**: on the Cortex-M4, loads, stores and branches take more than one cycle, while the DSP multiplies take one. The real cycle counts were then measured on the STM32F407 board with the same source code (Section 15).

#### 14.2 Test 1: Functional tests
* `make run-qemu PLATFORM=qemu` (unmodified `test.c`): all three test vectors and the functional KEM test pass, `*** ALL GOOD ***`.
* `make run-bench-qemu PLATFORM=qemu`: all assembly functions match the C reference (`[OK]` for each), `*** BENCH ALL GOOD ***`.
* The firmware also builds without warnings with `CFLAGS=-Werror` for both `PLATFORM=qemu` and `PLATFORM=stm32` (GCC 13.2 for the QEMU measurements in this section).

#### 14.3 Test 2: Per-function comparison (executed instructions, QEMU)

| Function | C reference | Assembly | Speedup |
| :--- | :---: | :---: | :---: |
| `ntt` | 17,871 | **7,392** | **2.42×** |
| `invntt` | 26,221 | **12,524** | **2.09×** |
| `poly_basemul_montgomery` | 6,409 | **2,058** | **3.11×** |
| `poly_reduce` | 2,568 | **1,416** | **1.81×** |
| `poly_tomont` | 3,334 | **1,416** | **2.35×** |
| `poly_add` | 1,546 | **295** | **5.24×** |
| `poly_sub` | 1,546 | **295** | **5.24×** |
| `KeccakF1600_StatePermute` (C vs pqm4) | 15,628 | **9,164** | **1.71×** |

Every assembly function is faster than its C reference.

#### 14.4 Test 2: Whole KEM against the professor's baseline (executed instructions, QEMU)

Measured with the unmodified `test.c` benchmarks, baseline = original `ml-kem/` code from the repository:

| Operation | Baseline C | Version 1 (asm) | Speedup |
| :--- | :---: | :---: | :---: |
| `poly_ntt` (NTT + reduce) | 26,020 | **8,833** | **2.95×** |
| Key generation | 1,070,621 | **581,741** | **1.84×** (−45.7%) |
| Encapsulation | 1,201,337 | **633,252** | **1.90×** (−47.3%) |
| Decapsulation | 1,391,649 | **696,089** | **2.00×** (−50.0%) |

| Stack usage (`test.c`) | Baseline C | Version 1 |
| :--- | :---: | :---: |
| Key generation | 10,464 bytes | 10,256 bytes |
| Encapsulation | 13,600 bytes | 13,392 bytes |
| Decapsulation | 14,664 bytes | 14,456 bytes |

#### 14.5 Code size summary

| Object | Size |
| :--- | :---: |
| `ntt_asm.S.o` (NTT) | **108 bytes** |
| `invntt_asm.S.o` | 196 bytes |
| `poly_asm.S.o` (5 functions) | 392 bytes |
| `keccakf1600.S.o` (pqm4) | 8,096 bytes |

### 15. Board Results and Comparison with the State of the Art

#### 15.1 Measurement protocol
Same protocol as Part A: the STM32F407G-DISC1 board was flashed with `make flash-stm32 PLATFORM=stm32` (unmodified `test.c`) and `make flash-bench-stm32 PLATFORM=stm32` (our `bench.c`), and the output was read on USART2 (`/dev/ttyUSB0`, 115,200 baud). The cycle counts come from `hal_get_time()` (SysTick at the 24 MHz benchmark clock, no flash wait states). The baseline is the original repository code (commit `f8a81e7`), built and measured on the same board with the same toolchain (GCC 10.3.1). All runs ended with `*** ALL GOOD ***` and `*** BENCH ALL GOOD ***` (all `[OK]`).

**Note on run-to-run differences.** The numbers below were taken after restarting the board with `st-flash reset` (ST-LINK debugger still attached). A later run of the same binary restarted with the board's RESET button gave the same `poly_ntt` count (11,011) but key generation, encapsulation and decapsulation each exactly 21,483 cycles lower (635,002 / 695,000 / 778,339). The tables keep the first, slightly higher (more conservative) numbers; both versions should be compared under the same reset conditions.

#### 15.2 Whole KEM on the STM32F407 (cycles, `test.c`)

| Operation | Baseline C | Version 1 (asm) | Speedup |
| :--- | :---: | :---: | :---: |
| `poly_ntt` (NTT + reduce) | 31,909 | **11,011** | **2.90×** (−65.5%) |
| Key generation | 1,312,021 | **656,485** | **2.00×** (−50.0%) |
| Encapsulation | 1,478,597 | **716,483** | **2.06×** (−51.5%) |
| Decapsulation | 1,723,701 | **799,822** | **2.16×** (−53.6%) |

| Stack usage | Baseline C | Version 1 |
| :--- | :---: | :---: |
| Key generation | 10,468 bytes | 10,256 bytes |
| Encapsulation | 13,604 bytes | 13,392 bytes |
| Decapsulation | 14,668 bytes | 14,456 bytes |

#### 15.3 Per-function comparison on the STM32F407 (cycles, `bench.c`)
The measured `hal_get_time()` overhead (44 cycles, empty benchmark) is subtracted.

| Function | C reference | Assembly | Speedup |
| :--- | :---: | :---: | :---: |
| `ntt` | 21,508 | **9,335** | **2.30×** |
| `invntt` | 31,748 | **14,715** | **2.16×** |
| `poly_basemul_montgomery` | 7,768 | **2,592** | **3.00×** |
| `poly_reduce` | 3,089 | **1,623** | **1.90×** |
| `poly_tomont` | 4,360 | **1,683** | **2.59×** |
| `poly_add` | 2,089 | **763** | **2.74×** |
| `poly_sub` | 2,088 | **763** | **2.74×** |
| `KeccakF1600_StatePermute` (C vs pqm4) | 18,424 | **9,394** | **1.96×** |

Every assembly function is faster than the C reference on the real hardware, which satisfies the course requirement. For most functions the cycle speedups are close to the instruction-count speedups measured in QEMU (Section 14), so instruction counting was a reasonable proxy during development. The exception is `poly_add`/`poly_sub` (5.24× in instructions, 2.74× in cycles): one `LDM`/`STM` counts as a single instruction but costs 1 + n cycles, so instruction counts overestimate the gain of memory-bound code. The NTT also gains slightly less in cycles than in instructions (2.30× vs 2.42×) because its loop is dominated by loads/stores and branches.

#### 15.4 Comparison with the State of the Art (pqm4)

pqm4 reports for ML-KEM-768 (Cortex-M4, Nucleo-L4R5ZI board, cycles):

| Implementation | Key generation | Encapsulation | Decapsulation |
| :--- | :---: | :---: | :---: |
| Course baseline (our board) | 1,312,021 | 1,478,597 | 1,723,701 |
| pqm4 `clean` (C + asm Keccak) | 988,722 | 1,138,225 | 1,387,984 |
| **Our version 1 (our board)** | **656,485** | **716,483** | **799,822** |
| pqm4 `m4fspeed` (hand-optimized) | 642,096 | 658,754 | 707,827 |
| Gap of v1 to `m4fspeed` | +2.2% | +8.8% | +13.0% |

The numbers come from two different Cortex-M4 boards, so they should be compared with care; both setups use a low benchmark clock to avoid flash wait states. With the RESET-button run (635,002 / 695,000 / 778,339 cycles) the gap becomes −1.1% / +5.5% / +10.0%. Our first version is already much faster than pqm4's portable `clean` implementation and only 2 to 13% slower than `m4fspeed`, while our NTT is only 108 bytes.

**Memory.** Our version keeps the structure of the reference C code (the whole public matrix is generated and stored), so its stack usage (10,256 / 13,392 / 14,456 bytes) is about twice that of `m4fspeed` (5,396 / 6,468 / 6,452 bytes). Our version is therefore close to the state of the art in **speed**, but not in **memory**.

The remaining gap comes from techniques not used in this first version: merged NTT layers (fewer loads/stores, at the cost of code size), lazy reductions across functions, the merged matrix-vector multiplication with on-the-fly generation of the matrix (`matacc` in pqm4), and assembly compression/decompression. Decapsulation has the largest gap because it re-encrypts, so it runs the most of these non-optimized parts.

---

## Part C: Research Papers Used and Pseudocode of Every Optimization

### 16. The Literature as Starting Point

Before writing any assembly, the C reference code of both parts was compared with the published Cortex-M4 work below. Each optimization in Parts A and B comes from one of these sources: the papers told me *which* parts of the C code were worth replacing (Keccak, NTT, modular reductions), and *how* to map them onto the Cortex-M4 (barrel shifter, DSP halfword instructions, load/store pipelining). Every reference below was checked against its official page (IACR ePrint, TCHES, keccak.team or the publisher) when this report was written.

#### 16.1 Papers and what was taken from each

| Ref. | Paper | Used for | Where |
| :--- | :--- | :--- | :--- |
| [BDPVV12] | G. Bertoni, J. Daemen, M. Peeters, G. Van Assche, R. Van Keer, *Keccak implementation overview*, version 3.2, May 2012. https://keccak.team/files/Keccak-implementation-3.2.pdf | Bit-interleaving (Sec. 2.1), lane complementing (Sec. 2.2), plane-per-plane processing (Sec. 2.4), **early parity** (Sec. 2.4.1, Algorithm 2), in-place processing (Sec. 2.5) | Part A v2, v3 |
| [War12] | H. S. Warren, *Hacker's Delight*, 2nd ed., Addison-Wesley, 2012 | Bit permutation by "delta swaps" (used to split even/odd bits) | Part A v2, v3 |
| [BK22] | H. Becker, M. J. Kannwischer, *Hybrid scalar/vector implementations of Keccak and SPHINCS+ on AArch64*, INDOCRYPT 2022, LNCS, pp. 272–293. https://eprint.iacr.org/2022/1243 | **Lazy rotation**: removing the explicit $\rho$ rotations by folding them into the barrel shifter of later instructions | Part A v3 |
| [HAZ+24] | J. Huang, A. Adomnicăi, J. Zhang, W. Dai, Y. Liu, R. C. C. Cheung, Ç. K. Koç, D. Chen, *Revisiting Keccak and Dilithium Implementations on ARMv7-M*, IACR TCHES 2024(2), pp. 1–24, doi:10.46586/tches.v2024.i2.1-24. (Earlier note: A. Adomnicăi, *An update on Keccak performance on ARMv7-M*, https://eprint.iacr.org/2023/773) | Lazy rotation adapted to ARMv7-M (explicit rotations per round reduced from 47 to 3 in their code), **memory access pipelining** (grouping `LDR`/`STR`). Their best Keccak-f[1600] runs in 9,242 cycles on Cortex-M4 | Part A v3; Keccak of Part B (pqm4) |
| [KRSS19] | M. J. Kannwischer, J. Rijneveld, P. Schwabe, K. Stoffelen, *pqm4: Testing and Benchmarking NIST PQC on ARM Cortex-M4*, 2nd NIST PQC Standardization Conference, 2019. https://eprint.iacr.org/2019/844, code https://github.com/mupq/pqm4 | Benchmark methodology, reference numbers, the Keccak used in Part B | Part B |
| [BKS19] | L. Botros, M. J. Kannwischer, P. Schwabe, *Memory-Efficient High-Speed Implementation of Kyber on Cortex-M4*, AFRICACRYPT 2019. https://eprint.iacr.org/2019/489 | Packed-halfword NTT, 2-instruction Montgomery multiplication with `SMULBT`/`SMLABB`, DSP base multiplication | Part B |
| [ABCG20] | E. Alkim, Y. A. Bilgin, M. Cenk, F. Gérard, *Cortex-M4 Optimizations for {R,M}LWE Schemes*, IACR TCHES 2020(3). https://eprint.iacr.org/2020/012 | NTT layer merging and reduction strategy (where reductions can be skipped) | Part B (no reduction between layers; merging left as future work) |
| [AHKS22] | A. Abdulrahman, V. Hwang, M. J. Kannwischer, A. Sprenkels, *Faster Kyber and Dilithium on the Cortex-M4*, ACNS 2022. https://eprint.iacr.org/2022/112 | Lazy reduction / accumulation of products before reducing | Part B (base multiplication) |
| [Sei18] | G. Seiler, *Faster AVX2 optimized NTT multiplication for Ring-LWE lattice cryptography*, IACR ePrint 2018/039. https://eprint.iacr.org/2018/039 | Signed Montgomery reduction used by the Kyber reference code | Part B |
| [Mon85] | P. L. Montgomery, *Modular multiplication without trial division*, Mathematics of Computation 44(170), 1985 | Montgomery reduction | Part B |
| [Bar86] | P. Barrett, *Implementing the Rivest Shamir and Adleman public key encryption algorithm on a standard digital signal processor*, CRYPTO '86 | Barrett reduction | Part B |
| [FIPS202], [FIPS203] | NIST, *SHA-3 Standard* (FIPS 202, 2015); *Module-Lattice-Based Key-Encapsulation Mechanism Standard* (FIPS 203, 2024) | Specifications and test vectors | Parts A, B |

**Note on the comparison numbers.** [HAZ+24] report 11,749 cycles for the XKCP Keccak-f[1600] on their Cortex-M4 setup and 9,242 cycles for their best version (an older XKCP measurement of 12,969 cycles is also cited there). Our Part A function also converts to and from the interleaved representation at every call (roughly 1,900 executed instructions), which those implementations do only once per absorb/squeeze; this conversion is required by the `uint64_t state[25]` interface used by `shake256.c` and `test.c`.

#### 16.2 Pseudocode of every trick

The pseudocode below uses `ROR(x, n)` for a 32-bit rotate right, `ROL64(x, n)` for a 64-bit rotate left, `⊕` for XOR, `∧` for AND and `¬` for NOT. Where the code maps to one Cortex-M4 instruction, the instruction is shown on the right.

##### T1. Bit-interleaving of a 64-bit lane [BDPVV12 §2.1, War12] (Part A v2, v3)
```
# delta swap: exchange the bits selected by mask m with the bits s positions higher
function DELTA_SWAP(x, m, s):
    t = (x ⊕ (x >> s)) ∧ m             # eor t, x, x, lsr #s ; and t, t, m
    return x ⊕ t ⊕ (t << s)            # eor x, x, t ; eor x, x, t, lsl #s

function SPLIT32(x):                   # returns [odd bits | even bits]
    for (m, s) in [(0x22222222,1), (0x0C0C0C0C,2), (0x00F000F0,4), (0x0000FF00,8)]:
        x = DELTA_SWAP(x, m, s)
    return x

function INTERLEAVE(lo, hi):           # lane = hi:lo
    lo = SPLIT32(lo);  hi = SPLIT32(hi)
    even = (hi << 16) | (lo ∧ 0xFFFF)   # pkhbt even, lo, hi, lsl #16   (v3)
    odd  = (hi ∧ 0xFFFF0000) | (lo >> 16)  # pkhtb odd, hi, lo, asr #16 (v3)
    return (even, odd)

# 64-bit rotation in interleaved form: two 32-bit rotations, never a 64-bit shift
function ROL64_BI(even, odd, r):
    if r = 2k:     return (ROL(even, k),   ROL(odd, k))
    if r = 2k+1:   return (ROL(odd, k+1),  ROL(even, k))     # halves swap roles
```
Example (8-bit lane `1011 0010`): even bits `0100`, odd bits `1101`; a rotation of the lane by 2 is a rotation of each half by 1: `1000` and `1011`.

##### T2. Barrel shifter folded into $\theta$ [course slides, BDPVV12] (Part A v2, v3)
```
for x in 0..4:
    # D[x] = C[x-1] ⊕ ROL64(C[x+1], 1) in interleaved form
    D[x].even = C[x-1].even ⊕ ROR(C[x+1].odd, 31)    # eor d, c, c2, ror #31   (one instruction)
    D[x].odd  = C[x-1].odd  ⊕ C[x+1].even
```

##### T3. Plane-per-plane processing with `BIC` for $\chi$ [BDPVV12 §2.4] (Part A v2, v3)
```
for y in 0..4:                                       # output plane
    for x in 0..4:
        (x', y') = source lane of B[x, y] under π
        B[x] = ROL64(A[x', y'] ⊕ D[x'], r[x', y'])   # θ + ρ + π
    for x in 0..4:
        E[x, y] = B[x] ⊕ (¬B[x+1] ∧ B[x+2])          # bic t, B2, B1 ; eor e, t, B0
    if y = 0: E[0, 0] = E[0, 0] ⊕ RC[i]               # ι
```
`BIC` computes `a ∧ ¬b` in one instruction, so the lane complementing transform of [BDPVV12 §2.2] (needed on CPUs without and-not) is not needed.

##### T4. Early parity [BDPVV12 §2.4.1, Algorithm 2] (Part A v3)
```
C = column_parities(A)                     # only once, before round 0
for i in 0..23:
    D = THETA_D(C)
    C_next = 0
    for y in 0..4:
        for x in 0..4:
            E[x, y] = CHI_IOTA(...)        # as in T3
            C_next[x] = C_next[x] ⊕ E[x, y]  # parity of the NEXT round, while E is in a register
    C = C_next                             # no 25-lane reload at the start of round i+1
```

##### T5. Lazy rotation [BK22, HAZ+24] (Part A v3)
Every stored word `W` has a compile-time pending rotation `o(W)`: its real value is `ROR(W, o(W))`. The generator tracks `o` for every word; the CPU never executes $\rho$.
```
# θ + ρ for one 32-bit half, real value wanted: B = ROR(V_real ⊕ D, rho)
#   with V_real = ROR(V, oV)
option 1:  T = V ⊕ ROR(D, -oV)        # eor T, V, D, ror #(32-oV)   → o(T) = oV + rho
option 2:  T = D ⊕ ROR(V, oV)         # eor T, D, V, ror #oV        → o(T) = rho
           # rho is never executed: it only changes the bookkeeping

# χ with three operands with different pending rotations s0, s1, s2:
#   E = B0 ⊕ (¬B1 ∧ B2),  Bk = ROR(Tk, sk)
u = T2 ∧ ¬ROR(T1, s1 - s2)            # bic u, T2, T1, ror #(s1-s2)   (u has rotation s2)
variant A:  E = u ⊕ ROR(T0, s0 - s2)  # eor e, u, T0, ror #(s0-s2)    → o(E) = s2
variant B:  E = T0 ⊕ ROR(u, s2 - s0)  # eor e, T0, u, ror #(s2-s0)    → o(E) = s0

# ι: RC pre-rotated at build time
E00 = E00 ⊕ ROL(RC[i], o(E00))        # table entry already rotated

# periodicity of the 2-round loop body
in round 2: if o(E) ≠ 0: E = ROR(E, o(E))   # explicit ror, only 37 per 2 rounds
```
The generator (`gen_keccak_lazy.py`) enumerates the 2⁵ choices of option 1/2 per plane-half in round 2, and runs a local search over the choices of round 1, to minimise the number of explicit `ROR` left.

##### T6. Half-wise processing and memory access pipelining [HAZ+24] (Part A v3)
```
for h in {even, odd}:                      # 2 passes: only 5 parity registers needed
    for y in 0..4:
        T[0..4]  = LDR ×5  (source words)   # grouped: consecutive LDR pipeline (~1 cycle each)
        Dw[0..3] = LDR ×4  (D words)
        ... θ/ρ (T5), χ (T5), parity (T4)
        STR ×5  E words                     # grouped, followed directly by the next plane's LDRs
    if h = even: store C_even to stack
D = THETA_D(C_even from stack, C_odd in registers)
```

##### T7. Keeping the Keccak state interleaved [BDPVV12, XKCP/pqm4] (Part B)
```
state is ALWAYS interleaved
absorb:  StateXORBytes(state, msg, offset, len)   # interleave only the input bytes
permute: KeccakF1600(state)                       # no conversion at all
squeeze: StateExtractBytes(state, out, offset, len)
```

##### T8. Packed halfwords (SIMD within a register) [BKS19] (Part B)
```
w = (c1 << 16) | (c0 ∧ 0xFFFF)             # one LDR loads two coefficients
SADD16 r, a, b  → (a1+b1 | a0+b0)
SSUB16 r, a, b  → (a1-b1 | a0-b0)
```

##### T9. Montgomery multiplication in 2 instructions [Mon85, Sei18, BKS19] (Part B)
```
qq = (-q⁻¹ mod 2¹⁶) << 16 | q = (3327 << 16) | 3329
function MONT(p):                          # p = a·b (32 bits), returns p·2⁻¹⁶ mod q in top half
    t = low16(p) · 3327                    # smulbt t, p, qq
    p = p + low16(t) · 3329                # smlabb p, qq, t, p
    return p >> 16                         # result in top half; PKHTB packs two results
```
Example: `a·b = 2,000,000`, `t = -1,152`, `p + t·q = -28·2¹⁶`, result `-28 ≡ 1000·2000·2⁻¹⁶ (mod 3329)`.

##### T10. Barrett reduction, bit-exact with C [Bar86] (Part B)
```
v = round(2²⁶ / q) = 20159
function BARRETT(a):
    t = (v·a + 2²⁵) >> 26                  # smlabb t, a, v, 2^25 ; asr t, t, #26
    return a - t·q                         # smulbb ; pkhbt ; ssub16 (two coefficients)
```

##### T11. Forward NTT: Cooley–Tukey, two butterflies per iteration, no reduction between layers [BKS19, ABCG20] (Part B)
```
k = 1
for len in 128, 64, ..., 2:                # 7 layers, three nested loops, nothing unrolled
    for start in 0, 2·len, ...:
        ζ = zetas[k++]
        for j in start .. start+len-1 step 2:
            A = (r[j+1] | r[j]);  B = (r[j+len+1] | r[j+len])     # 2 LDR
            T = (MONT(ζ·b1) | MONT(ζ·b0))                         # smulbb/smulbt, 2×MONT, pkhtb
            (r[j+len+1] | r[j+len]) = A - T                       # ssub16
            (r[j+1] | r[j])         = A + T                       # sadd16
# |c| grows by < q per layer: 7 layers < 8q < 2¹⁵, one Barrett at the end only
```

##### T12. Inverse NTT: Gentleman–Sande and register sharing (Part B)
```
for each butterfly (a, b) with twiddle ζ:
    a' = BARRETT(a + b)
    b' = MONT(ζ · (b - a))
ZV = (ζ << 16) | v                         # ζ and Barrett constant share one register (pkhbt)
finally: r[i] = MONT(r[i] · 1441)          # 1441 = mont² / 128
```

##### T13. Base multiplication with `SMUADX` and lazy reduction [BKS19, AHKS22] (Part B)
```
# (a0 + a1·X)(b0 + b1·X) mod (X² - ζ)
x  = MONT(a1·b1)                           # smultt + MONT
r0 = MONT(x·ζ + a0·b0)                     # smultb, then smlabb ADDS a0·b0 before reducing (lazy)
r1 = MONT(a0·b1 + a1·b0)                   # ONE smuadx, then one MONT
# 3 reductions instead of 5 in C; |x·ζ + a0·b0| < q²/2 + q² < 2¹⁵·q, so it is safe
```

##### T14. Bulk memory access with `LDM`/`STM` (Part B)
```
repeat 32 times:                           # 256 coefficients
    LDM a!, {4 words}; LDM b!, {4 words}   # 8 coefficients each, 1+n cycles
    4 × SADD16 (or SSUB16)
    STM r!, {4 words}
```

##### T15. Constant-time rules (both parts)
```
no branch on secret data       → only fixed loop ends
no secret-dependent address    → fixed sp offsets (Keccak), sequential twiddles (NTT)
fixed-latency instructions     → EOR/BIC/ROR, DSP multiplies; no division (Montgomery/Barrett)
```

