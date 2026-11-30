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

---

## Part B: Optimization of ML-KEM-768 on Arm Cortex-M4

### 8. Introduction and Choice of Topic

For Part B (Post-Quantum Cryptography), I chose **ML-KEM-768** (FIPS 203, formerly Kyber768), starting from the reference C implementation provided in `ml-kem/`. The course requirements for ML-KEM are:

* **NTT in assembly**, with a code size limit of **1,024 bytes** (twiddle factors excluded). The NTT is graded on **code size first**, then speed.
* **At least two other polynomial functions in assembly**, each **faster** than the C reference.
* Constant-time code, all tests passing on QEMU and on the STM32F407 board, and `test.c` left unmodified.
* A fast Keccak from the literature may be used (no code size constraint).

The AI usage statement from Part A also applies here: an AI assistant was used to help write and debug the assembly, the benchmark tooling and this report. All code was reviewed, tested against the C reference and against the official test vectors.

### 9. Profiling and Optimization Plan

An earlier profiling run of the reference implementation gave the following approximate breakdown of the run time:

| Component | Share of ML-KEM-768 run time (reference C) |
| :--- | :---: |
| Keccak (SHAKE128 / SHAKE256 / SHA3) | ~54% |
| NTT + inverse NTT | ~12% |
| Modular reductions (Barrett / Montgomery) | ~12% |
| Base multiplication in the NTT domain | ~7% |

The plan for this first version follows this profile:

1. **Keccak:** replace the C permutation by a state-of-the-art Cortex-M4 assembly implementation (Section 10).
2. **NTT:** write the smallest possible looped NTT in assembly (Section 11).
3. **Other polynomial functions:** inverse NTT, base multiplication, Barrett reduction, conversion to Montgomery form, addition and subtraction (Section 12).
4. **Measure** every function against the C reference and the whole KEM against the professor's baseline (Section 13).

**File organisation.** All work stays in `ml-kem/`. The original C files that were changed are kept verbatim in `ml-kem/ref/` (`ntt.c`, `poly.c`, `reduce.c`, `fips202.c`). In the main code, the C functions (`ntt`, `invntt`, `poly_basemul_montgomery`, `poly_reduce`, `poly_tomont`, `poly_add`, `poly_sub`) became thin wrappers that call the assembly, so the rest of the KEM code is unchanged.

| File | Content |
| :--- | :--- |
| `keccakf1600.S`, `keccakf1600.h` | Keccak-f[1600] from pqm4 (Section 10) |
| `ntt_asm.S` | Forward NTT (only this function, so its object size is the NTT size) |
| `invntt_asm.S` | Inverse NTT |
| `poly_asm.S` | `poly_basemul_asm`, `poly_reduce_asm`, `poly_tomont_asm`, `poly_add_asm`, `poly_sub_asm` |
| `macros.i` | Shared Montgomery and Barrett macros |
| `bench.c`, `bench_ref.c` | Separate benchmark firmware: C reference vs assembly |
| `tools/icount.sh`, `tools/bench-qemu.sh` | Instruction counting in QEMU |

### 10. Keccak: State-of-the-Art Implementation from pqm4

Keccak takes more than half of the run time, so it gives the largest gain. As allowed by the project description, I use a published implementation instead of my Part A code:

* **Source:** `common/keccakf1600.S` from **pqm4** (https://github.com/mupq/pqm4, commit `0dd10ee`), with the glue header `keccakf1600.h` from **mupq** (https://github.com/mupq/mupq).
* **Authors:** the Keccak team (G. Bertoni, J. Daemen, M. Peeters, G. Van Assche, R. Van Keer) through the **XKCP** package, with additional optimizations by **A. Adomnicăi**. Released under **CC0** (public domain).
* **Why this one:** it is the Keccak used by every ML-KEM implementation in pqm4 (the reference benchmark suite for Cortex-M4), it targets exactly ARMv7-M, and it is a drop-in replacement for our hash layer.

This implementation keeps the state in **bit-interleaved** form permanently (the technique I used inside my Part A permutation, but without converting back after every call). The conversion is only done when bytes enter or leave the state, in `KeccakF1600_StateXORBytes` and `KeccakF1600_StateExtractBytes`. I therefore rewrote the internal functions of `fips202.c` (`keccak_absorb`, `keccak_finalize`, `keccak_squeeze`, `keccak_absorb_once`, `keccak_squeezeblocks`, `sha3_256`, `sha3_512`) to access the state only through these two functions. The public `fips202.h` API is unchanged.

Correctness was checked by comparing SHA3-512 and SHAKE128 outputs with the original C `fips202.c` for message lengths 0 to 195 bytes (in `bench.c`), in addition to the KEM test vectors.

### 11. NTT in Assembly (`ntt_asm.S`)

#### 11.1 Design for Minimal Code Size
The NTT is graded mainly on code size, so this first version is written to be as small as possible:

* **One loop nest, nothing unrolled:** layer loop (7 layers, `len` = 128 … 2), group loop (one twiddle per group), butterfly loop.
* **Two butterflies per iteration with packed halfwords:** since `len ≥ 2`, the coefficients `r[j]` and `r[j+1]` always use the same twiddle. One `LDR` loads `(a1 | a0)`, one `LDR` loads `(b1 | b0)`, and the two results are written back with one `STR` each.
* **2-instruction Montgomery multiplication** with the DSP instructions:
  `SMULBT t, a, qq` then `SMLABB a, qq, t, a`, where `qq` holds `q = 3329` in its bottom half and `-q⁻¹ mod 2¹⁶ = 3327` in its top half. The reduced value ends up in the top half of `a`.
* **SIMD additions:** `PKHTB` packs the two products `(t1 | t0)`, then `SADD16` and `SSUB16` compute `a ± t` for both coefficients at once.
* **Pointer-based loop counters:** the loop ends are compared against pointers (`cmp r3, r5`), so no separate counter registers are needed.
* **Twiddles:** the existing `zetas[128]` table of `ntt.c` is reused (not counted in the code size).

No reduction is done between layers (same as the C code): each layer adds less than `q` to the coefficient bound, so after 7 layers `|c| < 8q < 2¹⁵`. The final Barrett reduction is done by `poly_reduce` inside `poly_ntt`, as in the reference.

#### 11.2 Result

| | C reference (`-O3`) | Assembly |
| :--- | :---: | :---: |
| **Code size of `ntt`** | 196 bytes | **108 bytes** (incl. 4-byte literal pool) |
| **Limit** | — | 1,024 bytes (10.5% used) |

### 12. Other Polynomial Functions in Assembly

All functions use the packed representation (two coefficients per 32-bit word) and the Cortex-M4 DSP instructions.

* **Inverse NTT (`invntt_asm.S`, 196 bytes):** Gentleman–Sande butterflies with two butterflies per iteration. The sum is Barrett-reduced, the difference is multiplied by the twiddle with Montgomery. Register-pressure trick: the twiddle (top half) and the Barrett constant `v = 20159` (bottom half) share one register, built with one `PKHBT` per group, so the rounding constant `2²⁵` can stay in a register. A last loop multiplies by `f = 1441` (mont²/128), as in the C code.
* **Base multiplication (`poly_basemul_asm`, 152 bytes):** for each pair, `r0 = a1·b1·ζ + a0·b0` and `r1 = a0·b1 + a1·b0`. The C code uses 5 Montgomery reductions per pair. The assembly uses **3**: `r1` is a single `SMUADX` (dual multiply with exchanged halves) followed by one reduction, and `a0·b0` is accumulated with `SMLABB` into `(a1b1)·ζ` before reducing (**lazy reduction**).
* **Barrett reduction (`poly_reduce_asm`, 98 bytes):** packed Barrett with the same constant and rounding as the C code, so the result is **bit-exact** (important because the result is serialized). Verified on all 65,536 possible `int16` inputs.
* **To Montgomery form (`poly_tomont_asm`, 58 bytes):** multiplication by `2³² mod q = 1353` and Montgomery reduction, two coefficients per word.
* **Addition / subtraction (`poly_add_asm`, `poly_sub_asm`, 40 bytes each):** `LDM`/`STM` move 4 words (8 coefficients) per instruction and `SADD16`/`SSUB16` process two coefficients per instruction. Bit-exact with the C code (same 16-bit wrap-around).

**Constant time.** None of the assembly functions has a data-dependent branch or memory address: all loop bounds depend only on the fixed polynomial size, all twiddle accesses are sequential, and the DSP multiply instructions have a fixed latency on the Cortex-M4.

**Alignment.** Because the assembly reads two coefficients per word and `LDM`/`STM` need word-aligned addresses, the `poly` type was declared with `__attribute__((aligned(4)))` in `poly.h`.

### 13. Measurement Method and Results (QEMU)

#### 13.1 How speed is measured in QEMU
QEMU does not model the Cortex-M4 pipeline, so `hal_get_time()` does not return meaningful cycle counts there. To compare versions before testing on the board, I count **executed instructions**:

* QEMU is run with `-accel tcg,one-insn-per-tb=on -d exec,nochain`, which logs one line per executed instruction.
* `tools/icount.c` reads that log and counts the instructions executed between two consecutive calls to `hal_get_time()`. Both `test.c` and `bench.c` call `hal_get_time()` right before and right after each benchmarked function, so no test code had to be changed.
* `bench.c` is a **separate firmware** (`make bench PLATFORM=qemu|stm32`) that first checks every assembly function against the original C (compiled from `ref/` under a `baseline_` prefix in `bench_ref.c`) on random inputs, then times the C and assembly versions one after the other.

Instruction counts are a good first indicator but are **not cycles**: on the Cortex-M4, loads, stores and branches take more than one cycle, while the DSP multiplies take one. The real cycle counts were then measured on the STM32F407 board with the same source code (Section 14).

#### 13.2 Test 1: Functional tests
* `make run-qemu PLATFORM=qemu` (unmodified `test.c`): all three test vectors and the functional KEM test pass, `*** ALL GOOD ***`.
* `make run-bench-qemu PLATFORM=qemu`: all assembly functions match the C reference (`[OK]` for each), `*** BENCH ALL GOOD ***`.
* The firmware also builds without warnings with `CFLAGS=-Werror` for both `PLATFORM=qemu` and `PLATFORM=stm32` (GCC 13.2 for the QEMU measurements in this section).

#### 13.3 Test 2: Per-function comparison (executed instructions, QEMU)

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

#### 13.4 Test 2: Whole KEM against the professor's baseline (executed instructions, QEMU)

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

#### 13.5 Code size summary

| Object | Size |
| :--- | :---: |
| `ntt_asm.S.o` (NTT) | **108 bytes** |
| `invntt_asm.S.o` | 196 bytes |
| `poly_asm.S.o` (5 functions) | 392 bytes |
| `keccakf1600.S.o` (pqm4) | 8,096 bytes |

### 14. Board Results and Comparison with the State of the Art

#### 14.1 Measurement protocol
Same protocol as Part A: the STM32F407G-DISC1 board was flashed with `make flash-stm32 PLATFORM=stm32` (unmodified `test.c`) and `make flash-bench-stm32 PLATFORM=stm32` (our `bench.c`), and the output was read on USART2 (`/dev/ttyUSB0`, 115,200 baud). The cycle counts come from `hal_get_time()` (SysTick at the 24 MHz benchmark clock, no flash wait states). The baseline is the original repository code (commit `f8a81e7`), built and measured on the same board with the same toolchain (GCC 10.3.1). All runs ended with `*** ALL GOOD ***` and `*** BENCH ALL GOOD ***` (all `[OK]`).

**Note on run-to-run differences.** The numbers below were taken after restarting the board with `st-flash reset` (ST-LINK debugger still attached). A later run of the same binary restarted with the board's RESET button gave the same `poly_ntt` count (11,011) but key generation, encapsulation and decapsulation each exactly 21,483 cycles lower (635,002 / 695,000 / 778,339). The tables keep the first, slightly higher (more conservative) numbers; both versions should be compared under the same reset conditions.

#### 14.2 Whole KEM on the STM32F407 (cycles, `test.c`)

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

#### 14.3 Per-function comparison on the STM32F407 (cycles, `bench.c`)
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

Every assembly function is faster than the C reference on the real hardware, which satisfies the course requirement. For most functions the cycle speedups are close to the instruction-count speedups measured in QEMU (Section 13), so instruction counting was a reasonable proxy during development. The exception is `poly_add`/`poly_sub` (5.24× in instructions, 2.74× in cycles): one `LDM`/`STM` counts as a single instruction but costs 1 + n cycles, so instruction counts overestimate the gain of memory-bound code. The NTT also gains slightly less in cycles than in instructions (2.30× vs 2.42×) because its loop is dominated by loads/stores and branches.

#### 14.4 Comparison with the State of the Art (pqm4)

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
